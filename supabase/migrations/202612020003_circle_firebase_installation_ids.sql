-- Firebase Messaging 17 registers devices using Firebase Installation IDs.
-- Store the correct identifier and allow its shorter value length.
alter table public.circle_push_tokens
  rename column fcm_token to installation_id;
alter table public.circle_push_tokens
  drop constraint if exists circle_push_tokens_fcm_token_check;
alter table public.circle_push_tokens
  add constraint circle_push_tokens_installation_id_check
  check (length(installation_id) between 10 and 4096);

drop function public.circle_register_push_token(text,text,uuid);
create function public.circle_register_push_token(
  installation_value text,
  platform_value text,
  expected_user uuid
) returns void
language plpgsql security definer set search_path=pg_catalog,public,pg_temp as $$
declare uid uuid:=auth.uid();
begin
  if uid is null or expected_user is distinct from uid then
    raise exception 'account context changed';
  end if;
  if installation_value is null or length(installation_value) not between 10 and 4096 then
    raise exception 'invalid installation id';
  end if;
  if platform_value is null or platform_value not in ('android','ios') then
    raise exception 'unsupported push platform';
  end if;
  insert into public.circle_push_tokens(installation_id,user_id,platform,updated_at)
  values(installation_value,uid,platform_value,now())
  on conflict(installation_id) do update
    set user_id=excluded.user_id,platform=excluded.platform,updated_at=now();
end $$;

drop function public.circle_unregister_push_token(text,uuid);
create function public.circle_unregister_push_token(
  installation_value text,
  expected_user uuid
) returns void
language plpgsql security definer set search_path=pg_catalog,public,pg_temp as $$
begin
  if auth.uid() is null or expected_user is distinct from auth.uid() then
    raise exception 'account context changed';
  end if;
  delete from public.circle_push_tokens t
  where t.installation_id=installation_value
    and t.user_id=auth.uid();
end $$;

revoke all on function public.circle_register_push_token(text,text,uuid) from public,anon;
revoke all on function public.circle_unregister_push_token(text,uuid) from public,anon;
grant execute on function public.circle_register_push_token(text,text,uuid) to authenticated;
grant execute on function public.circle_unregister_push_token(text,uuid) to authenticated;
