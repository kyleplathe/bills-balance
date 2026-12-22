-- Lock down one-off public backup tables that were created outside these
-- migrations. Safe on a fresh database: missing tables are skipped.
-- Existing rows are left unchanged. Client roles get no policies, so RLS
-- denies access even if a grant is added later.

do $$
declare
  backup_table text;
begin
  foreach backup_table in array array[
    'ledger_entries_backup_20261213_strike_fee',
    'ledger_entries_backup_20261213_receipts'
  ]
  loop
    if to_regclass(format('public.%I', backup_table)) is not null then
      execute format('alter table public.%I enable row level security', backup_table);
      execute format(
        'revoke all on table public.%I from public, anon, authenticated',
        backup_table
      );
    end if;
  end loop;
end $$;

notify pgrst, 'reload schema';
