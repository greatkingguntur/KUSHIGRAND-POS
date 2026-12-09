-- Enforce partner capabilities when commands are queued, not only when workers claim them.
begin;
create or replace function public.enforce_online_outbox_partner_capability()
returns trigger language plpgsql security definer set search_path='' as $$
declare v_supported boolean:=false;
begin
 if new.action='update_order_status' then
  select exists(
   select 1 from public.online_orders o
   join public.online_channel_capabilities cap on cap.restaurant_id=o.restaurant_id and cap.connection_id=o.connection_id
   join public.online_channel_connections conn on conn.restaurant_id=cap.restaurant_id and conn.id=cap.connection_id
   where o.restaurant_id=new.restaurant_id and o.id=new.order_id and conn.connection_status='active' and cap.updates_order_status
  ) into v_supported;
 elsif new.action='update_item_availability' then
  select exists(
   select 1 from public.online_menu_mappings m
   join public.online_channel_capabilities cap on cap.restaurant_id=m.restaurant_id and cap.connection_id=m.connection_id
   join public.online_channel_connections conn on conn.restaurant_id=cap.restaurant_id and conn.id=cap.connection_id
   where m.restaurant_id=new.restaurant_id and m.id::text=new.payload->>'mapping_id'
    and conn.connection_status='active' and cap.updates_item_availability
  ) into v_supported;
 elsif new.action='update_store_availability' then
  select exists(
   select 1 from public.online_channel_capabilities cap
   join public.online_channel_connections conn on conn.restaurant_id=cap.restaurant_id and conn.id=cap.connection_id
   where cap.restaurant_id=new.restaurant_id and cap.connection_id::text=new.payload->>'connection_id'
    and conn.connection_status='active' and cap.updates_store_availability
  ) into v_supported;
 else
  return new;
 end if;
 if not v_supported then
  raise exception 'No active verified partner capability supports outbox action %',new.action using errcode='55000';
 end if;
 return new;
end; $$;
drop trigger if exists online_order_outbox_require_partner_capability on public.online_order_outbox;
create trigger online_order_outbox_require_partner_capability
 before insert on public.online_order_outbox
 for each row execute function public.enforce_online_outbox_partner_capability();
revoke all on function public.enforce_online_outbox_partner_capability() from public,anon,authenticated;
commit;
notify pgrst,'reload schema';
