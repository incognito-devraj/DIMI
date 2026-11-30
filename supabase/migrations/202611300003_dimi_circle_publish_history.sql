-- Publish a bounded batch of aggregate Planner activity so Circle can fill
-- the current daily snapshot and the rolling yearly heatmap in one RPC.
create or replace function public.circle_publish_summaries(
  summaries jsonb,
  expected_user uuid
) returns void
language plpgsql security definer
set search_path=pg_catalog,public,pg_temp as $$
declare
  a uuid := auth.uid();
  p public.circle_profiles%rowtype;
  item jsonb;
  day date;
  completed integer;
  total integer;
  streak integer;
  level integer;
begin
  if a is null then raise exception 'authentication required'; end if;
  if expected_user is distinct from a then raise exception 'account context changed'; end if;
  select * into p from public.circle_profiles where user_id=a;
  if not found then raise exception 'profile required'; end if;
  if summaries is null or jsonb_typeof(summaries) <> 'array' then
    raise exception 'invalid summary batch';
  end if;
  if jsonb_array_length(summaries) > 400 then
    raise exception 'invalid summary batch';
  end if;

  for item in select value from jsonb_array_elements(summaries) loop
    day := (item->>'local_day')::date;
    completed := nullif(item->>'completed','')::integer;
    total := nullif(item->>'total','')::integer;
    streak := nullif(item->>'streak','')::integer;
    level := nullif(item->>'heatmap_level','')::integer;

    if day < current_date - 366 or day > current_date + 1 then
      raise exception 'summary date outside allowed range';
    end if;
    if p.share_progress and (completed is null or total is null or completed < 0 or total < completed or total > 500) then
      raise exception 'invalid progress summary';
    end if;
    if p.share_streak and (streak is null or streak < 0 or streak > 10000) then
      raise exception 'invalid streak';
    end if;
    if p.share_heatmap and (level is null or level < 0 or level > 5) then
      raise exception 'invalid heatmap';
    end if;

    insert into public.circle_daily_summaries(
      user_id,local_date,completed_tasks,total_tasks,streak_days,heatmap_level,activity_at
    ) values (
      a,day,
      case when p.share_progress then completed end,
      case when p.share_progress then total end,
      case when p.share_streak then streak end,
      case when p.share_heatmap then level end,
      now()
    )
    on conflict(user_id,local_date) do update set
      completed_tasks=excluded.completed_tasks,
      total_tasks=excluded.total_tasks,
      streak_days=excluded.streak_days,
      heatmap_level=excluded.heatmap_level,
      activity_at=now();
  end loop;
end $$;

revoke all on function public.circle_publish_summaries(jsonb,uuid) from public,anon;
grant execute on function public.circle_publish_summaries(jsonb,uuid) to authenticated;
