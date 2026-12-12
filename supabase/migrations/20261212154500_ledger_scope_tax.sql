-- Additive ledger scope, kind, categories, and tax reporting.
-- Does not drop existing columns or delete rows.

alter table public.profiles
  add column if not exists time_zone text not null default 'America/Chicago';

alter table public.accounts
  add column if not exists scope text not null default 'personal',
  add column if not exists institution text,
  add column if not exists last4 text,
  add column if not exists plaid_account_id text,
  add column if not exists credit_limit numeric,
  add column if not exists statement_day smallint,
  add column if not exists payment_due_day smallint,
  add column if not exists aliases text[] not null default '{}';

alter table public.accounts
  drop constraint if exists accounts_scope_check;
alter table public.accounts
  add constraint accounts_scope_check check (scope in ('personal', 'business'));

alter table public.accounts
  drop constraint if exists accounts_statement_day_check;
alter table public.accounts
  add constraint accounts_statement_day_check
  check (statement_day is null or statement_day between 1 and 31);

alter table public.accounts
  drop constraint if exists accounts_payment_due_day_check;
alter table public.accounts
  add constraint accounts_payment_due_day_check
  check (payment_due_day is null or payment_due_day between 1 and 31);

alter table public.ledger_entries
  add column if not exists merchant_name text,
  add column if not exists external_id text,
  add column if not exists source text not null default 'manual',
  add column if not exists import_batch_id uuid,
  add column if not exists pending boolean not null default false,
  add column if not exists transfer_group_id uuid,
  add column if not exists kind text not null default 'spend',
  add column if not exists is_business_expense boolean not null default false,
  add column if not exists tax_category text,
  add column if not exists receipt_note text;

alter table public.ledger_entries
  drop constraint if exists ledger_entries_source_check;
alter table public.ledger_entries
  add constraint ledger_entries_source_check
  check (source in ('manual', 'plaid', 'csv', 'strike', 'mcp'));

alter table public.ledger_entries
  drop constraint if exists ledger_entries_kind_check;
alter table public.ledger_entries
  add constraint ledger_entries_kind_check
  check (kind in ('spend', 'income', 'transfer', 'card_payment', 'fee', 'refund', 'adjustment'));

alter table public.ledger_entries
  drop constraint if exists ledger_entries_tax_category_check;
alter table public.ledger_entries
  add constraint ledger_entries_tax_category_check
  check (
    tax_category is null or tax_category in (
      'COGS / Parts',
      'Advertising & Marketing',
      'Software & Subscriptions',
      'Tools & Equipment',
      'Office Supplies',
      'Travel & Lodging',
      'Meals (50%)',
      'Car & Truck',
      'Education & Training',
      'Contract Labor',
      'Bank & Merchant Fees',
      'Insurance',
      'Professional Services',
      'Utilities / Home Office',
      'Other Business'
    )
  );

create table if not exists public.categories (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users (id) on delete cascade,
  name text not null,
  color text,
  is_default boolean not null default false,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (user_id, id)
);

create unique index if not exists categories_user_name_idx
  on public.categories (user_id, lower(name));

create table if not exists public.import_batches (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users (id) on delete cascade,
  account_id uuid,
  source text not null default 'csv',
  file_name text,
  period_start date,
  period_end date,
  statement_ending_balance numeric,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (user_id, id),
  constraint import_batches_source_check
    check (source in ('manual', 'plaid', 'csv', 'strike', 'mcp')),
  constraint import_batches_user_account_fkey
    foreign key (user_id, account_id)
    references public.accounts (user_id, id)
    on delete cascade
);

alter table public.ledger_entries
  drop constraint if exists ledger_entries_user_import_batch_fkey;
alter table public.ledger_entries
  add constraint ledger_entries_user_import_batch_fkey
  foreign key (user_id, import_batch_id)
  references public.import_batches (user_id, id)
  on delete set null;

-- on delete set null would null user_id on a composite key. Use a single-column
-- foreign key so only import_batch_id is cleared.
alter table public.ledger_entries
  drop constraint if exists ledger_entries_user_import_batch_fkey;
alter table public.ledger_entries
  add constraint ledger_entries_import_batch_fkey
  foreign key (import_batch_id)
  references public.import_batches (id)
  on delete set null;

create unique index if not exists ledger_entries_user_account_external_idx
  on public.ledger_entries (user_id, account_id, external_id)
  where external_id is not null;

create index if not exists ledger_entries_user_account_day_idx
  on public.ledger_entries (user_id, account_id, entry_day);

create index if not exists ledger_entries_user_bill_idx
  on public.ledger_entries (user_id, bill_id);

create index if not exists ledger_entries_transfer_group_idx
  on public.ledger_entries (transfer_group_id);

create index if not exists ledger_entries_business_tax_idx
  on public.ledger_entries (user_id, is_business_expense, tax_category);

create index if not exists bills_user_account_idx
  on public.bills (user_id, account_id);

create index if not exists categories_user_idx
  on public.categories (user_id);

create index if not exists import_batches_user_idx
  on public.import_batches (user_id, account_id);

alter table public.deletions drop constraint if exists deletions_entity_check;
alter table public.deletions
  add constraint deletions_entity_check
  check (entity = any (array[
    'account', 'bill', 'ledger_entry', 'paycheck', 'category', 'import_batch'
  ]));

-- Backfill kind from transfer markers, card-payment titles, and refunds.
update public.ledger_entries e
set
  kind = 'transfer',
  transfer_group_id = coalesce(
    e.transfer_group_id,
    substring(e.notes from '__TRANSFER_ID__:([0-9a-fA-F-]{36})')::uuid
  )
where e.kind = 'spend'
  and (
    lower(coalesce(e.category, '')) = 'transfer'
    or lower(e.title) like '%transfer to%'
    or lower(e.title) like '%transfer from%'
    or coalesce(e.notes, '') like '%__TRANSFER_ID__:%'
  );

update public.ledger_entries e
set kind = 'refund'
where e.kind = 'spend'
  and (
    lower(coalesce(e.category, '')) like '%refund%'
    or lower(e.title) like '%refund%'
  );

update public.ledger_entries e
set kind = 'card_payment'
where e.kind = 'spend'
  and (
    lower(e.title) like '%credit card payment%'
    or (lower(e.title) like '%credit card%' and lower(e.title) like '%payment%')
    or lower(e.title) like '%credit crd%'
    or exists (
      select 1
      from public.accounts a
      where a.user_id = e.user_id
        and lower(a.type) = 'credit'
        and (
          (
            a.name <> ''
            and lower(e.title) like '%' || lower(a.name) || '%'
            and (
              lower(e.title) like '%payment%'
              or lower(e.title) like '%epay%'
              or e.is_credit
            )
          )
          or exists (
            select 1
            from unnest(a.aliases) alias
            where alias <> ''
              and lower(e.title) like '%' || lower(alias) || '%'
              and (
                lower(e.title) like '%payment%'
                or lower(e.title) like '%epay%'
                or e.is_credit
              )
          )
        )
    )
  );

update public.ledger_entries e
set is_business_expense = true
from public.accounts a
where e.user_id = a.user_id
  and e.account_id = a.id
  and a.scope = 'business'
  and e.is_business_expense = false;

create or replace function public.update_timestamp()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  new.updated_at = now();
  return new;
end;
$$;

create or replace function public.update_modified_column()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  new.updated_at = now();
  return new;
end;
$$;

create or replace function private.guard_row()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
  entity_name text;
