-- DM-PR3: tenant-scoped rider profiles, dispatch assignment and proof of delivery.
begin;

create table if not exists public.delivery_riders (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants(id) on delete restrict,
  full_name text not null check(char_length(trim(full_name)) between 1 and 160),
  phone text not null check(char_length(trim(phone)) between 5 and 40),
  email text,
  vehicle_type text not null default 'two_wheeler' check(vehicle_type in ('two_wheeler','bicycle','car','van','other')),
  vehicle_registration text not null default '',
  is_active boolean not null default true,
  is_available boolean not null default true,
  current_latitude double precision check(current_latitude between -90 and 90),
  current_longitude double precision check(current_longitude between -180 and 180),
  service_zone_ids uuid[] not null default '{}',
  max_active_deliveries integer not null default 3 check(max_active_deliveries between 1 and 50),
  incentive_per_delivery_paise integer not null default 0 check(incentive_per_delivery_paise>=0),
  notes text not null default '',
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique(restaurant_id,id),
  unique(restaurant_id,phone)
);
create index if not exists delivery_riders_dispatch_idx
 on public.delivery_riders(restaurant_id,is_active,is_available);
alter table public.delivery_riders enable row level security;
revoke all on public.delivery_riders from anon;
grant select,insert,update,delete on public.delivery_riders to authenticated;
create policy delivery_riders_read_members on public.delivery_riders
 for select to authenticated using(public.is_restaurant_member(restaurant_id));
create policy delivery_riders_manage_admins on public.delivery_riders
 for all to authenticated using(public.has_restaurant_role(restaurant_id,array['owner','manager']))
 with check(public.has_restaurant_role(restaurant_id,array['owner','manager']));

alter table public.delivery_orders
 add column if not exists failed_delivery_reason text,
 add column if not exists returned_at timestamptz,
 add column if not exists proof_of_delivery jsonb not null default '{}'::jsonb
   check(jsonb_typeof(proof_of_delivery)='object'),
 add column if not exists estimated_preparation_completed_at timestamptz,
 add column if not exists delivery_distance_km numeric(8,2) check(delivery_distance_km is null or delivery_distance_km>=0);

create table if not exists public.delivery_rider_assignments (
 id uuid primary key default gen_random_uuid(),
 restaurant_id uuid not null references public.restaurants(id) on delete restrict,
 delivery_order_id uuid not null,
 rider_id uuid not null,
 assignment_type text not null check(assignment_type in ('manual','automatic','reassignment')),
 status text not null default 'assigned' check(status in ('assigned','picked_up','completed','failed','returned','reassigned','cancelled')),
 assigned_by uuid references auth.users(id) on delete set null,
 assignment_score numeric(12,4),
 distance_km numeric(8,2),
 workload_at_assignment integer not null default 0,
 override_unavailable boolean not null default false,
 reason text not null default '',
 assigned_at timestamptz not null default now(),
 completed_at timestamptz,
 created_at timestamptz not null default now(),
 foreign key(restaurant_id,delivery_order_id) references public.delivery_orders(restaurant_id,id) on delete restrict,
 foreign key(restaurant_id,rider_id) references public.delivery_riders(restaurant_id,id) on delete restrict
);
create unique index if not exists delivery_one_active_assignment_per_order
 on public.delivery_rider_assignments(restaurant_id,delivery_order_id)
 where status in ('assigned','picked_up');
create index if not exists delivery_rider_assignment_workload_idx
 on public.delivery_rider_assignments(restaurant_id,rider_id,status);
alter table public.delivery_rider_assignments enable row level security;
revoke all on public.delivery_rider_assignments from anon,authenticated;
grant select on public.delivery_rider_assignments to authenticated;
create policy delivery_assignments_read_members on public.delivery_rider_assignments
 for select to authenticated using(public.is_restaurant_member(restaurant_id));

create or replace function public.delivery_distance_km(
 p_lat1 double precision,p_lon1 double precision,p_lat2 double precision,p_lon2 double precision
) returns numeric language sql immutable set search_path='' as $$
 select round((6371 * 2 * asin(sqrt(
  power(sin(radians((p_lat2-p_lat1)/2)),2)+cos(radians(p_lat1))*cos(radians(p_lat2))*
  power(sin(radians((p_lon2-p_lon1)/2)),2)
 )))::numeric,2)
$$;

