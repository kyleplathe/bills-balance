-- Minimal local schema matching the existing bill synchronization tables.
do $$ begin
 if not exists(select 1 from pg_roles where rolname='anon') then create role anon nologin; end if;
 if not exists(select 1 from pg_roles where rolname='authenticated') then create role authenticated nologin; end if;
 if not exists(select 1 from pg_roles where rolname='service_role') then create role service_role nologin bypassrls; end if;
end $$;
create schema auth;
create schema private;
grant usage on schema public, auth, private to anon, authenticated, service_role;
create table auth.users (id uuid primary key);
create function auth.uid() returns uuid language sql stable as $$
 select coalesce(nullif(current_setting('request.jwt.claim.sub', true), ''),
 (nullif(current_setting('request.jwt.claims', true), '')::jsonb ->> 'sub'))::uuid
$$;
create table public.profiles (user_id uuid primary key references auth.users(id) on delete cascade, time_zone text not null default 'America/Chicago');
create table public.accounts (
 id uuid primary key, user_id uuid not null references auth.users(id) on delete cascade,
 name text, starting_balance numeric default 0, updated_at timestamptz not null default now(),
 unique(user_id,id)
);
create table public.bills (
 id uuid primary key,
 user_id uuid not null references auth.users(id) on delete cascade,
 name text not null,
 amount numeric not null default 0,
 due_date timestamptz,
 due_day date,
 is_paid boolean not null default false,
 paid_date timestamptz,
 notes text,
 category text,
 auto_pay boolean not null default false,
 payment_card text,
 recurrence_type text not null default 'none',
 recurrence_interval smallint not null default 0,
 series_id uuid,
 track_in_bitcoin boolean not null default false,
 account_id uuid,
 created_at timestamptz not null default now(),
 updated_at timestamptz not null default now(),
 unique(user_id,id),
 foreign key(user_id,account_id) references public.accounts(user_id,id) on delete set null(account_id)
);
create table public.ledger_entries (
 id uuid primary key,
 user_id uuid not null references auth.users(id) on delete cascade,
 account_id uuid,
 bill_id uuid,
 amount numeric not null,
 updated_at timestamptz not null default now(),
 foreign key(user_id,account_id) references public.accounts(user_id,id) on delete cascade,
 foreign key(user_id,bill_id) references public.bills(user_id,id) on delete set null(bill_id)
);
create table public.deletions (
 id uuid not null,
 user_id uuid not null references auth.users(id) on delete cascade,
 entity text not null check(entity in ('account','bill','ledger_entry','paycheck','category','import_batch')),
 deleted_at timestamptz not null default now(),
 primary key(user_id,entity,id)
);
grant select,insert,update,delete on public.profiles,public.accounts,public.bills,public.ledger_entries,public.deletions to authenticated,service_role;
alter table public.profiles enable row level security;
alter table public.accounts enable row level security;
alter table public.bills enable row level security;
alter table public.ledger_entries enable row level security;
alter table public.deletions enable row level security;
create policy p on public.profiles to authenticated using(user_id=(select auth.uid())) with check(user_id=(select auth.uid()));
create policy p on public.accounts to authenticated using(user_id=(select auth.uid())) with check(user_id=(select auth.uid()));
create policy p on public.bills to authenticated using(user_id=(select auth.uid())) with check(user_id=(select auth.uid()));
create policy p on public.ledger_entries to authenticated using(user_id=(select auth.uid())) with check(user_id=(select auth.uid()));
create policy p on public.deletions to authenticated using(user_id=(select auth.uid())) with check(user_id=(select auth.uid()));
alter default privileges in schema public grant all on tables to anon, authenticated, service_role;
CREATE OR REPLACE FUNCTION private.guard_row()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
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
$function$
;
CREATE OR REPLACE FUNCTION private.record_deletion()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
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
$function$
;
CREATE OR REPLACE FUNCTION private.reject_bad_recurrence()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare
  allowed text[] := array[
    'none', 'daily', 'weekly', 'biweekly', 'monthly',
    'bimonthly', 'quarterly', 'semiannually', 'yearly'
  ];
begin
  if new.recurrence_type is null or not (new.recurrence_type = any (allowed)) then
    raise exception 'invalid_recurrence' using errcode = 'P0001';
  end if;

  if new.recurrence_type = 'none' then
    if new.recurrence_interval < 0 then
      raise exception 'invalid_recurrence' using errcode = 'P0001';
    end if;
  elsif new.recurrence_interval < 1 then
    raise exception 'invalid_recurrence' using errcode = 'P0001';
  end if;

  return new;
end;
$function$
;
CREATE OR REPLACE FUNCTION private.reject_duplicate_bill()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
begin
  if new.due_day is null then
    return new;
  end if;

  if exists (
    select 1
    from public.bills b
    where b.user_id = new.user_id
      and b.id <> new.id
      and b.due_day = new.due_day
      and (
        (new.series_id is not null and b.series_id = new.series_id)
        or (b.name = new.name and abs(b.amount - new.amount) < 0.01)
      )
  ) then
    raise exception 'duplicate_bill' using errcode = 'P0001';
  end if;

  return new;
end;
$function$
;

create trigger a_guard_bills before insert or update on public.bills for each row execute function private.guard_row();
create trigger b_duplicate_bills before insert or update on public.bills for each row execute function private.reject_duplicate_bill();
create trigger c_recurrence_bills before insert or update on public.bills for each row execute function private.reject_bad_recurrence();
create trigger z_tombstone_bills before delete on public.bills for each row execute function private.record_deletion();
create trigger a_guard_accounts before insert or update on public.accounts for each row execute function private.guard_row();
create trigger z_tombstone_accounts before delete on public.accounts for each row execute function private.record_deletion();
create trigger a_guard_ledger_entries before insert or update on public.ledger_entries for each row execute function private.guard_row();
create trigger z_tombstone_ledger_entries before delete on public.ledger_entries for each row execute function private.record_deletion();
