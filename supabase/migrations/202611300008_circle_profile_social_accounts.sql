alter table public.circle_profiles
  add column if not exists x_url text,
  add column if not exists linkedin_url text,
  add column if not exists github_url text,
  add column if not exists other_social_label text,
  add column if not exists other_social_url text;

create or replace function public.circle_upsert_profile(payload jsonb)
returns void
language plpgsql security definer
set search_path=pg_catalog,public,pg_temp as $$
declare
  uid uuid := auth.uid();
  uname text := lower(trim(payload->>'username'));
  google_avatar text;
  whatsapp_value text := nullif(trim(payload->>'whatsapp_url'),'');
  instagram_value text := nullif(trim(payload->>'instagram_url'),'');
  x_value text := nullif(trim(payload->>'x_url'),'');
  linkedin_value text := nullif(trim(payload->>'linkedin_url'),'');
  github_value text := nullif(trim(payload->>'github_url'),'');
  other_value text := nullif(trim(payload->>'other_social_url'),'');
begin
  if uid is null then raise exception 'authentication required'; end if;
  if payload->>'expected_user_id' is distinct from uid::text then
    raise exception 'account context changed';
  end if;
  select coalesce(raw_user_meta_data->>'avatar_url',raw_user_meta_data->>'picture')
    into google_avatar from auth.users where id=uid;
  if whatsapp_value is not null and whatsapp_value !~* '^https?://' then
    whatsapp_value := 'https://wa.me/' || regexp_replace(whatsapp_value,'[^0-9]','','g');
  end if;
  if instagram_value is not null and instagram_value !~* '^https?://' then
    instagram_value := 'https://instagram.com/' || ltrim(instagram_value,'@');
  end if;
  if x_value is not null and x_value !~* '^https?://' then
    x_value := 'https://x.com/' || ltrim(x_value,'@');
  end if;
  if linkedin_value is not null and linkedin_value !~* '^https?://' then
    linkedin_value := 'https://linkedin.com/in/' || ltrim(linkedin_value,'@');
  end if;
  if github_value is not null and github_value !~* '^https?://' then
    github_value := 'https://github.com/' || ltrim(github_value,'@');
  end if;
  if other_value is not null and other_value !~* '^https?://' then
    other_value := 'https://' || other_value;
  end if;

  insert into public.circle_profiles(
    user_id,username,display_name,bio,avatar_url,whatsapp_url,instagram_url,
    x_url,linkedin_url,github_url,other_social_label,other_social_url,
    is_public,share_progress,share_streak,share_heatmap,share_planner,updated_at
  ) values (
    uid,uname,left(coalesce(payload->>'display_name',''),80),
    nullif(left(payload->>'bio',240),''),google_avatar,
    case when whatsapp_value like 'https://%' then left(whatsapp_value,500) end,
    case when instagram_value like 'https://%' then left(instagram_value,500) end,
    case when x_value like 'https://%' then left(x_value,500) end,
    case when linkedin_value like 'https://%' then left(linkedin_value,500) end,
    case when github_value like 'https://%' then left(github_value,500) end,
    nullif(left(trim(payload->>'other_social_label'),40),''),
    case when other_value like 'https://%' then left(other_value,500) end,
    coalesce((payload->>'is_public')::boolean,false),
    coalesce((payload->>'share_progress')::boolean,false),
    coalesce((payload->>'share_streak')::boolean,false),
    coalesce((payload->>'share_heatmap')::boolean,false),
    coalesce((payload->>'share_planner')::boolean,false),now()
  ) on conflict(user_id) do update set
    username=excluded.username,display_name=excluded.display_name,bio=excluded.bio,
    avatar_url=coalesce(google_avatar,excluded.avatar_url),
    whatsapp_url=excluded.whatsapp_url,instagram_url=excluded.instagram_url,
    x_url=excluded.x_url,linkedin_url=excluded.linkedin_url,
    github_url=excluded.github_url,other_social_label=excluded.other_social_label,
    other_social_url=excluded.other_social_url,is_public=excluded.is_public,
    share_progress=excluded.share_progress,share_streak=excluded.share_streak,
    share_heatmap=excluded.share_heatmap,share_planner=excluded.share_planner,
    updated_at=now();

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
begin
  if uid is null then raise exception 'authentication required'; end if;
  if payload->>'expected_user_id' is distinct from uid::text then
    raise exception 'account context changed';
  end if;
  update public.circle_profiles p set
    whatsapp_url=case when nullif(trim(payload->>'whatsapp_url'),'') is null then null
      when payload->>'whatsapp_url' ~* '^https?://' then left(payload->>'whatsapp_url',500)
      else 'https://wa.me/' || left(regexp_replace(payload->>'whatsapp_url','[^0-9]','','g'),40) end,
    instagram_url=case when nullif(trim(payload->>'instagram_url'),'') is null then null
      when payload->>'instagram_url' ~* '^https?://' then left(payload->>'instagram_url',500)
      else 'https://instagram.com/' || left(ltrim(trim(payload->>'instagram_url'),'@'),100) end,
    x_url=case when nullif(trim(payload->>'x_url'),'') is null then null
      when payload->>'x_url' ~* '^https?://' then left(payload->>'x_url',500)
      else 'https://x.com/' || left(ltrim(trim(payload->>'x_url'),'@'),100) end,
    linkedin_url=case when nullif(trim(payload->>'linkedin_url'),'') is null then null
      when payload->>'linkedin_url' ~* '^https?://' then left(payload->>'linkedin_url',500)
      else 'https://linkedin.com/in/' || left(ltrim(trim(payload->>'linkedin_url'),'@'),100) end,
    github_url=case when nullif(trim(payload->>'github_url'),'') is null then null
      when payload->>'github_url' ~* '^https?://' then left(payload->>'github_url',500)
      else 'https://github.com/' || left(ltrim(trim(payload->>'github_url'),'@'),100) end,
    other_social_label=nullif(left(trim(payload->>'other_social_label'),40),''),
    other_social_url=case when nullif(trim(payload->>'other_social_url'),'') is null then null
      when payload->>'other_social_url' ~* '^https?://' then left(payload->>'other_social_url',500)
      else 'https://' || left(trim(payload->>'other_social_url'),490) end,
    updated_at=now()
  where p.user_id=uid;
  if not found then raise exception 'profile required'; end if;
end $$;

drop function if exists public.circle_get_profile(uuid);
create function public.circle_get_profile(target uuid)
returns table(
  user_id uuid,username text,display_name text,avatar_url text,bio text,
  whatsapp_url text,instagram_url text,x_url text,linkedin_url text,
  github_url text,other_social_label text,other_social_url text,
  is_public boolean,share_progress boolean,share_streak boolean,
  share_heatmap boolean,share_planner boolean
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
  return query select p.user_id,p.username,p.display_name,p.avatar_url,p.bio,
    p.whatsapp_url,p.instagram_url,p.x_url,p.linkedin_url,p.github_url,
    p.other_social_label,p.other_social_url,p.is_public,p.share_progress,
    p.share_streak,p.share_heatmap,p.share_planner
  from public.circle_profiles p where p.user_id=target;
end $$;

revoke all on function public.circle_upsert_profile(jsonb) from public,anon;
grant execute on function public.circle_upsert_profile(jsonb) to authenticated;
revoke all on function public.circle_get_profile(uuid) from public,anon;
grant execute on function public.circle_get_profile(uuid) to authenticated;
revoke all on function public.circle_upsert_social_profile(jsonb) from public,anon;
grant execute on function public.circle_upsert_social_profile(jsonb) to authenticated;
notify pgrst,'reload schema';
