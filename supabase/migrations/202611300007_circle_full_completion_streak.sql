-- SQL-language functions do not expose RETURNS TABLE names as PL/pgSQL
-- variables, avoiding collisions with columns such as user_id/local_date.
create or replace function public.circle_get_feed(start_day date,end_day date)
returns table(
  user_id uuid,username text,display_name text,avatar_url text,bio text,
  whatsapp_url text,instagram_url text,is_public boolean,
  share_heatmap boolean,share_progress boolean,share_streak boolean,
  share_planner boolean,local_date date,heatmap_date date,
  completed_tasks integer,total_tasks integer,streak_days integer,
  heatmap_level integer,activity_at timestamptz
)
language sql stable security definer
set search_path=pg_catalog,public,pg_temp as $$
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
      e.share_planner,e.updated_at,d.local_date::date as local_date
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
    select t.user_id,t.local_date
    from public.dim_tasks t join eligible e on e.user_id=t.user_id
    where t.is_planner_entry and t.deleted_at is null
      and t.local_date between start_day - 366 and end_day
    group by t.user_id,t.local_date
    having count(*) filter(where t.is_completed)=count(*)
  ), streaks as (
    select consecutive.user_id,count(*)::integer as streak_days
    from (
      select done.user_id,done.local_date,
        row_number() over(
          partition by done.user_id order by done.local_date desc
        ) as row_num
      from completed_days done
    ) consecutive
    where consecutive.local_date=end_day-(consecutive.row_num-1)::integer
    group by consecutive.user_id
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
  where auth.uid() is not null
    and start_day is not null and end_day is not null
    and end_day>=start_day and end_day-start_day<=366
  order by d.local_date desc,coalesce(c.activity_at,d.updated_at) desc
  limit 15000
$$;

revoke all on function public.circle_get_feed(date,date) from public,anon;
grant execute on function public.circle_get_feed(date,date) to authenticated;
notify pgrst,'reload schema';
