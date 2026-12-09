-- Let restaurant owners/managers disable a marketplace outlet without granting activation rights.
begin;
create or replace function public.disconnect_online_channel_connection(p_restaurant_id uuid,p_connection_id uuid)
returns void language plpgsql security definer set search_path='' as $$
declare v_user uuid:=auth.uid(); v_channel text; v_status text;
begin
 if v_user is null then raise exception 'Authentication required' using errcode='28000'; end if;
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then raise exception 'Only restaurant owners and managers can disconnect a marketplace outlet' using errcode='42501'; end if;
 if p_restaurant_id is null or p_connection_id is null then raise exception 'Restaurant and outlet are required' using errcode='22023'; end if;
 select channel,connection_status into v_channel,v_status from public.online_channel_connections
  where restaurant_id=p_restaurant_id and id=p_connection_id for update;
 if not found then raise exception 'Marketplace outlet not found' using errcode='P0002'; end if;
 if v_status='disconnected' then return; end if;
 update public.online_channel_connections set connection_status='disconnected',updated_at=now()
  where restaurant_id=p_restaurant_id and id=p_connection_id;
 insert into public.online_order_events(restaurant_id,order_id,channel,event_type,direction,processing_status,payload,processed_at)
 values(p_restaurant_id,null,v_channel,'channel_disconnected_by_restaurant','outbound','processed',
  jsonb_build_object('connection_id',p_connection_id,'actor_user_id',v_user),now());
end; $$;
revoke all on function public.disconnect_online_channel_connection(uuid,uuid) from public,anon;
grant execute on function public.disconnect_online_channel_connection(uuid,uuid) to authenticated;
commit;
notify pgrst,'reload schema';