begin
  entity_name := case tg_table_name
    when 'accounts' then 'account'
    when 'bills' then 'bill'
    when 'ledger_entries' then 'ledger_entry'
    when 'paychecks' then 'paycheck'
    when 'categories' then 'category'
    when 'import_batches' then 'import_batch'
    else null
  end;

  if new.updated_at is null then
    new.updated_at := now();
  end if;

  if tg_op = 'UPDATE' and new.updated_at < old.updated_at then
    raise exception 'stale_write' using errcode = 'P0001';
  end if;

  if entity_name is not null then
    if exists (
      select 1
      from public.deletions d
      where d.user_id = new.user_id
        and d.id = new.id
        and d.entity = entity_name
        and d.deleted_at > new.updated_at
    ) then
      raise exception 'stale_write' using errcode = 'P0001';
    end if;

    delete from public.deletions d
    where d.user_id = new.user_id
      and d.id = new.id
      and d.entity = entity_name
      and d.deleted_at <= new.updated_at;
  end if;

  return new;
end;
$$;

create or replace function private.record_deletion()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
  entity_name text;
begin
  entity_name := case tg_table_name
    when 'accounts' then 'account'
    when 'bills' then 'bill'
    when 'ledger_entries' then 'ledger_entry'
    when 'paychecks' then 'paycheck'
    when 'categories' then 'category'
    when 'import_batches' then 'import_batch'
    else null
  end;

  if entity_name is null then
    return old;
  end if;

  insert into public.deletions (id, user_id, entity, deleted_at)
  values (old.id, old.user_id, entity_name, now())
  on conflict (user_id, entity, id)
  do update set deleted_at = excluded.deleted_at;

  return old;
end;
$$;

drop trigger if exists a_guard_categories on public.categories;
create trigger a_guard_categories
  before insert or update on public.categories
  for each row execute function private.guard_row();

drop trigger if exists a_guard_import_batches on public.import_batches;
create trigger a_guard_import_batches
  before insert or update on public.import_batches
  for each row execute function private.guard_row();

drop trigger if exists z_tombstone_accounts on public.accounts;
create trigger z_tombstone_accounts
  before delete on public.accounts
  for each row execute function private.record_deletion();

drop trigger if exists z_tombstone_bills on public.bills;
create trigger z_tombstone_bills
  before delete on public.bills
  for each row execute function private.record_deletion();

drop trigger if exists z_tombstone_ledger_entries on public.ledger_entries;
create trigger z_tombstone_ledger_entries
  before delete on public.ledger_entries
  for each row execute function private.record_deletion();

drop trigger if exists z_tombstone_paychecks on public.paychecks;
create trigger z_tombstone_paychecks
  before delete on public.paychecks
  for each row execute function private.record_deletion();

drop trigger if exists z_tombstone_categories on public.categories;
create trigger z_tombstone_categories
  before delete on public.categories
  for each row execute function private.record_deletion();

drop trigger if exists z_tombstone_import_batches on public.import_batches;
create trigger z_tombstone_import_batches
  before delete on public.import_batches
  for each row execute function private.record_deletion();

alter table public.categories enable row level security;
alter table public.import_batches enable row level security;

drop policy if exists categories_all on public.categories;
create policy categories_all on public.categories
  for all to authenticated
  using ((select auth.uid()) = user_id)
  with check ((select auth.uid()) = user_id);

drop policy if exists import_batches_all on public.import_batches;
create policy import_batches_all on public.import_batches
  for all to authenticated
  using ((select auth.uid()) = user_id)
  with check ((select auth.uid()) = user_id);

create or replace function private.normalize_title(t text)
returns text
language sql
immutable
set search_path = ''
as $$
  select btrim(regexp_replace(lower(coalesce(t, '')), '[^a-z0-9]+', ' ', 'g'));
$$;

create or replace function private.money_text(n numeric)
returns text
language sql
immutable
set search_path = ''
as $$
  select '$' || to_char(round(coalesce(n, 0), 2), 'FM999999990.00');
$$;

create or replace function private.entry_base_amount(amount numeric, usd_amount numeric)
returns numeric
language sql
immutable
set search_path = ''
as $$
  select case
    when usd_amount is not null and usd_amount <> 0 then abs(usd_amount)
    else abs(coalesce(amount, 0))
  end;
$$;

create or replace function private.spending_contribution(
  p_kind text,
  p_amount numeric,
  p_usd numeric,
  p_fee numeric
)
returns numeric
language sql
immutable
set search_path = ''
as $$
  select case p_kind
    when 'refund' then -private.entry_base_amount(p_amount, p_usd)
    when 'spend' then private.entry_base_amount(p_amount, p_usd) + abs(coalesce(p_fee, 0))
    when 'fee' then private.entry_base_amount(p_amount, p_usd)
    else 0
  end;
$$;

create or replace function private.period_bounds(p_period text, p_day date, p_tz text)
returns table(start_day date, end_day date)
language plpgsql
stable
set search_path = ''
as $$
declare
  d date := coalesce(p_day, (now() at time zone coalesce(nullif(p_tz, ''), 'America/Chicago'))::date);
begin
  if p_period = 'week' then
    start_day := d - extract(dow from d)::int;
    end_day := start_day + 7;
  elsif p_period = 'year' then
    start_day := date_trunc('year', d::timestamp)::date;
    end_day := (start_day + interval '1 year')::date;
  else
    start_day := date_trunc('month', d::timestamp)::date;
    end_day := (start_day + interval '1 month')::date;
  end if;
  return next;
end;
$$;

create or replace function private.shift_period(p_period text, p_start date, p_dir int)
returns date
language sql
immutable
set search_path = ''
as $$
  select case p_period
    when 'week' then (p_start + (p_dir * 7))
    when 'year' then (p_start + (p_dir * interval '1 year'))::date
    else (p_start + (p_dir * interval '1 month'))::date
  end;
$$;

create or replace function private.spending_summary_for(p_user uuid, payload jsonb)
returns jsonb
language plpgsql
stable
set search_path = ''
as $$
declare
  p_period text := coalesce(payload->>'period', 'month');
  p_day date := nullif(payload->>'day', '')::date;
  p_tz text := coalesce(nullif(payload->>'time_zone', ''), 'America/Chicago');
  p_scope text := nullif(payload->>'scope', '');
  p_group text := coalesce(payload->>'group_by', 'category');
  p_include boolean := coalesce((payload->>'include_transactions')::boolean, false);
  p_compare boolean := coalesce((payload->>'compare_to_previous')::boolean, false);
  p_accounts uuid[];
  b record;
  prev_start date;
  prev_end date;
  result jsonb;
