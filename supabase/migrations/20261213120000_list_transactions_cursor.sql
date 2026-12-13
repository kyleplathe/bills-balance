-- next_cursor was always null: count(*) filter (where rn = lim + 1) ran after
-- where rn <= lim, so the extra row was discarded before it could be counted.
-- row_number() over () is also unordered. Page with limit lim + 1 instead.

create or replace function public.list_transactions(payload jsonb)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  uid uuid := (select auth.uid());
  lim int := least(coalesce((payload->>'limit')::int, 50), 200);
  cursor_day date := nullif(split_part(coalesce(payload->>'cursor', ''), '|', 1), '')::date;
  cursor_id uuid := nullif(split_part(coalesce(payload->>'cursor', ''), '|', 2), '')::uuid;
  page jsonb;
  has_more boolean;
begin
  with filtered as (
    select e.*, a.scope, a.name as account_name
    from public.ledger_entries e
    join public.accounts a on a.user_id = e.user_id and a.id = e.account_id
    where e.user_id = uid
      and (nullif(payload->>'scope', '') is null or payload->>'scope' = 'all' or a.scope = payload->>'scope')
      and (nullif(payload->>'account_id', '') is null or e.account_id = (payload->>'account_id')::uuid)
      and (
        payload->'account_ids' is null
        or jsonb_typeof(payload->'account_ids') <> 'array'
        or e.account_id in (select value::uuid from jsonb_array_elements_text(payload->'account_ids'))
      )
      and (nullif(payload->>'kind', '') is null or e.kind = payload->>'kind')
      and (nullif(payload->>'category', '') is null or e.category = payload->>'category')
      and (
        nullif(payload->>'merchant', '') is null
        or coalesce(e.merchant_name, '') ilike '%' || (payload->>'merchant') || '%'
        or e.title ilike '%' || (payload->>'merchant') || '%'
      )
      and (payload->>'is_business_expense' is null or e.is_business_expense = (payload->>'is_business_expense')::boolean)
      and (nullif(payload->>'tax_category', '') is null or e.tax_category = payload->>'tax_category')
      and (nullif(payload->>'min_amount', '') is null or abs(e.amount) >= (payload->>'min_amount')::numeric)
      and (nullif(payload->>'max_amount', '') is null or abs(e.amount) <= (payload->>'max_amount')::numeric)
      and (payload->>'is_reconciled' is null or e.is_reconciled = (payload->>'is_reconciled')::boolean)
      and (nullif(payload->>'start_day', '') is null or e.entry_day >= (payload->>'start_day')::date)
      and (nullif(payload->>'end_day', '') is null or e.entry_day < (payload->>'end_day')::date)
      and (
        nullif(payload->>'search', '') is null
        or e.title ilike '%' || (payload->>'search') || '%'
        or coalesce(e.merchant_name, '') ilike '%' || (payload->>'search') || '%'
        or coalesce(e.notes, '') ilike '%' || (payload->>'search') || '%'
      )
      and (cursor_day is null or (e.entry_day, e.id) < (cursor_day, cursor_id))
    order by e.entry_day desc, e.id desc
    limit lim + 1
  ),
  page_rows as (
    select * from filtered
    order by entry_day desc, id desc
    limit lim
  )
  select
    coalesce(jsonb_agg(jsonb_build_object(
      'id', id, 'account_id', account_id, 'account_name', account_name, 'scope', scope,
      'title', title, 'merchant_name', merchant_name, 'amount', amount, 'entry_day', entry_day,
      'is_credit', is_credit, 'kind', kind, 'category', category, 'tax_category', tax_category,
      'is_business_expense', is_business_expense, 'is_reconciled', is_reconciled,
      'external_id', external_id, 'source', source, 'pending', pending,
      'notes', notes, 'receipt_note', receipt_note, 'transfer_group_id', transfer_group_id,
      'btc_amount', btc_amount, 'usd_amount', usd_amount,
      'btc_price_at_transaction', btc_price_at_transaction, 'updated_at', updated_at
    ) order by entry_day desc, id desc), '[]'::jsonb),
    (select count(*) from filtered) > lim
  into page, has_more
  from page_rows;

  return jsonb_build_object(
    'transactions', coalesce(page, '[]'::jsonb),
    'next_cursor', case
      when has_more and page is not null and jsonb_array_length(page) > 0 then
        (page->(jsonb_array_length(page) - 1)->>'entry_day') || '|' || (page->(jsonb_array_length(page) - 1)->>'id')
      else null
    end
  );
end;
$$;
