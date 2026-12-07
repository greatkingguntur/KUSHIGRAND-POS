-- Master POS suppliers and atomic goods-received purchasing.
begin;
create table if not exists public.suppliers(
 id uuid primary key default gen_random_uuid(),
 restaurant_id uuid not null references public.restaurants(id) on delete restrict,
 name text not null check(char_length(trim(name)) between 1 and 120),
 phone text,email text,gstin text check(gstin is null or gstin ~ '^[0-9A-Z]{15}$'),
 address text,is_active boolean not null default true,
 created_at timestamptz not null default now(),updated_at timestamptz not null default now(),
 unique(restaurant_id,id),unique(restaurant_id,name)
);
create table if not exists public.purchases(
 id uuid primary key default gen_random_uuid(),
 restaurant_id uuid not null references public.restaurants(id) on delete restrict,
 supplier_id uuid not null,
 invoice_number text not null check(char_length(trim(invoice_number)) between 1 and 80),
 total_cost_paise bigint not null default 0 check(total_cost_paise>=0),
 idempotency_key text not null check(char_length(idempotency_key) between 8 and 160),
 received_by uuid not null default auth.uid() references auth.users(id),
 received_at timestamptz not null default now(),
 unique(restaurant_id,id),unique(restaurant_id,idempotency_key),
 unique(restaurant_id,supplier_id,invoice_number),
 foreign key(restaurant_id,supplier_id) references public.suppliers(restaurant_id,id) on delete restrict
);
create table if not exists public.purchase_items(
 id uuid primary key default gen_random_uuid(),
 restaurant_id uuid not null references public.restaurants(id) on delete restrict,
 purchase_id uuid not null,menu_item_id uuid not null,
 item_name_snapshot text not null,
 quantity_milli bigint not null check(quantity_milli>0),
 unit_cost_paise integer not null check(unit_cost_paise>=0),
 line_total_paise bigint not null check(line_total_paise>=0),
 created_at timestamptz not null default now(),
 unique(restaurant_id,id),
 foreign key(restaurant_id,purchase_id) references public.purchases(restaurant_id,id) on delete restrict,
 foreign key(restaurant_id,menu_item_id) references public.menu_items(restaurant_id,id) on delete restrict
);
create table if not exists public.stock_movements(
 id uuid primary key default gen_random_uuid(),
 restaurant_id uuid not null references public.restaurants(id) on delete restrict,
 menu_item_id uuid not null,
 movement_type text not null check(movement_type in ('opening','restock','adjustment','sale','sale_void')),
 quantity_delta_milli bigint not null check(quantity_delta_milli<>0),
 stock_after_milli bigint not null check(stock_after_milli>=0),
 reference_id uuid,
 idempotency_key text not null check(char_length(idempotency_key) between 8 and 180),
 reason text not null check(char_length(trim(reason)) between 1 and 500),
 actor_user_id uuid not null default auth.uid() references auth.users(id),
 created_at timestamptz not null default now(),
 unique(restaurant_id,id),unique(restaurant_id,idempotency_key),
 foreign key(restaurant_id,menu_item_id) references public.menu_items(restaurant_id,id) on delete restrict
);
create index if not exists suppliers_name_idx on public.suppliers(restaurant_id,is_active,name);
create index if not exists purchases_received_idx on public.purchases(restaurant_id,received_at desc);
create index if not exists purchase_items_purchase_idx on public.purchase_items(restaurant_id,purchase_id);
create index if not exists stock_movements_item_idx on public.stock_movements(restaurant_id,menu_item_id,created_at desc);
alter table public.suppliers enable row level security;
alter table public.purchases enable row level security;
alter table public.purchase_items enable row level security;
alter table public.stock_movements enable row level security;
revoke all on public.suppliers,public.purchases,public.purchase_items,public.stock_movements from anon;
grant select,insert,update,delete on public.suppliers to authenticated;
grant select on public.purchases,public.purchase_items,public.stock_movements to authenticated;
drop policy if exists "suppliers read members" on public.suppliers;
create policy "suppliers read members" on public.suppliers for select to authenticated using(public.is_restaurant_member(restaurant_id));
drop policy if exists "suppliers manage admins" on public.suppliers;
create policy "suppliers manage admins" on public.suppliers for all to authenticated using(public.has_restaurant_role(restaurant_id,array['owner','manager'])) with check(public.has_restaurant_role(restaurant_id,array['owner','manager']));
drop policy if exists "purchases read managers" on public.purchases;
create policy "purchases read managers" on public.purchases for select to authenticated using(public.has_restaurant_role(restaurant_id,array['owner','manager']));
drop policy if exists "purchase items read managers" on public.purchase_items;
create policy "purchase items read managers" on public.purchase_items for select to authenticated using(public.has_restaurant_role(restaurant_id,array['owner','manager']));
drop policy if exists "stock movements read managers" on public.stock_movements;
create policy "stock movements read managers" on public.stock_movements for select to authenticated using(public.has_restaurant_role(restaurant_id,array['owner','manager']));

