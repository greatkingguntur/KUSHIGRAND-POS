-- Enforce verified partner capabilities before a worker can lease a command.
begin;
create or replace function public.claim_online_order_outbox(p_worker_id text,p_batch_size integer default 20)
returns table(id uuid,restaurant_id uuid,order_id uuid,channel text,action text,idempotency_key text,payload jsonb,attempt_count integer)
language plpgsql security definer set search_path='' as $$
begin
 if coalesce(auth.role(),'')<>'service_role' then raise exception 'Trusted service role required' using errcode='42501'; end if;
 if nullif(trim(coalesce(p_worker_id,'')),'') is null or char_length(p_worker_id)>120 or p_batch_size is null or p_batch_size<1 or p_batch_size>100 then
  raise exception 'Invalid outbox claim parameters' using errcode='22023';
 end if;
 return query
 with candidates as (
  select q.id from public.online_order_outbox q
  where q.delivery_status in ('pending','retrying') and q.next_attempt_at<=now()
   and (q.locked_at is null or q.locked_at<now()-interval '5 minutes')
   and exists(
    select 1 from public.online_channel_capabilities cap
    join public.online_channel_connections conn
      on conn.restaurant_id=cap.restaurant_id and conn.id=cap.connection_id
    where cap.restaurant_id=q.restaurant_id and conn.connection_status='active'
     and (
      (q.action='update_order_status' and cap.updates_order_status and exists(
       select 1 from public.online_orders o where o.restaurant_id=q.restaurant_id and o.id=q.order_id and o.connection_id=cap.connection_id
      ))
      or
      (q.action='update_item_availability' and cap.updates_item_availability and exists(
       select 1 from public.online_menu_mappings m where m.restaurant_id=q.restaurant_id and m.id=(q.payload->>'mapping_id')::uuid and m.connection_id=cap.connection_id
      ))
      or
      (q.action='update_store_availability' and cap.updates_store_availability and q.payload->>'connection_id'=cap.connection_id::text)
     )
   )
  order by q.next_attempt_at,q.created_at for update skip locked limit p_batch_size
 ), claimed as (
  update public.online_order_outbox q set delivery_status='processing',locked_at=now(),locked_by=p_worker_id,
   last_attempt_at=now(),attempt_count=q.attempt_count+1,updated_at=now()
  from candidates c where q.id=c.id returning q.*
 )
 select c.id,c.restaurant_id,c.order_id,c.channel,c.action,c.idempotency_key,c.payload,c.attempt_count from claimed c;
end; $$;
revoke all on function public.claim_online_order_outbox(text,integer) from public,anon,authenticated;
grant execute on function public.claim_online_order_outbox(text,integer) to service_role;
commit;
notify pgrst,'reload schema';
