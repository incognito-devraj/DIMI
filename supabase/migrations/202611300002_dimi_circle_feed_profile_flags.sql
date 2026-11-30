-- Return the sharing flags with the existing Circle feed and friends RPCs.
-- The client can hydrate a friend and their heatmap in one refresh instead
-- of fetching a profile and summary list separately for every friend.

drop function if exists public.circle_get_feed();
create function public.circle_get_feed()
returns table(
  user_id uuid,
  username text,
  display_name text,
  avatar_url text,
  bio text,
  whatsapp_url text,
  instagram_url text,
  is_public boolean,
  share_heatmap boolean,
  share_progress boolean,
  share_streak boolean,
  local_date date,
  heatmap_date date,
  completed_tasks integer,
  total_tasks integer,
  streak_days integer,
  heatmap_level integer,
  activity_at timestamptz
)
language plpgsql stable security definer
set search_path=pg_catalog,public,pg_temp as $$
begin
  if auth.uid() is null then raise exception 'authentication required'; end if;
  return query
  select p.user_id,p.username,p.display_name,p.avatar_url,
    case when p.is_public or circle_are_friends(auth.uid(),p.user_id) then p.bio end,
    case when p.is_public or circle_are_friends(auth.uid(),p.user_id) then p.whatsapp_url end,
    case when p.is_public or circle_are_friends(auth.uid(),p.user_id) then p.instagram_url end,
    p.is_public,p.share_heatmap,p.share_progress,p.share_streak,
    case when p.share_progress or p.share_heatmap then s.local_date end,
    case when p.share_heatmap then s.local_date end,
    case when p.share_progress then s.completed_tasks end,
    case when p.share_progress then s.total_tasks end,
    case when p.share_streak then s.streak_days end,
    case when p.share_heatmap then s.heatmap_level end,
    case when p.share_progress or p.share_heatmap then s.activity_at end
  from public.circle_daily_summaries s
  join public.circle_profiles p on p.user_id=s.user_id
  where (p.is_public or circle_are_friends(auth.uid(),p.user_id))
    and (p.user_id=auth.uid() or circle_are_friends(auth.uid(),p.user_id))
    and (p.share_progress or p.share_streak or p.share_heatmap)
    and (p.share_progress or p.share_heatmap or s.local_date=(
      select max(s2.local_date) from public.circle_daily_summaries s2
      where s2.user_id=p.user_id))
    and s.local_date >= current_date - 365
    and not exists(select 1 from public.circle_blocks b
      where (b.blocker_id=auth.uid() and b.blocked_id=p.user_id)
         or (b.blocker_id=p.user_id and b.blocked_id=auth.uid()))
  order by s.activity_at desc
  limit 15000;
end $$;

drop function if exists public.circle_list_friends();
create function public.circle_list_friends()
returns table(
  user_id uuid,
  username text,
  display_name text,
  avatar_url text,
  share_progress boolean,
  share_streak boolean,
  share_heatmap boolean
)
language plpgsql stable security definer
set search_path=pg_catalog,public,pg_temp as $$
begin
  return query
  select p.user_id,p.username,p.display_name,p.avatar_url,
    p.share_progress,p.share_streak,p.share_heatmap
  from public.circle_friendships f
  join public.circle_profiles p
    on p.user_id=case when f.user_low=auth.uid() then f.user_high else f.user_low end
  where auth.uid() in (f.user_low,f.user_high)
    and not exists(select 1 from public.circle_blocks b
      where (b.blocker_id=auth.uid() and b.blocked_id=p.user_id)
         or (b.blocker_id=p.user_id and b.blocked_id=auth.uid()))
  order by p.display_name;
end $$;

revoke all on function public.circle_get_feed() from public,anon;
grant execute on function public.circle_get_feed() to authenticated;
revoke all on function public.circle_list_friends() from public,anon;
grant execute on function public.circle_list_friends() to authenticated;
