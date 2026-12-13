-- Account balances are summed in SQL. PostgREST's db-max-rows (1,000) was
-- dropping the rest of ledger_entries when list_accounts fetched the table.

create or replace function private.list_accounts_for(p_user uuid, p_time_zone text)
returns jsonb
language plpgsql
stable
set search_path = ''
as $$
declare
  zone text := coalesce(nullif(btrim(p_time_zone), ''), 'America/Chicago');
  today date;
  window_days int;
  result jsonb;
begin
  begin
    today := (timezone(zone, now()))::date;
  exception
    when invalid_parameter_value then
      zone := 'America/Chicago';
      today := (timezone(zone, now()))::date;
  end;

  select coalesce(p.projection_window_days, 30)
    into window_days
  from public.profiles p
  where p.user_id = p_user;
  window_days := coalesce(window_days, 30);

  with sums as (
    select
      e.account_id,
      coalesce(sum(case when e.is_credit then e.amount else -e.amount end), 0) as current_delta,
      coalesce(sum(
        case
          when e.is_reconciled then case when e.is_credit then e.amount else -e.amount end
          else 0
        end
      ), 0) as cleared_delta
    from public.ledger_entries e
    where e.user_id = p_user
    group by e.account_id
  ),
  unpaid as (
    select
      b.account_id,
      coalesce(sum(b.amount), 0) as unpaid_total
    from public.bills b
    where b.user_id = p_user
      and b.is_paid = false
      and b.account_id is not null
      and b.due_day is not null
      and b.due_day >= today
    group by b.account_id
  )
  select coalesce(jsonb_agg(
    to_jsonb(a) || jsonb_build_object(
      'cleared_balance', coalesce(a.starting_balance, 0) + coalesce(s.cleared_delta, 0),
      'current_balance', coalesce(a.starting_balance, 0) + coalesce(s.current_delta, 0),
      'available_balance', coalesce(a.starting_balance, 0) + coalesce(s.current_delta, 0) - coalesce(u.unpaid_total, 0),
      'projection_window_days', window_days
    )
    order by a.sort_order asc nulls last, a.id asc
  ), '[]'::jsonb)
  into result
  from public.accounts a
  left join sums s on s.account_id = a.id
  left join unpaid u on u.account_id = a.id
  where a.user_id = p_user;

  return result;
end;
$$;

create or replace function public.list_accounts(p_time_zone text default null)
returns jsonb
language sql
stable
security invoker
set search_path = ''
as $$
  select private.list_accounts_for((select auth.uid()), p_time_zone);
$$;

revoke all on function private.list_accounts_for(uuid, text) from public, anon;
grant execute on function private.list_accounts_for(uuid, text) to authenticated;

revoke all on function public.list_accounts(text) from public, anon;
grant execute on function public.list_accounts(text) to authenticated;

notify pgrst, 'reload schema';