create or replace function public.assign_delivery_rider(
 p_restaurant_id uuid,p_delivery_order_id uuid,p_rider_id uuid,
 p_override_unavailable boolean default false,p_reason text default ''
) returns uuid language plpgsql security definer set search_path='' as $$
declare v_order public.delivery_orders%rowtype; v_rider public.delivery_riders%rowtype;
 v_active integer; v_distance numeric(8,2); v_assignment uuid;
begin
 if auth.uid() is null or not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then
  raise exception 'delivery_dispatch_access_denied' using errcode='42501';
 end if;
 select * into v_order from public.delivery_orders where id=p_delivery_order_id and restaurant_id=p_restaurant_id for update;
 if not found then raise exception 'delivery_order_not_found' using errcode='P0002'; end if;
 if v_order.status not in ('ready','assigned') then raise exception 'delivery_not_ready_for_dispatch' using errcode='22023'; end if;
 select * into v_rider from public.delivery_riders where id=p_rider_id and restaurant_id=p_restaurant_id for update;
 if not found or not v_rider.is_active then raise exception 'delivery_rider_unavailable' using errcode='22023'; end if;
 if not v_rider.is_available and not coalesce(p_override_unavailable,false) then
  raise exception 'delivery_rider_unavailable' using errcode='22023';
 end if;
 select count(*) into v_active from public.delivery_rider_assignments
 where restaurant_id=p_restaurant_id and rider_id=p_rider_id and status in ('assigned','picked_up');
 if v_active>=v_rider.max_active_deliveries and not coalesce(p_override_unavailable,false) then
  raise exception 'delivery_rider_at_capacity' using errcode='22023';
 end if;
 if cardinality(v_rider.service_zone_ids)>0 and not (v_order.zone_id=any(v_rider.service_zone_ids))
   and not coalesce(p_override_unavailable,false) then
  raise exception 'delivery_rider_outside_zone' using errcode='22023';
 end if;
 if exists(select 1 from public.delivery_rider_assignments where restaurant_id=p_restaurant_id
   and delivery_order_id=p_delivery_order_id and status in ('assigned','picked_up')) then
  update public.delivery_rider_assignments set status='reassigned',completed_at=now(),reason=coalesce(nullif(trim(p_reason),''),'Reassigned by dispatcher')
   where restaurant_id=p_restaurant_id and delivery_order_id=p_delivery_order_id and status in ('assigned','picked_up');
 end if;
 if v_rider.current_latitude is not null and v_rider.current_longitude is not null
    and (v_order.delivery_address ? 'latitude') and (v_order.delivery_address ? 'longitude') then
  v_distance:=public.delivery_distance_km(v_rider.current_latitude,v_rider.current_longitude,
    (v_order.delivery_address->>'latitude')::double precision,(v_order.delivery_address->>'longitude')::double precision);
 end if;
 insert into public.delivery_rider_assignments(restaurant_id,delivery_order_id,rider_id,assignment_type,
  assigned_by,distance_km,workload_at_assignment,override_unavailable,reason)
 values(p_restaurant_id,p_delivery_order_id,p_rider_id,
  case when coalesce(p_reason,'')='Automatic dispatch' then 'automatic' when exists(select 1 from public.delivery_rider_assignments where restaurant_id=p_restaurant_id and delivery_order_id=p_delivery_order_id) then 'reassignment' else 'manual' end,
  auth.uid(),v_distance,v_active,coalesce(p_override_unavailable,false),coalesce(p_reason,'')) returning id into v_assignment;
 update public.delivery_orders set status='assigned',delivery_distance_km=v_distance,updated_at=now()
 where id=p_delivery_order_id and restaurant_id=p_restaurant_id;
 insert into public.delivery_tracking_events(restaurant_id,delivery_order_id,event_type,to_status,actor_user_id,notes,metadata)
 values(p_restaurant_id,p_delivery_order_id,'rider_assigned','assigned',auth.uid(),coalesce(p_reason,''),
  jsonb_build_object('rider_id',p_rider_id,'assignment_id',v_assignment,'override_unavailable',coalesce(p_override_unavailable,false)));
 return v_assignment;
end $$;

