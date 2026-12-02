-- Keep Circle friend-request state atomic for reciprocal sends, expose accepted
-- requests in the Sent list, and enable participant-scoped realtime updates.

create or replace function public.circle_request_friend(target uuid, expected_user uuid) returns uuid
language plpgsql security definer set search_path=pg_catalog,public,pg_temp as $$
declare
 uid uuid:=auth.uid(); rid uuid; incoming_id uuid; outgoing_id uuid;
begin
 if uid is null or target is null or target=uid then raise exception 'invalid request'; end if;
 if expected_user is distinct from uid then raise exception 'account context changed'; end if;
 if not exists(select 1 from public.circle_profiles where user_id=uid) or not exists(select 1 from public.circle_profiles where user_id=target) then raise exception 'profile required'; end if;
 -- Serialize both directions of a pair so simultaneous taps cannot create two
 -- pending rows on separate transactions.
 perform pg_advisory_xact_lock(hashtext(least(uid::text,target::text)),hashtext(greatest(uid::text,target::text)));
 if exists(select 1 from public.circle_friendships where user_low=least(uid,target) and user_high=greatest(uid,target)) then
   select id into rid from public.circle_friend_requests where (sender_id=uid and receiver_id=target) or (sender_id=target and receiver_id=uid) order by (status='accepted') desc,created_at desc limit 1;
   if rid is null then raise exception 'already friends'; end if;
   return rid;
 end if;
 if exists(select 1 from public.circle_blocks where (blocker_id=uid and blocked_id=target) or (blocker_id=target and blocked_id=uid)) then raise exception 'not available'; end if;

 select id into incoming_id from public.circle_friend_requests where sender_id=target and receiver_id=uid and status='pending' order by created_at desc limit 1 for update;
 select id into outgoing_id from public.circle_friend_requests where sender_id=uid and receiver_id=target and status='pending' order by created_at desc limit 1 for update;
 if incoming_id is not null then
   update public.circle_friend_requests set status='accepted',updated_at=now() where id=incoming_id;
   if outgoing_id is null then
     insert into public.circle_friend_requests(sender_id,receiver_id,status)
     values(uid,target,'accepted') returning id into outgoing_id;
   else
     update public.circle_friend_requests set status='accepted',updated_at=now() where id=outgoing_id;
   end if;
   insert into public.circle_friendships(user_low,user_high) values(least(uid,target),greatest(uid,target)) on conflict do nothing;
   insert into public.circle_notifications(recipient_id,actor_id,kind,request_id)
   select target,uid,'request_accepted',incoming_id
   where not exists(select 1 from public.circle_notifications where recipient_id=target and kind='request_accepted' and request_id=incoming_id);
   if outgoing_id is not null then
     insert into public.circle_notifications(recipient_id,actor_id,kind,request_id)
     select uid,target,'request_accepted',outgoing_id
     where not exists(select 1 from public.circle_notifications where recipient_id=uid and kind='request_accepted' and request_id=outgoing_id);
   end if;
   return outgoing_id;
 end if;
 if outgoing_id is not null then return outgoing_id; end if;
 insert into public.circle_friend_requests(sender_id,receiver_id) values(uid,target) returning id into rid;
 insert into public.circle_notifications(recipient_id,actor_id,kind,request_id) values(target,uid,'friend_request',rid);
 return rid;
end $$;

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
   where not exists(select 1 from public.circle_notifications where recipient_id=r.sender_id and kind='request_accepted' and request_id=request);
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
   and (r.status='pending' or (sent and r.status='accepted'
     and exists(select 1 from public.circle_friendships f where f.user_low=least(r.sender_id,r.receiver_id) and f.user_high=greatest(r.sender_id,r.receiver_id))))
 order by r.created_at desc;
end $$;

-- Reconcile reciprocal pending rows created before this migration by accepting
-- both sides and establishing the friendship.
do $$
declare pair record; keep_id uuid;
begin
 for pair in
   select least(a.sender_id,a.receiver_id) as lo,greatest(a.sender_id,a.receiver_id) as hi
   from public.circle_friend_requests a
   join public.circle_friend_requests b on b.sender_id=a.receiver_id and b.receiver_id=a.sender_id and b.status='pending'
   where a.status='pending' and a.id<b.id
 loop
   perform pg_advisory_xact_lock(hashtext(pair.lo::text),hashtext(pair.hi::text));
   select id into keep_id from public.circle_friend_requests
   where status='pending' and ((sender_id=pair.lo and receiver_id=pair.hi) or (sender_id=pair.hi and receiver_id=pair.lo))
   order by created_at,id limit 1;
   if keep_id is not null then
     update public.circle_friend_requests set status='accepted',updated_at=now()
     where status='pending' and ((sender_id=pair.lo and receiver_id=pair.hi) or (sender_id=pair.hi and receiver_id=pair.lo));
     insert into public.circle_friendships(user_low,user_high) values(pair.lo,pair.hi) on conflict do nothing;
     insert into public.circle_notifications(recipient_id,actor_id,kind,request_id)
     select r.sender_id,r.receiver_id,'request_accepted',keep_id from public.circle_friend_requests r
     where r.id=keep_id and not exists(select 1 from public.circle_notifications n where n.recipient_id=r.sender_id and n.kind='request_accepted' and n.request_id=keep_id);
   end if;
 end loop;
end $$;

-- Supabase Realtime needs SELECT permission and RLS-visible rows. Mutations
-- remain RPC-only; users can read only requests involving themselves and
-- notifications addressed to themselves.
drop policy if exists circle_requests_participant_select on public.circle_friend_requests;
create policy circle_requests_participant_select on public.circle_friend_requests
 for select to authenticated using (sender_id=(select auth.uid()) or receiver_id=(select auth.uid()));
drop policy if exists circle_notifications_recipient_select on public.circle_notifications;
create policy circle_notifications_recipient_select on public.circle_notifications
 for select to authenticated using (recipient_id=(select auth.uid()));
grant select on public.circle_friend_requests,public.circle_notifications to authenticated;

do $$
begin
 if exists(select 1 from pg_publication where pubname='supabase_realtime') then
   if not exists(select 1 from pg_publication_tables where pubname='supabase_realtime' and schemaname='public' and tablename='circle_friend_requests') then
     alter publication supabase_realtime add table public.circle_friend_requests;
   end if;
   if not exists(select 1 from pg_publication_tables where pubname='supabase_realtime' and schemaname='public' and tablename='circle_notifications') then
     alter publication supabase_realtime add table public.circle_notifications;
   end if;
 end if;
end $$;

revoke all on function public.circle_request_friend(uuid,uuid) from public,anon;
revoke all on function public.circle_decide_request(uuid,boolean,uuid) from public,anon;
revoke all on function public.circle_list_requests(boolean) from public,anon;
grant execute on function public.circle_request_friend(uuid,uuid) to authenticated;
grant execute on function public.circle_decide_request(uuid,boolean,uuid) to authenticated;
grant execute on function public.circle_list_requests(boolean) to authenticated;
