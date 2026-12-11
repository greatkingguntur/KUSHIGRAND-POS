-- Hard-delete staff invitation and terminal records with their associated history.
-- These operations are restricted to trusted service-role calls; the Edge Functions
-- perform the authenticated owner/manager check before invoking them.
begin;

create or replace function public.hard_delete_staff_invitation(
  p_restaurant_id uuid,
  p_invitation_id uuid
)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_deleted integer;
begin
  if auth.role() <> 'service_role' then
    raise exception 'Trusted service required' using errcode = '42501';
  end if;

  delete from public.audit_events
   where restaurant_id = p_restaurant_id
     and (
       (entity_type = 'restaurant_staff_invitation' and entity_id = p_invitation_id::text)
       or details->>'invitation_id' = p_invitation_id::text
     );

  delete from public.restaurant_staff_invitations
   where id = p_invitation_id and restaurant_id = p_restaurant_id;
  get diagnostics v_deleted = row_count;
  return v_deleted = 1;
end;
$$;

create or replace function public.hard_delete_pos_device(
  p_restaurant_id uuid,
  p_device_id uuid
)
returns boolean
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_deleted integer;
begin
  if auth.role() <> 'service_role' then
    raise exception 'Trusted service required' using errcode = '42501';
  end if;

  -- Remove every retained record tied to this terminal, including audit and
  -- idempotency history, before deleting the device row (FKs use RESTRICT).
  delete from public.audit_events
   where restaurant_id = p_restaurant_id
     and (device_id = p_device_id
          or (entity_type = 'pos_device' and entity_id = p_device_id::text));

  delete from public.sync_operation_receipts
   where restaurant_id = p_restaurant_id and device_id = p_device_id;

  delete from public.pos_device_credentials
   where restaurant_id = p_restaurant_id and device_id = p_device_id;

  delete from public.cloud_change_events
   where restaurant_id = p_restaurant_id
     and entity_type = 'pos_device'
     and entity_id = p_device_id::text;

  delete from public.pos_devices
   where id = p_device_id and restaurant_id = p_restaurant_id;
  get diagnostics v_deleted = row_count;
  return v_deleted = 1;
end;
$$;

revoke all on function public.hard_delete_staff_invitation(uuid, uuid) from public, anon, authenticated;
revoke all on function public.hard_delete_pos_device(uuid, uuid) from public, anon, authenticated;
grant execute on function public.hard_delete_staff_invitation(uuid, uuid) to service_role;
grant execute on function public.hard_delete_pos_device(uuid, uuid) to service_role;

commit;
