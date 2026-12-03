-- PostgreSQL custom setting names cannot contain hyphens. Strip them from the
-- UUID used in circle_emit_feed_changed's per-transaction marker so planner
-- task writes do not fail while emitting realtime notifications.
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
  transaction_marker := 'dimi.circle_feed_' || replace(actor::text, '-', '');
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
