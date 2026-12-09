-- PR4A: hotel guest-laundry catalogue, orders, item lines and immutable status history.
begin;

create table if not exists public.hotel_laundry_services (
  id uuid primary key default gen_random_uuid(),
  hotel_id uuid not null references public.hotel_properties(id) on delete cascade,
  service_code text not null,
  service_name text not null check (char_length(trim(service_name)) between 2 and 100),
  service_type text not null default 'wash'
    check (service_type in ('wash','dry_clean','iron','wash_and_iron','steam','stain_treatment','other')),
  unit_name text not null default 'piece'
    check (unit_name in ('piece','kg','set','pair','item')),
  unit_price numeric(12,2) not null default 0 check (unit_price >= 0),
  turnaround_hours integer not null default 24 check (turnaround_hours between 1 and 720),
  tax_rate numeric(5,2) not null default 0 check (tax_rate between 0 and 100),
  is_active boolean not null default true,
  display_order integer not null default 0,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (hotel_id,id),
  unique (hotel_id,service_code),
  unique (hotel_id,service_name)
);

create table if not exists public.hotel_laundry_orders (
  id uuid primary key default gen_random_uuid(),
  hotel_id uuid not null references public.hotel_properties(id) on delete cascade,
  order_number text not null default ('LND-' || upper(substr(replace(gen_random_uuid()::text,'-',''),1,10))),
  guest_id uuid,
  reservation_id uuid,
  room_id uuid,
  order_source text not null default 'guest_room'
    check (order_source in ('guest_room','walk_in','hotel_internal')),
  status text not null default 'received'
    check (status in ('received','picked_up','washing','ironing','quality_check','ready','delivered','cancelled')),
  billing_status text not null default 'unposted'
    check (billing_status in ('unposted','posted','paid','waived')),
  received_at timestamptz not null default now(),
  promised_at timestamptz,
  delivered_at timestamptz,
  currency_code char(3) not null default 'INR',
  subtotal numeric(12,2) not null default 0 check (subtotal >= 0),
  discount_amount numeric(12,2) not null default 0 check (discount_amount >= 0),
  tax_amount numeric(12,2) not null default 0 check (tax_amount >= 0),
  total_amount numeric(12,2) not null default 0 check (total_amount >= 0),
  special_instructions text,
  internal_notes text,
  created_by uuid references auth.users(id) on delete set null,
  updated_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (hotel_id,id),
  unique (hotel_id,order_number),
  foreign key (hotel_id,guest_id) references public.hotel_guests(hotel_id,id) on delete restrict,
  foreign key (hotel_id,reservation_id) references public.hotel_reservations(hotel_id,id) on delete restrict,
  foreign key (hotel_id,room_id) references public.hotel_rooms(hotel_id,id) on delete restrict,
  check (discount_amount <= subtotal),
  check (promised_at is null or promised_at >= received_at),
  check ((status = 'delivered' and delivered_at is not null) or status <> 'delivered')
);

create index if not exists hotel_laundry_orders_queue_idx
  on public.hotel_laundry_orders(hotel_id,status,received_at desc);
create index if not exists hotel_laundry_orders_guest_idx
  on public.hotel_laundry_orders(hotel_id,guest_id,received_at desc);
create index if not exists hotel_laundry_orders_reservation_idx
  on public.hotel_laundry_orders(hotel_id,reservation_id,received_at desc);
create index if not exists hotel_laundry_orders_room_idx
  on public.hotel_laundry_orders(hotel_id,room_id,received_at desc);

create table if not exists public.hotel_laundry_order_items (
  id uuid primary key default gen_random_uuid(),
  hotel_id uuid not null references public.hotel_properties(id) on delete cascade,
  order_id uuid not null,
  service_id uuid,
  item_name text not null check (char_length(trim(item_name)) between 1 and 120),
  service_name_snapshot text not null,
  quantity numeric(10,2) not null default 1 check (quantity > 0),
  unit_name text not null default 'piece',
  unit_price numeric(12,2) not null default 0 check (unit_price >= 0),
  line_total numeric(12,2) generated always as (round(quantity * unit_price,2)) stored,
  item_condition text,
  item_notes text,
  returned_quantity numeric(10,2) not null default 0 check (returned_quantity >= 0),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (hotel_id,id),
  foreign key (hotel_id,order_id) references public.hotel_laundry_orders(hotel_id,id) on delete cascade,
  foreign key (hotel_id,service_id) references public.hotel_laundry_services(hotel_id,id) on delete set null (service_id),
  check (returned_quantity <= quantity)
);