begin
  if payload ? 'account_ids' and jsonb_typeof(payload->'account_ids') = 'array' then
    select coalesce(array_agg(value::uuid), '{}')
      into p_accounts
    from jsonb_array_elements_text(payload->'account_ids');
  end if;

  select * into b from private.period_bounds(p_period, p_day, p_tz);
  prev_start := private.shift_period(p_period, b.start_day, -1);
  prev_end := b.start_day;

  with filtered as (
    select
      e.*,
      a.name as account_name,
      a.scope as account_scope,
      a.is_hidden,
      private.spending_contribution(e.kind, e.amount, e.usd_amount, e.fee_amount) as contrib
    from public.ledger_entries e
    join public.accounts a
      on a.user_id = e.user_id and a.id = e.account_id
    where e.user_id = p_user
      and (p_accounts is null or e.account_id = any (p_accounts) or a.is_hidden = false)
      and (p_accounts is null or e.account_id = any (p_accounts))
      and (a.is_hidden = false or (p_accounts is not null and e.account_id = any (p_accounts)))
      and (p_scope is null or p_scope = 'all' or a.scope = p_scope)
  ),
  in_period as (
    select * from filtered
    where entry_day >= b.start_day and entry_day < b.end_day
  ),
  spending as (
    select * from in_period where kind in ('spend', 'fee', 'refund')
  ),
  grouped as (
    select
      case p_group
        when 'merchant' then coalesce(nullif(btrim(merchant_name), ''), private.normalize_title(title))
        when 'account' then account_name
        when 'day' then entry_day::text
        when 'month' then to_char(entry_day, 'YYYY-MM')
        else coalesce(nullif(btrim(category), ''), 'Uncategorized')
      end as key,
      sum(contrib) as total
    from spending
    group by 1
  )
  select jsonb_build_object(
    'period', p_period,
    'start_day', b.start_day,
    'end_day', b.end_day,
    'scope', coalesce(p_scope, 'all'),
    'group_by', p_group,
    'total', coalesce((select sum(contrib) from spending), 0),
    'groups', coalesce((
      select jsonb_agg(jsonb_build_object('key', g.key, 'total', g.total) order by g.total desc)
      from grouped g
    ), '[]'::jsonb),
    'transactions', case when p_include then coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', s.id,
        'account_id', s.account_id,
        'title', s.title,
        'merchant_name', s.merchant_name,
        'category', s.category,
        'kind', s.kind,
        'entry_day', s.entry_day,
        'amount', private.entry_base_amount(s.amount, s.usd_amount),
        'contribution', s.contrib
      ) order by s.entry_day, s.title)
      from spending s
    ), '[]'::jsonb) else '[]'::jsonb end,
    'excluded', jsonb_build_object(
      'transfers', coalesce((select sum(abs(amount)) from in_period where kind = 'transfer'), 0),
      'card_payments', coalesce((select sum(abs(amount)) from in_period where kind = 'card_payment'), 0),
      'transfer_count', (select count(*) from in_period where kind = 'transfer'),
      'card_payment_count', (select count(*) from in_period where kind = 'card_payment')
    ),
    'previous', case when p_compare then jsonb_build_object(
      'start_day', prev_start,
      'end_day', prev_end,
      'total', coalesce((
        select sum(private.spending_contribution(e.kind, e.amount, e.usd_amount, e.fee_amount))
        from filtered e
        where e.entry_day >= prev_start and e.entry_day < prev_end
          and e.kind in ('spend', 'fee', 'refund')
      ), 0)
    ) else null end
  ) into result;

  return result;
end;
$$;

create or replace function public.spending_summary(payload jsonb)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select private.spending_summary_for((select auth.uid()), coalesce(payload, '{}'::jsonb));
$$;

create or replace function private.credit_card_report_for(
  p_user uuid,
  p_month date,
  p_scope text
)
returns jsonb
language plpgsql
stable
set search_path = ''
as $$
declare
  month_start date := date_trunc('month', coalesce(p_month, (now() at time zone 'America/Chicago')::timestamp))::date;
  month_end date := (month_start + interval '1 month')::date;
  result jsonb;
begin
  with cards as (
    select a.*
    from public.accounts a
    where a.user_id = p_user
      and lower(a.type) = 'credit'
      and a.is_hidden = false
      and (p_scope is null or p_scope = 'all' or a.scope = p_scope)
  ),
  card_rows as (
    select
      c.id as card_id,
      c.name as card_name,
      e.id,
      e.title,
      e.merchant_name,
      e.category,
      e.kind,
      e.entry_day,
      e.amount,
      e.usd_amount,
      e.fee_amount,
      e.is_credit,
      e.transfer_group_id,
      e.account_id,
      private.spending_contribution(e.kind, e.amount, e.usd_amount, e.fee_amount) as contrib
    from cards c
    join public.ledger_entries e
      on e.user_id = c.user_id
     and e.account_id = c.id
     and e.entry_day >= month_start
     and e.entry_day < month_end
     and e.kind in ('spend', 'fee', 'refund')
  ),
  payments as (
    select
      c.id as card_id,
      e.id,
      e.title,
      e.amount,
      e.entry_day,
      e.account_id,
      e.transfer_group_id,
      pay.name as paid_from
    from cards c
    join public.ledger_entries e
      on e.user_id = c.user_id
     and e.kind = 'card_payment'
     and e.entry_day >= month_start
     and e.entry_day < month_end
    join public.accounts pay
      on pay.user_id = e.user_id and pay.id = e.account_id
    where lower(pay.type) <> 'credit'
      and (
        (
          e.transfer_group_id is not null
          and exists (
            select 1
            from public.ledger_entries side
            where side.user_id = c.user_id
              and side.account_id = c.id
              and side.kind = 'card_payment'
              and side.transfer_group_id = e.transfer_group_id
          )
        )
        or (
          e.transfer_group_id is null
          and (
            (c.name <> '' and lower(e.title) like '%' || lower(c.name) || '%')
            or exists (
              select 1 from unnest(c.aliases) al
              where al <> '' and lower(e.title) like '%' || lower(al) || '%'
            )
          )
        )
      )
  )
  select coalesce(jsonb_agg(card_json order by card_name), '[]'::jsonb)
  into result
  from (
    select
      c.name as card_name,
      jsonb_build_object(
        'account_id', c.id,
        'name', c.name,
        'month', to_char(month_start, 'YYYY-MM'),
        'spending_total', coalesce((select sum(contrib) from card_rows r where r.card_id = c.id), 0),
        'payments_total', coalesce((select sum(abs(amount)) from payments p where p.card_id = c.id), 0),
        'net', (
          select jsonb_build_object(
            'spent', spent,
            'paid', paid,
            'delta', spent - paid,
            'direction', case when spent >= paid then 'added' else 'paid_down' end,
            'label', 'Spent ' || private.money_text(spent) || ' vs. Paid ' || private.money_text(paid)
              || case
                when spent >= paid then ' → +' || private.money_text(spent - paid) || ' added'
                else ' → -' || private.money_text(paid - spent) || ' paid down'
              end
          )
          from (
            select
              coalesce((select sum(contrib) from card_rows r where r.card_id = c.id), 0) as spent,
              coalesce((select sum(abs(amount)) from payments p where p.card_id = c.id), 0) as paid
          ) n
        ),
        'by_category', coalesce((
          select jsonb_agg(jsonb_build_object(
            'key', key,
            'total', total,
            'transactions', txs
          ) order by total desc)
          from (
            select
              coalesce(nullif(btrim(category), ''), 'Uncategorized') as key,
              sum(contrib) as total,
              jsonb_agg(jsonb_build_object(
                'id', id, 'title', title, 'merchant_name', merchant_name,
                'amount', private.entry_base_amount(amount, usd_amount),
                'contribution', contrib, 'entry_day', entry_day, 'category', category
              ) order by entry_day, title) as txs
            from card_rows r
            where r.card_id = c.id
            group by 1
          ) g
        ), '[]'::jsonb),
        'by_merchant', coalesce((
          select jsonb_agg(jsonb_build_object(
            'key', key,
            'total', total,
            'transactions', txs
          ) order by total desc)
          from (
            select
              coalesce(nullif(btrim(merchant_name), ''), private.normalize_title(title)) as key,
              sum(contrib) as total,
              jsonb_agg(jsonb_build_object(
                'id', id, 'title', title, 'merchant_name', merchant_name,
                'amount', private.entry_base_amount(amount, usd_amount),
                'contribution', contrib, 'entry_day', entry_day
              ) order by entry_day, title) as txs
            from card_rows r
            where r.card_id = c.id
            group by 1
          ) g
        ), '[]'::jsonb),
        'payments', coalesce((
          select jsonb_agg(jsonb_build_object(
            'id', id,
            'title', title,
            'amount', abs(amount),
            'entry_day', entry_day,
            'account_id', account_id,
            'paid_from', paid_from,
            'transfer_group_id', transfer_group_id
          ) order by entry_day, title)
          from payments p
          where p.card_id = c.id
        ), '[]'::jsonb)
      ) as card_json
    from cards c
  ) built;

  return jsonb_build_object(
    'month', to_char(month_start, 'YYYY-MM'),
    'scope', coalesce(p_scope, 'all'),
    'cards', coalesce(result, '[]'::jsonb)
  );
