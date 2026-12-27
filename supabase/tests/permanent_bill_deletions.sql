-- Run against a disposable database after 20261227133100_permanent_bill_deletions.sql.
-- All test data is rolled back.
begin;

create function pg_temp.uid(n integer) returns uuid language sql immutable as $$
  select ('10000000-0000-4000-8000-' || lpad(n::text, 12, '0'))::uuid;
$$;

create function pg_temp.assert(ok boolean, message text) returns void language plpgsql as $$
begin
  if ok is distinct from true then
    raise exception 'assertion failed: %', message;
  end if;
end;
$$;

create function pg_temp.expect_error(statement text, expected_state text, expected_detail text default null)
returns void language plpgsql as $$
declare
  state text;
  detail text;
begin
  begin
    execute statement;
  exception when others then
    get stacked diagnostics state = returned_sqlstate, detail = pg_exception_detail;
    if state <> expected_state then
      raise exception 'expected SQLSTATE %, got % (%) for: %', expected_state, state, sqlerrm, statement;
    end if;
    if expected_detail is not null and detail is distinct from expected_detail then
      raise exception 'expected detail %, got % for: %', expected_detail, detail, statement;
    end if;
    return;
  end;
  raise exception 'expected SQLSTATE % for: %', expected_state, statement;
end;
$$;

create function pg_temp.add_bill(
  n integer, series integer, day date,
  paid boolean default false,
  bill_name text default null,
  recurrence text default 'monthly',
  owner integer default 1
) returns void language plpgsql as $$
begin
  insert into public.bills (
    id, user_id, name, amount, due_day, due_date, is_paid, paid_date,
    recurrence_type, recurrence_interval, series_id, updated_at
  ) values (
    pg_temp.uid(n), pg_temp.uid(owner),
    coalesce(bill_name, 'Bill ' || coalesce(series, n)::text),
    20, day, day::timestamp at time zone 'UTC', paid,
    case when paid then now() end,
    recurrence, case when recurrence = 'none' then 0 else 1 end,
    case when series is null then null else pg_temp.uid(series) end,
    now() - interval '1 day'
  );
end;
$$;

insert into auth.users(id) values (pg_temp.uid(1)), (pg_temp.uid(2));
insert into public.profiles(user_id, time_zone)
values (pg_temp.uid(1), 'America/Chicago'), (pg_temp.uid(2), 'America/Chicago');

select set_config('request.jwt.claim.sub', pg_temp.uid(1)::text, true);
set local role authenticated;

-- Permanent ID tombstones.
select pg_temp.add_bill(10, null, '2027-02-01', false, 'One time', 'none');

do $$
declare
  result jsonb;
  stamp timestamptz;
