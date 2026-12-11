-- Explicit privileges for the trusted service-role Edge Function client.
-- Client roles remain read-only under their existing RLS policies.
begin;

grant select, insert, update, delete on table public.pos_devices to service_role;
grant select, insert, update, delete on table public.audit_events to service_role;
grant select, insert, update, delete on table public.sync_operation_receipts to service_role;
grant select, insert, update, delete on table public.cloud_change_events to service_role;
grant select, insert, update, delete on table public.pos_device_credentials to service_role;

commit;
