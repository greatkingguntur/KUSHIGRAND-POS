-- PR6E: hotel linen stock control and room-level amenity/minibar replenishment.
-- All stock mutations are append-only ledger operations through tenant-guarded RPCs.
begin;

alter table public.hotel_linen_stock_movements
  add column if not exists room_id uuid,
  add column if not exists reference_type text;
do $constraint$
begin
  if not exists (select 1 from pg_constraint
    where conname='hotel_linen_movement_room_fk'
      and conrelid='public.hotel_linen_stock_movements'::regclass) then
    alter table public.hotel_linen_stock_movements
      add constraint hotel_linen_movement_room_fk
      foreign key (hotel_id,room_id) references public.hotel_rooms(hotel_id,id)
      on delete restrict;
  end if;
end;
$constraint$;
alter table public.hotel_housekeeping_supply_movements
  add column if not exists room_id uuid,
  add column if not exists reference_type text;
do $constraint$
begin
  if not exists (select 1 from pg_constraint
    where conname='hotel_housekeeping_supply_movement_room_fk'
      and conrelid='public.hotel_housekeeping_supply_movements'::regclass) then
    alter table public.hotel_housekeeping_supply_movements
      add constraint hotel_housekeeping_supply_movement_room_fk
      foreign key (hotel_id,room_id) references public.hotel_rooms(hotel_id,id)
      on delete restrict;
  end if;
end;
$constraint$;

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
  if tg_op='INSERT' and new.on_hand<>0 then
    raise exception 'Create linen items with zero stock, then post an opening movement' using errcode='42501';
  end if;
  if tg_op='UPDATE' and new.on_hand is distinct from old.on_hand and pg_trigger_depth()=1 then
    raise exception 'Linen stock must be changed through a stock movement' using errcode='42501';
  end if;
  return new;
end;
$guard$;
drop trigger if exists hotel_linen_item_stock_guard on public.hotel_linen_items;
drop trigger if exists hotel_linen_item_stock_guard_insert on public.hotel_linen_items;
drop trigger if exists hotel_linen_item_stock_guard_update on public.hotel_linen_items;
create trigger hotel_linen_item_stock_guard_insert
before insert on public.hotel_linen_items
for each row execute function public.hotel_guard_linen_item_stock();
create trigger hotel_linen_item_stock_guard_update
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


create or replace function public.hotel_guard_housekeeping_supply_stock()
returns trigger language plpgsql set search_path=''
as $guard_supply$
begin
  if tg_op='INSERT' and new.on_hand<>0 then
    raise exception 'Create amenity/minibar items with zero stock, then post an opening movement' using errcode='42501';
  end if;
  if tg_op='UPDATE' and new.on_hand is distinct from old.on_hand and pg_trigger_depth()=1 then
    raise exception 'Amenity/minibar stock must be changed through a stock movement' using errcode='42501';
  end if;
  return new;
end;
$guard_supply$;
drop trigger if exists hotel_housekeeping_supply_stock_guard_insert on public.hotel_housekeeping_supplies;
drop trigger if exists hotel_housekeeping_supply_stock_guard_update on public.hotel_housekeeping_supplies;
create trigger hotel_housekeeping_supply_stock_guard_insert before insert on public.hotel_housekeeping_supplies
for each row execute function public.hotel_guard_housekeeping_supply_stock();
create trigger hotel_housekeeping_supply_stock_guard_update before update of on_hand on public.hotel_housekeeping_supplies
for each row execute function public.hotel_guard_housekeeping_supply_stock();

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
revoke all on function public.hotel_guard_housekeeping_supply_stock() from public,anon;
revoke all on function public.hotel_record_linen_stock_movement(uuid,text,numeric,uuid,text,text) from public,anon;
revoke all on function public.hotel_record_housekeeping_supply_movement(uuid,text,numeric,uuid,text,text) from public,anon;
grant execute on function public.hotel_record_linen_stock_movement(uuid,text,numeric,uuid,text,text) to authenticated;
grant execute on function public.hotel_record_housekeeping_supply_movement(uuid,text,numeric,uuid,text,text) to authenticated;
grant select on public.hotel_linen_room_balances,public.hotel_housekeeping_room_supply_balances,
  public.hotel_linen_replenishment_alerts to authenticated;

-- Outsourced laundry batches carry linen quantities out of the hotel store and
-- reconcile returned/damaged quantities without losing the movement history.
alter table public.hotel_laundry_vendor_batches add column if not exists updated_at timestamptz not null default now();
create table if not exists public.hotel_laundry_vendor_batch_items (
  id uuid primary key default gen_random_uuid(),
  hotel_id uuid not null references public.hotel_properties(id) on delete cascade,
  batch_id uuid not null,
  linen_item_id uuid not null,
  quantity_sent numeric(12,2) not null check(quantity_sent>0),
  quantity_returned numeric(12,2) not null default 0 check(quantity_returned>=0),
  quantity_damaged numeric(12,2) not null default 0 check(quantity_damaged>=0),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique(hotel_id,id),
  unique(hotel_id,batch_id,linen_item_id),
  foreign key(hotel_id,batch_id) references public.hotel_laundry_vendor_batches(hotel_id,id) on delete restrict,
  foreign key(hotel_id,linen_item_id) references public.hotel_linen_items(hotel_id,id) on delete restrict,
  check(quantity_returned+quantity_damaged<=quantity_sent)
);
create table if not exists public.hotel_laundry_vendor_batch_events (
  id uuid primary key default gen_random_uuid(),
  hotel_id uuid not null references public.hotel_properties(id) on delete cascade,
  batch_id uuid not null,
  event_type text not null check(event_type in ('sent','reconciled','partial_return')),
  notes text,
  actor_user_id uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  foreign key(hotel_id,batch_id) references public.hotel_laundry_vendor_batches(hotel_id,id) on delete restrict
);
create index if not exists hotel_laundry_vendor_batch_items_batch_idx
  on public.hotel_laundry_vendor_batch_items(hotel_id,batch_id);