begin
  result := public.skip_bill_occurrence(pg_temp.uid(10));
  perform pg_temp.assert(not exists(select 1 from public.bills where id = pg_temp.uid(10)), 'one-time bill deleted');
  select deleted_at into stamp from public.deletions
   where user_id = pg_temp.uid(1) and entity = 'bill' and id = pg_temp.uid(10);
  perform pg_temp.assert(stamp is not null, 'one-time tombstone exists');

  perform pg_temp.expect_error(
    format('insert into public.bills(id,user_id,name,amount,due_day,updated_at) values (%L,%L,%L,20,%L,now() + interval ''10 years'')',
      pg_temp.uid(10), pg_temp.uid(1), 'One time', '2027-02-01'),
    'BD001', pg_temp.uid(10)::text);

  insert into public.deletions(id,user_id,entity,deleted_at)
  values(pg_temp.uid(10),pg_temp.uid(1),'bill','2000-01-01')
  on conflict(user_id,entity,id) do update set deleted_at=excluded.deleted_at;
  perform pg_temp.assert(
    (select deleted_at from public.deletions where id=pg_temp.uid(10) and entity='bill') = stamp,
    'client upload cannot move bill tombstone backward');

  update public.deletions set deleted_at='2001-01-01' where id=pg_temp.uid(10) and entity='bill';
  perform pg_temp.assert(
    (select deleted_at from public.deletions where id=pg_temp.uid(10) and entity='bill') = stamp,
    'direct update cannot move bill tombstone backward');

  delete from public.deletions where id=pg_temp.uid(10) and entity='bill';
  perform pg_temp.assert(
    exists(select 1 from public.deletions where id=pg_temp.uid(10) and entity='bill'),
    'bill tombstone cannot be removed');

  perform pg_temp.expect_error(
    format('update public.deletions set entity=''account'' where id=%L and entity=''bill''', pg_temp.uid(10)),
    'BD001', pg_temp.uid(10)::text);

  insert into public.deletions(id,user_id,entity,deleted_at)
  values(pg_temp.uid(12),pg_temp.uid(1),'bill','2000-01-01');
  perform pg_temp.assert(
    (select deleted_at >= now() from public.deletions where id=pg_temp.uid(12) and entity='bill'),
    'new client-only tombstone uses server time');

  -- Other entities retain their previous behavior.
  insert into public.accounts(id,user_id,name) values(pg_temp.uid(20),pg_temp.uid(1),'Checking');
  delete from public.accounts where id=pg_temp.uid(20);
  insert into public.accounts(id,user_id,name,updated_at)
  values(pg_temp.uid(20),pg_temp.uid(1),'Checking restored',now()+interval '1 second');
  perform pg_temp.assert(
    not exists(select 1 from public.deletions where id=pg_temp.uid(20) and entity='account'),
    'other entities can still be restored');
end;
$$;

-- Skip one occurrence; preserve paid history and separate series.
select pg_temp.add_bill(100, 1000, '2027-01-10', true, 'Gym');
select pg_temp.add_bill(101, 1000, '2027-02-10', false, 'Gym');
select pg_temp.add_bill(102, 1000, '2027-03-10', false, 'Gym');
select pg_temp.add_bill(103, 1001, '2027-04-10', false, 'Gym');

do $$
declare result jsonb;
begin
  perform pg_temp.expect_error(
    format('select public.skip_bill_occurrence(%L)', pg_temp.uid(100)), '22023');
  perform pg_temp.expect_error(
    format('select public.skip_bill_occurrence(%L,%L)', pg_temp.uid(101), '2000-01-01'), 'P0001');
  perform pg_temp.assert(exists(select 1 from public.bills where id=pg_temp.uid(101)), 'failed skip is atomic');

  result := public.skip_bill_occurrence(pg_temp.uid(101));
  perform pg_temp.assert(result->>'deletion_type'='skip_occurrence', 'skip result');
  perform pg_temp.assert(not exists(select 1 from public.bills where id=pg_temp.uid(101)), 'skipped bill deleted');
  perform pg_temp.assert(exists(select 1 from public.bills where id=pg_temp.uid(102)), 'later occurrence remains after skip');

  perform pg_temp.expect_error(
    $q$select pg_temp.add_bill(104,1000,'2027-02-10',false,'Gym')$q$,
    'BD002', pg_temp.uid(104)::text);
  perform pg_temp.expect_error(
    format('update public.bills set due_day=%L where id=%L','2027-02-10',pg_temp.uid(102)),
    'BD002', pg_temp.uid(102)::text);

  -- A separate series with the same name and amount is allowed.
  perform pg_temp.add_bill(106,1002,'2027-02-10',false,'Gym');
end;
$$;

-- End a series atomically.
insert into public.accounts(id,user_id,name,starting_balance)
values(pg_temp.uid(30),pg_temp.uid(1),'Loan account',1000);
select pg_temp.add_bill(200,2000,'2027-01-15',true,'Loan');
select pg_temp.add_bill(201,2000,'2027-02-15',false,'Loan');
select pg_temp.add_bill(202,2000,'2027-03-15',true,'Loan');
select pg_temp.add_bill(203,2000,'2027-04-15',false,'Loan');
select pg_temp.add_bill(204,2001,'2027-05-15',false,'Loan');
update public.bills set account_id=pg_temp.uid(30) where id in (pg_temp.uid(200),pg_temp.uid(202));
insert into public.ledger_entries(id,user_id,account_id,bill_id,amount) values
 (pg_temp.uid(300),pg_temp.uid(1),pg_temp.uid(30),pg_temp.uid(200),-20),
 (pg_temp.uid(301),pg_temp.uid(1),pg_temp.uid(30),pg_temp.uid(201),-5),
 (pg_temp.uid(302),pg_temp.uid(1),pg_temp.uid(30),pg_temp.uid(202),-20);

