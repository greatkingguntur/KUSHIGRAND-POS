-- PR4 completion: atomic laundry intake/folio posting, lost-property intake,
-- guest service request lifecycle and minibar consumption posting.
begin;

create or replace function public.hotel_create_laundry_order(
  p_hotel_id uuid,p_reservation_id uuid,p_room_id uuid,p_items jsonb,
  p_special_instructions text default null
) returns public.hotel_laundry_orders
language plpgsql security definer set search_path=''
as $create_laundry$
declare
  v_order public.hotel_laundry_orders;
  v_res public.hotel_reservations%rowtype;
  v_line jsonb;
  v_service public.hotel_laundry_services%rowtype;
  v_item_name text;
  v_qty numeric(10,2);
  v_subtotal numeric(12,2):=0;
  v_tax numeric(12,2):=0;
  v_promised timestamptz:=now();
begin
  if auth.uid() is null or not public.has_hotel_admin_access(p_hotel_id) then
    raise exception 'Hotel administrator access required' using errcode='42501';
  end if;
  if p_items is null or jsonb_typeof(p_items)<>'array'
     or jsonb_array_length(p_items) not between 1 and 50 then
    raise exception 'Add between 1 and 50 laundry items' using errcode='22023';
  end if;
  if length(coalesce(p_special_instructions,''))>1000 then
    raise exception 'Laundry instructions cannot exceed 1000 characters' using errcode='22023';
  end if;
  if p_reservation_id is not null then
    select * into v_res from public.hotel_reservations
     where hotel_id=p_hotel_id and id=p_reservation_id for update;
    if not found then raise exception 'Reservation does not belong to this hotel' using errcode='23503'; end if;
    if p_room_id is not null and v_res.room_id is distinct from p_room_id then
      raise exception 'Selected room does not match the reservation' using errcode='23514';
    end if;
    p_room_id:=coalesce(p_room_id,v_res.room_id);
  end if;
  if p_room_id is not null and not exists(
    select 1 from public.hotel_rooms where hotel_id=p_hotel_id and id=p_room_id
  ) then raise exception 'Room does not belong to this hotel' using errcode='23503'; end if;
  for v_line in select value from jsonb_array_elements(p_items) loop
    if coalesce(v_line->>'service_id','') !~* '^[0-9a-f-]{36}$'
       or nullif(trim(v_line->>'item_name'),'') is null then
      raise exception 'Each laundry line requires a valid service and item name' using errcode='22023';
    end if;
    v_qty:=coalesce((v_line->>'quantity')::numeric,0);
    if v_qty<=0 or v_qty>1000 then raise exception 'Laundry quantity must be above zero and at most 1000' using errcode='22023'; end if;
    select * into v_service from public.hotel_laundry_services
     where hotel_id=p_hotel_id and id=(v_line->>'service_id')::uuid and is_active;
    if not found then raise exception 'Laundry service is unavailable' using errcode='23503'; end if;
    v_subtotal:=v_subtotal+round(v_qty*v_service.unit_price,2);
    v_tax:=v_tax+round(v_qty*v_service.unit_price*v_service.tax_rate/100,2);
    v_promised:=greatest(v_promised,now()+make_interval(hours=>v_service.turnaround_hours));
  end loop;
  insert into public.hotel_laundry_orders(
    hotel_id,guest_id,reservation_id,room_id,order_source,status,billing_status,
    promised_at,subtotal,tax_amount,total_amount,special_instructions,created_by
  ) values(
    p_hotel_id,case when p_reservation_id is null then null else v_res.guest_id end,
    p_reservation_id,p_room_id,case when p_reservation_id is null then 'walk_in' else 'guest_room' end,
    'received','unposted',v_promised,v_subtotal,v_tax,v_subtotal+v_tax,
    nullif(trim(coalesce(p_special_instructions,'')),''),auth.uid()
  ) returning * into v_order;
  for v_line in select value from jsonb_array_elements(p_items) loop
    select * into v_service from public.hotel_laundry_services
     where hotel_id=p_hotel_id and id=(v_line->>'service_id')::uuid and is_active;
    v_qty:=(v_line->>'quantity')::numeric;
    insert into public.hotel_laundry_order_items(
      hotel_id,order_id,service_id,item_name,service_name_snapshot,quantity,
      unit_name,unit_price,item_condition,item_notes
    ) values(
      p_hotel_id,v_order.id,v_service.id,trim(v_line->>'item_name'),
      v_service.service_name,v_qty,v_service.unit_name,v_service.unit_price,
      nullif(trim(v_line->>'item_condition'),''),nullif(trim(v_line->>'item_notes'),'')
    );
  end loop;
  insert into public.hotel_laundry_status_events(hotel_id,order_id,from_status,to_status,notes,actor_user_id)
  values(p_hotel_id,v_order.id,null,'received','Laundry order received',auth.uid());
  return v_order;
