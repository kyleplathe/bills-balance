-- Account deletes were failing because bills and paychecks used a composite
-- foreign key with ON DELETE SET NULL. Postgres nulls every referencing column,
-- including user_id, which is NOT NULL. The same pattern blocked bill deletes
-- while ledger_entries.bill_id still pointed at the bill.
--
-- Keep the composite keys so a row cannot point at another user's parent, and
-- null only the child pointer. Postgres 15+ supports a column list on SET NULL.

alter table public.bills
  drop constraint if exists bills_user_id_account_id_fkey;
alter table public.bills
  add constraint bills_user_id_account_id_fkey
  foreign key (user_id, account_id)
  references public.accounts (user_id, id)
  on delete set null (account_id);

alter table public.paychecks
  drop constraint if exists paychecks_user_id_account_id_fkey;
alter table public.paychecks
  add constraint paychecks_user_id_account_id_fkey
  foreign key (user_id, account_id)
  references public.accounts (user_id, id)
  on delete set null (account_id);

alter table public.ledger_entries
  drop constraint if exists ledger_entries_user_id_bill_id_fkey;
alter table public.ledger_entries
  add constraint ledger_entries_bill_id_fkey
  foreign key (user_id, bill_id)
  references public.bills (user_id, id)
  on delete set null (bill_id);

-- If a tombstone was published for a row whose DELETE never succeeded, drop the
-- tombstone and bump updated_at so devices pull the live row again.
update public.accounts a
set updated_at = now()
from public.deletions d
where d.entity = 'account'
  and d.user_id = a.user_id
  and d.id = a.id;

update public.bills b
set updated_at = now()
from public.deletions d
where d.entity = 'bill'
  and d.user_id = b.user_id
  and d.id = b.id;

update public.paychecks p
set updated_at = now()
from public.deletions d
where d.entity = 'paycheck'
  and d.user_id = p.user_id
  and d.id = p.id;

update public.ledger_entries e
set updated_at = now()
from public.deletions d
where d.entity = 'ledger_entry'
  and d.user_id = e.user_id
  and d.id = e.id;

update public.categories c
set updated_at = now()
from public.deletions d
where d.entity = 'category'
  and d.user_id = c.user_id
  and d.id = c.id;

update public.import_batches b
set updated_at = now()
from public.deletions d
where d.entity = 'import_batch'
  and d.user_id = b.user_id
  and d.id = b.id;

delete from public.deletions d
where exists (
  select 1 from public.accounts a
  where d.entity = 'account' and a.user_id = d.user_id and a.id = d.id
) or exists (
  select 1 from public.bills b
  where d.entity = 'bill' and b.user_id = d.user_id and b.id = d.id
) or exists (
  select 1 from public.paychecks p
  where d.entity = 'paycheck' and p.user_id = d.user_id and p.id = d.id
) or exists (
  select 1 from public.ledger_entries e
  where d.entity = 'ledger_entry' and e.user_id = d.user_id and e.id = d.id
) or exists (
  select 1 from public.categories c
  where d.entity = 'category' and c.user_id = d.user_id and c.id = d.id
) or exists (
  select 1 from public.import_batches b
  where d.entity = 'import_batch' and b.user_id = d.user_id and b.id = d.id
);

notify pgrst, 'reload schema';