do $$
declare
 result jsonb;
 before_version timestamptz;
begin
 perform pg_temp.expect_error(
   format('select public.end_bill_series(%L,%L)',pg_temp.uid(201),'2000-01-01'), 'P0001');
 perform pg_temp.assert(
   not exists(select 1 from public.bill_series_deletions where series_id=pg_temp.uid(2000)),
   'stale end request writes no marker');

 select updated_at into before_version from public.bills where id=pg_temp.uid(200);
 result := public.end_bill_series(pg_temp.uid(201),
   (select updated_at from public.bills where id=pg_temp.uid(201)));

 perform pg_temp.assert(
   not exists(select 1 from public.bills where id in (pg_temp.uid(201),pg_temp.uid(203))),
   'selected and later unpaid bills deleted');
 perform pg_temp.assert(
   (select count(*)=2 from public.bills
    where id in (pg_temp.uid(200),pg_temp.uid(202))
      and is_paid and recurrence_type='none' and recurrence_interval=0),
   'earlier and later paid bills preserved with recurrence stopped');
 perform pg_temp.assert(
   (select updated_at > before_version from public.bills where id=pg_temp.uid(200)),
   'earlier bill receives a new version');
 perform pg_temp.assert(
   exists(select 1 from public.bills where id=pg_temp.uid(204) and recurrence_type='monthly'),
   'separate series continues');
 perform pg_temp.assert(
   (select count(*)=2 from public.deletions
    where entity='bill' and id in (pg_temp.uid(201),pg_temp.uid(203))),
   'ended occurrences have tombstones');
 perform pg_temp.assert(
   (select count(*)=3 and sum(amount)=-45 from public.ledger_entries),
   'ledger entries and amounts preserved');
 perform pg_temp.assert(
   (select bill_id=pg_temp.uid(200) from public.ledger_entries where id=pg_temp.uid(300))
   and (select bill_id=pg_temp.uid(202) from public.ledger_entries where id=pg_temp.uid(302)),
   'paid bills retain ledger links');
 perform pg_temp.assert(
   (select bill_id is null from public.ledger_entries where id=pg_temp.uid(301)),
   'deleted unpaid bill detaches ledger entry');
 perform pg_temp.assert(
   (select starting_balance=1000 from public.accounts where id=pg_temp.uid(30)),
   'account balance unchanged');

 perform pg_temp.expect_error(
   $q$select pg_temp.add_bill(205,2000,'2027-02-15',false,'Loan')$q$,
   'BD003',pg_temp.uid(205)::text);
 perform pg_temp.expect_error(
   $q$select pg_temp.add_bill(206,2000,'2027-06-15',false,'Loan')$q$,
   'BD003',pg_temp.uid(206)::text);
 perform pg_temp.expect_error(
   format('update public.bills set recurrence_type=''monthly'',recurrence_interval=1 where id=%L',pg_temp.uid(202)),
   'BD003',pg_temp.uid(202)::text);
 update public.bills set recurrence_type='monthly',recurrence_interval=1 where id=pg_temp.uid(200);
 perform pg_temp.assert(
   exists(select 1 from public.bills where id=pg_temp.uid(200) and recurrence_type='none' and recurrence_interval=0),
   'earlier bill remains and cannot restart recurrence');
 perform pg_temp.expect_error(
   format('update public.bills set is_paid=false where id=%L',pg_temp.uid(202)),
   'BD003',pg_temp.uid(202)::text);
 perform pg_temp.expect_error(
   format('update public.bills set series_id=null,recurrence_type=''monthly'',recurrence_interval=1 where id=%L',pg_temp.uid(202)),
   'BD003',pg_temp.uid(202)::text);
 perform pg_temp.expect_error(
   format('insert into public.bills(id,user_id,name,amount,due_day) values(%L,%L,''Loan'',20,''2027-03-15'')',
     pg_temp.uid(201),pg_temp.uid(1)),
   'BD001',pg_temp.uid(201)::text);

 -- Full sync uploads preserved paid history as an upsert.
 insert into public.bills(id,user_id,name,amount,due_day,is_paid,recurrence_type,recurrence_interval,series_id,updated_at)
 values(pg_temp.uid(202),pg_temp.uid(1),'Loan',20,'2027-03-15',true,'none',0,pg_temp.uid(2000),clock_timestamp())
 on conflict(id) do update set notes='Preserved payment',updated_at=excluded.updated_at;
 perform pg_temp.assert(
   (select notes='Preserved payment' from public.bills where id=pg_temp.uid(202)),
   'preserved paid bill can be upserted');

 -- Calendar day controls the decision even when the UTC timestamp differs.
 perform pg_temp.add_bill(207,2000,'2027-02-14',false,'Historical loan','none');
 update public.bills set due_date='2027-02-15 02:00:00+00' where id=pg_temp.uid(207);
 perform pg_temp.expect_error(
   format($q$update public.bills set due_day='2027-02-15',due_date='2027-02-14 20:00:00+00' where id=%L$q$,pg_temp.uid(207)),
   'BD003',pg_temp.uid(207)::text);
