-- Cloud command events have no registered consumer handler yet. Prevent
-- new command receipts/events from entering the feed while retaining existing
-- historical rows for audit and cursor continuity.
begin;

alter table public.sync_operation_receipts
  drop constraint if exists sync_operation_receipts_operation_check;
alter table public.sync_operation_receipts
  add constraint sync_operation_receipts_operation_check
  check (operation in ('upsert', 'delete')) not valid;

alter table public.cloud_change_events
  drop constraint if exists cloud_change_events_operation_check;
alter table public.cloud_change_events
  add constraint cloud_change_events_operation_check
  check (operation in ('upsert', 'delete')) not valid;

commit;
