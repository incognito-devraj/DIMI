-- Keep Circle usernames lowercase, unique, and consistent across profile edits
-- and username-only search. The existing UNIQUE(username) constraint remains
-- the final concurrency-safe uniqueness guarantee.
alter table public.circle_profiles
  drop constraint if exists circle_profiles_username_check;

alter table public.circle_profiles
  add constraint circle_profiles_username_check
  check (username = lower(username) and username ~ '^[a-z0-9_.]{4,24}$');

create or replace function public.circle_upsert_profile(payload jsonb)
returns void
language plpgsql security definer
set search_path=pg_catalog,public,pg_temp as $$
declare
  uid uuid := auth.uid();
  uname text := lower(trim(payload->>'username'));
  google_avatar text;
begin
  if uid is null then raise exception 'authentication required'; end if;
  if payload->>'expected_user_id' is distinct from uid::text then
    raise exception 'account context changed';
  end if;
  if uname !~ '^[a-z0-9_.]{4,24}$' then raise exception 'invalid username'; end if;
  select coalesce(raw_user_meta_data->>'avatar_url',raw_user_meta_data->>'picture')
    into google_avatar from auth.users where id=uid;

  insert into public.circle_profiles(
    user_id,username,display_name,avatar_url,is_public,share_progress,
    share_streak,share_heatmap,share_planner,updated_at
  ) values (
    uid,uname,left(coalesce(payload->>'display_name',''),80),google_avatar,
    coalesce((payload->>'is_public')::boolean,false),
    coalesce((payload->>'share_progress')::boolean,false),
    coalesce((payload->>'share_streak')::boolean,false),
    coalesce((payload->>'share_heatmap')::boolean,false),
    coalesce((payload->>'share_planner')::boolean,false),now()
  ) on conflict(user_id) do update set
    username=excluded.username,display_name=excluded.display_name,
    avatar_url=coalesce(google_avatar,circle_profiles.avatar_url),
    is_public=excluded.is_public,share_progress=excluded.share_progress,
    share_streak=excluded.share_streak,share_heatmap=excluded.share_heatmap,
    share_planner=excluded.share_planner,updated_at=now();

  update public.circle_daily_summaries s set
    completed_tasks=case when p.share_progress then s.completed_tasks end,
    total_tasks=case when p.share_progress then s.total_tasks end,
    streak_days=case when p.share_streak then s.streak_days end,
    heatmap_level=case when p.share_heatmap then s.heatmap_level end
  from public.circle_profiles p where p.user_id=uid and s.user_id=uid;
  if not exists(select 1 from public.circle_profiles p where p.user_id=uid
      and (p.share_progress or p.share_streak or p.share_heatmap)) then
    delete from public.circle_daily_summaries where user_id=uid;
  end if;
end $$;

create or replace function public.circle_username_available(candidate text)
returns boolean
language plpgsql stable security definer
set search_path=pg_catalog,public,pg_temp as $$
declare uname text := lower(trim(candidate));
begin
  if auth.uid() is null then raise exception 'authentication required'; end if;
  if uname !~ '^[a-z0-9_.]{4,24}$' then raise exception 'invalid username'; end if;
  return not exists (
    select 1 from public.circle_profiles p
    where p.username=uname and p.user_id<>auth.uid()
  );
end $$;

create or replace function public.circle_search_users(query text)
returns table(
  user_id uuid,
  username text,
  display_name text,
  avatar_url text,
  is_public boolean,
  circle_state text
)
language plpgsql stable security definer
set search_path=pg_catalog,public,pg_temp as $$
declare q text := lower(trim(query));
begin
  if auth.uid() is null then raise exception 'authentication required'; end if;
  if length(q) < 4 or q !~ '^[a-z0-9_.]{4,24}$' then return; end if;

  return query
  select p.user_id, p.username,
    case when p.is_public or circle_are_friends(auth.uid(),p.user_id)
      then p.display_name else '' end,
    case when p.is_public or circle_are_friends(auth.uid(),p.user_id)
      then p.avatar_url else null end,
    p.is_public,
    case
      when circle_are_friends(auth.uid(),p.user_id) then 'friend'
      when exists(select 1 from circle_friend_requests r
        where r.sender_id=auth.uid() and r.receiver_id=p.user_id and r.status='pending')
        then 'requested'
      when exists(select 1 from circle_friend_requests r
        where r.sender_id=p.user_id and r.receiver_id=auth.uid() and r.status='pending')
        then 'received'
      else 'add'
    end
  from public.circle_profiles p
  where p.username like replace(q,'_',E'\\_') || '%' escape E'\\'
    and p.user_id <> auth.uid()
    and not exists(select 1 from public.circle_blocks b
      where (b.blocker_id=auth.uid() and b.blocked_id=p.user_id)
         or (b.blocker_id=p.user_id and b.blocked_id=auth.uid()))
  order by p.username
  limit 30;
end $$;

revoke all on function public.circle_upsert_profile(jsonb) from public,anon;
grant execute on function public.circle_upsert_profile(jsonb) to authenticated;
revoke all on function public.circle_username_available(text) from public,anon;
grant execute on function public.circle_username_available(text) to authenticated;
revoke all on function public.circle_search_users(text) from public,anon;
grant execute on function public.circle_search_users(text) to authenticated;

notify pgrst,'reload schema';