end;
$$;

-- Direct offline markers from iOS.
select pg_temp.add_bill(400,4000,'2027-01-20',true,'Subscription');
select pg_temp.add_bill(401,4000,'2027-02-20',false,'Subscription');
select pg_temp.add_bill(402,4000,'2027-03-20',false,'Subscription');
select pg_temp.add_bill(403,4000,'2027-04-20',true,'Subscription');

do $$
begin
 insert into public.bill_series_deletions(id,series_id,bill_id,due_day,name,amount,deletion_type)
 values(pg_temp.uid(500),pg_temp.uid(4000),pg_temp.uid(401),'2027-02-20','Subscription',20,'skip_occurrence')
 on conflict(id) do nothing;
 perform pg_temp.assert(not exists(select 1 from public.bills where id=pg_temp.uid(401)), 'direct skip removes unpaid occurrence');

 insert into public.bill_series_deletions(id,series_id,bill_id,due_day,name,amount,deletion_type)
 values(pg_temp.uid(500),pg_temp.uid(4000),pg_temp.uid(401),'2027-02-20','Subscription',20,'skip_occurrence')
 on conflict(id) do nothing;

 insert into public.bill_series_deletions(id,series_id,bill_id,due_day,name,amount,deletion_type)
 values(pg_temp.uid(501),pg_temp.uid(4000),pg_temp.uid(402),'2027-03-20','Subscription',20,'end_series');
 perform pg_temp.assert(not exists(select 1 from public.bills where id=pg_temp.uid(402)), 'direct end removes unpaid occurrence');
 perform pg_temp.assert(
   (select count(*)=2 from public.bills where id in(pg_temp.uid(400),pg_temp.uid(403)) and is_paid and recurrence_type='none'),
   'direct end preserves paid bills');

 perform pg_temp.expect_error(
   format('update public.bill_series_deletions set due_day=''2030-01-01'' where id=%L',pg_temp.uid(501)), '42501');
 perform pg_temp.expect_error(
   format('delete from public.bill_series_deletions where id=%L',pg_temp.uid(501)), '42501');
 perform pg_temp.expect_error(
   format('insert into public.bill_series_deletions(user_id,series_id,due_day,deletion_type) values(%L,%L,''2027-01-01'',''end_series'')',
     pg_temp.uid(2),pg_temp.uid(9000)), '42501');
end;
$$;

