-- PR5: durable Waiter order and Kitchen KOT synchronization.
begin;

alter table public.restaurant_orders
  add column if not exists sync_source_id text,
  add column if not exists source_order_number text,
  add column if not exists customer_phone text,
  add column if not exists service_charge_paise integer not null default 0,
  add column if not exists cgst_paise integer not null default 0,
  add column if not exists sgst_paise integer not null default 0,
  add column if not exists igst_paise integer not null default 0,
  add column if not exists gst_rate_basis_points integer not null default 0,
  add column if not exists gst_treatment text,
  add column if not exists gst_tax_mode text;

do $pr5$
declare c record;
begin
  for c in
    select conname from pg_constraint
     where conrelid='public.restaurant_orders'::regclass
       and contype='c'
       and pg_get_constraintdef(oid) ilike '%total_paise%'
       and pg_get_constraintdef(oid) ilike '%subtotal_paise%'
       and pg_get_constraintdef(oid) ilike '%discount_paise%'
       and pg_get_constraintdef(oid) ilike '%tax_paise%'
  loop
    execute format('alter table public.restaurant_orders drop constraint %I',c.conname);
  end loop;
end
$pr5$;
alter table public.restaurant_orders
  add constraint restaurant_orders_total_with_service_charge_check
  check (total_paise = subtotal_paise - discount_paise + service_charge_paise
    + case when gst_tax_mode='inclusive' then 0 else tax_paise end);
alter table public.restaurant_orders
  add constraint restaurant_orders_sync_amounts_check
  check (service_charge_paise >= 0 and cgst_paise >= 0 and sgst_paise >= 0
    and igst_paise >= 0 and gst_rate_basis_points between 0 and 10000);

alter table public.restaurant_order_items
  add column if not exists sync_source_id text,
  add column if not exists sku_snapshot text;
alter table public.kitchen_tickets
  add column if not exists sync_source_id text,
  add column if not exists station_id uuid,
  add column if not exists source_ticket_number text;

-- The Web schema originally allowed only one ticket per order. A routed KOT
-- may have one ticket per station, so preserve existing rows and remove that
-- obsolete uniqueness restriction.
alter table public.kitchen_tickets
  drop constraint if exists kitchen_tickets_restaurant_id_order_id_key;
create unique index if not exists restaurant_orders_sync_source_uidx
  on public.restaurant_orders(restaurant_id,sync_source_id) where sync_source_id is not null;
create unique index if not exists restaurant_order_items_sync_source_uidx
  on public.restaurant_order_items(restaurant_id,sync_source_id) where sync_source_id is not null;
create unique index if not exists kitchen_tickets_sync_source_uidx
  on public.kitchen_tickets(restaurant_id,sync_source_id) where sync_source_id is not null;

create table if not exists public.kitchen_ticket_items (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants(id) on delete restrict,
  sync_source_id text not null,
  kitchen_ticket_id uuid not null,
  order_item_id uuid not null,
  quantity numeric(10,3) not null check(quantity > 0 and quantity <= 10000),
  status text not null default 'queued'
    check(status in ('queued','preparing','ready','served','cancelled')),
  kitchen_note text,
  updated_at timestamptz not null default now(),
  unique(restaurant_id,id),
  unique(restaurant_id,sync_source_id),
  foreign key(restaurant_id,kitchen_ticket_id)
    references public.kitchen_tickets(restaurant_id,id) on delete cascade,
  foreign key(restaurant_id,order_item_id)
    references public.restaurant_order_items(restaurant_id,id) on delete restrict
);
-- Backfill pre-PR5 Web KOT rows without changing historical order snapshots.
insert into public.kitchen_ticket_items(
  restaurant_id,sync_source_id,kitchen_ticket_id,order_item_id,quantity,status,updated_at
)
select kt.restaurant_id,md5('web-kot-item:'||oi.id::text),kt.id,oi.id,oi.quantity,
  case oi.status when 'pending' then 'queued' else oi.status end,oi.updated_at
from public.kitchen_tickets kt
join public.restaurant_order_items oi
  on oi.restaurant_id=kt.restaurant_id and oi.order_id=kt.order_id
on conflict(restaurant_id,sync_source_id) do nothing;

