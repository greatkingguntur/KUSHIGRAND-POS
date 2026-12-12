-- Mark an accepted invitation as revoked when an owner removes its restaurant membership.
-- Keep the invitation row as an audit/history record; retain the user's Auth identity.
begin;

create or replace function public.delete_restaurant_staff_membership(
  p_restaurant_id uuid,
  p_user_id uuid
) returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_actor uuid := (select auth.uid());
  v_membership public.restaurant_memberships%rowtype;
begin
  if v_actor is null then
    raise exception 'Authentication required' using errcode = '28000';
  end if;
  if p_user_id = v_actor then
    raise exception 'You cannot remove your own membership' using errcode = '42501';
  end if;
  if not public.has_restaurant_role(p_restaurant_id, array['owner']) then
    raise exception 'Only the restaurant owner can manage staff access' using errcode = '42501';
  end if;

  select * into v_membership
    from public.restaurant_memberships
   where restaurant_id = p_restaurant_id and user_id = p_user_id
   for update;
  if not found or lower(v_membership.role) = 'owner' then
    raise exception 'Staff membership not found or cannot be removed' using errcode = 'P0002';
  end if;

  insert into public.audit_events(restaurant_id, actor_user_id, action, entity_type, entity_id, details)
  values (p_restaurant_id, v_actor, 'staff_membership_deleted',
          'restaurant_membership', v_membership.id::text,
          jsonb_build_object('staff_user_id', p_user_id, 'role', v_membership.role, 'previous_status', v_membership.status));

  -- Keep the invitation record but change its state so it no longer appears
  -- as an active accepted staff account in the invitation directory.
  update public.restaurant_staff_invitations
     set status = 'revoked', accepted_by = null, accepted_at = null, updated_at = now()
   where restaurant_id = p_restaurant_id
     and accepted_by = p_user_id
     and status = 'accepted';

  delete from public.restaurant_memberships where id = v_membership.id;
end;
$$;

revoke all on function public.delete_restaurant_staff_membership(uuid,uuid) from public, anon;
grant execute on function public.delete_restaurant_staff_membership(uuid,uuid) to authenticated;

commit;