-- Ending on a paid bill keeps that bill.
select pg_temp.add_bill(450,4500,'2027-01-25',true,'Paid ending');
select pg_temp.add_bill(451,4500,'2027-02-25',false,'Paid ending');
do $$
declare result jsonb;
begin
 result := public.end_bill_series(pg_temp.uid(450));
 perform pg_temp.assert((result->>'preserved_paid')::boolean,'paid selection reported as preserved');
 perform pg_temp.assert(
   exists(select 1 from public.bills where id=pg_temp.uid(450) and is_paid and recurrence_type='none'),
   'paid selected bill remains');
 perform pg_temp.assert(not exists(select 1 from public.bills where id=pg_temp.uid(451)), 'later bill removed');
end;
$$;

-- Legacy bills: one client marker expands to matching legacy orphans only.
select pg_temp.add_bill(600,null,'2027-01-05',true,'Legacy');
select pg_temp.add_bill(601,null,'2027-02-05',false,'Legacy');
select pg_temp.add_bill(602,null,'2027-03-05',false,'Legacy');
select pg_temp.add_bill(603,6000,'2027-04-05',false,'Legacy');
select pg_temp.add_bill(604,null,'2027-05-05',false,'Legacy','none');
update public.bills set amount=21 where id=pg_temp.uid(604);
select pg_temp.add_bill(605,null,'2027-06-05',false,'Legacy','none');

do $$
begin
 -- Simulate an offline client that deleted the live bill before uploading its marker.
 delete from public.bills where id=pg_temp.uid(601);
 insert into public.bill_series_deletions(series_id,bill_id,due_day,deletion_type)
 values(pg_temp.uid(6100),pg_temp.uid(601),'2027-02-05','skip_occurrence');

 perform pg_temp.assert(
   (select count(*)=3 from public.bill_series_deletions
    where series_id=pg_temp.uid(6100)
      and bill_id in(pg_temp.uid(600),pg_temp.uid(601),pg_temp.uid(602))),
   'server records markers for matching legacy orphans');
 perform pg_temp.assert(
   not exists(select 1 from public.bill_series_deletions
    where bill_id in(pg_temp.uid(603),pg_temp.uid(604),pg_temp.uid(605))),
   'separate series and unrelated legacy bills are not mapped');

 perform pg_temp.expect_error(
   $q$select pg_temp.add_bill(610,600,'2027-02-05',false,'Legacy')$q$,
   'BD002',pg_temp.uid(610)::text);

 -- End the legacy series through the RPC.
 perform public.end_bill_series(pg_temp.uid(602));
 perform pg_temp.assert(not exists(select 1 from public.bills where id=pg_temp.uid(602)), 'legacy selected bill deleted');
 perform pg_temp.assert(
   exists(select 1 from public.bills where id=pg_temp.uid(600) and is_paid and recurrence_type='none'),
   'legacy paid history preserved');
 perform pg_temp.assert(
   exists(select 1 from public.bills where id=pg_temp.uid(603) and recurrence_type='monthly'),
   'explicit separate series unaffected by legacy deletion');
 perform pg_temp.assert(
   exists(select 1 from public.bills where id in(pg_temp.uid(605))),
   'one-time legacy bill unaffected');

 update public.bills set recurrence_type='monthly',recurrence_interval=1,series_id=null where id=pg_temp.uid(600);
 perform pg_temp.assert(
   exists(select 1 from public.bills where id=pg_temp.uid(600) and recurrence_type='none'),
   'stale legacy bill cannot restart recurrence');
 perform pg_temp.expect_error(
   $q$select pg_temp.add_bill(611,600,'2027-07-05',false,'Legacy')$q$,
   'BD003',pg_temp.uid(611)::text);
end;
$$;

-- A marker whose series is null falls back to its original bill ID.
select pg_temp.add_bill(700,null,'2027-01-08',true,'Null legacy');
select pg_temp.add_bill(701,null,'2027-02-08',false,'Null legacy');
do $$
begin
 insert into public.bill_series_deletions(series_id,bill_id,due_day,name,amount,deletion_type)
 values(null,pg_temp.uid(700),'2027-02-08','Null legacy',20,'end_series');
 perform pg_temp.assert(not exists(select 1 from public.bills where id=pg_temp.uid(701)), 'null-series marker cleans matching orphan');
 perform pg_temp.expect_error(
   $q$select pg_temp.add_bill(702,700,'2027-03-08',false,'Null legacy')$q$,
   'BD003',pg_temp.uid(702)::text);
 perform pg_temp.expect_error(
   format('update public.bills set due_day=''2027-02-08'',is_paid=false where id=%L',pg_temp.uid(700)),
   'BD003',pg_temp.uid(700)::text);