create index if not exists hotel_laundry_vendor_batch_events_history_idx
  on public.hotel_laundry_vendor_batch_events(hotel_id,batch_id,created_at desc);

create or replace function public.hotel_create_linen_vendor_batch(
  p_vendor_id uuid,p_batch_number text,p_expected_return_at timestamptz,
  p_notes text,p_items jsonb
) returns public.hotel_laundry_vendor_batches
language plpgsql security definer set search_path=''
as $create_batch$
declare v_vendor public.hotel_laundry_vendors; v_batch public.hotel_laundry_vendor_batches;
        v_line jsonb; v_item_id uuid; v_qty numeric(12,2); v_item public.hotel_linen_items;
begin
  if auth.uid() is null then raise exception 'Authentication required' using errcode='28000'; end if;
  if nullif(trim(p_batch_number),'') is null or char_length(p_batch_number)>80 then
    raise exception 'Enter a batch number up to 80 characters' using errcode='22023';
  end if;
  if p_items is null or jsonb_typeof(p_items)<>'array' or jsonb_array_length(p_items) not between 1 and 50 then
    raise exception 'A vendor batch requires 1 to 50 linen items' using errcode='22023';
  end if;
  select * into v_vendor from public.hotel_laundry_vendors where id=p_vendor_id for update;
  if not found then raise exception 'Laundry vendor not found' using errcode='P0002'; end if;
  if not v_vendor.is_active then raise exception 'This laundry vendor is inactive' using errcode='55000'; end if;
  if not public.has_hotel_admin_access(v_vendor.hotel_id) then
    raise exception 'Hotel administrator access required' using errcode='42501';
  end if;
  if exists(select 1 from jsonb_array_elements(p_items) x group by x->>'linen_item_id' having count(*)>1) then
    raise exception 'Each linen item can appear only once per batch' using errcode='23505';
  end if;
  insert into public.hotel_laundry_vendor_batches
    (hotel_id,vendor_id,batch_number,status,expected_return_at,notes,created_by)
  values(v_vendor.hotel_id,v_vendor.id,trim(p_batch_number),'sent',p_expected_return_at,nullif(trim(p_notes),''),auth.uid())
  returning * into v_batch;
  for v_line in select value from jsonb_array_elements(p_items) loop
    v_item_id:=(v_line->>'linen_item_id')::uuid;
    v_qty:=(v_line->>'quantity_sent')::numeric;
    if v_qty is null or v_qty<=0 or v_qty>1000000 then
      raise exception 'Every vendor batch quantity must be greater than zero' using errcode='22023';
    end if;
    select * into v_item from public.hotel_linen_items
      where hotel_id=v_vendor.hotel_id and id=v_item_id for update;
    if not found then raise exception 'Linen item does not belong to this hotel' using errcode='23503'; end if;
    insert into public.hotel_laundry_vendor_batch_items
      (hotel_id,batch_id,linen_item_id,quantity_sent)
    values(v_vendor.hotel_id,v_batch.id,v_item.id,v_qty);
    insert into public.hotel_linen_stock_movements
      (hotel_id,linen_item_id,movement_type,quantity,reference_note,reference_type,actor_user_id)
    values(v_vendor.hotel_id,v_item.id,'issue',v_qty,'Vendor batch '||trim(p_batch_number),'vendor_batch',auth.uid());
  end loop;
  insert into public.hotel_laundry_vendor_batch_events(hotel_id,batch_id,event_type,notes,actor_user_id)
  values(v_vendor.hotel_id,v_batch.id,'sent',nullif(trim(p_notes),''),auth.uid());
  return v_batch;
end;
$create_batch$;

create or replace function public.hotel_reconcile_linen_vendor_batch(
  p_batch_id uuid,p_items jsonb,p_notes text default null
) returns public.hotel_laundry_vendor_batches
language plpgsql security definer set search_path=''
as $reconcile_batch$
declare v_batch public.hotel_laundry_vendor_batches; v_line jsonb; v_item public.hotel_laundry_vendor_batch_items;
        v_returned numeric(12,2); v_damaged numeric(12,2); v_complete boolean;
