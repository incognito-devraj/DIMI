-- DIMI Circle. Apply with `supabase db push` after linking the intended project.
-- All social mutations are authenticated RPCs; source productivity rows never
-- leave the device. Summary publication contains aggregate counts only.
create extension if not exists pgcrypto;

create table if not exists public.circle_profiles (
  user_id uuid primary key references auth.users(id) on delete cascade,
  username text not null unique check (username = lower(username) and username ~ '^[a-z0-9_.]{3,24}$'),
  display_name text not null default '', bio text, avatar_url text, whatsapp_url text, instagram_url text,
  is_public boolean not null default false,
  share_progress boolean not null default false,
  share_streak boolean not null default false,
  share_heatmap boolean not null default false,
  updated_at timestamptz not null default now()
);
create table if not exists public.circle_friend_requests (
  id uuid primary key default gen_random_uuid(), sender_id uuid not null references auth.users(id) on delete cascade,
  receiver_id uuid not null references auth.users(id) on delete cascade,
  status text not null default 'pending' check(status in ('pending','accepted','rejected','cancelled')),
  created_at timestamptz not null default now(), updated_at timestamptz not null default now(),
  check(sender_id <> receiver_id)
);
create unique index if not exists circle_one_pending_request on public.circle_friend_requests(sender_id,receiver_id) where status='pending';
create index if not exists circle_received_pending on public.circle_friend_requests(receiver_id,created_at desc) where status='pending';
create index if not exists circle_sent_pending on public.circle_friend_requests(sender_id,created_at desc) where status='pending';
create table if not exists public.circle_friendships (
  user_low uuid not null references auth.users(id) on delete cascade,
  user_high uuid not null references auth.users(id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key(user_low,user_high), check(user_low < user_high)
);
create table if not exists public.circle_blocks (
  blocker_id uuid not null references auth.users(id) on delete cascade,
  blocked_id uuid not null references auth.users(id) on delete cascade,
  created_at timestamptz not null default now(), primary key(blocker_id,blocked_id), check(blocker_id <> blocked_id)
);
create index if not exists circle_blocks_reverse on public.circle_blocks(blocked_id,blocker_id);
create table if not exists public.circle_daily_summaries (
  user_id uuid not null references auth.users(id) on delete cascade, local_date date not null,
  completed_tasks integer check(completed_tasks >= 0), total_tasks integer check(total_tasks >= 0 and total_tasks <= 500),
  streak_days integer check(streak_days >= 0 and streak_days <= 10000), activity_at timestamptz not null default now(),
  heatmap_level integer check(heatmap_level between 0 and 5),
  primary key(user_id,local_date), check(completed_tasks is null or completed_tasks <= total_tasks)
);
create index if not exists circle_daily_summaries_feed on public.circle_daily_summaries(user_id,local_date desc);
create table if not exists public.circle_notifications (
  id uuid primary key default gen_random_uuid(), recipient_id uuid not null references auth.users(id) on delete cascade,
  actor_id uuid not null references auth.users(id) on delete cascade,
  kind text not null check(kind in ('friend_request','request_accepted')),
  request_id uuid references public.circle_friend_requests(id) on delete cascade,
  created_at timestamptz not null default now(), read_at timestamptz
);
create index if not exists circle_notifications_unread on public.circle_notifications(recipient_id,created_at desc) where read_at is null;

do $$ declare t text; begin
  foreach t in array array['circle_profiles','circle_friend_requests','circle_friendships','circle_blocks','circle_daily_summaries','circle_notifications'] loop
    execute format('alter table public.%I enable row level security',t);
    execute format('revoke all on public.%I from anon, authenticated',t);
  end loop;
end $$;

create or replace function public.circle_are_friends(a uuid,b uuid) returns boolean
language sql stable security definer set search_path=pg_catalog,public,pg_temp as $$
 select exists(select 1 from circle_friendships f where f.user_low=least(a,b) and f.user_high=greatest(a,b))
$$;
revoke all on function public.circle_are_friends(uuid,uuid) from public,anon,authenticated;

create or replace function public.circle_search_users(query text)
returns table(user_id uuid,username text,display_name text,avatar_url text,is_public boolean)
language plpgsql stable security definer set search_path=pg_catalog,public,pg_temp as $$
begin
 if auth.uid() is null then raise exception 'authentication required'; end if;
 if length(trim(query)) < 3 then return; end if;
 return query select p.user_id,p.username,
 case when p.is_public or circle_are_friends(auth.uid(),p.user_id) then p.display_name else '' end,
 case when p.is_public or circle_are_friends(auth.uid(),p.user_id) then p.avatar_url else null end,p.is_public
 from circle_profiles p where p.username like lower(trim(query)) || '%'
 and p.user_id <> auth.uid()
 and not exists(select 1 from circle_blocks b where (b.blocker_id=auth.uid() and b.blocked_id=p.user_id) or (b.blocker_id=p.user_id and b.blocked_id=auth.uid()))
 order by p.username limit 30;
end $$;

create or replace function public.circle_upsert_profile(payload jsonb) returns void
language plpgsql security definer set search_path=pg_catalog,public,pg_temp as $$
declare uid uuid := auth.uid(); uname text := lower(trim(payload->>'username')); google_avatar text;
begin
 if uid is null then raise exception 'authentication required'; end if;
 if payload->>'expected_user_id' is distinct from uid::text then raise exception 'account context changed'; end if;
 select coalesce(raw_user_meta_data->>'avatar_url',raw_user_meta_data->>'picture') into google_avatar from auth.users where id=uid;
 insert into circle_profiles(user_id,username,display_name,bio,avatar_url,whatsapp_url,instagram_url,is_public,share_progress,share_streak,share_heatmap,updated_at)
 values(uid,uname,left(coalesce(payload->>'display_name',''),80),nullif(left(payload->>'bio',240),''),google_avatar,case when payload->>'whatsapp_url' like 'https://%' then left(payload->>'whatsapp_url',500) end,case when payload->>'instagram_url' like 'https://%' then left(payload->>'instagram_url',500) end,coalesce((payload->>'is_public')::boolean,false),coalesce((payload->>'share_progress')::boolean,false),coalesce((payload->>'share_streak')::boolean,false),coalesce((payload->>'share_heatmap')::boolean,false),now())
 on conflict(user_id) do update set username=excluded.username,display_name=excluded.display_name,bio=excluded.bio,avatar_url=excluded.avatar_url,whatsapp_url=excluded.whatsapp_url,instagram_url=excluded.instagram_url,is_public=excluded.is_public,share_progress=excluded.share_progress,share_streak=excluded.share_streak,share_heatmap=excluded.share_heatmap,updated_at=now();
 update circle_daily_summaries s set
  completed_tasks=case when (select share_progress from circle_profiles where user_id=uid) then s.completed_tasks else null end,
  total_tasks=case when (select share_progress from circle_profiles where user_id=uid) then s.total_tasks else null end,
  streak_days=case when (select share_streak from circle_profiles where user_id=uid) then s.streak_days else null end
  ,heatmap_level=case when (select share_heatmap from circle_profiles where user_id=uid) then s.heatmap_level else null end
 where s.user_id=uid;
 if not exists(select 1 from circle_profiles where user_id=uid and (share_progress or share_streak or share_heatmap)) then
  delete from circle_daily_summaries where user_id=uid;
 end if;
end $$;

create or replace function public.circle_request_friend(target uuid, expected_user uuid) returns uuid
language plpgsql security definer set search_path=pg_catalog,public,pg_temp as $$
declare uid uuid:=auth.uid(); rid uuid;
begin
 if uid is null or target is null or target=uid then raise exception 'invalid request'; end if;
 if expected_user is distinct from uid then raise exception 'account context changed'; end if;
 if not exists(select 1 from circle_profiles where user_id=uid) or not exists(select 1 from circle_profiles where user_id=target) then raise exception 'profile required'; end if;
 if exists(select 1 from circle_friendships where user_low=least(uid,target) and user_high=greatest(uid,target)) then raise exception 'already friends'; end if;
 if exists(select 1 from circle_blocks where (blocker_id=uid and blocked_id=target) or (blocker_id=target and blocked_id=uid)) then raise exception 'not available'; end if;
 select id into rid from circle_friend_requests where sender_id=target and receiver_id=uid and status='pending';
 if rid is not null then raise exception 'accept the received request'; end if;
 select id into rid from circle_friend_requests where sender_id=uid and receiver_id=target and status='pending';
 if rid is not null then return rid; end if;
 begin
  insert into circle_friend_requests(sender_id,receiver_id) values(uid,target) returning id into rid;
 exception when unique_violation then
  select id into rid from circle_friend_requests where sender_id=uid and receiver_id=target and status='pending';
 end;
 insert into circle_notifications(recipient_id,actor_id,kind,request_id) values(target,uid,'friend_request',rid);
 return rid;
end $$;

create or replace function public.circle_decide_request(request uuid, accept boolean, expected_user uuid) returns void
language plpgsql security definer set search_path=pg_catalog,public,pg_temp as $$
declare r circle_friend_requests%rowtype; a uuid:=auth.uid(); lo uuid; hi uuid;
begin
 if a is null or expected_user is distinct from a then raise exception 'account context changed'; end if;
 select * into r from circle_friend_requests where id=request for update;
 if not found or r.receiver_id<>a then raise exception 'request unavailable'; end if;
 if r.status=(case when accept then 'accepted' else 'rejected' end) then return; end if;
 if r.status<>'pending' then raise exception 'request unavailable'; end if;
 if exists(select 1 from circle_blocks where (blocker_id=a and blocked_id=r.sender_id) or (blocker_id=r.sender_id and blocked_id=a)) then raise exception 'request unavailable'; end if;
 update circle_friend_requests set status=case when accept then 'accepted' else 'rejected' end,updated_at=now() where id=request;
 if accept then
  lo:=least(a,r.sender_id); hi:=greatest(a,r.sender_id);
  insert into circle_friendships(user_low,user_high) values(lo,hi) on conflict do nothing;
  insert into circle_notifications(recipient_id,actor_id,kind,request_id) values(r.sender_id,a,'request_accepted',request);
 end if;
end $$;

create or replace function public.circle_cancel_request(request uuid, expected_user uuid) returns void
language plpgsql security definer set search_path=pg_catalog,public,pg_temp as $$
begin if auth.uid() is null or expected_user is distinct from auth.uid() then raise exception 'account context changed'; end if; update circle_friend_requests set status='cancelled',updated_at=now() where id=request and sender_id=auth.uid() and status='pending';
end $$;

create or replace function public.circle_remove_friend(target uuid, should_block boolean, expected_user uuid) returns void
language plpgsql security definer set search_path=pg_catalog,public,pg_temp as $$
declare a uuid:=auth.uid();
begin
 if a is null or target=a then raise exception 'invalid target'; end if;
 if expected_user is distinct from a then raise exception 'account context changed'; end if;
 delete from circle_friendships where user_low=least(a,target) and user_high=greatest(a,target);
 if should_block then insert into circle_blocks(blocker_id,blocked_id) values(a,target) on conflict do nothing; end if;
 update circle_friend_requests set status='cancelled',updated_at=now() where status='pending' and ((sender_id=a and receiver_id=target) or (sender_id=target and receiver_id=a));
end $$;

create or replace function public.circle_publish_summary(local_day date, completed integer,total integer,streak integer,heatmap_level integer, expected_user uuid) returns void
language plpgsql security definer set search_path=pg_catalog,public,pg_temp as $$
declare a uuid:=auth.uid();
begin
 if a is null then raise exception 'authentication required'; end if;
 if expected_user is distinct from a then raise exception 'account context changed'; end if;
 if not exists(select 1 from circle_profiles where user_id=a) then raise exception 'profile required'; end if;
 if exists(select 1 from circle_profiles where user_id=a and share_progress and (completed is null or total is null or completed<0 or total<completed or total>500)) then raise exception 'invalid progress summary'; end if;
 if exists(select 1 from circle_profiles where user_id=a and share_streak and (streak is null or streak<0 or streak>10000)) then raise exception 'invalid streak'; end if;
 if exists(select 1 from circle_profiles where user_id=a and share_heatmap and (heatmap_level is null or heatmap_level<0 or heatmap_level>5)) then raise exception 'invalid heatmap'; end if;
 if not exists(select 1 from circle_profiles where user_id=a and (share_progress or share_streak or share_heatmap)) then
   delete from circle_daily_summaries where user_id=a and local_date=local_day;
   return;
 end if;
 insert into circle_daily_summaries(user_id,local_date,completed_tasks,total_tasks,streak_days,heatmap_level,activity_at)
 select a,local_day,case when p.share_progress then completed end,case when p.share_progress then total end,case when p.share_streak then streak end,case when p.share_heatmap then heatmap_level end,now()
 from circle_profiles p where p.user_id=a
 and (p.share_progress or p.share_streak or p.share_heatmap)
 and ((p.share_progress and completed between 0 and 500 and total between completed and 500) or (not p.share_progress))
 and ((p.share_streak and streak between 0 and 10000) or (not p.share_streak))
 on conflict(user_id,local_date) do update set completed_tasks=excluded.completed_tasks,total_tasks=excluded.total_tasks,streak_days=excluded.streak_days,heatmap_level=excluded.heatmap_level,activity_at=now();
 if not exists(select 1 from circle_profiles where user_id=a and (share_progress or share_streak or share_heatmap)) then
   delete from circle_daily_summaries where user_id=a and local_date=local_day;
 end if;
end $$;

create or replace function public.circle_get_feed()
returns table(user_id uuid,username text,display_name text,avatar_url text,bio text,whatsapp_url text,instagram_url text,is_public boolean,share_heatmap boolean,local_date date,heatmap_date date,completed_tasks integer,total_tasks integer,streak_days integer,heatmap_level integer,activity_at timestamptz)
language plpgsql stable security definer set search_path=pg_catalog,public,pg_temp as $$
begin
 if auth.uid() is null then raise exception 'authentication required'; end if;
 return query select p.user_id,p.username,p.display_name,p.avatar_url,
 case when p.is_public or circle_are_friends(auth.uid(),p.user_id) then p.bio end,
 case when p.is_public or circle_are_friends(auth.uid(),p.user_id) then p.whatsapp_url end,
 case when p.is_public or circle_are_friends(auth.uid(),p.user_id) then p.instagram_url end,p.is_public,p.share_heatmap,
 case when p.share_progress or p.share_heatmap then s.local_date end,case when p.share_heatmap then s.local_date end,case when p.share_progress then s.completed_tasks end,case when p.share_progress then s.total_tasks end,
 case when p.share_streak then s.streak_days end,case when p.share_heatmap then s.heatmap_level end,case when p.share_progress or p.share_heatmap then s.activity_at end
 from circle_daily_summaries s join circle_profiles p on p.user_id=s.user_id
 where (p.is_public or circle_are_friends(auth.uid(),p.user_id))
 and (p.user_id=auth.uid() or circle_are_friends(auth.uid(),p.user_id))
 and (p.share_progress or p.share_streak or p.share_heatmap)
 and (p.share_progress or p.share_heatmap or s.local_date=(select max(s2.local_date) from circle_daily_summaries s2 where s2.user_id=p.user_id))
 and s.local_date >= current_date - 365
 and not exists(select 1 from circle_blocks b where (b.blocker_id=auth.uid() and b.blocked_id=p.user_id) or (b.blocker_id=p.user_id and b.blocked_id=auth.uid()))
 order by s.activity_at desc limit 10000;
end $$;

create or replace function public.circle_get_profile(target uuid)
returns table(user_id uuid,username text,display_name text,avatar_url text,bio text,whatsapp_url text,instagram_url text,is_public boolean,share_progress boolean,share_streak boolean,share_heatmap boolean)
language plpgsql stable security definer set search_path=pg_catalog,public,pg_temp as $$
begin
 if auth.uid() is null then raise exception 'authentication required'; end if;
 if target<>auth.uid() and not exists(select 1 from circle_profiles p where p.user_id=target and (p.is_public or circle_are_friends(auth.uid(),target))) then raise exception 'profile unavailable'; end if;
 if exists(select 1 from circle_blocks b where (b.blocker_id=auth.uid() and b.blocked_id=target) or (b.blocker_id=target and b.blocked_id=auth.uid())) then raise exception 'profile unavailable'; end if;
 return query select p.user_id,p.username,p.display_name,p.avatar_url,p.bio,p.whatsapp_url,p.instagram_url,p.is_public,p.share_progress,p.share_streak,p.share_heatmap from circle_profiles p where p.user_id=target;
end $$;

create or replace function public.circle_get_profile_summaries(target uuid)
returns table(user_id uuid,local_date date,heatmap_date date,completed_tasks integer,total_tasks integer,streak_days integer,heatmap_level integer,activity_at timestamptz)
language plpgsql stable security definer set search_path=pg_catalog,public,pg_temp as $$
begin
 if auth.uid() is null then raise exception 'authentication required'; end if;
 if target<>auth.uid() and not exists(select 1 from circle_profiles p where p.user_id=target and (p.is_public or circle_are_friends(auth.uid(),target))) then raise exception 'profile unavailable'; end if;
 if exists(select 1 from circle_blocks b where (b.blocker_id=auth.uid() and b.blocked_id=target) or (b.blocker_id=target and b.blocked_id=auth.uid())) then raise exception 'profile unavailable'; end if;
 return query select s.user_id,
   case when p.share_progress or p.share_heatmap then s.local_date end,
   case when p.share_heatmap then s.local_date end,
   case when p.share_progress then s.completed_tasks end,
   case when p.share_progress then s.total_tasks end,
   case when p.share_streak then s.streak_days end,
   case when p.share_heatmap then s.heatmap_level end,
   case when p.share_progress or p.share_heatmap then s.activity_at end
 from circle_daily_summaries s join circle_profiles p on p.user_id=s.user_id
 where s.user_id=target and (p.share_progress or p.share_heatmap or s.local_date=(select max(s2.local_date) from circle_daily_summaries s2 where s2.user_id=target))
 and (p.share_progress or p.share_streak or p.share_heatmap) and s.local_date>=current_date-365
 order by s.local_date desc;
end $$;

create or replace function public.circle_list_requests(sent boolean)
returns table(id uuid,other_user_id uuid,username text,display_name text,avatar_url text,created_at timestamptz)
language plpgsql stable security definer set search_path=pg_catalog,public,pg_temp as $$
begin
 return query select r.id,p.user_id,p.username,p.display_name,p.avatar_url,r.created_at
 from circle_friend_requests r join circle_profiles p on p.user_id=case when sent then r.receiver_id else r.sender_id end
 where (case when sent then r.sender_id else r.receiver_id end)=auth.uid() and r.status='pending'
 order by r.created_at desc;
end $$;

create or replace function public.circle_list_friends()
returns table(user_id uuid,username text,display_name text,avatar_url text)
language plpgsql stable security definer set search_path=pg_catalog,public,pg_temp as $$
begin return query select p.user_id,p.username,p.display_name,p.avatar_url from circle_friendships f join circle_profiles p on p.user_id=case when f.user_low=auth.uid() then f.user_high else f.user_low end where auth.uid() in (f.user_low,f.user_high) order by p.display_name; end $$;

create or replace function public.circle_get_notifications()
returns table(id uuid,actor_id uuid,username text,display_name text,kind text,created_at timestamptz,request_id uuid)
language plpgsql stable security definer set search_path=pg_catalog,public,pg_temp as $$
begin return query select n.id,n.actor_id,p.username,p.display_name,n.kind,n.created_at,n.request_id from circle_notifications n join circle_profiles p on p.user_id=n.actor_id where n.recipient_id=auth.uid() and n.read_at is null order by n.created_at desc limit 100; end $$;

create or replace function public.circle_mark_notification_read(notification uuid) returns void
language sql security definer set search_path=pg_catalog,public,pg_temp as $$ update circle_notifications set read_at=now() where id=notification and recipient_id=auth.uid() $$;

do $$ declare f text; begin
 foreach f in array array['circle_search_users(text)','circle_upsert_profile(jsonb)','circle_request_friend(uuid,uuid)','circle_decide_request(uuid,boolean,uuid)','circle_cancel_request(uuid,uuid)','circle_remove_friend(uuid,boolean,uuid)','circle_publish_summary(date,integer,integer,integer,integer,uuid)','circle_get_feed()','circle_get_profile(uuid)','circle_get_profile_summaries(uuid)','circle_list_requests(boolean)','circle_list_friends()','circle_get_notifications()','circle_mark_notification_read(uuid)'] loop
  execute format('revoke all on function public.%s from public,anon',f);
  execute format('grant execute on function public.%s to authenticated',f);
 end loop;
end $$;