create index if not exists kitchen_ticket_items_ticket_idx
  on public.kitchen_ticket_items(restaurant_id,kitchen_ticket_id,status);

do $pr5pub$
begin
  if exists(select 1 from pg_publication where pubname='supabase_realtime')
     and not exists(select 1 from pg_publication_tables
       where pubname='supabase_realtime' and schemaname='public' and tablename='kitchen_ticket_items') then
    alter publication supabase_realtime add table public.kitchen_ticket_items;
  end if;
end
$pr5pub$;

alter table public.kitchen_ticket_items enable row level security;
revoke all on public.kitchen_ticket_items from anon;
grant select,insert,update,delete on public.kitchen_ticket_items to authenticated;
drop policy if exists "kitchen ticket items read members" on public.kitchen_ticket_items;
create policy "kitchen ticket items read members" on public.kitchen_ticket_items
 for select to authenticated using(public.is_restaurant_member(restaurant_id));
drop policy if exists "kitchen ticket items manage kitchen" on public.kitchen_ticket_items;
create policy "kitchen ticket items manage kitchen" on public.kitchen_ticket_items
 for all to authenticated
 using(public.has_restaurant_role(restaurant_id,array['owner','manager','kitchen','server']))
 with check(public.has_restaurant_role(restaurant_id,array['owner','manager','kitchen','server']));

alter function public.apply_sync_canonical_entity(uuid,uuid,text,text,text,jsonb)
  rename to apply_sync_canonical_entity_pr5_base;

create or replace function public.apply_sync_canonical_entity(
  p_actor_user_id uuid,
  p_restaurant_id uuid,
  p_entity_type text,
  p_entity_id text,
  p_operation text,
  p_payload jsonb
) returns void
language plpgsql security definer set search_path=''
as $pr5$
declare
  v_role text;
  v_id uuid;
  v_item jsonb;
  v_ticket jsonb;
  v_ticket_item jsonb;
  v_item_id uuid;
  v_ticket_id uuid;
  v_station_id uuid;
  v_menu_item_id uuid;
  v_table_id uuid;
  v_quantity numeric;
  v_status text;
  v_current_status text;
  v_item_status text;
  v_name text;
  v_sku text;
  v_order_id uuid;
  v_existing uuid;
  v_created_at timestamptz;
