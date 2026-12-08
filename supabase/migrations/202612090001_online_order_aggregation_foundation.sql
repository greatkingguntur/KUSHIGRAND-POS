-- Funtastik Web POS online-order aggregation foundation.
-- Provider credentials are intentionally NOT stored in these tables. Keep secrets in
-- Supabase Edge Function secrets / approved partner credential storage.
begin;

create table if not exists public.online_channel_connections (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants(id) on delete restrict,
  provider text not null check (provider in ('urbanpiper','other_approved_partner')),
  channel text not null check (channel in ('swiggy','zomato')),
  external_outlet_id text not null,
  display_name text,
  connection_status text not null default 'pending'
    check (connection_status in ('pending','active','paused','error','disconnected')),
  secret_reference text,
  last_verified_at timestamptz,
  last_error_code text,
  last_error_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (restaurant_id, channel, external_outlet_id),
  unique (restaurant_id, id)
);

create table if not exists public.online_orders (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants(id) on delete restrict,
  connection_id uuid,
  channel text not null check (channel in ('swiggy','zomato')),
  external_order_id text not null,
  display_order_number text,
  order_status text not null default 'received'
    check (order_status in ('received','accepted','rejected','preparing','ready','picked_up','completed','cancelled','failed')),
  payment_status text not null default 'unknown'
    check (payment_status in ('unknown','platform_paid','cash_on_delivery','partially_paid','refunded','partially_refunded')),
  payment_mode text,
  currency_code char(3) not null default 'INR' check (currency_code = 'INR'),
  subtotal_paise bigint not null default 0 check (subtotal_paise >= 0),
  tax_paise bigint not null default 0 check (tax_paise >= 0),
  discount_paise bigint not null default 0 check (discount_paise >= 0),
  delivery_fee_paise bigint not null default 0 check (delivery_fee_paise >= 0),
  total_paise bigint not null default 0 check (total_paise >= 0),
  customer_name text,
  customer_phone_masked text,
  delivery_address jsonb not null default '{}'::jsonb,
  special_instructions text,
  raw_payload jsonb not null default '{}'::jsonb,
  external_created_at timestamptz,
  received_at timestamptz not null default now(),
  accepted_at timestamptz,
  ready_at timestamptz,
  completed_at timestamptz,
  cancelled_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (restaurant_id, channel, external_order_id),
  unique (restaurant_id, id),
  foreign key (restaurant_id, connection_id)
    references public.online_channel_connections(restaurant_id, id) on delete restrict
);

create table if not exists public.online_order_items (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants(id) on delete restrict,
  order_id uuid not null,
  external_item_id text,
  menu_item_id uuid,
  item_name text not null check (char_length(trim(item_name)) between 1 and 240),
  quantity numeric(12,3) not null check (quantity > 0),
  unit_price_paise bigint not null default 0 check (unit_price_paise >= 0),
  total_price_paise bigint not null default 0 check (total_price_paise >= 0),
  customizations jsonb not null default '[]'::jsonb,
  notes text,
  created_at timestamptz not null default now(),
  foreign key (restaurant_id, order_id)
    references public.online_orders(restaurant_id, id) on delete cascade
);

create table if not exists public.online_order_events (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants(id) on delete restrict,
  order_id uuid,
  channel text not null check (channel in ('swiggy','zomato')),
  external_event_id text,
  event_type text not null,
  direction text not null check (direction in ('inbound','outbound')),
  processing_status text not null default 'received'
    check (processing_status in ('received','processed','ignored','retrying','failed')),
  payload jsonb not null default '{}'::jsonb,
  error_code text,
  error_message text,
  occurred_at timestamptz,
  processed_at timestamptz,
  created_at timestamptz not null default now(),
  foreign key (restaurant_id, order_id)
    references public.online_orders(restaurant_id, id) on delete restrict
);

create unique index if not exists online_order_events_external_event_uidx
  on public.online_order_events(restaurant_id, channel, external_event_id)
  where external_event_id is not null;

create table if not exists public.online_order_outbox (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants(id) on delete restrict,
  order_id uuid not null,
  channel text not null check (channel in ('swiggy','zomato')),
  action text not null,
  idempotency_key text not null,
  payload jsonb not null default '{}'::jsonb,
  delivery_status text not null default 'pending'
    check (delivery_status in ('pending','processing','delivered','retrying','dead_letter')),
  attempt_count integer not null default 0 check (attempt_count >= 0),
  next_attempt_at timestamptz not null default now(),
  last_error_code text,
  last_error_message text,
  delivered_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (restaurant_id, idempotency_key),
  foreign key (restaurant_id, order_id)
    references public.online_orders(restaurant_id, id) on delete restrict
);

create index if not exists online_orders_restaurant_status_idx
  on public.online_orders(restaurant_id, order_status, received_at desc);
create index if not exists online_orders_channel_created_idx
  on public.online_orders(restaurant_id, channel, received_at desc);
create index if not exists online_order_items_order_idx
  on public.online_order_items(restaurant_id, order_id);
create index if not exists online_order_events_order_idx
  on public.online_order_events(restaurant_id, order_id, created_at desc);
create index if not exists online_order_outbox_pending_idx
  on public.online_order_outbox(delivery_status, next_attempt_at)
  where delivery_status in ('pending','retrying');

alter table public.online_channel_connections enable row level security;
alter table public.online_orders enable row level security;
alter table public.online_order_items enable row level security;
alter table public.online_order_events enable row level security;
alter table public.online_order_outbox enable row level security;

revoke all on public.online_channel_connections, public.online_orders,
  public.online_order_items, public.online_order_events, public.online_order_outbox from anon;
grant select, insert, update, delete on public.online_channel_connections to authenticated;
grant select on public.online_orders, public.online_order_items,
  public.online_order_events, public.online_order_outbox to authenticated;

drop policy if exists "online connections read members" on public.online_channel_connections;
create policy "online connections read members" on public.online_channel_connections
  for select to authenticated using (public.is_restaurant_member(restaurant_id));
drop policy if exists "online connections manage admins" on public.online_channel_connections;
create policy "online connections manage admins" on public.online_channel_connections
  for all to authenticated
  using (public.has_restaurant_role(restaurant_id, array['owner','manager']))
  with check (public.has_restaurant_role(restaurant_id, array['owner','manager']));

drop policy if exists "online orders read members" on public.online_orders;
create policy "online orders read members" on public.online_orders
  for select to authenticated using (public.is_restaurant_member(restaurant_id));
drop policy if exists "online order items read members" on public.online_order_items;
create policy "online order items read members" on public.online_order_items
  for select to authenticated using (public.is_restaurant_member(restaurant_id));
drop policy if exists "online order events read members" on public.online_order_events;
create policy "online order events read members" on public.online_order_events
  for select to authenticated using (public.is_restaurant_member(restaurant_id));
drop policy if exists "online order outbox read admins" on public.online_order_outbox;
create policy "online order outbox read admins" on public.online_order_outbox
  for select to authenticated using (public.has_restaurant_role(restaurant_id, array['owner','manager']));

commit;
notify pgrst, 'reload schema';
