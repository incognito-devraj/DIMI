-- The push Edge Function uses the service_role key for these two REST lookups.
-- RLS bypass does not replace SQL table privileges, so grant only the operations
-- the function needs. RLS stays enabled for both tables.
grant select on table public.circle_profiles to service_role;
grant select, delete on table public.circle_push_tokens to service_role;