begin
  if p_actor_user_id is null or p_restaurant_id is null or p_entity_id is null
     or p_payload is null or jsonb_typeof(p_payload)<>'object' then
    raise exception 'Invalid canonical sync identity or payload' using errcode='22023';
  end if;
  select m.role into v_role
    from public.restaurant_memberships m
    join public.restaurants r on r.id=m.restaurant_id
   where m.restaurant_id=p_restaurant_id and m.user_id=p_actor_user_id
     and m.status='active' and r.status='active';
  if not found then raise exception 'Active restaurant membership required' using errcode='42501'; end if;
  if p_operation not in ('upsert','delete') then
    raise exception 'Unsupported canonical operation' using errcode='22023';
  end if;
  if p_payload ? 'id' and p_payload->>'id'<>p_entity_id then
    raise exception 'Payload entity ID does not match operation identity' using errcode='22023';
  end if;
  if p_entity_type in ('order','kot_ticket','kot_item_status','kot_item_cancelled','kot_item_modified') then
    if p_operation<>'upsert' then raise exception 'Waiter and KOT records cannot be hard-deleted' using errcode='22023'; end if;
    if p_entity_type='order' and v_role not in ('owner','manager','server','cashier') then
      raise exception 'Waiter or cashier access required to synchronize orders' using errcode='42501';
    elsif p_entity_type<>'order' and v_role not in ('owner','manager','server','kitchen') then
      raise exception 'Kitchen or waiter access required to synchronize KOT updates' using errcode='42501';
    end if;
    perform set_config('app.sync_ingestion','true',true);
  else
    perform public.apply_sync_canonical_entity_pr5_base(
      p_actor_user_id,p_restaurant_id,p_entity_type,p_entity_id,p_operation,p_payload
    );
    return;
  end if;

  if p_entity_type='order' then
    if jsonb_typeof(p_payload->'items')<>'array'
       or jsonb_array_length(p_payload->'items') not between 1 and 200 then
      raise exception 'Waiter order must include 1 to 200 immutable item snapshots' using errcode='22023';
    end if;
    if jsonb_typeof(coalesce(p_payload->'kot_tickets','[]'::jsonb))<>'array'
       or jsonb_array_length(coalesce(p_payload->'kot_tickets','[]'::jsonb))>100 then
      raise exception 'Order KOT ticket snapshot is invalid' using errcode='22023';
    end if;
    v_id := p_entity_id::uuid;
    v_created_at := to_timestamp((p_payload->>'created_at_utc_ms')::numeric/1000.0);
    v_table_id := null;
    if nullif(p_payload->>'table_id','') is not null then
      select t.id into v_table_id from public.dining_tables t
       where t.restaurant_id=p_restaurant_id
         and (t.id::text=p_payload->>'table_id' or t.sync_source_id=p_payload->>'table_id')
       limit 1;
    end if;
    insert into public.restaurant_orders(
      id,restaurant_id,table_id,source,status,guest_count,customer_name,customer_phone,notes,
      subtotal_paise,discount_paise,service_charge_paise,tax_paise,cgst_paise,sgst_paise,igst_paise,
      gst_rate_basis_points,gst_treatment,gst_tax_mode,total_paise,tax_mode,tax_rate,
      created_by,assigned_to,submitted_at,created_at,updated_at,sync_source_id,source_order_number
    ) values (
      v_id,p_restaurant_id,v_table_id,'waiter','submitted',
      coalesce((p_payload->>'guest_count')::integer,1),
      nullif(trim(p_payload->>'customer_name'),''),
      nullif(trim(p_payload->>'customer_phone'),''),
      coalesce(p_payload->>'notes',''),
      (p_payload->>'subtotal_paise')::integer,
      coalesce((p_payload->>'discount_paise')::integer,0),
      coalesce((p_payload->>'service_charge_paise')::integer,0),
      (p_payload->>'tax_paise')::integer,
      coalesce((p_payload->>'cgst_paise')::integer,0),
      coalesce((p_payload->>'sgst_paise')::integer,0),
      coalesce((p_payload->>'igst_paise')::integer,0),
      coalesce((p_payload->>'gst_rate_basis_points')::integer,0),
      p_payload->>'gst_treatment',p_payload->>'gst_tax_mode',
      (p_payload->>'total_paise')::integer,
      case when coalesce((p_payload->>'igst_paise')::integer,0)>0 then 'igst'
           when coalesce((p_payload->>'cgst_paise')::integer,0)+coalesce((p_payload->>'sgst_paise')::integer,0)>0 then 'cgst_sgst'
           else 'none' end,
      coalesce((p_payload->>'gst_rate_basis_points')::numeric/100,0),
      p_actor_user_id,p_actor_user_id,v_created_at,v_created_at,now(),p_entity_id,
      p_payload->>'order_number'
    ) on conflict (restaurant_id,id) do nothing;

    select id into v_existing from public.restaurant_orders
     where restaurant_id=p_restaurant_id and (id=v_id or sync_source_id=p_entity_id) limit 1;
    if v_existing is null then raise exception 'Waiter order insert could not be resolved' using errcode='23503'; end if;

    for v_item in select value from jsonb_array_elements(p_payload->'items') loop
      if jsonb_typeof(v_item)<>'object' or nullif(v_item->>'id','') is null
         or nullif(trim(v_item->>'item_name_snapshot'),'') is null
         or coalesce((v_item->>'quantity_milli')::integer,0)<=0
         or coalesce((v_item->>'unit_price_paise')::integer,-1)<0
         or coalesce((v_item->>'line_total_paise')::integer,-1)<0 then
        raise exception 'Waiter order item snapshot is invalid' using errcode='22023';
      end if;
      v_item_id := (v_item->>'id')::uuid;
      v_sku := nullif(upper(trim(v_item->>'sku_snapshot')),'');
      v_menu_item_id := null;
      if v_sku is not null then
        select mi.id into v_menu_item_id from public.menu_items mi
         where mi.restaurant_id=p_restaurant_id and upper(mi.sku)=v_sku
         order by mi.created_at,mi.id limit 1;
      end if;
      insert into public.restaurant_order_items(
        id,restaurant_id,order_id,menu_item_id,item_name,quantity,unit_price_paise,
        options,special_instructions,status,created_at,updated_at,sync_source_id,sku_snapshot
      ) values (
        v_item_id,p_restaurant_id,v_existing,v_menu_item_id,
        trim(v_item->>'item_name_snapshot'),
        (v_item->>'quantity_milli')::numeric/1000,
        (v_item->>'unit_price_paise')::integer,
        coalesce(v_item->'modifiers','[]'::jsonb),
        coalesce(v_item->>'notes',''),'pending',
        to_timestamp((v_item->>'created_at_utc_ms')::numeric/1000.0),
        now(),v_item->>'id',v_sku
      ) on conflict (restaurant_id,id) do nothing;
    end loop;

    for v_ticket in select value from jsonb_array_elements(coalesce(p_payload->'kot_tickets','[]'::jsonb)) loop
      if nullif(v_ticket->>'id','') is null or jsonb_typeof(v_ticket->'items')<>'array'
         or jsonb_array_length(v_ticket->'items')=0 then
        raise exception 'KOT ticket snapshot is invalid' using errcode='22023';
      end if;
      v_ticket_id := (v_ticket->>'id')::uuid;
      v_station_id := null;
      if nullif(v_ticket->>'station_id','') is not null then
        begin v_station_id := (v_ticket->>'station_id')::uuid;
        exception when invalid_text_representation then v_station_id := null; end;
      end if;
      insert into public.kitchen_tickets(
        id,restaurant_id,order_id,status,station,station_id,received_at,created_at,updated_at,
        sync_source_id,source_ticket_number
      ) values (
        v_ticket_id,p_restaurant_id,v_existing,'new',
        coalesce(nullif(trim(v_ticket->>'station_name'),''),'Main Kitchen'),
        v_station_id,v_created_at,v_created_at,now(),v_ticket->>'id',v_ticket->>'ticket_number'
      ) on conflict (restaurant_id,id) do nothing;

      for v_ticket_item in select value from jsonb_array_elements(v_ticket->'items') loop
        v_item_id := (v_ticket_item->>'order_item_id')::uuid;
        v_quantity := (v_ticket_item->>'quantity_milli')::numeric/1000;
        insert into public.kitchen_ticket_items(
          restaurant_id,sync_source_id,kitchen_ticket_id,order_item_id,quantity,status,updated_at
        ) values (
          p_restaurant_id,v_ticket_item->>'id',v_ticket_id,v_item_id,v_quantity,'queued',now()
        ) on conflict (restaurant_id,sync_source_id) do nothing;
      end loop;
    end loop;
    return;
  end if;

  if p_entity_type='kot_ticket' then
    v_status := p_payload->>'status';
    if v_status not in ('queued','preparing','ready','served','cancelled') then
      raise exception 'Invalid KOT ticket status' using errcode='22023';
    end if;
    select id,order_id,status into v_ticket_id,v_order_id,v_current_status
     from public.kitchen_tickets
     where restaurant_id=p_restaurant_id
       and (id::text=p_entity_id or sync_source_id=p_entity_id)
     for update;
    if not found then raise exception 'KOT ticket not found for this restaurant' using errcode='P0002'; end if;
    if v_current_status=v_status then return; end if;
    if not ((v_current_status in ('new','accepted') and v_status='preparing')
         or (v_current_status='preparing' and v_status='ready')
         or (v_current_status='ready' and v_status='served')
         or (v_current_status not in ('served','cancelled') and v_status='cancelled')) then
      raise exception 'Invalid KOT ticket transition from % to %',v_current_status,v_status using errcode='55000';
    end if;
    update public.kitchen_tickets
       set status=case v_status when 'queued' then 'new' else v_status end,
           updated_at=now(),
           started_at=case when v_status='preparing' then coalesce(started_at,now()) else started_at end,
           ready_at=case when v_status='ready' then coalesce(ready_at,now()) else ready_at end
     where restaurant_id=p_restaurant_id and id=v_ticket_id;
    v_item_status := case v_status when 'queued' then 'pending' else v_status end;
    update public.kitchen_ticket_items set status=v_status,updated_at=now()
     where restaurant_id=p_restaurant_id and kitchen_ticket_id=v_ticket_id;
    update public.restaurant_order_items oi set status=v_item_status,updated_at=now()
     where oi.restaurant_id=p_restaurant_id and exists(
       select 1 from public.kitchen_ticket_items ki
        where ki.restaurant_id=p_restaurant_id and ki.kitchen_ticket_id=v_ticket_id
          and ki.order_item_id=oi.id);
    update public.restaurant_orders o set status=case
       when exists(select 1 from public.kitchen_tickets t where t.restaurant_id=p_restaurant_id and t.order_id=v_order_id)
        and not exists(select 1 from public.kitchen_tickets t where t.restaurant_id=p_restaurant_id and t.order_id=v_order_id and t.status<>'cancelled') then 'cancelled'
       when not exists(select 1 from public.kitchen_tickets t where t.restaurant_id=p_restaurant_id and t.order_id=v_order_id and t.status not in ('served','cancelled')) then 'served'
       when not exists(select 1 from public.kitchen_tickets t where t.restaurant_id=p_restaurant_id and t.order_id=v_order_id and t.status not in ('ready','served','cancelled')) then 'ready'
       when exists(select 1 from public.kitchen_tickets t where t.restaurant_id=p_restaurant_id and t.order_id=v_order_id and t.status='preparing') then 'preparing'
       else 'submitted' end,updated_at=now()
     where o.restaurant_id=p_restaurant_id and o.id=v_order_id;
    return;
  end if;

  if p_entity_type in ('kot_item_status','kot_item_cancelled','kot_item_modified') then
    v_status := case p_entity_type
      when 'kot_item_cancelled' then 'cancelled'
      when 'kot_item_modified' then null
      else coalesce(p_payload->>'status','queued') end;
    if v_status not in ('queued','preparing','ready','served','cancelled') then
      raise exception 'Invalid KOT item status' using errcode='22023';
    end if;
    select status into v_current_status from public.kitchen_ticket_items
     where restaurant_id=p_restaurant_id
       and (sync_source_id=p_entity_id or id::text=p_entity_id)
     for update;
    if not found then raise exception 'KOT item not found for this restaurant' using errcode='P0002'; end if;
    if p_entity_type='kot_item_status' then
      if v_current_status=v_status then return; end if;
      if not ((v_current_status='queued' and v_status='preparing')
           or (v_current_status='preparing' and v_status='ready')
           or (v_current_status='ready' and v_status='served')) then
        raise exception 'Invalid KOT item transition from % to %',v_current_status,v_status using errcode='55000';
      end if;
    elsif p_entity_type='kot_item_cancelled' then
      if v_current_status='cancelled' then return; end if;
      if v_current_status='served' then
        raise exception 'A served KOT item cannot be cancelled' using errcode='55000';
      end if;
    elsif v_current_status in ('ready','served','cancelled') then
      raise exception 'A ready, served or cancelled KOT item cannot be modified' using errcode='55000';
    end if;
    update public.kitchen_ticket_items
       set status=case when p_entity_type='kot_item_modified' then status else v_status end,
           quantity=case when p_entity_type='kot_item_modified'
             then coalesce((p_payload->>'quantity_milli')::numeric/1000,quantity) else quantity end,
           kitchen_note=case when p_entity_type='kot_item_modified'
             then nullif(left(p_payload->>'kitchen_note',500),'') else kitchen_note end,
           updated_at=now()
     where restaurant_id=p_restaurant_id
       and (sync_source_id=p_entity_id or id::text=p_entity_id);
    select order_item_id,kitchen_ticket_id into v_item_id,v_ticket_id
      from public.kitchen_ticket_items
     where restaurant_id=p_restaurant_id and (sync_source_id=p_entity_id or id::text=p_entity_id);
    if p_entity_type<>'kot_item_modified' then
      v_item_status := case v_status when 'queued' then 'pending' else v_status end;
      update public.restaurant_order_items oi
         set status=v_item_status,updated_at=now()
       where oi.restaurant_id=p_restaurant_id and oi.id=v_item_id;
    end if;
    update public.kitchen_tickets kt
       set status=case
         when exists(select 1 from public.kitchen_ticket_items i where i.restaurant_id=p_restaurant_id and i.kitchen_ticket_id=v_ticket_id)
          and not exists(select 1 from public.kitchen_ticket_items i where i.restaurant_id=p_restaurant_id and i.kitchen_ticket_id=v_ticket_id and i.status<>'cancelled') then 'cancelled'
         when exists(select 1 from public.kitchen_ticket_items i where i.restaurant_id=p_restaurant_id and i.kitchen_ticket_id=v_ticket_id)
          and not exists(select 1 from public.kitchen_ticket_items i where i.restaurant_id=p_restaurant_id and i.kitchen_ticket_id=v_ticket_id and i.status not in ('served','cancelled')) then 'served'
         when not exists(select 1 from public.kitchen_ticket_items i where i.restaurant_id=p_restaurant_id and i.kitchen_ticket_id=v_ticket_id and i.status not in ('ready','served','cancelled')) then 'ready'
         when exists(select 1 from public.kitchen_ticket_items i where i.restaurant_id=p_restaurant_id and i.kitchen_ticket_id=v_ticket_id and i.status='preparing') then 'preparing'
         else 'new' end,
         updated_at=now()
     where kt.restaurant_id=p_restaurant_id and kt.id=v_ticket_id;
    select order_id into v_order_id from public.kitchen_tickets
     where restaurant_id=p_restaurant_id and id=v_ticket_id;
    update public.restaurant_orders o
       set status=case
         when exists(select 1 from public.kitchen_tickets t where t.restaurant_id=p_restaurant_id and t.order_id=v_order_id)
          and not exists(select 1 from public.kitchen_tickets t where t.restaurant_id=p_restaurant_id and t.order_id=v_order_id and t.status<>'cancelled') then 'cancelled'
         when not exists(select 1 from public.kitchen_tickets t where t.restaurant_id=p_restaurant_id and t.order_id=v_order_id and t.status not in ('served','cancelled')) then 'served'
         when not exists(select 1 from public.kitchen_tickets t where t.restaurant_id=p_restaurant_id and t.order_id=v_order_id and t.status not in ('ready','served','cancelled')) then 'ready'
         when exists(select 1 from public.kitchen_tickets t where t.restaurant_id=p_restaurant_id and t.order_id=v_order_id and t.status='preparing') then 'preparing'
         else 'submitted' end,
         updated_at=now()
     where o.restaurant_id=p_restaurant_id and o.id=v_order_id;
    return;
  end if;