end;
$$;

create or replace function public.credit_card_report(p_month date, p_scope text default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select private.credit_card_report_for((select auth.uid()), p_month, p_scope);
$$;

create or replace function private.tax_expense_report_for(
  p_user uuid,
  p_year int,
  p_include_untagged boolean
)
returns jsonb
language plpgsql
stable
set search_path = ''
as $$
declare
  y int := coalesce(p_year, extract(year from (now() at time zone 'America/Chicago'))::int);
  start_day date := make_date(y, 1, 1);
  end_day date := make_date(y + 1, 1, 1);
  result jsonb;
begin
  with rows as (
    select
      e.*,
      a.scope,
      a.name as account_name,
      private.spending_contribution(e.kind, e.amount, e.usd_amount, e.fee_amount) as contrib
    from public.ledger_entries e
    join public.accounts a on a.user_id = e.user_id and a.id = e.account_id
    where e.user_id = p_user
      and e.entry_day >= start_day
      and e.entry_day < end_day
      and e.is_business_expense = true
      and e.kind in ('spend', 'fee', 'refund')
  ),
  business as (
    select * from rows where scope = 'business'
  ),
  owner as (
    select * from rows where scope = 'personal'
  )
  select jsonb_build_object(
    'year', y,
    'categories', coalesce((
      select jsonb_agg(jsonb_build_object(
        'tax_category', tax_category,
        'total', total,
        'deductible', deductible,
        'transactions', txs
      ) order by tax_category)
      from (
        select
          tax_category,
          sum(contrib) as total,
          sum(case when tax_category = 'Meals (50%)' then contrib * 0.5 else contrib end) as deductible,
          jsonb_agg(jsonb_build_object(
            'id', id, 'title', title, 'merchant_name', merchant_name,
            'account_name', account_name, 'entry_day', entry_day,
            'amount', contrib, 'tax_category', tax_category, 'receipt_note', receipt_note
          ) order by entry_day, title) as txs
        from business
        where tax_category is not null
        group by tax_category
      ) g
    ), '[]'::jsonb),
    'schedule_c_total', coalesce((select sum(contrib) from business where tax_category is not null), 0),
    'schedule_c_deductible', coalesce((
      select sum(case when tax_category = 'Meals (50%)' then contrib * 0.5 else contrib end)
      from business where tax_category is not null
    ), 0),
    'untagged_count', (select count(*) from business where tax_category is null),
    'untagged_total', coalesce((select sum(contrib) from business where tax_category is null), 0),
    'untagged', case when p_include_untagged then coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', id, 'title', title, 'merchant_name', merchant_name,
        'account_name', account_name, 'entry_day', entry_day, 'amount', contrib
      ) order by entry_day, title)
      from business where tax_category is null
    ), '[]'::jsonb) else '[]'::jsonb end,
    'owner_paid', coalesce((
      select jsonb_agg(jsonb_build_object(
        'tax_category', coalesce(tax_category, 'Untagged'),
        'total', total,
        'deductible', deductible,
        'transactions', txs
      ) order by tax_category)
      from (
        select
          tax_category,
          sum(contrib) as total,
          sum(case when tax_category = 'Meals (50%)' then contrib * 0.5 else contrib end) as deductible,
          jsonb_agg(jsonb_build_object(
            'id', id, 'title', title, 'account_name', account_name,
            'entry_day', entry_day, 'amount', contrib, 'tax_category', tax_category
          ) order by entry_day, title) as txs
        from owner
        group by tax_category
      ) g
    ), '[]'::jsonb),
    'owner_paid_total', coalesce((select sum(contrib) from owner), 0),
    'owner_paid_deductible', coalesce((
      select sum(case when tax_category = 'Meals (50%)' then contrib * 0.5 else contrib end)
      from owner
    ), 0)
  ) into result;

  return result;
end;
$$;

create or replace function public.tax_expense_report(
  p_year int,
  p_include_untagged boolean default true
)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select private.tax_expense_report_for((select auth.uid()), p_year, coalesce(p_include_untagged, true));
$$;

create or replace function private.insert_ledger_entry(
  p_user uuid,
  p_account uuid,
  p_title text,
  p_amount numeric,
  p_entry_day date,
  p_is_credit boolean,
  p_kind text,
  p_group uuid,
  p_category text,
  p_notes text,
  p_source text,
  p_business boolean
)
returns uuid
language plpgsql
set search_path = ''
as $$
declare
  new_id uuid := gen_random_uuid();
  business boolean := p_business;
begin
  if business is null then
    select scope = 'business' into business
    from public.accounts
    where user_id = p_user and id = p_account;
  end if;

  insert into public.ledger_entries (
    id, user_id, account_id, title, amount, entry_date, entry_day,
    is_credit, is_reconciled, category, notes, entry_type, kind,
    source, transfer_group_id, is_business_expense, created_at, updated_at
  ) values (
    new_id, p_user, p_account, p_title, abs(p_amount),
    p_entry_day::timestamp at time zone 'UTC', p_entry_day,
    p_is_credit, false, p_category, p_notes,
    case when p_is_credit then 'credit' else 'debit' end,
    p_kind, coalesce(p_source, 'mcp'), p_group, coalesce(business, false),
    now(), now()
  );
  return new_id;
end;
$$;

create or replace function private.create_transfer_for(
  p_user uuid,
  p_from uuid,
  p_to uuid,
  p_amount numeric,
  p_entry_day date,
  p_notes text
)
returns jsonb
language plpgsql
set search_path = ''
as $$
declare
  grp uuid := gen_random_uuid();
  from_name text;
  to_name text;
  to_credit boolean;
  from_id uuid;
  to_id uuid;
begin
  if p_amount is null or p_amount <= 0 then
    raise exception 'invalid_amount' using errcode = 'P0001';
  end if;

  select name into from_name from public.accounts where user_id = p_user and id = p_from;
  select name, lower(type) = 'credit' into to_name, to_credit
  from public.accounts where user_id = p_user and id = p_to;

  if from_name is null or to_name is null then
    raise exception 'account_not_found' using errcode = 'P0001';
  end if;

  from_id := private.insert_ledger_entry(
    p_user, p_from,
    case when to_credit then 'Payment to ' || to_name else 'Transfer to ' || to_name end,
    p_amount, p_entry_day, false, 'transfer', grp, 'Transfer', p_notes, 'mcp', null
  );
  to_id := private.insert_ledger_entry(
    p_user, p_to,
    case when to_credit then 'Payment from ' || from_name else 'Transfer from ' || from_name end,
    p_amount, p_entry_day, true, 'transfer', grp, 'Transfer', p_notes, 'mcp', null
  );

  return jsonb_build_object(
    'transfer_group_id', grp,
    'debit_id', from_id,
    'credit_id', to_id
  );
end;
$$;

create or replace function public.create_transfer(
  p_from_account uuid,
  p_to_account uuid,
  p_amount numeric,
  p_entry_day date,
  p_notes text default null
)
returns jsonb
language sql
security invoker
set search_path = ''
as $$
  select private.create_transfer_for(
    (select auth.uid()), p_from_account, p_to_account, p_amount, p_entry_day, p_notes
  );
$$;

create or replace function private.record_card_payment_for(
  p_user uuid,
  p_from uuid,
  p_card uuid,
  p_amount numeric,
  p_entry_day date,
  p_notes text
)
returns jsonb
language plpgsql
set search_path = ''
as $$
declare
  grp uuid := gen_random_uuid();
  from_name text;
  card_name text;
  card_type text;
  debit_id uuid;
  credit_id uuid;
