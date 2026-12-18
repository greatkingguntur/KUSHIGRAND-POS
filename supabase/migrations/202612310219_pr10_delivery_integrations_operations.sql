-- PR10: delivery operations over the existing Hotel Channel Manager integration engine.
begin;

create or replace function public.integration_engine_retry_delivery_event(
 p_restaurant_id uuid,
 p_event_id uuid,
 p_queue text
) returns jsonb
language plpgsql
security definer
set search_path=''
as $$
declare
 v_connection public.integration_engine_connections%rowtype;
 v_event_id uuid;
 v_status text;
begin
 if auth.uid() is null or not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then
  raise exception 'owner_or_manager_access_required' using errcode='42501';
 end if;
 if p_queue not in ('inbox','outbox') then
  raise exception 'queue_must_be_inbox_or_outbox' using errcode='22023';
 end if;

 if p_queue='inbox' then
  update public.integration_engine_inbox i
   set status='received',attempts=0,next_attempt_at=now(),last_error=null,
       processed_at=null,dead_lettered_at=null
   where i.id=p_event_id and i.tenant_kind='restaurant'
    and i.tenant_id=p_restaurant_id and i.status='dead_letter'
   returning i.id,i.connection_ref into v_event_id,v_connection.id;
 else
  update public.integration_engine_outbox o
   set status='queued',attempts=0,next_attempt_at=now(),last_error=null,sent_at=null
   where o.id=p_event_id and o.tenant_kind='restaurant'
    and o.tenant_id=p_restaurant_id and o.status='dead_letter'
   returning o.id,o.connection_ref into v_event_id,v_connection.id;
 end if;
 if v_event_id is null then
  raise exception 'dead_letter_event_not_found_for_restaurant' using errcode='P0002';
 end if;
 select * into v_connection from public.integration_engine_connections
  where id=v_connection.id and tenant_kind='restaurant' and tenant_id=p_restaurant_id;
 if not found or v_connection.connection_status<>'active' then
  raise exception 'delivery_connection_must_be_active_before_replay' using errcode='55000';
 end if;
 insert into public.integration_engine_activity_logs(
  tenant_kind,tenant_id,connection_ref,event_type,status,message,details,actor_user_id
 ) values(
  'restaurant',p_restaurant_id,v_connection.id,'manual_dead_letter_replay','warning',
  'An authorized owner or manager manually requeued a dead-letter delivery integration event.',
  jsonb_build_object('queue',p_queue,'event_id',v_event_id),auth.uid()
 );
 return jsonb_build_object('event_id',v_event_id,'queue',p_queue,'status',case when p_queue='inbox' then 'received' else 'queued' end);
end;
$$;

revoke all on function public.integration_engine_retry_delivery_event(uuid,uuid,text) from public,anon;
grant execute on function public.integration_engine_retry_delivery_event(uuid,uuid,text) to authenticated;

commit;
notify pgrst,'reload schema';
