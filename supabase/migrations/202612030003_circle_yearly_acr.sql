-- Return one privacy-filtered current-year completion rate per Circle member.
-- This avoids depending on a large per-day feed result for yearly ACR.
create or replace function public.circle_get_year_acr(start_day date,end_day date)
returns table(user_id uuid,average_completion_rate integer)
language sql stable security definer
set search_path=pg_catalog,public,pg_temp as $$
  with eligible as (
    select p.user_id
    from public.circle_profiles p
    where (p.user_id=auth.uid() or public.circle_are_friends(auth.uid(),p.user_id))
      and p.share_progress
      and not exists(select 1 from public.circle_blocks b
        where (b.blocker_id=auth.uid() and b.blocked_id=p.user_id)
           or (b.blocker_id=p.user_id and b.blocked_id=auth.uid()))
  ), daily as (
    select t.user_id,t.local_date,
      count(*)::integer as total,
      count(*) filter(where t.is_completed)::integer as completed
    from public.dim_tasks t
    join eligible e on e.user_id=t.user_id
    where t.is_planner_entry and t.deleted_at is null
      and t.local_date between start_day and end_day
    group by t.user_id,t.local_date
  )
  select d.user_id,
    round(avg(d.completed::numeric/nullif(d.total,0))*100)::integer
      as average_completion_rate
  from daily d
  where auth.uid() is not null
    and start_day is not null and end_day is not null
    and end_day>=start_day and end_day-start_day<=366
  group by d.user_id
$$;

revoke all on function public.circle_get_year_acr(date,date) from public,anon;
grant execute on function public.circle_get_year_acr(date,date) to authenticated;
notify pgrst,'reload schema';