end;
$create_laundry$;

create table if not exists public.hotel_guest_service_requests(
  id uuid primary key default gen_random_uuid(),
  hotel_id uuid not null references public.hotel_properties(id) on delete cascade,
  reservation_id uuid not null,
  room_id uuid not null,
  guest_id uuid not null,
  request_number text not null,
  category text not null check(category in ('housekeeping','maintenance','amenity','transport','concierge','other')),
  title text not null check(char_length(trim(title)) between 2 and 160),
  description text not null check(char_length(trim(description)) between 3 and 2000),
  priority text not null default 'normal' check(priority in ('low','normal','high','urgent')),
  status text not null default 'open' check(status in ('open','accepted','in_progress','completed','cancelled')),
  assigned_staff_id uuid,
  resolution_notes text,
  requested_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  completed_at timestamptz,
  unique(hotel_id,id),
  unique(hotel_id,request_number),
  foreign key(hotel_id,reservation_id) references public.hotel_reservations(hotel_id,id) on delete restrict,
  foreign key(hotel_id,room_id) references public.hotel_rooms(hotel_id,id) on delete restrict,
  foreign key(hotel_id,guest_id) references public.hotel_guests(hotel_id,id) on delete restrict,
  foreign key(hotel_id,assigned_staff_id) references public.hotel_staff_profiles(hotel_id,id) on delete set null (assigned_staff_id)
);
create table if not exists public.hotel_guest_service_request_events(
  id uuid primary key default gen_random_uuid(),
  hotel_id uuid not null references public.hotel_properties(id) on delete cascade,
  request_id uuid not null,
  event_type text not null check(event_type in ('created','accepted','assigned','started','completed','cancelled')),
  from_status text,to_status text,notes text,
  actor_user_id uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  foreign key(hotel_id,request_id) references public.hotel_guest_service_requests(hotel_id,id) on delete cascade
);
alter table public.hotel_guest_service_requests enable row level security;
alter table public.hotel_guest_service_request_events enable row level security;
revoke all on public.hotel_guest_service_requests,public.hotel_guest_service_request_events from anon,public;
grant select on public.hotel_guest_service_requests,public.hotel_guest_service_request_events to authenticated;
drop policy if exists hotel_guest_service_requests_member_read on public.hotel_guest_service_requests;
create policy hotel_guest_service_requests_member_read on public.hotel_guest_service_requests
 for select to authenticated using(public.is_hotel_member(hotel_id));
drop policy if exists hotel_guest_service_requests_admin_manage on public.hotel_guest_service_requests;
create policy hotel_guest_service_requests_admin_manage on public.hotel_guest_service_requests
 for all to authenticated using(public.has_hotel_admin_access(hotel_id))
 with check(public.has_hotel_admin_access(hotel_id));
drop policy if exists hotel_guest_service_request_events_member_read on public.hotel_guest_service_request_events;
create policy hotel_guest_service_request_events_member_read on public.hotel_guest_service_request_events
 for select to authenticated using(public.is_hotel_member(hotel_id));
revoke insert,update,delete on public.hotel_guest_service_request_events from authenticated;


create or replace function public.hotel_register_lost_found_item(
 p_hotel_id uuid,p_item_name text,p_description text,p_found_room_id uuid default null,p_found_location text default null
) returns public.hotel_lost_found_items
language plpgsql security definer set search_path=''
as $register_lost$
declare v_item public.hotel_lost_found_items;
begin
 if auth.uid() is null or not public.has_hotel_admin_access(p_hotel_id) then
  raise exception 'Hotel administrator access required' using errcode='42501';
 end if;
 if nullif(trim(p_item_name),'') is null or char_length(trim(p_item_name))<2
  or char_length(trim(p_item_name))>160 or char_length(coalesce(p_description,''))>2000
  or char_length(coalesce(p_found_location,''))>240 then
  raise exception 'Enter a valid item name, description and location' using errcode='22023';
 end if;
 if p_found_room_id is not null and not exists(
  select 1 from public.hotel_rooms where hotel_id=p_hotel_id and id=p_found_room_id
 ) then raise exception 'Found room does not belong to this hotel' using errcode='23503'; end if;
 insert into public.hotel_lost_found_items(
  hotel_id,item_name,description,found_room_id,found_location,found_by,status
 ) values(
  p_hotel_id,trim(p_item_name),nullif(trim(coalesce(p_description,'')),''),p_found_room_id,
  nullif(trim(coalesce(p_found_location,'')),''),auth.uid(),'found'
 ) returning * into v_item;
 return v_item;
