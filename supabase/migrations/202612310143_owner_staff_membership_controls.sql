-- Owner-controlled restaurant staff suspension and removal.
-- Staff auth identities remain intact; only this restaurant membership changes.
begin;

create or replace function public.set_restaurant_staff_membership_status(
  p_restaurant_id uuid,
  p_user_id uuid,
  p_status text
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
  if p_status not in ('active','suspended') then
    raise exception 'Unsupported membership status' using errcode = '22023';
  end if;
  if p_user_id = v_actor then
    raise exception 'You cannot change your own membership' using errcode = '42501';
  end if;
  if not public.has_restaurant_role(p_restaurant_id, array['owner']) then
    raise exception 'Only the restaurant owner can manage staff access' using errcode = '42501';
  end if;

  select * into v_membership
    from public.restaurant_memberships
   where restaurant_id = p_restaurant_id and user_id = p_user_id
   for update;
  if not found or lower(v_membership.role) = 'owner' then
    raise exception 'Staff membership not found or cannot be changed' using errcode = 'P0002';
  end if;

  update public.restaurant_memberships
     set status = p_status, updated_at = now()
   where id = v_membership.id;

  insert into public.audit_events(restaurant_id, actor_user_id, action, entity_type, entity_id, details)
  values (p_restaurant_id, v_actor,
          case when p_status = 'suspended' then 'staff_membership_deactivated' else 'staff_membership_reactivated' end,
          'restaurant_membership', v_membership.id::text,
          jsonb_build_object('staff_user_id', p_user_id, 'previous_status', v_membership.status, 'new_status', p_status));
end;
$$;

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

  delete from public.restaurant_memberships where id = v_membership.id;
end;
$$;

revoke all on function public.set_restaurant_staff_membership_status(uuid,uuid,text) from public, anon;
grant execute on function public.set_restaurant_staff_membership_status(uuid,uuid,text) to authenticated;
revoke all on function public.delete_restaurant_staff_membership(uuid,uuid) from public, anon;
grant execute on function public.delete_restaurant_staff_membership(uuid,uuid) to authenticated;

commit;
