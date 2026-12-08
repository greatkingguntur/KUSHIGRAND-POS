begin;

-- Public QR tokens are unguessable, revocable, and scoped to one Web POS dining table.
create table if not exists public.web_pos_qr_table_tokens (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants(id) on delete cascade,
  table_id uuid not null,
  token text not null unique default encode(gen_random_bytes(24),'hex'),
  label text not null default '',
  is_active boolean not null default true,
  created_by uuid not null default auth.uid() references auth.users(id),
  created_at timestamptz not null default now(),
  revoked_at timestamptz,
  unique(restaurant_id,id),
  foreign key(restaurant_id,table_id) references public.dining_tables(restaurant_id,id) on delete cascade
);
create index if not exists web_pos_qr_tokens_table_idx
  on public.web_pos_qr_table_tokens(restaurant_id,table_id,is_active);

alter table public.web_pos_qr_table_tokens enable row level security;
revoke all on public.web_pos_qr_table_tokens from anon;
grant select,insert,update on public.web_pos_qr_table_tokens to authenticated;
drop policy if exists web_pos_qr_tokens_read on public.web_pos_qr_table_tokens;
create policy web_pos_qr_tokens_read on public.web_pos_qr_table_tokens
 for select to authenticated using(public.is_restaurant_member(restaurant_id));
drop policy if exists web_pos_qr_tokens_manage on public.web_pos_qr_table_tokens;
create policy web_pos_qr_tokens_manage on public.web_pos_qr_table_tokens
 for all to authenticated using(public.has_restaurant_role(restaurant_id,array['owner','manager']))
 with check(public.has_restaurant_role(restaurant_id,array['owner','manager']) and created_by=auth.uid());

-- Guest QR orders have no authenticated creator; all staff-created orders still require one.
alter table public.restaurant_orders alter column created_by drop not null;
alter table public.restaurant_orders drop constraint if exists restaurant_orders_guest_creator_check;
alter table public.restaurant_orders add constraint restaurant_orders_guest_creator_check
 check(source='online' or created_by is not null);

create or replace function public.web_pos_qr_public_menu(p_token text)
returns jsonb language plpgsql stable security definer set search_path=public,pg_temp as $$
declare v_restaurant uuid; v_table uuid; v_result jsonb;
begin
 select restaurant_id,table_id into v_restaurant,v_table
 from public.web_pos_qr_table_tokens where token=p_token and is_active and revoked_at is null;
 if v_restaurant is null then raise exception 'QR code is invalid or has been revoked'; end if;
 select jsonb_build_object(
   'restaurant',jsonb_build_object('id',r.id,'name',coalesce(p.display_name,r.name)),
   'table',jsonb_build_object('id',t.id,'name',t.name),
   'categories',coalesce((select jsonb_agg(jsonb_build_object('id',c.id,'name',c.name,'sort_order',c.sort_order) order by c.sort_order,c.name)
     from public.menu_categories c where c.restaurant_id=v_restaurant and c.is_active),'[]'::jsonb),
   'items',coalesce((select jsonb_agg(jsonb_build_object(
       'id',i.id,'category_id',i.category_id,'name',i.name,'description',i.description,'price_paise',i.price_paise,
       'options',coalesce((select jsonb_agg(jsonb_build_object('id',o.id,'name',o.name,'option_type',o.option_type,'price_delta_paise',o.price_delta_paise) order by o.sort_order,o.name)
         from public.menu_item_options o where o.restaurant_id=v_restaurant and o.menu_item_id=i.id and o.is_active),'[]'::jsonb))
       order by i.sort_order,i.name) from public.menu_items i
       where i.restaurant_id=v_restaurant and i.is_available),'[]'::jsonb)
 ) into v_result from public.restaurants r
 join public.dining_tables t on t.restaurant_id=r.id and t.id=v_table
 left join public.web_pos_restaurant_profiles p on p.restaurant_id=r.id
 where r.id=v_restaurant;
 return v_result;
end; $$;

create or replace function public.web_pos_qr_submit_order(
 p_token text, p_items jsonb, p_customer_name text default null, p_notes text default ''
) returns jsonb language plpgsql security definer set search_path=public,pg_temp as $$
declare
 v_restaurant uuid; v_table uuid; v_order uuid; v_subtotal bigint:=0;
 v_line jsonb; v_item record; v_qty numeric; v_options jsonb; v_option_ids uuid[];
 v_option_total bigint; v_line_total bigint; v_order_number bigint;
