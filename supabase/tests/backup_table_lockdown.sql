-- After 20261222194500_lock_backup_tables.sql:
-- missing backup tables are fine; present tables must have RLS and no
-- anon/authenticated table privileges.

do $$
declare
  backup_table text;
  rls_on boolean;
begin
  foreach backup_table in array array[
    'ledger_entries_backup_20261213_strike_fee',
    'ledger_entries_backup_20261213_receipts'
  ]
  loop
    if to_regclass(format('public.%I', backup_table)) is null then
      continue;
    end if;

    select c.relrowsecurity
      into rls_on
    from pg_catalog.pg_class c
    join pg_catalog.pg_namespace n on n.oid = c.relnamespace
    where n.nspname = 'public'
      and c.relname = backup_table;

    if rls_on is not true then
      raise exception '% must have row level security enabled', backup_table;
    end if;

    if exists (
      select 1
      from pg_catalog.pg_policies
      where schemaname = 'public'
        and tablename = backup_table
    ) then
      raise exception '% should stay deny-all (no policies)', backup_table;
    end if;

    if has_table_privilege('anon', format('public.%I', backup_table), 'SELECT')
      or has_table_privilege('anon', format('public.%I', backup_table), 'INSERT')
      or has_table_privilege('anon', format('public.%I', backup_table), 'UPDATE')
      or has_table_privilege('anon', format('public.%I', backup_table), 'DELETE')
      or has_table_privilege('anon', format('public.%I', backup_table), 'TRUNCATE')
      or has_table_privilege('authenticated', format('public.%I', backup_table), 'SELECT')
      or has_table_privilege('authenticated', format('public.%I', backup_table), 'INSERT')
      or has_table_privilege('authenticated', format('public.%I', backup_table), 'UPDATE')
      or has_table_privilege('authenticated', format('public.%I', backup_table), 'DELETE')
      or has_table_privilege('authenticated', format('public.%I', backup_table), 'TRUNCATE')
    then
      raise exception '% still grants table access to anon or authenticated', backup_table;
    end if;
  end loop;
end $$;
