-- Circle task rows stay protected by dim_tasks' owner-only RLS. Friends can
-- receive a small, bounded projection only through this checked RPC.
alter table public.circle_profiles
  add column if not exists share_planner boolean not null default false;

create index if not exists dim_tasks_circle_planner_date_idx
  on public.dim_tasks(user_id,local_date)
  where is_planner_entry and deleted_at is null;

create or replace function public.circle_set_planner_sharing(
  enabled boolean,
  expected_user uuid
) returns void
language plpgsql security definer
set search_path=pg_catalog,public,pg_temp as $$
begin
  if auth.uid() is null then raise exception 'authentication required'; end if;
  if expected_user is distinct from auth.uid() then raise exception 'account context changed'; end if;
  update public.circle_profiles set share_planner=enabled,updated_at=now()
    where user_id=auth.uid();
  if not found then raise exception 'profile required'; end if;
end $$;

drop function if exists public.circle_get_shared_planner_tasks(date,date);
create function public.circle_get_shared_planner_tasks(
  start_day date,
  end_day date
)
returns table(
  user_id uuid,
  task_id uuid,
  title text,
  category text,
  local_date date,
  due_time_hhmm text,
  is_completed boolean
)
language plpgsql stable security definer
set search_path=pg_catalog,public,pg_temp as $$
begin
  if auth.uid() is null then raise exception 'authentication required'; end if;
  if start_day is null or end_day is null or end_day < start_day or end_day-start_day > 31 then
    raise exception 'invalid planner date range';
  end if;
  return query
  select t.user_id,t.id,t.title,t.category,t.local_date,t.due_time_hhmm,t.is_completed
  from public.dim_tasks t
  join public.circle_profiles p on p.user_id=t.user_id
  where t.is_planner_entry and t.deleted_at is null
    and t.local_date between start_day and end_day
    and t.user_id <> auth.uid()
    and p.share_planner
    and public.circle_are_friends(auth.uid(),t.user_id)
    and not exists(select 1 from public.circle_blocks b
      where (b.blocker_id=auth.uid() and b.blocked_id=t.user_id)
         or (b.blocker_id=t.user_id and b.blocked_id=auth.uid()))
  order by t.user_id,t.local_date,t.due_time_hhmm nulls last,t.created_at
  limit 2000;
end $$;

drop function if exists public.circle_get_profile(uuid);
create function public.circle_get_profile(target uuid)
returns table(
  user_id uuid,username text,display_name text,avatar_url text,bio text,
  whatsapp_url text,instagram_url text,is_public boolean,
  share_progress boolean,share_streak boolean,share_heatmap boolean,
  share_planner boolean
)
language plpgsql stable security definer
set search_path=pg_catalog,public,pg_temp as $$
begin
  if auth.uid() is null then raise exception 'authentication required'; end if;
  if target<>auth.uid() and not exists(select 1 from public.circle_profiles p
    where p.user_id=target and (p.is_public or public.circle_are_friends(auth.uid(),target)))
  then raise exception 'profile unavailable'; end if;
  if exists(select 1 from public.circle_blocks b
    where (b.blocker_id=auth.uid() and b.blocked_id=target)
       or (b.blocker_id=target and b.blocked_id=auth.uid()))
  then raise exception 'profile unavailable'; end if;
  return query select p.user_id,p.username,p.display_name,p.avatar_url,p.bio,
    p.whatsapp_url,p.instagram_url,p.is_public,p.share_progress,p.share_streak,
    p.share_heatmap,p.share_planner
  from public.circle_profiles p where p.user_id=target;
end $$;