begin
  if auth.uid() is null then raise exception 'Authentication required' using errcode='28000'; end if;
  select * into v_batch from public.hotel_laundry_vendor_batches where id=p_batch_id for update;
  if not found then raise exception 'Vendor batch not found' using errcode='P0002'; end if;
  if not public.has_hotel_admin_access(v_batch.hotel_id) then
    raise exception 'Hotel administrator access required' using errcode='42501';
  end if;
  if v_batch.status not in ('sent','in_progress') then
    raise exception 'Only open vendor batches can be reconciled' using errcode='55000';
  end if;
  if p_items is null or jsonb_typeof(p_items)<>'array' then
    raise exception 'Provide reconciliation quantities for every batch item' using errcode='22023';
  end if;
  if jsonb_array_length(p_items)<>(select count(*) from public.hotel_laundry_vendor_batch_items where hotel_id=v_batch.hotel_id and batch_id=v_batch.id) then
    raise exception 'Reconciliation must include every batch item exactly once' using errcode='22023';
  end if;
  if exists(select 1 from jsonb_array_elements(p_items) x group by x->>'linen_item_id' having count(*)>1) then
    raise exception 'Each batch item must appear once in reconciliation' using errcode='23505';
  end if;
  for v_line in select value from jsonb_array_elements(p_items) loop
    select * into v_item from public.hotel_laundry_vendor_batch_items
      where hotel_id=v_batch.hotel_id and batch_id=v_batch.id
        and linen_item_id=(v_line->>'linen_item_id')::uuid for update;
    if not found then raise exception 'Reconciliation contains an item outside this batch' using errcode='23503'; end if;
    v_returned:=coalesce((v_line->>'quantity_returned')::numeric,0);
    v_damaged:=coalesce((v_line->>'quantity_damaged')::numeric,0);
    if v_returned<v_item.quantity_returned or v_damaged<v_item.quantity_damaged
       or v_returned<0 or v_damaged<0 or v_returned+v_damaged>v_item.quantity_sent then
      raise exception 'Returned/damaged totals must be monotonic and cannot exceed quantity sent' using errcode='23514';
    end if;
    if v_returned>v_item.quantity_returned then
      insert into public.hotel_linen_stock_movements
        (hotel_id,linen_item_id,movement_type,quantity,reference_note,reference_type,actor_user_id)
      values(v_batch.hotel_id,v_item.linen_item_id,'return',v_returned-v_item.quantity_returned,
        'Vendor batch '||v_batch.batch_number,'vendor_batch_return',auth.uid());
    end if;
    update public.hotel_laundry_vendor_batch_items
       set quantity_returned=v_returned,quantity_damaged=v_damaged,updated_at=now()
     where id=v_item.id;
  end loop;
  select bool_and(quantity_returned+quantity_damaged=quantity_sent) into v_complete
    from public.hotel_laundry_vendor_batch_items where hotel_id=v_batch.hotel_id and batch_id=v_batch.id;
  update public.hotel_laundry_vendor_batches
     set status=case when v_complete then 'reconciled' else 'in_progress' end,
         returned_at=case when v_complete then now() else null end,updated_at=now()
   where id=v_batch.id returning * into v_batch;
  insert into public.hotel_laundry_vendor_batch_events(hotel_id,batch_id,event_type,notes,actor_user_id)
  values(v_batch.hotel_id,v_batch.id,case when v_complete then 'reconciled' else 'partial_return' end,
    nullif(trim(p_notes),''),auth.uid());
  return v_batch;
end;
$reconcile_batch$;

alter table public.hotel_laundry_vendor_batch_items enable row level security;
alter table public.hotel_laundry_vendor_batch_events enable row level security;
drop policy if exists hotel_laundry_vendor_batches_admin_manage on public.hotel_laundry_vendor_batches;
revoke insert,update,delete on public.hotel_laundry_vendor_batches from authenticated;
grant select on public.hotel_laundry_vendor_batches to authenticated;
revoke all on public.hotel_laundry_vendor_batch_items from anon,public;
grant select on public.hotel_laundry_vendor_batch_items to authenticated;
drop policy if exists hotel_laundry_vendor_batch_items_member_read on public.hotel_laundry_vendor_batch_items;
create policy hotel_laundry_vendor_batch_items_member_read on public.hotel_laundry_vendor_batch_items
  for select to authenticated using(public.is_hotel_member(hotel_id));
revoke all on public.hotel_laundry_vendor_batch_events from anon,public;
grant select on public.hotel_laundry_vendor_batch_events to authenticated;
drop policy if exists hotel_laundry_vendor_batch_events_member_read on public.hotel_laundry_vendor_batch_events;
create policy hotel_laundry_vendor_batch_events_member_read on public.hotel_laundry_vendor_batch_events
  for select to authenticated using(public.is_hotel_member(hotel_id));
revoke all on function public.hotel_create_linen_vendor_batch(uuid,text,timestamptz,text,jsonb) from public,anon;
revoke all on function public.hotel_reconcile_linen_vendor_batch(uuid,jsonb,text) from public,anon;
grant execute on function public.hotel_create_linen_vendor_batch(uuid,text,timestamptz,text,jsonb) to authenticated;
grant execute on function public.hotel_reconcile_linen_vendor_batch(uuid,jsonb,text) to authenticated;

commit;