begin
 select restaurant_id,table_id into v_restaurant,v_table
 from public.web_pos_qr_table_tokens where token=p_token and is_active and revoked_at is null;
 if v_restaurant is null then raise exception 'QR code is invalid or has been revoked'; end if;
 if jsonb_typeof(p_items)<>'array' or jsonb_array_length(p_items)=0 or jsonb_array_length(p_items)>50 then
   raise exception 'Select between 1 and 50 menu items';
 end if;
 if exists(select 1 from public.dining_tables where id=v_table and restaurant_id=v_restaurant and status='inactive') then
   raise exception 'This table is not accepting orders';
 end if;
 -- Validate every line and calculate the exact server-side amount before creating anything.
 for v_line in select value from jsonb_array_elements(p_items) loop
   v_qty:=nullif(v_line->>'quantity','')::numeric;
   if v_qty is null or v_qty<=0 or v_qty>100 then raise exception 'Invalid item quantity'; end if;
   select id,name,price_paise into v_item from public.menu_items
    where id=(v_line->>'menu_item_id')::uuid and restaurant_id=v_restaurant and is_available;
   if not found then raise exception 'A selected menu item is unavailable'; end if;
   v_options:=coalesce(v_line->'option_ids','[]'::jsonb);
   if jsonb_typeof(v_options)<>'array' then raise exception 'Invalid item customizations'; end if;
   select coalesce(sum(o.price_delta_paise),0) into v_option_total
    from public.menu_item_options o
    where o.restaurant_id=v_restaurant and o.menu_item_id=v_item.id and o.is_active
      and o.id in (select value::uuid from jsonb_array_elements_text(v_options));
   if (select count(*) from jsonb_array_elements_text(v_options)) <>
      (select count(*) from public.menu_item_options o where o.restaurant_id=v_restaurant and o.menu_item_id=v_item.id and o.is_active
        and o.id in (select value::uuid from jsonb_array_elements_text(v_options))) then
     raise exception 'One or more customizations are invalid';
   end if;
   v_subtotal:=v_subtotal+round((v_item.price_paise+v_option_total)*v_qty);
 end loop;
 if v_subtotal>2147483647 then raise exception 'Order total exceeds the supported limit'; end if;
 insert into public.restaurant_orders(restaurant_id,table_id,source,status,customer_name,notes,subtotal_paise,discount_paise,tax_paise,total_paise,tax_mode,tax_rate,created_by,submitted_at)
 values(v_restaurant,v_table,'online','submitted',nullif(trim(p_customer_name),''),coalesce(p_notes,''),v_subtotal,0,0,v_subtotal,'none',0,null,now())
 returning id,order_number into v_order,v_order_number;
 for v_line in select value from jsonb_array_elements(p_items) loop
   v_qty:=(v_line->>'quantity')::numeric;
   select id,name,price_paise into v_item from public.menu_items
    where id=(v_line->>'menu_item_id')::uuid and restaurant_id=v_restaurant;
   v_options:=coalesce(v_line->'option_ids','[]'::jsonb);
   select coalesce(sum(o.price_delta_paise),0) into v_option_total from public.menu_item_options o
    where o.restaurant_id=v_restaurant and o.menu_item_id=v_item.id and o.is_active
      and o.id in (select value::uuid from jsonb_array_elements_text(v_options));
   select coalesce(jsonb_agg(jsonb_build_object('id',o.id,'name',o.name,'price_delta_paise',o.price_delta_paise)),'[]'::jsonb)
    into v_options from public.menu_item_options o where o.restaurant_id=v_restaurant and o.menu_item_id=v_item.id
      and o.id in (select value::uuid from jsonb_array_elements_text(coalesce(v_line->'option_ids','[]'::jsonb)));
   insert into public.restaurant_order_items(restaurant_id,order_id,menu_item_id,item_name,quantity,unit_price_paise,options,special_instructions,status)
   values(v_restaurant,v_order,v_item.id,v_item.name,v_qty,v_item.price_paise+v_option_total,v_options,coalesce(v_line->>'instructions',''),'pending');
 end loop;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station)
 values(v_restaurant,v_order,'new','Main');
 update public.dining_tables set status='occupied',updated_at=now() where id=v_table and restaurant_id=v_restaurant;
 return jsonb_build_object('order_id',v_order,'order_number',v_order_number,'status','submitted','total_paise',v_subtotal);
end; $$;

revoke all on function public.web_pos_qr_public_menu(text) from public;
revoke all on function public.web_pos_qr_submit_order(text,jsonb,text,text) from public;
grant execute on function public.web_pos_qr_public_menu(text) to anon,authenticated;
grant execute on function public.web_pos_qr_submit_order(text,jsonb,text,text) to anon,authenticated;

commit;
