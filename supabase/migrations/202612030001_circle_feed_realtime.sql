-- Fan out privacy-safe Circle feed invalidations over private Supabase
-- Broadcast channels. Friend task rows remain owner-only under dim_tasks RLS;
-- clients refresh their checked RPC projection after receiving this signal.

drop policy if exists circle_feed_broadcast_recipient on realtime.messages;
create policy circle_feed_broadcast_recipient
  on realtime.messages
  for select
  to authenticated
  using (
    extension = 'broadcast'
    and realtime.topic() = 'circle-feed:' || (select auth.uid())::text
  );

create or replace function public.circle_emit_feed_changed(actor uuid)
returns void
language plpgsql
security definer
set search_path = pg_catalog, public, realtime, pg_temp
as $$
declare
  recipient uuid;
  transaction_marker text;
begin
  if actor is null then return; end if;
  -- Summary batches can upsert hundreds of history days in one RPC. Emit one
  -- feed invalidation per actor per transaction, not one message per day.
  transaction_marker := 'dimi.circle_feed_' || actor::text;
  if current_setting(transaction_marker, true) = '1' then return; end if;
  perform set_config(transaction_marker, '1', true);

  for recipient in
    select case when f.user_low = actor then f.user_high else f.user_low end
    from public.circle_friendships f
    join public.circle_profiles p
      on p.user_id = case when f.user_low = actor then f.user_high else f.user_low end
    where actor in (f.user_low, f.user_high)
      and (p.share_planner or p.share_progress or p.share_streak or p.share_heatmap)
      and not exists (
        select 1 from public.circle_blocks b
        where (b.blocker_id = actor and b.blocked_id = p.user_id)
           or (b.blocker_id = p.user_id and b.blocked_id = actor)
      )
  loop
    begin
      perform realtime.send(
        jsonb_build_object('changed', true),
        'circle_feed_changed',
        'circle-feed:' || recipient::text,
        true
      );
    exception when others then
      -- A Realtime outage must never roll back the user's task or summary sync.
      raise warning 'Circle feed broadcast failed: %', sqlerrm;
    end;
  end loop;
end;
$$;

revoke all on function public.circle_emit_feed_changed(uuid) from public, anon, authenticated;

create or replace function public.circle_broadcast_planner_task_change()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, public, pg_temp
as $$
begin
  if tg_op = 'DELETE' then
    if old.is_planner_entry then
      perform public.circle_emit_feed_changed(old.user_id);
    end if;
    return old;
  end if;

  if tg_op = 'INSERT' and not new.is_planner_entry then
    return new;
  end if;

  if tg_op = 'UPDATE' then
    if not old.is_planner_entry and not new.is_planner_entry then return new; end if;
    if row(
      old.user_id, old.is_planner_entry, old.title, old.category, old.local_date,
      old.due_time_hhmm, old.is_completed, old.deleted_at
    ) is not distinct from row(
      new.user_id, new.is_planner_entry, new.title, new.category, new.local_date,
      new.due_time_hhmm, new.is_completed, new.deleted_at
    ) then
      return new;
    end if;
  end if;

  perform public.circle_emit_feed_changed(new.user_id);
  return new;
end;
$$;

drop trigger if exists circle_planner_task_feed_changed on public.dim_tasks;
create trigger circle_planner_task_feed_changed
  after insert or update or delete on public.dim_tasks
  for each row execute function public.circle_broadcast_planner_task_change();

create or replace function public.circle_broadcast_summary_change()
returns trigger
language plpgsql
security definer
set search_path = pg_catalog, public, pg_temp
as $$
declare
  actor uuid;
begin
  if tg_op = 'DELETE' then
    actor := old.user_id;
  else
    if tg_op = 'UPDATE' and row(
      old.local_date, old.completed_tasks, old.total_tasks, old.streak_days,
      old.heatmap_level
    ) is not distinct from row(
      new.local_date, new.completed_tasks, new.total_tasks, new.streak_days,
      new.heatmap_level
    ) then
      return new;
    end if;
    actor := new.user_id;
  end if;

  perform public.circle_emit_feed_changed(actor);
  if tg_op = 'DELETE' then return old; end if;
  return new;
end;
$$;

drop trigger if exists circle_summary_feed_changed on public.circle_daily_summaries;
create trigger circle_summary_feed_changed
  after insert or update or delete on public.circle_daily_summaries
  for each row execute function public.circle_broadcast_summary_change();

revoke all on function public.circle_broadcast_planner_task_change() from public, anon, authenticated;
revoke all on function public.circle_broadcast_summary_change() from public, anon, authenticated;