end;
$register_lost$;
\ncreate or replace function public.hotel_create_guest_service_request(
 p_hotel_id uuid,p_reservation_id uuid,p_category text,p_title text,p_description text,p_priority text default 'normal'
) returns public.hotel_guest_service_requests
language plpgsql security definer set search_path=''
as $create_request$
declare v_res public.hotel_reservations%rowtype; v_request public.hotel_guest_service_requests;
begin
 if auth.uid() is null or not public.has_hotel_admin_access(p_hotel_id) then
  raise exception 'Hotel administrator access required' using errcode='42501';
 end if;
 if p_category not in ('housekeeping','maintenance','amenity','transport','concierge','other')
  or p_priority not in ('low','normal','high','urgent')
  or nullif(trim(p_title),'') is null or char_length(trim(p_title))>160
  or nullif(trim(p_description),'') is null or char_length(trim(p_description))<3
  or char_length(trim(p_description))>2000 then
  raise exception 'Enter a valid request category, title, description and priority' using errcode='22023';
 end if;
 select * into v_res from public.hotel_reservations
  where hotel_id=p_hotel_id and id=p_reservation_id and status='checked_in' for update;
 if not found or v_res.room_id is null then raise exception 'An active checked-in reservation is required' using errcode='55000'; end if;
 insert into public.hotel_guest_service_requests(
  hotel_id,reservation_id,room_id,guest_id,request_number,category,title,description,priority,requested_by
 ) values(
  p_hotel_id,p_reservation_id,v_res.room_id,v_res.guest_id,
  'GSR-'||to_char(now(),'YYMMDD')||'-'||upper(substr(replace(gen_random_uuid()::text,'-',''),1,8)),
  p_category,trim(p_title),trim(p_description),p_priority,auth.uid()
 ) returning * into v_request;
 insert into public.hotel_guest_service_request_events(hotel_id,request_id,event_type,to_status,notes,actor_user_id)
 values(p_hotel_id,v_request.id,'created','open','Guest service request logged',auth.uid());
 return v_request;
end;
$create_request$;

create or replace function public.hotel_transition_guest_service_request(
 p_request_id uuid,p_target_status text,p_assigned_staff_id uuid default null,p_notes text default null
) returns public.hotel_guest_service_requests
language plpgsql security definer set search_path=''
as $transition_request$
declare v_request public.hotel_guest_service_requests; v_previous text; v_event text;
begin
 if auth.uid() is null then raise exception 'Authentication required' using errcode='28000'; end if;
 select * into v_request from public.hotel_guest_service_requests where id=p_request_id for update;
 if not found then raise exception 'Guest service request not found' using errcode='P0002'; end if;
 if not public.has_hotel_admin_access(v_request.hotel_id) then raise exception 'Hotel administrator access required' using errcode='42501'; end if;
 v_previous:=v_request.status;
 if not ((v_previous='open' and p_target_status in ('accepted','cancelled'))
  or (v_previous='accepted' and p_target_status in ('in_progress','cancelled'))
  or (v_previous='in_progress' and p_target_status in ('completed','cancelled'))) then
  raise exception 'Invalid guest service request transition' using errcode='23514';
 end if;
 if p_assigned_staff_id is not null and not exists(
  select 1 from public.hotel_staff_profiles where hotel_id=v_request.hotel_id and id=p_assigned_staff_id and employment_status='active'
 ) then raise exception 'Assigned staff must be active at this hotel' using errcode='23503'; end if;
 if p_target_status='completed' and nullif(trim(coalesce(p_notes,'')),'') is null then
  raise exception 'Completion notes are required' using errcode='22023';
 end if;
 update public.hotel_guest_service_requests set status=p_target_status,
  assigned_staff_id=coalesce(p_assigned_staff_id,assigned_staff_id),
  resolution_notes=case when p_target_status='completed' then trim(p_notes) else resolution_notes end,
  completed_at=case when p_target_status='completed' then now() else completed_at end,
  updated_at=now() where id=p_request_id returning * into v_request;
 v_event:=case p_target_status when 'accepted' then 'accepted' when 'in_progress' then 'started'
  when 'completed' then 'completed' when 'cancelled' then 'cancelled' else 'assigned' end;
 insert into public.hotel_guest_service_request_events(hotel_id,request_id,event_type,from_status,to_status,notes,actor_user_id)
 values(v_request.hotel_id,v_request.id,v_event,v_previous,p_target_status,nullif(trim(p_notes),''),auth.uid());
 return v_request;