create or replace function public.receive_stock_purchase(
 p_restaurant_id uuid,p_supplier_id uuid,p_invoice_number text,
 p_lines jsonb,p_idempotency_key text
) returns uuid language plpgsql security invoker set search_path=public
as $$
declare v_purchase uuid;v_existing public.purchases%rowtype;v_line jsonb;
 v_item public.menu_items%rowtype;v_qty bigint;v_cost integer;v_after bigint;
 v_line_total bigint;v_total bigint:=0;v_line_id uuid;v_invoice text;
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then raise exception 'You do not have permission to receive purchases.'; end if;
 v_invoice:=trim(coalesce(p_invoice_number,''));
 if length(v_invoice) not between 1 and 80 or length(trim(coalesce(p_idempotency_key,''))) not between 8 and 160
   or jsonb_typeof(p_lines)<>'array' or jsonb_array_length(p_lines)<1 or jsonb_array_length(p_lines)>100 then
   raise exception 'Enter an invoice number, idempotency key and 1–100 purchase lines.';
 end if;
 select * into v_existing from public.purchases where restaurant_id=p_restaurant_id and idempotency_key=p_idempotency_key;
 if found then return v_existing.id; end if;
 if not exists(select 1 from public.suppliers where restaurant_id=p_restaurant_id and id=p_supplier_id and is_active) then
   raise exception 'Choose an active supplier.';
 end if;
 if exists(select 1 from public.purchases where restaurant_id=p_restaurant_id and supplier_id=p_supplier_id and lower(invoice_number)=lower(v_invoice)) then
   raise exception 'This supplier invoice has already been recorded.';
 end if;
 v_purchase:=gen_random_uuid();
 insert into public.purchases(id,restaurant_id,supplier_id,invoice_number,idempotency_key)
 values(v_purchase,p_restaurant_id,p_supplier_id,v_invoice,p_idempotency_key);
 for v_line in select value from jsonb_array_elements(p_lines) loop
   v_qty:=nullif(v_line->>'quantity_milli','')::bigint;
   v_cost:=nullif(v_line->>'unit_cost_paise','')::integer;
   if v_qty is null or v_qty<=0 or v_cost is null or v_cost<0 then raise exception 'Purchase quantities and costs must be valid non-negative values.'; end if;
   select * into v_item from public.menu_items where restaurant_id=p_restaurant_id and id=(v_line->>'menu_item_id')::uuid and inventory_enabled for update;
   if not found then raise exception 'Every purchase item must have inventory tracking enabled.'; end if;
   v_after:=v_item.stock_quantity_milli+v_qty;
   if v_after<0 then raise exception 'Stock quantity is outside the supported range.'; end if;
   v_line_total:=(v_qty::numeric*v_cost/1000)::bigint;
   v_total:=v_total+v_line_total;v_line_id:=gen_random_uuid();
   update public.menu_items set stock_quantity_milli=v_after,updated_at=now() where restaurant_id=p_restaurant_id and id=v_item.id;
   insert into public.purchase_items(id,restaurant_id,purchase_id,menu_item_id,item_name_snapshot,quantity_milli,unit_cost_paise,line_total_paise)
   values(v_line_id,p_restaurant_id,v_purchase,v_item.id,v_item.name,v_qty,v_cost,v_line_total);
   insert into public.stock_movements(restaurant_id,menu_item_id,movement_type,quantity_delta_milli,stock_after_milli,reference_id,idempotency_key,reason)
   values(p_restaurant_id,v_item.id,'restock',v_qty,v_after,v_purchase,'purchase:'||v_purchase||':'||v_line_id,'Supplier purchase '||v_invoice);
 end loop;
 update public.purchases set total_cost_paise=v_total where restaurant_id=p_restaurant_id and id=v_purchase;
 return v_purchase;
end $$;
revoke all on function public.receive_stock_purchase(uuid,uuid,text,jsonb,text) from public,anon;
grant execute on function public.receive_stock_purchase(uuid,uuid,text,jsonb,text) to authenticated;
commit;
