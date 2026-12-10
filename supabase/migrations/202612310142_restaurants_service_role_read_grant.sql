-- The invite-staff Edge Function uses the Supabase service-role client to
-- validate the restaurant independently of caller RLS. BYPASSRLS does not
-- replace PostgreSQL table privileges, so grant the minimum required read.
grant select on table public.restaurants to service_role;