end;
$transition_request$;

create or replace function public.hotel_post_minibar_consumption(
 p_reservation_id uuid,p_supply_id uuid,p_quantity numeric,p_unit_amount_paise bigint,p_idempotency_key uuid default gen_random_uuid(),p_notes text default null
) returns uuid language plpgsql security definer set search_path=''
as $post_minibar$
declare v_res public.hotel_reservations%rowtype; v_supply public.hotel_housekeeping_supplies%rowtype;
        v_folio uuid; v_charge uuid; v_existing uuid;
begin
 if auth.uid() is null or p_idempotency_key is null or p_quantity is null or p_quantity<=0
  or p_quantity>1000 or p_unit_amount_paise is null or p_unit_amount_paise<0
  or length(coalesce(p_notes,''))>500 then
  raise exception 'Invalid minibar consumption details' using errcode='22023';
 end if;
 select * into v_res from public.hotel_reservations where id=p_reservation_id for update;
 if not found or v_res.status<>'checked_in' or v_res.room_id is null then
  raise exception 'An active checked-in reservation is required' using errcode='55000';
 end if;
 if not public.has_hotel_admin_access(v_res.hotel_id) then raise exception 'Hotel administrator access required' using errcode='42501'; end if;
 select * into v_supply from public.hotel_housekeeping_supplies
  where hotel_id=v_res.hotel_id and id=p_supply_id for update;
 if not found then raise exception 'Minibar item not found' using errcode='23503'; end if;
 select id into v_existing from public.hotel_guest_folio_charges
  where source_type='other' and source_id=p_idempotency_key limit 1;
 if v_existing is not null then return v_existing; end if;
 insert into public.hotel_guest_folios(hotel_id,reservation_id,room_id,guest_id)
 values(v_res.hotel_id,v_res.id,v_res.room_id,v_res.guest_id)
 on conflict(hotel_id,reservation_id) do update set updated_at=now()
 returning id into v_folio;
 insert into public.hotel_guest_folio_charges(
  folio_id,source_type,source_id,description,quantity,unit_amount_paise,amount_paise
 ) values(v_folio,'other',p_idempotency_key,
  'Minibar: '||coalesce(to_jsonb(v_supply)->>'name','item')||case when nullif(trim(coalesce(p_notes,'')),'') is null then '' else ' · '||trim(p_notes) end,
  p_quantity,p_unit_amount_paise,round(p_quantity*p_unit_amount_paise)::bigint
 ) returning id into v_charge;
 perform public.hotel_record_housekeeping_supply_movement(
  p_supply_id,'issue',p_quantity,v_res.room_id,'Minibar consumption folio charge','minibar_consumption'
 );
 return v_charge;
end;
$post_minibar$;

revoke all on function public.hotel_create_laundry_order(uuid,uuid,uuid,jsonb,text) from public,anon;\nrevoke all on function public.hotel_register_lost_found_item(uuid,text,text,uuid,text) from public,anon;
revoke all on function public.hotel_create_guest_service_request(uuid,uuid,text,text,text,text) from public,anon;
revoke all on function public.hotel_transition_guest_service_request(uuid,text,uuid,text) from public,anon;
revoke all on function public.hotel_post_minibar_consumption(uuid,uuid,numeric,bigint,uuid,text) from public,anon;
grant execute on function public.hotel_create_laundry_order(uuid,uuid,uuid,jsonb,text) to authenticated;\ngrant execute on function public.hotel_register_lost_found_item(uuid,text,text,uuid,text) to authenticated;
grant execute on function public.hotel_create_guest_service_request(uuid,uuid,text,text,text,text) to authenticated;
grant execute on function public.hotel_transition_guest_service_request(uuid,text,uuid,text) to authenticated;
grant execute on function public.hotel_post_minibar_consumption(uuid,uuid,numeric,bigint,uuid,text) to authenticated;

commit;
notify pgrst,'reload schema';
