-- PR6E: hotel linen stock control and room-level amenity/minibar replenishment.
-- All stock mutations are append-only ledger operations through tenant-guarded RPCs.
begin;

alter table public.hotel_linen_stock_movements
  add column if not exists room_id uuid,
  add column if not exists reference_type text;
alter table public.hotel_linen_stock_movements
  add constraint hotel_linen_movement_room_fk
  foreign key (hotel_id,room_id) references public.hotel_rooms(hotel_id,id)
  on delete restrict;
alter table public.hotel_housekeeping_supply_movements
  add column if not exists room_id uuid,
  add column if not exists reference_type text;
alter table public.hotel_housekeeping_supply_movements
  add constraint hotel_housekeeping_supply_movement_room_fk
  foreign key (hotel_id,room_id) references public.hotel_rooms(hotel_id,id)
  on delete restrict;

create index if not exists hotel_linen_room_movement_history_idx
  on public.hotel_linen_stock_movements(hotel_id,room_id,linen_item_id,created_at desc);
create index if not exists hotel_supply_room_movement_history_idx
  on public.hotel_housekeeping_supply_movements(hotel_id,room_id,supply_id,created_at desc);

create or replace function public.hotel_apply_linen_stock_movement()
returns trigger language plpgsql security definer set search_path=''
as $linen_stock$
declare v_delta numeric(12,2);
begin
  v_delta := case
    when new.movement_type in ('opening','purchase','return','adjustment') then new.quantity
    else -new.quantity
  end;
  update public.hotel_linen_items
     set on_hand=on_hand+v_delta,updated_at=now()
   where hotel_id=new.hotel_id and id=new.linen_item_id
     and on_hand+v_delta>=0;
  if not found then
    raise exception 'Linen item not found or movement would make stock negative' using errcode='23514';
  end if;
  return new;
end;
$linen_stock$;

drop trigger if exists hotel_linen_stock_movement_apply on public.hotel_linen_stock_movements;
create trigger hotel_linen_stock_movement_apply
before insert on public.hotel_linen_stock_movements
for each row execute function public.hotel_apply_linen_stock_movement();

create or replace function public.hotel_guard_linen_item_stock()
returns trigger language plpgsql set search_path=''
as $guard$
begin
  if new.on_hand is distinct from old.on_hand and pg_trigger_depth()=1 then
    raise exception 'Linen stock must be changed through a stock movement' using errcode='42501';
  end if;
  return new;
end;
$guard$;
drop trigger if exists hotel_linen_item_stock_guard on public.hotel_linen_items;
create trigger hotel_linen_item_stock_guard
before update of on_hand on public.hotel_linen_items
for each row execute function public.hotel_guard_linen_item_stock();

create or replace function public.hotel_record_linen_stock_movement(
  p_linen_item_id uuid,
  p_movement_type text,
  p_quantity numeric,
  p_room_id uuid default null,
  p_reference_note text default null,
  p_reference_type text default null
) returns public.hotel_linen_stock_movements
language plpgsql security definer set search_path=''
as $record_linen$
declare v_item public.hotel_linen_items; v_movement public.hotel_linen_stock_movements;
begin
  if auth.uid() is null then raise exception 'Authentication required' using errcode='28000'; end if;
  if p_movement_type not in ('opening','purchase','issue','return','adjustment','write_off') then
    raise exception 'Unsupported linen movement type' using errcode='22023';
  end if;
  if p_quantity is null or p_quantity<=0 or p_quantity>1000000 then
    raise exception 'Quantity must be greater than zero and within the supported limit' using errcode='22023';
  end if;
  if p_reference_note is not null and char_length(p_reference_note)>500 then
    raise exception 'Reference note cannot exceed 500 characters' using errcode='22023';
  end if;
  select * into v_item from public.hotel_linen_items where id=p_linen_item_id for update;
  if not found then raise exception 'Linen item not found' using errcode='P0002'; end if;
  if not public.has_hotel_admin_access(v_item.hotel_id) then
    raise exception 'Hotel administrator access required' using errcode='42501';
  end if;
  if p_room_id is not null and not exists (
    select 1 from public.hotel_rooms where id=p_room_id and hotel_id=v_item.hotel_id
  ) then raise exception 'Room does not belong to this hotel' using errcode='23503'; end if;
  if p_movement_type='return' and p_room_id is not null and p_quantity > coalesce((
    select sum(case when movement_type='issue' then quantity when movement_type='return' then -quantity else 0 end)
      from public.hotel_linen_stock_movements where hotel_id=v_item.hotel_id and linen_item_id=v_item.id and room_id=p_room_id
  ),0) then raise exception 'Return quantity exceeds linen issued to this room' using errcode='23514'; end if;
  insert into public.hotel_linen_stock_movements
    (hotel_id,linen_item_id,movement_type,quantity,room_id,reference_note,reference_type,actor_user_id)
  values
    (v_item.hotel_id,v_item.id,p_movement_type,p_quantity,p_room_id,
     nullif(trim(p_reference_note),''),nullif(trim(p_reference_type),''),auth.uid())
  returning * into v_movement;
  return v_movement;
end;
$record_linen$;

