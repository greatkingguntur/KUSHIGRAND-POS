-- Kiosk terminal presence, outlet availability, and operational audit.
begin;

alter table public.kiosk_outlet_settings
  add column if not exists is_enabled boolean not null default true;
alter table public.kiosk_outlet_settings
  add column if not exists maintenance_mode boolean not null default false;

create table if not exists public.kiosk_terminal_registry (
  restaurant_id uuid not null references public.restaurants(id) on delete cascade,
  outlet_id text not null check (char_length(trim(outlet_id)) between 1 and 100),
  terminal_id text not null check (char_length(trim(terminal_id)) between 1 and 160),
  terminal_name text not null default 'Self-Service Kiosk',
  is_enabled boolean not null default true,
  maintenance_mode boolean not null default false,
  last_seen_at timestamptz not null default now(),
  last_order_at timestamptz,
  orders_total bigint not null default 0 check (orders_total >= 0),
  sales_total_paise bigint not null default 0 check (sales_total_paise >= 0),
  failed_checkouts_total bigint not null default 0 check (failed_checkouts_total >= 0),
  abandoned_sessions_total bigint not null default 0 check (abandoned_sessions_total >= 0),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  primary key (restaurant_id, terminal_id)
);
create index if not exists kiosk_terminal_registry_outlet_seen_idx
  on public.kiosk_terminal_registry(restaurant_id, outlet_id, last_seen_at desc);

create table if not exists public.kiosk_operational_events (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants(id) on delete cascade,
  outlet_id text not null,
  terminal_id text not null,
  event_type text not null check (event_type in
    ('session_started','session_cleared','session_abandoned','checkout_failed',
     'checkout_completed','maintenance_enabled','maintenance_disabled',
     'kiosk_enabled','kiosk_disabled')),
  order_id uuid,
  details jsonb not null default '{}'::jsonb,
  idempotency_key text not null,
  actor_user_id uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  unique (restaurant_id, terminal_id, idempotency_key)
);
create index if not exists kiosk_operational_events_restaurant_time_idx
  on public.kiosk_operational_events(restaurant_id, created_at desc);

alter table public.kiosk_terminal_registry enable row level security;
alter table public.kiosk_operational_events enable row level security;
revoke all on public.kiosk_terminal_registry from public, anon, authenticated;
revoke all on public.kiosk_operational_events from public, anon, authenticated;

create or replace function public.set_kiosk_outlet_availability(
  p_restaurant_id uuid,
  p_outlet_id text,
  p_is_enabled boolean,
  p_maintenance_mode boolean
) returns void
language plpgsql
security definer
set search_path = ''
as $availability$
begin
  if auth.uid() is null then
    raise exception 'Authentication required' using errcode = '28000';
  end if;
  if p_restaurant_id is null
     or nullif(trim(coalesce(p_outlet_id, '')), '') is null
     or char_length(p_outlet_id) > 100
     or p_is_enabled is null
     or p_maintenance_mode is null then
    raise exception 'Invalid kiosk availability settings' using errcode = '22023';
  end if;
  if not public.has_restaurant_role(p_restaurant_id, array['owner','manager']) then
    raise exception 'Owner or manager access required' using errcode = '42501';
  end if;
  insert into public.kiosk_outlet_settings(
    restaurant_id, outlet_id, is_enabled, maintenance_mode, updated_by, updated_at
  ) values (
    p_restaurant_id, trim(p_outlet_id), p_is_enabled, p_maintenance_mode, auth.uid(), now()
  )
  on conflict (restaurant_id, outlet_id) do update
    set is_enabled = excluded.is_enabled,
        maintenance_mode = excluded.maintenance_mode,
        updated_by = auth.uid(),
        updated_at = now();
  update public.kiosk_terminal_registry
     set is_enabled = p_is_enabled,
         maintenance_mode = p_maintenance_mode,
         updated_at = now()
   where restaurant_id = p_restaurant_id and outlet_id = trim(p_outlet_id);
end;
$availability$;