end
$pr5$;

revoke all on function public.apply_sync_canonical_entity(uuid,uuid,text,text,text,jsonb)
 from public,anon,authenticated;
grant execute on function public.apply_sync_canonical_entity(uuid,uuid,text,text,text,jsonb)
 to service_role;
grant execute on function public.apply_sync_canonical_entity_pr5_base(uuid,uuid,text,text,text,jsonb)
 to service_role;


-- Web POS order writes publish one complete snapshot after the transaction has
-- inserted its order lines. Later status transitions publish compact lifecycle
-- events consumed by the same Android inbox handlers.
create or replace function public.emit_web_waiter_order_change()
returns trigger
language plpgsql security definer set search_path=''
as $pr5feed$
declare
  v_order public.restaurant_orders%rowtype;
  v_device_id uuid;
  v_actor_id uuid;
  v_payload jsonb;
  v_entity_id text;
begin
  if coalesce(current_setting('app.sync_ingestion',true),'false')='true' then return new; end if;
  select * into v_order from public.restaurant_orders
   where restaurant_id=new.restaurant_id and id=new.id;
  if not found then return new; end if;
  select d.id into v_device_id from public.pos_devices d
   where d.restaurant_id=v_order.restaurant_id and d.platform='web'
     and d.display_name='Web POS Sync' and d.status='active'
   order by d.created_at,d.id limit 1;
  if v_device_id is null then
    select r.created_by into v_actor_id from public.restaurants r
     where r.id=v_order.restaurant_id and r.status='active';
    if v_actor_id is null then raise exception 'Active restaurant owner is required for Web order sync' using errcode='42501'; end if;
    insert into public.pos_devices(restaurant_id,display_name,app_role,platform,status,registered_by)
    values(v_order.restaurant_id,'Web POS Sync','master','web','active',v_actor_id)
    returning id into v_device_id;
  end if;
  v_entity_id:=coalesce(v_order.sync_source_id,v_order.id::text);
  if tg_op='UPDATE' then
    if new.status is not distinct from old.status then return new; end if;
    -- A draft has not yet been delivered to terminals. Its first submission
    -- must publish the complete order snapshot, not a lifecycle-only event.
    if old.status<>'draft' then
      insert into public.cloud_change_events(
        restaurant_id,source_device_id,entity_type,entity_id,operation,schema_version,payload
      ) values (
        v_order.restaurant_id,v_device_id,'order',v_entity_id,'upsert',1,
        jsonb_build_object('id',v_entity_id,'status',case new.status
          when 'submitted' then 'placed' when 'accepted' then 'placed'
          when 'voided' then 'cancelled' else new.status end,
          'updated_at_utc_ms',(extract(epoch from new.updated_at)*1000)::bigint)
      );
      return new;
    end if;
  end if;
  if v_order.status in ('draft','cancelled','voided') then return new; end if;
  select jsonb_build_object(
    'id',v_entity_id,
    'order_number',coalesce(v_order.source_order_number,v_order.order_number::text),
    'order_type',case when v_order.table_id is not null then 'dine_in' else 'takeaway' end,
    'table_id',(select coalesce(t.sync_source_id,t.id::text) from public.dining_tables t
      where t.restaurant_id=v_order.restaurant_id and t.id=v_order.table_id),
    'customer_name',v_order.customer_name,
    'customer_phone',v_order.customer_phone,
    'guest_count',v_order.guest_count,
    'notes',v_order.notes,
    'subtotal_paise',v_order.subtotal_paise,
    'discount_paise',v_order.discount_paise,
    'service_charge_paise',v_order.service_charge_paise,
    'tax_paise',v_order.tax_paise,
    'cgst_paise',v_order.cgst_paise,
    'sgst_paise',v_order.sgst_paise,
    'igst_paise',v_order.igst_paise,
    'gst_rate_basis_points',v_order.gst_rate_basis_points,
    'gst_treatment',v_order.gst_treatment,
    'gst_tax_mode',v_order.gst_tax_mode,
    'total_paise',v_order.total_paise,
    'created_at_utc_ms',(extract(epoch from v_order.created_at)*1000)::bigint,
    'items',coalesce((
      select jsonb_agg(jsonb_build_object(
        'id',coalesce(oi.sync_source_id,oi.id::text),
        'menu_item_id',coalesce(mi.sync_source_id,mi.id::text),
        'sku_snapshot',coalesce(oi.sku_snapshot,mi.sku),
        'item_name_snapshot',oi.item_name,
        'quantity_milli',round(oi.quantity*1000)::bigint,
        'unit_price_paise',oi.unit_price_paise,
        'tax_rate_basis_points',0,
        'discount_paise',0,
        'line_total_paise',round(oi.quantity*oi.unit_price_paise)::bigint,
        'notes',oi.special_instructions,
        'created_at_utc_ms',(extract(epoch from oi.created_at)*1000)::bigint,
        'modifiers','[]'::jsonb
      ) order by oi.created_at,oi.id)
      from public.restaurant_order_items oi
      left join public.menu_items mi on mi.restaurant_id=oi.restaurant_id and mi.id=oi.menu_item_id
      where oi.restaurant_id=v_order.restaurant_id and oi.order_id=v_order.id
    ),'[]'::jsonb),
    'kot_tickets','[]'::jsonb
  ) into v_payload;
  insert into public.cloud_change_events(
    restaurant_id,source_device_id,entity_type,entity_id,operation,schema_version,payload
  ) values(v_order.restaurant_id,v_device_id,'order',v_entity_id,'upsert',1,v_payload);
  return new;
