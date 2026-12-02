-- Unread Circle notification state, declined-request notifications, and
-- authenticated FCM token registration for server-side push delivery.

alter table public.circle_notifications
  drop constraint if exists circle_notifications_kind_check;
alter table public.circle_notifications
  add constraint circle_notifications_kind_check
  check (kind in ('friend_request','request_accepted','request_declined'));

create table if not exists public.circle_push_tokens (
  fcm_token text primary key check (length(fcm_token) between 32 and 4096),
  user_id uuid not null references auth.users(id) on delete cascade,
  platform text not null check (platform in ('android','ios')),
  updated_at timestamptz not null default now()
);
create index if not exists circle_push_tokens_user on public.circle_push_tokens(user_id);
alter table public.circle_push_tokens enable row level security;
revoke all on public.circle_push_tokens from anon,authenticated;

create or replace function public.circle_register_push_token(token_value text, platform_value text, expected_user uuid)
returns void language plpgsql security definer set search_path=pg_catalog,public,pg_temp as $$
declare uid uuid:=auth.uid();
begin
  if uid is null or expected_user is distinct from uid then raise exception 'account context changed'; end if;
  if token_value is null or length(token_value)<32 or length(token_value)>4096 then raise exception 'invalid push token'; end if;
  if platform_value is null or platform_value not in ('android','ios') then raise exception 'unsupported push platform'; end if;
  insert into public.circle_push_tokens(fcm_token,user_id,platform,updated_at)
  values(token_value,uid,platform_value,now())
  on conflict(fcm_token) do update set user_id=excluded.user_id,platform=excluded.platform,updated_at=now();
end $$;

create or replace function public.circle_unregister_push_token(token_value text, expected_user uuid)
returns void language plpgsql security definer set search_path=pg_catalog,public,pg_temp as $$
begin
  if auth.uid() is null or expected_user is distinct from auth.uid() then raise exception 'account context changed'; end if;
  delete from public.circle_push_tokens where circle_push_tokens.fcm_token=token_value and user_id=auth.uid();
end $$;

create or replace function public.circle_unread_notification_count()
returns integer language sql stable security definer set search_path=pg_catalog,public,pg_temp as $$
  select count(*)::integer from public.circle_notifications where recipient_id=auth.uid() and read_at is null
$$;

create or replace function public.circle_mark_all_notifications_read()
returns void language sql security definer set search_path=pg_catalog,public,pg_temp as $$
  update public.circle_notifications set read_at=now() where recipient_id=auth.uid() and read_at is null
$$;

create or replace function public.circle_decide_request(request uuid, accept boolean, expected_user uuid) returns void
language plpgsql security definer set search_path=pg_catalog,public,pg_temp as $$
declare r public.circle_friend_requests%rowtype; a uuid:=auth.uid();
begin
  if a is null or expected_user is distinct from a then raise exception 'account context changed'; end if;
  select * into r from public.circle_friend_requests where id=request;
  if not found or r.receiver_id<>a then raise exception 'request unavailable'; end if;
  perform pg_advisory_xact_lock(hashtext(least(a::text,r.sender_id::text)),hashtext(greatest(a::text,r.sender_id::text)));
  select * into r from public.circle_friend_requests where id=request for update;
  if not found or r.receiver_id<>a then raise exception 'request unavailable'; end if;
  if r.status=(case when accept then 'accepted' else 'rejected' end) then return; end if;
  if r.status<>'pending' then raise exception 'request unavailable'; end if;
  if exists(select 1 from public.circle_blocks where (blocker_id=a and blocked_id=r.sender_id) or (blocker_id=r.sender_id and blocked_id=a)) then raise exception 'request unavailable'; end if;

  update public.circle_friend_requests set status=case when accept then 'accepted' else 'rejected' end,updated_at=now() where id=request;
  if accept then
    update public.circle_friend_requests set status='accepted',updated_at=now()
      where sender_id=a and receiver_id=r.sender_id and status='pending';
    insert into public.circle_friendships(user_low,user_high) values(least(a,r.sender_id),greatest(a,r.sender_id)) on conflict do nothing;
    insert into public.circle_notifications(recipient_id,actor_id,kind,request_id)
      select r.sender_id,a,'request_accepted',request
      where not exists(select 1 from public.circle_notifications n where n.recipient_id=r.sender_id and n.kind='request_accepted' and n.request_id=request);
  else
    insert into public.circle_notifications(recipient_id,actor_id,kind,request_id)
      select r.sender_id,a,'request_declined',request
      where not exists(select 1 from public.circle_notifications n where n.recipient_id=r.sender_id and n.kind='request_declined' and n.request_id=request);
  end if;
end $$;

drop function if exists public.circle_list_requests(boolean);
create function public.circle_list_requests(sent boolean)
returns table(id uuid,other_user_id uuid,username text,display_name text,avatar_url text,created_at timestamptz,status text)
language plpgsql stable security definer set search_path=pg_catalog,public,pg_temp as $$
begin
  if auth.uid() is null then raise exception 'authentication required'; end if;
  return query select r.id,p.user_id,p.username,p.display_name,p.avatar_url,r.created_at,r.status
  from public.circle_friend_requests r join public.circle_profiles p on p.user_id=case when sent then r.receiver_id else r.sender_id end
  where (case when sent then r.sender_id else r.receiver_id end)=auth.uid()
    and (r.status='pending' or (sent and r.status in ('accepted','rejected')
      and (r.status='rejected' or exists(select 1 from public.circle_friendships f where f.user_low=least(r.sender_id,r.receiver_id) and f.user_high=greatest(r.sender_id,r.receiver_id)))))
  order by r.created_at desc;
end $$;

revoke all on function public.circle_register_push_token(text,text,uuid) from public,anon;
revoke all on function public.circle_unregister_push_token(text,uuid) from public,anon;
revoke all on function public.circle_unread_notification_count() from public,anon;
revoke all on function public.circle_mark_all_notifications_read() from public,anon;
revoke all on function public.circle_decide_request(uuid,boolean,uuid) from public,anon;
revoke all on function public.circle_list_requests(boolean) from public,anon;
grant execute on function public.circle_register_push_token(text,text,uuid) to authenticated;
grant execute on function public.circle_unregister_push_token(text,uuid) to authenticated;
grant execute on function public.circle_unread_notification_count() to authenticated;
grant execute on function public.circle_mark_all_notifications_read() to authenticated;
grant execute on function public.circle_decide_request(uuid,boolean,uuid) to authenticated;
grant execute on function public.circle_list_requests(boolean) to authenticated;