create or replace function public.get_kiosk_outlet_availability(
  p_restaurant_id uuid,
  p_outlet_id text
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $outlet_availability$
declare
  v_enabled boolean := true;
  v_maintenance boolean := false;
begin
  if auth.uid() is null then
    raise exception 'Authentication required' using errcode = '28000';
  end if;
  if p_restaurant_id is null
     or nullif(trim(coalesce(p_outlet_id, '')), '') is null
     or char_length(p_outlet_id) > 100
     or not public.has_restaurant_role(p_restaurant_id, array['owner','manager']) then
    raise exception 'Owner or manager access required' using errcode = '42501';
  end if;
  select s.is_enabled, s.maintenance_mode
    into v_enabled, v_maintenance
    from public.kiosk_outlet_settings s
   where s.restaurant_id = p_restaurant_id and s.outlet_id = trim(p_outlet_id);
  return jsonb_build_object(
    'is_enabled', coalesce(v_enabled, true),
    'maintenance_mode', coalesce(v_maintenance, false)
  );
end;
$outlet_availability$;

create or replace function public.upsert_kiosk_terminal(
  p_restaurant_id uuid,
  p_outlet_id text,
  p_terminal_id text,
  p_terminal_name text,
  p_is_enabled boolean,
  p_maintenance_mode boolean
) returns void
language plpgsql
security definer
set search_path = ''
as $heartbeat$
declare
  v_enabled boolean;
  v_maintenance boolean;
begin
  if auth.uid() is null then
    raise exception 'Authentication required' using errcode = '28000';
  end if;
  if p_restaurant_id is null
     or nullif(trim(coalesce(p_outlet_id, '')), '') is null
     or nullif(trim(coalesce(p_terminal_id, '')), '') is null
     or char_length(p_outlet_id) > 100
     or char_length(p_terminal_id) > 160
     or p_is_enabled is null
     or p_maintenance_mode is null then
    raise exception 'Invalid kiosk terminal heartbeat' using errcode = '22023';
  end if;
  if not public.has_restaurant_role(p_restaurant_id, array['owner','manager']) then
    raise exception 'Owner or manager access required' using errcode = '42501';
  end if;
  insert into public.kiosk_outlet_settings(restaurant_id, outlet_id)
  values (p_restaurant_id, trim(p_outlet_id))
  on conflict (restaurant_id, outlet_id) do nothing;
  select is_enabled, maintenance_mode into v_enabled, v_maintenance
    from public.kiosk_outlet_settings
   where restaurant_id = p_restaurant_id and outlet_id = trim(p_outlet_id);
  insert into public.kiosk_terminal_registry(
    restaurant_id, outlet_id, terminal_id, terminal_name,
    is_enabled, maintenance_mode, last_seen_at, updated_at
  ) values (
    p_restaurant_id, trim(p_outlet_id), trim(p_terminal_id),
    coalesce(nullif(trim(p_terminal_name), ''), 'Self-Service Kiosk'),
    p_is_enabled and v_enabled, p_maintenance_mode or v_maintenance,
    now(), now()
  )
  on conflict (restaurant_id, terminal_id) do update
    set outlet_id = excluded.outlet_id,
        terminal_name = excluded.terminal_name,
        is_enabled = excluded.is_enabled,
        maintenance_mode = excluded.maintenance_mode,
        last_seen_at = now(),
        updated_at = now();
end;
$heartbeat$;

create or replace function public.get_kiosk_terminal_status(p_restaurant_id uuid)
returns table (
  terminal_id text,
  outlet_id text,
  terminal_name text,
  terminal_status text,
  last_seen_at timestamptz,
  last_order_at timestamptz,
  orders_total bigint,
  sales_total_paise bigint,
  failed_checkouts_total bigint,
  abandoned_sessions_total bigint
)
language plpgsql
security definer
set search_path = ''
as $status$
begin
  if auth.uid() is null then
    raise exception 'Authentication required' using errcode = '28000';
  end if;
  if p_restaurant_id is null
     or not public.has_restaurant_role(p_restaurant_id, array['owner','manager']) then
    raise exception 'Owner or manager access required' using errcode = '42501';
  end if;
  return query
  select k.terminal_id, k.outlet_id, k.terminal_name,
    case
      when not k.is_enabled then 'disabled'
      when k.maintenance_mode then 'maintenance'
      when k.last_seen_at < now() - interval '2 minutes' then 'offline'
      else 'active'
    end,
    k.last_seen_at, k.last_order_at, k.orders_total, k.sales_total_paise,
    k.failed_checkouts_total, k.abandoned_sessions_total
  from public.kiosk_terminal_registry k
  where k.restaurant_id = p_restaurant_id
  order by k.outlet_id, k.terminal_name;
end;
$status$;

-- Publish the allocated token as a durable cloud change event so every
-- enrolled Billing/Kitchen/Kiosk terminal can decorate the same KOT.
create or replace function public.publish_kiosk_order_token_change()
returns trigger
language plpgsql
security definer
set search_path = ''
as $publish_token$
declare
  v_device_id uuid;
  v_actor_id uuid;
  v_order_source_id text;
  v_now_ms bigint;
begin
  select d.id into v_device_id
    from public.pos_devices d
   where d.restaurant_id = new.restaurant_id
     and d.platform = 'web'
     and d.display_name = 'Web POS Sync'
     and d.status = 'active'
   order by d.created_at, d.id
   limit 1;
  if v_device_id is null then
    select r.created_by into v_actor_id
      from public.restaurants r
     where r.id = new.restaurant_id and r.status = 'active';
    if v_actor_id is null then
      raise exception 'Active restaurant owner is required for kiosk token sync' using errcode = '42501';
    end if;
    insert into public.pos_devices(
      restaurant_id, display_name, app_role, platform, status, registered_by
    ) values (
      new.restaurant_id, 'Web POS Sync', 'master', 'web', 'active', v_actor_id
    ) returning id into v_device_id;
  end if;
  select coalesce(o.sync_source_id, replace(o.id::text, '-', ''))
    into v_order_source_id
    from public.restaurant_orders o
   where o.restaurant_id = new.restaurant_id and o.id = new.order_id;
  v_order_source_id := coalesce(v_order_source_id, replace(new.order_id::text, '-', ''));
  v_now_ms := (extract(epoch from now()) * 1000)::bigint;
  insert into public.cloud_change_events(
    restaurant_id, source_device_id, entity_type, entity_id,
    operation, schema_version, payload
  ) values (
    new.restaurant_id, v_device_id, 'kiosk_order_token', v_order_source_id,
    'upsert', 1,
    jsonb_build_object(
      'id', v_order_source_id,
      'order_id', v_order_source_id,
      'kiosk_token', new.token_number,
      'outlet_id', new.outlet_id,
      'business_day', new.business_day::text,
      'updated_at_utc_ms', v_now_ms
    )
  );
  return new;
end;
$publish_token$;

drop trigger if exists kiosk_order_token_cloud_change on public.kiosk_order_tokens;
create trigger kiosk_order_token_cloud_change
  after insert on public.kiosk_order_tokens
  for each row execute function public.publish_kiosk_order_token_change();

create or replace function public.get_kiosk_customer_order_status(
  p_restaurant_id uuid,
  p_order_id uuid
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $customer_status$
declare
  v_order public.restaurant_orders%rowtype;
  v_token bigint;
  v_table_name text;
  v_kot_status text;
  v_customer_status text;
begin
  if auth.uid() is null then
    raise exception 'Authentication required' using errcode = '28000';
  end if;
  if p_restaurant_id is null or p_order_id is null
     or not public.has_restaurant_role(p_restaurant_id, array['owner','manager']) then
    raise exception 'Owner or manager access required' using errcode = '42501';
  end if;
  select * into v_order
    from public.restaurant_orders
   where restaurant_id = p_restaurant_id and id = p_order_id
   limit 1;
  if not found then
    raise exception 'Kiosk order not found' using errcode = 'P0002';
  end if;
  select token_number into v_token
    from public.kiosk_order_tokens
   where restaurant_id = p_restaurant_id and order_id = p_order_id
   limit 1;
  select t.name into v_table_name
    from public.dining_tables t
   where t.restaurant_id = p_restaurant_id and t.id = v_order.table_id
   limit 1;
  select k.status into v_kot_status
    from public.kitchen_tickets k
   where k.restaurant_id = p_restaurant_id and k.order_id = p_order_id
   order by k.created_at desc
   limit 1;
  if v_order.status in ('cancelled','voided')
     or (exists (select 1 from public.kitchen_tickets k
           where k.restaurant_id = p_restaurant_id and k.order_id = p_order_id)
         and not exists (select 1 from public.kitchen_tickets k
           where k.restaurant_id = p_restaurant_id and k.order_id = p_order_id
             and k.status <> 'cancelled')) then
    v_customer_status := 'cancelled';
  elsif v_order.status = 'completed' then
    v_customer_status := 'completed';
  elsif exists (
    select 1 from public.restaurant_order_items i
     where i.restaurant_id = p_restaurant_id and i.order_id = p_order_id
       and i.status = 'preparing'
  ) or exists (
    select 1 from public.kitchen_tickets k
     where k.restaurant_id = p_restaurant_id and k.order_id = p_order_id
       and k.status = 'preparing'
  ) then
    v_customer_status := 'preparing';
  elsif exists (
    select 1 from public.kitchen_tickets k
     where k.restaurant_id = p_restaurant_id and k.order_id = p_order_id
  ) and not exists (
    select 1 from public.kitchen_tickets k
     where k.restaurant_id = p_restaurant_id and k.order_id = p_order_id
       and k.status not in ('ready','served','cancelled')
  ) and not exists (
    select 1 from public.restaurant_order_items i
     where i.restaurant_id = p_restaurant_id and i.order_id = p_order_id
       and i.status in ('pending','preparing')
  ) then
    v_customer_status := 'ready';
  elsif exists (
    select 1 from public.restaurant_order_items i
     where i.restaurant_id = p_restaurant_id and i.order_id = p_order_id
       and i.status in ('ready','served')
  ) or exists (
    select 1 from public.kitchen_tickets k
     where k.restaurant_id = p_restaurant_id and k.order_id = p_order_id
       and k.status in ('ready','served')
  ) then
    v_customer_status := 'preparing';
  elsif v_kot_status is not null then
    v_customer_status := 'accepted';
  else
    v_customer_status := 'received';
  end if;
  return jsonb_build_object(
    'order_id', p_order_id,
    'status', v_customer_status,
    'kiosk_token', v_token,
    'table_name', v_table_name,
    'order_type', case when v_order.table_id is null then 'takeaway' else 'dine_in' end,
    'payment_status', 'unpaid'
  );
end;
$customer_status$;

create or replace function public.record_kiosk_operational_event(
  p_restaurant_id uuid,
  p_outlet_id text,
  p_terminal_id text,
  p_event_type text,
  p_idempotency_key text,
  p_order_id uuid default null,
  p_details jsonb default '{}'::jsonb
) returns void
language plpgsql
security definer
set search_path = ''
as $event$
declare
  v_inserted integer := 0;
  v_sales_paise bigint := 0;
begin
  if auth.uid() is null then
    raise exception 'Authentication required' using errcode = '28000';
  end if;
  if p_restaurant_id is null
     or nullif(trim(coalesce(p_outlet_id, '')), '') is null
     or nullif(trim(coalesce(p_terminal_id, '')), '') is null
     or nullif(trim(coalesce(p_idempotency_key, '')), '') is null
     or p_event_type not in
       ('session_started','session_cleared','session_abandoned','checkout_failed',
        'checkout_completed','maintenance_enabled','maintenance_disabled',
        'kiosk_enabled','kiosk_disabled')
     or jsonb_typeof(coalesce(p_details, '{}'::jsonb)) <> 'object' then
    raise exception 'Invalid kiosk operational event' using errcode = '22023';
  end if;
  if not public.has_restaurant_role(p_restaurant_id, array['owner','manager']) then
    raise exception 'Owner or manager access required' using errcode = '42501';
  end if;
  insert into public.kiosk_operational_events(
    restaurant_id, outlet_id, terminal_id, event_type,
    idempotency_key, order_id, details, actor_user_id
  ) values (
    p_restaurant_id, trim(p_outlet_id), trim(p_terminal_id), p_event_type,
    trim(p_idempotency_key), p_order_id, coalesce(p_details, '{}'::jsonb), auth.uid()
  ) on conflict (restaurant_id, terminal_id, idempotency_key) do nothing;
  get diagnostics v_inserted = row_count;
  if v_inserted = 1 and p_event_type = 'checkout_completed' then
    if coalesce(p_details->>'total_paise', '') ~ '^[0-9]{1,12}' then
      v_sales_paise := (p_details->>'total_paise')::bigint;
    end if;
    if p_order_id is not null then
      select coalesce(max(o.total_paise), v_sales_paise) into v_sales_paise
        from public.restaurant_orders o
       where o.restaurant_id = p_restaurant_id and o.id = p_order_id;
    end if;
  end if;
  if v_inserted = 1 then
    update public.kiosk_terminal_registry
       set last_order_at = case when p_event_type = 'checkout_completed' then now() else last_order_at end,
           orders_total = orders_total + case when p_event_type = 'checkout_completed' then 1 else 0 end,
           sales_total_paise = sales_total_paise + v_sales_paise,
           failed_checkouts_total = failed_checkouts_total + case when p_event_type = 'checkout_failed' then 1 else 0 end,
           abandoned_sessions_total = abandoned_sessions_total + case when p_event_type = 'session_abandoned' then 1 else 0 end,
           updated_at = now()
     where restaurant_id = p_restaurant_id and terminal_id = trim(p_terminal_id);
  end if;
end;
$event$;

revoke all on function public.get_kiosk_customer_order_status(uuid,uuid) from public, anon;
grant execute on function public.get_kiosk_customer_order_status(uuid,uuid) to authenticated;
revoke all on function public.set_kiosk_outlet_availability(uuid,text,boolean,boolean) from public, anon;
revoke all on function public.get_kiosk_outlet_availability(uuid,text) from public, anon;
revoke all on function public.upsert_kiosk_terminal(uuid,text,text,text,boolean,boolean) from public, anon;
revoke all on function public.get_kiosk_terminal_status(uuid) from public, anon;
revoke all on function public.record_kiosk_operational_event(uuid,text,text,text,text,uuid,jsonb) from public, anon;
grant execute on function public.set_kiosk_outlet_availability(uuid,text,boolean,boolean) to authenticated;
grant execute on function public.get_kiosk_outlet_availability(uuid,text) to authenticated;
grant execute on function public.upsert_kiosk_terminal(uuid,text,text,text,boolean,boolean) to authenticated;
grant execute on function public.get_kiosk_terminal_status(uuid) to authenticated;
grant execute on function public.record_kiosk_operational_event(uuid,text,text,text,text,uuid,jsonb) to authenticated;

commit;
notify pgrst, 'reload schema';
 then
      v_sales_paise := (p_details->>'total_paise')::bigint;
    end if;
    if p_order_id is not null then
      select coalesce(max(o.total_paise), v_sales_paise) into v_sales_paise
        from public.restaurant_orders o
       where o.restaurant_id = p_restaurant_id and o.id = p_order_id;
    end if;
  end if;
  if v_inserted = 1 then
    update public.kiosk_terminal_registry
       set last_order_at = case when p_event_type = 'checkout_completed' then now() else last_order_at end,
           orders_total = orders_total + case when p_event_type = 'checkout_completed' then 1 else 0 end,
           sales_total_paise = sales_total_paise + v_sales_paise,
           failed_checkouts_total = failed_checkouts_total + case when p_event_type = 'checkout_failed' then 1 else 0 end,
           abandoned_sessions_total = abandoned_sessions_total + case when p_event_type = 'session_abandoned' then 1 else 0 end,
           updated_at = now()
     where restaurant_id = p_restaurant_id and terminal_id = trim(p_terminal_id);
  end if;
end;
$event$;

revoke all on function public.get_kiosk_customer_order_status(uuid,uuid) from public, anon;
grant execute on function public.get_kiosk_customer_order_status(uuid,uuid) to authenticated;
revoke all on function public.set_kiosk_outlet_availability(uuid,text,boolean,boolean) from public, anon;
revoke all on function public.get_kiosk_outlet_availability(uuid,text) from public, anon;
revoke all on function public.upsert_kiosk_terminal(uuid,text,text,text,boolean,boolean) from public, anon;
revoke all on function public.get_kiosk_terminal_status(uuid) from public, anon;
revoke all on function public.record_kiosk_operational_event(uuid,text,text,text,text,uuid,jsonb) from public, anon;
grant execute on function public.set_kiosk_outlet_availability(uuid,text,boolean,boolean) to authenticated;
grant execute on function public.get_kiosk_outlet_availability(uuid,text) to authenticated;
grant execute on function public.upsert_kiosk_terminal(uuid,text,text,text,boolean,boolean) to authenticated;
grant execute on function public.get_kiosk_terminal_status(uuid) to authenticated;
grant execute on function public.record_kiosk_operational_event(uuid,text,text,text,text,uuid,jsonb) to authenticated;

commit;
notify pgrst, 'reload schema';