end;
$$;

-- Legacy RPC skip assigns a series and groups orphans.
select pg_temp.add_bill(750,null,'2027-01-09',true,'Legacy RPC');
select pg_temp.add_bill(751,null,'2027-02-09',false,'Legacy RPC');
do $$
declare result jsonb;
begin
 result := public.skip_bill_occurrence(pg_temp.uid(751));
 perform pg_temp.assert(result->>'series_id'=pg_temp.uid(751)::text,'legacy RPC assigns original bill ID');
 perform pg_temp.assert(
   exists(select 1 from public.bill_series_deletions where bill_id=pg_temp.uid(750) and series_id=pg_temp.uid(751)),
   'legacy RPC maps remaining orphan');
 perform pg_temp.add_bill(752,751,'2027-03-09',false,'Legacy RPC');
end;
$$;

-- Ending an explicit series also stops matching recurring legacy orphans.
select pg_temp.add_bill(800,8000,'2027-02-12',false,'Mixed');
select pg_temp.add_bill(801,null,'2027-01-12',true,'Mixed');
select pg_temp.add_bill(802,8001,'2027-03-12',false,'Mixed');
do $$
begin
 perform public.end_bill_series(pg_temp.uid(800));
 perform pg_temp.assert(
   exists(select 1 from public.bill_series_deletions where bill_id=pg_temp.uid(801) and series_id=pg_temp.uid(8000)),
   'explicit series end records legacy orphan marker');
 perform pg_temp.assert(
   exists(select 1 from public.bills where id=pg_temp.uid(801) and recurrence_type='none'),
   'explicit series end stops legacy orphan');
 perform pg_temp.assert(
   exists(select 1 from public.bills where id=pg_temp.uid(802) and recurrence_type='monthly'),
   'explicit series end leaves other series active');
end;
$$;

-- Account deletion can detach preserved paid bills.
delete from public.accounts where id=pg_temp.uid(30);
select pg_temp.assert(
 (select count(*)=2 from public.bills where id in(pg_temp.uid(200),pg_temp.uid(202)) and account_id is null),
 'account deletion detaches preserved bills');

-- Another user cannot see or delete the first user's bills or markers.
select set_config('request.jwt.claim.sub',pg_temp.uid(2)::text,true);
do $$
begin
 perform pg_temp.assert((select count(*)=0 from public.bill_series_deletions),'markers are isolated by user');
 perform pg_temp.expect_error(
   format('select public.end_bill_series(%L)',pg_temp.uid(200)), 'P0002');
 perform pg_temp.expect_error(
   format('select public.skip_bill_occurrence(%L)',pg_temp.uid(204)), 'P0002');
 -- The same series identifier for another user is independent.
 perform pg_temp.add_bill(900,2000,'2027-06-15',false,'Loan','monthly',2);
end;
$$;

select set_config('request.jwt.claim.sub','',true);
select pg_temp.expect_error(
 format('select public.end_bill_series(%L)',pg_temp.uid(200)), '42501');

set local role anon;
select pg_temp.expect_error('select * from public.bill_series_deletions','42501');
select pg_temp.expect_error(
 format('select public.end_bill_series(%L)',pg_temp.uid(200)), '42501');

reset role;
-- Cascading removal of a user must still remove that user's permanent records.
insert into public.bill_series_deletions(user_id,series_id,due_day,deletion_type)
values(pg_temp.uid(2),pg_temp.uid(2000),'2027-07-15','end_series');
delete from auth.users where id=pg_temp.uid(2);
select pg_temp.assert(
 not exists(select 1 from public.bill_series_deletions where user_id=pg_temp.uid(2)),
 'user deletion removes markers');

rollback;
