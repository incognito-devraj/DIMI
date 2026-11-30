-- Preserve the no-argument RPC used by the previous stable Android release.
-- The newer client calls the bounded date-range overload directly.
create or replace function public.circle_get_feed()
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
language sql stable security definer
set search_path=pg_catalog,public,pg_temp as $$
  select f.user_id,f.username,f.display_name,f.avatar_url,f.bio,
    f.whatsapp_url,f.instagram_url,f.is_public,f.share_heatmap,
    f.share_progress,f.share_streak,f.local_date,f.heatmap_date,
    f.completed_tasks,f.total_tasks,f.streak_days,f.heatmap_level,f.activity_at
  from public.circle_get_feed(current_date - 365,current_date) f
$$;

revoke all on function public.circle_get_feed() from public,anon;
grant execute on function public.circle_get_feed() to authenticated;

notify pgrst,'reload schema';
