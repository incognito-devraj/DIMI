-- Circle profiles support only five validated social accounts. Identifiers
-- and generated canonical URLs are stored separately for safe display/use.
alter table public.circle_profiles
  add column if not exists whatsapp_id text,
  add column if not exists instagram_id text,
  add column if not exists linkedin_id text,
  add column if not exists github_id text,
  add column if not exists youtube_id text,
  add column if not exists youtube_url text;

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
  if uname !~ '^[a-z0-9._+-]{1,64}$' then raise exception 'invalid username'; end if;
  select coalesce(raw_user_meta_data->>'avatar_url',raw_user_meta_data->>'picture')
    into google_avatar from auth.users where id=uid;

  -- Social values are written only through the strict allowlisted RPC below.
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

create or replace function public.circle_upsert_social_profile(payload jsonb)
returns void
language plpgsql security definer
set search_path=pg_catalog,public,pg_temp as $$
declare
  uid uuid := auth.uid();
  wa_id text := nullif(trim(payload->>'whatsapp_id'),'');
  ig_id text := nullif(trim(payload->>'instagram_id'),'');
  li_id text := nullif(trim(payload->>'linkedin_id'),'');
  gh_id text := nullif(trim(payload->>'github_id'),'');
  yt_id text := nullif(trim(payload->>'youtube_id'),'');
  wa_url text := nullif(trim(payload->>'whatsapp_url'),'');
  ig_url text := nullif(trim(payload->>'instagram_url'),'');
  li_url text := nullif(trim(payload->>'linkedin_url'),'');
  gh_url text := nullif(trim(payload->>'github_url'),'');
  yt_url text := nullif(trim(payload->>'youtube_url'),'');
begin
  if uid is null then raise exception 'authentication required'; end if;
  if payload->>'expected_user_id' is distinct from uid::text then
    raise exception 'account context changed';
  end if;

  if wa_id is not null and (wa_id !~ '^[0-9]{8,15}$' or wa_url <> 'https://wa.me/'||wa_id)
    then raise exception 'invalid WhatsApp account'; end if;
  if ig_id is not null and (ig_id !~ '^[a-z0-9._]{1,30}$' or ig_url <> 'https://instagram.com/'||ig_id)
    then raise exception 'invalid Instagram account'; end if;
  if li_id is not null and (li_id !~ '^[a-z0-9-]{3,100}$' or li_url <> 'https://linkedin.com/in/'||li_id)
    then raise exception 'invalid LinkedIn account'; end if;
  if gh_id is not null and (gh_id !~ '^[a-z0-9-]{1,39}$' or left(gh_id,1)='-' or right(gh_id,1)='-' or gh_url <> 'https://github.com/'||gh_id)
    then raise exception 'invalid GitHub account'; end if;
  if yt_id is not null and (
      yt_id !~ '^(@[A-Za-z0-9._-]{3,100}|(channel|c|user)/[A-Za-z0-9_-]{3,100})$'
      or yt_url <> 'https://www.youtube.com/'||yt_id
    ) then raise exception 'invalid YouTube channel'; end if;
  if (wa_id is null) <> (wa_url is null) or
     (ig_id is null) <> (ig_url is null) or
     (li_id is null) <> (li_url is null) or
     (gh_id is null) <> (gh_url is null) or
     (yt_id is null) <> (yt_url is null) then
    raise exception 'social account identifier and URL must be saved together';
  end if;

  update public.circle_profiles p set
    whatsapp_id=wa_id,whatsapp_url=wa_url,
    instagram_id=ig_id,instagram_url=ig_url,
    linkedin_id=li_id,linkedin_url=li_url,
    github_id=gh_id,github_url=gh_url,
    youtube_id=yt_id,youtube_url=yt_url,
    x_url=null,other_social_label=null,other_social_url=null,updated_at=now()
  where p.user_id=uid;
  if not found then raise exception 'profile required'; end if;
end $$;

drop function if exists public.circle_get_profile(uuid);
create function public.circle_get_profile(target uuid)
returns table(
  user_id uuid,username text,display_name text,avatar_url text,
  whatsapp_id text,whatsapp_url text,instagram_id text,instagram_url text,
  linkedin_id text,linkedin_url text,github_id text,github_url text,
  youtube_id text,youtube_url text,is_public boolean,share_progress boolean,
  share_streak boolean,share_heatmap boolean,share_planner boolean
)
language plpgsql stable security definer
set search_path=pg_catalog,public,pg_temp as $$
begin
  if auth.uid() is null then raise exception 'authentication required'; end if;
  if target<>auth.uid() and not exists(
    select 1 from public.circle_profiles p where p.user_id=target
      and (p.is_public or public.circle_are_friends(auth.uid(),target))
  ) then raise exception 'profile unavailable'; end if;
  if exists(select 1 from public.circle_blocks b
    where (b.blocker_id=auth.uid() and b.blocked_id=target)
       or (b.blocker_id=target and b.blocked_id=auth.uid())
  ) then raise exception 'profile unavailable'; end if;
  return query select p.user_id,p.username,p.display_name,p.avatar_url,
    p.whatsapp_id,p.whatsapp_url,p.instagram_id,p.instagram_url,
    p.linkedin_id,p.linkedin_url,p.github_id,p.github_url,p.youtube_id,p.youtube_url,
    p.is_public,p.share_progress,p.share_streak,p.share_heatmap,p.share_planner
  from public.circle_profiles p where p.user_id=target;
end $$;

revoke all on function public.circle_upsert_profile(jsonb) from public,anon;
grant execute on function public.circle_upsert_profile(jsonb) to authenticated;
revoke all on function public.circle_upsert_social_profile(jsonb) from public,anon;
grant execute on function public.circle_upsert_social_profile(jsonb) to authenticated;
revoke all on function public.circle_get_profile(uuid) from public,anon;
grant execute on function public.circle_get_profile(uuid) to authenticated;
notify pgrst,'reload schema';