begin
  if p_amount is null or p_amount <= 0 then
    raise exception 'invalid_amount' using errcode = 'P0001';
  end if;

  select name into from_name from public.accounts where user_id = p_user and id = p_from;
  select name, lower(type) into card_name, card_type
  from public.accounts where user_id = p_user and id = p_card;

  if from_name is null or card_name is null then
    raise exception 'account_not_found' using errcode = 'P0001';
  end if;
  if card_type <> 'credit' then
    raise exception 'not_a_credit_account' using errcode = 'P0001';
  end if;

  debit_id := private.insert_ledger_entry(
    p_user, p_from, 'Payment to ' || card_name,
    p_amount, p_entry_day, false, 'card_payment', grp, 'Transfer', p_notes, 'mcp', null
  );
  credit_id := private.insert_ledger_entry(
    p_user, p_card, 'Payment from ' || from_name,
    p_amount, p_entry_day, true, 'card_payment', grp, 'Transfer', p_notes, 'mcp', null
  );

  return jsonb_build_object(
    'transfer_group_id', grp,
    'checking_entry_id', debit_id,
    'card_entry_id', credit_id
  );
end;
$$;

create or replace function public.record_card_payment(
  p_from_account uuid,
  p_card_account uuid,
  p_amount numeric,
  p_entry_day date,
  p_notes text default null
)
returns jsonb
language sql
security invoker
set search_path = ''
as $$
  select private.record_card_payment_for(
    (select auth.uid()), p_from_account, p_card_account, p_amount, p_entry_day, p_notes
  );
$$;

create or replace function private.batch_upsert_ledger_entries_for(
  p_user uuid,
  p_entries jsonb,
  p_dry_run boolean
)
returns jsonb
language plpgsql
set search_path = ''
as $$
declare
  item jsonb;
  existing_id uuid;
  fuzzy_id uuid;
  acc uuid;
  entry_day_value date;
  amt numeric;
  entry_title text;
  ext text;
  inserted int := 0;
  updated int := 0;
  would_insert jsonb := '[]'::jsonb;
  would_update jsonb := '[]'::jsonb;
  fuzzy jsonb := '[]'::jsonb;
  new_id uuid;
  business boolean;
begin
  for item in select value from jsonb_array_elements(coalesce(p_entries, '[]'::jsonb))
  loop
    acc := (item->>'account_id')::uuid;
    entry_day_value := (item->>'entry_day')::date;
    amt := abs((item->>'amount')::numeric);
    entry_title := coalesce(item->>'title', '');
    ext := nullif(item->>'external_id', '');
    existing_id := null;
    fuzzy_id := null;

    if ext is not null then
      select id into existing_id
      from public.ledger_entries
      where user_id = p_user
        and account_id = acc
        and external_id = ext
      limit 1;
    end if;

    if existing_id is null then
      select e.id into fuzzy_id
      from public.ledger_entries e
      where e.user_id = p_user
        and e.account_id = acc
        and abs(e.amount - amt) < 0.01
        and e.entry_day between entry_day_value - 3 and entry_day_value + 3
        and private.normalize_title(e.title) = private.normalize_title(entry_title)
        and (ext is null or e.external_id is distinct from ext)
      order by abs(e.entry_day - entry_day_value), e.created_at
      limit 1;
    end if;

    if existing_id is not null then
      would_update := would_update || jsonb_build_array(jsonb_build_object(
        'id', existing_id, 'external_id', ext, 'title', entry_title, 'amount', amt, 'entry_day', entry_day_value
      ));
      if not p_dry_run then
        update public.ledger_entries set
          title = entry_title,
          amount = amt,
          entry_day = entry_day_value,
          entry_date = entry_day_value::timestamp at time zone 'UTC',
          is_credit = coalesce((item->>'is_credit')::boolean, is_credit),
          merchant_name = coalesce(item->>'merchant_name', merchant_name),
          kind = coalesce(nullif(item->>'kind', ''), kind),
          category = coalesce(item->>'category', category),
          notes = coalesce(item->>'notes', notes),
          source = coalesce(nullif(item->>'source', ''), source),
          pending = coalesce((item->>'pending')::boolean, pending),
          fee_amount = coalesce((item->>'fee_amount')::numeric, fee_amount),
          btc_amount = coalesce((item->>'btc_amount')::numeric, btc_amount),
          usd_amount = coalesce((item->>'usd_amount')::numeric, usd_amount),
          btc_price_at_transaction = coalesce((item->>'btc_price_at_transaction')::numeric, btc_price_at_transaction),
          receipt_note = coalesce(item->>'receipt_note', receipt_note),
          tax_category = coalesce(item->>'tax_category', tax_category),
          is_business_expense = coalesce((item->>'is_business_expense')::boolean, is_business_expense),
          updated_at = now()
        where id = existing_id and user_id = p_user;
        updated := updated + 1;
      end if;
    elsif fuzzy_id is not null then
      fuzzy := fuzzy || jsonb_build_array(jsonb_build_object(
        'existing_id', fuzzy_id,
        'title', entry_title,
        'amount', amt,
        'entry_day', entry_day_value,
        'external_id', ext,
        'reason', 'same amount and normalized title within 3 days'
      ));
    else
      would_insert := would_insert || jsonb_build_array(jsonb_build_object(
        'external_id', ext, 'title', entry_title, 'amount', amt, 'entry_day', entry_day_value, 'account_id', acc
      ));
      if not p_dry_run then
        business := null;
        if item ? 'is_business_expense' and item->>'is_business_expense' is not null then
          business := (item->>'is_business_expense')::boolean;
        end if;
        new_id := private.insert_ledger_entry(
          p_user, acc, entry_title, amt, entry_day_value,
          coalesce((item->>'is_credit')::boolean, false),
          coalesce(nullif(item->>'kind', ''), 'spend'),
          nullif(item->>'transfer_group_id', '')::uuid,
          item->>'category',
          item->>'notes',
          coalesce(nullif(item->>'source', ''), 'mcp'),
          business
        );
        update public.ledger_entries set
          external_id = ext,
          merchant_name = item->>'merchant_name',
          pending = coalesce((item->>'pending')::boolean, false),
          fee_amount = coalesce((item->>'fee_amount')::numeric, 0),
          btc_amount = (item->>'btc_amount')::numeric,
          usd_amount = (item->>'usd_amount')::numeric,
          btc_price_at_transaction = (item->>'btc_price_at_transaction')::numeric,
          receipt_note = item->>'receipt_note',
          tax_category = item->>'tax_category',
          import_batch_id = nullif(item->>'import_batch_id', '')::uuid
        where id = new_id;
        inserted := inserted + 1;
      end if;
    end if;
  end loop;

  return jsonb_build_object(
    'dry_run', p_dry_run,
    'inserted', inserted,
    'updated', updated,
    'would_insert', would_insert,
    'would_update', would_update,
    'fuzzy_duplicates', fuzzy
  );
end;
$$;

create or replace function public.batch_upsert_ledger_entries(
  p_entries jsonb,
  p_dry_run boolean default false
)
returns jsonb
language sql
security invoker
set search_path = ''
as $$
  select private.batch_upsert_ledger_entries_for(
    (select auth.uid()), p_entries, coalesce(p_dry_run, false)
  );
$$;

create or replace function public.set_reconciled(p_ids uuid[], p_is_reconciled boolean)
returns int
language plpgsql
security invoker
set search_path = ''
as $$
declare
  n int;
begin
  update public.ledger_entries
  set is_reconciled = p_is_reconciled,
      updated_at = now()
  where user_id = (select auth.uid())
    and id = any (p_ids);
  get diagnostics n = row_count;
  return n;