create or replace function public.hotel_record_housekeeping_supply_movement(
  p_supply_id uuid,
  p_movement_type text,
  p_quantity numeric,
  p_room_id uuid default null,
  p_reference_note text default null,
  p_reference_type text default null
) returns public.hotel_housekeeping_supply_movements
language plpgsql security definer set search_path=''
as $record_supply$
declare v_supply public.hotel_housekeeping_supplies; v_movement public.hotel_housekeeping_supply_movements;
begin
  if auth.uid() is null then raise exception 'Authentication required' using errcode='28000'; end if;
  if p_movement_type not in ('opening','purchase','issue','return','adjustment','write_off') then
    raise exception 'Unsupported supply movement type' using errcode='22023';
  end if;
  if p_quantity is null or p_quantity<=0 or p_quantity>1000000 then
    raise exception 'Quantity must be greater than zero and within the supported limit' using errcode='22023';
  end if;
  if p_reference_note is not null and char_length(p_reference_note)>500 then
    raise exception 'Reference note cannot exceed 500 characters' using errcode='22023';
  end if;
  select * into v_supply from public.hotel_housekeeping_supplies where id=p_supply_id for update;
  if not found then raise exception 'Amenity/minibar item not found' using errcode='P0002'; end if;
  if not public.has_hotel_admin_access(v_supply.hotel_id) then
    raise exception 'Hotel administrator access required' using errcode='42501';
  end if;
  if p_room_id is not null and not exists (
    select 1 from public.hotel_rooms where id=p_room_id and hotel_id=v_supply.hotel_id
  ) then raise exception 'Room does not belong to this hotel' using errcode='23503'; end if;
  if p_movement_type in ('issue','return') and p_room_id is null then
    raise exception 'Room is required for issue and return movements' using errcode='22023';
  end if;
  if p_movement_type='return' and p_quantity > coalesce((
    select sum(case when movement_type='issue' then quantity when movement_type='return' then -quantity else 0 end)
      from public.hotel_housekeeping_supply_movements where hotel_id=v_supply.hotel_id and supply_id=v_supply.id and room_id=p_room_id
  ),0) then raise exception 'Return quantity exceeds supplies issued to this room' using errcode='23514'; end if;
  insert into public.hotel_housekeeping_supply_movements
    (hotel_id,supply_id,movement_type,quantity,room_id,reference_note,reference_type,actor_user_id)
  values
    (v_supply.hotel_id,v_supply.id,p_movement_type,p_quantity,p_room_id,
     nullif(trim(p_reference_note),''),nullif(trim(p_reference_type),''),auth.uid())
  returning * into v_movement;
  return v_movement;
end;
$record_supply$;

-- Room balances are derived from the immutable issue/return ledger.
create or replace view public.hotel_linen_room_balances
with (security_invoker=true) as
select hotel_id,room_id,linen_item_id,
       sum(case when movement_type='issue' then quantity
                when movement_type='return' then -quantity else 0 end)::numeric(12,2) as room_quantity,
       max(created_at) as last_movement_at
from public.hotel_linen_stock_movements
where room_id is not null and movement_type in ('issue','return')
group by hotel_id,room_id,linen_item_id;

create or replace view public.hotel_housekeeping_room_supply_balances
with (security_invoker=true) as
select hotel_id,room_id,supply_id,
       sum(case when movement_type='issue' then quantity
                when movement_type='return' then -quantity else 0 end)::numeric(12,2) as room_quantity,
       max(created_at) as last_movement_at
from public.hotel_housekeeping_supply_movements
where room_id is not null and movement_type in ('issue','return')
group by hotel_id,room_id,supply_id;

create or replace view public.hotel_linen_replenishment_alerts
with (security_invoker=true) as
select hotel_id,id as linen_item_id,item_code,item_name,category,on_hand,reorder_level,unit_name,
       (reorder_level-on_hand)::numeric(12,2) as suggested_reorder_quantity
from public.hotel_linen_items
where is_active and on_hand<=reorder_level;

-- Stock movement ledgers are immutable and cannot be written directly by clients.
alter table public.hotel_linen_stock_movements enable row level security;
alter table public.hotel_housekeeping_supply_movements enable row level security;
drop policy if exists hotel_linen_stock_movements_admin_manage on public.hotel_linen_stock_movements;
drop policy if exists hotel_housekeeping_supply_movements_admin_manage on public.hotel_housekeeping_supply_movements;
drop policy if exists hotel_housekeeping_supply_movements_admin_insert on public.hotel_housekeeping_supply_movements;
revoke all on public.hotel_linen_stock_movements from anon,public;
revoke insert,update,delete on public.hotel_linen_stock_movements from authenticated;
grant select on public.hotel_linen_stock_movements to authenticated;
revoke all on public.hotel_housekeeping_supply_movements from anon,public;
revoke insert,update,delete on public.hotel_housekeeping_supply_movements from authenticated;
grant select on public.hotel_housekeeping_supply_movements to authenticated;
revoke delete on public.hotel_linen_items from authenticated;
revoke all on function public.hotel_apply_linen_stock_movement() from public,anon;
revoke all on function public.hotel_guard_linen_item_stock() from public,anon;
revoke all on function public.hotel_record_linen_stock_movement(uuid,text,numeric,uuid,text,text) from public,anon;
revoke all on function public.hotel_record_housekeeping_supply_movement(uuid,text,numeric,uuid,text,text) from public,anon;
grant execute on function public.hotel_record_linen_stock_movement(uuid,text,numeric,uuid,text,text) to authenticated;
grant execute on function public.hotel_record_housekeeping_supply_movement(uuid,text,numeric,uuid,text,text) to authenticated;
grant select on public.hotel_linen_room_balances,public.hotel_housekeeping_room_supply_balances,
  public.hotel_linen_replenishment_alerts to authenticated;

commit;
