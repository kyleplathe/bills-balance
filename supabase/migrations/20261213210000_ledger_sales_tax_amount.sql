-- Match production: sales tax included in ledger amount.
-- null = unknown, 0 = exempt, a positive value is already part of amount.

alter table public.ledger_entries add column if not exists sales_tax_amount numeric(12,2);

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
          sales_tax_amount = case
            when item ? 'sales_tax_amount' then nullif(item->>'sales_tax_amount', '')::numeric
            else sales_tax_amount
          end,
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
          sales_tax_amount = case
            when item ? 'sales_tax_amount' then nullif(item->>'sales_tax_amount', '')::numeric
            else null
          end,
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
  has_more boolean;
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
  page_rows as (
    select * from filtered
    order by entry_day desc, id desc
    limit lim
  )
  select
    coalesce(jsonb_agg(jsonb_build_object(
      'id', id, 'account_id', account_id, 'account_name', account_name, 'scope', scope,
      'title', title, 'merchant_name', merchant_name, 'amount', amount,
      'sales_tax_amount', sales_tax_amount, 'entry_day', entry_day,
      'is_credit', is_credit, 'kind', kind, 'category', category, 'tax_category', tax_category,
      'is_business_expense', is_business_expense, 'is_reconciled', is_reconciled,
      'external_id', external_id, 'source', source, 'pending', pending,
      'notes', notes, 'receipt_note', receipt_note, 'transfer_group_id', transfer_group_id,
      'btc_amount', btc_amount, 'usd_amount', usd_amount,
      'btc_price_at_transaction', btc_price_at_transaction, 'updated_at', updated_at
    ) order by entry_day desc, id desc), '[]'::jsonb),
    (select count(*) from filtered) > lim
  into page, has_more
  from page_rows;

  return jsonb_build_object(
    'transactions', coalesce(page, '[]'::jsonb),
    'next_cursor', case
      when has_more and page is not null and jsonb_array_length(page) > 0 then
        (page->(jsonb_array_length(page) - 1)->>'entry_day') || '|' || (page->(jsonb_array_length(page) - 1)->>'id')
      else null
    end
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
        'sales_tax_amount', e.sales_tax_amount,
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
