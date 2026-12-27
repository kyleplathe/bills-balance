-- Permanent bill deletions and synchronized recurring-series markers.
begin;

lock table public.accounts, public.bills, public.deletions in share row exclusive mode;

create table public.bill_series_deletions (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null default auth.uid() references auth.users (id) on delete cascade,
  series_id uuid,
  bill_id uuid,
  due_day date not null,
  name text,
  amount numeric,
  deletion_type text not null check (deletion_type in ('skip_occurrence', 'end_series')),
  deleted_at timestamptz not null default now()
);

create index bill_series_deletions_user_series_idx
  on public.bill_series_deletions (user_id, series_id);
create index bill_series_deletions_user_bill_idx
  on public.bill_series_deletions (user_id, bill_id);

alter table public.bill_series_deletions enable row level security;

create policy bill_series_deletions_select on public.bill_series_deletions
  for select to authenticated
  using ((select auth.uid()) = user_id);
create policy bill_series_deletions_insert on public.bill_series_deletions
  for insert to authenticated
  with check ((select auth.uid()) = user_id);

revoke all on public.bill_series_deletions from public, anon, authenticated;
grant select, insert on public.bill_series_deletions to authenticated;
grant select, insert on public.bill_series_deletions to service_role;

-- Remember deleted bills so a marker uploaded after the live row was deleted
-- can still identify legacy bills and their matching orphan occurrences.
create table private.deleted_bill_details (
  user_id uuid not null references auth.users (id) on delete cascade,
  bill_id uuid not null,
  series_id uuid,
  name text,
  amount numeric,
  recurrence_type text,
  primary key (user_id, bill_id)
);
alter table private.deleted_bill_details enable row level security;
revoke all on private.deleted_bill_details from public, anon, authenticated;

-- Legacy aliases connect bill IDs and series IDs, and one upload can contain
-- several series. A single per-user lock serializes every series of that user
-- without introducing an ordering between aliases.
create function private.lock_bill_user(p_user uuid)
returns void
language plpgsql
set search_path = ''
as $$
begin
  if p_user is not null then
    perform pg_advisory_xact_lock(hashtextextended('bill-series:' || p_user::text, 0));
  end if;
end;
$$;

-- Statement triggers run before UPDATE or DELETE locks individual rows.
create function private.lock_bill_statement()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  perform private.lock_bill_user((select auth.uid()));
  return null;
end;
$$;

create trigger a_lock_bills
  before insert or update or delete on public.bills
  for each statement execute function private.lock_bill_statement();

create trigger a_lock_bill_series_deletions
  before insert on public.bill_series_deletions
  for each statement execute function private.lock_bill_statement();

-- Deleting an account updates bills through the foreign key.
create trigger a_lock_account_bills
  before delete on public.accounts
  for each statement execute function private.lock_bill_statement();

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

  if entity_name = 'bill' then
    perform private.lock_bill_user(new.user_id);
    if exists (
      select 1
      from public.deletions d
      where d.user_id = new.user_id
        and d.id = new.id
        and d.entity = 'bill'
    ) then
      raise exception 'bill_deleted'
        using errcode = 'BD001', detail = new.id::text;
    end if;
    if tg_op = 'UPDATE' then
      if old.id is distinct from new.id or old.user_id is distinct from new.user_id then
        raise exception 'bill_identity_immutable' using errcode = '23514';
      end if;
    end if;
  end if;

  if tg_op = 'UPDATE' and new.updated_at < old.updated_at then
    raise exception 'stale_write' using errcode = 'P0001';
  end if;

  if entity_name is not null and entity_name <> 'bill' then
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

