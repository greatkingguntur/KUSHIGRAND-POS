-- Globally unique daily kiosk tokens across all terminals for each restaurant outlet.
begin;

create table if not exists public.kiosk_order_token_sequences (
  restaurant_id uuid not null references public.restaurants(id) on delete cascade,
  outlet_id text not null check (char_length(trim(outlet_id)) between 1 and 100),
  business_day date not null,
  last_token bigint not null default 0 check (last_token >= 0),
  updated_at timestamptz not null default now(),
  primary key (restaurant_id, outlet_id, business_day)
);

create table if not exists public.kiosk_outlet_settings (
  restaurant_id uuid not null references public.restaurants(id) on delete cascade,
  outlet_id text not null check (char_length(trim(outlet_id)) between 1 and 100),
  token_reset_time time not null default time '00:00',
  updated_by uuid references auth.users(id) on delete set null,
  updated_at timestamptz not null default now(),
  primary key (restaurant_id, outlet_id)
);

create table if not exists public.kiosk_order_tokens (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null,
  outlet_id text not null,
  business_day date not null,
  order_id uuid not null,
  token_number bigint not null check (token_number > 0),
  created_at timestamptz not null default now(),
  foreign key (restaurant_id, outlet_id, business_day)
    references public.kiosk_order_token_sequences(restaurant_id, outlet_id, business_day)
    on delete cascade,
  unique (restaurant_id, outlet_id, order_id),
  unique (restaurant_id, outlet_id, business_day, token_number)
);

alter table public.kiosk_order_token_sequences enable row level security;
alter table public.kiosk_order_tokens enable row level security;
alter table public.kiosk_outlet_settings enable row level security;
revoke all on public.kiosk_order_token_sequences from public, anon, authenticated;
revoke all on public.kiosk_order_tokens from public, anon, authenticated;
revoke all on public.kiosk_outlet_settings from public, anon, authenticated;

create or replace function public.configure_kiosk_outlet_settings(
  p_restaurant_id uuid,
  p_outlet_id text,
  p_token_reset_time time
) returns void
language plpgsql
security definer
set search_path = ''
as $configure$
begin
  if auth.uid() is null then
    raise exception 'Authentication required' using errcode = '28000';
  end if;
  if p_restaurant_id is null
     or nullif(trim(coalesce(p_outlet_id,'')), '') is null
     or char_length(p_outlet_id) > 100
     or p_token_reset_time is null then
    raise exception 'Invalid kiosk outlet settings' using errcode = '22023';
  end if;
  if not public.has_restaurant_role(p_restaurant_id, array['owner','manager']) then
    raise exception 'Owner or manager access required' using errcode = '42501';
  end if;
  insert into public.kiosk_outlet_settings(
    restaurant_id, outlet_id, token_reset_time, updated_by, updated_at
  ) values (
    p_restaurant_id, trim(p_outlet_id), p_token_reset_time, auth.uid(), now()
  )
  on conflict (restaurant_id, outlet_id) do update
    set token_reset_time = excluded.token_reset_time,
        updated_by = excluded.updated_by,
        updated_at = now();
end;
$configure$;

create or replace function public.allocate_kiosk_order_token(
  p_restaurant_id uuid,
  p_outlet_id text,
  p_order_id uuid
) returns jsonb
language plpgsql
security definer
set search_path = ''
as $allocate$
declare
  v_token bigint;
  v_business_day date;
  v_existing_day date;
  v_reset_time time;
  v_business_now timestamp without time zone;
begin
  if auth.uid() is null then
    raise exception 'Authentication required' using errcode = '28000';
  end if;
  if p_restaurant_id is null or p_order_id is null
     or nullif(trim(coalesce(p_outlet_id, '')), '') is null
     or char_length(p_outlet_id) > 100 then
    raise exception 'Invalid kiosk token request' using errcode = '22023';
  end if;
  if not public.has_restaurant_role(p_restaurant_id, array['owner','manager']) then
    raise exception 'Owner or manager access required' using errcode = '42501';
  end if;

  insert into public.kiosk_outlet_settings(restaurant_id, outlet_id)
  values (p_restaurant_id, trim(p_outlet_id))
  on conflict (restaurant_id, outlet_id) do nothing;

  select token_reset_time into v_reset_time
    from public.kiosk_outlet_settings
   where restaurant_id = p_restaurant_id and outlet_id = trim(p_outlet_id);
  v_business_now := now() at time zone 'Asia/Kolkata';
  v_business_day := case
    when v_business_now::time < v_reset_time then v_business_now::date - 1
    else v_business_now::date
  end;

  select token_number, business_day into v_token, v_existing_day
    from public.kiosk_order_tokens
   where restaurant_id = p_restaurant_id
     and outlet_id = trim(p_outlet_id)
     and order_id = p_order_id;
  if v_token is not null then
    return jsonb_build_object('token', v_token, 'business_day', v_existing_day::text);
  end if;

  insert into public.kiosk_order_token_sequences(
    restaurant_id, outlet_id, business_day, last_token
  ) values (p_restaurant_id, trim(p_outlet_id), v_business_day, 1)
  on conflict (restaurant_id, outlet_id, business_day)
  do update set last_token = public.kiosk_order_token_sequences.last_token + 1,
                updated_at = now()
  returning last_token into v_token;

  insert into public.kiosk_order_tokens(
    restaurant_id, outlet_id, business_day, order_id, token_number
  ) values (p_restaurant_id, trim(p_outlet_id), v_business_day, p_order_id, v_token);

  return jsonb_build_object('token', v_token, 'business_day', v_business_day::text);
