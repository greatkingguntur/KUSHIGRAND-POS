-- Group menu variants/add-ons and enforce selection rules server-side.
begin;

create table public.menu_option_groups (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants(id) on delete restrict,
  menu_item_id uuid not null,
  name text not null check (char_length(trim(name)) between 1 and 80),
  option_type text not null check (option_type in ('variant','addon')),
  selection_mode text not null default 'multiple' check (selection_mode in ('single','multiple')),
  is_required boolean not null default false,
  min_selections integer not null default 0 check (min_selections between 0 and 20),
  max_selections integer not null default 20 check (max_selections between 1 and 20),
  sort_order integer not null default 0,
  is_active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (restaurant_id,id),
  foreign key (restaurant_id,menu_item_id) references public.menu_items(restaurant_id,id) on delete cascade,
  check (min_selections <= max_selections),
  check (not is_required or min_selections >= 1),
  check (selection_mode <> 'single' or max_selections = 1)
);
create index menu_option_groups_item_idx
  on public.menu_option_groups(restaurant_id,menu_item_id,is_active,sort_order);

alter table public.menu_item_options add column option_group_id uuid;
alter table public.menu_item_options
  add constraint menu_item_options_group_fk
  foreign key (restaurant_id,option_group_id)
  references public.menu_option_groups(restaurant_id,id) on delete restrict;

-- Preserve existing option behaviour by placing legacy options into optional groups.
insert into public.menu_option_groups(restaurant_id,menu_item_id,name,option_type,selection_mode,is_required,min_selections,max_selections)
select distinct o.restaurant_id,o.menu_item_id,
       case when o.option_type='variant' then 'Variants' else 'Add-ons' end,
       o.option_type,'multiple',false,0,20
from public.menu_item_options o
where o.option_group_id is null
on conflict do nothing;

update public.menu_item_options o
set option_group_id=g.id
from public.menu_option_groups g
where o.option_group_id is null
  and g.restaurant_id=o.restaurant_id
  and g.menu_item_id=o.menu_item_id
  and g.option_type=o.option_type
  and g.name=case when o.option_type='variant' then 'Variants' else 'Add-ons' end;

alter table public.menu_item_options
  alter column option_group_id set not null;

create index menu_item_options_group_idx
  on public.menu_item_options(restaurant_id,option_group_id,is_active,sort_order);

alter table public.menu_option_groups enable row level security;
revoke all on public.menu_option_groups from anon;
grant select,insert,update,delete on public.menu_option_groups to authenticated;
create policy "menu option groups read members"
  on public.menu_option_groups for select to authenticated
  using (public.is_restaurant_member(restaurant_id));
create policy "menu option groups manage admins"
  on public.menu_option_groups for all to authenticated
  using (public.has_restaurant_role(restaurant_id,array['owner','manager']))
  with check (public.has_restaurant_role(restaurant_id,array['owner','manager']));

-- Wrap the existing server-priced order RPC so group constraints are checked
-- before the original atomic order creation routine runs.
alter function public.place_waiter_order(uuid,uuid,integer,text,text,jsonb)
  rename to place_waiter_order_legacy;

create function public.place_waiter_order(
  p_restaurant_id uuid,p_table_id uuid,p_guest_count integer,
  p_customer_name text,p_notes text,p_items jsonb
) returns uuid
language plpgsql security definer set search_path=''
as $$
declare
  v_line jsonb;
  v_item_id uuid;
  v_group record;
  v_selected integer;
  v_result uuid;
begin
  if auth.uid() is null then
    raise exception 'Authentication required' using errcode='28000';
  end if;
  if p_items is null or jsonb_typeof(p_items)<>'array' then
    raise exception 'Invalid order items' using errcode='22023';
  end if;

  for v_line in select value from jsonb_array_elements(p_items) loop
    if coalesce(v_line->>'menu_item_id','') !~* '^[0-9a-f-]{36}$' then
      raise exception 'Invalid menu item' using errcode='22023';
    end if;
    v_item_id:=(v_line->>'menu_item_id')::uuid;

    if not exists (
      select 1 from public.menu_items i
      where i.id=v_item_id and i.restaurant_id=p_restaurant_id and i.is_available
    ) then
      raise exception 'A selected menu item is unavailable' using errcode='55000';
    end if;

    for v_group in
      select g.id,g.name,g.min_selections,g.max_selections,g.is_required
      from public.menu_option_groups g
      where g.restaurant_id=p_restaurant_id
        and g.menu_item_id=v_item_id and g.is_active
    loop
      select count(*) into v_selected
      from public.menu_item_options o
      where o.restaurant_id=p_restaurant_id
        and o.menu_item_id=v_item_id
        and o.option_group_id=v_group.id
        and o.is_active
        and o.id in (
          select x::uuid
          from jsonb_array_elements_text(coalesce(v_line->'option_ids','[]'::jsonb)) x
          where x ~* '^[0-9a-f-]{36}$'
        );

      if v_selected < v_group.min_selections
         or v_selected > v_group.max_selections
         or (v_group.is_required and v_selected=0) then
        raise exception 'Select between % and % options in %',
          greatest(v_group.min_selections,case when v_group.is_required then 1 else 0 end),
          v_group.max_selections,v_group.name using errcode='22023';
      end if;
    end loop;

    -- Every submitted option must belong to this menu item and an active group.
    if exists (
      select 1
      from jsonb_array_elements_text(coalesce(v_line->'option_ids','[]'::jsonb)) x
      left join public.menu_item_options o
        on o.id=x::uuid and o.restaurant_id=p_restaurant_id
       and o.menu_item_id=v_item_id and o.is_active
      left join public.menu_option_groups g
        on g.id=o.option_group_id and g.restaurant_id=p_restaurant_id
       and g.menu_item_id=v_item_id and g.is_active
      where x !~* '^[0-9a-f-]{36}$' or o.id is null or g.id is null
    ) then
      raise exception 'An option is no longer available' using errcode='55000';
    end if;
  end loop;

  v_result:=public.place_waiter_order_legacy(
    p_restaurant_id,p_table_id,p_guest_count,p_customer_name,p_notes,p_items
  );
  return v_result;
end;
$$;

revoke all on function public.place_waiter_order_legacy(uuid,uuid,integer,text,text,jsonb) from public,anon,authenticated;
revoke all on function public.place_waiter_order(uuid,uuid,integer,text,text,jsonb) from public,anon;
grant execute on function public.place_waiter_order(uuid,uuid,integer,text,text,jsonb) to authenticated;

commit;
