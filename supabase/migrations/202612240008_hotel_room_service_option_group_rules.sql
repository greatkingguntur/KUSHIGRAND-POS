-- Enforce menu-option group selection rules for native hotel room-service orders.
-- Keep the existing atomic order/KOT/folio implementation as the trusted inner routine.
begin;

alter function public.place_hotel_food_order(uuid,uuid,jsonb,text)
  rename to place_hotel_food_order_legacy;

create function public.place_hotel_food_order(
  p_hotel_id uuid,
  p_reservation_id uuid,
  p_items jsonb,
  p_notes text default null
) returns uuid
language plpgsql
security definer
set search_path=''
as $$
declare
  v_restaurant uuid;
  v_line jsonb;
  v_item_id uuid;
  v_group record;
  v_selected integer;
  v_option_count integer;
  v_result uuid;
begin
  if auth.uid() is null then
    raise exception 'authentication_required' using errcode='28000';
  end if;

  select hp.restaurant_id into v_restaurant
  from public.hotel_properties hp
  where hp.id=p_hotel_id;

  if v_restaurant is null then
    raise exception 'hotel_not_found' using errcode='P0002';
  end if;

  if not exists (
    select 1 from public.restaurant_memberships rm
    where rm.restaurant_id=v_restaurant
      and rm.user_id=auth.uid()
      and rm.status='active'
      and rm.role in ('owner','manager')
  ) then
    raise exception 'hotel_food_order_access_required' using errcode='42501';
  end if;

  if p_items is null or jsonb_typeof(p_items)<>'array'
     or jsonb_array_length(p_items) not between 1 and 100 then
    raise exception 'add_at_least_one_menu_item' using errcode='22023';
  end if;

  for v_line in select value from jsonb_array_elements(p_items) loop
    if jsonb_typeof(v_line)<>'object'
       or coalesce(v_line->>'menu_item_id','') !~* '^[0-9a-f-]{36}$' then
      raise exception 'invalid_order_item' using errcode='22023';
    end if;
    v_item_id:=(v_line->>'menu_item_id')::uuid;

    if jsonb_typeof(coalesce(v_line->'option_ids','[]'::jsonb))<>'array'
       or jsonb_array_length(coalesce(v_line->'option_ids','[]'::jsonb))>20 then
      raise exception 'invalid_menu_options' using errcode='22023';
    end if;
    if exists (
      select 1
      from jsonb_array_elements_text(coalesce(v_line->'option_ids','[]'::jsonb)) x
      where x !~* '^[0-9a-f-]{36}$'
    ) then
      raise exception 'invalid_menu_option' using errcode='22023';
    end if;

    select count(*) into v_option_count
    from jsonb_array_elements_text(coalesce(v_line->'option_ids','[]'::jsonb));
    if v_option_count <> (
      select count(distinct x)
      from jsonb_array_elements_text(coalesce(v_line->'option_ids','[]'::jsonb)) x
    ) then
      raise exception 'duplicate_menu_option' using errcode='22023';
    end if;

    if not exists (
      select 1 from public.menu_items mi
      where mi.id=v_item_id and mi.restaurant_id=v_restaurant and mi.is_available
    ) then
      raise exception 'menu_item_unavailable' using errcode='55000';
    end if;

    -- A submitted option must belong to this item and an active option group.
    if exists (
      select 1
      from jsonb_array_elements_text(coalesce(v_line->'option_ids','[]'::jsonb)) x
      left join public.menu_item_options o
        on o.id=x::uuid and o.restaurant_id=v_restaurant
       and o.menu_item_id=v_item_id and o.is_active
      left join public.menu_option_groups g
        on g.id=o.option_group_id and g.restaurant_id=v_restaurant
       and g.menu_item_id=v_item_id and g.is_active
      where o.id is null or g.id is null
    ) then
      raise exception 'menu_option_unavailable' using errcode='55000';
    end if;

    for v_group in
      select g.id,g.name,g.min_selections,g.max_selections,g.is_required
      from public.menu_option_groups g
      where g.restaurant_id=v_restaurant
        and g.menu_item_id=v_item_id
        and g.is_active
    loop
      select count(*) into v_selected
      from public.menu_item_options o
      where o.restaurant_id=v_restaurant
        and o.menu_item_id=v_item_id
        and o.option_group_id=v_group.id
        and o.is_active
        and o.id in (
          select x::uuid
          from jsonb_array_elements_text(coalesce(v_line->'option_ids','[]'::jsonb)) x
        );

      if v_selected < greatest(v_group.min_selections,
                               case when v_group.is_required then 1 else 0 end)
         or v_selected > v_group.max_selections then
        raise exception 'Select between % and % options in %',
          greatest(v_group.min_selections,
                   case when v_group.is_required then 1 else 0 end),
          v_group.max_selections,
          v_group.name using errcode='22023';
      end if;
    end loop;
  end loop;

  -- The legacy routine remains the sole writer for restaurant order, KOT and folio rows.
  v_result:=public.place_hotel_food_order_legacy(
    p_hotel_id,p_reservation_id,p_items,p_notes
  );
  return v_result;
end;
$$;

revoke all on function public.place_hotel_food_order_legacy(uuid,uuid,jsonb,text)
  from public,anon,authenticated;
revoke all on function public.place_hotel_food_order(uuid,uuid,jsonb,text)
  from public,anon;
grant execute on function public.place_hotel_food_order(uuid,uuid,jsonb,text)
  to authenticated;

commit;
notify pgrst,'reload schema';