end;
$$;

create or replace function private.reconciliation_summary_for(
  p_user uuid,
  p_account uuid,
  p_statement_end date,
  p_statement_ending_balance numeric
)
returns jsonb
language plpgsql
stable
set search_path = ''
as $$
declare
  start_bal numeric;
  cleared numeric;
begin
  select starting_balance into start_bal
  from public.accounts
  where user_id = p_user and id = p_account;

  if start_bal is null then
    raise exception 'account_not_found' using errcode = 'P0001';
  end if;

  select coalesce(sum(case when is_credit then amount else -amount end), 0)
    into cleared
  from public.ledger_entries
  where user_id = p_user
    and account_id = p_account
    and is_reconciled = true
    and entry_day <= p_statement_end;

  cleared := start_bal + cleared;

  return jsonb_build_object(
    'account_id', p_account,
    'statement_end_day', p_statement_end,
    'statement_ending_balance', p_statement_ending_balance,
    'cleared_balance', cleared,
    'delta', p_statement_ending_balance - cleared,
    'balanced', abs(p_statement_ending_balance - cleared) < 0.01
  );
end;
$$;

create or replace function public.reconciliation_summary(
  p_account_id uuid,
  p_statement_end_day date,
  p_statement_ending_balance numeric
)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select private.reconciliation_summary_for(
    (select auth.uid()), p_account_id, p_statement_end_day, p_statement_ending_balance
  );
$$;

create or replace function public.list_transactions(payload jsonb)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  uid uuid := (select auth.uid());
  lim int := least(coalesce((payload->>'limit')::int, 50), 200);
  cursor_day date := nullif(split_part(coalesce(payload->>'cursor', ''), '|', 1), '')::date;
  cursor_id uuid := nullif(split_part(coalesce(payload->>'cursor', ''), '|', 2), '')::uuid;
  rows jsonb;
  last_row record;
begin
  with filtered as (
    select e.*, a.scope, a.name as account_name
    from public.ledger_entries e
    join public.accounts a on a.user_id = e.user_id and a.id = e.account_id
    where e.user_id = uid
      and (nullif(payload->>'scope', '') is null or payload->>'scope' = 'all' or a.scope = payload->>'scope')
      and (
        nullif(payload->>'account_id', '') is null
        or e.account_id = (payload->>'account_id')::uuid
      )
      and (
        payload->'account_ids' is null
        or jsonb_typeof(payload->'account_ids') <> 'array'
        or e.account_id in (select value::uuid from jsonb_array_elements_text(payload->'account_ids'))
      )
      and (nullif(payload->>'kind', '') is null or e.kind = payload->>'kind')
      and (nullif(payload->>'category', '') is null or e.category = payload->>'category')
      and (
        nullif(payload->>'merchant', '') is null
        or e.merchant_name ilike '%' || (payload->>'merchant') || '%'
        or e.title ilike '%' || (payload->>'merchant') || '%'
      )
      and (
        payload->>'is_business_expense' is null
        or e.is_business_expense = (payload->>'is_business_expense')::boolean
      )
      and (nullif(payload->>'tax_category', '') is null or e.tax_category = payload->>'tax_category')
      and (nullif(payload->>'min_amount', '') is null or e.amount >= (payload->>'min_amount')::numeric)
      and (nullif(payload->>'max_amount', '') is null or e.amount <= (payload->>'max_amount')::numeric)
      and (
        payload->>'is_reconciled' is null
        or e.is_reconciled = (payload->>'is_reconciled')::boolean
      )
      and (nullif(payload->>'start_day', '') is null or e.entry_day >= (payload->>'start_day')::date)
      and (nullif(payload->>'end_day', '') is null or e.entry_day < (payload->>'end_day')::date)
      and (
        nullif(payload->>'search', '') is null
        or e.title ilike '%' || (payload->>'search') || '%'
        or coalesce(e.merchant_name, '') ilike '%' || (payload->>'search') || '%'
        or coalesce(e.notes, '') ilike '%' || (payload->>'search') || '%'
      )
      and (
        cursor_day is null
        or (e.entry_day, e.id) < (cursor_day, cursor_id)
      )
    order by e.entry_day desc, e.id desc
    limit lim + 1
  )
  select coalesce(jsonb_agg(jsonb_build_object(
    'id', id,
    'account_id', account_id,
    'account_name', account_name,
    'scope', scope,
    'title', title,
    'merchant_name', merchant_name,
    'amount', amount,
    'entry_day', entry_day,
    'is_credit', is_credit,
    'kind', kind,
    'category', category,
    'tax_category', tax_category,
    'is_business_expense', is_business_expense,
    'is_reconciled', is_reconciled,
    'external_id', external_id,
    'source', source,
    'pending', pending,
    'notes', notes,
    'receipt_note', receipt_note,
    'updated_at', updated_at
  ) order by entry_day desc, id desc), '[]'::jsonb)
  into rows
  from (select * from filtered limit lim) page;

  select entry_day, id into last_row
  from (
    select e.entry_day, e.id
    from public.ledger_entries e
    where false
  ) empty;

  return jsonb_build_object(
    'transactions', coalesce(rows, '[]'::jsonb),
    'next_cursor', (
      select case when count(*) > lim then
        (jsonb_array_element(rows, lim - 1)->>'entry_day') || '|' || (jsonb_array_element(rows, lim - 1)->>'id')
      else null end
      from (
        select 1
        from public.ledger_entries e
        join public.accounts a on a.user_id = e.user_id and a.id = e.account_id
        where e.user_id = uid
        limit 1
      ) probe
    )
  );
end;
$$;

-- Cursor is derived from the page itself. Replace the probe above with a simpler wrapper.
create or replace function public.list_transactions(payload jsonb)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  uid uuid := (select auth.uid());
  lim int := least(coalesce((payload->>'limit')::int, 50), 200);
  cursor_day date := nullif(split_part(coalesce(payload->>'cursor', ''), '|', 1), '')::date;
  cursor_id uuid := nullif(split_part(coalesce(payload->>'cursor', ''), '|', 2), '')::uuid;
  page jsonb;
  extra int;
