-- Keep Circle search responsive and return the relationship state alongside
-- each result. This replaces the client-side friends + sent + received fanout.
create index if not exists circle_profiles_username_prefix
  on public.circle_profiles (username text_pattern_ops);

drop function if exists public.circle_search_users(text);

create function public.circle_search_users(query text)
returns table(
  user_id uuid,
  username text,
  display_name text,
  avatar_url text,
  is_public boolean,
  circle_state text
)
language plpgsql stable security definer
set search_path=pg_catalog,public,pg_temp as $$
declare q text := lower(trim(query));
begin
  if auth.uid() is null then raise exception 'authentication required'; end if;
  if length(q) < 3 or q !~ '^[a-z0-9_.]{3,24}$' then return; end if;

  return query
  select p.user_id, p.username,
    case when p.is_public or circle_are_friends(auth.uid(),p.user_id)
      then p.display_name else '' end,
    case when p.is_public or circle_are_friends(auth.uid(),p.user_id)
      then p.avatar_url else null end,
    p.is_public,
    case
      when circle_are_friends(auth.uid(),p.user_id) then 'friend'
      when exists(select 1 from circle_friend_requests r
        where r.sender_id=auth.uid() and r.receiver_id=p.user_id and r.status='pending')
        then 'requested'
      when exists(select 1 from circle_friend_requests r
        where r.sender_id=p.user_id and r.receiver_id=auth.uid() and r.status='pending')
        then 'received'
      else 'add'
    end
  from public.circle_profiles p
  where p.username like q || '%'
    and p.user_id <> auth.uid()
    and not exists(select 1 from public.circle_blocks b
      where (b.blocker_id=auth.uid() and b.blocked_id=p.user_id)
         or (b.blocker_id=p.user_id and b.blocked_id=auth.uid()))
  order by p.username
  limit 30;
end $$;

revoke all on function public.circle_search_users(text) from public,anon;
grant execute on function public.circle_search_users(text) to authenticated;