create or replace function public.auto_assign_delivery_rider(
 p_restaurant_id uuid,p_delivery_order_id uuid
) returns uuid language plpgsql security definer set search_path='' as $$
declare v_order public.delivery_orders%rowtype; v_rider_id uuid; v_lat double precision; v_lon double precision;
begin
 if auth.uid() is null or not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then
  raise exception 'delivery_dispatch_access_denied' using errcode='42501';
 end if;
 select * into v_order from public.delivery_orders where id=p_delivery_order_id and restaurant_id=p_restaurant_id for update;
 if not found then raise exception 'delivery_order_not_found' using errcode='P0002'; end if;
 if v_order.status not in ('ready','assigned') then raise exception 'delivery_not_ready_for_dispatch' using errcode='22023'; end if;
 if exists(select 1 from public.delivery_rider_assignments where restaurant_id=p_restaurant_id and delivery_order_id=p_delivery_order_id and status in ('assigned','picked_up')) then
  raise exception 'delivery_assignment_conflict' using errcode='23505';
 end if;
 v_lat:=nullif(v_order.delivery_address->>'latitude','')::double precision;
 v_lon:=nullif(v_order.delivery_address->>'longitude','')::double precision;
 select r.id into v_rider_id
 from public.delivery_riders r
 left join lateral (select count(*)::integer as workload from public.delivery_rider_assignments a
   where a.restaurant_id=r.restaurant_id and a.rider_id=r.id and a.status in ('assigned','picked_up')) w on true
 where r.restaurant_id=p_restaurant_id and r.is_active and r.is_available
  and w.workload<r.max_active_deliveries
  and (cardinality(r.service_zone_ids)=0 or v_order.zone_id=any(r.service_zone_ids))
 order by
  case when v_order.priority='urgent' then 0 when v_order.priority='high' then 1 else 2 end,
  case when r.current_latitude is not null and v_lat is not null then
   public.delivery_distance_km(r.current_latitude,r.current_longitude,v_lat,v_lon) else 999999 end asc,
  w.workload asc,r.updated_at asc,r.id
 limit 1;
 if v_rider_id is null then raise exception 'no_available_delivery_rider' using errcode='P0002'; end if;
 return public.assign_delivery_rider(p_restaurant_id,p_delivery_order_id,v_rider_id,false,'Automatic dispatch');
end $$;

create or replace function public.record_delivery_proof(
 p_restaurant_id uuid,p_delivery_order_id uuid,p_proof jsonb
) returns boolean language plpgsql security definer set search_path='' as $$
declare v_order public.delivery_orders%rowtype;
begin
 if auth.uid() is null or not public.has_restaurant_role(p_restaurant_id,array['owner','manager','server','cashier']) then
  raise exception 'delivery_proof_access_denied' using errcode='42501';
 end if;
 if p_proof is null or jsonb_typeof(p_proof)<>'object' or
  nullif(trim(coalesce(p_proof->>'recipient_name','')),'') is null or
  nullif(trim(coalesce(p_proof->>'proof_reference','')),'') is null then
  raise exception 'invalid_delivery_proof' using errcode='22023';
 end if;
 select * into v_order from public.delivery_orders where id=p_delivery_order_id and restaurant_id=p_restaurant_id for update;
 if not found then raise exception 'delivery_order_not_found' using errcode='P0002'; end if;
 if v_order.status not in ('picked_up','delivered') then raise exception 'delivery_not_picked_up' using errcode='22023'; end if;
 update public.delivery_orders set proof_of_delivery=p_proof,updated_at=now() where id=p_delivery_order_id and restaurant_id=p_restaurant_id;
 insert into public.delivery_tracking_events(restaurant_id,delivery_order_id,event_type,actor_user_id,metadata)
 values(p_restaurant_id,p_delivery_order_id,'proof_of_delivery_recorded',auth.uid(),p_proof);
 return true;
end $$;

revoke all on function public.delivery_distance_km(double precision,double precision,double precision,double precision) from public,anon;
grant execute on function public.delivery_distance_km(double precision,double precision,double precision,double precision) to authenticated;
revoke all on function public.assign_delivery_rider(uuid,uuid,uuid,boolean,text) from public,anon;
grant execute on function public.assign_delivery_rider(uuid,uuid,uuid,boolean,text) to authenticated;
revoke all on function public.auto_assign_delivery_rider(uuid,uuid) from public,anon;
grant execute on function public.auto_assign_delivery_rider(uuid,uuid) to authenticated;
revoke all on function public.record_delivery_proof(uuid,uuid,jsonb) from public,anon;
grant execute on function public.record_delivery_proof(uuid,uuid,jsonb) to authenticated;

commit;
notify pgrst,'reload schema';