end
$pr5feed$;

create constraint trigger web_sync_waiter_order_change
 after insert or update on public.restaurant_orders
 deferrable initially deferred for each row
 execute function public.emit_web_waiter_order_change();

-- Web's legacy single-ticket workflow is represented in the canonical routed
-- KOT item table too, allowing the same item-level event stream as Android.
create or replace function public.seed_web_kot_ticket_items()
returns trigger
language plpgsql security definer set search_path=''
as $pr5seed$
begin
  if coalesce(current_setting('app.sync_ingestion',true),'false')='true' then return new; end if;
  insert into public.kitchen_ticket_items(
    restaurant_id,sync_source_id,kitchen_ticket_id,order_item_id,quantity,status
  )
  select new.restaurant_id,md5('web-kot-item:'||oi.id::text),new.id,oi.id,
    oi.quantity,case oi.status when 'pending' then 'queued' else oi.status end
  from public.restaurant_order_items oi
  where oi.restaurant_id=new.restaurant_id and oi.order_id=new.order_id
  on conflict(restaurant_id,sync_source_id) do nothing;
  return new;
end
$pr5seed$;
create trigger web_seed_kot_ticket_items after insert on public.kitchen_tickets
 for each row execute function public.seed_web_kot_ticket_items();

create or replace function public.emit_web_kot_item_change()
returns trigger
language plpgsql security definer set search_path=''
as $pr5kotfeed$
declare
  v_device_id uuid;
  v_actor_id uuid;
  v_ticket record;
  v_status text;
  v_kind text;
  v_id text;
