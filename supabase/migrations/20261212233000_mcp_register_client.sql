create or replace function public.mcp_register_client(
  p_client_name text,
  p_redirect_uris text[]
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  cid text;
  uri text;
  chosen_name text;
begin
  if p_redirect_uris is null or cardinality(p_redirect_uris) < 1 or cardinality(p_redirect_uris) > 8 then
    raise exception 'invalid_redirect_uri' using errcode = 'P0001';
  end if;

  foreach uri in array p_redirect_uris loop
    if uri is null
      or length(uri) < 12
      or length(uri) > 500
      or position('#' in uri) > 0
      or uri ~ '://[^/]*@'
      or uri !~ '^(https://|cursor://|grokbot://|http://)'
      or (
        uri ~ '^http://'
        and uri !~ '^http://(localhost|127\.0\.0\.1|\[::1\])(:[0-9]+)?(/|$)'
      )
    then
      raise exception 'invalid_redirect_uri' using errcode = 'P0001';
    end if;
  end loop;

  chosen_name := left(coalesce(nullif(btrim(p_client_name), ''), 'MCP client'), 120);
  cid := encode(extensions.gen_random_bytes(16), 'hex');

  insert into public.oauth_clients (client_id, client_name, redirect_uris)
  values (cid, chosen_name, p_redirect_uris);

  return jsonb_build_object(
    'client_id', cid,
    'client_id_issued_at', floor(extract(epoch from now()))::bigint,
    'client_name', chosen_name,
    'redirect_uris', to_jsonb(p_redirect_uris),
    'grant_types', jsonb_build_array('authorization_code', 'refresh_token'),
    'response_types', jsonb_build_array('code'),
    'token_endpoint_auth_method', 'none'
  );
end;
$$;

create or replace function public.mcp_resolve_token(p_token text)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  row public.oauth_tokens%rowtype;
begin
  select * into row
  from public.oauth_tokens
  where token_hash = private.token_hash(p_token)
    and revoked_at is null
    and expires_at > now();

  if row.token_hash is null then
    return null;
  end if;

  if not exists (
    select 1
    from public.connected_agents agent
    where agent.user_id = row.user_id
      and agent.client_id = row.client_id
      and agent.revoked_at is null
  ) then
    return null;
  end if;

  return jsonb_build_object(
    'user_id', row.user_id,
    'client_id', row.client_id,
    'scopes', to_jsonb(row.scopes)
  );
end;
$$;

revoke all on function public.mcp_register_client(text, text[]) from public;
grant execute on function public.mcp_register_client(text, text[]) to anon, authenticated;

revoke all on function public.mcp_resolve_token(text) from public;
grant execute on function public.mcp_resolve_token(text) to anon, authenticated;

notify pgrst, 'reload schema';