begin
  with filtered as (
    select e.*, a.scope, a.name as account_name
    from public.ledger_entries e
    join public.accounts a on a.user_id = e.user_id and a.id = e.account_id
    where e.user_id = uid
      and (nullif(payload->>'scope', '') is null or payload->>'scope' = 'all' or a.scope = payload->>'scope')
      and (nullif(payload->>'account_id', '') is null or e.account_id = (payload->>'account_id')::uuid)
      and (
        payload->'account_ids' is null
        or jsonb_typeof(payload->'account_ids') <> 'array'
        or e.account_id in (select value::uuid from jsonb_array_elements_text(payload->'account_ids'))
      )
      and (nullif(payload->>'kind', '') is null or e.kind = payload->>'kind')
      and (nullif(payload->>'category', '') is null or e.category = payload->>'category')
      and (
        nullif(payload->>'merchant', '') is null
        or coalesce(e.merchant_name, '') ilike '%' || (payload->>'merchant') || '%'
        or e.title ilike '%' || (payload->>'merchant') || '%'
      )
      and (payload->>'is_business_expense' is null or e.is_business_expense = (payload->>'is_business_expense')::boolean)
      and (nullif(payload->>'tax_category', '') is null or e.tax_category = payload->>'tax_category')
      and (nullif(payload->>'min_amount', '') is null or abs(e.amount) >= (payload->>'min_amount')::numeric)
      and (nullif(payload->>'max_amount', '') is null or abs(e.amount) <= (payload->>'max_amount')::numeric)
      and (payload->>'is_reconciled' is null or e.is_reconciled = (payload->>'is_reconciled')::boolean)
      and (nullif(payload->>'start_day', '') is null or e.entry_day >= (payload->>'start_day')::date)
      and (nullif(payload->>'end_day', '') is null or e.entry_day < (payload->>'end_day')::date)
      and (
        nullif(payload->>'search', '') is null
        or e.title ilike '%' || (payload->>'search') || '%'
        or coalesce(e.merchant_name, '') ilike '%' || (payload->>'search') || '%'
        or coalesce(e.notes, '') ilike '%' || (payload->>'search') || '%'
      )
      and (cursor_day is null or (e.entry_day, e.id) < (cursor_day, cursor_id))
    order by e.entry_day desc, e.id desc
    limit lim + 1
  ),
  numbered as (
    select *, row_number() over () as rn from filtered
  )
  select
    coalesce(jsonb_agg(jsonb_build_object(
      'id', id, 'account_id', account_id, 'account_name', account_name, 'scope', scope,
      'title', title, 'merchant_name', merchant_name, 'amount', amount, 'entry_day', entry_day,
      'is_credit', is_credit, 'kind', kind, 'category', category, 'tax_category', tax_category,
      'is_business_expense', is_business_expense, 'is_reconciled', is_reconciled,
      'external_id', external_id, 'source', source, 'pending', pending,
      'notes', notes, 'receipt_note', receipt_note, 'transfer_group_id', transfer_group_id,
      'btc_amount', btc_amount, 'usd_amount', usd_amount,
      'btc_price_at_transaction', btc_price_at_transaction, 'updated_at', updated_at
    ) order by entry_day desc, id desc), '[]'::jsonb),
    count(*) filter (where rn = lim + 1)
  into page, extra
  from numbered
  where rn <= lim;

  return jsonb_build_object(
    'transactions', coalesce(page, '[]'::jsonb),
    'next_cursor', case
      when extra > 0 and page is not null and jsonb_array_length(page) > 0 then
        (page->(jsonb_array_length(page) - 1)->>'entry_day') || '|' || (page->(jsonb_array_length(page) - 1)->>'id')
      else null
    end
  );
end;
$$;

create or replace function public.current_user_profile()
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  select jsonb_build_object('user_id', u.id, 'email', u.email)
  from auth.users u
  where u.id = (select auth.uid());
$$;

create or replace function public.sync_status()
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  uid uuid := (select auth.uid());
  accounts_n int;
  bills_n int;
  paychecks_n int;
  ledger_n int;
  categories_n int;
  batches_n int;
  empty_books boolean;
  profile jsonb;
begin
  select count(*) into accounts_n from public.accounts;
  select count(*) into bills_n from public.bills;
  select count(*) into paychecks_n from public.paychecks;
  select count(*) into ledger_n from public.ledger_entries;
  select count(*) into categories_n from public.categories;
  select count(*) into batches_n from public.import_batches;
  empty_books := accounts_n = 0 and bills_n = 0 and paychecks_n = 0 and ledger_n = 0;
  profile := public.current_user_profile();

  return jsonb_build_object(
    'user_id', uid,
    'email', profile->>'email',
    'time_zone', (select p.time_zone from public.profiles p where p.user_id = uid),
    'counts', jsonb_build_object(
      'accounts', accounts_n,
      'bills', bills_n,
      'paychecks', paychecks_n,
      'ledger_entries', ledger_n,
      'categories', categories_n,
      'import_batches', batches_n
    ),
    'last_write', jsonb_build_object(
      'accounts', (select max(updated_at) from public.accounts),
      'bills', (select max(updated_at) from public.bills),
      'paychecks', (select max(updated_at) from public.paychecks),
      'ledger_entries', (select max(updated_at) from public.ledger_entries),
      'categories', (select max(updated_at) from public.categories),
      'import_batches', (select max(updated_at) from public.import_batches)
    ),
    'empty', empty_books,
    'message', case when empty_books then
      'No ledger data is synced yet. Accounts, bills, income, and transactions are still only on the device until you upload them.'
    else null end
  );
end;
$$;

create or replace function private.token_hash(p_token text)
returns text
language sql
immutable
set search_path = ''
as $$
  select encode(extensions.digest(convert_to(p_token, 'utf8'), 'sha256'), 'hex');
$$;

create or replace function private.b64url_sha256(p_text text)
returns text
language sql
immutable
set search_path = ''
as $$
  select translate(
    rtrim(encode(extensions.digest(convert_to(p_text, 'utf8'), 'sha256'), 'base64'), '='),
    '+/',
    '-_'
  );
$$;

create or replace function public.mcp_consume_pair_code(
  p_code text,
  p_client_id text,
  p_redirect_uri text,
  p_code_challenge text,
  p_scopes text[]
)
returns text
language plpgsql
security definer
set search_path = ''
as $$
declare
  uid uuid;
  raw_code text;
  scopes text[];
begin
  if not exists (
    select 1 from public.oauth_clients c
    where c.client_id = p_client_id
      and p_redirect_uri = any (c.redirect_uris)
  ) then
    raise exception 'invalid_client' using errcode = 'P0001';
  end if;

  select user_id into uid
  from public.pair_codes
  where code = p_code
    and expires_at > now();

  if uid is null then
    raise exception 'invalid_pair_code' using errcode = 'P0001';
  end if;

  scopes := coalesce(p_scopes, array['ledger:read', 'ledger:write']);
  raw_code := encode(extensions.gen_random_bytes(32), 'hex');

  insert into public.oauth_codes (
    code_hash, client_id, user_id, redirect_uri, code_challenge, scopes, expires_at
  ) values (
    private.token_hash(raw_code), p_client_id, uid, p_redirect_uri,
    p_code_challenge, scopes, now() + interval '10 minutes'
  );

  delete from public.pair_codes where code = p_code;
  return raw_code;
end;
$$;

