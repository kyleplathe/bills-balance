-- Rolls back. Proves list_accounts sums rows past PostgREST's 1,000-row cap.
-- Run in the SQL editor after 20261213023000_list_accounts_balances.sql.
begin;
do $$
declare
  uid uuid;
  blaze uuid := gen_random_uuid();
  instakyle uuid := gen_random_uuid();
  empty_account uuid := gen_random_uuid();
  today date := (timezone('America/Chicago', now()))::date;
  result jsonb;
  blaze_row jsonb;
  insta_row jsonb;
  empty_row jsonb;
  capped numeric;
  capped_bills numeric;
  window_days int;
begin
  select user_id into uid from public.profiles limit 1;
  if uid is null then raise exception 'no profile'; end if;

  select coalesce(projection_window_days, 30) into window_days
  from public.profiles where user_id = uid;
  window_days := coalesce(window_days, 30);

  insert into public.accounts (id, user_id, name, type, scope, starting_balance, sort_order, aliases, updated_at)
  values
    (blaze, uid, 'Blaze balance fixture', 'checking', 'personal', 33.10, 0, '{}', now()),
    (instakyle, uid, 'Instakyle balance fixture', 'checking', 'business', -1312.00, 1, '{}', now()),
    (empty_account, uid, 'Empty balance fixture', 'checking', 'personal', 10, 2, '{}', now());

  -- 1,000 reconciled credits of $1, then a reconciled debit that only the full sum sees.
  insert into public.ledger_entries (
    id, user_id, account_id, title, amount, entry_date, entry_day,
    is_credit, is_reconciled, entry_type, kind, source, updated_at
  )
  select
    ('a11ce000-0000-4000-8000-' || lpad(to_hex(n), 12, '0'))::uuid,
    uid, blaze, 'YTD', 1,
    today::timestamp at time zone 'UTC', today,
    true, true, 'credit', 'income', 'manual', now()
  from generate_series(1, 1000) as n;

  insert into public.ledger_entries (
    id, user_id, account_id, title, amount, entry_date, entry_day,
    is_credit, is_reconciled, entry_type, kind, source, updated_at
  ) values (
    ('a11ce000-0000-4000-8000-' || lpad(to_hex(1001), 12, '0'))::uuid,
    uid, blaze, 'YTD adjustment', 717.49,
    today::timestamp at time zone 'UTC', today,
    false, true, 'debit', 'spend', 'manual', now()
  );

  -- 33.10 + 1000.00 - 717.49 = 315.61. The first 1,000 rows alone are 1,033.10.
  insert into public.ledger_entries (
    id, user_id, account_id, title, amount, entry_date, entry_day,
    is_credit, is_reconciled, entry_type, kind, source, updated_at
  ) values
    (gen_random_uuid(), uid, instakyle, 'Reconciled', 1829.07, today::timestamp at time zone 'UTC', today, true, true, 'credit', 'income', 'manual', now()),
    (gen_random_uuid(), uid, instakyle, 'Unposted', 93.09, today::timestamp at time zone 'UTC', today, false, false, 'debit', 'spend', 'manual', now());

  insert into public.bills (
    id, user_id, account_id, name, amount, due_date, due_day, is_paid,
    recurrence_type, recurrence_interval, created_at, updated_at
  )
  select
    ('b1110000-0000-4000-8000-' || lpad(to_hex(n), 12, '0'))::uuid,
    uid, blaze, 'Open bill', 0.01,
    today::timestamp at time zone 'UTC', today, false,
    'none', 0, now(), now()
  from generate_series(1, 1001) as n;

  insert into public.bills (
    id, user_id, account_id, name, amount, due_date, due_day, is_paid,
    recurrence_type, recurrence_interval, created_at, updated_at
  ) values
    (gen_random_uuid(), uid, blaze, 'Paid', 999, today::timestamp at time zone 'UTC', today, true, 'none', 0, now(), now()),
    (gen_random_uuid(), uid, blaze, 'Past', 50, (today - 1)::timestamp at time zone 'UTC', today - 1, false, 'none', 0, now(), now());

  if (select count(*) from public.ledger_entries where user_id = uid and account_id = blaze) <> 1001 then
    raise exception 'expected 1001 blaze ledger rows';
  end if;

  select coalesce(sum(case when is_credit then amount else -amount end), 0)
    into capped
  from (
    select amount, is_credit
    from public.ledger_entries
    where user_id = uid and account_id = blaze and is_reconciled
    order by id
    limit 1000
  ) page;
  if capped <> 1000 then
    raise exception 'first 1000 reconciled rows summed to %, expected 1000', capped;
  end if;

  select coalesce(sum(amount), 0)
    into capped_bills
  from (
    select amount
    from public.bills
    where user_id = uid and account_id = blaze and is_paid = false and due_day >= today
    order by id
    limit 1000
  ) page;
  if capped_bills <> 10.00 then
    raise exception 'first 1000 open bills summed to %, expected 10.00', capped_bills;
  end if;

  result := private.list_accounts_for(uid, 'America/Chicago');

  select elem into blaze_row
  from jsonb_array_elements(result) elem
  where (elem->>'id')::uuid = blaze;
  select elem into insta_row
  from jsonb_array_elements(result) elem
  where (elem->>'id')::uuid = instakyle;
  select elem into empty_row
  from jsonb_array_elements(result) elem
  where (elem->>'id')::uuid = empty_account;

  if blaze_row is null or insta_row is null or empty_row is null then
    raise exception 'missing fixture account in %', result;
  end if;
  if (blaze_row->>'cleared_balance')::numeric <> 315.61 then
    raise exception 'blaze cleared %, expected 315.61', blaze_row->>'cleared_balance';
  end if;
  if (blaze_row->>'current_balance')::numeric <> 315.61 then
    raise exception 'blaze current %, expected 315.61', blaze_row->>'current_balance';
  end if;
  if (blaze_row->>'available_balance')::numeric <> 305.60 then
    raise exception 'blaze available %, expected 305.60', blaze_row->>'available_balance';
  end if;
  if (blaze_row->>'projection_window_days')::int <> window_days then
    raise exception 'window %, expected %', blaze_row->>'projection_window_days', window_days;
  end if;
  if (insta_row->>'cleared_balance')::numeric <> 517.07 then
    raise exception 'instakyle cleared %, expected 517.07', insta_row->>'cleared_balance';
  end if;
  if (insta_row->>'current_balance')::numeric <> 423.98 then
    raise exception 'instakyle current %, expected 423.98', insta_row->>'current_balance';
  end if;
  if (insta_row->>'available_balance')::numeric <> 423.98 then
    raise exception 'instakyle available %, expected 423.98', insta_row->>'available_balance';
  end if;
  if (empty_row->>'cleared_balance')::numeric <> 10
     or (empty_row->>'current_balance')::numeric <> 10
     or (empty_row->>'available_balance')::numeric <> 10 then
    raise exception 'empty account balances %', empty_row;
  end if;
end $$;
rollback;
select (select count(*) from public.accounts) as accounts,
       (select count(*) from public.ledger_entries) as entries,
       (select count(*) from public.bills) as bills;
