begin;
do $$
declare
  uid uuid;
  checking uuid := gen_random_uuid();
  card uuid := gen_random_uuid();
  biz uuid := gen_random_uuid();
  personal uuid := gen_random_uuid();
  grp uuid := gen_random_uuid();
  spend_id uuid := gen_random_uuid();
  pay_checking uuid := gen_random_uuid();
  pay_card uuid := gen_random_uuid();
  summary jsonb;
  report jsonb;
  batch jsonb;
  tax jsonb;
  day date := date '2026-11-15';
begin
  select user_id into uid from public.profiles limit 1;
  if uid is null then raise exception 'no profile'; end if;

  insert into public.accounts (id, user_id, name, type, scope, aliases, updated_at)
  values
    (checking, uid, 'Checking', 'checking', 'personal', '{}', now()),
    (card, uid, 'Apple Card', 'credit', 'personal', array['Apple'], now()),
    (biz, uid, 'Business Checking', 'checking', 'business', '{}', now()),
    (personal, uid, 'Personal', 'checking', 'personal', '{}', now());

  insert into public.ledger_entries (id, user_id, account_id, title, amount, entry_date, entry_day, is_credit, kind, source, updated_at)
  values (spend_id, uid, card, 'Coffee', 100, day::timestamp at time zone 'UTC', day, false, 'spend', 'manual', now());

  insert into public.ledger_entries (id, user_id, account_id, title, amount, entry_date, entry_day, is_credit, kind, source, transfer_group_id, updated_at)
  values
    (pay_checking, uid, checking, 'Payment to Apple Card', 100, day::timestamp at time zone 'UTC', day, false, 'card_payment', 'manual', grp, now()),
    (pay_card, uid, card, 'Payment from Checking', 100, day::timestamp at time zone 'UTC', day, true, 'card_payment', 'manual', grp, now());

  summary := private.spending_summary_for(uid, jsonb_build_object('period','month','day','2026-11-15','time_zone','America/Chicago'));
  if (summary->>'total')::numeric <> 100 then
    raise exception 'spend+payment counted %, expected 100. %', summary->>'total', summary;
  end if;

  report := private.credit_card_report_for(uid, date '2026-11-01', null);
  if (report->'cards'->0->'net'->>'spent')::numeric <> 100
     or (report->'cards'->0->'net'->>'paid')::numeric <> 100
     or (report->'cards'->0->'net'->>'delta')::numeric <> 0 then
    raise exception 'card report net mismatch %', report;
  end if;

  update public.ledger_entries set amount = 40, updated_at = now() where id in (pay_checking, pay_card);
  report := private.credit_card_report_for(uid, date '2026-11-01', null);
  if (report->'cards'->0->'net'->>'delta')::numeric <> 60
     or report->'cards'->0->'net'->>'direction' <> 'added' then
    raise exception 'expected +60 added, got %', report->'cards'->0->'net';
  end if;

  perform private.create_transfer_for(uid, checking, personal, 25, day, null);
  summary := private.spending_summary_for(uid, jsonb_build_object('period','month','day','2026-11-15'));
  if (summary->>'total')::numeric <> 100 then
    raise exception 'transfer changed spending to %', summary->>'total';
  end if;
  if (summary->'excluded'->>'transfer_count')::int <> 2 then
    raise exception 'transfer count %', summary->'excluded';
  end if;

  insert into public.ledger_entries (id, user_id, account_id, title, amount, entry_date, entry_day, is_credit, kind, source, updated_at)
  values (gen_random_uuid(), uid, card, 'Coffee refund', 20, day::timestamp at time zone 'UTC', day, true, 'refund', 'manual', now());
  summary := private.spending_summary_for(uid, jsonb_build_object('period','month','day','2026-11-15'));
  if (summary->>'total')::numeric <> 80 then
    raise exception 'refund net %, expected 80', summary->>'total';
  end if;

  batch := private.batch_upsert_ledger_entries_for(uid, jsonb_build_array(jsonb_build_object(
    'account_id', card, 'title', 'Store', 'amount', '15.00', 'entry_day', '2026-11-16',
    'external_id', 'ext-1', 'kind', 'spend', 'source', 'csv', 'is_credit', false
  )), false);
  if (batch->>'inserted')::int <> 1 then raise exception 'first upsert %', batch; end if;
  batch := private.batch_upsert_ledger_entries_for(uid, jsonb_build_array(jsonb_build_object(
    'account_id', card, 'title', 'Store', 'amount', '15.00', 'entry_day', '2026-11-16',
    'external_id', 'ext-1', 'kind', 'spend', 'source', 'csv', 'is_credit', false
  )), false);
  if (batch->>'inserted')::int <> 0 or (batch->>'updated')::int <> 1 then
    raise exception 'second upsert %', batch;
  end if;
  if (select count(*) from public.ledger_entries where external_id = 'ext-1' and user_id = uid) <> 1 then
    raise exception 'duplicate external_id rows';
  end if;

  insert into public.ledger_entries (id, user_id, account_id, title, merchant_name, amount, entry_date, entry_day, is_credit, kind, source, is_business_expense, tax_category, updated_at)
  values
    (gen_random_uuid(), uid, biz, 'Figma', 'Figma', 30, day::timestamp at time zone 'UTC', day, false, 'spend', 'manual', true, 'Software & Subscriptions', now()),
    (gen_random_uuid(), uid, biz, 'Mystery', null, 10, day::timestamp at time zone 'UTC', day, false, 'spend', 'manual', true, null, now()),
    (gen_random_uuid(), uid, personal, 'Lunch with client', 'Cafe', 15, day::timestamp at time zone 'UTC', day, false, 'spend', 'manual', true, 'Meals (50%)', now());

  summary := private.spending_summary_for(uid, jsonb_build_object('period','month','day','2026-11-15','scope','business'));
  if (summary->>'total')::numeric <> 40 then
    raise exception 'business scope %, expected 40', summary->>'total';
  end if;

  tax := private.tax_expense_report_for(uid, 2026, true);
  if (tax->>'untagged_count')::int <> 1 then raise exception 'untagged %', tax; end if;
  if (tax->>'schedule_c_total')::numeric <> 30 then raise exception 'schedule c %', tax->>'schedule_c_total'; end if;
  if (tax->>'owner_paid_deductible')::numeric <> 7.5 then raise exception 'meals deductible %', tax->>'owner_paid_deductible'; end if;
end $$;
rollback;
select (select count(*) from public.accounts) as accounts,
       (select count(*) from public.ledger_entries) as entries,
       (select count(*) from public.deletions) as deletions;