end;
$allocate$;

revoke all on function public.configure_kiosk_outlet_settings(uuid,text,time) from public, anon;
grant execute on function public.configure_kiosk_outlet_settings(uuid,text,time) to authenticated;
revoke all on function public.allocate_kiosk_order_token(uuid,text,uuid) from public, anon;
grant execute on function public.allocate_kiosk_order_token(uuid,text,uuid) to authenticated;

create or replace function public.validate_kiosk_order_prices(
  p_restaurant_id uuid,
  p_items jsonb
) returns bigint
language plpgsql
security definer
set search_path = ''
as $validate$
declare
  v_line jsonb;
  v_item public.menu_items%rowtype;
  v_item_id_text text;
  v_quantity integer;
  v_option_source_ids text[];
  v_option_total bigint;
  v_line_total bigint;
  v_subtotal bigint := 0;
  v_group record;
  v_selected_count integer;
begin
  if auth.uid() is null then
    raise exception 'Authentication required' using errcode = '28000';
  end if;
  if p_restaurant_id is null
     or not public.has_restaurant_role(p_restaurant_id, array['owner','manager']) then
    raise exception 'Active owner or manager access required' using errcode = '42501';
  end if;
  if p_items is null or jsonb_typeof(p_items) <> 'array'
     or jsonb_array_length(p_items) not between 1 and 100 then
    raise exception 'Select between 1 and 100 order lines' using errcode = '22023';
  end if;

  for v_line in select value from jsonb_array_elements(p_items) loop
    if jsonb_typeof(v_line) <> 'object' then
      raise exception 'Invalid kiosk menu item' using errcode = '22023';
    end if;
    v_item_id_text := coalesce(v_line->>'menu_item_id','');
    if length(v_item_id_text) = 29 then
      if v_item_id_text !~* '^[0-9a-f]{29}' then
        raise exception 'Invalid kiosk menu item ID' using errcode = '22023';
      end if;
      v_item_id_text := lpad(v_item_id_text, 32, '0');
    elsif length(v_item_id_text) not in (32,36) then
      raise exception 'Invalid kiosk menu item ID' using errcode = '22023';
    end if;

    v_quantity := nullif(v_line->>'quantity_milli','')::integer;
    if v_quantity is null or v_quantity not between 1 and 100000 then
      raise exception 'Invalid kiosk item quantity' using errcode = '22023';
    end if;

    select * into v_item
      from public.menu_items
     where id = v_item_id_text::uuid
       and restaurant_id = p_restaurant_id
       and is_available = true
       and coalesce(needs_review,false) = false;
    if not found then
      raise exception 'A selected menu item is unavailable or needs review' using errcode = '55000';
    end if;

    if jsonb_typeof(coalesce(v_line->'option_ids','[]'::jsonb)) <> 'array' then
      raise exception 'Invalid kiosk customizations' using errcode = '22023';
    end if;
    select coalesce(array_agg(value), array[]::text[])
      into v_option_source_ids
      from jsonb_array_elements_text(coalesce(v_line->'option_ids','[]'::jsonb));
    if cardinality(v_option_source_ids) <> (
      select count(distinct x) from unnest(v_option_source_ids) x
    ) then
      raise exception 'A customization cannot be selected more than once' using errcode = '22023';
    end if;

    select coalesce(sum(o.price_delta_paise),0) into v_option_total
      from public.menu_item_options o
     where o.restaurant_id = p_restaurant_id
       and o.menu_item_id = v_item.id
       and o.is_active = true
       and (o.id::text = any(v_option_source_ids)
            or o.sync_source_id = any(v_option_source_ids));
    if cardinality(v_option_source_ids) <> (
      select count(*) from public.menu_item_options o
       where o.restaurant_id = p_restaurant_id
         and o.menu_item_id = v_item.id
         and o.is_active = true
         and (o.id::text = any(v_option_source_ids)
              or o.sync_source_id = any(v_option_source_ids))
    ) then
      raise exception 'A selected customization is no longer available' using errcode = '55000';
    end if;

    for v_group in
      select g.id, g.min_selections, g.max_selections, g.name
        from public.menu_option_groups g
       where g.restaurant_id = p_restaurant_id
         and g.menu_item_id = v_item.id
         and g.is_active = true
    loop
      select count(*) into v_selected_count
        from public.menu_item_options o
       where o.restaurant_id = p_restaurant_id
         and o.menu_item_id = v_item.id
         and o.option_group_id = v_group.id
         and o.is_active = true
         and (o.id::text = any(v_option_source_ids)
              or o.sync_source_id = any(v_option_source_ids));
      if v_selected_count < v_group.min_selections
         or v_selected_count > v_group.max_selections then
        raise exception 'Customization selection is invalid for %', v_group.name using errcode = '22023';
      end if;
    end loop;

    v_line_total := round((v_item.price_paise::numeric + v_option_total) * v_quantity / 1000);
    v_subtotal := v_subtotal + v_line_total;
    if v_subtotal > 2147483647 then
      raise exception 'Kiosk order subtotal exceeds the supported limit' using errcode = '22003';
    end if;
  end loop;
  return v_subtotal;
end;
$validate$;

revoke all on function public.validate_kiosk_order_prices(uuid,jsonb) from public, anon;
grant execute on function public.validate_kiosk_order_prices(uuid,jsonb) to authenticated;

commit;
notify pgrst, 'reload schema';