create function private.bill_user_exists(p_user uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists(select 1 from auth.users u where u.id = p_user);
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

  if entity_name = 'bill' then
    -- The parent user is already gone during a cascading account removal.
    if not private.bill_user_exists(old.user_id) then
      return old;
    end if;
    perform private.lock_bill_user(old.user_id);
    insert into public.deletions (id, user_id, entity, deleted_at)
    values (old.id, old.user_id, entity_name, greatest(now(), old.updated_at))
    on conflict (user_id, entity, id)
    do update set deleted_at = greatest(public.deletions.deleted_at, excluded.deleted_at);
    return old;
  end if;

  insert into public.deletions (id, user_id, entity, deleted_at)
  values (old.id, old.user_id, entity_name, now())
  on conflict (user_id, entity, id)
  do update set deleted_at = excluded.deleted_at;

  return old;
end;
$$;

create function private.remember_deleted_bill()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if exists (select 1 from auth.users u where u.id = old.user_id) then
    insert into private.deleted_bill_details (user_id, bill_id, series_id, name, amount, recurrence_type)
    values (old.user_id, old.id, old.series_id, old.name, old.amount, old.recurrence_type)
    on conflict (user_id, bill_id) do nothing;
  end if;
  return old;
end;
$$;

create trigger z_remember_deleted_bills
  before delete on public.bills
  for each row execute function private.remember_deleted_bill();

create function private.preserve_bill_tombstone()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  existing_deleted_at timestamptz;
begin
  if tg_op = 'DELETE' then
    if old.entity = 'bill' then
      -- Removing an account from auth.users still removes all of its data.
      if not exists (select 1 from auth.users u where u.id = old.user_id) then
        return old;
      end if;
      return null;
    end if;
    return old;
  end if;

  if tg_op = 'UPDATE' and old.entity = 'bill' then
    if new.entity is distinct from old.entity
       or new.id is distinct from old.id
       or new.user_id is distinct from old.user_id then
      raise exception 'bill_deleted' using errcode = 'BD001', detail = old.id::text;
    end if;
    new.deleted_at := greatest(old.deleted_at, new.deleted_at);
    return new;
  end if;

  if new.entity = 'bill' then
    perform private.lock_bill_user(new.user_id);
    select d.deleted_at into existing_deleted_at
    from public.deletions d
    where d.user_id = new.user_id and d.entity = 'bill' and d.id = new.id;

    if found then
      new.deleted_at := greatest(existing_deleted_at, new.deleted_at);
    else
      -- A client-only tombstone must not be older than the server's receipt.
      new.deleted_at := greatest(new.deleted_at, now());
    end if;
  end if;
  return new;
end;
$$;

create trigger a_preserve_bill_tombstone
  before insert or update or delete on public.deletions
  for each row execute function private.preserve_bill_tombstone();

-- Every marker connects its original bill ID to the series assigned to it.
create function private.bill_series_aliases(p_user uuid, p_seeds uuid[])
returns uuid[]
language sql
stable
set search_path = ''
as $$
  with recursive aliases(id) as (
    select s.id from unnest(p_seeds) as s(id) where s.id is not null
    union
    select next.id
    from aliases a
    join public.bill_series_deletions m
      on m.user_id = p_user
     and (m.series_id = a.id or m.bill_id = a.id)
    cross join lateral (values (m.series_id), (m.bill_id)) as next(id)
    where next.id is not null
  )
  select coalesce(array_agg(id), array[]::uuid[]) from aliases;
$$;

create function private.bill_calendar_day(p_user uuid, p_day date, p_date timestamptz)
returns date
language plpgsql
stable
set search_path = ''
as $$
declare
  zone text;
begin
  if p_day is not null then
    return p_day;
  end if;
  if p_date is null then
    return null;
  end if;
  select p.time_zone into zone from public.profiles p where p.user_id = p_user;
  begin
    return (p_date at time zone coalesce(nullif(zone, ''), 'America/Chicago'))::date;
  exception when invalid_parameter_value then
    return (p_date at time zone 'UTC')::date;
  end;
end;
$$;

create function private.guard_bill_series()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
  existing public.bills%rowtype;
  has_existing boolean := false;
  aliases uuid[];
  marker public.bill_series_deletions%rowtype;
  bill_day date;
  preserved boolean;
begin
  perform private.lock_bill_user(new.user_id);

  if not exists (
    select 1 from public.bill_series_deletions m where m.user_id = new.user_id
  ) then
    return new;
  end if;

  if tg_op = 'UPDATE' then
    existing := old;
    has_existing := true;
  else
    -- Upserts fire BEFORE INSERT triggers even when the bill already exists.
    select b.* into existing
    from public.bills b
    where b.user_id = new.user_id and b.id = new.id;
    has_existing := found;
  end if;

  aliases := private.bill_series_aliases(
    new.user_id,
    array[coalesce(new.series_id, new.id)]
  );

  -- Clearing or changing the series of an existing bill must not bypass a marker.
  if has_existing then
    aliases := aliases || private.bill_series_aliases(
      new.user_id,
      array[coalesce(existing.series_id, existing.id)]
    );
  end if;

  bill_day := private.bill_calendar_day(new.user_id, new.due_day, new.due_date);

  for marker in
    select m.*
    from public.bill_series_deletions m
    where m.user_id = new.user_id
      and (
        coalesce(m.series_id, m.bill_id) = any (aliases)
        or m.bill_id = any (aliases)
      )
    order by case m.deletion_type when 'end_series' then 0 else 1 end, m.due_day, m.id
  loop
    preserved := has_existing
      and existing.is_paid
      and new.is_paid
      and private.bill_calendar_day(existing.user_id, existing.due_day, existing.due_date)
          is not distinct from bill_day;

    if marker.deletion_type = 'end_series' then
      if bill_day is null or bill_day >= marker.due_day then
        if preserved and new.recurrence_type = 'none' then
          continue;
        end if;
        raise exception 'bill_series_ended'
          using errcode = 'BD003', detail = new.id::text;
      elsif new.recurrence_type is distinct from 'none' then
        -- Preserve earlier occurrences while preventing a stale device from
        -- restarting the series. Rejecting this write would make the client
        -- discard an earlier bill that should remain.
        new.recurrence_type := 'none';
        new.recurrence_interval := 0;
      end if;
    elsif marker.deletion_type = 'skip_occurrence' then
      if bill_day is null or bill_day = marker.due_day then
        if preserved then
          continue;
        end if;
        raise exception 'bill_occurrence_skipped'
          using errcode = 'BD002', detail = new.id::text;
      end if;
    end if;
  end loop;

  return new;
end;
$$;

create trigger a_series_bills
  before insert or update on public.bills
  for each row execute function private.guard_bill_series();

create function private.prepare_bill_series_deletion()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  source_name text;
  source_amount numeric;
begin
  perform private.lock_bill_user(new.user_id);

  if new.bill_id is not null and (new.name is null or new.amount is null) then
    select b.name, b.amount into source_name, source_amount
    from public.bills b
    where b.user_id = new.user_id and b.id = new.bill_id;
    if not found then
      select d.name, d.amount into source_name, source_amount
      from private.deleted_bill_details d
      where d.user_id = new.user_id and d.bill_id = new.bill_id;
    end if;
    new.name := coalesce(new.name, source_name);
    new.amount := coalesce(new.amount, source_amount);
  end if;
  return new;
end;
$$;

create trigger a_prepare_bill_series_deletions
  before insert on public.bill_series_deletions
  for each row execute function private.prepare_bill_series_deletion();

create function private.apply_bill_series_deletion()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  source_found boolean := false;
  source_series uuid;
  source_recurrence text;
  is_legacy boolean := false;
  expand boolean := false;
  assigned uuid;
  aliases uuid[];
  orphan record;
  b public.bills%rowtype;
  bill_day date;
  previous_mode text;
  mode text;
begin
  perform private.lock_bill_user(new.user_id);
  mode := coalesce(current_setting('bills_balance.marker_mode', true), '');
  assigned := coalesce(new.series_id, new.bill_id);

  if mode not in ('derived', 'backfill') and new.bill_id is not null then
    select src.series_id, src.recurrence_type into source_series, source_recurrence
    from public.bills src
    where src.user_id = new.user_id and src.id = new.bill_id;
    source_found := found;

    if not source_found then
      select d.series_id, d.recurrence_type into source_series, source_recurrence
      from private.deleted_bill_details d
      where d.user_id = new.user_id and d.bill_id = new.bill_id;
      source_found := found;
    end if;

    if mode = 'legacy' then
      is_legacy := true;
    elsif source_found then
      is_legacy := source_series is null;
    else
      is_legacy := new.series_id is null or new.series_id = new.bill_id;
    end if;

    if is_legacy then
      -- A deleted one-time bill does not identify a recurring legacy group.
      expand := not (
        new.deletion_type = 'skip_occurrence'
        and source_found
        and coalesce(source_recurrence, 'none') = 'none'
      );
    elsif new.deletion_type = 'end_series' then
      -- Ending a known series also stops matching legacy orphans, as the app
      -- previously did locally. Explicitly separate series are never matched.
      expand := true;
    end if;
  end if;

  if expand and assigned is not null and new.name is not null and new.amount is not null then
    aliases := private.bill_series_aliases(new.user_id, array[assigned, new.bill_id]);
    previous_mode := mode;
    perform set_config('bills_balance.marker_mode', 'derived', true);

    for orphan in
      select o.id
      from public.bills o
      where o.user_id = new.user_id
        and o.series_id is null
        and o.id is distinct from new.bill_id
        and o.name = new.name
        and o.amount = new.amount
        and o.recurrence_type <> 'none'
      order by o.id
    loop
      -- Do not attach an orphan that already belongs to another mapped series.
      if not (orphan.id = any (aliases)) and exists (
        select 1 from public.bill_series_deletions m
        where m.user_id = new.user_id
          and (m.bill_id = orphan.id or m.series_id = orphan.id)
      ) then
        continue;
      end if;

      if not exists (
        select 1 from public.bill_series_deletions m
        where m.user_id = new.user_id
          and m.bill_id = orphan.id
          and m.series_id is not distinct from assigned
          and m.deletion_type = new.deletion_type
          and m.due_day = new.due_day
      ) then
        insert into public.bill_series_deletions
          (user_id, series_id, bill_id, due_day, name, amount, deletion_type, deleted_at)
        values
          (new.user_id, assigned, orphan.id, new.due_day, new.name, new.amount,
           new.deletion_type, new.deleted_at);
      end if;
    end loop;

    perform set_config('bills_balance.marker_mode', previous_mode, true);
  end if;

  aliases := private.bill_series_aliases(new.user_id, array[assigned, new.bill_id]);

  for b in
    select x.*
    from public.bills x
    where x.user_id = new.user_id
      and coalesce(x.series_id, x.id) = any (aliases)
    order by x.id
    for update
  loop
    bill_day := private.bill_calendar_day(b.user_id, b.due_day, b.due_date);

    if new.deletion_type = 'skip_occurrence' then
      if bill_day = new.due_day and not b.is_paid then
        delete from public.bills x where x.user_id = new.user_id and x.id = b.id and not x.is_paid;
      end if;
    else
      if bill_day >= new.due_day and not b.is_paid then
        delete from public.bills x where x.user_id = new.user_id and x.id = b.id and not x.is_paid;
      elsif b.recurrence_type <> 'none'
         or b.recurrence_interval <> 0
         or mode = 'end_rpc' then
        update public.bills x
        set recurrence_type = 'none',
            recurrence_interval = 0,
            updated_at = greatest(clock_timestamp(), x.updated_at + interval '1 microsecond')
        where x.user_id = new.user_id and x.id = b.id;
      end if;
    end if;
  end loop;

  return null;
end;
$$;

create trigger b_apply_bill_series_deletions
  after insert on public.bill_series_deletions
  for each row execute function private.apply_bill_series_deletion();

create function private.preserve_bill_series_deletion()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if tg_op = 'DELETE'
     and not exists (select 1 from auth.users u where u.id = old.user_id) then
    return old;
  end if;
  raise exception 'bill_series_deletion_permanent' using errcode = '23514';
end;
$$;

create trigger a_preserve_bill_series_deletions
  before update or delete on public.bill_series_deletions
  for each row execute function private.preserve_bill_series_deletion();

create function private.delete_bill_with_marker(
  p_bill_id uuid,
  p_expected_updated_at timestamptz,
  p_deletion_type text
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  uid uuid := (select auth.uid());
  b public.bills%rowtype;
  assigned uuid;
  bill_day date;
  marker_id uuid := gen_random_uuid();
  before_ids uuid[];
  deleted_ids uuid[];
  previous_mode text;
  mode text;
begin
  if uid is null then
    raise exception 'not_authenticated' using errcode = '42501';
  end if;
  if p_deletion_type not in ('skip_occurrence', 'end_series') or p_deletion_type is null then
    raise exception 'invalid_deletion_type' using errcode = '22023';
  end if;

  perform private.lock_bill_user(uid);

  select x.* into b
  from public.bills x
  where x.user_id = uid and x.id = p_bill_id
  for update;

  if not found then
    raise exception 'bill_not_found' using errcode = 'P0002';
  end if;

  if p_expected_updated_at is not null
     and b.updated_at is distinct from p_expected_updated_at then
    raise exception 'stale_write' using errcode = 'P0001';
  end if;

  if p_deletion_type = 'skip_occurrence' and b.is_paid then
    raise exception 'paid_bill_preserved'
      using errcode = '22023', detail = b.id::text;
  end if;

  bill_day := private.bill_calendar_day(uid, b.due_day, b.due_date);
  if bill_day is null then
    raise exception 'bill_due_day_required' using errcode = '22023';
  end if;

  select coalesce(array_agg(x.id), array[]::uuid[]) into before_ids
  from public.bills x where x.user_id = uid;

  -- Record a skip marker tied only to this one-time bill.
  if p_deletion_type = 'skip_occurrence'
     and b.recurrence_type = 'none'
     and b.series_id is null then
    previous_mode := coalesce(current_setting('bills_balance.marker_mode', true), '');
    perform set_config('bills_balance.marker_mode', 'derived', true);
    insert into public.bill_series_deletions
      (id, user_id, series_id, bill_id, due_day, name, amount, deletion_type)
    values
      (marker_id, uid, null, b.id, bill_day, b.name, b.amount, 'skip_occurrence');
    perform set_config('bills_balance.marker_mode', previous_mode, true);
    delete from public.bills x where x.user_id = uid and x.id = b.id;
    return jsonb_build_object(
      'deletion_type', 'skip_occurrence',
      'bill_id', b.id,
      'series_id', null,
      'due_day', bill_day,
      'marker_id', marker_id,
      'deleted_bill_ids', jsonb_build_array(b.id),
      'preserved_paid', false
    );
  end if;

  assigned := b.series_id;
  if assigned is null then
    select m.series_id into assigned
    from public.bill_series_deletions m
    where m.user_id = uid and m.bill_id = b.id and m.series_id is not null
    order by m.deleted_at, m.id
    limit 1;
    assigned := coalesce(assigned, b.id);

    -- Give the legacy bill a series before recording its deletion.
    update public.bills x
    set series_id = assigned
    where x.user_id = uid and x.id = b.id;
  end if;

  previous_mode := coalesce(current_setting('bills_balance.marker_mode', true), '');
  mode := case when b.series_id is null then 'legacy'
               when p_deletion_type = 'end_series' then 'end_rpc'
               else '' end;
  perform set_config('bills_balance.marker_mode', mode, true);

  insert into public.bill_series_deletions
    (id, user_id, series_id, bill_id, due_day, name, amount, deletion_type)
  values
    (marker_id, uid, assigned, b.id, bill_day, b.name, b.amount, p_deletion_type);

  perform set_config('bills_balance.marker_mode', previous_mode, true);

  if p_deletion_type = 'end_series' and b.series_id is null then
    -- The legacy marker path stops recurring rows. Touch any remaining earlier
    -- rows that were already nonrecurring so every earlier row gets a new version.
    update public.bills x
    set recurrence_type = 'none',
        recurrence_interval = 0,
        updated_at = greatest(clock_timestamp(), x.updated_at + interval '1 microsecond')
    where x.user_id = uid
      and coalesce(x.series_id, x.id) = any (
        private.bill_series_aliases(uid, array[assigned, b.id])
      )
      and private.bill_calendar_day(uid, x.due_day, x.due_date) < bill_day
      and x.updated_at < transaction_timestamp();
  end if;

  select coalesce(array_agg(i.id), array[]::uuid[]) into deleted_ids
  from unnest(before_ids) as i(id)
  where not exists (
    select 1 from public.bills x where x.user_id = uid and x.id = i.id
  );

  return jsonb_build_object(
    'deletion_type', p_deletion_type,
    'bill_id', b.id,
    'series_id', assigned,
    'due_day', bill_day,
    'marker_id', marker_id,
    'deleted_bill_ids', to_jsonb(deleted_ids),
    'preserved_paid', b.is_paid
  );
end;
$$;

create function public.end_bill_series(
  p_bill_id uuid,
  p_expected_updated_at timestamptz default null
)
returns jsonb
language sql
security invoker
set search_path = ''
as $$
  select private.delete_bill_with_marker(p_bill_id, p_expected_updated_at, 'end_series');
$$;

create function public.skip_bill_occurrence(
  p_bill_id uuid,
  p_expected_updated_at timestamptz default null
)
returns jsonb
language sql
security invoker
set search_path = ''
as $$
  select private.delete_bill_with_marker(p_bill_id, p_expected_updated_at, 'skip_occurrence');
$$;

revoke all on function private.bill_user_exists(uuid) from public, anon;
grant execute on function private.bill_user_exists(uuid) to authenticated, service_role;
revoke all on function private.lock_bill_user(uuid) from public, anon;
revoke all on function private.lock_bill_statement() from public, anon;
revoke all on function private.remember_deleted_bill() from public, anon, authenticated;
revoke all on function private.preserve_bill_tombstone() from public, anon, authenticated;
revoke all on function private.bill_series_aliases(uuid, uuid[]) from public, anon;
revoke all on function private.bill_calendar_day(uuid, date, timestamptz) from public, anon;
revoke all on function private.guard_bill_series() from public, anon;
revoke all on function private.prepare_bill_series_deletion() from public, anon, authenticated;
revoke all on function private.apply_bill_series_deletion() from public, anon, authenticated;
revoke all on function private.preserve_bill_series_deletion() from public, anon, authenticated;
revoke all on function private.delete_bill_with_marker(uuid, timestamptz, text) from public, anon;

grant execute on function private.lock_bill_user(uuid) to authenticated, service_role;
grant execute on function private.lock_bill_statement() to authenticated, service_role;
grant execute on function private.bill_series_aliases(uuid, uuid[]) to authenticated, service_role;
grant execute on function private.bill_calendar_day(uuid, date, timestamptz) to authenticated, service_role;
grant execute on function private.guard_bill_series() to authenticated, service_role;
grant execute on function private.delete_bill_with_marker(uuid, timestamptz, text) to authenticated;

revoke all on function public.end_bill_series(uuid, timestamptz) from public, anon;
revoke all on function public.skip_bill_occurrence(uuid, timestamptz) from public, anon;
grant execute on function public.end_bill_series(uuid, timestamptz) to authenticated;
grant execute on function public.skip_bill_occurrence(uuid, timestamptz) to authenticated;

-- Backfill only the two series identified by the user. A fresh database has
-- neither series, so this inserts nothing.
do $$
declare
  target record;
begin
  perform set_config('bills_balance.marker_mode', 'backfill', true);
  for target in
    select distinct on (b.user_id, b.series_id)
      b.user_id, b.series_id, b.name, b.amount, t.cutoff
    from public.bills b
    join (values
      ('5240a2d1-a665-4a8d-9f13-aa9081209dbe'::uuid, date '2027-01-16'),
      ('b16a15e2-0b41-415e-a62e-36a1476eeda1'::uuid, date '2027-01-07')
    ) as t(series_id, cutoff) on t.series_id = b.series_id
    order by b.user_id, b.series_id, b.due_day desc nulls last, b.id
  loop
    perform private.lock_bill_user(target.user_id);
    if not exists (
      select 1 from public.bill_series_deletions m
      where m.user_id = target.user_id
        and m.series_id = target.series_id
        and m.deletion_type = 'end_series'
        and m.due_day = target.cutoff
    ) then
      insert into public.bill_series_deletions
        (user_id, series_id, bill_id, due_day, name, amount, deletion_type)
      values
        (target.user_id, target.series_id, null, target.cutoff,
         target.name, target.amount, 'end_series');
    end if;

    -- Map retained bills too, in case a stale device uploads one without its series.
    insert into public.bill_series_deletions
      (user_id, series_id, bill_id, due_day, name, amount, deletion_type)
    select b.user_id, b.series_id, b.id, target.cutoff, b.name, b.amount, 'end_series'
    from public.bills b
    where b.user_id = target.user_id
      and b.series_id = target.series_id
      and not exists (
        select 1 from public.bill_series_deletions m
        where m.user_id = b.user_id and m.bill_id = b.id
          and m.deletion_type = 'end_series' and m.due_day = target.cutoff
      )
    order by b.id;
  end loop;
  perform set_config('bills_balance.marker_mode', '', true);
end;
$$;

notify pgrst, 'reload schema';
commit;