create or replace function public.mcp_exchange_code(
  p_code text,
  p_client_id text,
  p_redirect_uri text,
  p_code_verifier text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  row public.oauth_codes%rowtype;
  access_token text;
  refresh_token text;
  client_name text;
begin
  select * into row
  from public.oauth_codes
  where code_hash = private.token_hash(p_code)
    and client_id = p_client_id
    and redirect_uri = p_redirect_uri
    and expires_at > now();

  if row.code_hash is null then
    raise exception 'invalid_code' using errcode = 'P0001';
  end if;

  if row.code_challenge is distinct from private.b64url_sha256(p_code_verifier) then
    raise exception 'invalid_code_verifier' using errcode = 'P0001';
  end if;

  access_token := encode(extensions.gen_random_bytes(32), 'hex');
  refresh_token := encode(extensions.gen_random_bytes(32), 'hex');

  insert into public.oauth_tokens (
    token_hash, client_id, user_id, scopes, refresh_hash, expires_at
  ) values (
    private.token_hash(access_token), row.client_id, row.user_id, row.scopes,
    private.token_hash(refresh_token), now() + interval '30 days'
  );

  select c.client_name into client_name from public.oauth_clients c where c.client_id = row.client_id;

  insert into public.connected_agents (user_id, client_id, client_name, scopes)
  values (row.user_id, row.client_id, coalesce(client_name, 'Cursor'), row.scopes)
  on conflict (user_id, client_id) where revoked_at is null
  do update set scopes = excluded.scopes, client_name = excluded.client_name;

  delete from public.oauth_codes where code_hash = row.code_hash;

  return jsonb_build_object(
    'access_token', access_token,
    'refresh_token', refresh_token,
    'token_type', 'Bearer',
    'expires_in', 2592000,
    'scope', array_to_string(row.scopes, ' ')
  );
end;
$$;

create or replace function public.mcp_refresh_token(
  p_refresh_token text,
  p_client_id text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  row public.oauth_tokens%rowtype;
  access_token text;
  refresh_token text;
begin
  select * into row
  from public.oauth_tokens
  where refresh_hash = private.token_hash(p_refresh_token)
    and client_id = p_client_id
    and revoked_at is null
    and expires_at > now();

  if row.token_hash is null then
    raise exception 'invalid_refresh' using errcode = 'P0001';
  end if;

  update public.oauth_tokens set revoked_at = now() where token_hash = row.token_hash;

  access_token := encode(extensions.gen_random_bytes(32), 'hex');
  refresh_token := encode(extensions.gen_random_bytes(32), 'hex');

  insert into public.oauth_tokens (
    token_hash, client_id, user_id, scopes, refresh_hash, expires_at
  ) values (
    private.token_hash(access_token), row.client_id, row.user_id, row.scopes,
    private.token_hash(refresh_token), now() + interval '30 days'
  );

  return jsonb_build_object(
    'access_token', access_token,
    'refresh_token', refresh_token,
    'token_type', 'Bearer',
    'expires_in', 2592000,
    'scope', array_to_string(row.scopes, ' ')
  );
end;
$$;

create or replace function public.mcp_resolve_token(p_token text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  row public.oauth_tokens%rowtype;
begin
  select * into row
  from public.oauth_tokens
  where token_hash = private.token_hash(p_token)
    and revoked_at is null
    and expires_at > now();

  if row.token_hash is null then
    return null;
  end if;

  return jsonb_build_object(
    'user_id', row.user_id,
    'client_id', row.client_id,
    'scopes', to_jsonb(row.scopes)
  );
end;
$$;

create or replace function public.export_ledger()
returns jsonb
language sql
stable
set search_path = ''
as $$
  select jsonb_build_object(
    'profile', (
      select jsonb_build_object(
        'projection_window_days', p.projection_window_days,
        'time_zone', p.time_zone,
        'updated_at', p.updated_at
      )
      from public.profiles p
      where p.user_id = (select auth.uid())
    ),
    'accounts', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', a.id, 'name', a.name, 'type', a.type,
        'starting_balance', a.starting_balance::text,
        'is_hidden', a.is_hidden, 'currency', a.currency,
        'btc_display_format', a.btc_display_format,
        'fee_percentage', a.fee_percentage::text,
        'sort_order', a.sort_order,
        'reserve_balance', a.reserve_balance::text,
        'starting_balance_usd', a.starting_balance_usd::text,
        'starting_balance_btc_price', a.starting_balance_btc_price::text,
        'is_snapshot', a.is_snapshot,
        'snapshot_balance', a.snapshot_balance::text,
        'scope', a.scope, 'institution', a.institution, 'last4', a.last4,
        'plaid_account_id', a.plaid_account_id,
        'credit_limit', a.credit_limit::text,
        'statement_day', a.statement_day,
        'payment_due_day', a.payment_due_day,
        'aliases', to_jsonb(a.aliases),
        'created_at', a.created_at, 'updated_at', a.updated_at
      ))
      from public.accounts a
    ), '[]'::jsonb),
    'bills', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', b.id, 'name', b.name, 'amount', b.amount::text,
        'due_date', b.due_date, 'due_day', b.due_day,
        'is_paid', b.is_paid, 'paid_date', b.paid_date,
        'notes', b.notes, 'category', b.category,
        'auto_pay', b.auto_pay, 'payment_card', b.payment_card,
        'recurrence_type', b.recurrence_type,
        'recurrence_interval', b.recurrence_interval,
        'series_id', b.series_id, 'track_in_bitcoin', b.track_in_bitcoin,
        'account_id', b.account_id,
        'created_at', b.created_at, 'updated_at', b.updated_at
      ))
      from public.bills b
    ), '[]'::jsonb),
    'paychecks', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', p.id, 'name', p.name, 'amount', p.amount::text,
        'first_deposit_date', p.first_deposit_date,
        'first_deposit_day', p.first_deposit_day,
        'notes', p.notes, 'recurrence_type', p.recurrence_type,
        'recurrence_interval', p.recurrence_interval,
        'auto_reconcile', p.auto_reconcile, 'account_id', p.account_id,
        'created_at', p.created_at, 'updated_at', p.updated_at
      ))
      from public.paychecks p
    ), '[]'::jsonb),
    'ledger_entries', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', e.id, 'account_id', e.account_id, 'bill_id', e.bill_id,
        'title', e.title, 'amount', e.amount::text,
        'entry_date', e.entry_date, 'entry_day', e.entry_day,
        'notes', e.notes, 'is_credit', e.is_credit,
        'is_reconciled', e.is_reconciled, 'category', e.category,
        'entry_type', e.entry_type,
        'btc_amount', e.btc_amount::text,
        'usd_amount', e.usd_amount::text,
        'btc_price_at_transaction', e.btc_price_at_transaction::text,
        'fee_amount', e.fee_amount::text,
        'merchant_name', e.merchant_name, 'external_id', e.external_id,
        'source', e.source, 'import_batch_id', e.import_batch_id,
        'pending', e.pending, 'transfer_group_id', e.transfer_group_id,
        'kind', e.kind, 'is_business_expense', e.is_business_expense,
        'tax_category', e.tax_category, 'receipt_note', e.receipt_note,
        'created_at', e.created_at, 'updated_at', e.updated_at
      ))
      from public.ledger_entries e
    ), '[]'::jsonb),
    'categories', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', c.id, 'name', c.name, 'color', c.color,
        'is_default', c.is_default, 'created_at', c.created_at, 'updated_at', c.updated_at
      ))
      from public.categories c
    ), '[]'::jsonb),
    'import_batches', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', b.id, 'account_id', b.account_id, 'source', b.source,
        'file_name', b.file_name, 'period_start', b.period_start,
        'period_end', b.period_end,
        'statement_ending_balance', b.statement_ending_balance::text,
        'created_at', b.created_at, 'updated_at', b.updated_at
      ))
      from public.import_batches b
    ), '[]'::jsonb),
    'deletions', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', d.id, 'entity', d.entity, 'deleted_at', d.deleted_at
      ))
      from public.deletions d
    ), '[]'::jsonb)
  );
$$;

revoke all on function public.current_user_profile() from public, anon;
grant execute on function public.current_user_profile() to authenticated;

revoke all on function public.mcp_consume_pair_code(text, text, text, text, text[]) from public;
revoke all on function public.mcp_exchange_code(text, text, text, text) from public;
revoke all on function public.mcp_refresh_token(text, text) from public;
revoke all on function public.mcp_resolve_token(text) from public;
grant execute on function public.mcp_consume_pair_code(text, text, text, text, text[]) to anon, authenticated;
grant execute on function public.mcp_exchange_code(text, text, text, text) to anon, authenticated;
grant execute on function public.mcp_refresh_token(text, text) to anon, authenticated;
grant execute on function public.mcp_resolve_token(text) to anon, authenticated;

revoke all on all tables in schema public from anon;
revoke truncate, trigger, references on all tables in schema public from authenticated;

grant select, insert, update, delete on
  public.accounts, public.bills, public.paychecks, public.ledger_entries,
  public.deletions, public.categories, public.import_batches
to authenticated;

grant select, insert, update on public.profiles to authenticated;
grant select, insert, update, delete on public.pair_codes to authenticated;
grant select, update on public.connected_agents to authenticated;

alter default privileges for role postgres in schema public
  revoke select, insert, update, delete on tables from anon;

do $$
begin
  if exists (select 1 from pg_extension where extname = 'pg_graphql') then
    drop extension pg_graphql;
  end if;
end $$;

notify pgrst, 'reload schema';