drop function if exists public.circle_get_feed();
drop function if exists public.circle_get_feed(date,date);
create function public.circle_get_feed(start_day date,end_day date)
returns table(
  user_id uuid,username text,display_name text,avatar_url text,bio text,
  whatsapp_url text,instagram_url text,is_public boolean,
  share_heatmap boolean,share_progress boolean,share_streak boolean,
  share_planner boolean,local_date date,heatmap_date date,
  completed_tasks integer,total_tasks integer,streak_days integer,
  heatmap_level integer,activity_at timestamptz
)
language plpgsql stable security definer
set search_path=pg_catalog,public,pg_temp as $$
begin
  if auth.uid() is null then raise exception 'authentication required'; end if;
  if start_day is null or end_day is null or end_day < start_day or end_day-start_day > 366 then
    raise exception 'invalid feed date range';
  end if;
  return query
  with eligible as (
    select p.* from public.circle_profiles p
    where (p.user_id=auth.uid() or public.circle_are_friends(auth.uid(),p.user_id))
      and (p.share_progress or p.share_streak or p.share_heatmap)
      and not exists(select 1 from public.circle_blocks b
        where (b.blocker_id=auth.uid() and b.blocked_id=p.user_id)
           or (b.blocker_id=p.user_id and b.blocked_id=auth.uid()))
  ), days as (
    select e.user_id,e.username,e.display_name,e.avatar_url,e.bio,e.whatsapp_url,
      e.instagram_url,e.is_public,e.share_heatmap,e.share_progress,e.share_streak,
      e.share_planner,d.local_date::date as local_date
    from eligible e
    cross join lateral generate_series(
      case when e.share_heatmap then start_day else end_day end,
      end_day,interval '1 day'
    ) as d(local_date)
  ), counts as (
    select t.user_id,t.local_date,
      count(*)::integer as total,
      count(*) filter(where t.is_completed)::integer as completed,
      max(t.updated_at) as activity_at
    from public.dim_tasks t
    join eligible e on e.user_id=t.user_id
    where t.is_planner_entry and t.deleted_at is null
      and t.local_date between start_day and end_day
    group by t.user_id,t.local_date
  ), completed_days as (
    select distinct t.user_id,t.local_date
    from public.dim_tasks t join eligible e on e.user_id=t.user_id
    where t.is_planner_entry and t.deleted_at is null and t.is_completed
      and t.local_date between start_day - 366 and end_day
  ), streaks as (
    select cd.user_id,count(*)::integer as streak_days
    from (
      select user_id,local_date,
        row_number() over(partition by user_id order by local_date desc) as row_num
      from completed_days
    ) cd
    where cd.local_date=end_day-(cd.row_num-1)::integer
    group by cd.user_id
  )
  select d.user_id,d.username,d.display_name,d.avatar_url,
    case when d.is_public or public.circle_are_friends(auth.uid(),d.user_id) then d.bio end,
    case when d.is_public or public.circle_are_friends(auth.uid(),d.user_id) then d.whatsapp_url end,
    case when d.is_public or public.circle_are_friends(auth.uid(),d.user_id) then d.instagram_url end,
    d.is_public,d.share_heatmap,d.share_progress,d.share_streak,d.share_planner,
    d.local_date,
    case when d.share_heatmap then d.local_date end,
    case when d.share_progress then coalesce(c.completed,0) end,
    case when d.share_progress then coalesce(c.total,0) end,
    case when d.share_streak and d.local_date=end_day then coalesce(s.streak_days,0) end,
    case when d.share_heatmap then
      case when coalesce(c.total,0)=0 or coalesce(c.completed,0)=0 then 0
        when c.completed::numeric/c.total < .25 then 1
        when c.completed::numeric/c.total < .50 then 2
        when c.completed::numeric/c.total < .75 then 3
        when c.completed < c.total then 4 else 5 end
    end,
    coalesce(c.activity_at,d.updated_at)
  from days d
  left join counts c on c.user_id=d.user_id and c.local_date=d.local_date
  left join streaks s on s.user_id=d.user_id
  order by d.local_date desc,coalesce(c.activity_at,d.updated_at) desc
  limit 15000;
end $$;

drop function if exists public.circle_list_friends();
create function public.circle_list_friends()
returns table(
  user_id uuid,username text,display_name text,avatar_url text,
  share_progress boolean,share_streak boolean,share_heatmap boolean,
  share_planner boolean
)
language plpgsql stable security definer
set search_path=pg_catalog,public,pg_temp as $$
begin
  if auth.uid() is null then raise exception 'authentication required'; end if;
  return query select p.user_id,p.username,p.display_name,p.avatar_url,
    p.share_progress,p.share_streak,p.share_heatmap,p.share_planner
  from public.circle_friendships f
  join public.circle_profiles p
    on p.user_id=case when f.user_low=auth.uid() then f.user_high else f.user_low end
  where auth.uid() in (f.user_low,f.user_high)
    and not exists(select 1 from public.circle_blocks b
      where (b.blocker_id=auth.uid() and b.blocked_id=p.user_id)
         or (b.blocker_id=p.user_id and b.blocked_id=auth.uid()))
  order by p.display_name;
end $$;

revoke all on function public.circle_set_planner_sharing(boolean,uuid) from public,anon;
grant execute on function public.circle_set_planner_sharing(boolean,uuid) to authenticated;
revoke all on function public.circle_get_shared_planner_tasks(date,date) from public,anon;
grant execute on function public.circle_get_shared_planner_tasks(date,date) to authenticated;
revoke all on function public.circle_get_profile(uuid) from public,anon;
grant execute on function public.circle_get_profile(uuid) to authenticated;
revoke all on function public.circle_get_feed(date,date) from public,anon;
grant execute on function public.circle_get_feed(date,date) to authenticated;
revoke all on function public.circle_list_friends() from public,anon;
grant execute on function public.circle_list_friends() to authenticated;

notify pgrst,'reload schema';