begin
  if new.status is not distinct from old.status
     or coalesce(current_setting('app.sync_ingestion',true),'false')='true' then return new; end if;
  select d.id into v_device_id from public.pos_devices d
   where d.restaurant_id=new.restaurant_id and d.platform='web'
     and d.display_name='Web POS Sync' and d.status='active'
   order by d.created_at,d.id limit 1;
  if v_device_id is null then
    select r.created_by into v_actor_id from public.restaurants r
     where r.id=new.restaurant_id and r.status='active';
    if v_actor_id is null then raise exception 'Active restaurant owner is required for Web KOT sync' using errcode='42501'; end if;
    insert into public.pos_devices(restaurant_id,display_name,app_role,platform,status,registered_by)
    values(new.restaurant_id,'Web POS Sync','master','web','active',v_actor_id)
    returning id into v_device_id;
  end if;
  for v_ticket in
    select ki.sync_source_id,kt.sync_source_id as ticket_source_id,kt.id as ticket_id,
      coalesce(o.sync_source_id,o.id::text) as order_source_id,
      coalesce(oi.sync_source_id,oi.id::text) as order_item_source_id
    from public.kitchen_ticket_items ki
    join public.kitchen_tickets kt on kt.restaurant_id=ki.restaurant_id and kt.id=ki.kitchen_ticket_id
    join public.restaurant_orders o on o.restaurant_id=kt.restaurant_id and o.id=kt.order_id
    join public.restaurant_order_items oi on oi.restaurant_id=ki.restaurant_id and oi.id=ki.order_item_id
    where ki.restaurant_id=new.restaurant_id and ki.order_item_id=new.id
  loop
    v_status:=case new.status when 'pending' then 'queued' else new.status end;
    update public.kitchen_ticket_items
       set status=v_status,updated_at=new.updated_at
     where restaurant_id=new.restaurant_id and order_item_id=new.id;
    v_kind:=case when v_status='cancelled' then 'kot_item_cancelled' else 'kot_item_status' end;
    v_id:=v_ticket.sync_source_id;
    insert into public.cloud_change_events(
      restaurant_id,source_device_id,entity_type,entity_id,operation,schema_version,payload
    ) values(
      new.restaurant_id,v_device_id,v_kind,v_id,'upsert',1,
      jsonb_build_object(
        'id',v_id,'ticket_id',coalesce(v_ticket.ticket_source_id,v_ticket.ticket_id::text),
        'order_id',v_ticket.order_source_id,'order_item_id',v_ticket.order_item_source_id,
        'status',v_status,'reason',case when v_status='cancelled' then 'Cancelled from Web Kitchen' else null end,
        'updated_at_utc_ms',(extract(epoch from new.updated_at)*1000)::bigint
      )
    );
  end loop;
  return new;
end
$pr5kotfeed$;
create trigger web_sync_kot_item_status after update of status on public.restaurant_order_items
 for each row execute function public.emit_web_kot_item_change();

notify pgrst,'reload schema';
commit;
