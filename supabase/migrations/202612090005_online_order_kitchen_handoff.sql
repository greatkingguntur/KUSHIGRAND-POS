-- Idempotent handoff from a marketplace order into the existing Web POS KOT queue.
-- This creates a local kitchen ticket only; it does not accept the marketplace order
-- or send a status update to Swiggy/Zomato.
begin;

create table if not exists public.online_order_kitchen_handoffs (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants(id) on delete restrict,
  online_order_id uuid not null,
  restaurant_order_id uuid not null,
  handoff_status text not null default 'queued'
    check (handoff_status in ('queued','completed','failed')),
  created_by uuid not null references auth.users(id) on delete restrict,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (restaurant_id, online_order_id),
  unique (restaurant_id, restaurant_order_id),
  foreign key (restaurant_id, online_order_id)
    references public.online_orders(restaurant_id, id) on delete restrict,
  foreign key (restaurant_id, restaurant_order_id)
    references public.restaurant_orders(restaurant_id, id) on delete restrict
);

create index if not exists online_order_kitchen_handoffs_status_idx
  on public.online_order_kitchen_handoffs(restaurant_id, handoff_status, created_at desc);

alter table public.online_order_kitchen_handoffs enable row level security;
revoke all on public.online_order_kitchen_handoffs from anon;
grant select on public.online_order_kitchen_handoffs to authenticated;
drop policy if exists "online kitchen handoffs read members" on public.online_order_kitchen_handoffs;
create policy "online kitchen handoffs read members"
  on public.online_order_kitchen_handoffs
  for select to authenticated
  using (public.is_restaurant_member(restaurant_id));

create or replace function public.handoff_online_order_to_kitchen(
  p_restaurant_id uuid,
  p_online_order_id uuid
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user uuid := auth.uid();
  v_online public.online_orders%rowtype;
  v_existing uuid;
  v_restaurant_order uuid;
  v_item_count integer;
  v_local_total bigint;
begin
  if v_user is null then
    raise exception 'Authentication required' using errcode = '28000';
  end if;
  if not public.has_restaurant_role(p_restaurant_id, array['owner','manager','cashier']) then
    raise exception 'Online order handoff permission required' using errcode = '42501';
  end if;

  select h.restaurant_order_id into v_existing
    from public.online_order_kitchen_handoffs h
   where h.restaurant_id = p_restaurant_id
     and h.online_order_id = p_online_order_id;
  if v_existing is not null then
    return v_existing;
  end if;

  select o.* into v_online
    from public.online_orders o
   where o.restaurant_id = p_restaurant_id
     and o.id = p_online_order_id
   for update;
  if not found then
    raise exception 'Online order not found in this restaurant' using errcode = 'P0002';
  end if;
  -- Re-check after acquiring the order row lock. A concurrent handoff may
  -- have committed while this transaction was waiting for the lock.
  select h.restaurant_order_id into v_existing
    from public.online_order_kitchen_handoffs h
   where h.restaurant_id = p_restaurant_id
     and h.online_order_id = p_online_order_id;
  if v_existing is not null then
    return v_existing;
  end if;

  if v_online.order_status not in ('received','accepted') then
    raise exception 'Only received or accepted online orders can be sent to kitchen' using errcode = '55000';
  end if;

  select count(*) into v_item_count
    from public.online_order_items i
   where i.restaurant_id = p_restaurant_id
     and i.order_id = p_online_order_id;
  if v_item_count < 1 or v_item_count > 200 then
    raise exception 'Online order must contain 1 to 200 valid items' using errcode = '22023';
  end if;

  if v_online.discount_paise > v_online.subtotal_paise then
    raise exception 'Online order discount exceeds subtotal' using errcode = '22023';
  end if;
  v_local_total := v_online.subtotal_paise - v_online.discount_paise + v_online.tax_paise;
  if v_online.subtotal_paise > 2147483647
     or v_online.discount_paise > 2147483647
     or v_online.tax_paise > 2147483647
     or v_local_total > 2147483647 then
    raise exception 'Order amount exceeds Web POS billing limits' using errcode = '22003';
  end if;
  if exists (
    select 1 from public.online_order_items i
     where i.restaurant_id = p_restaurant_id
       and i.order_id = p_online_order_id
       and (char_length(trim(i.item_name)) > 120
         or i.unit_price_paise > 2147483647
         or i.quantity > 10000)
  ) then
    raise exception 'One or more items exceed Web POS kitchen limits' using errcode = '22003';
  end if;

  insert into public.restaurant_orders(
    restaurant_id, table_id, source, status, order_type, guest_count,
    customer_name, notes, subtotal_paise, discount_paise, tax_paise,
    total_paise, tax_mode, tax_rate, created_by, submitted_at
  ) values (
    p_restaurant_id, null, 'online', 'submitted', 'delivery', 1,
    v_online.customer_name,
    coalesce(v_online.special_instructions, ''),
    v_online.subtotal_paise::integer,
    v_online.discount_paise::integer,
    v_online.tax_paise::integer,
    v_local_total::integer,
    case when v_online.tax_paise > 0 then 'cgst_sgst' else 'none' end,
    0, v_user, now()
  ) returning id into v_restaurant_order;

  insert into public.restaurant_order_items(
    restaurant_id, order_id, menu_item_id, item_name, quantity,
    unit_price_paise, options, special_instructions
  )
  select p_restaurant_id, v_restaurant_order, i.menu_item_id,
         i.item_name, i.quantity, i.unit_price_paise::integer,
         case when jsonb_typeof(i.customizations) = 'array' then i.customizations else '[]'::jsonb end,
         coalesce(i.notes, '')
    from public.online_order_items i
   where i.restaurant_id = p_restaurant_id
     and i.order_id = p_online_order_id;

  insert into public.kitchen_tickets(restaurant_id, order_id, status, station)
  values (p_restaurant_id, v_restaurant_order, 'new', 'Main');

  insert into public.online_order_kitchen_handoffs(
    restaurant_id, online_order_id, restaurant_order_id, handoff_status, created_by
  ) values (
    p_restaurant_id, p_online_order_id, v_restaurant_order, 'queued', v_user
  );

  insert into public.audit_events(
    restaurant_id, actor_user_id, action, entity_type, entity_id, details
  ) values (
    p_restaurant_id, v_user, 'online_order_sent_to_kitchen',
    'online_order', p_online_order_id::text,
    jsonb_build_object('restaurant_order_id', v_restaurant_order, 'source', 'online')
  );

  return v_restaurant_order;
end;
$$;

revoke all on function public.handoff_online_order_to_kitchen(uuid,uuid) from public, anon;
grant execute on function public.handoff_online_order_to_kitchen(uuid,uuid) to authenticated;

do $
declare
  v_table text;
  v_tables text[] := array['online_orders','online_order_kitchen_handoffs'];
begin
  if not exists (select 1 from pg_publication where pubname = 'supabase_realtime') then
    raise exception 'Supabase Realtime publication is missing';
  end if;
  foreach v_table in array v_tables loop
    execute format('alter table public.%I replica identity full', v_table);
    if not exists (
      select 1 from pg_publication_tables
       where pubname = 'supabase_realtime'
         and schemaname = 'public'
         and tablename = v_table
    ) then
      execute format('alter publication supabase_realtime add table public.%I', v_table);
    end if;
  end loop;
end;
$;

commit;
notify pgrst, 'reload schema';
