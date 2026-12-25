-- Rolls back. Proves an account with bills, paychecks, and ledger rows can be deleted,
-- and that bills/paychecks keep user_id while account_id is cleared.
begin;
do $$
declare
  uid uuid;
  account_id uuid := gen_random_uuid();
  bill_id uuid := gen_random_uuid();
  paycheck_id uuid := gen_random_uuid();
  entry_id uuid := gen_random_uuid();
  leftover_bill uuid;
  leftover_paycheck uuid;
  leftover_entry uuid;
  bill_user uuid;
  paycheck_user uuid;
  bill_account uuid;
  paycheck_account uuid;
begin
  select user_id into uid from public.profiles limit 1;
  if uid is null then raise exception 'no profile'; end if;

  insert into public.accounts (id, user_id, name, type, starting_balance, updated_at)
  values (account_id, uid, 'Delete FK Checking', 'checking', 0, now());

  insert into public.bills (
    id, user_id, account_id, name, amount, due_date, due_day, is_paid,
    recurrence_type, recurrence_interval, updated_at
  ) values (
    bill_id, uid, account_id, 'Rent', 10, now(), current_date, false,
    'none', 0, now()
  );

  insert into public.paychecks (
    id, user_id, account_id, name, amount, first_deposit_date, first_deposit_day,
    recurrence_type, recurrence_interval, updated_at
  ) values (
    paycheck_id, uid, account_id, 'Pay', 20, now(), current_date,
    'monthly', 1, now()
  );

  insert into public.ledger_entries (
    id, user_id, account_id, bill_id, title, amount, entry_date, entry_day,
    is_credit, kind, source, updated_at
  ) values (
    entry_id, uid, account_id, bill_id, 'Rent paid', 10, now(), current_date,
    false, 'spend', 'manual', now()
  );

  delete from public.accounts where id = account_id and user_id = uid;

  if exists (select 1 from public.accounts where id = account_id) then
    raise exception 'account row survived delete';
  end if;

  select id, user_id, account_id into leftover_bill, bill_user, bill_account
  from public.bills where id = bill_id;
  if leftover_bill is null then
    raise exception 'bill was deleted with the account';
  end if;
  if bill_user is distinct from uid then
    raise exception 'bill user_id was cleared';
  end if;
  if bill_account is not null then
    raise exception 'bill account_id was not cleared';
  end if;

  select id, user_id, account_id into leftover_paycheck, paycheck_user, paycheck_account
  from public.paychecks where id = paycheck_id;
  if leftover_paycheck is null then
    raise exception 'paycheck was deleted with the account';
  end if;
  if paycheck_user is distinct from uid then
    raise exception 'paycheck user_id was cleared';
  end if;
  if paycheck_account is not null then
    raise exception 'paycheck account_id was not cleared';
  end if;

  select id into leftover_entry from public.ledger_entries where id = entry_id;
  if leftover_entry is not null then
    raise exception 'ledger row should cascade with the account';
  end if;

  if not exists (
    select 1 from public.deletions
    where user_id = uid and entity = 'account' and id = account_id
  ) then
    raise exception 'account delete did not write a tombstone';
  end if;
end $$;
rollback;