create index if not exists hotel_laundry_order_items_order_idx
  on public.hotel_laundry_order_items(hotel_id,order_id);

create table if not exists public.hotel_laundry_status_events (
  id bigint generated always as identity primary key,
  hotel_id uuid not null references public.hotel_properties(id) on delete cascade,
  order_id uuid not null,
  from_status text,
  to_status text not null
    check (to_status in ('received','picked_up','washing','ironing','quality_check','ready','delivered','cancelled')),
  notes text,
  actor_user_id uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  foreign key (hotel_id,order_id) references public.hotel_laundry_orders(hotel_id,id) on delete cascade
);

create index if not exists hotel_laundry_status_events_order_idx
  on public.hotel_laundry_status_events(hotel_id,order_id,created_at desc);

alter table public.hotel_laundry_services enable row level security;
alter table public.hotel_laundry_orders enable row level security;
alter table public.hotel_laundry_order_items enable row level security;
alter table public.hotel_laundry_status_events enable row level security;

revoke all on public.hotel_laundry_services,public.hotel_laundry_orders,
  public.hotel_laundry_order_items,public.hotel_laundry_status_events from anon;
grant select,insert,update,delete on public.hotel_laundry_services,
  public.hotel_laundry_orders,public.hotel_laundry_order_items to authenticated;
grant select,insert on public.hotel_laundry_status_events to authenticated;
grant usage,select on sequence public.hotel_laundry_status_events_id_seq to authenticated;

drop policy if exists hotel_laundry_services_member_read on public.hotel_laundry_services;
create policy hotel_laundry_services_member_read on public.hotel_laundry_services
  for select to authenticated using (public.is_hotel_member(hotel_id));
drop policy if exists hotel_laundry_services_admin_manage on public.hotel_laundry_services;
create policy hotel_laundry_services_admin_manage on public.hotel_laundry_services
  for all to authenticated using (public.has_hotel_admin_access(hotel_id))
  with check (public.has_hotel_admin_access(hotel_id));

drop policy if exists hotel_laundry_orders_member_read on public.hotel_laundry_orders;
create policy hotel_laundry_orders_member_read on public.hotel_laundry_orders
  for select to authenticated using (public.is_hotel_member(hotel_id));
drop policy if exists hotel_laundry_orders_admin_manage on public.hotel_laundry_orders;
create policy hotel_laundry_orders_admin_manage on public.hotel_laundry_orders
  for all to authenticated using (public.has_hotel_admin_access(hotel_id))
  with check (public.has_hotel_admin_access(hotel_id));

drop policy if exists hotel_laundry_order_items_member_read on public.hotel_laundry_order_items;
create policy hotel_laundry_order_items_member_read on public.hotel_laundry_order_items
  for select to authenticated using (public.is_hotel_member(hotel_id));
drop policy if exists hotel_laundry_order_items_admin_manage on public.hotel_laundry_order_items;
create policy hotel_laundry_order_items_admin_manage on public.hotel_laundry_order_items
  for all to authenticated using (public.has_hotel_admin_access(hotel_id))
  with check (public.has_hotel_admin_access(hotel_id));

drop policy if exists hotel_laundry_status_events_member_read on public.hotel_laundry_status_events;
create policy hotel_laundry_status_events_member_read on public.hotel_laundry_status_events
  for select to authenticated using (public.is_hotel_member(hotel_id));
drop policy if exists hotel_laundry_status_events_admin_insert on public.hotel_laundry_status_events;
create policy hotel_laundry_status_events_admin_insert on public.hotel_laundry_status_events
  for insert to authenticated with check (
    public.has_hotel_admin_access(hotel_id)
    and actor_user_id = (select auth.uid())
  );

commit;
