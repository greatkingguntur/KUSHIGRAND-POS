-- Atomic and audited platform-level restaurant status changes.
begin;
create or replace function public.set_restaurant_platform_status(
  p_actor_user_id uuid, p_restaurant_id uuid, p_status text, p_reason text default null
)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare v_restaurant public.restaurants%rowtype;
begin
  if auth.role() <> 'service_role' then
    raise exception 'Trusted service required' using errcode = '42501';
  end if;
  if p_status not in ('active','suspended') then
    raise exception 'Unsupported platform status' using errcode = '22023';
  end if;
  if p_reason is not null and char_length(p_reason)>500 then
    raise exception 'Reason is too long' using errcode = '22023';
  end if;
  update public.restaurants set status=p_status,updated_at=now()
   where id=p_restaurant_id returning * into v_restaurant;
  if not found then
    raise exception 'Restaurant not found' using errcode = 'P0002';
  end if;
  insert into public.platform_audit_events(actor_user_id,action,target_type,target_id,details)
  values(p_actor_user_id,
    case when p_status='suspended' then 'restaurant_suspended' else 'restaurant_reactivated' end,
    'restaurant',p_restaurant_id::text,jsonb_build_object('reason',p_reason));
  return jsonb_build_object('id',v_restaurant.id,'name',v_restaurant.name,'status',v_restaurant.status);
end;
$$;
revoke all on function public.set_restaurant_platform_status(uuid,uuid,text,text) from public,anon,authenticated;
grant execute on function public.set_restaurant_platform_status(uuid,uuid,text,text) to service_role;
commit;
