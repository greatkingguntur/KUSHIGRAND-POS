-- PR1: Advanced Billing POS, order lifecycle and customer management.
begin;

alter table public.restaurant_orders
  drop constraint if exists restaurant_orders_order_type_check;
alter table public.restaurant_orders
  add constraint restaurant_orders_order_type_check check(order_type in ('dine_in','delivery','takeaway','counter'));

alter table public.restaurant_orders
  add column if not exists customer_id uuid,
  add column if not exists customer_phone text,
  add column if not exists cashier_user_id uuid references auth.users(id) on delete set null,
  add column if not exists billing_reference text;

create table if not exists public.billing_customers (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants(id) on delete restrict,
  full_name text not null check (char_length(trim(full_name)) between 1 and 120),
  phone text not null check (phone ~ '^\+?[0-9]{8,15}$'),
  email text,
  gstin text,
  business_name text,
  billing_address jsonb not null default '{}'::jsonb check (jsonb_typeof(billing_address)='object'),
  notes text not null default '',
  credit_limit_paise bigint not null default 0 check (credit_limit_paise>=0),
  discount_percent numeric(5,2) not null default 0 check(discount_percent between 0 and 100),
  opening_balance_paise bigint not null default 0,
  wallet_balance_paise bigint not null default 0 check (wallet_balance_paise>=0),
  loyalty_points bigint not null default 0 check (loyalty_points>=0),
  is_active boolean not null default true,
  created_by uuid not null references auth.users(id) on delete restrict,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (restaurant_id,id)
);
create unique index if not exists billing_customers_restaurant_phone_uidx
  on public.billing_customers(restaurant_id,phone) where is_active;
create index if not exists billing_customers_name_idx
  on public.billing_customers(restaurant_id,lower(full_name));
create index if not exists restaurant_orders_customer_created_idx
  on public.restaurant_orders(restaurant_id,customer_id,created_at desc);

do $$
begin
 if not exists(select 1 from pg_constraint where conname='restaurant_orders_customer_fk' and conrelid='public.restaurant_orders'::regclass) then
  alter table public.restaurant_orders add constraint restaurant_orders_customer_fk
   foreign key(restaurant_id,customer_id) references public.billing_customers(restaurant_id,id) on delete restrict;
 end if;
end $$;

create table if not exists public.billing_customer_ledger (
 id uuid primary key default gen_random_uuid(),
 restaurant_id uuid not null,
 customer_id uuid not null,
 order_id uuid,
 entry_type text not null check(entry_type in ('charge','payment','advance','refund','adjustment','credit_note')),
 amount_paise bigint not null check(amount_paise<>0),
 reference text not null,
 description text not null default '',
 created_by uuid not null references auth.users(id) on delete restrict,
 created_at timestamptz not null default now(),
 foreign key(restaurant_id,customer_id) references public.billing_customers(restaurant_id,id) on delete restrict,
 foreign key(restaurant_id,order_id) references public.restaurant_orders(restaurant_id,id) on delete restrict,
 unique(restaurant_id,id)
);
create index if not exists billing_customer_ledger_customer_idx
 on public.billing_customer_ledger(restaurant_id,customer_id,created_at desc);

create table if not exists public.billing_customer_wallet_transactions (
 id uuid primary key default gen_random_uuid(),
 restaurant_id uuid not null,
 customer_id uuid not null,
 amount_paise bigint not null check(amount_paise<>0),
 transaction_type text not null check(transaction_type in ('top_up','payment','refund','adjustment')),
 reference text not null,
 created_by uuid not null references auth.users(id) on delete restrict,
 created_at timestamptz not null default now(),
 foreign key(restaurant_id,customer_id) references public.billing_customers(restaurant_id,id) on delete restrict
);

create table if not exists public.billing_loyalty_transactions (
 id uuid primary key default gen_random_uuid(),
 restaurant_id uuid not null,
 customer_id uuid not null,
 points bigint not null check(points<>0),
 transaction_type text not null check(transaction_type in ('earn','redeem','adjustment','expire')),
 reference text not null,
 created_by uuid not null references auth.users(id) on delete restrict,
 created_at timestamptz not null default now(),
 foreign key(restaurant_id,customer_id) references public.billing_customers(restaurant_id,id) on delete restrict
);

create table if not exists public.billing_saved_bills (
 id uuid primary key default gen_random_uuid(),
 restaurant_id uuid not null references public.restaurants(id) on delete restrict,
 created_by uuid not null references auth.users(id) on delete restrict,
 customer_id uuid,
 bill_name text not null default 'Held bill' check(char_length(bill_name) between 1 and 120),
 order_type text not null check(order_type in ('dine_in','delivery','takeaway')),
 table_id uuid,
 customer_name text not null default '',
 customer_phone text not null default '',
 notes text not null default '',
 items jsonb not null check(jsonb_typeof(items)='array' and jsonb_array_length(items)<=100),
 state text not null default 'held' check(state in ('draft','held')),
 created_at timestamptz not null default now(),
 updated_at timestamptz not null default now(),
 foreign key(restaurant_id,customer_id) references public.billing_customers(restaurant_id,id) on delete restrict,
 foreign key(restaurant_id,table_id) references public.dining_tables(restaurant_id,id) on delete set null
);
create index if not exists billing_saved_bills_restaurant_updated_idx
 on public.billing_saved_bills(restaurant_id,created_by,updated_at desc);

alter table public.billing_customers enable row level security;
alter table public.billing_customer_ledger enable row level security;
alter table public.billing_customer_wallet_transactions enable row level security;
alter table public.billing_loyalty_transactions enable row level security;
alter table public.billing_saved_bills enable row level security;

revoke all on public.billing_customers,public.billing_customer_ledger,
 public.billing_customer_wallet_transactions,public.billing_loyalty_transactions,
 public.billing_saved_bills from anon,public;
grant select,insert,update on public.billing_customers to authenticated;
grant select on public.billing_customer_ledger,public.billing_customer_wallet_transactions,
 public.billing_loyalty_transactions to authenticated;
grant select,insert,update,delete on public.billing_saved_bills to authenticated;

drop policy if exists billing_customers_read on public.billing_customers;
create policy billing_customers_read on public.billing_customers for select to authenticated
 using(public.has_restaurant_role(restaurant_id,array['owner','manager','cashier']));
drop policy if exists billing_customers_insert on public.billing_customers;
create policy billing_customers_insert on public.billing_customers for insert to authenticated
 with check(public.has_restaurant_role(restaurant_id,array['owner','manager','cashier']) and created_by=auth.uid());
drop policy if exists billing_customers_update on public.billing_customers;
create policy billing_customers_update on public.billing_customers for update to authenticated
 using(public.has_restaurant_role(restaurant_id,array['owner','manager','cashier']))
 with check(public.has_restaurant_role(restaurant_id,array['owner','manager','cashier']));
drop policy if exists billing_customer_ledger_read on public.billing_customer_ledger;
create policy billing_customer_ledger_read on public.billing_customer_ledger for select to authenticated
 using(public.has_restaurant_role(restaurant_id,array['owner','manager','cashier']));
drop policy if exists billing_customer_wallet_read on public.billing_customer_wallet_transactions;
create policy billing_customer_wallet_read on public.billing_customer_wallet_transactions for select to authenticated
 using(public.has_restaurant_role(restaurant_id,array['owner','manager','cashier']));
drop policy if exists billing_loyalty_read on public.billing_loyalty_transactions;
create policy billing_loyalty_read on public.billing_loyalty_transactions for select to authenticated
 using(public.has_restaurant_role(restaurant_id,array['owner','manager','cashier']));
drop policy if exists billing_saved_bills_all on public.billing_saved_bills;
create policy billing_saved_bills_all on public.billing_saved_bills for all to authenticated
 using(public.has_restaurant_role(restaurant_id,array['owner','manager','cashier']) and created_by=auth.uid())
 with check(public.has_restaurant_role(restaurant_id,array['owner','manager','cashier']) and created_by=auth.uid());

create or replace function public.save_billing_bill(
 p_restaurant_id uuid,p_id uuid,p_bill_name text,p_order_type text,p_table_id uuid,
 p_customer_id uuid,p_customer_name text,p_customer_phone text,p_notes text,p_items jsonb,p_state text
) returns uuid language plpgsql security definer set search_path='' as $$
declare v_id uuid:=coalesce(p_id,gen_random_uuid()); v_user uuid:=auth.uid(); v_item jsonb;
begin
 if v_user is null then raise exception 'Authentication required' using errcode='28000'; end if;
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_order_type not in ('dine_in','delivery','takeaway') or p_state not in ('draft','held') then raise exception 'Invalid bill type or state' using errcode='22023'; end if;
 if jsonb_typeof(p_items)<>'array' or jsonb_array_length(p_items)>100 then raise exception 'Invalid bill items' using errcode='22023'; end if;
 for v_item in select value from jsonb_array_elements(p_items) loop
  if coalesce(v_item->>'menu_item_id','') !~* '^[0-9a-f-]{36}$'
   or coalesce(v_item->>'quantity','') !~ '^[1-9][0-9]{0,2} using errcode='22023'; end if;
 end loop;
 if p_table_id is not null and not exists(select 1 from public.dining_tables where id=p_table_id and restaurant_id=p_restaurant_id) then raise exception 'Table not found' using errcode='P0002'; end if;
 if p_customer_id is not null and not exists(select 1 from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active) then raise exception 'Customer not found' using errcode='P0002'; end if;
 insert into public.billing_saved_bills(id,restaurant_id,created_by,customer_id,bill_name,order_type,table_id,customer_name,customer_phone,notes,items,state,updated_at)
 values(v_id,p_restaurant_id,v_user,p_customer_id,left(coalesce(nullif(trim(p_bill_name),''),'Held bill'),120),p_order_type,p_table_id,left(coalesce(p_customer_name,''),120),left(coalesce(p_customer_phone,''),20),left(coalesce(p_notes,''),1000),p_items,p_state,now())
 on conflict(id) do update set customer_id=excluded.customer_id,bill_name=excluded.bill_name,order_type=excluded.order_type,table_id=excluded.table_id,customer_name=excluded.customer_name,customer_phone=excluded.customer_phone,notes=excluded.notes,items=excluded.items,state=excluded.state,updated_at=now()
 where billing_saved_bills.restaurant_id=p_restaurant_id and billing_saved_bills.created_by=v_user;
 if not found then raise exception 'Saved bill not found or not owned by this cashier' using errcode='42501'; end if;
 return v_id;
end $$;
revoke all on function public.save_billing_bill(uuid,uuid,text,text,uuid,uuid,text,text,text,jsonb,text) from public,anon;
grant execute on function public.save_billing_bill(uuid,uuid,text,text,uuid,uuid,text,text,text,jsonb,text) to authenticated;

create or replace function public.transfer_billing_order(p_restaurant_id uuid,p_order_id uuid,p_target_table_id uuid,p_target_cashier_id uuid default null)
returns void language plpgsql security definer set search_path='' as $$
declare v_order public.restaurant_orders%rowtype;
begin
 if auth.uid() is null then raise exception 'Authentication required' using errcode='28000'; end if;
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then raise exception 'Manager approval required to transfer bills' using errcode='42501'; end if;
 select * into v_order from public.restaurant_orders where id=p_order_id and restaurant_id=p_restaurant_id for update;
 if not found or v_order.status in ('completed','cancelled','voided') then raise exception 'Only open orders can be transferred' using errcode='55000'; end if;
 if p_target_table_id is not null and not exists(select 1 from public.dining_tables where id=p_target_table_id and restaurant_id=p_restaurant_id and status in ('available','occupied')) then raise exception 'Target table is unavailable' using errcode='55000'; end if;
 if p_target_cashier_id is not null and not exists(select 1 from public.restaurant_memberships where restaurant_id=p_restaurant_id and user_id=p_target_cashier_id and status='active' and role in ('owner','manager','cashier')) then raise exception 'Target cashier is not an active billing user' using errcode='22023'; end if;
 update public.restaurant_orders set table_id=p_target_table_id,cashier_user_id=coalesce(p_target_cashier_id,cashier_user_id),updated_at=now()
 where id=p_order_id and restaurant_id=p_restaurant_id;
 if p_target_table_id is not null then update public.dining_tables set status='occupied',updated_at=now() where id=p_target_table_id and restaurant_id=p_restaurant_id; end if;
end $$;
revoke all on function public.transfer_billing_order(uuid,uuid,uuid,uuid) from public,anon;
grant execute on function public.transfer_billing_order(uuid,uuid,uuid,uuid) to authenticated;

create or replace function public.set_billing_order_customer(p_restaurant_id uuid,p_order_id uuid,p_customer_id uuid,p_customer_name text,p_customer_phone text)
returns void language plpgsql security definer set search_path='' as $$
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if not exists(select 1 from public.restaurant_orders where id=p_order_id and restaurant_id=p_restaurant_id and status not in ('completed','cancelled','voided')) then raise exception 'Only open orders can be changed' using errcode='55000'; end if;
 if p_customer_id is not null and not exists(select 1 from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active) then raise exception 'Customer not found' using errcode='P0002'; end if;
 update public.restaurant_orders set customer_id=p_customer_id,customer_name=left(coalesce(p_customer_name,''),120),customer_phone=left(coalesce(p_customer_phone,''),20),updated_at=now()
 where id=p_order_id and restaurant_id=p_restaurant_id;
end $$;
revoke all on function public.set_billing_order_customer(uuid,uuid,uuid,text,text) from public,anon;
grant execute on function public.set_billing_order_customer(uuid,uuid,uuid,text,text) to authenticated;


create or replace function public.update_billing_order_item(
 p_restaurant_id uuid,p_order_item_id uuid,p_quantity integer,p_special_instructions text,p_cancel boolean default false
) returns void language plpgsql security definer set search_path='' as $$
declare v_order_id uuid; v_status text;
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 select order_id,status into v_order_id,v_status from public.restaurant_order_items
 where id=p_order_item_id and restaurant_id=p_restaurant_id for update;
 if not found then raise exception 'Order item not found' using errcode='P0002'; end if;
 if not exists(select 1 from public.restaurant_orders where id=v_order_id and restaurant_id=p_restaurant_id and status not in ('completed','cancelled','voided')) then raise exception 'Only open orders can be edited' using errcode='55000'; end if;
 if p_cancel then
  update public.restaurant_order_items set status='cancelled',updated_at=now() where id=p_order_item_id and restaurant_id=p_restaurant_id;
 elsif p_quantity between 1 and 999 then
  update public.restaurant_order_items set quantity=p_quantity,special_instructions=left(coalesce(p_special_instructions,''),500),updated_at=now()
   where id=p_order_item_id and restaurant_id=p_restaurant_id;
 else raise exception 'Quantity must be between 1 and 999' using errcode='22023';
 end if;
 update public.restaurant_orders set subtotal_paise=(select coalesce(sum(quantity*unit_price_paise),0)::integer from public.restaurant_order_items where restaurant_id=p_restaurant_id and order_id=v_order_id and status<>'cancelled'),updated_at=now()
 where id=v_order_id and restaurant_id=p_restaurant_id;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,v_order_id,'new','Main');
end $$;
revoke all on function public.update_billing_order_item(uuid,uuid,integer,text,boolean) from public,anon;
grant execute on function public.update_billing_order_item(uuid,uuid,integer,text,boolean) to authenticated;

create or replace function public.cancel_billing_order(p_restaurant_id uuid,p_order_id uuid,p_reason text)
returns void language plpgsql security definer set search_path='' as $$
declare v_table uuid;
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 select table_id into v_table from public.restaurant_orders where id=p_order_id and restaurant_id=p_restaurant_id and status not in ('completed','cancelled','voided') for update;
 if not found then raise exception 'Order cannot be cancelled' using errcode='55000'; end if;
 update public.restaurant_order_items set status='cancelled',updated_at=now() where restaurant_id=p_restaurant_id and order_id=p_order_id and status<>'cancelled';
 update public.kitchen_tickets set status='cancelled',updated_at=now() where restaurant_id=p_restaurant_id and order_id=p_order_id;
 update public.restaurant_orders set status='cancelled',notes=concat_ws(E'\\n',nullif(notes,''),'Cancellation: '||left(coalesce(p_reason,'No reason supplied'),300)),updated_at=now()
 where id=p_order_id and restaurant_id=p_restaurant_id;
 if v_table is not null and not exists(select 1 from public.restaurant_orders where restaurant_id=p_restaurant_id and table_id=v_table and id<>p_order_id and status not in ('completed','cancelled','voided')) then
  update public.dining_tables set status='available',updated_at=now() where id=v_table and restaurant_id=p_restaurant_id;
 end if;
end $$;
revoke all on function public.cancel_billing_order(uuid,uuid,text) from public,anon;
grant execute on function public.cancel_billing_order(uuid,uuid,text) to authenticated;

create or replace function public.merge_billing_orders(p_restaurant_id uuid,p_target_order_id uuid,p_source_order_id uuid)
returns void language plpgsql security definer set search_path='' as $$
declare v_target public.restaurant_orders%rowtype; v_source public.restaurant_orders%rowtype;
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then raise exception 'Manager approval required to merge bills' using errcode='42501'; end if;
 if p_target_order_id=p_source_order_id then raise exception 'Choose two different bills' using errcode='22023'; end if;
 select * into v_target from public.restaurant_orders where id=p_target_order_id and restaurant_id=p_restaurant_id for update;
 select * into v_source from public.restaurant_orders where id=p_source_order_id and restaurant_id=p_restaurant_id for update;
 if v_target.id is null or v_source.id is null or v_target.status in ('completed','cancelled','voided') or v_source.status in ('completed','cancelled','voided') then raise exception 'Only open bills can be merged' using errcode='55000'; end if;
 update public.restaurant_order_items set order_id=p_target_order_id,updated_at=now() where restaurant_id=p_restaurant_id and order_id=p_source_order_id;
 update public.kitchen_tickets set status='cancelled',updated_at=now() where restaurant_id=p_restaurant_id and order_id=p_source_order_id;
 update public.restaurant_orders set status='cancelled',notes=concat_ws(E'\\n',nullif(notes,''),'Merged into order '||v_target.order_number),updated_at=now()
 where id=p_source_order_id and restaurant_id=p_restaurant_id;
 update public.restaurant_orders set subtotal_paise=(select coalesce(sum(quantity*unit_price_paise),0)::integer from public.restaurant_order_items where restaurant_id=p_restaurant_id and order_id=p_target_order_id and status<>'cancelled'),updated_at=now()
 where id=p_target_order_id and restaurant_id=p_restaurant_id;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,p_target_order_id,'new','Main');
end $$;
revoke all on function public.merge_billing_orders(uuid,uuid,uuid) from public,anon;
grant execute on function public.merge_billing_orders(uuid,uuid,uuid) to authenticated;

create or replace function public.reopen_billing_order(p_restaurant_id uuid,p_order_id uuid)
returns void language plpgsql security definer set search_path='' as $$
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then raise exception 'Only an owner or manager may reopen a bill' using errcode='42501'; end if;
 perform 1 from public.restaurant_orders where id=p_order_id and restaurant_id=p_restaurant_id and status='completed' for update;
 if not found then raise exception 'Only completed bills can be reopened' using errcode='55000'; end if;
 if exists(select 1 from public.payment_transactions where restaurant_id=p_restaurant_id and order_id=p_order_id and status in ('paid','partially_refunded')) then
  raise exception 'This bill has recorded payments. Process a controlled refund or adjustment before reopening.' using errcode='55000';
 end if;
 update public.restaurant_orders set status='submitted',updated_at=now() where id=p_order_id and restaurant_id=p_restaurant_id;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,p_order_id,'new','Main');
end $$;
revoke all on function public.reopen_billing_order(uuid,uuid) from public,anon;
grant execute on function public.reopen_billing_order(uuid,uuid) to authenticated;

create or replace function public.split_billing_order(p_restaurant_id uuid,p_source_order_id uuid,p_item_quantities jsonb)
returns uuid language plpgsql security definer set search_path='' as $$
declare v_source public.restaurant_orders%rowtype; v_new uuid; v_line record; v_item public.restaurant_order_items%rowtype; v_quantity integer; v_sub bigint:=0;
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then raise exception 'Manager approval required to split bills' using errcode='42501'; end if;
 if jsonb_typeof(p_item_quantities)<>'array' or jsonb_array_length(p_item_quantities)=0 then raise exception 'Select items to move to the new bill' using errcode='22023'; end if;
 select * into v_source from public.restaurant_orders where id=p_source_order_id and restaurant_id=p_restaurant_id for update;
 if not found or v_source.status in ('completed','cancelled','voided') then raise exception 'Only open bills can be split' using errcode='55000'; end if;
 insert into public.restaurant_orders(restaurant_id,table_id,source,status,guest_count,customer_name,customer_id,customer_phone,notes,subtotal_paise,discount_paise,tax_paise,total_paise,tax_mode,tax_rate,created_by,assigned_to,order_type)
 values(v_source.restaurant_id,v_source.table_id,v_source.source,'submitted',v_source.guest_count,v_source.customer_name,v_source.customer_id,v_source.customer_phone,'Split from order '||v_source.order_number,0,0,0,0,'none',0,auth.uid(),v_source.assigned_to,v_source.order_type)
 returning id into v_new;
 for v_line in select value from jsonb_array_elements(p_item_quantities) loop
  if coalesce(v_line.value->>'item_id','') !~* '^[0-9a-f-]{36}
 or coalesce(v_line.value->>'quantity','') !~ '^[1-9][0-9]{0,2}$' then
 then raise exception 'Invalid split item' using errcode='22023'; end if;
  v_quantity:=(v_line.value->>'quantity')::integer;
  select * into v_item from public.restaurant_order_items where id=(v_line.value->>'item_id')::uuid and restaurant_id=p_restaurant_id and order_id=p_source_order_id and status<>'cancelled' for update;
  if not found or v_quantity>v_item.quantity then raise exception 'Split quantity exceeds the remaining item quantity' using errcode='22023'; end if;
  insert into public.restaurant_order_items(restaurant_id,order_id,menu_item_id,item_name,quantity,unit_price_paise,options,special_instructions,status)
  values(p_restaurant_id,v_new,v_item.menu_item_id,v_item.item_name,v_quantity,v_item.unit_price_paise,v_item.options,v_item.special_instructions,'pending');
  if v_quantity=v_item.quantity then update public.restaurant_order_items set status='cancelled',updated_at=now() where id=v_item.id and restaurant_id=p_restaurant_id;
  else update public.restaurant_order_items set quantity=quantity-v_quantity,updated_at=now() where id=v_item.id and restaurant_id=p_restaurant_id; end if;
 end loop;
 select coalesce(sum(quantity*unit_price_paise),0)::bigint into v_sub from public.restaurant_order_items where restaurant_id=p_restaurant_id and order_id=v_new and status<>'cancelled';
 if v_sub=0 then raise exception 'No billable items were split' using errcode='22023'; end if;
 update public.restaurant_orders set subtotal_paise=v_sub::integer,total_paise=v_sub::integer where id=v_new and restaurant_id=p_restaurant_id;
 update public.restaurant_orders set subtotal_paise=(select coalesce(sum(quantity*unit_price_paise),0)::integer from public.restaurant_order_items where restaurant_id=p_restaurant_id and order_id=p_source_order_id and status<>'cancelled'),updated_at=now()
 where id=p_source_order_id and restaurant_id=p_restaurant_id;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,v_new,'new','Main');
 return v_new;
end $$;
revoke all on function public.split_billing_order(uuid,uuid,jsonb) from public,anon;
grant execute on function public.split_billing_order(uuid,uuid,jsonb) to authenticated;


create table if not exists public.billing_order_idempotency (
 restaurant_id uuid not null references public.restaurants(id) on delete restrict,
 idempotency_key text not null check(char_length(idempotency_key) between 8 and 160),
 order_id uuid not null,
 operation text not null check(operation in ('create','add_items')),
 created_at timestamptz not null default now(),
 primary key(restaurant_id,idempotency_key),
 foreign key(restaurant_id,order_id) references public.restaurant_orders(restaurant_id,id) on delete restrict
);
alter table public.billing_order_idempotency enable row level security;
revoke all on public.billing_order_idempotency from public,anon,authenticated;

create unique index if not exists restaurant_orders_billing_reference_uidx
 on public.restaurant_orders(restaurant_id,billing_reference) where billing_reference is not null;

create or replace function public.create_billing_order(
 p_restaurant_id uuid,p_order_type text,p_table_id uuid,p_customer_id uuid,
 p_customer_name text,p_customer_phone text,p_notes text,p_items jsonb,p_idempotency_key text
) returns uuid language plpgsql security definer set search_path='' as $$
declare v_user uuid:=auth.uid();v_order uuid;v_item jsonb;v_menu public.menu_items%rowtype;v_qty integer;v_sub bigint:=0;v_source text;
begin
 if v_user is null then raise exception 'Authentication required' using errcode='28000'; end if;
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_order_type not in ('dine_in','delivery','takeaway','counter') then raise exception 'Invalid order type' using errcode='22023'; end if;
 if p_idempotency_key is null or char_length(p_idempotency_key) not between 8 and 160 then raise exception 'A valid order reference is required' using errcode='22023'; end if;
 select order_id into v_order from public.billing_order_idempotency where restaurant_id=p_restaurant_id and idempotency_key=p_idempotency_key;
 if v_order is not null then return v_order; end if;
 if p_order_type='dine_in' then
  if p_table_id is null or not exists(select 1 from public.dining_tables where id=p_table_id and restaurant_id=p_restaurant_id and status='available') then raise exception 'Select an available table for dine-in' using errcode='55000'; end if;
 elsif p_table_id is not null then raise exception 'Only dine-in orders can use a table' using errcode='22023'; end if;
 if p_customer_id is not null and not exists(select 1 from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active) then raise exception 'Customer not found' using errcode='P0002'; end if;
 if jsonb_typeof(p_items)<>'array' or jsonb_array_length(p_items) not between 1 and 100 then raise exception 'Add one or more valid items' using errcode='22023'; end if;
 for v_item in select value from jsonb_array_elements(p_items) loop
  if coalesce(v_item->>'menu_item_id','') !~* '^[0-9a-f-]{36} using errcode='22023'; end if;
  v_qty:=(v_item->>'quantity')::integer;
  select * into v_menu from public.menu_items where id=(v_item->>'menu_item_id')::uuid and restaurant_id=p_restaurant_id and is_available=true;
  if not found then raise exception 'A selected menu item is unavailable' using errcode='55000'; end if;
  v_sub:=v_sub+v_menu.price_paise::bigint*v_qty;
  if v_sub>100000000 then raise exception 'Order total exceeds the allowed limit' using errcode='22003'; end if;
 end loop;
 v_source:=case p_order_type when 'delivery' then 'delivery' when 'takeaway' then 'takeaway' when 'counter' then 'counter' else 'billing' end;
 insert into public.restaurant_orders(restaurant_id,created_by,cashier_user_id,table_id,order_type,source,status,guest_count,customer_id,customer_name,customer_phone,notes,subtotal_paise,discount_paise,tax_paise,total_paise,tax_mode,tax_rate,billing_reference,submitted_at)
 values(p_restaurant_id,v_user,v_user,p_table_id,p_order_type,v_source,'submitted',1,p_customer_id,left(coalesce(p_customer_name,''),120),left(coalesce(p_customer_phone,''),20),left(coalesce(p_notes,''),1000),v_sub::integer,0,0,v_sub::integer,'none',0,p_idempotency_key,now())
 returning id into v_order;
 for v_item in select value from jsonb_array_elements(p_items) loop
  v_qty:=(v_item->>'quantity')::integer;
  select * into v_menu from public.menu_items where id=(v_item->>'menu_item_id')::uuid and restaurant_id=p_restaurant_id and is_available=true;
  insert into public.restaurant_order_items(restaurant_id,order_id,menu_item_id,item_name,quantity,unit_price_paise,options,special_instructions)
  values(p_restaurant_id,v_order,v_menu.id,v_menu.name,v_qty,v_menu.price_paise,'[]'::jsonb,left(coalesce(v_item->>'special_instructions',''),500));
 end loop;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,v_order,'new','Main');
 if p_table_id is not null then update public.dining_tables set status='occupied',updated_at=now() where id=p_table_id and restaurant_id=p_restaurant_id; end if;
 insert into public.billing_order_idempotency(restaurant_id,idempotency_key,order_id,operation) values(p_restaurant_id,p_idempotency_key,v_order,'create');
 return v_order;
exception when unique_violation then
 select order_id into v_order from public.billing_order_idempotency where restaurant_id=p_restaurant_id and idempotency_key=p_idempotency_key;
 if v_order is not null then return v_order; end if;
 raise;
end $$;
revoke all on function public.create_billing_order(uuid,text,uuid,uuid,text,text,text,jsonb,text) from public,anon;
grant execute on function public.create_billing_order(uuid,text,uuid,uuid,text,text,text,jsonb,text) to authenticated;

create or replace function public.add_items_to_billing_order(
 p_restaurant_id uuid,p_order_id uuid,p_items jsonb,p_idempotency_key text
) returns void language plpgsql security definer set search_path='' as $$
declare v_order public.restaurant_orders%rowtype;v_item jsonb;v_menu public.menu_items%rowtype;v_qty integer;
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_idempotency_key is null or char_length(p_idempotency_key) not between 8 and 160 then raise exception 'A valid update reference is required' using errcode='22023'; end if;
 select * into v_order from public.restaurant_orders where id=p_order_id and restaurant_id=p_restaurant_id for update;
 if not found or v_order.status in ('completed','cancelled','voided') then raise exception 'Only open bills can be edited' using errcode='55000'; end if;
 if exists(select 1 from public.billing_order_idempotency where restaurant_id=p_restaurant_id and idempotency_key=p_idempotency_key) then return; end if;
 if jsonb_typeof(p_items)<>'array' or jsonb_array_length(p_items) not between 1 and 100 then raise exception 'Add one or more items' using errcode='22023'; end if;
 for v_item in select value from jsonb_array_elements(p_items) loop
  if coalesce(v_item->>'menu_item_id','') !~* '^[0-9a-f-]{36} using errcode='22023'; end if;
  v_qty:=(v_item->>'quantity')::integer;
  select * into v_menu from public.menu_items where id=(v_item->>'menu_item_id')::uuid and restaurant_id=p_restaurant_id and is_available=true;
  if not found then raise exception 'A selected menu item is unavailable' using errcode='55000'; end if;
  insert into public.restaurant_order_items(restaurant_id,order_id,menu_item_id,item_name,quantity,unit_price_paise,options,special_instructions)
  values(p_restaurant_id,p_order_id,v_menu.id,v_menu.name,v_qty,v_menu.price_paise,'[]'::jsonb,left(coalesce(v_item->>'special_instructions',''),500));
 end loop;
 update public.restaurant_orders set subtotal_paise=(select coalesce(sum(quantity*unit_price_paise),0)::integer from public.restaurant_order_items where restaurant_id=p_restaurant_id and order_id=p_order_id and status<>'cancelled'),updated_at=now()
 where id=p_order_id and restaurant_id=p_restaurant_id;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,p_order_id,'new','Main');
end $$;
revoke all on function public.add_items_to_billing_order(uuid,uuid,jsonb,text) from public,anon;
grant execute on function public.add_items_to_billing_order(uuid,uuid,jsonb,text) to authenticated;

create or replace function public.record_billing_customer_credit(
 p_restaurant_id uuid,p_customer_id uuid,p_amount_paise bigint,p_entry_type text,p_reference text,p_description text default ''
) returns jsonb language plpgsql security definer set search_path='' as $$
declare v_customer public.billing_customers%rowtype;v_outstanding bigint;v_user uuid:=auth.uid();v_entry uuid;
begin
 if v_user is null or not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_amount_paise is null or p_amount_paise<=0 or p_entry_type not in ('charge','payment','advance','refund','adjustment') then raise exception 'Invalid customer ledger entry' using errcode='22023'; end if;
 select * into v_customer from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active for update;
 if not found then raise exception 'Customer not found' using errcode='P0002'; end if;
 select coalesce(sum(amount_paise),0) into v_outstanding from public.billing_customer_ledger where restaurant_id=p_restaurant_id and customer_id=p_customer_id;
 if p_entry_type='charge' and v_outstanding+p_amount_paise>v_customer.credit_limit_paise then raise exception 'Customer credit limit would be exceeded' using errcode='22023'; end if;
 insert into public.billing_customer_ledger(restaurant_id,customer_id,entry_type,amount_paise,reference,description,created_by)
 values(p_restaurant_id,p_customer_id,p_entry_type,case when p_entry_type in ('charge') then p_amount_paise else -p_amount_paise end,left(coalesce(p_reference,''),160),left(coalesce(p_description,''),500),v_user) returning id into v_entry;
 select coalesce(sum(amount_paise),0) into v_outstanding from public.billing_customer_ledger where restaurant_id=p_restaurant_id and customer_id=p_customer_id;
 return jsonb_build_object('entry_id',v_entry,'outstanding_paise',v_outstanding,'credit_limit_paise',v_customer.credit_limit_paise,'available_credit_paise',greatest(0,v_customer.credit_limit_paise-v_outstanding));
end $$;
revoke all on function public.record_billing_customer_credit(uuid,uuid,bigint,text,text,text) from public,anon;
grant execute on function public.record_billing_customer_credit(uuid,uuid,bigint,text,text,text) to authenticated;

create or replace function public.adjust_billing_customer_wallet(
 p_restaurant_id uuid,p_customer_id uuid,p_amount_paise bigint,p_type text,p_reference text
) returns bigint language plpgsql security definer set search_path='' as $$
declare v_customer public.billing_customers%rowtype;v_new bigint;v_user uuid:=auth.uid();
begin
 if v_user is null or not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_amount_paise is null or p_amount_paise<=0 or p_type not in ('top_up','payment','refund','adjustment') then raise exception 'Invalid wallet transaction' using errcode='22023'; end if;
 select * into v_customer from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active for update;
 if not found then raise exception 'Customer not found' using errcode='P0002'; end if;
 v_new:=v_customer.wallet_balance_paise+case when p_type in ('top_up','refund') then p_amount_paise else -p_amount_paise end;
 if v_new<0 then raise exception 'Insufficient wallet balance' using errcode='22023'; end if;
 update public.billing_customers set wallet_balance_paise=v_new,updated_at=now() where id=p_customer_id and restaurant_id=p_restaurant_id;
 insert into public.billing_customer_wallet_transactions(restaurant_id,customer_id,amount_paise,transaction_type,reference,created_by)
 values(p_restaurant_id,p_customer_id,case when p_type in ('top_up','refund') then p_amount_paise else -p_amount_paise end,p_type,left(coalesce(p_reference,''),160),v_user);
 return v_new;
end $$;
revoke all on function public.adjust_billing_customer_wallet(uuid,uuid,bigint,text,text) from public,anon;
grant execute on function public.adjust_billing_customer_wallet(uuid,uuid,bigint,text,text) to authenticated;

create or replace function public.adjust_billing_customer_loyalty(
 p_restaurant_id uuid,p_customer_id uuid,p_points bigint,p_type text,p_reference text
) returns bigint language plpgsql security definer set search_path='' as $$
declare v_customer public.billing_customers%rowtype;v_new bigint;v_user uuid:=auth.uid();
begin
 if v_user is null or not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_points is null or p_points<=0 or p_type not in ('earn','redeem','adjustment','expire') then raise exception 'Invalid loyalty transaction' using errcode='22023'; end if;
 select * into v_customer from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active for update;
 if not found then raise exception 'Customer not found' using errcode='P0002'; end if;
 v_new:=v_customer.loyalty_points+case when p_type='earn' then p_points else -p_points end;
 if v_new<0 then raise exception 'Insufficient loyalty points' using errcode='22023'; end if;
 update public.billing_customers set loyalty_points=v_new,updated_at=now() where id=p_customer_id and restaurant_id=p_restaurant_id;
 insert into public.billing_loyalty_transactions(restaurant_id,customer_id,points,transaction_type,reference,created_by)
 values(p_restaurant_id,p_customer_id,case when p_type='earn' then p_points else -p_points end,p_type,left(coalesce(p_reference,''),160),v_user);
 return v_new;
end $$;
revoke all on function public.adjust_billing_customer_loyalty(uuid,uuid,bigint,text,text) from public,anon;
grant execute on function public.adjust_billing_customer_loyalty(uuid,uuid,bigint,text,text) to authenticated;

commit;
notify pgrst

   or coalesce(v_item->>'price_paise','') !~ '^[0-9]{1,9} using errcode='22023'; end if;
 end loop;
 if p_table_id is not null and not exists(select 1 from public.dining_tables where id=p_table_id and restaurant_id=p_restaurant_id) then raise exception 'Table not found' using errcode='P0002'; end if;
 if p_customer_id is not null and not exists(select 1 from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active) then raise exception 'Customer not found' using errcode='P0002'; end if;
 insert into public.billing_saved_bills(id,restaurant_id,created_by,customer_id,bill_name,order_type,table_id,customer_name,customer_phone,notes,items,state,updated_at)
 values(v_id,p_restaurant_id,v_user,p_customer_id,left(coalesce(nullif(trim(p_bill_name),''),'Held bill'),120),p_order_type,p_table_id,left(coalesce(p_customer_name,''),120),left(coalesce(p_customer_phone,''),20),left(coalesce(p_notes,''),1000),p_items,p_state,now())
 on conflict(id) do update set customer_id=excluded.customer_id,bill_name=excluded.bill_name,order_type=excluded.order_type,table_id=excluded.table_id,customer_name=excluded.customer_name,customer_phone=excluded.customer_phone,notes=excluded.notes,items=excluded.items,state=excluded.state,updated_at=now()
 where billing_saved_bills.restaurant_id=p_restaurant_id and billing_saved_bills.created_by=v_user;
 if not found then raise exception 'Saved bill not found or not owned by this cashier' using errcode='42501'; end if;
 return v_id;
end $$;
revoke all on function public.save_billing_bill(uuid,uuid,text,text,uuid,uuid,text,text,text,jsonb,text) from public,anon;
grant execute on function public.save_billing_bill(uuid,uuid,text,text,uuid,uuid,text,text,text,jsonb,text) to authenticated;

create or replace function public.transfer_billing_order(p_restaurant_id uuid,p_order_id uuid,p_target_table_id uuid,p_target_cashier_id uuid default null)
returns void language plpgsql security definer set search_path='' as $$
declare v_order public.restaurant_orders%rowtype;
begin
 if auth.uid() is null then raise exception 'Authentication required' using errcode='28000'; end if;
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then raise exception 'Manager approval required to transfer bills' using errcode='42501'; end if;
 select * into v_order from public.restaurant_orders where id=p_order_id and restaurant_id=p_restaurant_id for update;
 if not found or v_order.status in ('completed','cancelled','voided') then raise exception 'Only open orders can be transferred' using errcode='55000'; end if;
 if p_target_table_id is not null and not exists(select 1 from public.dining_tables where id=p_target_table_id and restaurant_id=p_restaurant_id and status in ('available','occupied')) then raise exception 'Target table is unavailable' using errcode='55000'; end if;
 if p_target_cashier_id is not null and not exists(select 1 from public.restaurant_memberships where restaurant_id=p_restaurant_id and user_id=p_target_cashier_id and status='active' and role in ('owner','manager','cashier')) then raise exception 'Target cashier is not an active billing user' using errcode='22023'; end if;
 update public.restaurant_orders set table_id=p_target_table_id,cashier_user_id=coalesce(p_target_cashier_id,cashier_user_id),updated_at=now()
 where id=p_order_id and restaurant_id=p_restaurant_id;
 if p_target_table_id is not null then update public.dining_tables set status='occupied',updated_at=now() where id=p_target_table_id and restaurant_id=p_restaurant_id; end if;
end $$;
revoke all on function public.transfer_billing_order(uuid,uuid,uuid,uuid) from public,anon;
grant execute on function public.transfer_billing_order(uuid,uuid,uuid,uuid) to authenticated;

create or replace function public.set_billing_order_customer(p_restaurant_id uuid,p_order_id uuid,p_customer_id uuid,p_customer_name text,p_customer_phone text)
returns void language plpgsql security definer set search_path='' as $$
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if not exists(select 1 from public.restaurant_orders where id=p_order_id and restaurant_id=p_restaurant_id and status not in ('completed','cancelled','voided')) then raise exception 'Only open orders can be changed' using errcode='55000'; end if;
 if p_customer_id is not null and not exists(select 1 from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active) then raise exception 'Customer not found' using errcode='P0002'; end if;
 update public.restaurant_orders set customer_id=p_customer_id,customer_name=left(coalesce(p_customer_name,''),120),customer_phone=left(coalesce(p_customer_phone,''),20),updated_at=now()
 where id=p_order_id and restaurant_id=p_restaurant_id;
end $$;
revoke all on function public.set_billing_order_customer(uuid,uuid,uuid,text,text) from public,anon;
grant execute on function public.set_billing_order_customer(uuid,uuid,uuid,text,text) to authenticated;


create or replace function public.update_billing_order_item(
 p_restaurant_id uuid,p_order_item_id uuid,p_quantity integer,p_special_instructions text,p_cancel boolean default false
) returns void language plpgsql security definer set search_path='' as $$
declare v_order_id uuid; v_status text;
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 select order_id,status into v_order_id,v_status from public.restaurant_order_items
 where id=p_order_item_id and restaurant_id=p_restaurant_id for update;
 if not found then raise exception 'Order item not found' using errcode='P0002'; end if;
 if not exists(select 1 from public.restaurant_orders where id=v_order_id and restaurant_id=p_restaurant_id and status not in ('completed','cancelled','voided')) then raise exception 'Only open orders can be edited' using errcode='55000'; end if;
 if p_cancel then
  update public.restaurant_order_items set status='cancelled',updated_at=now() where id=p_order_item_id and restaurant_id=p_restaurant_id;
 elsif p_quantity between 1 and 999 then
  update public.restaurant_order_items set quantity=p_quantity,special_instructions=left(coalesce(p_special_instructions,''),500),updated_at=now()
   where id=p_order_item_id and restaurant_id=p_restaurant_id;
 else raise exception 'Quantity must be between 1 and 999' using errcode='22023';
 end if;
 update public.restaurant_orders set subtotal_paise=(select coalesce(sum(quantity*unit_price_paise),0)::integer from public.restaurant_order_items where restaurant_id=p_restaurant_id and order_id=v_order_id and status<>'cancelled'),updated_at=now()
 where id=v_order_id and restaurant_id=p_restaurant_id;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,v_order_id,'new','Main');
end $$;
revoke all on function public.update_billing_order_item(uuid,uuid,integer,text,boolean) from public,anon;
grant execute on function public.update_billing_order_item(uuid,uuid,integer,text,boolean) to authenticated;

create or replace function public.cancel_billing_order(p_restaurant_id uuid,p_order_id uuid,p_reason text)
returns void language plpgsql security definer set search_path='' as $$
declare v_table uuid;
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 select table_id into v_table from public.restaurant_orders where id=p_order_id and restaurant_id=p_restaurant_id and status not in ('completed','cancelled','voided') for update;
 if not found then raise exception 'Order cannot be cancelled' using errcode='55000'; end if;
 update public.restaurant_order_items set status='cancelled',updated_at=now() where restaurant_id=p_restaurant_id and order_id=p_order_id and status<>'cancelled';
 update public.kitchen_tickets set status='cancelled',updated_at=now() where restaurant_id=p_restaurant_id and order_id=p_order_id;
 update public.restaurant_orders set status='cancelled',notes=concat_ws(E'\\n',nullif(notes,''),'Cancellation: '||left(coalesce(p_reason,'No reason supplied'),300)),updated_at=now()
 where id=p_order_id and restaurant_id=p_restaurant_id;
 if v_table is not null and not exists(select 1 from public.restaurant_orders where restaurant_id=p_restaurant_id and table_id=v_table and id<>p_order_id and status not in ('completed','cancelled','voided')) then
  update public.dining_tables set status='available',updated_at=now() where id=v_table and restaurant_id=p_restaurant_id;
 end if;
end $$;
revoke all on function public.cancel_billing_order(uuid,uuid,text) from public,anon;
grant execute on function public.cancel_billing_order(uuid,uuid,text) to authenticated;

create or replace function public.merge_billing_orders(p_restaurant_id uuid,p_target_order_id uuid,p_source_order_id uuid)
returns void language plpgsql security definer set search_path='' as $$
declare v_target public.restaurant_orders%rowtype; v_source public.restaurant_orders%rowtype;
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then raise exception 'Manager approval required to merge bills' using errcode='42501'; end if;
 if p_target_order_id=p_source_order_id then raise exception 'Choose two different bills' using errcode='22023'; end if;
 select * into v_target from public.restaurant_orders where id=p_target_order_id and restaurant_id=p_restaurant_id for update;
 select * into v_source from public.restaurant_orders where id=p_source_order_id and restaurant_id=p_restaurant_id for update;
 if v_target.id is null or v_source.id is null or v_target.status in ('completed','cancelled','voided') or v_source.status in ('completed','cancelled','voided') then raise exception 'Only open bills can be merged' using errcode='55000'; end if;
 update public.restaurant_order_items set order_id=p_target_order_id,updated_at=now() where restaurant_id=p_restaurant_id and order_id=p_source_order_id;
 update public.kitchen_tickets set status='cancelled',updated_at=now() where restaurant_id=p_restaurant_id and order_id=p_source_order_id;
 update public.restaurant_orders set status='cancelled',notes=concat_ws(E'\\n',nullif(notes,''),'Merged into order '||v_target.order_number),updated_at=now()
 where id=p_source_order_id and restaurant_id=p_restaurant_id;
 update public.restaurant_orders set subtotal_paise=(select coalesce(sum(quantity*unit_price_paise),0)::integer from public.restaurant_order_items where restaurant_id=p_restaurant_id and order_id=p_target_order_id and status<>'cancelled'),updated_at=now()
 where id=p_target_order_id and restaurant_id=p_restaurant_id;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,p_target_order_id,'new','Main');
end $$;
revoke all on function public.merge_billing_orders(uuid,uuid,uuid) from public,anon;
grant execute on function public.merge_billing_orders(uuid,uuid,uuid) to authenticated;

create or replace function public.reopen_billing_order(p_restaurant_id uuid,p_order_id uuid)
returns void language plpgsql security definer set search_path='' as $$
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then raise exception 'Only an owner or manager may reopen a bill' using errcode='42501'; end if;
 perform 1 from public.restaurant_orders where id=p_order_id and restaurant_id=p_restaurant_id and status='completed' for update;
 if not found then raise exception 'Only completed bills can be reopened' using errcode='55000'; end if;
 if exists(select 1 from public.payment_transactions where restaurant_id=p_restaurant_id and order_id=p_order_id and status in ('paid','partially_refunded')) then
  raise exception 'This bill has recorded payments. Process a controlled refund or adjustment before reopening.' using errcode='55000';
 end if;
 update public.restaurant_orders set status='submitted',updated_at=now() where id=p_order_id and restaurant_id=p_restaurant_id;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,p_order_id,'new','Main');
end $$;
revoke all on function public.reopen_billing_order(uuid,uuid) from public,anon;
grant execute on function public.reopen_billing_order(uuid,uuid) to authenticated;

create or replace function public.split_billing_order(p_restaurant_id uuid,p_source_order_id uuid,p_item_quantities jsonb)
returns uuid language plpgsql security definer set search_path='' as $$
declare v_source public.restaurant_orders%rowtype; v_new uuid; v_line record; v_item public.restaurant_order_items%rowtype; v_quantity integer; v_sub bigint:=0;
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then raise exception 'Manager approval required to split bills' using errcode='42501'; end if;
 if jsonb_typeof(p_item_quantities)<>'array' or jsonb_array_length(p_item_quantities)=0 then raise exception 'Select items to move to the new bill' using errcode='22023'; end if;
 select * into v_source from public.restaurant_orders where id=p_source_order_id and restaurant_id=p_restaurant_id for update;
 if not found or v_source.status in ('completed','cancelled','voided') then raise exception 'Only open bills can be split' using errcode='55000'; end if;
 insert into public.restaurant_orders(restaurant_id,table_id,source,status,guest_count,customer_name,customer_id,customer_phone,notes,subtotal_paise,discount_paise,tax_paise,total_paise,tax_mode,tax_rate,created_by,assigned_to,order_type)
 values(v_source.restaurant_id,v_source.table_id,v_source.source,'submitted',v_source.guest_count,v_source.customer_name,v_source.customer_id,v_source.customer_phone,'Split from order '||v_source.order_number,0,0,0,0,'none',0,auth.uid(),v_source.assigned_to,v_source.order_type)
 returning id into v_new;
 for v_line in select value from jsonb_array_elements(p_item_quantities) loop
  if coalesce(v_line.value->>'item_id','') !~* '^[0-9a-f-]{36}
 or coalesce(v_line.value->>'quantity','') !~ '^[1-9][0-9]{0,2}$' then
 then raise exception 'Invalid split item' using errcode='22023'; end if;
  v_quantity:=(v_line.value->>'quantity')::integer;
  select * into v_item from public.restaurant_order_items where id=(v_line.value->>'item_id')::uuid and restaurant_id=p_restaurant_id and order_id=p_source_order_id and status<>'cancelled' for update;
  if not found or v_quantity>v_item.quantity then raise exception 'Split quantity exceeds the remaining item quantity' using errcode='22023'; end if;
  insert into public.restaurant_order_items(restaurant_id,order_id,menu_item_id,item_name,quantity,unit_price_paise,options,special_instructions,status)
  values(p_restaurant_id,v_new,v_item.menu_item_id,v_item.item_name,v_quantity,v_item.unit_price_paise,v_item.options,v_item.special_instructions,'pending');
  if v_quantity=v_item.quantity then update public.restaurant_order_items set status='cancelled',updated_at=now() where id=v_item.id and restaurant_id=p_restaurant_id;
  else update public.restaurant_order_items set quantity=quantity-v_quantity,updated_at=now() where id=v_item.id and restaurant_id=p_restaurant_id; end if;
 end loop;
 select coalesce(sum(quantity*unit_price_paise),0)::bigint into v_sub from public.restaurant_order_items where restaurant_id=p_restaurant_id and order_id=v_new and status<>'cancelled';
 if v_sub=0 then raise exception 'No billable items were split' using errcode='22023'; end if;
 update public.restaurant_orders set subtotal_paise=v_sub::integer,total_paise=v_sub::integer where id=v_new and restaurant_id=p_restaurant_id;
 update public.restaurant_orders set subtotal_paise=(select coalesce(sum(quantity*unit_price_paise),0)::integer from public.restaurant_order_items where restaurant_id=p_restaurant_id and order_id=p_source_order_id and status<>'cancelled'),updated_at=now()
 where id=p_source_order_id and restaurant_id=p_restaurant_id;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,v_new,'new','Main');
 return v_new;
end $$;
revoke all on function public.split_billing_order(uuid,uuid,jsonb) from public,anon;
grant execute on function public.split_billing_order(uuid,uuid,jsonb) to authenticated;


create table if not exists public.billing_order_idempotency (
 restaurant_id uuid not null references public.restaurants(id) on delete restrict,
 idempotency_key text not null check(char_length(idempotency_key) between 8 and 160),
 order_id uuid not null,
 operation text not null check(operation in ('create','add_items')),
 created_at timestamptz not null default now(),
 primary key(restaurant_id,idempotency_key),
 foreign key(restaurant_id,order_id) references public.restaurant_orders(restaurant_id,id) on delete restrict
);
alter table public.billing_order_idempotency enable row level security;
revoke all on public.billing_order_idempotency from public,anon,authenticated;

create unique index if not exists restaurant_orders_billing_reference_uidx
 on public.restaurant_orders(restaurant_id,billing_reference) where billing_reference is not null;

create or replace function public.create_billing_order(
 p_restaurant_id uuid,p_order_type text,p_table_id uuid,p_customer_id uuid,
 p_customer_name text,p_customer_phone text,p_notes text,p_items jsonb,p_idempotency_key text
) returns uuid language plpgsql security definer set search_path='' as $$
declare v_user uuid:=auth.uid();v_order uuid;v_item jsonb;v_menu public.menu_items%rowtype;v_qty integer;v_sub bigint:=0;v_source text;
begin
 if v_user is null then raise exception 'Authentication required' using errcode='28000'; end if;
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_order_type not in ('dine_in','delivery','takeaway','counter') then raise exception 'Invalid order type' using errcode='22023'; end if;
 if p_idempotency_key is null or char_length(p_idempotency_key) not between 8 and 160 then raise exception 'A valid order reference is required' using errcode='22023'; end if;
 select order_id into v_order from public.billing_order_idempotency where restaurant_id=p_restaurant_id and idempotency_key=p_idempotency_key;
 if v_order is not null then return v_order; end if;
 if p_order_type='dine_in' then
  if p_table_id is null or not exists(select 1 from public.dining_tables where id=p_table_id and restaurant_id=p_restaurant_id and status='available') then raise exception 'Select an available table for dine-in' using errcode='55000'; end if;
 elsif p_table_id is not null then raise exception 'Only dine-in orders can use a table' using errcode='22023'; end if;
 if p_customer_id is not null and not exists(select 1 from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active) then raise exception 'Customer not found' using errcode='P0002'; end if;
 if jsonb_typeof(p_items)<>'array' or jsonb_array_length(p_items) not between 1 and 100 then raise exception 'Add one or more valid items' using errcode='22023'; end if;
 for v_item in select value from jsonb_array_elements(p_items) loop
  if coalesce(v_item->>'menu_item_id','') !~* '^[0-9a-f-]{36}
 or coalesce(v_item->>'quantity','') !~ '^[1-9][0-9]{0,2}$' then
 then raise exception 'Invalid order item or quantity' using errcode='22023'; end if;
  v_qty:=(v_item->>'quantity')::integer;
  select * into v_menu from public.menu_items where id=(v_item->>'menu_item_id')::uuid and restaurant_id=p_restaurant_id and is_available=true;
  if not found then raise exception 'A selected menu item is unavailable' using errcode='55000'; end if;
  v_sub:=v_sub+v_menu.price_paise::bigint*v_qty;
  if v_sub>100000000 then raise exception 'Order total exceeds the allowed limit' using errcode='22003'; end if;
 end loop;
 v_source:=case p_order_type when 'delivery' then 'delivery' when 'takeaway' then 'takeaway' when 'counter' then 'counter' else 'billing' end;
 insert into public.restaurant_orders(restaurant_id,created_by,cashier_user_id,table_id,order_type,source,status,guest_count,customer_id,customer_name,customer_phone,notes,subtotal_paise,discount_paise,tax_paise,total_paise,tax_mode,tax_rate,billing_reference,submitted_at)
 values(p_restaurant_id,v_user,v_user,p_table_id,p_order_type,v_source,'submitted',1,p_customer_id,left(coalesce(p_customer_name,''),120),left(coalesce(p_customer_phone,''),20),left(coalesce(p_notes,''),1000),v_sub::integer,0,0,v_sub::integer,'none',0,p_idempotency_key,now())
 returning id into v_order;
 for v_item in select value from jsonb_array_elements(p_items) loop
  v_qty:=(v_item->>'quantity')::integer;
  select * into v_menu from public.menu_items where id=(v_item->>'menu_item_id')::uuid and restaurant_id=p_restaurant_id and is_available=true;
  insert into public.restaurant_order_items(restaurant_id,order_id,menu_item_id,item_name,quantity,unit_price_paise,options,special_instructions)
  values(p_restaurant_id,v_order,v_menu.id,v_menu.name,v_qty,v_menu.price_paise,'[]'::jsonb,left(coalesce(v_item->>'special_instructions',''),500));
 end loop;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,v_order,'new','Main');
 if p_table_id is not null then update public.dining_tables set status='occupied',updated_at=now() where id=p_table_id and restaurant_id=p_restaurant_id; end if;
 insert into public.billing_order_idempotency(restaurant_id,idempotency_key,order_id,operation) values(p_restaurant_id,p_idempotency_key,v_order,'create');
 return v_order;
exception when unique_violation then
 select order_id into v_order from public.billing_order_idempotency where restaurant_id=p_restaurant_id and idempotency_key=p_idempotency_key;
 if v_order is not null then return v_order; end if;
 raise;
end $$;
revoke all on function public.create_billing_order(uuid,text,uuid,uuid,text,text,text,jsonb,text) from public,anon;
grant execute on function public.create_billing_order(uuid,text,uuid,uuid,text,text,text,jsonb,text) to authenticated;

create or replace function public.add_items_to_billing_order(
 p_restaurant_id uuid,p_order_id uuid,p_items jsonb,p_idempotency_key text
) returns void language plpgsql security definer set search_path='' as $$
declare v_order public.restaurant_orders%rowtype;v_item jsonb;v_menu public.menu_items%rowtype;v_qty integer;
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_idempotency_key is null or char_length(p_idempotency_key) not between 8 and 160 then raise exception 'A valid update reference is required' using errcode='22023'; end if;
 select * into v_order from public.restaurant_orders where id=p_order_id and restaurant_id=p_restaurant_id for update;
 if not found or v_order.status in ('completed','cancelled','voided') then raise exception 'Only open bills can be edited' using errcode='55000'; end if;
 if exists(select 1 from public.billing_order_idempotency where restaurant_id=p_restaurant_id and idempotency_key=p_idempotency_key) then return; end if;
 if jsonb_typeof(p_items)<>'array' or jsonb_array_length(p_items) not between 1 and 100 then raise exception 'Add one or more items' using errcode='22023'; end if;
 for v_item in select value from jsonb_array_elements(p_items) loop
  if coalesce(v_item->>'menu_item_id','') !~* '^[0-9a-f-]{36}
 or coalesce(v_item->>'quantity','') !~ '^[1-9][0-9]{0,2}$' then
 then raise exception 'Invalid order item' using errcode='22023'; end if;
  v_qty:=(v_item->>'quantity')::integer;
  select * into v_menu from public.menu_items where id=(v_item->>'menu_item_id')::uuid and restaurant_id=p_restaurant_id and is_available=true;
  if not found then raise exception 'A selected menu item is unavailable' using errcode='55000'; end if;
  insert into public.restaurant_order_items(restaurant_id,order_id,menu_item_id,item_name,quantity,unit_price_paise,options,special_instructions)
  values(p_restaurant_id,p_order_id,v_menu.id,v_menu.name,v_qty,v_menu.price_paise,'[]'::jsonb,left(coalesce(v_item->>'special_instructions',''),500));
 end loop;
 update public.restaurant_orders set subtotal_paise=(select coalesce(sum(quantity*unit_price_paise),0)::integer from public.restaurant_order_items where restaurant_id=p_restaurant_id and order_id=p_order_id and status<>'cancelled'),updated_at=now()
 where id=p_order_id and restaurant_id=p_restaurant_id;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,p_order_id,'new','Main');
end $$;
revoke all on function public.add_items_to_billing_order(uuid,uuid,jsonb,text) from public,anon;
grant execute on function public.add_items_to_billing_order(uuid,uuid,jsonb,text) to authenticated;

create or replace function public.record_billing_customer_credit(
 p_restaurant_id uuid,p_customer_id uuid,p_amount_paise bigint,p_entry_type text,p_reference text,p_description text default ''
) returns jsonb language plpgsql security definer set search_path='' as $$
declare v_customer public.billing_customers%rowtype;v_outstanding bigint;v_user uuid:=auth.uid();v_entry uuid;
begin
 if v_user is null or not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_amount_paise is null or p_amount_paise<=0 or p_entry_type not in ('charge','payment','advance','refund','adjustment') then raise exception 'Invalid customer ledger entry' using errcode='22023'; end if;
 select * into v_customer from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active for update;
 if not found then raise exception 'Customer not found' using errcode='P0002'; end if;
 select coalesce(sum(amount_paise),0) into v_outstanding from public.billing_customer_ledger where restaurant_id=p_restaurant_id and customer_id=p_customer_id;
 if p_entry_type='charge' and v_outstanding+p_amount_paise>v_customer.credit_limit_paise then raise exception 'Customer credit limit would be exceeded' using errcode='22023'; end if;
 insert into public.billing_customer_ledger(restaurant_id,customer_id,entry_type,amount_paise,reference,description,created_by)
 values(p_restaurant_id,p_customer_id,p_entry_type,case when p_entry_type in ('charge') then p_amount_paise else -p_amount_paise end,left(coalesce(p_reference,''),160),left(coalesce(p_description,''),500),v_user) returning id into v_entry;
 select coalesce(sum(amount_paise),0) into v_outstanding from public.billing_customer_ledger where restaurant_id=p_restaurant_id and customer_id=p_customer_id;
 return jsonb_build_object('entry_id',v_entry,'outstanding_paise',v_outstanding,'credit_limit_paise',v_customer.credit_limit_paise,'available_credit_paise',greatest(0,v_customer.credit_limit_paise-v_outstanding));
end $$;
revoke all on function public.record_billing_customer_credit(uuid,uuid,bigint,text,text,text) from public,anon;
grant execute on function public.record_billing_customer_credit(uuid,uuid,bigint,text,text,text) to authenticated;

create or replace function public.adjust_billing_customer_wallet(
 p_restaurant_id uuid,p_customer_id uuid,p_amount_paise bigint,p_type text,p_reference text
) returns bigint language plpgsql security definer set search_path='' as $$
declare v_customer public.billing_customers%rowtype;v_new bigint;v_user uuid:=auth.uid();
begin
 if v_user is null or not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_amount_paise is null or p_amount_paise<=0 or p_type not in ('top_up','payment','refund','adjustment') then raise exception 'Invalid wallet transaction' using errcode='22023'; end if;
 select * into v_customer from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active for update;
 if not found then raise exception 'Customer not found' using errcode='P0002'; end if;
 v_new:=v_customer.wallet_balance_paise+case when p_type in ('top_up','refund') then p_amount_paise else -p_amount_paise end;
 if v_new<0 then raise exception 'Insufficient wallet balance' using errcode='22023'; end if;
 update public.billing_customers set wallet_balance_paise=v_new,updated_at=now() where id=p_customer_id and restaurant_id=p_restaurant_id;
 insert into public.billing_customer_wallet_transactions(restaurant_id,customer_id,amount_paise,transaction_type,reference,created_by)
 values(p_restaurant_id,p_customer_id,case when p_type in ('top_up','refund') then p_amount_paise else -p_amount_paise end,p_type,left(coalesce(p_reference,''),160),v_user);
 return v_new;
end $$;
revoke all on function public.adjust_billing_customer_wallet(uuid,uuid,bigint,text,text) from public,anon;
grant execute on function public.adjust_billing_customer_wallet(uuid,uuid,bigint,text,text) to authenticated;

create or replace function public.adjust_billing_customer_loyalty(
 p_restaurant_id uuid,p_customer_id uuid,p_points bigint,p_type text,p_reference text
) returns bigint language plpgsql security definer set search_path='' as $$
declare v_customer public.billing_customers%rowtype;v_new bigint;v_user uuid:=auth.uid();
begin
 if v_user is null or not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_points is null or p_points<=0 or p_type not in ('earn','redeem','adjustment','expire') then raise exception 'Invalid loyalty transaction' using errcode='22023'; end if;
 select * into v_customer from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active for update;
 if not found then raise exception 'Customer not found' using errcode='P0002'; end if;
 v_new:=v_customer.loyalty_points+case when p_type='earn' then p_points else -p_points end;
 if v_new<0 then raise exception 'Insufficient loyalty points' using errcode='22023'; end if;
 update public.billing_customers set loyalty_points=v_new,updated_at=now() where id=p_customer_id and restaurant_id=p_restaurant_id;
 insert into public.billing_loyalty_transactions(restaurant_id,customer_id,points,transaction_type,reference,created_by)
 values(p_restaurant_id,p_customer_id,case when p_type='earn' then p_points else -p_points end,p_type,left(coalesce(p_reference,''),160),v_user);
 return v_new;
end $$;
revoke all on function public.adjust_billing_customer_loyalty(uuid,uuid,bigint,text,text) from public,anon;
grant execute on function public.adjust_billing_customer_loyalty(uuid,uuid,bigint,text,text) to authenticated;

commit;
notify pgrst
 then raise exception 'Invalid saved bill line' using errcode='22023'; end if;
 end loop;
 if p_table_id is not null and not exists(select 1 from public.dining_tables where id=p_table_id and restaurant_id=p_restaurant_id) then raise exception 'Table not found' using errcode='P0002'; end if;
 if p_customer_id is not null and not exists(select 1 from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active) then raise exception 'Customer not found' using errcode='P0002'; end if;
 insert into public.billing_saved_bills(id,restaurant_id,created_by,customer_id,bill_name,order_type,table_id,customer_name,customer_phone,notes,items,state,updated_at)
 values(v_id,p_restaurant_id,v_user,p_customer_id,left(coalesce(nullif(trim(p_bill_name),''),'Held bill'),120),p_order_type,p_table_id,left(coalesce(p_customer_name,''),120),left(coalesce(p_customer_phone,''),20),left(coalesce(p_notes,''),1000),p_items,p_state,now())
 on conflict(id) do update set customer_id=excluded.customer_id,bill_name=excluded.bill_name,order_type=excluded.order_type,table_id=excluded.table_id,customer_name=excluded.customer_name,customer_phone=excluded.customer_phone,notes=excluded.notes,items=excluded.items,state=excluded.state,updated_at=now()
 where billing_saved_bills.restaurant_id=p_restaurant_id and billing_saved_bills.created_by=v_user;
 if not found then raise exception 'Saved bill not found or not owned by this cashier' using errcode='42501'; end if;
 return v_id;
end $$;
revoke all on function public.save_billing_bill(uuid,uuid,text,text,uuid,uuid,text,text,text,jsonb,text) from public,anon;
grant execute on function public.save_billing_bill(uuid,uuid,text,text,uuid,uuid,text,text,text,jsonb,text) to authenticated;

create or replace function public.transfer_billing_order(p_restaurant_id uuid,p_order_id uuid,p_target_table_id uuid,p_target_cashier_id uuid default null)
returns void language plpgsql security definer set search_path='' as $$
declare v_order public.restaurant_orders%rowtype;
begin
 if auth.uid() is null then raise exception 'Authentication required' using errcode='28000'; end if;
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then raise exception 'Manager approval required to transfer bills' using errcode='42501'; end if;
 select * into v_order from public.restaurant_orders where id=p_order_id and restaurant_id=p_restaurant_id for update;
 if not found or v_order.status in ('completed','cancelled','voided') then raise exception 'Only open orders can be transferred' using errcode='55000'; end if;
 if p_target_table_id is not null and not exists(select 1 from public.dining_tables where id=p_target_table_id and restaurant_id=p_restaurant_id and status in ('available','occupied')) then raise exception 'Target table is unavailable' using errcode='55000'; end if;
 if p_target_cashier_id is not null and not exists(select 1 from public.restaurant_memberships where restaurant_id=p_restaurant_id and user_id=p_target_cashier_id and status='active' and role in ('owner','manager','cashier')) then raise exception 'Target cashier is not an active billing user' using errcode='22023'; end if;
 update public.restaurant_orders set table_id=p_target_table_id,cashier_user_id=coalesce(p_target_cashier_id,cashier_user_id),updated_at=now()
 where id=p_order_id and restaurant_id=p_restaurant_id;
 if p_target_table_id is not null then update public.dining_tables set status='occupied',updated_at=now() where id=p_target_table_id and restaurant_id=p_restaurant_id; end if;
end $$;
revoke all on function public.transfer_billing_order(uuid,uuid,uuid,uuid) from public,anon;
grant execute on function public.transfer_billing_order(uuid,uuid,uuid,uuid) to authenticated;

create or replace function public.set_billing_order_customer(p_restaurant_id uuid,p_order_id uuid,p_customer_id uuid,p_customer_name text,p_customer_phone text)
returns void language plpgsql security definer set search_path='' as $$
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if not exists(select 1 from public.restaurant_orders where id=p_order_id and restaurant_id=p_restaurant_id and status not in ('completed','cancelled','voided')) then raise exception 'Only open orders can be changed' using errcode='55000'; end if;
 if p_customer_id is not null and not exists(select 1 from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active) then raise exception 'Customer not found' using errcode='P0002'; end if;
 update public.restaurant_orders set customer_id=p_customer_id,customer_name=left(coalesce(p_customer_name,''),120),customer_phone=left(coalesce(p_customer_phone,''),20),updated_at=now()
 where id=p_order_id and restaurant_id=p_restaurant_id;
end $$;
revoke all on function public.set_billing_order_customer(uuid,uuid,uuid,text,text) from public,anon;
grant execute on function public.set_billing_order_customer(uuid,uuid,uuid,text,text) to authenticated;


create or replace function public.update_billing_order_item(
 p_restaurant_id uuid,p_order_item_id uuid,p_quantity integer,p_special_instructions text,p_cancel boolean default false
) returns void language plpgsql security definer set search_path='' as $$
declare v_order_id uuid; v_status text;
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 select order_id,status into v_order_id,v_status from public.restaurant_order_items
 where id=p_order_item_id and restaurant_id=p_restaurant_id for update;
 if not found then raise exception 'Order item not found' using errcode='P0002'; end if;
 if not exists(select 1 from public.restaurant_orders where id=v_order_id and restaurant_id=p_restaurant_id and status not in ('completed','cancelled','voided')) then raise exception 'Only open orders can be edited' using errcode='55000'; end if;
 if p_cancel then
  update public.restaurant_order_items set status='cancelled',updated_at=now() where id=p_order_item_id and restaurant_id=p_restaurant_id;
 elsif p_quantity between 1 and 999 then
  update public.restaurant_order_items set quantity=p_quantity,special_instructions=left(coalesce(p_special_instructions,''),500),updated_at=now()
   where id=p_order_item_id and restaurant_id=p_restaurant_id;
 else raise exception 'Quantity must be between 1 and 999' using errcode='22023';
 end if;
 update public.restaurant_orders set subtotal_paise=(select coalesce(sum(quantity*unit_price_paise),0)::integer from public.restaurant_order_items where restaurant_id=p_restaurant_id and order_id=v_order_id and status<>'cancelled'),updated_at=now()
 where id=v_order_id and restaurant_id=p_restaurant_id;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,v_order_id,'new','Main');
end $$;
revoke all on function public.update_billing_order_item(uuid,uuid,integer,text,boolean) from public,anon;
grant execute on function public.update_billing_order_item(uuid,uuid,integer,text,boolean) to authenticated;

create or replace function public.cancel_billing_order(p_restaurant_id uuid,p_order_id uuid,p_reason text)
returns void language plpgsql security definer set search_path='' as $$
declare v_table uuid;
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 select table_id into v_table from public.restaurant_orders where id=p_order_id and restaurant_id=p_restaurant_id and status not in ('completed','cancelled','voided') for update;
 if not found then raise exception 'Order cannot be cancelled' using errcode='55000'; end if;
 update public.restaurant_order_items set status='cancelled',updated_at=now() where restaurant_id=p_restaurant_id and order_id=p_order_id and status<>'cancelled';
 update public.kitchen_tickets set status='cancelled',updated_at=now() where restaurant_id=p_restaurant_id and order_id=p_order_id;
 update public.restaurant_orders set status='cancelled',notes=concat_ws(E'\\n',nullif(notes,''),'Cancellation: '||left(coalesce(p_reason,'No reason supplied'),300)),updated_at=now()
 where id=p_order_id and restaurant_id=p_restaurant_id;
 if v_table is not null and not exists(select 1 from public.restaurant_orders where restaurant_id=p_restaurant_id and table_id=v_table and id<>p_order_id and status not in ('completed','cancelled','voided')) then
  update public.dining_tables set status='available',updated_at=now() where id=v_table and restaurant_id=p_restaurant_id;
 end if;
end $$;
revoke all on function public.cancel_billing_order(uuid,uuid,text) from public,anon;
grant execute on function public.cancel_billing_order(uuid,uuid,text) to authenticated;

create or replace function public.merge_billing_orders(p_restaurant_id uuid,p_target_order_id uuid,p_source_order_id uuid)
returns void language plpgsql security definer set search_path='' as $$
declare v_target public.restaurant_orders%rowtype; v_source public.restaurant_orders%rowtype;
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then raise exception 'Manager approval required to merge bills' using errcode='42501'; end if;
 if p_target_order_id=p_source_order_id then raise exception 'Choose two different bills' using errcode='22023'; end if;
 select * into v_target from public.restaurant_orders where id=p_target_order_id and restaurant_id=p_restaurant_id for update;
 select * into v_source from public.restaurant_orders where id=p_source_order_id and restaurant_id=p_restaurant_id for update;
 if v_target.id is null or v_source.id is null or v_target.status in ('completed','cancelled','voided') or v_source.status in ('completed','cancelled','voided') then raise exception 'Only open bills can be merged' using errcode='55000'; end if;
 update public.restaurant_order_items set order_id=p_target_order_id,updated_at=now() where restaurant_id=p_restaurant_id and order_id=p_source_order_id;
 update public.kitchen_tickets set status='cancelled',updated_at=now() where restaurant_id=p_restaurant_id and order_id=p_source_order_id;
 update public.restaurant_orders set status='cancelled',notes=concat_ws(E'\\n',nullif(notes,''),'Merged into order '||v_target.order_number),updated_at=now()
 where id=p_source_order_id and restaurant_id=p_restaurant_id;
 update public.restaurant_orders set subtotal_paise=(select coalesce(sum(quantity*unit_price_paise),0)::integer from public.restaurant_order_items where restaurant_id=p_restaurant_id and order_id=p_target_order_id and status<>'cancelled'),updated_at=now()
 where id=p_target_order_id and restaurant_id=p_restaurant_id;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,p_target_order_id,'new','Main');
end $$;
revoke all on function public.merge_billing_orders(uuid,uuid,uuid) from public,anon;
grant execute on function public.merge_billing_orders(uuid,uuid,uuid) to authenticated;

create or replace function public.reopen_billing_order(p_restaurant_id uuid,p_order_id uuid)
returns void language plpgsql security definer set search_path='' as $$
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then raise exception 'Only an owner or manager may reopen a bill' using errcode='42501'; end if;
 perform 1 from public.restaurant_orders where id=p_order_id and restaurant_id=p_restaurant_id and status='completed' for update;
 if not found then raise exception 'Only completed bills can be reopened' using errcode='55000'; end if;
 if exists(select 1 from public.payment_transactions where restaurant_id=p_restaurant_id and order_id=p_order_id and status in ('paid','partially_refunded')) then
  raise exception 'This bill has recorded payments. Process a controlled refund or adjustment before reopening.' using errcode='55000';
 end if;
 update public.restaurant_orders set status='submitted',updated_at=now() where id=p_order_id and restaurant_id=p_restaurant_id;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,p_order_id,'new','Main');
end $$;
revoke all on function public.reopen_billing_order(uuid,uuid) from public,anon;
grant execute on function public.reopen_billing_order(uuid,uuid) to authenticated;

create or replace function public.split_billing_order(p_restaurant_id uuid,p_source_order_id uuid,p_item_quantities jsonb)
returns uuid language plpgsql security definer set search_path='' as $$
declare v_source public.restaurant_orders%rowtype; v_new uuid; v_line record; v_item public.restaurant_order_items%rowtype; v_quantity integer; v_sub bigint:=0;
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then raise exception 'Manager approval required to split bills' using errcode='42501'; end if;
 if jsonb_typeof(p_item_quantities)<>'array' or jsonb_array_length(p_item_quantities)=0 then raise exception 'Select items to move to the new bill' using errcode='22023'; end if;
 select * into v_source from public.restaurant_orders where id=p_source_order_id and restaurant_id=p_restaurant_id for update;
 if not found or v_source.status in ('completed','cancelled','voided') then raise exception 'Only open bills can be split' using errcode='55000'; end if;
 insert into public.restaurant_orders(restaurant_id,table_id,source,status,guest_count,customer_name,customer_id,customer_phone,notes,subtotal_paise,discount_paise,tax_paise,total_paise,tax_mode,tax_rate,created_by,assigned_to,order_type)
 values(v_source.restaurant_id,v_source.table_id,v_source.source,'submitted',v_source.guest_count,v_source.customer_name,v_source.customer_id,v_source.customer_phone,'Split from order '||v_source.order_number,0,0,0,0,'none',0,auth.uid(),v_source.assigned_to,v_source.order_type)
 returning id into v_new;
 for v_line in select value from jsonb_array_elements(p_item_quantities) loop
  if coalesce(v_line.value->>'item_id','') !~* '^[0-9a-f-]{36}
 or coalesce(v_line.value->>'quantity','') !~ '^[1-9][0-9]{0,2}$' then
 then raise exception 'Invalid split item' using errcode='22023'; end if;
  v_quantity:=(v_line.value->>'quantity')::integer;
  select * into v_item from public.restaurant_order_items where id=(v_line.value->>'item_id')::uuid and restaurant_id=p_restaurant_id and order_id=p_source_order_id and status<>'cancelled' for update;
  if not found or v_quantity>v_item.quantity then raise exception 'Split quantity exceeds the remaining item quantity' using errcode='22023'; end if;
  insert into public.restaurant_order_items(restaurant_id,order_id,menu_item_id,item_name,quantity,unit_price_paise,options,special_instructions,status)
  values(p_restaurant_id,v_new,v_item.menu_item_id,v_item.item_name,v_quantity,v_item.unit_price_paise,v_item.options,v_item.special_instructions,'pending');
  if v_quantity=v_item.quantity then update public.restaurant_order_items set status='cancelled',updated_at=now() where id=v_item.id and restaurant_id=p_restaurant_id;
  else update public.restaurant_order_items set quantity=quantity-v_quantity,updated_at=now() where id=v_item.id and restaurant_id=p_restaurant_id; end if;
 end loop;
 select coalesce(sum(quantity*unit_price_paise),0)::bigint into v_sub from public.restaurant_order_items where restaurant_id=p_restaurant_id and order_id=v_new and status<>'cancelled';
 if v_sub=0 then raise exception 'No billable items were split' using errcode='22023'; end if;
 update public.restaurant_orders set subtotal_paise=v_sub::integer,total_paise=v_sub::integer where id=v_new and restaurant_id=p_restaurant_id;
 update public.restaurant_orders set subtotal_paise=(select coalesce(sum(quantity*unit_price_paise),0)::integer from public.restaurant_order_items where restaurant_id=p_restaurant_id and order_id=p_source_order_id and status<>'cancelled'),updated_at=now()
 where id=p_source_order_id and restaurant_id=p_restaurant_id;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,v_new,'new','Main');
 return v_new;
end $$;
revoke all on function public.split_billing_order(uuid,uuid,jsonb) from public,anon;
grant execute on function public.split_billing_order(uuid,uuid,jsonb) to authenticated;


create table if not exists public.billing_order_idempotency (
 restaurant_id uuid not null references public.restaurants(id) on delete restrict,
 idempotency_key text not null check(char_length(idempotency_key) between 8 and 160),
 order_id uuid not null,
 operation text not null check(operation in ('create','add_items')),
 created_at timestamptz not null default now(),
 primary key(restaurant_id,idempotency_key),
 foreign key(restaurant_id,order_id) references public.restaurant_orders(restaurant_id,id) on delete restrict
);
alter table public.billing_order_idempotency enable row level security;
revoke all on public.billing_order_idempotency from public,anon,authenticated;

create unique index if not exists restaurant_orders_billing_reference_uidx
 on public.restaurant_orders(restaurant_id,billing_reference) where billing_reference is not null;

create or replace function public.create_billing_order(
 p_restaurant_id uuid,p_order_type text,p_table_id uuid,p_customer_id uuid,
 p_customer_name text,p_customer_phone text,p_notes text,p_items jsonb,p_idempotency_key text
) returns uuid language plpgsql security definer set search_path='' as $$
declare v_user uuid:=auth.uid();v_order uuid;v_item jsonb;v_menu public.menu_items%rowtype;v_qty integer;v_sub bigint:=0;v_source text;
begin
 if v_user is null then raise exception 'Authentication required' using errcode='28000'; end if;
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_order_type not in ('dine_in','delivery','takeaway','counter') then raise exception 'Invalid order type' using errcode='22023'; end if;
 if p_idempotency_key is null or char_length(p_idempotency_key) not between 8 and 160 then raise exception 'A valid order reference is required' using errcode='22023'; end if;
 select order_id into v_order from public.billing_order_idempotency where restaurant_id=p_restaurant_id and idempotency_key=p_idempotency_key;
 if v_order is not null then return v_order; end if;
 if p_order_type='dine_in' then
  if p_table_id is null or not exists(select 1 from public.dining_tables where id=p_table_id and restaurant_id=p_restaurant_id and status='available') then raise exception 'Select an available table for dine-in' using errcode='55000'; end if;
 elsif p_table_id is not null then raise exception 'Only dine-in orders can use a table' using errcode='22023'; end if;
 if p_customer_id is not null and not exists(select 1 from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active) then raise exception 'Customer not found' using errcode='P0002'; end if;
 if jsonb_typeof(p_items)<>'array' or jsonb_array_length(p_items) not between 1 and 100 then raise exception 'Add one or more valid items' using errcode='22023'; end if;
 for v_item in select value from jsonb_array_elements(p_items) loop
  if coalesce(v_item->>'menu_item_id','') !~* '^[0-9a-f-]{36}
 or coalesce(v_item->>'quantity','') !~ '^[1-9][0-9]{0,2}$' then
 then raise exception 'Invalid order item or quantity' using errcode='22023'; end if;
  v_qty:=(v_item->>'quantity')::integer;
  select * into v_menu from public.menu_items where id=(v_item->>'menu_item_id')::uuid and restaurant_id=p_restaurant_id and is_available=true;
  if not found then raise exception 'A selected menu item is unavailable' using errcode='55000'; end if;
  v_sub:=v_sub+v_menu.price_paise::bigint*v_qty;
  if v_sub>100000000 then raise exception 'Order total exceeds the allowed limit' using errcode='22003'; end if;
 end loop;
 v_source:=case p_order_type when 'delivery' then 'delivery' when 'takeaway' then 'takeaway' when 'counter' then 'counter' else 'billing' end;
 insert into public.restaurant_orders(restaurant_id,created_by,cashier_user_id,table_id,order_type,source,status,guest_count,customer_id,customer_name,customer_phone,notes,subtotal_paise,discount_paise,tax_paise,total_paise,tax_mode,tax_rate,billing_reference,submitted_at)
 values(p_restaurant_id,v_user,v_user,p_table_id,p_order_type,v_source,'submitted',1,p_customer_id,left(coalesce(p_customer_name,''),120),left(coalesce(p_customer_phone,''),20),left(coalesce(p_notes,''),1000),v_sub::integer,0,0,v_sub::integer,'none',0,p_idempotency_key,now())
 returning id into v_order;
 for v_item in select value from jsonb_array_elements(p_items) loop
  v_qty:=(v_item->>'quantity')::integer;
  select * into v_menu from public.menu_items where id=(v_item->>'menu_item_id')::uuid and restaurant_id=p_restaurant_id and is_available=true;
  insert into public.restaurant_order_items(restaurant_id,order_id,menu_item_id,item_name,quantity,unit_price_paise,options,special_instructions)
  values(p_restaurant_id,v_order,v_menu.id,v_menu.name,v_qty,v_menu.price_paise,'[]'::jsonb,left(coalesce(v_item->>'special_instructions',''),500));
 end loop;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,v_order,'new','Main');
 if p_table_id is not null then update public.dining_tables set status='occupied',updated_at=now() where id=p_table_id and restaurant_id=p_restaurant_id; end if;
 insert into public.billing_order_idempotency(restaurant_id,idempotency_key,order_id,operation) values(p_restaurant_id,p_idempotency_key,v_order,'create');
 return v_order;
exception when unique_violation then
 select order_id into v_order from public.billing_order_idempotency where restaurant_id=p_restaurant_id and idempotency_key=p_idempotency_key;
 if v_order is not null then return v_order; end if;
 raise;
end $$;
revoke all on function public.create_billing_order(uuid,text,uuid,uuid,text,text,text,jsonb,text) from public,anon;
grant execute on function public.create_billing_order(uuid,text,uuid,uuid,text,text,text,jsonb,text) to authenticated;

create or replace function public.add_items_to_billing_order(
 p_restaurant_id uuid,p_order_id uuid,p_items jsonb,p_idempotency_key text
) returns void language plpgsql security definer set search_path='' as $$
declare v_order public.restaurant_orders%rowtype;v_item jsonb;v_menu public.menu_items%rowtype;v_qty integer;
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_idempotency_key is null or char_length(p_idempotency_key) not between 8 and 160 then raise exception 'A valid update reference is required' using errcode='22023'; end if;
 select * into v_order from public.restaurant_orders where id=p_order_id and restaurant_id=p_restaurant_id for update;
 if not found or v_order.status in ('completed','cancelled','voided') then raise exception 'Only open bills can be edited' using errcode='55000'; end if;
 if exists(select 1 from public.billing_order_idempotency where restaurant_id=p_restaurant_id and idempotency_key=p_idempotency_key) then return; end if;
 if jsonb_typeof(p_items)<>'array' or jsonb_array_length(p_items) not between 1 and 100 then raise exception 'Add one or more items' using errcode='22023'; end if;
 for v_item in select value from jsonb_array_elements(p_items) loop
  if coalesce(v_item->>'menu_item_id','') !~* '^[0-9a-f-]{36}
 or coalesce(v_item->>'quantity','') !~ '^[1-9][0-9]{0,2}$' then
 then raise exception 'Invalid order item' using errcode='22023'; end if;
  v_qty:=(v_item->>'quantity')::integer;
  select * into v_menu from public.menu_items where id=(v_item->>'menu_item_id')::uuid and restaurant_id=p_restaurant_id and is_available=true;
  if not found then raise exception 'A selected menu item is unavailable' using errcode='55000'; end if;
  insert into public.restaurant_order_items(restaurant_id,order_id,menu_item_id,item_name,quantity,unit_price_paise,options,special_instructions)
  values(p_restaurant_id,p_order_id,v_menu.id,v_menu.name,v_qty,v_menu.price_paise,'[]'::jsonb,left(coalesce(v_item->>'special_instructions',''),500));
 end loop;
 update public.restaurant_orders set subtotal_paise=(select coalesce(sum(quantity*unit_price_paise),0)::integer from public.restaurant_order_items where restaurant_id=p_restaurant_id and order_id=p_order_id and status<>'cancelled'),updated_at=now()
 where id=p_order_id and restaurant_id=p_restaurant_id;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,p_order_id,'new','Main');
end $$;
revoke all on function public.add_items_to_billing_order(uuid,uuid,jsonb,text) from public,anon;
grant execute on function public.add_items_to_billing_order(uuid,uuid,jsonb,text) to authenticated;

create or replace function public.record_billing_customer_credit(
 p_restaurant_id uuid,p_customer_id uuid,p_amount_paise bigint,p_entry_type text,p_reference text,p_description text default ''
) returns jsonb language plpgsql security definer set search_path='' as $$
declare v_customer public.billing_customers%rowtype;v_outstanding bigint;v_user uuid:=auth.uid();v_entry uuid;
begin
 if v_user is null or not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_amount_paise is null or p_amount_paise<=0 or p_entry_type not in ('charge','payment','advance','refund','adjustment') then raise exception 'Invalid customer ledger entry' using errcode='22023'; end if;
 select * into v_customer from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active for update;
 if not found then raise exception 'Customer not found' using errcode='P0002'; end if;
 select coalesce(sum(amount_paise),0) into v_outstanding from public.billing_customer_ledger where restaurant_id=p_restaurant_id and customer_id=p_customer_id;
 if p_entry_type='charge' and v_outstanding+p_amount_paise>v_customer.credit_limit_paise then raise exception 'Customer credit limit would be exceeded' using errcode='22023'; end if;
 insert into public.billing_customer_ledger(restaurant_id,customer_id,entry_type,amount_paise,reference,description,created_by)
 values(p_restaurant_id,p_customer_id,p_entry_type,case when p_entry_type in ('charge') then p_amount_paise else -p_amount_paise end,left(coalesce(p_reference,''),160),left(coalesce(p_description,''),500),v_user) returning id into v_entry;
 select coalesce(sum(amount_paise),0) into v_outstanding from public.billing_customer_ledger where restaurant_id=p_restaurant_id and customer_id=p_customer_id;
 return jsonb_build_object('entry_id',v_entry,'outstanding_paise',v_outstanding,'credit_limit_paise',v_customer.credit_limit_paise,'available_credit_paise',greatest(0,v_customer.credit_limit_paise-v_outstanding));
end $$;
revoke all on function public.record_billing_customer_credit(uuid,uuid,bigint,text,text,text) from public,anon;
grant execute on function public.record_billing_customer_credit(uuid,uuid,bigint,text,text,text) to authenticated;

create or replace function public.adjust_billing_customer_wallet(
 p_restaurant_id uuid,p_customer_id uuid,p_amount_paise bigint,p_type text,p_reference text
) returns bigint language plpgsql security definer set search_path='' as $$
declare v_customer public.billing_customers%rowtype;v_new bigint;v_user uuid:=auth.uid();
begin
 if v_user is null or not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_amount_paise is null or p_amount_paise<=0 or p_type not in ('top_up','payment','refund','adjustment') then raise exception 'Invalid wallet transaction' using errcode='22023'; end if;
 select * into v_customer from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active for update;
 if not found then raise exception 'Customer not found' using errcode='P0002'; end if;
 v_new:=v_customer.wallet_balance_paise+case when p_type in ('top_up','refund') then p_amount_paise else -p_amount_paise end;
 if v_new<0 then raise exception 'Insufficient wallet balance' using errcode='22023'; end if;
 update public.billing_customers set wallet_balance_paise=v_new,updated_at=now() where id=p_customer_id and restaurant_id=p_restaurant_id;
 insert into public.billing_customer_wallet_transactions(restaurant_id,customer_id,amount_paise,transaction_type,reference,created_by)
 values(p_restaurant_id,p_customer_id,case when p_type in ('top_up','refund') then p_amount_paise else -p_amount_paise end,p_type,left(coalesce(p_reference,''),160),v_user);
 return v_new;
end $$;
revoke all on function public.adjust_billing_customer_wallet(uuid,uuid,bigint,text,text) from public,anon;
grant execute on function public.adjust_billing_customer_wallet(uuid,uuid,bigint,text,text) to authenticated;

create or replace function public.adjust_billing_customer_loyalty(
 p_restaurant_id uuid,p_customer_id uuid,p_points bigint,p_type text,p_reference text
) returns bigint language plpgsql security definer set search_path='' as $$
declare v_customer public.billing_customers%rowtype;v_new bigint;v_user uuid:=auth.uid();
begin
 if v_user is null or not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_points is null or p_points<=0 or p_type not in ('earn','redeem','adjustment','expire') then raise exception 'Invalid loyalty transaction' using errcode='22023'; end if;
 select * into v_customer from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active for update;
 if not found then raise exception 'Customer not found' using errcode='P0002'; end if;
 v_new:=v_customer.loyalty_points+case when p_type='earn' then p_points else -p_points end;
 if v_new<0 then raise exception 'Insufficient loyalty points' using errcode='22023'; end if;
 update public.billing_customers set loyalty_points=v_new,updated_at=now() where id=p_customer_id and restaurant_id=p_restaurant_id;
 insert into public.billing_loyalty_transactions(restaurant_id,customer_id,points,transaction_type,reference,created_by)
 values(p_restaurant_id,p_customer_id,case when p_type='earn' then p_points else -p_points end,p_type,left(coalesce(p_reference,''),160),v_user);
 return v_new;
end $$;
revoke all on function public.adjust_billing_customer_loyalty(uuid,uuid,bigint,text,text) from public,anon;
grant execute on function public.adjust_billing_customer_loyalty(uuid,uuid,bigint,text,text) to authenticated;

commit;
notify pgrst

  or coalesce(v_item->>'quantity','') !~ '^[1-9][0-9]{0,2} using errcode='22023'; end if;
  v_qty:=(v_item->>'quantity')::integer;
  select * into v_menu from public.menu_items where id=(v_item->>'menu_item_id')::uuid and restaurant_id=p_restaurant_id and is_available=true;
  if not found then raise exception 'A selected menu item is unavailable' using errcode='55000'; end if;
  v_sub:=v_sub+v_menu.price_paise::bigint*v_qty;
  if v_sub>100000000 then raise exception 'Order total exceeds the allowed limit' using errcode='22003'; end if;
 end loop;
 v_source:=case p_order_type when 'delivery' then 'delivery' when 'takeaway' then 'takeaway' when 'counter' then 'counter' else 'billing' end;
 insert into public.restaurant_orders(restaurant_id,created_by,cashier_user_id,table_id,order_type,source,status,guest_count,customer_id,customer_name,customer_phone,notes,subtotal_paise,discount_paise,tax_paise,total_paise,tax_mode,tax_rate,billing_reference,submitted_at)
 values(p_restaurant_id,v_user,v_user,p_table_id,p_order_type,v_source,'submitted',1,p_customer_id,left(coalesce(p_customer_name,''),120),left(coalesce(p_customer_phone,''),20),left(coalesce(p_notes,''),1000),v_sub::integer,0,0,v_sub::integer,'none',0,p_idempotency_key,now())
 returning id into v_order;
 for v_item in select value from jsonb_array_elements(p_items) loop
  v_qty:=(v_item->>'quantity')::integer;
  select * into v_menu from public.menu_items where id=(v_item->>'menu_item_id')::uuid and restaurant_id=p_restaurant_id and is_available=true;
  insert into public.restaurant_order_items(restaurant_id,order_id,menu_item_id,item_name,quantity,unit_price_paise,options,special_instructions)
  values(p_restaurant_id,v_order,v_menu.id,v_menu.name,v_qty,v_menu.price_paise,'[]'::jsonb,left(coalesce(v_item->>'special_instructions',''),500));
 end loop;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,v_order,'new','Main');
 if p_table_id is not null then update public.dining_tables set status='occupied',updated_at=now() where id=p_table_id and restaurant_id=p_restaurant_id; end if;
 insert into public.billing_order_idempotency(restaurant_id,idempotency_key,order_id,operation) values(p_restaurant_id,p_idempotency_key,v_order,'create');
 return v_order;
exception when unique_violation then
 select order_id into v_order from public.billing_order_idempotency where restaurant_id=p_restaurant_id and idempotency_key=p_idempotency_key;
 if v_order is not null then return v_order; end if;
 raise;
end $$;
revoke all on function public.create_billing_order(uuid,text,uuid,uuid,text,text,text,jsonb,text) from public,anon;
grant execute on function public.create_billing_order(uuid,text,uuid,uuid,text,text,text,jsonb,text) to authenticated;

create or replace function public.add_items_to_billing_order(
 p_restaurant_id uuid,p_order_id uuid,p_items jsonb,p_idempotency_key text
) returns void language plpgsql security definer set search_path='' as $$
declare v_order public.restaurant_orders%rowtype;v_item jsonb;v_menu public.menu_items%rowtype;v_qty integer;
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_idempotency_key is null or char_length(p_idempotency_key) not between 8 and 160 then raise exception 'A valid update reference is required' using errcode='22023'; end if;
 select * into v_order from public.restaurant_orders where id=p_order_id and restaurant_id=p_restaurant_id for update;
 if not found or v_order.status in ('completed','cancelled','voided') then raise exception 'Only open bills can be edited' using errcode='55000'; end if;
 if exists(select 1 from public.billing_order_idempotency where restaurant_id=p_restaurant_id and idempotency_key=p_idempotency_key) then return; end if;
 if jsonb_typeof(p_items)<>'array' or jsonb_array_length(p_items) not between 1 and 100 then raise exception 'Add one or more items' using errcode='22023'; end if;
 for v_item in select value from jsonb_array_elements(p_items) loop
  if coalesce(v_item->>'menu_item_id','') !~* '^[0-9a-f-]{36}
 or coalesce(v_item->>'quantity','') !~ '^[1-9][0-9]{0,2}$' then
 then raise exception 'Invalid order item' using errcode='22023'; end if;
  v_qty:=(v_item->>'quantity')::integer;
  select * into v_menu from public.menu_items where id=(v_item->>'menu_item_id')::uuid and restaurant_id=p_restaurant_id and is_available=true;
  if not found then raise exception 'A selected menu item is unavailable' using errcode='55000'; end if;
  insert into public.restaurant_order_items(restaurant_id,order_id,menu_item_id,item_name,quantity,unit_price_paise,options,special_instructions)
  values(p_restaurant_id,p_order_id,v_menu.id,v_menu.name,v_qty,v_menu.price_paise,'[]'::jsonb,left(coalesce(v_item->>'special_instructions',''),500));
 end loop;
 update public.restaurant_orders set subtotal_paise=(select coalesce(sum(quantity*unit_price_paise),0)::integer from public.restaurant_order_items where restaurant_id=p_restaurant_id and order_id=p_order_id and status<>'cancelled'),updated_at=now()
 where id=p_order_id and restaurant_id=p_restaurant_id;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,p_order_id,'new','Main');
end $$;
revoke all on function public.add_items_to_billing_order(uuid,uuid,jsonb,text) from public,anon;
grant execute on function public.add_items_to_billing_order(uuid,uuid,jsonb,text) to authenticated;

create or replace function public.record_billing_customer_credit(
 p_restaurant_id uuid,p_customer_id uuid,p_amount_paise bigint,p_entry_type text,p_reference text,p_description text default ''
) returns jsonb language plpgsql security definer set search_path='' as $$
declare v_customer public.billing_customers%rowtype;v_outstanding bigint;v_user uuid:=auth.uid();v_entry uuid;
begin
 if v_user is null or not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_amount_paise is null or p_amount_paise<=0 or p_entry_type not in ('charge','payment','advance','refund','adjustment') then raise exception 'Invalid customer ledger entry' using errcode='22023'; end if;
 select * into v_customer from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active for update;
 if not found then raise exception 'Customer not found' using errcode='P0002'; end if;
 select coalesce(sum(amount_paise),0) into v_outstanding from public.billing_customer_ledger where restaurant_id=p_restaurant_id and customer_id=p_customer_id;
 if p_entry_type='charge' and v_outstanding+p_amount_paise>v_customer.credit_limit_paise then raise exception 'Customer credit limit would be exceeded' using errcode='22023'; end if;
 insert into public.billing_customer_ledger(restaurant_id,customer_id,entry_type,amount_paise,reference,description,created_by)
 values(p_restaurant_id,p_customer_id,p_entry_type,case when p_entry_type in ('charge') then p_amount_paise else -p_amount_paise end,left(coalesce(p_reference,''),160),left(coalesce(p_description,''),500),v_user) returning id into v_entry;
 select coalesce(sum(amount_paise),0) into v_outstanding from public.billing_customer_ledger where restaurant_id=p_restaurant_id and customer_id=p_customer_id;
 return jsonb_build_object('entry_id',v_entry,'outstanding_paise',v_outstanding,'credit_limit_paise',v_customer.credit_limit_paise,'available_credit_paise',greatest(0,v_customer.credit_limit_paise-v_outstanding));
end $$;
revoke all on function public.record_billing_customer_credit(uuid,uuid,bigint,text,text,text) from public,anon;
grant execute on function public.record_billing_customer_credit(uuid,uuid,bigint,text,text,text) to authenticated;

create or replace function public.adjust_billing_customer_wallet(
 p_restaurant_id uuid,p_customer_id uuid,p_amount_paise bigint,p_type text,p_reference text
) returns bigint language plpgsql security definer set search_path='' as $$
declare v_customer public.billing_customers%rowtype;v_new bigint;v_user uuid:=auth.uid();
begin
 if v_user is null or not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_amount_paise is null or p_amount_paise<=0 or p_type not in ('top_up','payment','refund','adjustment') then raise exception 'Invalid wallet transaction' using errcode='22023'; end if;
 select * into v_customer from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active for update;
 if not found then raise exception 'Customer not found' using errcode='P0002'; end if;
 v_new:=v_customer.wallet_balance_paise+case when p_type in ('top_up','refund') then p_amount_paise else -p_amount_paise end;
 if v_new<0 then raise exception 'Insufficient wallet balance' using errcode='22023'; end if;
 update public.billing_customers set wallet_balance_paise=v_new,updated_at=now() where id=p_customer_id and restaurant_id=p_restaurant_id;
 insert into public.billing_customer_wallet_transactions(restaurant_id,customer_id,amount_paise,transaction_type,reference,created_by)
 values(p_restaurant_id,p_customer_id,case when p_type in ('top_up','refund') then p_amount_paise else -p_amount_paise end,p_type,left(coalesce(p_reference,''),160),v_user);
 return v_new;
end $$;
revoke all on function public.adjust_billing_customer_wallet(uuid,uuid,bigint,text,text) from public,anon;
grant execute on function public.adjust_billing_customer_wallet(uuid,uuid,bigint,text,text) to authenticated;

create or replace function public.adjust_billing_customer_loyalty(
 p_restaurant_id uuid,p_customer_id uuid,p_points bigint,p_type text,p_reference text
) returns bigint language plpgsql security definer set search_path='' as $$
declare v_customer public.billing_customers%rowtype;v_new bigint;v_user uuid:=auth.uid();
begin
 if v_user is null or not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_points is null or p_points<=0 or p_type not in ('earn','redeem','adjustment','expire') then raise exception 'Invalid loyalty transaction' using errcode='22023'; end if;
 select * into v_customer from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active for update;
 if not found then raise exception 'Customer not found' using errcode='P0002'; end if;
 v_new:=v_customer.loyalty_points+case when p_type='earn' then p_points else -p_points end;
 if v_new<0 then raise exception 'Insufficient loyalty points' using errcode='22023'; end if;
 update public.billing_customers set loyalty_points=v_new,updated_at=now() where id=p_customer_id and restaurant_id=p_restaurant_id;
 insert into public.billing_loyalty_transactions(restaurant_id,customer_id,points,transaction_type,reference,created_by)
 values(p_restaurant_id,p_customer_id,case when p_type='earn' then p_points else -p_points end,p_type,left(coalesce(p_reference,''),160),v_user);
 return v_new;
end $$;
revoke all on function public.adjust_billing_customer_loyalty(uuid,uuid,bigint,text,text) from public,anon;
grant execute on function public.adjust_billing_customer_loyalty(uuid,uuid,bigint,text,text) to authenticated;

commit;
notify pgrst

   or coalesce(v_item->>'price_paise','') !~ '^[0-9]{1,9} using errcode='22023'; end if;
 end loop;
 if p_table_id is not null and not exists(select 1 from public.dining_tables where id=p_table_id and restaurant_id=p_restaurant_id) then raise exception 'Table not found' using errcode='P0002'; end if;
 if p_customer_id is not null and not exists(select 1 from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active) then raise exception 'Customer not found' using errcode='P0002'; end if;
 insert into public.billing_saved_bills(id,restaurant_id,created_by,customer_id,bill_name,order_type,table_id,customer_name,customer_phone,notes,items,state,updated_at)
 values(v_id,p_restaurant_id,v_user,p_customer_id,left(coalesce(nullif(trim(p_bill_name),''),'Held bill'),120),p_order_type,p_table_id,left(coalesce(p_customer_name,''),120),left(coalesce(p_customer_phone,''),20),left(coalesce(p_notes,''),1000),p_items,p_state,now())
 on conflict(id) do update set customer_id=excluded.customer_id,bill_name=excluded.bill_name,order_type=excluded.order_type,table_id=excluded.table_id,customer_name=excluded.customer_name,customer_phone=excluded.customer_phone,notes=excluded.notes,items=excluded.items,state=excluded.state,updated_at=now()
 where billing_saved_bills.restaurant_id=p_restaurant_id and billing_saved_bills.created_by=v_user;
 if not found then raise exception 'Saved bill not found or not owned by this cashier' using errcode='42501'; end if;
 return v_id;
end $$;
revoke all on function public.save_billing_bill(uuid,uuid,text,text,uuid,uuid,text,text,text,jsonb,text) from public,anon;
grant execute on function public.save_billing_bill(uuid,uuid,text,text,uuid,uuid,text,text,text,jsonb,text) to authenticated;

create or replace function public.transfer_billing_order(p_restaurant_id uuid,p_order_id uuid,p_target_table_id uuid,p_target_cashier_id uuid default null)
returns void language plpgsql security definer set search_path='' as $$
declare v_order public.restaurant_orders%rowtype;
begin
 if auth.uid() is null then raise exception 'Authentication required' using errcode='28000'; end if;
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then raise exception 'Manager approval required to transfer bills' using errcode='42501'; end if;
 select * into v_order from public.restaurant_orders where id=p_order_id and restaurant_id=p_restaurant_id for update;
 if not found or v_order.status in ('completed','cancelled','voided') then raise exception 'Only open orders can be transferred' using errcode='55000'; end if;
 if p_target_table_id is not null and not exists(select 1 from public.dining_tables where id=p_target_table_id and restaurant_id=p_restaurant_id and status in ('available','occupied')) then raise exception 'Target table is unavailable' using errcode='55000'; end if;
 if p_target_cashier_id is not null and not exists(select 1 from public.restaurant_memberships where restaurant_id=p_restaurant_id and user_id=p_target_cashier_id and status='active' and role in ('owner','manager','cashier')) then raise exception 'Target cashier is not an active billing user' using errcode='22023'; end if;
 update public.restaurant_orders set table_id=p_target_table_id,cashier_user_id=coalesce(p_target_cashier_id,cashier_user_id),updated_at=now()
 where id=p_order_id and restaurant_id=p_restaurant_id;
 if p_target_table_id is not null then update public.dining_tables set status='occupied',updated_at=now() where id=p_target_table_id and restaurant_id=p_restaurant_id; end if;
end $$;
revoke all on function public.transfer_billing_order(uuid,uuid,uuid,uuid) from public,anon;
grant execute on function public.transfer_billing_order(uuid,uuid,uuid,uuid) to authenticated;

create or replace function public.set_billing_order_customer(p_restaurant_id uuid,p_order_id uuid,p_customer_id uuid,p_customer_name text,p_customer_phone text)
returns void language plpgsql security definer set search_path='' as $$
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if not exists(select 1 from public.restaurant_orders where id=p_order_id and restaurant_id=p_restaurant_id and status not in ('completed','cancelled','voided')) then raise exception 'Only open orders can be changed' using errcode='55000'; end if;
 if p_customer_id is not null and not exists(select 1 from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active) then raise exception 'Customer not found' using errcode='P0002'; end if;
 update public.restaurant_orders set customer_id=p_customer_id,customer_name=left(coalesce(p_customer_name,''),120),customer_phone=left(coalesce(p_customer_phone,''),20),updated_at=now()
 where id=p_order_id and restaurant_id=p_restaurant_id;
end $$;
revoke all on function public.set_billing_order_customer(uuid,uuid,uuid,text,text) from public,anon;
grant execute on function public.set_billing_order_customer(uuid,uuid,uuid,text,text) to authenticated;


create or replace function public.update_billing_order_item(
 p_restaurant_id uuid,p_order_item_id uuid,p_quantity integer,p_special_instructions text,p_cancel boolean default false
) returns void language plpgsql security definer set search_path='' as $$
declare v_order_id uuid; v_status text;
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 select order_id,status into v_order_id,v_status from public.restaurant_order_items
 where id=p_order_item_id and restaurant_id=p_restaurant_id for update;
 if not found then raise exception 'Order item not found' using errcode='P0002'; end if;
 if not exists(select 1 from public.restaurant_orders where id=v_order_id and restaurant_id=p_restaurant_id and status not in ('completed','cancelled','voided')) then raise exception 'Only open orders can be edited' using errcode='55000'; end if;
 if p_cancel then
  update public.restaurant_order_items set status='cancelled',updated_at=now() where id=p_order_item_id and restaurant_id=p_restaurant_id;
 elsif p_quantity between 1 and 999 then
  update public.restaurant_order_items set quantity=p_quantity,special_instructions=left(coalesce(p_special_instructions,''),500),updated_at=now()
   where id=p_order_item_id and restaurant_id=p_restaurant_id;
 else raise exception 'Quantity must be between 1 and 999' using errcode='22023';
 end if;
 update public.restaurant_orders set subtotal_paise=(select coalesce(sum(quantity*unit_price_paise),0)::integer from public.restaurant_order_items where restaurant_id=p_restaurant_id and order_id=v_order_id and status<>'cancelled'),updated_at=now()
 where id=v_order_id and restaurant_id=p_restaurant_id;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,v_order_id,'new','Main');
end $$;
revoke all on function public.update_billing_order_item(uuid,uuid,integer,text,boolean) from public,anon;
grant execute on function public.update_billing_order_item(uuid,uuid,integer,text,boolean) to authenticated;

create or replace function public.cancel_billing_order(p_restaurant_id uuid,p_order_id uuid,p_reason text)
returns void language plpgsql security definer set search_path='' as $$
declare v_table uuid;
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 select table_id into v_table from public.restaurant_orders where id=p_order_id and restaurant_id=p_restaurant_id and status not in ('completed','cancelled','voided') for update;
 if not found then raise exception 'Order cannot be cancelled' using errcode='55000'; end if;
 update public.restaurant_order_items set status='cancelled',updated_at=now() where restaurant_id=p_restaurant_id and order_id=p_order_id and status<>'cancelled';
 update public.kitchen_tickets set status='cancelled',updated_at=now() where restaurant_id=p_restaurant_id and order_id=p_order_id;
 update public.restaurant_orders set status='cancelled',notes=concat_ws(E'\\n',nullif(notes,''),'Cancellation: '||left(coalesce(p_reason,'No reason supplied'),300)),updated_at=now()
 where id=p_order_id and restaurant_id=p_restaurant_id;
 if v_table is not null and not exists(select 1 from public.restaurant_orders where restaurant_id=p_restaurant_id and table_id=v_table and id<>p_order_id and status not in ('completed','cancelled','voided')) then
  update public.dining_tables set status='available',updated_at=now() where id=v_table and restaurant_id=p_restaurant_id;
 end if;
end $$;
revoke all on function public.cancel_billing_order(uuid,uuid,text) from public,anon;
grant execute on function public.cancel_billing_order(uuid,uuid,text) to authenticated;

create or replace function public.merge_billing_orders(p_restaurant_id uuid,p_target_order_id uuid,p_source_order_id uuid)
returns void language plpgsql security definer set search_path='' as $$
declare v_target public.restaurant_orders%rowtype; v_source public.restaurant_orders%rowtype;
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then raise exception 'Manager approval required to merge bills' using errcode='42501'; end if;
 if p_target_order_id=p_source_order_id then raise exception 'Choose two different bills' using errcode='22023'; end if;
 select * into v_target from public.restaurant_orders where id=p_target_order_id and restaurant_id=p_restaurant_id for update;
 select * into v_source from public.restaurant_orders where id=p_source_order_id and restaurant_id=p_restaurant_id for update;
 if v_target.id is null or v_source.id is null or v_target.status in ('completed','cancelled','voided') or v_source.status in ('completed','cancelled','voided') then raise exception 'Only open bills can be merged' using errcode='55000'; end if;
 update public.restaurant_order_items set order_id=p_target_order_id,updated_at=now() where restaurant_id=p_restaurant_id and order_id=p_source_order_id;
 update public.kitchen_tickets set status='cancelled',updated_at=now() where restaurant_id=p_restaurant_id and order_id=p_source_order_id;
 update public.restaurant_orders set status='cancelled',notes=concat_ws(E'\\n',nullif(notes,''),'Merged into order '||v_target.order_number),updated_at=now()
 where id=p_source_order_id and restaurant_id=p_restaurant_id;
 update public.restaurant_orders set subtotal_paise=(select coalesce(sum(quantity*unit_price_paise),0)::integer from public.restaurant_order_items where restaurant_id=p_restaurant_id and order_id=p_target_order_id and status<>'cancelled'),updated_at=now()
 where id=p_target_order_id and restaurant_id=p_restaurant_id;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,p_target_order_id,'new','Main');
end $$;
revoke all on function public.merge_billing_orders(uuid,uuid,uuid) from public,anon;
grant execute on function public.merge_billing_orders(uuid,uuid,uuid) to authenticated;

create or replace function public.reopen_billing_order(p_restaurant_id uuid,p_order_id uuid)
returns void language plpgsql security definer set search_path='' as $$
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then raise exception 'Only an owner or manager may reopen a bill' using errcode='42501'; end if;
 perform 1 from public.restaurant_orders where id=p_order_id and restaurant_id=p_restaurant_id and status='completed' for update;
 if not found then raise exception 'Only completed bills can be reopened' using errcode='55000'; end if;
 if exists(select 1 from public.payment_transactions where restaurant_id=p_restaurant_id and order_id=p_order_id and status in ('paid','partially_refunded')) then
  raise exception 'This bill has recorded payments. Process a controlled refund or adjustment before reopening.' using errcode='55000';
 end if;
 update public.restaurant_orders set status='submitted',updated_at=now() where id=p_order_id and restaurant_id=p_restaurant_id;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,p_order_id,'new','Main');
end $$;
revoke all on function public.reopen_billing_order(uuid,uuid) from public,anon;
grant execute on function public.reopen_billing_order(uuid,uuid) to authenticated;

create or replace function public.split_billing_order(p_restaurant_id uuid,p_source_order_id uuid,p_item_quantities jsonb)
returns uuid language plpgsql security definer set search_path='' as $$
declare v_source public.restaurant_orders%rowtype; v_new uuid; v_line record; v_item public.restaurant_order_items%rowtype; v_quantity integer; v_sub bigint:=0;
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then raise exception 'Manager approval required to split bills' using errcode='42501'; end if;
 if jsonb_typeof(p_item_quantities)<>'array' or jsonb_array_length(p_item_quantities)=0 then raise exception 'Select items to move to the new bill' using errcode='22023'; end if;
 select * into v_source from public.restaurant_orders where id=p_source_order_id and restaurant_id=p_restaurant_id for update;
 if not found or v_source.status in ('completed','cancelled','voided') then raise exception 'Only open bills can be split' using errcode='55000'; end if;
 insert into public.restaurant_orders(restaurant_id,table_id,source,status,guest_count,customer_name,customer_id,customer_phone,notes,subtotal_paise,discount_paise,tax_paise,total_paise,tax_mode,tax_rate,created_by,assigned_to,order_type)
 values(v_source.restaurant_id,v_source.table_id,v_source.source,'submitted',v_source.guest_count,v_source.customer_name,v_source.customer_id,v_source.customer_phone,'Split from order '||v_source.order_number,0,0,0,0,'none',0,auth.uid(),v_source.assigned_to,v_source.order_type)
 returning id into v_new;
 for v_line in select value from jsonb_array_elements(p_item_quantities) loop
  if coalesce(v_line.value->>'item_id','') !~* '^[0-9a-f-]{36}
 or coalesce(v_line.value->>'quantity','') !~ '^[1-9][0-9]{0,2}$' then
 then raise exception 'Invalid split item' using errcode='22023'; end if;
  v_quantity:=(v_line.value->>'quantity')::integer;
  select * into v_item from public.restaurant_order_items where id=(v_line.value->>'item_id')::uuid and restaurant_id=p_restaurant_id and order_id=p_source_order_id and status<>'cancelled' for update;
  if not found or v_quantity>v_item.quantity then raise exception 'Split quantity exceeds the remaining item quantity' using errcode='22023'; end if;
  insert into public.restaurant_order_items(restaurant_id,order_id,menu_item_id,item_name,quantity,unit_price_paise,options,special_instructions,status)
  values(p_restaurant_id,v_new,v_item.menu_item_id,v_item.item_name,v_quantity,v_item.unit_price_paise,v_item.options,v_item.special_instructions,'pending');
  if v_quantity=v_item.quantity then update public.restaurant_order_items set status='cancelled',updated_at=now() where id=v_item.id and restaurant_id=p_restaurant_id;
  else update public.restaurant_order_items set quantity=quantity-v_quantity,updated_at=now() where id=v_item.id and restaurant_id=p_restaurant_id; end if;
 end loop;
 select coalesce(sum(quantity*unit_price_paise),0)::bigint into v_sub from public.restaurant_order_items where restaurant_id=p_restaurant_id and order_id=v_new and status<>'cancelled';
 if v_sub=0 then raise exception 'No billable items were split' using errcode='22023'; end if;
 update public.restaurant_orders set subtotal_paise=v_sub::integer,total_paise=v_sub::integer where id=v_new and restaurant_id=p_restaurant_id;
 update public.restaurant_orders set subtotal_paise=(select coalesce(sum(quantity*unit_price_paise),0)::integer from public.restaurant_order_items where restaurant_id=p_restaurant_id and order_id=p_source_order_id and status<>'cancelled'),updated_at=now()
 where id=p_source_order_id and restaurant_id=p_restaurant_id;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,v_new,'new','Main');
 return v_new;
end $$;
revoke all on function public.split_billing_order(uuid,uuid,jsonb) from public,anon;
grant execute on function public.split_billing_order(uuid,uuid,jsonb) to authenticated;


create table if not exists public.billing_order_idempotency (
 restaurant_id uuid not null references public.restaurants(id) on delete restrict,
 idempotency_key text not null check(char_length(idempotency_key) between 8 and 160),
 order_id uuid not null,
 operation text not null check(operation in ('create','add_items')),
 created_at timestamptz not null default now(),
 primary key(restaurant_id,idempotency_key),
 foreign key(restaurant_id,order_id) references public.restaurant_orders(restaurant_id,id) on delete restrict
);
alter table public.billing_order_idempotency enable row level security;
revoke all on public.billing_order_idempotency from public,anon,authenticated;

create unique index if not exists restaurant_orders_billing_reference_uidx
 on public.restaurant_orders(restaurant_id,billing_reference) where billing_reference is not null;

create or replace function public.create_billing_order(
 p_restaurant_id uuid,p_order_type text,p_table_id uuid,p_customer_id uuid,
 p_customer_name text,p_customer_phone text,p_notes text,p_items jsonb,p_idempotency_key text
) returns uuid language plpgsql security definer set search_path='' as $$
declare v_user uuid:=auth.uid();v_order uuid;v_item jsonb;v_menu public.menu_items%rowtype;v_qty integer;v_sub bigint:=0;v_source text;
begin
 if v_user is null then raise exception 'Authentication required' using errcode='28000'; end if;
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_order_type not in ('dine_in','delivery','takeaway','counter') then raise exception 'Invalid order type' using errcode='22023'; end if;
 if p_idempotency_key is null or char_length(p_idempotency_key) not between 8 and 160 then raise exception 'A valid order reference is required' using errcode='22023'; end if;
 select order_id into v_order from public.billing_order_idempotency where restaurant_id=p_restaurant_id and idempotency_key=p_idempotency_key;
 if v_order is not null then return v_order; end if;
 if p_order_type='dine_in' then
  if p_table_id is null or not exists(select 1 from public.dining_tables where id=p_table_id and restaurant_id=p_restaurant_id and status='available') then raise exception 'Select an available table for dine-in' using errcode='55000'; end if;
 elsif p_table_id is not null then raise exception 'Only dine-in orders can use a table' using errcode='22023'; end if;
 if p_customer_id is not null and not exists(select 1 from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active) then raise exception 'Customer not found' using errcode='P0002'; end if;
 if jsonb_typeof(p_items)<>'array' or jsonb_array_length(p_items) not between 1 and 100 then raise exception 'Add one or more valid items' using errcode='22023'; end if;
 for v_item in select value from jsonb_array_elements(p_items) loop
  if coalesce(v_item->>'menu_item_id','') !~* '^[0-9a-f-]{36}
 or coalesce(v_item->>'quantity','') !~ '^[1-9][0-9]{0,2}$' then
 then raise exception 'Invalid order item or quantity' using errcode='22023'; end if;
  v_qty:=(v_item->>'quantity')::integer;
  select * into v_menu from public.menu_items where id=(v_item->>'menu_item_id')::uuid and restaurant_id=p_restaurant_id and is_available=true;
  if not found then raise exception 'A selected menu item is unavailable' using errcode='55000'; end if;
  v_sub:=v_sub+v_menu.price_paise::bigint*v_qty;
  if v_sub>100000000 then raise exception 'Order total exceeds the allowed limit' using errcode='22003'; end if;
 end loop;
 v_source:=case p_order_type when 'delivery' then 'delivery' when 'takeaway' then 'takeaway' when 'counter' then 'counter' else 'billing' end;
 insert into public.restaurant_orders(restaurant_id,created_by,cashier_user_id,table_id,order_type,source,status,guest_count,customer_id,customer_name,customer_phone,notes,subtotal_paise,discount_paise,tax_paise,total_paise,tax_mode,tax_rate,billing_reference,submitted_at)
 values(p_restaurant_id,v_user,v_user,p_table_id,p_order_type,v_source,'submitted',1,p_customer_id,left(coalesce(p_customer_name,''),120),left(coalesce(p_customer_phone,''),20),left(coalesce(p_notes,''),1000),v_sub::integer,0,0,v_sub::integer,'none',0,p_idempotency_key,now())
 returning id into v_order;
 for v_item in select value from jsonb_array_elements(p_items) loop
  v_qty:=(v_item->>'quantity')::integer;
  select * into v_menu from public.menu_items where id=(v_item->>'menu_item_id')::uuid and restaurant_id=p_restaurant_id and is_available=true;
  insert into public.restaurant_order_items(restaurant_id,order_id,menu_item_id,item_name,quantity,unit_price_paise,options,special_instructions)
  values(p_restaurant_id,v_order,v_menu.id,v_menu.name,v_qty,v_menu.price_paise,'[]'::jsonb,left(coalesce(v_item->>'special_instructions',''),500));
 end loop;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,v_order,'new','Main');
 if p_table_id is not null then update public.dining_tables set status='occupied',updated_at=now() where id=p_table_id and restaurant_id=p_restaurant_id; end if;
 insert into public.billing_order_idempotency(restaurant_id,idempotency_key,order_id,operation) values(p_restaurant_id,p_idempotency_key,v_order,'create');
 return v_order;
exception when unique_violation then
 select order_id into v_order from public.billing_order_idempotency where restaurant_id=p_restaurant_id and idempotency_key=p_idempotency_key;
 if v_order is not null then return v_order; end if;
 raise;
end $$;
revoke all on function public.create_billing_order(uuid,text,uuid,uuid,text,text,text,jsonb,text) from public,anon;
grant execute on function public.create_billing_order(uuid,text,uuid,uuid,text,text,text,jsonb,text) to authenticated;

create or replace function public.add_items_to_billing_order(
 p_restaurant_id uuid,p_order_id uuid,p_items jsonb,p_idempotency_key text
) returns void language plpgsql security definer set search_path='' as $$
declare v_order public.restaurant_orders%rowtype;v_item jsonb;v_menu public.menu_items%rowtype;v_qty integer;
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_idempotency_key is null or char_length(p_idempotency_key) not between 8 and 160 then raise exception 'A valid update reference is required' using errcode='22023'; end if;
 select * into v_order from public.restaurant_orders where id=p_order_id and restaurant_id=p_restaurant_id for update;
 if not found or v_order.status in ('completed','cancelled','voided') then raise exception 'Only open bills can be edited' using errcode='55000'; end if;
 if exists(select 1 from public.billing_order_idempotency where restaurant_id=p_restaurant_id and idempotency_key=p_idempotency_key) then return; end if;
 if jsonb_typeof(p_items)<>'array' or jsonb_array_length(p_items) not between 1 and 100 then raise exception 'Add one or more items' using errcode='22023'; end if;
 for v_item in select value from jsonb_array_elements(p_items) loop
  if coalesce(v_item->>'menu_item_id','') !~* '^[0-9a-f-]{36}
 or coalesce(v_item->>'quantity','') !~ '^[1-9][0-9]{0,2}$' then
 then raise exception 'Invalid order item' using errcode='22023'; end if;
  v_qty:=(v_item->>'quantity')::integer;
  select * into v_menu from public.menu_items where id=(v_item->>'menu_item_id')::uuid and restaurant_id=p_restaurant_id and is_available=true;
  if not found then raise exception 'A selected menu item is unavailable' using errcode='55000'; end if;
  insert into public.restaurant_order_items(restaurant_id,order_id,menu_item_id,item_name,quantity,unit_price_paise,options,special_instructions)
  values(p_restaurant_id,p_order_id,v_menu.id,v_menu.name,v_qty,v_menu.price_paise,'[]'::jsonb,left(coalesce(v_item->>'special_instructions',''),500));
 end loop;
 update public.restaurant_orders set subtotal_paise=(select coalesce(sum(quantity*unit_price_paise),0)::integer from public.restaurant_order_items where restaurant_id=p_restaurant_id and order_id=p_order_id and status<>'cancelled'),updated_at=now()
 where id=p_order_id and restaurant_id=p_restaurant_id;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,p_order_id,'new','Main');
end $$;
revoke all on function public.add_items_to_billing_order(uuid,uuid,jsonb,text) from public,anon;
grant execute on function public.add_items_to_billing_order(uuid,uuid,jsonb,text) to authenticated;

create or replace function public.record_billing_customer_credit(
 p_restaurant_id uuid,p_customer_id uuid,p_amount_paise bigint,p_entry_type text,p_reference text,p_description text default ''
) returns jsonb language plpgsql security definer set search_path='' as $$
declare v_customer public.billing_customers%rowtype;v_outstanding bigint;v_user uuid:=auth.uid();v_entry uuid;
begin
 if v_user is null or not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_amount_paise is null or p_amount_paise<=0 or p_entry_type not in ('charge','payment','advance','refund','adjustment') then raise exception 'Invalid customer ledger entry' using errcode='22023'; end if;
 select * into v_customer from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active for update;
 if not found then raise exception 'Customer not found' using errcode='P0002'; end if;
 select coalesce(sum(amount_paise),0) into v_outstanding from public.billing_customer_ledger where restaurant_id=p_restaurant_id and customer_id=p_customer_id;
 if p_entry_type='charge' and v_outstanding+p_amount_paise>v_customer.credit_limit_paise then raise exception 'Customer credit limit would be exceeded' using errcode='22023'; end if;
 insert into public.billing_customer_ledger(restaurant_id,customer_id,entry_type,amount_paise,reference,description,created_by)
 values(p_restaurant_id,p_customer_id,p_entry_type,case when p_entry_type in ('charge') then p_amount_paise else -p_amount_paise end,left(coalesce(p_reference,''),160),left(coalesce(p_description,''),500),v_user) returning id into v_entry;
 select coalesce(sum(amount_paise),0) into v_outstanding from public.billing_customer_ledger where restaurant_id=p_restaurant_id and customer_id=p_customer_id;
 return jsonb_build_object('entry_id',v_entry,'outstanding_paise',v_outstanding,'credit_limit_paise',v_customer.credit_limit_paise,'available_credit_paise',greatest(0,v_customer.credit_limit_paise-v_outstanding));
end $$;
revoke all on function public.record_billing_customer_credit(uuid,uuid,bigint,text,text,text) from public,anon;
grant execute on function public.record_billing_customer_credit(uuid,uuid,bigint,text,text,text) to authenticated;

create or replace function public.adjust_billing_customer_wallet(
 p_restaurant_id uuid,p_customer_id uuid,p_amount_paise bigint,p_type text,p_reference text
) returns bigint language plpgsql security definer set search_path='' as $$
declare v_customer public.billing_customers%rowtype;v_new bigint;v_user uuid:=auth.uid();
begin
 if v_user is null or not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_amount_paise is null or p_amount_paise<=0 or p_type not in ('top_up','payment','refund','adjustment') then raise exception 'Invalid wallet transaction' using errcode='22023'; end if;
 select * into v_customer from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active for update;
 if not found then raise exception 'Customer not found' using errcode='P0002'; end if;
 v_new:=v_customer.wallet_balance_paise+case when p_type in ('top_up','refund') then p_amount_paise else -p_amount_paise end;
 if v_new<0 then raise exception 'Insufficient wallet balance' using errcode='22023'; end if;
 update public.billing_customers set wallet_balance_paise=v_new,updated_at=now() where id=p_customer_id and restaurant_id=p_restaurant_id;
 insert into public.billing_customer_wallet_transactions(restaurant_id,customer_id,amount_paise,transaction_type,reference,created_by)
 values(p_restaurant_id,p_customer_id,case when p_type in ('top_up','refund') then p_amount_paise else -p_amount_paise end,p_type,left(coalesce(p_reference,''),160),v_user);
 return v_new;
end $$;
revoke all on function public.adjust_billing_customer_wallet(uuid,uuid,bigint,text,text) from public,anon;
grant execute on function public.adjust_billing_customer_wallet(uuid,uuid,bigint,text,text) to authenticated;

create or replace function public.adjust_billing_customer_loyalty(
 p_restaurant_id uuid,p_customer_id uuid,p_points bigint,p_type text,p_reference text
) returns bigint language plpgsql security definer set search_path='' as $$
declare v_customer public.billing_customers%rowtype;v_new bigint;v_user uuid:=auth.uid();
begin
 if v_user is null or not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_points is null or p_points<=0 or p_type not in ('earn','redeem','adjustment','expire') then raise exception 'Invalid loyalty transaction' using errcode='22023'; end if;
 select * into v_customer from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active for update;
 if not found then raise exception 'Customer not found' using errcode='P0002'; end if;
 v_new:=v_customer.loyalty_points+case when p_type='earn' then p_points else -p_points end;
 if v_new<0 then raise exception 'Insufficient loyalty points' using errcode='22023'; end if;
 update public.billing_customers set loyalty_points=v_new,updated_at=now() where id=p_customer_id and restaurant_id=p_restaurant_id;
 insert into public.billing_loyalty_transactions(restaurant_id,customer_id,points,transaction_type,reference,created_by)
 values(p_restaurant_id,p_customer_id,case when p_type='earn' then p_points else -p_points end,p_type,left(coalesce(p_reference,''),160),v_user);
 return v_new;
end $$;
revoke all on function public.adjust_billing_customer_loyalty(uuid,uuid,bigint,text,text) from public,anon;
grant execute on function public.adjust_billing_customer_loyalty(uuid,uuid,bigint,text,text) to authenticated;

commit;
notify pgrst
 then raise exception 'Invalid saved bill line' using errcode='22023'; end if;
 end loop;
 if p_table_id is not null and not exists(select 1 from public.dining_tables where id=p_table_id and restaurant_id=p_restaurant_id) then raise exception 'Table not found' using errcode='P0002'; end if;
 if p_customer_id is not null and not exists(select 1 from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active) then raise exception 'Customer not found' using errcode='P0002'; end if;
 insert into public.billing_saved_bills(id,restaurant_id,created_by,customer_id,bill_name,order_type,table_id,customer_name,customer_phone,notes,items,state,updated_at)
 values(v_id,p_restaurant_id,v_user,p_customer_id,left(coalesce(nullif(trim(p_bill_name),''),'Held bill'),120),p_order_type,p_table_id,left(coalesce(p_customer_name,''),120),left(coalesce(p_customer_phone,''),20),left(coalesce(p_notes,''),1000),p_items,p_state,now())
 on conflict(id) do update set customer_id=excluded.customer_id,bill_name=excluded.bill_name,order_type=excluded.order_type,table_id=excluded.table_id,customer_name=excluded.customer_name,customer_phone=excluded.customer_phone,notes=excluded.notes,items=excluded.items,state=excluded.state,updated_at=now()
 where billing_saved_bills.restaurant_id=p_restaurant_id and billing_saved_bills.created_by=v_user;
 if not found then raise exception 'Saved bill not found or not owned by this cashier' using errcode='42501'; end if;
 return v_id;
end $$;
revoke all on function public.save_billing_bill(uuid,uuid,text,text,uuid,uuid,text,text,text,jsonb,text) from public,anon;
grant execute on function public.save_billing_bill(uuid,uuid,text,text,uuid,uuid,text,text,text,jsonb,text) to authenticated;

create or replace function public.transfer_billing_order(p_restaurant_id uuid,p_order_id uuid,p_target_table_id uuid,p_target_cashier_id uuid default null)
returns void language plpgsql security definer set search_path='' as $$
declare v_order public.restaurant_orders%rowtype;
begin
 if auth.uid() is null then raise exception 'Authentication required' using errcode='28000'; end if;
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then raise exception 'Manager approval required to transfer bills' using errcode='42501'; end if;
 select * into v_order from public.restaurant_orders where id=p_order_id and restaurant_id=p_restaurant_id for update;
 if not found or v_order.status in ('completed','cancelled','voided') then raise exception 'Only open orders can be transferred' using errcode='55000'; end if;
 if p_target_table_id is not null and not exists(select 1 from public.dining_tables where id=p_target_table_id and restaurant_id=p_restaurant_id and status in ('available','occupied')) then raise exception 'Target table is unavailable' using errcode='55000'; end if;
 if p_target_cashier_id is not null and not exists(select 1 from public.restaurant_memberships where restaurant_id=p_restaurant_id and user_id=p_target_cashier_id and status='active' and role in ('owner','manager','cashier')) then raise exception 'Target cashier is not an active billing user' using errcode='22023'; end if;
 update public.restaurant_orders set table_id=p_target_table_id,cashier_user_id=coalesce(p_target_cashier_id,cashier_user_id),updated_at=now()
 where id=p_order_id and restaurant_id=p_restaurant_id;
 if p_target_table_id is not null then update public.dining_tables set status='occupied',updated_at=now() where id=p_target_table_id and restaurant_id=p_restaurant_id; end if;
end $$;
revoke all on function public.transfer_billing_order(uuid,uuid,uuid,uuid) from public,anon;
grant execute on function public.transfer_billing_order(uuid,uuid,uuid,uuid) to authenticated;

create or replace function public.set_billing_order_customer(p_restaurant_id uuid,p_order_id uuid,p_customer_id uuid,p_customer_name text,p_customer_phone text)
returns void language plpgsql security definer set search_path='' as $$
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if not exists(select 1 from public.restaurant_orders where id=p_order_id and restaurant_id=p_restaurant_id and status not in ('completed','cancelled','voided')) then raise exception 'Only open orders can be changed' using errcode='55000'; end if;
 if p_customer_id is not null and not exists(select 1 from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active) then raise exception 'Customer not found' using errcode='P0002'; end if;
 update public.restaurant_orders set customer_id=p_customer_id,customer_name=left(coalesce(p_customer_name,''),120),customer_phone=left(coalesce(p_customer_phone,''),20),updated_at=now()
 where id=p_order_id and restaurant_id=p_restaurant_id;
end $$;
revoke all on function public.set_billing_order_customer(uuid,uuid,uuid,text,text) from public,anon;
grant execute on function public.set_billing_order_customer(uuid,uuid,uuid,text,text) to authenticated;


create or replace function public.update_billing_order_item(
 p_restaurant_id uuid,p_order_item_id uuid,p_quantity integer,p_special_instructions text,p_cancel boolean default false
) returns void language plpgsql security definer set search_path='' as $$
declare v_order_id uuid; v_status text;
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 select order_id,status into v_order_id,v_status from public.restaurant_order_items
 where id=p_order_item_id and restaurant_id=p_restaurant_id for update;
 if not found then raise exception 'Order item not found' using errcode='P0002'; end if;
 if not exists(select 1 from public.restaurant_orders where id=v_order_id and restaurant_id=p_restaurant_id and status not in ('completed','cancelled','voided')) then raise exception 'Only open orders can be edited' using errcode='55000'; end if;
 if p_cancel then
  update public.restaurant_order_items set status='cancelled',updated_at=now() where id=p_order_item_id and restaurant_id=p_restaurant_id;
 elsif p_quantity between 1 and 999 then
  update public.restaurant_order_items set quantity=p_quantity,special_instructions=left(coalesce(p_special_instructions,''),500),updated_at=now()
   where id=p_order_item_id and restaurant_id=p_restaurant_id;
 else raise exception 'Quantity must be between 1 and 999' using errcode='22023';
 end if;
 update public.restaurant_orders set subtotal_paise=(select coalesce(sum(quantity*unit_price_paise),0)::integer from public.restaurant_order_items where restaurant_id=p_restaurant_id and order_id=v_order_id and status<>'cancelled'),updated_at=now()
 where id=v_order_id and restaurant_id=p_restaurant_id;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,v_order_id,'new','Main');
end $$;
revoke all on function public.update_billing_order_item(uuid,uuid,integer,text,boolean) from public,anon;
grant execute on function public.update_billing_order_item(uuid,uuid,integer,text,boolean) to authenticated;

create or replace function public.cancel_billing_order(p_restaurant_id uuid,p_order_id uuid,p_reason text)
returns void language plpgsql security definer set search_path='' as $$
declare v_table uuid;
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 select table_id into v_table from public.restaurant_orders where id=p_order_id and restaurant_id=p_restaurant_id and status not in ('completed','cancelled','voided') for update;
 if not found then raise exception 'Order cannot be cancelled' using errcode='55000'; end if;
 update public.restaurant_order_items set status='cancelled',updated_at=now() where restaurant_id=p_restaurant_id and order_id=p_order_id and status<>'cancelled';
 update public.kitchen_tickets set status='cancelled',updated_at=now() where restaurant_id=p_restaurant_id and order_id=p_order_id;
 update public.restaurant_orders set status='cancelled',notes=concat_ws(E'\\n',nullif(notes,''),'Cancellation: '||left(coalesce(p_reason,'No reason supplied'),300)),updated_at=now()
 where id=p_order_id and restaurant_id=p_restaurant_id;
 if v_table is not null and not exists(select 1 from public.restaurant_orders where restaurant_id=p_restaurant_id and table_id=v_table and id<>p_order_id and status not in ('completed','cancelled','voided')) then
  update public.dining_tables set status='available',updated_at=now() where id=v_table and restaurant_id=p_restaurant_id;
 end if;
end $$;
revoke all on function public.cancel_billing_order(uuid,uuid,text) from public,anon;
grant execute on function public.cancel_billing_order(uuid,uuid,text) to authenticated;

create or replace function public.merge_billing_orders(p_restaurant_id uuid,p_target_order_id uuid,p_source_order_id uuid)
returns void language plpgsql security definer set search_path='' as $$
declare v_target public.restaurant_orders%rowtype; v_source public.restaurant_orders%rowtype;
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then raise exception 'Manager approval required to merge bills' using errcode='42501'; end if;
 if p_target_order_id=p_source_order_id then raise exception 'Choose two different bills' using errcode='22023'; end if;
 select * into v_target from public.restaurant_orders where id=p_target_order_id and restaurant_id=p_restaurant_id for update;
 select * into v_source from public.restaurant_orders where id=p_source_order_id and restaurant_id=p_restaurant_id for update;
 if v_target.id is null or v_source.id is null or v_target.status in ('completed','cancelled','voided') or v_source.status in ('completed','cancelled','voided') then raise exception 'Only open bills can be merged' using errcode='55000'; end if;
 update public.restaurant_order_items set order_id=p_target_order_id,updated_at=now() where restaurant_id=p_restaurant_id and order_id=p_source_order_id;
 update public.kitchen_tickets set status='cancelled',updated_at=now() where restaurant_id=p_restaurant_id and order_id=p_source_order_id;
 update public.restaurant_orders set status='cancelled',notes=concat_ws(E'\\n',nullif(notes,''),'Merged into order '||v_target.order_number),updated_at=now()
 where id=p_source_order_id and restaurant_id=p_restaurant_id;
 update public.restaurant_orders set subtotal_paise=(select coalesce(sum(quantity*unit_price_paise),0)::integer from public.restaurant_order_items where restaurant_id=p_restaurant_id and order_id=p_target_order_id and status<>'cancelled'),updated_at=now()
 where id=p_target_order_id and restaurant_id=p_restaurant_id;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,p_target_order_id,'new','Main');
end $$;
revoke all on function public.merge_billing_orders(uuid,uuid,uuid) from public,anon;
grant execute on function public.merge_billing_orders(uuid,uuid,uuid) to authenticated;

create or replace function public.reopen_billing_order(p_restaurant_id uuid,p_order_id uuid)
returns void language plpgsql security definer set search_path='' as $$
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then raise exception 'Only an owner or manager may reopen a bill' using errcode='42501'; end if;
 perform 1 from public.restaurant_orders where id=p_order_id and restaurant_id=p_restaurant_id and status='completed' for update;
 if not found then raise exception 'Only completed bills can be reopened' using errcode='55000'; end if;
 if exists(select 1 from public.payment_transactions where restaurant_id=p_restaurant_id and order_id=p_order_id and status in ('paid','partially_refunded')) then
  raise exception 'This bill has recorded payments. Process a controlled refund or adjustment before reopening.' using errcode='55000';
 end if;
 update public.restaurant_orders set status='submitted',updated_at=now() where id=p_order_id and restaurant_id=p_restaurant_id;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,p_order_id,'new','Main');
end $$;
revoke all on function public.reopen_billing_order(uuid,uuid) from public,anon;
grant execute on function public.reopen_billing_order(uuid,uuid) to authenticated;

create or replace function public.split_billing_order(p_restaurant_id uuid,p_source_order_id uuid,p_item_quantities jsonb)
returns uuid language plpgsql security definer set search_path='' as $$
declare v_source public.restaurant_orders%rowtype; v_new uuid; v_line record; v_item public.restaurant_order_items%rowtype; v_quantity integer; v_sub bigint:=0;
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then raise exception 'Manager approval required to split bills' using errcode='42501'; end if;
 if jsonb_typeof(p_item_quantities)<>'array' or jsonb_array_length(p_item_quantities)=0 then raise exception 'Select items to move to the new bill' using errcode='22023'; end if;
 select * into v_source from public.restaurant_orders where id=p_source_order_id and restaurant_id=p_restaurant_id for update;
 if not found or v_source.status in ('completed','cancelled','voided') then raise exception 'Only open bills can be split' using errcode='55000'; end if;
 insert into public.restaurant_orders(restaurant_id,table_id,source,status,guest_count,customer_name,customer_id,customer_phone,notes,subtotal_paise,discount_paise,tax_paise,total_paise,tax_mode,tax_rate,created_by,assigned_to,order_type)
 values(v_source.restaurant_id,v_source.table_id,v_source.source,'submitted',v_source.guest_count,v_source.customer_name,v_source.customer_id,v_source.customer_phone,'Split from order '||v_source.order_number,0,0,0,0,'none',0,auth.uid(),v_source.assigned_to,v_source.order_type)
 returning id into v_new;
 for v_line in select value from jsonb_array_elements(p_item_quantities) loop
  if coalesce(v_line.value->>'item_id','') !~* '^[0-9a-f-]{36}
 or coalesce(v_line.value->>'quantity','') !~ '^[1-9][0-9]{0,2}$' then
 then raise exception 'Invalid split item' using errcode='22023'; end if;
  v_quantity:=(v_line.value->>'quantity')::integer;
  select * into v_item from public.restaurant_order_items where id=(v_line.value->>'item_id')::uuid and restaurant_id=p_restaurant_id and order_id=p_source_order_id and status<>'cancelled' for update;
  if not found or v_quantity>v_item.quantity then raise exception 'Split quantity exceeds the remaining item quantity' using errcode='22023'; end if;
  insert into public.restaurant_order_items(restaurant_id,order_id,menu_item_id,item_name,quantity,unit_price_paise,options,special_instructions,status)
  values(p_restaurant_id,v_new,v_item.menu_item_id,v_item.item_name,v_quantity,v_item.unit_price_paise,v_item.options,v_item.special_instructions,'pending');
  if v_quantity=v_item.quantity then update public.restaurant_order_items set status='cancelled',updated_at=now() where id=v_item.id and restaurant_id=p_restaurant_id;
  else update public.restaurant_order_items set quantity=quantity-v_quantity,updated_at=now() where id=v_item.id and restaurant_id=p_restaurant_id; end if;
 end loop;
 select coalesce(sum(quantity*unit_price_paise),0)::bigint into v_sub from public.restaurant_order_items where restaurant_id=p_restaurant_id and order_id=v_new and status<>'cancelled';
 if v_sub=0 then raise exception 'No billable items were split' using errcode='22023'; end if;
 update public.restaurant_orders set subtotal_paise=v_sub::integer,total_paise=v_sub::integer where id=v_new and restaurant_id=p_restaurant_id;
 update public.restaurant_orders set subtotal_paise=(select coalesce(sum(quantity*unit_price_paise),0)::integer from public.restaurant_order_items where restaurant_id=p_restaurant_id and order_id=p_source_order_id and status<>'cancelled'),updated_at=now()
 where id=p_source_order_id and restaurant_id=p_restaurant_id;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,v_new,'new','Main');
 return v_new;
end $$;
revoke all on function public.split_billing_order(uuid,uuid,jsonb) from public,anon;
grant execute on function public.split_billing_order(uuid,uuid,jsonb) to authenticated;


create table if not exists public.billing_order_idempotency (
 restaurant_id uuid not null references public.restaurants(id) on delete restrict,
 idempotency_key text not null check(char_length(idempotency_key) between 8 and 160),
 order_id uuid not null,
 operation text not null check(operation in ('create','add_items')),
 created_at timestamptz not null default now(),
 primary key(restaurant_id,idempotency_key),
 foreign key(restaurant_id,order_id) references public.restaurant_orders(restaurant_id,id) on delete restrict
);
alter table public.billing_order_idempotency enable row level security;
revoke all on public.billing_order_idempotency from public,anon,authenticated;

create unique index if not exists restaurant_orders_billing_reference_uidx
 on public.restaurant_orders(restaurant_id,billing_reference) where billing_reference is not null;

create or replace function public.create_billing_order(
 p_restaurant_id uuid,p_order_type text,p_table_id uuid,p_customer_id uuid,
 p_customer_name text,p_customer_phone text,p_notes text,p_items jsonb,p_idempotency_key text
) returns uuid language plpgsql security definer set search_path='' as $$
declare v_user uuid:=auth.uid();v_order uuid;v_item jsonb;v_menu public.menu_items%rowtype;v_qty integer;v_sub bigint:=0;v_source text;
begin
 if v_user is null then raise exception 'Authentication required' using errcode='28000'; end if;
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_order_type not in ('dine_in','delivery','takeaway','counter') then raise exception 'Invalid order type' using errcode='22023'; end if;
 if p_idempotency_key is null or char_length(p_idempotency_key) not between 8 and 160 then raise exception 'A valid order reference is required' using errcode='22023'; end if;
 select order_id into v_order from public.billing_order_idempotency where restaurant_id=p_restaurant_id and idempotency_key=p_idempotency_key;
 if v_order is not null then return v_order; end if;
 if p_order_type='dine_in' then
  if p_table_id is null or not exists(select 1 from public.dining_tables where id=p_table_id and restaurant_id=p_restaurant_id and status='available') then raise exception 'Select an available table for dine-in' using errcode='55000'; end if;
 elsif p_table_id is not null then raise exception 'Only dine-in orders can use a table' using errcode='22023'; end if;
 if p_customer_id is not null and not exists(select 1 from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active) then raise exception 'Customer not found' using errcode='P0002'; end if;
 if jsonb_typeof(p_items)<>'array' or jsonb_array_length(p_items) not between 1 and 100 then raise exception 'Add one or more valid items' using errcode='22023'; end if;
 for v_item in select value from jsonb_array_elements(p_items) loop
  if coalesce(v_item->>'menu_item_id','') !~* '^[0-9a-f-]{36}
 or coalesce(v_item->>'quantity','') !~ '^[1-9][0-9]{0,2}$' then
 then raise exception 'Invalid order item or quantity' using errcode='22023'; end if;
  v_qty:=(v_item->>'quantity')::integer;
  select * into v_menu from public.menu_items where id=(v_item->>'menu_item_id')::uuid and restaurant_id=p_restaurant_id and is_available=true;
  if not found then raise exception 'A selected menu item is unavailable' using errcode='55000'; end if;
  v_sub:=v_sub+v_menu.price_paise::bigint*v_qty;
  if v_sub>100000000 then raise exception 'Order total exceeds the allowed limit' using errcode='22003'; end if;
 end loop;
 v_source:=case p_order_type when 'delivery' then 'delivery' when 'takeaway' then 'takeaway' when 'counter' then 'counter' else 'billing' end;
 insert into public.restaurant_orders(restaurant_id,created_by,cashier_user_id,table_id,order_type,source,status,guest_count,customer_id,customer_name,customer_phone,notes,subtotal_paise,discount_paise,tax_paise,total_paise,tax_mode,tax_rate,billing_reference,submitted_at)
 values(p_restaurant_id,v_user,v_user,p_table_id,p_order_type,v_source,'submitted',1,p_customer_id,left(coalesce(p_customer_name,''),120),left(coalesce(p_customer_phone,''),20),left(coalesce(p_notes,''),1000),v_sub::integer,0,0,v_sub::integer,'none',0,p_idempotency_key,now())
 returning id into v_order;
 for v_item in select value from jsonb_array_elements(p_items) loop
  v_qty:=(v_item->>'quantity')::integer;
  select * into v_menu from public.menu_items where id=(v_item->>'menu_item_id')::uuid and restaurant_id=p_restaurant_id and is_available=true;
  insert into public.restaurant_order_items(restaurant_id,order_id,menu_item_id,item_name,quantity,unit_price_paise,options,special_instructions)
  values(p_restaurant_id,v_order,v_menu.id,v_menu.name,v_qty,v_menu.price_paise,'[]'::jsonb,left(coalesce(v_item->>'special_instructions',''),500));
 end loop;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,v_order,'new','Main');
 if p_table_id is not null then update public.dining_tables set status='occupied',updated_at=now() where id=p_table_id and restaurant_id=p_restaurant_id; end if;
 insert into public.billing_order_idempotency(restaurant_id,idempotency_key,order_id,operation) values(p_restaurant_id,p_idempotency_key,v_order,'create');
 return v_order;
exception when unique_violation then
 select order_id into v_order from public.billing_order_idempotency where restaurant_id=p_restaurant_id and idempotency_key=p_idempotency_key;
 if v_order is not null then return v_order; end if;
 raise;
end $$;
revoke all on function public.create_billing_order(uuid,text,uuid,uuid,text,text,text,jsonb,text) from public,anon;
grant execute on function public.create_billing_order(uuid,text,uuid,uuid,text,text,text,jsonb,text) to authenticated;

create or replace function public.add_items_to_billing_order(
 p_restaurant_id uuid,p_order_id uuid,p_items jsonb,p_idempotency_key text
) returns void language plpgsql security definer set search_path='' as $$
declare v_order public.restaurant_orders%rowtype;v_item jsonb;v_menu public.menu_items%rowtype;v_qty integer;
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_idempotency_key is null or char_length(p_idempotency_key) not between 8 and 160 then raise exception 'A valid update reference is required' using errcode='22023'; end if;
 select * into v_order from public.restaurant_orders where id=p_order_id and restaurant_id=p_restaurant_id for update;
 if not found or v_order.status in ('completed','cancelled','voided') then raise exception 'Only open bills can be edited' using errcode='55000'; end if;
 if exists(select 1 from public.billing_order_idempotency where restaurant_id=p_restaurant_id and idempotency_key=p_idempotency_key) then return; end if;
 if jsonb_typeof(p_items)<>'array' or jsonb_array_length(p_items) not between 1 and 100 then raise exception 'Add one or more items' using errcode='22023'; end if;
 for v_item in select value from jsonb_array_elements(p_items) loop
  if coalesce(v_item->>'menu_item_id','') !~* '^[0-9a-f-]{36}
 or coalesce(v_item->>'quantity','') !~ '^[1-9][0-9]{0,2}$' then
 then raise exception 'Invalid order item' using errcode='22023'; end if;
  v_qty:=(v_item->>'quantity')::integer;
  select * into v_menu from public.menu_items where id=(v_item->>'menu_item_id')::uuid and restaurant_id=p_restaurant_id and is_available=true;
  if not found then raise exception 'A selected menu item is unavailable' using errcode='55000'; end if;
  insert into public.restaurant_order_items(restaurant_id,order_id,menu_item_id,item_name,quantity,unit_price_paise,options,special_instructions)
  values(p_restaurant_id,p_order_id,v_menu.id,v_menu.name,v_qty,v_menu.price_paise,'[]'::jsonb,left(coalesce(v_item->>'special_instructions',''),500));
 end loop;
 update public.restaurant_orders set subtotal_paise=(select coalesce(sum(quantity*unit_price_paise),0)::integer from public.restaurant_order_items where restaurant_id=p_restaurant_id and order_id=p_order_id and status<>'cancelled'),updated_at=now()
 where id=p_order_id and restaurant_id=p_restaurant_id;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,p_order_id,'new','Main');
end $$;
revoke all on function public.add_items_to_billing_order(uuid,uuid,jsonb,text) from public,anon;
grant execute on function public.add_items_to_billing_order(uuid,uuid,jsonb,text) to authenticated;

create or replace function public.record_billing_customer_credit(
 p_restaurant_id uuid,p_customer_id uuid,p_amount_paise bigint,p_entry_type text,p_reference text,p_description text default ''
) returns jsonb language plpgsql security definer set search_path='' as $$
declare v_customer public.billing_customers%rowtype;v_outstanding bigint;v_user uuid:=auth.uid();v_entry uuid;
begin
 if v_user is null or not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_amount_paise is null or p_amount_paise<=0 or p_entry_type not in ('charge','payment','advance','refund','adjustment') then raise exception 'Invalid customer ledger entry' using errcode='22023'; end if;
 select * into v_customer from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active for update;
 if not found then raise exception 'Customer not found' using errcode='P0002'; end if;
 select coalesce(sum(amount_paise),0) into v_outstanding from public.billing_customer_ledger where restaurant_id=p_restaurant_id and customer_id=p_customer_id;
 if p_entry_type='charge' and v_outstanding+p_amount_paise>v_customer.credit_limit_paise then raise exception 'Customer credit limit would be exceeded' using errcode='22023'; end if;
 insert into public.billing_customer_ledger(restaurant_id,customer_id,entry_type,amount_paise,reference,description,created_by)
 values(p_restaurant_id,p_customer_id,p_entry_type,case when p_entry_type in ('charge') then p_amount_paise else -p_amount_paise end,left(coalesce(p_reference,''),160),left(coalesce(p_description,''),500),v_user) returning id into v_entry;
 select coalesce(sum(amount_paise),0) into v_outstanding from public.billing_customer_ledger where restaurant_id=p_restaurant_id and customer_id=p_customer_id;
 return jsonb_build_object('entry_id',v_entry,'outstanding_paise',v_outstanding,'credit_limit_paise',v_customer.credit_limit_paise,'available_credit_paise',greatest(0,v_customer.credit_limit_paise-v_outstanding));
end $$;
revoke all on function public.record_billing_customer_credit(uuid,uuid,bigint,text,text,text) from public,anon;
grant execute on function public.record_billing_customer_credit(uuid,uuid,bigint,text,text,text) to authenticated;

create or replace function public.adjust_billing_customer_wallet(
 p_restaurant_id uuid,p_customer_id uuid,p_amount_paise bigint,p_type text,p_reference text
) returns bigint language plpgsql security definer set search_path='' as $$
declare v_customer public.billing_customers%rowtype;v_new bigint;v_user uuid:=auth.uid();
begin
 if v_user is null or not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_amount_paise is null or p_amount_paise<=0 or p_type not in ('top_up','payment','refund','adjustment') then raise exception 'Invalid wallet transaction' using errcode='22023'; end if;
 select * into v_customer from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active for update;
 if not found then raise exception 'Customer not found' using errcode='P0002'; end if;
 v_new:=v_customer.wallet_balance_paise+case when p_type in ('top_up','refund') then p_amount_paise else -p_amount_paise end;
 if v_new<0 then raise exception 'Insufficient wallet balance' using errcode='22023'; end if;
 update public.billing_customers set wallet_balance_paise=v_new,updated_at=now() where id=p_customer_id and restaurant_id=p_restaurant_id;
 insert into public.billing_customer_wallet_transactions(restaurant_id,customer_id,amount_paise,transaction_type,reference,created_by)
 values(p_restaurant_id,p_customer_id,case when p_type in ('top_up','refund') then p_amount_paise else -p_amount_paise end,p_type,left(coalesce(p_reference,''),160),v_user);
 return v_new;
end $$;
revoke all on function public.adjust_billing_customer_wallet(uuid,uuid,bigint,text,text) from public,anon;
grant execute on function public.adjust_billing_customer_wallet(uuid,uuid,bigint,text,text) to authenticated;

create or replace function public.adjust_billing_customer_loyalty(
 p_restaurant_id uuid,p_customer_id uuid,p_points bigint,p_type text,p_reference text
) returns bigint language plpgsql security definer set search_path='' as $$
declare v_customer public.billing_customers%rowtype;v_new bigint;v_user uuid:=auth.uid();
begin
 if v_user is null or not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_points is null or p_points<=0 or p_type not in ('earn','redeem','adjustment','expire') then raise exception 'Invalid loyalty transaction' using errcode='22023'; end if;
 select * into v_customer from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active for update;
 if not found then raise exception 'Customer not found' using errcode='P0002'; end if;
 v_new:=v_customer.loyalty_points+case when p_type='earn' then p_points else -p_points end;
 if v_new<0 then raise exception 'Insufficient loyalty points' using errcode='22023'; end if;
 update public.billing_customers set loyalty_points=v_new,updated_at=now() where id=p_customer_id and restaurant_id=p_restaurant_id;
 insert into public.billing_loyalty_transactions(restaurant_id,customer_id,points,transaction_type,reference,created_by)
 values(p_restaurant_id,p_customer_id,case when p_type='earn' then p_points else -p_points end,p_type,left(coalesce(p_reference,''),160),v_user);
 return v_new;
end $$;
revoke all on function public.adjust_billing_customer_loyalty(uuid,uuid,bigint,text,text) from public,anon;
grant execute on function public.adjust_billing_customer_loyalty(uuid,uuid,bigint,text,text) to authenticated;

commit;
notify pgrst
 then
  raise exception 'Invalid order item or quantity' using errcode='22023'; end if;
  v_qty:=(v_item->>'quantity')::integer;
  select * into v_menu from public.menu_items where id=(v_item->>'menu_item_id')::uuid and restaurant_id=p_restaurant_id and is_available=true;
  if not found then raise exception 'A selected menu item is unavailable' using errcode='55000'; end if;
  v_sub:=v_sub+v_menu.price_paise::bigint*v_qty;
  if v_sub>100000000 then raise exception 'Order total exceeds the allowed limit' using errcode='22003'; end if;
 end loop;
 v_source:=case p_order_type when 'delivery' then 'delivery' when 'takeaway' then 'takeaway' when 'counter' then 'counter' else 'billing' end;
 insert into public.restaurant_orders(restaurant_id,created_by,cashier_user_id,table_id,order_type,source,status,guest_count,customer_id,customer_name,customer_phone,notes,subtotal_paise,discount_paise,tax_paise,total_paise,tax_mode,tax_rate,billing_reference,submitted_at)
 values(p_restaurant_id,v_user,v_user,p_table_id,p_order_type,v_source,'submitted',1,p_customer_id,left(coalesce(p_customer_name,''),120),left(coalesce(p_customer_phone,''),20),left(coalesce(p_notes,''),1000),v_sub::integer,0,0,v_sub::integer,'none',0,p_idempotency_key,now())
 returning id into v_order;
 for v_item in select value from jsonb_array_elements(p_items) loop
  v_qty:=(v_item->>'quantity')::integer;
  select * into v_menu from public.menu_items where id=(v_item->>'menu_item_id')::uuid and restaurant_id=p_restaurant_id and is_available=true;
  insert into public.restaurant_order_items(restaurant_id,order_id,menu_item_id,item_name,quantity,unit_price_paise,options,special_instructions)
  values(p_restaurant_id,v_order,v_menu.id,v_menu.name,v_qty,v_menu.price_paise,'[]'::jsonb,left(coalesce(v_item->>'special_instructions',''),500));
 end loop;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,v_order,'new','Main');
 if p_table_id is not null then update public.dining_tables set status='occupied',updated_at=now() where id=p_table_id and restaurant_id=p_restaurant_id; end if;
 insert into public.billing_order_idempotency(restaurant_id,idempotency_key,order_id,operation) values(p_restaurant_id,p_idempotency_key,v_order,'create');
 return v_order;
exception when unique_violation then
 select order_id into v_order from public.billing_order_idempotency where restaurant_id=p_restaurant_id and idempotency_key=p_idempotency_key;
 if v_order is not null then return v_order; end if;
 raise;
end $$;
revoke all on function public.create_billing_order(uuid,text,uuid,uuid,text,text,text,jsonb,text) from public,anon;
grant execute on function public.create_billing_order(uuid,text,uuid,uuid,text,text,text,jsonb,text) to authenticated;

create or replace function public.add_items_to_billing_order(
 p_restaurant_id uuid,p_order_id uuid,p_items jsonb,p_idempotency_key text
) returns void language plpgsql security definer set search_path='' as $$
declare v_order public.restaurant_orders%rowtype;v_item jsonb;v_menu public.menu_items%rowtype;v_qty integer;
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_idempotency_key is null or char_length(p_idempotency_key) not between 8 and 160 then raise exception 'A valid update reference is required' using errcode='22023'; end if;
 select * into v_order from public.restaurant_orders where id=p_order_id and restaurant_id=p_restaurant_id for update;
 if not found or v_order.status in ('completed','cancelled','voided') then raise exception 'Only open bills can be edited' using errcode='55000'; end if;
 if exists(select 1 from public.billing_order_idempotency where restaurant_id=p_restaurant_id and idempotency_key=p_idempotency_key) then return; end if;
 if jsonb_typeof(p_items)<>'array' or jsonb_array_length(p_items) not between 1 and 100 then raise exception 'Add one or more items' using errcode='22023'; end if;
 for v_item in select value from jsonb_array_elements(p_items) loop
  if coalesce(v_item->>'menu_item_id','') !~* '^[0-9a-f-]{36}
 or coalesce(v_item->>'quantity','') !~ '^[1-9][0-9]{0,2}$' then
 then raise exception 'Invalid order item' using errcode='22023'; end if;
  v_qty:=(v_item->>'quantity')::integer;
  select * into v_menu from public.menu_items where id=(v_item->>'menu_item_id')::uuid and restaurant_id=p_restaurant_id and is_available=true;
  if not found then raise exception 'A selected menu item is unavailable' using errcode='55000'; end if;
  insert into public.restaurant_order_items(restaurant_id,order_id,menu_item_id,item_name,quantity,unit_price_paise,options,special_instructions)
  values(p_restaurant_id,p_order_id,v_menu.id,v_menu.name,v_qty,v_menu.price_paise,'[]'::jsonb,left(coalesce(v_item->>'special_instructions',''),500));
 end loop;
 update public.restaurant_orders set subtotal_paise=(select coalesce(sum(quantity*unit_price_paise),0)::integer from public.restaurant_order_items where restaurant_id=p_restaurant_id and order_id=p_order_id and status<>'cancelled'),updated_at=now()
 where id=p_order_id and restaurant_id=p_restaurant_id;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,p_order_id,'new','Main');
end $$;
revoke all on function public.add_items_to_billing_order(uuid,uuid,jsonb,text) from public,anon;
grant execute on function public.add_items_to_billing_order(uuid,uuid,jsonb,text) to authenticated;

create or replace function public.record_billing_customer_credit(
 p_restaurant_id uuid,p_customer_id uuid,p_amount_paise bigint,p_entry_type text,p_reference text,p_description text default ''
) returns jsonb language plpgsql security definer set search_path='' as $$
declare v_customer public.billing_customers%rowtype;v_outstanding bigint;v_user uuid:=auth.uid();v_entry uuid;
begin
 if v_user is null or not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_amount_paise is null or p_amount_paise<=0 or p_entry_type not in ('charge','payment','advance','refund','adjustment') then raise exception 'Invalid customer ledger entry' using errcode='22023'; end if;
 select * into v_customer from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active for update;
 if not found then raise exception 'Customer not found' using errcode='P0002'; end if;
 select coalesce(sum(amount_paise),0) into v_outstanding from public.billing_customer_ledger where restaurant_id=p_restaurant_id and customer_id=p_customer_id;
 if p_entry_type='charge' and v_outstanding+p_amount_paise>v_customer.credit_limit_paise then raise exception 'Customer credit limit would be exceeded' using errcode='22023'; end if;
 insert into public.billing_customer_ledger(restaurant_id,customer_id,entry_type,amount_paise,reference,description,created_by)
 values(p_restaurant_id,p_customer_id,p_entry_type,case when p_entry_type in ('charge') then p_amount_paise else -p_amount_paise end,left(coalesce(p_reference,''),160),left(coalesce(p_description,''),500),v_user) returning id into v_entry;
 select coalesce(sum(amount_paise),0) into v_outstanding from public.billing_customer_ledger where restaurant_id=p_restaurant_id and customer_id=p_customer_id;
 return jsonb_build_object('entry_id',v_entry,'outstanding_paise',v_outstanding,'credit_limit_paise',v_customer.credit_limit_paise,'available_credit_paise',greatest(0,v_customer.credit_limit_paise-v_outstanding));
end $$;
revoke all on function public.record_billing_customer_credit(uuid,uuid,bigint,text,text,text) from public,anon;
grant execute on function public.record_billing_customer_credit(uuid,uuid,bigint,text,text,text) to authenticated;

create or replace function public.adjust_billing_customer_wallet(
 p_restaurant_id uuid,p_customer_id uuid,p_amount_paise bigint,p_type text,p_reference text
) returns bigint language plpgsql security definer set search_path='' as $$
declare v_customer public.billing_customers%rowtype;v_new bigint;v_user uuid:=auth.uid();
begin
 if v_user is null or not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_amount_paise is null or p_amount_paise<=0 or p_type not in ('top_up','payment','refund','adjustment') then raise exception 'Invalid wallet transaction' using errcode='22023'; end if;
 select * into v_customer from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active for update;
 if not found then raise exception 'Customer not found' using errcode='P0002'; end if;
 v_new:=v_customer.wallet_balance_paise+case when p_type in ('top_up','refund') then p_amount_paise else -p_amount_paise end;
 if v_new<0 then raise exception 'Insufficient wallet balance' using errcode='22023'; end if;
 update public.billing_customers set wallet_balance_paise=v_new,updated_at=now() where id=p_customer_id and restaurant_id=p_restaurant_id;
 insert into public.billing_customer_wallet_transactions(restaurant_id,customer_id,amount_paise,transaction_type,reference,created_by)
 values(p_restaurant_id,p_customer_id,case when p_type in ('top_up','refund') then p_amount_paise else -p_amount_paise end,p_type,left(coalesce(p_reference,''),160),v_user);
 return v_new;
end $$;
revoke all on function public.adjust_billing_customer_wallet(uuid,uuid,bigint,text,text) from public,anon;
grant execute on function public.adjust_billing_customer_wallet(uuid,uuid,bigint,text,text) to authenticated;

create or replace function public.adjust_billing_customer_loyalty(
 p_restaurant_id uuid,p_customer_id uuid,p_points bigint,p_type text,p_reference text
) returns bigint language plpgsql security definer set search_path='' as $$
declare v_customer public.billing_customers%rowtype;v_new bigint;v_user uuid:=auth.uid();
begin
 if v_user is null or not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_points is null or p_points<=0 or p_type not in ('earn','redeem','adjustment','expire') then raise exception 'Invalid loyalty transaction' using errcode='22023'; end if;
 select * into v_customer from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active for update;
 if not found then raise exception 'Customer not found' using errcode='P0002'; end if;
 v_new:=v_customer.loyalty_points+case when p_type='earn' then p_points else -p_points end;
 if v_new<0 then raise exception 'Insufficient loyalty points' using errcode='22023'; end if;
 update public.billing_customers set loyalty_points=v_new,updated_at=now() where id=p_customer_id and restaurant_id=p_restaurant_id;
 insert into public.billing_loyalty_transactions(restaurant_id,customer_id,points,transaction_type,reference,created_by)
 values(p_restaurant_id,p_customer_id,case when p_type='earn' then p_points else -p_points end,p_type,left(coalesce(p_reference,''),160),v_user);
 return v_new;
end $$;
revoke all on function public.adjust_billing_customer_loyalty(uuid,uuid,bigint,text,text) from public,anon;
grant execute on function public.adjust_billing_customer_loyalty(uuid,uuid,bigint,text,text) to authenticated;

commit;
notify pgrst

   or coalesce(v_item->>'price_paise','') !~ '^[0-9]{1,9} using errcode='22023'; end if;
 end loop;
 if p_table_id is not null and not exists(select 1 from public.dining_tables where id=p_table_id and restaurant_id=p_restaurant_id) then raise exception 'Table not found' using errcode='P0002'; end if;
 if p_customer_id is not null and not exists(select 1 from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active) then raise exception 'Customer not found' using errcode='P0002'; end if;
 insert into public.billing_saved_bills(id,restaurant_id,created_by,customer_id,bill_name,order_type,table_id,customer_name,customer_phone,notes,items,state,updated_at)
 values(v_id,p_restaurant_id,v_user,p_customer_id,left(coalesce(nullif(trim(p_bill_name),''),'Held bill'),120),p_order_type,p_table_id,left(coalesce(p_customer_name,''),120),left(coalesce(p_customer_phone,''),20),left(coalesce(p_notes,''),1000),p_items,p_state,now())
 on conflict(id) do update set customer_id=excluded.customer_id,bill_name=excluded.bill_name,order_type=excluded.order_type,table_id=excluded.table_id,customer_name=excluded.customer_name,customer_phone=excluded.customer_phone,notes=excluded.notes,items=excluded.items,state=excluded.state,updated_at=now()
 where billing_saved_bills.restaurant_id=p_restaurant_id and billing_saved_bills.created_by=v_user;
 if not found then raise exception 'Saved bill not found or not owned by this cashier' using errcode='42501'; end if;
 return v_id;
end $$;
revoke all on function public.save_billing_bill(uuid,uuid,text,text,uuid,uuid,text,text,text,jsonb,text) from public,anon;
grant execute on function public.save_billing_bill(uuid,uuid,text,text,uuid,uuid,text,text,text,jsonb,text) to authenticated;

create or replace function public.transfer_billing_order(p_restaurant_id uuid,p_order_id uuid,p_target_table_id uuid,p_target_cashier_id uuid default null)
returns void language plpgsql security definer set search_path='' as $$
declare v_order public.restaurant_orders%rowtype;
begin
 if auth.uid() is null then raise exception 'Authentication required' using errcode='28000'; end if;
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then raise exception 'Manager approval required to transfer bills' using errcode='42501'; end if;
 select * into v_order from public.restaurant_orders where id=p_order_id and restaurant_id=p_restaurant_id for update;
 if not found or v_order.status in ('completed','cancelled','voided') then raise exception 'Only open orders can be transferred' using errcode='55000'; end if;
 if p_target_table_id is not null and not exists(select 1 from public.dining_tables where id=p_target_table_id and restaurant_id=p_restaurant_id and status in ('available','occupied')) then raise exception 'Target table is unavailable' using errcode='55000'; end if;
 if p_target_cashier_id is not null and not exists(select 1 from public.restaurant_memberships where restaurant_id=p_restaurant_id and user_id=p_target_cashier_id and status='active' and role in ('owner','manager','cashier')) then raise exception 'Target cashier is not an active billing user' using errcode='22023'; end if;
 update public.restaurant_orders set table_id=p_target_table_id,cashier_user_id=coalesce(p_target_cashier_id,cashier_user_id),updated_at=now()
 where id=p_order_id and restaurant_id=p_restaurant_id;
 if p_target_table_id is not null then update public.dining_tables set status='occupied',updated_at=now() where id=p_target_table_id and restaurant_id=p_restaurant_id; end if;
end $$;
revoke all on function public.transfer_billing_order(uuid,uuid,uuid,uuid) from public,anon;
grant execute on function public.transfer_billing_order(uuid,uuid,uuid,uuid) to authenticated;

create or replace function public.set_billing_order_customer(p_restaurant_id uuid,p_order_id uuid,p_customer_id uuid,p_customer_name text,p_customer_phone text)
returns void language plpgsql security definer set search_path='' as $$
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if not exists(select 1 from public.restaurant_orders where id=p_order_id and restaurant_id=p_restaurant_id and status not in ('completed','cancelled','voided')) then raise exception 'Only open orders can be changed' using errcode='55000'; end if;
 if p_customer_id is not null and not exists(select 1 from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active) then raise exception 'Customer not found' using errcode='P0002'; end if;
 update public.restaurant_orders set customer_id=p_customer_id,customer_name=left(coalesce(p_customer_name,''),120),customer_phone=left(coalesce(p_customer_phone,''),20),updated_at=now()
 where id=p_order_id and restaurant_id=p_restaurant_id;
end $$;
revoke all on function public.set_billing_order_customer(uuid,uuid,uuid,text,text) from public,anon;
grant execute on function public.set_billing_order_customer(uuid,uuid,uuid,text,text) to authenticated;


create or replace function public.update_billing_order_item(
 p_restaurant_id uuid,p_order_item_id uuid,p_quantity integer,p_special_instructions text,p_cancel boolean default false
) returns void language plpgsql security definer set search_path='' as $$
declare v_order_id uuid; v_status text;
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 select order_id,status into v_order_id,v_status from public.restaurant_order_items
 where id=p_order_item_id and restaurant_id=p_restaurant_id for update;
 if not found then raise exception 'Order item not found' using errcode='P0002'; end if;
 if not exists(select 1 from public.restaurant_orders where id=v_order_id and restaurant_id=p_restaurant_id and status not in ('completed','cancelled','voided')) then raise exception 'Only open orders can be edited' using errcode='55000'; end if;
 if p_cancel then
  update public.restaurant_order_items set status='cancelled',updated_at=now() where id=p_order_item_id and restaurant_id=p_restaurant_id;
 elsif p_quantity between 1 and 999 then
  update public.restaurant_order_items set quantity=p_quantity,special_instructions=left(coalesce(p_special_instructions,''),500),updated_at=now()
   where id=p_order_item_id and restaurant_id=p_restaurant_id;
 else raise exception 'Quantity must be between 1 and 999' using errcode='22023';
 end if;
 update public.restaurant_orders set subtotal_paise=(select coalesce(sum(quantity*unit_price_paise),0)::integer from public.restaurant_order_items where restaurant_id=p_restaurant_id and order_id=v_order_id and status<>'cancelled'),updated_at=now()
 where id=v_order_id and restaurant_id=p_restaurant_id;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,v_order_id,'new','Main');
end $$;
revoke all on function public.update_billing_order_item(uuid,uuid,integer,text,boolean) from public,anon;
grant execute on function public.update_billing_order_item(uuid,uuid,integer,text,boolean) to authenticated;

create or replace function public.cancel_billing_order(p_restaurant_id uuid,p_order_id uuid,p_reason text)
returns void language plpgsql security definer set search_path='' as $$
declare v_table uuid;
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 select table_id into v_table from public.restaurant_orders where id=p_order_id and restaurant_id=p_restaurant_id and status not in ('completed','cancelled','voided') for update;
 if not found then raise exception 'Order cannot be cancelled' using errcode='55000'; end if;
 update public.restaurant_order_items set status='cancelled',updated_at=now() where restaurant_id=p_restaurant_id and order_id=p_order_id and status<>'cancelled';
 update public.kitchen_tickets set status='cancelled',updated_at=now() where restaurant_id=p_restaurant_id and order_id=p_order_id;
 update public.restaurant_orders set status='cancelled',notes=concat_ws(E'\\n',nullif(notes,''),'Cancellation: '||left(coalesce(p_reason,'No reason supplied'),300)),updated_at=now()
 where id=p_order_id and restaurant_id=p_restaurant_id;
 if v_table is not null and not exists(select 1 from public.restaurant_orders where restaurant_id=p_restaurant_id and table_id=v_table and id<>p_order_id and status not in ('completed','cancelled','voided')) then
  update public.dining_tables set status='available',updated_at=now() where id=v_table and restaurant_id=p_restaurant_id;
 end if;
end $$;
revoke all on function public.cancel_billing_order(uuid,uuid,text) from public,anon;
grant execute on function public.cancel_billing_order(uuid,uuid,text) to authenticated;

create or replace function public.merge_billing_orders(p_restaurant_id uuid,p_target_order_id uuid,p_source_order_id uuid)
returns void language plpgsql security definer set search_path='' as $$
declare v_target public.restaurant_orders%rowtype; v_source public.restaurant_orders%rowtype;
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then raise exception 'Manager approval required to merge bills' using errcode='42501'; end if;
 if p_target_order_id=p_source_order_id then raise exception 'Choose two different bills' using errcode='22023'; end if;
 select * into v_target from public.restaurant_orders where id=p_target_order_id and restaurant_id=p_restaurant_id for update;
 select * into v_source from public.restaurant_orders where id=p_source_order_id and restaurant_id=p_restaurant_id for update;
 if v_target.id is null or v_source.id is null or v_target.status in ('completed','cancelled','voided') or v_source.status in ('completed','cancelled','voided') then raise exception 'Only open bills can be merged' using errcode='55000'; end if;
 update public.restaurant_order_items set order_id=p_target_order_id,updated_at=now() where restaurant_id=p_restaurant_id and order_id=p_source_order_id;
 update public.kitchen_tickets set status='cancelled',updated_at=now() where restaurant_id=p_restaurant_id and order_id=p_source_order_id;
 update public.restaurant_orders set status='cancelled',notes=concat_ws(E'\\n',nullif(notes,''),'Merged into order '||v_target.order_number),updated_at=now()
 where id=p_source_order_id and restaurant_id=p_restaurant_id;
 update public.restaurant_orders set subtotal_paise=(select coalesce(sum(quantity*unit_price_paise),0)::integer from public.restaurant_order_items where restaurant_id=p_restaurant_id and order_id=p_target_order_id and status<>'cancelled'),updated_at=now()
 where id=p_target_order_id and restaurant_id=p_restaurant_id;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,p_target_order_id,'new','Main');
end $$;
revoke all on function public.merge_billing_orders(uuid,uuid,uuid) from public,anon;
grant execute on function public.merge_billing_orders(uuid,uuid,uuid) to authenticated;

create or replace function public.reopen_billing_order(p_restaurant_id uuid,p_order_id uuid)
returns void language plpgsql security definer set search_path='' as $$
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then raise exception 'Only an owner or manager may reopen a bill' using errcode='42501'; end if;
 perform 1 from public.restaurant_orders where id=p_order_id and restaurant_id=p_restaurant_id and status='completed' for update;
 if not found then raise exception 'Only completed bills can be reopened' using errcode='55000'; end if;
 if exists(select 1 from public.payment_transactions where restaurant_id=p_restaurant_id and order_id=p_order_id and status in ('paid','partially_refunded')) then
  raise exception 'This bill has recorded payments. Process a controlled refund or adjustment before reopening.' using errcode='55000';
 end if;
 update public.restaurant_orders set status='submitted',updated_at=now() where id=p_order_id and restaurant_id=p_restaurant_id;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,p_order_id,'new','Main');
end $$;
revoke all on function public.reopen_billing_order(uuid,uuid) from public,anon;
grant execute on function public.reopen_billing_order(uuid,uuid) to authenticated;

create or replace function public.split_billing_order(p_restaurant_id uuid,p_source_order_id uuid,p_item_quantities jsonb)
returns uuid language plpgsql security definer set search_path='' as $$
declare v_source public.restaurant_orders%rowtype; v_new uuid; v_line record; v_item public.restaurant_order_items%rowtype; v_quantity integer; v_sub bigint:=0;
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then raise exception 'Manager approval required to split bills' using errcode='42501'; end if;
 if jsonb_typeof(p_item_quantities)<>'array' or jsonb_array_length(p_item_quantities)=0 then raise exception 'Select items to move to the new bill' using errcode='22023'; end if;
 select * into v_source from public.restaurant_orders where id=p_source_order_id and restaurant_id=p_restaurant_id for update;
 if not found or v_source.status in ('completed','cancelled','voided') then raise exception 'Only open bills can be split' using errcode='55000'; end if;
 insert into public.restaurant_orders(restaurant_id,table_id,source,status,guest_count,customer_name,customer_id,customer_phone,notes,subtotal_paise,discount_paise,tax_paise,total_paise,tax_mode,tax_rate,created_by,assigned_to,order_type)
 values(v_source.restaurant_id,v_source.table_id,v_source.source,'submitted',v_source.guest_count,v_source.customer_name,v_source.customer_id,v_source.customer_phone,'Split from order '||v_source.order_number,0,0,0,0,'none',0,auth.uid(),v_source.assigned_to,v_source.order_type)
 returning id into v_new;
 for v_line in select value from jsonb_array_elements(p_item_quantities) loop
  if coalesce(v_line.value->>'item_id','') !~* '^[0-9a-f-]{36}
 or coalesce(v_line.value->>'quantity','') !~ '^[1-9][0-9]{0,2}$' then
 then raise exception 'Invalid split item' using errcode='22023'; end if;
  v_quantity:=(v_line.value->>'quantity')::integer;
  select * into v_item from public.restaurant_order_items where id=(v_line.value->>'item_id')::uuid and restaurant_id=p_restaurant_id and order_id=p_source_order_id and status<>'cancelled' for update;
  if not found or v_quantity>v_item.quantity then raise exception 'Split quantity exceeds the remaining item quantity' using errcode='22023'; end if;
  insert into public.restaurant_order_items(restaurant_id,order_id,menu_item_id,item_name,quantity,unit_price_paise,options,special_instructions,status)
  values(p_restaurant_id,v_new,v_item.menu_item_id,v_item.item_name,v_quantity,v_item.unit_price_paise,v_item.options,v_item.special_instructions,'pending');
  if v_quantity=v_item.quantity then update public.restaurant_order_items set status='cancelled',updated_at=now() where id=v_item.id and restaurant_id=p_restaurant_id;
  else update public.restaurant_order_items set quantity=quantity-v_quantity,updated_at=now() where id=v_item.id and restaurant_id=p_restaurant_id; end if;
 end loop;
 select coalesce(sum(quantity*unit_price_paise),0)::bigint into v_sub from public.restaurant_order_items where restaurant_id=p_restaurant_id and order_id=v_new and status<>'cancelled';
 if v_sub=0 then raise exception 'No billable items were split' using errcode='22023'; end if;
 update public.restaurant_orders set subtotal_paise=v_sub::integer,total_paise=v_sub::integer where id=v_new and restaurant_id=p_restaurant_id;
 update public.restaurant_orders set subtotal_paise=(select coalesce(sum(quantity*unit_price_paise),0)::integer from public.restaurant_order_items where restaurant_id=p_restaurant_id and order_id=p_source_order_id and status<>'cancelled'),updated_at=now()
 where id=p_source_order_id and restaurant_id=p_restaurant_id;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,v_new,'new','Main');
 return v_new;
end $$;
revoke all on function public.split_billing_order(uuid,uuid,jsonb) from public,anon;
grant execute on function public.split_billing_order(uuid,uuid,jsonb) to authenticated;


create table if not exists public.billing_order_idempotency (
 restaurant_id uuid not null references public.restaurants(id) on delete restrict,
 idempotency_key text not null check(char_length(idempotency_key) between 8 and 160),
 order_id uuid not null,
 operation text not null check(operation in ('create','add_items')),
 created_at timestamptz not null default now(),
 primary key(restaurant_id,idempotency_key),
 foreign key(restaurant_id,order_id) references public.restaurant_orders(restaurant_id,id) on delete restrict
);
alter table public.billing_order_idempotency enable row level security;
revoke all on public.billing_order_idempotency from public,anon,authenticated;

create unique index if not exists restaurant_orders_billing_reference_uidx
 on public.restaurant_orders(restaurant_id,billing_reference) where billing_reference is not null;

create or replace function public.create_billing_order(
 p_restaurant_id uuid,p_order_type text,p_table_id uuid,p_customer_id uuid,
 p_customer_name text,p_customer_phone text,p_notes text,p_items jsonb,p_idempotency_key text
) returns uuid language plpgsql security definer set search_path='' as $$
declare v_user uuid:=auth.uid();v_order uuid;v_item jsonb;v_menu public.menu_items%rowtype;v_qty integer;v_sub bigint:=0;v_source text;
begin
 if v_user is null then raise exception 'Authentication required' using errcode='28000'; end if;
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_order_type not in ('dine_in','delivery','takeaway','counter') then raise exception 'Invalid order type' using errcode='22023'; end if;
 if p_idempotency_key is null or char_length(p_idempotency_key) not between 8 and 160 then raise exception 'A valid order reference is required' using errcode='22023'; end if;
 select order_id into v_order from public.billing_order_idempotency where restaurant_id=p_restaurant_id and idempotency_key=p_idempotency_key;
 if v_order is not null then return v_order; end if;
 if p_order_type='dine_in' then
  if p_table_id is null or not exists(select 1 from public.dining_tables where id=p_table_id and restaurant_id=p_restaurant_id and status='available') then raise exception 'Select an available table for dine-in' using errcode='55000'; end if;
 elsif p_table_id is not null then raise exception 'Only dine-in orders can use a table' using errcode='22023'; end if;
 if p_customer_id is not null and not exists(select 1 from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active) then raise exception 'Customer not found' using errcode='P0002'; end if;
 if jsonb_typeof(p_items)<>'array' or jsonb_array_length(p_items) not between 1 and 100 then raise exception 'Add one or more valid items' using errcode='22023'; end if;
 for v_item in select value from jsonb_array_elements(p_items) loop
  if coalesce(v_item->>'menu_item_id','') !~* '^[0-9a-f-]{36}
 or coalesce(v_item->>'quantity','') !~ '^[1-9][0-9]{0,2}$' then
 then raise exception 'Invalid order item or quantity' using errcode='22023'; end if;
  v_qty:=(v_item->>'quantity')::integer;
  select * into v_menu from public.menu_items where id=(v_item->>'menu_item_id')::uuid and restaurant_id=p_restaurant_id and is_available=true;
  if not found then raise exception 'A selected menu item is unavailable' using errcode='55000'; end if;
  v_sub:=v_sub+v_menu.price_paise::bigint*v_qty;
  if v_sub>100000000 then raise exception 'Order total exceeds the allowed limit' using errcode='22003'; end if;
 end loop;
 v_source:=case p_order_type when 'delivery' then 'delivery' when 'takeaway' then 'takeaway' when 'counter' then 'counter' else 'billing' end;
 insert into public.restaurant_orders(restaurant_id,created_by,cashier_user_id,table_id,order_type,source,status,guest_count,customer_id,customer_name,customer_phone,notes,subtotal_paise,discount_paise,tax_paise,total_paise,tax_mode,tax_rate,billing_reference,submitted_at)
 values(p_restaurant_id,v_user,v_user,p_table_id,p_order_type,v_source,'submitted',1,p_customer_id,left(coalesce(p_customer_name,''),120),left(coalesce(p_customer_phone,''),20),left(coalesce(p_notes,''),1000),v_sub::integer,0,0,v_sub::integer,'none',0,p_idempotency_key,now())
 returning id into v_order;
 for v_item in select value from jsonb_array_elements(p_items) loop
  v_qty:=(v_item->>'quantity')::integer;
  select * into v_menu from public.menu_items where id=(v_item->>'menu_item_id')::uuid and restaurant_id=p_restaurant_id and is_available=true;
  insert into public.restaurant_order_items(restaurant_id,order_id,menu_item_id,item_name,quantity,unit_price_paise,options,special_instructions)
  values(p_restaurant_id,v_order,v_menu.id,v_menu.name,v_qty,v_menu.price_paise,'[]'::jsonb,left(coalesce(v_item->>'special_instructions',''),500));
 end loop;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,v_order,'new','Main');
 if p_table_id is not null then update public.dining_tables set status='occupied',updated_at=now() where id=p_table_id and restaurant_id=p_restaurant_id; end if;
 insert into public.billing_order_idempotency(restaurant_id,idempotency_key,order_id,operation) values(p_restaurant_id,p_idempotency_key,v_order,'create');
 return v_order;
exception when unique_violation then
 select order_id into v_order from public.billing_order_idempotency where restaurant_id=p_restaurant_id and idempotency_key=p_idempotency_key;
 if v_order is not null then return v_order; end if;
 raise;
end $$;
revoke all on function public.create_billing_order(uuid,text,uuid,uuid,text,text,text,jsonb,text) from public,anon;
grant execute on function public.create_billing_order(uuid,text,uuid,uuid,text,text,text,jsonb,text) to authenticated;

create or replace function public.add_items_to_billing_order(
 p_restaurant_id uuid,p_order_id uuid,p_items jsonb,p_idempotency_key text
) returns void language plpgsql security definer set search_path='' as $$
declare v_order public.restaurant_orders%rowtype;v_item jsonb;v_menu public.menu_items%rowtype;v_qty integer;
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_idempotency_key is null or char_length(p_idempotency_key) not between 8 and 160 then raise exception 'A valid update reference is required' using errcode='22023'; end if;
 select * into v_order from public.restaurant_orders where id=p_order_id and restaurant_id=p_restaurant_id for update;
 if not found or v_order.status in ('completed','cancelled','voided') then raise exception 'Only open bills can be edited' using errcode='55000'; end if;
 if exists(select 1 from public.billing_order_idempotency where restaurant_id=p_restaurant_id and idempotency_key=p_idempotency_key) then return; end if;
 if jsonb_typeof(p_items)<>'array' or jsonb_array_length(p_items) not between 1 and 100 then raise exception 'Add one or more items' using errcode='22023'; end if;
 for v_item in select value from jsonb_array_elements(p_items) loop
  if coalesce(v_item->>'menu_item_id','') !~* '^[0-9a-f-]{36}
 or coalesce(v_item->>'quantity','') !~ '^[1-9][0-9]{0,2}$' then
 then raise exception 'Invalid order item' using errcode='22023'; end if;
  v_qty:=(v_item->>'quantity')::integer;
  select * into v_menu from public.menu_items where id=(v_item->>'menu_item_id')::uuid and restaurant_id=p_restaurant_id and is_available=true;
  if not found then raise exception 'A selected menu item is unavailable' using errcode='55000'; end if;
  insert into public.restaurant_order_items(restaurant_id,order_id,menu_item_id,item_name,quantity,unit_price_paise,options,special_instructions)
  values(p_restaurant_id,p_order_id,v_menu.id,v_menu.name,v_qty,v_menu.price_paise,'[]'::jsonb,left(coalesce(v_item->>'special_instructions',''),500));
 end loop;
 update public.restaurant_orders set subtotal_paise=(select coalesce(sum(quantity*unit_price_paise),0)::integer from public.restaurant_order_items where restaurant_id=p_restaurant_id and order_id=p_order_id and status<>'cancelled'),updated_at=now()
 where id=p_order_id and restaurant_id=p_restaurant_id;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,p_order_id,'new','Main');
end $$;
revoke all on function public.add_items_to_billing_order(uuid,uuid,jsonb,text) from public,anon;
grant execute on function public.add_items_to_billing_order(uuid,uuid,jsonb,text) to authenticated;

create or replace function public.record_billing_customer_credit(
 p_restaurant_id uuid,p_customer_id uuid,p_amount_paise bigint,p_entry_type text,p_reference text,p_description text default ''
) returns jsonb language plpgsql security definer set search_path='' as $$
declare v_customer public.billing_customers%rowtype;v_outstanding bigint;v_user uuid:=auth.uid();v_entry uuid;
begin
 if v_user is null or not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_amount_paise is null or p_amount_paise<=0 or p_entry_type not in ('charge','payment','advance','refund','adjustment') then raise exception 'Invalid customer ledger entry' using errcode='22023'; end if;
 select * into v_customer from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active for update;
 if not found then raise exception 'Customer not found' using errcode='P0002'; end if;
 select coalesce(sum(amount_paise),0) into v_outstanding from public.billing_customer_ledger where restaurant_id=p_restaurant_id and customer_id=p_customer_id;
 if p_entry_type='charge' and v_outstanding+p_amount_paise>v_customer.credit_limit_paise then raise exception 'Customer credit limit would be exceeded' using errcode='22023'; end if;
 insert into public.billing_customer_ledger(restaurant_id,customer_id,entry_type,amount_paise,reference,description,created_by)
 values(p_restaurant_id,p_customer_id,p_entry_type,case when p_entry_type in ('charge') then p_amount_paise else -p_amount_paise end,left(coalesce(p_reference,''),160),left(coalesce(p_description,''),500),v_user) returning id into v_entry;
 select coalesce(sum(amount_paise),0) into v_outstanding from public.billing_customer_ledger where restaurant_id=p_restaurant_id and customer_id=p_customer_id;
 return jsonb_build_object('entry_id',v_entry,'outstanding_paise',v_outstanding,'credit_limit_paise',v_customer.credit_limit_paise,'available_credit_paise',greatest(0,v_customer.credit_limit_paise-v_outstanding));
end $$;
revoke all on function public.record_billing_customer_credit(uuid,uuid,bigint,text,text,text) from public,anon;
grant execute on function public.record_billing_customer_credit(uuid,uuid,bigint,text,text,text) to authenticated;

create or replace function public.adjust_billing_customer_wallet(
 p_restaurant_id uuid,p_customer_id uuid,p_amount_paise bigint,p_type text,p_reference text
) returns bigint language plpgsql security definer set search_path='' as $$
declare v_customer public.billing_customers%rowtype;v_new bigint;v_user uuid:=auth.uid();
begin
 if v_user is null or not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_amount_paise is null or p_amount_paise<=0 or p_type not in ('top_up','payment','refund','adjustment') then raise exception 'Invalid wallet transaction' using errcode='22023'; end if;
 select * into v_customer from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active for update;
 if not found then raise exception 'Customer not found' using errcode='P0002'; end if;
 v_new:=v_customer.wallet_balance_paise+case when p_type in ('top_up','refund') then p_amount_paise else -p_amount_paise end;
 if v_new<0 then raise exception 'Insufficient wallet balance' using errcode='22023'; end if;
 update public.billing_customers set wallet_balance_paise=v_new,updated_at=now() where id=p_customer_id and restaurant_id=p_restaurant_id;
 insert into public.billing_customer_wallet_transactions(restaurant_id,customer_id,amount_paise,transaction_type,reference,created_by)
 values(p_restaurant_id,p_customer_id,case when p_type in ('top_up','refund') then p_amount_paise else -p_amount_paise end,p_type,left(coalesce(p_reference,''),160),v_user);
 return v_new;
end $$;
revoke all on function public.adjust_billing_customer_wallet(uuid,uuid,bigint,text,text) from public,anon;
grant execute on function public.adjust_billing_customer_wallet(uuid,uuid,bigint,text,text) to authenticated;

create or replace function public.adjust_billing_customer_loyalty(
 p_restaurant_id uuid,p_customer_id uuid,p_points bigint,p_type text,p_reference text
) returns bigint language plpgsql security definer set search_path='' as $$
declare v_customer public.billing_customers%rowtype;v_new bigint;v_user uuid:=auth.uid();
begin
 if v_user is null or not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_points is null or p_points<=0 or p_type not in ('earn','redeem','adjustment','expire') then raise exception 'Invalid loyalty transaction' using errcode='22023'; end if;
 select * into v_customer from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active for update;
 if not found then raise exception 'Customer not found' using errcode='P0002'; end if;
 v_new:=v_customer.loyalty_points+case when p_type='earn' then p_points else -p_points end;
 if v_new<0 then raise exception 'Insufficient loyalty points' using errcode='22023'; end if;
 update public.billing_customers set loyalty_points=v_new,updated_at=now() where id=p_customer_id and restaurant_id=p_restaurant_id;
 insert into public.billing_loyalty_transactions(restaurant_id,customer_id,points,transaction_type,reference,created_by)
 values(p_restaurant_id,p_customer_id,case when p_type='earn' then p_points else -p_points end,p_type,left(coalesce(p_reference,''),160),v_user);
 return v_new;
end $$;
revoke all on function public.adjust_billing_customer_loyalty(uuid,uuid,bigint,text,text) from public,anon;
grant execute on function public.adjust_billing_customer_loyalty(uuid,uuid,bigint,text,text) to authenticated;

commit;
notify pgrst
 then raise exception 'Invalid saved bill line' using errcode='22023'; end if;
 end loop;
 if p_table_id is not null and not exists(select 1 from public.dining_tables where id=p_table_id and restaurant_id=p_restaurant_id) then raise exception 'Table not found' using errcode='P0002'; end if;
 if p_customer_id is not null and not exists(select 1 from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active) then raise exception 'Customer not found' using errcode='P0002'; end if;
 insert into public.billing_saved_bills(id,restaurant_id,created_by,customer_id,bill_name,order_type,table_id,customer_name,customer_phone,notes,items,state,updated_at)
 values(v_id,p_restaurant_id,v_user,p_customer_id,left(coalesce(nullif(trim(p_bill_name),''),'Held bill'),120),p_order_type,p_table_id,left(coalesce(p_customer_name,''),120),left(coalesce(p_customer_phone,''),20),left(coalesce(p_notes,''),1000),p_items,p_state,now())
 on conflict(id) do update set customer_id=excluded.customer_id,bill_name=excluded.bill_name,order_type=excluded.order_type,table_id=excluded.table_id,customer_name=excluded.customer_name,customer_phone=excluded.customer_phone,notes=excluded.notes,items=excluded.items,state=excluded.state,updated_at=now()
 where billing_saved_bills.restaurant_id=p_restaurant_id and billing_saved_bills.created_by=v_user;
 if not found then raise exception 'Saved bill not found or not owned by this cashier' using errcode='42501'; end if;
 return v_id;
end $$;
revoke all on function public.save_billing_bill(uuid,uuid,text,text,uuid,uuid,text,text,text,jsonb,text) from public,anon;
grant execute on function public.save_billing_bill(uuid,uuid,text,text,uuid,uuid,text,text,text,jsonb,text) to authenticated;

create or replace function public.transfer_billing_order(p_restaurant_id uuid,p_order_id uuid,p_target_table_id uuid,p_target_cashier_id uuid default null)
returns void language plpgsql security definer set search_path='' as $$
declare v_order public.restaurant_orders%rowtype;
begin
 if auth.uid() is null then raise exception 'Authentication required' using errcode='28000'; end if;
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then raise exception 'Manager approval required to transfer bills' using errcode='42501'; end if;
 select * into v_order from public.restaurant_orders where id=p_order_id and restaurant_id=p_restaurant_id for update;
 if not found or v_order.status in ('completed','cancelled','voided') then raise exception 'Only open orders can be transferred' using errcode='55000'; end if;
 if p_target_table_id is not null and not exists(select 1 from public.dining_tables where id=p_target_table_id and restaurant_id=p_restaurant_id and status in ('available','occupied')) then raise exception 'Target table is unavailable' using errcode='55000'; end if;
 if p_target_cashier_id is not null and not exists(select 1 from public.restaurant_memberships where restaurant_id=p_restaurant_id and user_id=p_target_cashier_id and status='active' and role in ('owner','manager','cashier')) then raise exception 'Target cashier is not an active billing user' using errcode='22023'; end if;
 update public.restaurant_orders set table_id=p_target_table_id,cashier_user_id=coalesce(p_target_cashier_id,cashier_user_id),updated_at=now()
 where id=p_order_id and restaurant_id=p_restaurant_id;
 if p_target_table_id is not null then update public.dining_tables set status='occupied',updated_at=now() where id=p_target_table_id and restaurant_id=p_restaurant_id; end if;
end $$;
revoke all on function public.transfer_billing_order(uuid,uuid,uuid,uuid) from public,anon;
grant execute on function public.transfer_billing_order(uuid,uuid,uuid,uuid) to authenticated;

create or replace function public.set_billing_order_customer(p_restaurant_id uuid,p_order_id uuid,p_customer_id uuid,p_customer_name text,p_customer_phone text)
returns void language plpgsql security definer set search_path='' as $$
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if not exists(select 1 from public.restaurant_orders where id=p_order_id and restaurant_id=p_restaurant_id and status not in ('completed','cancelled','voided')) then raise exception 'Only open orders can be changed' using errcode='55000'; end if;
 if p_customer_id is not null and not exists(select 1 from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active) then raise exception 'Customer not found' using errcode='P0002'; end if;
 update public.restaurant_orders set customer_id=p_customer_id,customer_name=left(coalesce(p_customer_name,''),120),customer_phone=left(coalesce(p_customer_phone,''),20),updated_at=now()
 where id=p_order_id and restaurant_id=p_restaurant_id;
end $$;
revoke all on function public.set_billing_order_customer(uuid,uuid,uuid,text,text) from public,anon;
grant execute on function public.set_billing_order_customer(uuid,uuid,uuid,text,text) to authenticated;


create or replace function public.update_billing_order_item(
 p_restaurant_id uuid,p_order_item_id uuid,p_quantity integer,p_special_instructions text,p_cancel boolean default false
) returns void language plpgsql security definer set search_path='' as $$
declare v_order_id uuid; v_status text;
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 select order_id,status into v_order_id,v_status from public.restaurant_order_items
 where id=p_order_item_id and restaurant_id=p_restaurant_id for update;
 if not found then raise exception 'Order item not found' using errcode='P0002'; end if;
 if not exists(select 1 from public.restaurant_orders where id=v_order_id and restaurant_id=p_restaurant_id and status not in ('completed','cancelled','voided')) then raise exception 'Only open orders can be edited' using errcode='55000'; end if;
 if p_cancel then
  update public.restaurant_order_items set status='cancelled',updated_at=now() where id=p_order_item_id and restaurant_id=p_restaurant_id;
 elsif p_quantity between 1 and 999 then
  update public.restaurant_order_items set quantity=p_quantity,special_instructions=left(coalesce(p_special_instructions,''),500),updated_at=now()
   where id=p_order_item_id and restaurant_id=p_restaurant_id;
 else raise exception 'Quantity must be between 1 and 999' using errcode='22023';
 end if;
 update public.restaurant_orders set subtotal_paise=(select coalesce(sum(quantity*unit_price_paise),0)::integer from public.restaurant_order_items where restaurant_id=p_restaurant_id and order_id=v_order_id and status<>'cancelled'),updated_at=now()
 where id=v_order_id and restaurant_id=p_restaurant_id;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,v_order_id,'new','Main');
end $$;
revoke all on function public.update_billing_order_item(uuid,uuid,integer,text,boolean) from public,anon;
grant execute on function public.update_billing_order_item(uuid,uuid,integer,text,boolean) to authenticated;

create or replace function public.cancel_billing_order(p_restaurant_id uuid,p_order_id uuid,p_reason text)
returns void language plpgsql security definer set search_path='' as $$
declare v_table uuid;
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 select table_id into v_table from public.restaurant_orders where id=p_order_id and restaurant_id=p_restaurant_id and status not in ('completed','cancelled','voided') for update;
 if not found then raise exception 'Order cannot be cancelled' using errcode='55000'; end if;
 update public.restaurant_order_items set status='cancelled',updated_at=now() where restaurant_id=p_restaurant_id and order_id=p_order_id and status<>'cancelled';
 update public.kitchen_tickets set status='cancelled',updated_at=now() where restaurant_id=p_restaurant_id and order_id=p_order_id;
 update public.restaurant_orders set status='cancelled',notes=concat_ws(E'\\n',nullif(notes,''),'Cancellation: '||left(coalesce(p_reason,'No reason supplied'),300)),updated_at=now()
 where id=p_order_id and restaurant_id=p_restaurant_id;
 if v_table is not null and not exists(select 1 from public.restaurant_orders where restaurant_id=p_restaurant_id and table_id=v_table and id<>p_order_id and status not in ('completed','cancelled','voided')) then
  update public.dining_tables set status='available',updated_at=now() where id=v_table and restaurant_id=p_restaurant_id;
 end if;
end $$;
revoke all on function public.cancel_billing_order(uuid,uuid,text) from public,anon;
grant execute on function public.cancel_billing_order(uuid,uuid,text) to authenticated;

create or replace function public.merge_billing_orders(p_restaurant_id uuid,p_target_order_id uuid,p_source_order_id uuid)
returns void language plpgsql security definer set search_path='' as $$
declare v_target public.restaurant_orders%rowtype; v_source public.restaurant_orders%rowtype;
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then raise exception 'Manager approval required to merge bills' using errcode='42501'; end if;
 if p_target_order_id=p_source_order_id then raise exception 'Choose two different bills' using errcode='22023'; end if;
 select * into v_target from public.restaurant_orders where id=p_target_order_id and restaurant_id=p_restaurant_id for update;
 select * into v_source from public.restaurant_orders where id=p_source_order_id and restaurant_id=p_restaurant_id for update;
 if v_target.id is null or v_source.id is null or v_target.status in ('completed','cancelled','voided') or v_source.status in ('completed','cancelled','voided') then raise exception 'Only open bills can be merged' using errcode='55000'; end if;
 update public.restaurant_order_items set order_id=p_target_order_id,updated_at=now() where restaurant_id=p_restaurant_id and order_id=p_source_order_id;
 update public.kitchen_tickets set status='cancelled',updated_at=now() where restaurant_id=p_restaurant_id and order_id=p_source_order_id;
 update public.restaurant_orders set status='cancelled',notes=concat_ws(E'\\n',nullif(notes,''),'Merged into order '||v_target.order_number),updated_at=now()
 where id=p_source_order_id and restaurant_id=p_restaurant_id;
 update public.restaurant_orders set subtotal_paise=(select coalesce(sum(quantity*unit_price_paise),0)::integer from public.restaurant_order_items where restaurant_id=p_restaurant_id and order_id=p_target_order_id and status<>'cancelled'),updated_at=now()
 where id=p_target_order_id and restaurant_id=p_restaurant_id;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,p_target_order_id,'new','Main');
end $$;
revoke all on function public.merge_billing_orders(uuid,uuid,uuid) from public,anon;
grant execute on function public.merge_billing_orders(uuid,uuid,uuid) to authenticated;

create or replace function public.reopen_billing_order(p_restaurant_id uuid,p_order_id uuid)
returns void language plpgsql security definer set search_path='' as $$
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then raise exception 'Only an owner or manager may reopen a bill' using errcode='42501'; end if;
 perform 1 from public.restaurant_orders where id=p_order_id and restaurant_id=p_restaurant_id and status='completed' for update;
 if not found then raise exception 'Only completed bills can be reopened' using errcode='55000'; end if;
 if exists(select 1 from public.payment_transactions where restaurant_id=p_restaurant_id and order_id=p_order_id and status in ('paid','partially_refunded')) then
  raise exception 'This bill has recorded payments. Process a controlled refund or adjustment before reopening.' using errcode='55000';
 end if;
 update public.restaurant_orders set status='submitted',updated_at=now() where id=p_order_id and restaurant_id=p_restaurant_id;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,p_order_id,'new','Main');
end $$;
revoke all on function public.reopen_billing_order(uuid,uuid) from public,anon;
grant execute on function public.reopen_billing_order(uuid,uuid) to authenticated;

create or replace function public.split_billing_order(p_restaurant_id uuid,p_source_order_id uuid,p_item_quantities jsonb)
returns uuid language plpgsql security definer set search_path='' as $$
declare v_source public.restaurant_orders%rowtype; v_new uuid; v_line record; v_item public.restaurant_order_items%rowtype; v_quantity integer; v_sub bigint:=0;
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then raise exception 'Manager approval required to split bills' using errcode='42501'; end if;
 if jsonb_typeof(p_item_quantities)<>'array' or jsonb_array_length(p_item_quantities)=0 then raise exception 'Select items to move to the new bill' using errcode='22023'; end if;
 select * into v_source from public.restaurant_orders where id=p_source_order_id and restaurant_id=p_restaurant_id for update;
 if not found or v_source.status in ('completed','cancelled','voided') then raise exception 'Only open bills can be split' using errcode='55000'; end if;
 insert into public.restaurant_orders(restaurant_id,table_id,source,status,guest_count,customer_name,customer_id,customer_phone,notes,subtotal_paise,discount_paise,tax_paise,total_paise,tax_mode,tax_rate,created_by,assigned_to,order_type)
 values(v_source.restaurant_id,v_source.table_id,v_source.source,'submitted',v_source.guest_count,v_source.customer_name,v_source.customer_id,v_source.customer_phone,'Split from order '||v_source.order_number,0,0,0,0,'none',0,auth.uid(),v_source.assigned_to,v_source.order_type)
 returning id into v_new;
 for v_line in select value from jsonb_array_elements(p_item_quantities) loop
  if coalesce(v_line.value->>'item_id','') !~* '^[0-9a-f-]{36}
 or coalesce(v_line.value->>'quantity','') !~ '^[1-9][0-9]{0,2}$' then
 then raise exception 'Invalid split item' using errcode='22023'; end if;
  v_quantity:=(v_line.value->>'quantity')::integer;
  select * into v_item from public.restaurant_order_items where id=(v_line.value->>'item_id')::uuid and restaurant_id=p_restaurant_id and order_id=p_source_order_id and status<>'cancelled' for update;
  if not found or v_quantity>v_item.quantity then raise exception 'Split quantity exceeds the remaining item quantity' using errcode='22023'; end if;
  insert into public.restaurant_order_items(restaurant_id,order_id,menu_item_id,item_name,quantity,unit_price_paise,options,special_instructions,status)
  values(p_restaurant_id,v_new,v_item.menu_item_id,v_item.item_name,v_quantity,v_item.unit_price_paise,v_item.options,v_item.special_instructions,'pending');
  if v_quantity=v_item.quantity then update public.restaurant_order_items set status='cancelled',updated_at=now() where id=v_item.id and restaurant_id=p_restaurant_id;
  else update public.restaurant_order_items set quantity=quantity-v_quantity,updated_at=now() where id=v_item.id and restaurant_id=p_restaurant_id; end if;
 end loop;
 select coalesce(sum(quantity*unit_price_paise),0)::bigint into v_sub from public.restaurant_order_items where restaurant_id=p_restaurant_id and order_id=v_new and status<>'cancelled';
 if v_sub=0 then raise exception 'No billable items were split' using errcode='22023'; end if;
 update public.restaurant_orders set subtotal_paise=v_sub::integer,total_paise=v_sub::integer where id=v_new and restaurant_id=p_restaurant_id;
 update public.restaurant_orders set subtotal_paise=(select coalesce(sum(quantity*unit_price_paise),0)::integer from public.restaurant_order_items where restaurant_id=p_restaurant_id and order_id=p_source_order_id and status<>'cancelled'),updated_at=now()
 where id=p_source_order_id and restaurant_id=p_restaurant_id;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,v_new,'new','Main');
 return v_new;
end $$;
revoke all on function public.split_billing_order(uuid,uuid,jsonb) from public,anon;
grant execute on function public.split_billing_order(uuid,uuid,jsonb) to authenticated;


create table if not exists public.billing_order_idempotency (
 restaurant_id uuid not null references public.restaurants(id) on delete restrict,
 idempotency_key text not null check(char_length(idempotency_key) between 8 and 160),
 order_id uuid not null,
 operation text not null check(operation in ('create','add_items')),
 created_at timestamptz not null default now(),
 primary key(restaurant_id,idempotency_key),
 foreign key(restaurant_id,order_id) references public.restaurant_orders(restaurant_id,id) on delete restrict
);
alter table public.billing_order_idempotency enable row level security;
revoke all on public.billing_order_idempotency from public,anon,authenticated;

create unique index if not exists restaurant_orders_billing_reference_uidx
 on public.restaurant_orders(restaurant_id,billing_reference) where billing_reference is not null;

create or replace function public.create_billing_order(
 p_restaurant_id uuid,p_order_type text,p_table_id uuid,p_customer_id uuid,
 p_customer_name text,p_customer_phone text,p_notes text,p_items jsonb,p_idempotency_key text
) returns uuid language plpgsql security definer set search_path='' as $$
declare v_user uuid:=auth.uid();v_order uuid;v_item jsonb;v_menu public.menu_items%rowtype;v_qty integer;v_sub bigint:=0;v_source text;
begin
 if v_user is null then raise exception 'Authentication required' using errcode='28000'; end if;
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_order_type not in ('dine_in','delivery','takeaway','counter') then raise exception 'Invalid order type' using errcode='22023'; end if;
 if p_idempotency_key is null or char_length(p_idempotency_key) not between 8 and 160 then raise exception 'A valid order reference is required' using errcode='22023'; end if;
 select order_id into v_order from public.billing_order_idempotency where restaurant_id=p_restaurant_id and idempotency_key=p_idempotency_key;
 if v_order is not null then return v_order; end if;
 if p_order_type='dine_in' then
  if p_table_id is null or not exists(select 1 from public.dining_tables where id=p_table_id and restaurant_id=p_restaurant_id and status='available') then raise exception 'Select an available table for dine-in' using errcode='55000'; end if;
 elsif p_table_id is not null then raise exception 'Only dine-in orders can use a table' using errcode='22023'; end if;
 if p_customer_id is not null and not exists(select 1 from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active) then raise exception 'Customer not found' using errcode='P0002'; end if;
 if jsonb_typeof(p_items)<>'array' or jsonb_array_length(p_items) not between 1 and 100 then raise exception 'Add one or more valid items' using errcode='22023'; end if;
 for v_item in select value from jsonb_array_elements(p_items) loop
  if coalesce(v_item->>'menu_item_id','') !~* '^[0-9a-f-]{36}
 or coalesce(v_item->>'quantity','') !~ '^[1-9][0-9]{0,2}$' then
 then raise exception 'Invalid order item or quantity' using errcode='22023'; end if;
  v_qty:=(v_item->>'quantity')::integer;
  select * into v_menu from public.menu_items where id=(v_item->>'menu_item_id')::uuid and restaurant_id=p_restaurant_id and is_available=true;
  if not found then raise exception 'A selected menu item is unavailable' using errcode='55000'; end if;
  v_sub:=v_sub+v_menu.price_paise::bigint*v_qty;
  if v_sub>100000000 then raise exception 'Order total exceeds the allowed limit' using errcode='22003'; end if;
 end loop;
 v_source:=case p_order_type when 'delivery' then 'delivery' when 'takeaway' then 'takeaway' when 'counter' then 'counter' else 'billing' end;
 insert into public.restaurant_orders(restaurant_id,created_by,cashier_user_id,table_id,order_type,source,status,guest_count,customer_id,customer_name,customer_phone,notes,subtotal_paise,discount_paise,tax_paise,total_paise,tax_mode,tax_rate,billing_reference,submitted_at)
 values(p_restaurant_id,v_user,v_user,p_table_id,p_order_type,v_source,'submitted',1,p_customer_id,left(coalesce(p_customer_name,''),120),left(coalesce(p_customer_phone,''),20),left(coalesce(p_notes,''),1000),v_sub::integer,0,0,v_sub::integer,'none',0,p_idempotency_key,now())
 returning id into v_order;
 for v_item in select value from jsonb_array_elements(p_items) loop
  v_qty:=(v_item->>'quantity')::integer;
  select * into v_menu from public.menu_items where id=(v_item->>'menu_item_id')::uuid and restaurant_id=p_restaurant_id and is_available=true;
  insert into public.restaurant_order_items(restaurant_id,order_id,menu_item_id,item_name,quantity,unit_price_paise,options,special_instructions)
  values(p_restaurant_id,v_order,v_menu.id,v_menu.name,v_qty,v_menu.price_paise,'[]'::jsonb,left(coalesce(v_item->>'special_instructions',''),500));
 end loop;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,v_order,'new','Main');
 if p_table_id is not null then update public.dining_tables set status='occupied',updated_at=now() where id=p_table_id and restaurant_id=p_restaurant_id; end if;
 insert into public.billing_order_idempotency(restaurant_id,idempotency_key,order_id,operation) values(p_restaurant_id,p_idempotency_key,v_order,'create');
 return v_order;
exception when unique_violation then
 select order_id into v_order from public.billing_order_idempotency where restaurant_id=p_restaurant_id and idempotency_key=p_idempotency_key;
 if v_order is not null then return v_order; end if;
 raise;
end $$;
revoke all on function public.create_billing_order(uuid,text,uuid,uuid,text,text,text,jsonb,text) from public,anon;
grant execute on function public.create_billing_order(uuid,text,uuid,uuid,text,text,text,jsonb,text) to authenticated;

create or replace function public.add_items_to_billing_order(
 p_restaurant_id uuid,p_order_id uuid,p_items jsonb,p_idempotency_key text
) returns void language plpgsql security definer set search_path='' as $$
declare v_order public.restaurant_orders%rowtype;v_item jsonb;v_menu public.menu_items%rowtype;v_qty integer;
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_idempotency_key is null or char_length(p_idempotency_key) not between 8 and 160 then raise exception 'A valid update reference is required' using errcode='22023'; end if;
 select * into v_order from public.restaurant_orders where id=p_order_id and restaurant_id=p_restaurant_id for update;
 if not found or v_order.status in ('completed','cancelled','voided') then raise exception 'Only open bills can be edited' using errcode='55000'; end if;
 if exists(select 1 from public.billing_order_idempotency where restaurant_id=p_restaurant_id and idempotency_key=p_idempotency_key) then return; end if;
 if jsonb_typeof(p_items)<>'array' or jsonb_array_length(p_items) not between 1 and 100 then raise exception 'Add one or more items' using errcode='22023'; end if;
 for v_item in select value from jsonb_array_elements(p_items) loop
  if coalesce(v_item->>'menu_item_id','') !~* '^[0-9a-f-]{36}
 or coalesce(v_item->>'quantity','') !~ '^[1-9][0-9]{0,2}$' then
 then raise exception 'Invalid order item' using errcode='22023'; end if;
  v_qty:=(v_item->>'quantity')::integer;
  select * into v_menu from public.menu_items where id=(v_item->>'menu_item_id')::uuid and restaurant_id=p_restaurant_id and is_available=true;
  if not found then raise exception 'A selected menu item is unavailable' using errcode='55000'; end if;
  insert into public.restaurant_order_items(restaurant_id,order_id,menu_item_id,item_name,quantity,unit_price_paise,options,special_instructions)
  values(p_restaurant_id,p_order_id,v_menu.id,v_menu.name,v_qty,v_menu.price_paise,'[]'::jsonb,left(coalesce(v_item->>'special_instructions',''),500));
 end loop;
 update public.restaurant_orders set subtotal_paise=(select coalesce(sum(quantity*unit_price_paise),0)::integer from public.restaurant_order_items where restaurant_id=p_restaurant_id and order_id=p_order_id and status<>'cancelled'),updated_at=now()
 where id=p_order_id and restaurant_id=p_restaurant_id;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,p_order_id,'new','Main');
end $$;
revoke all on function public.add_items_to_billing_order(uuid,uuid,jsonb,text) from public,anon;
grant execute on function public.add_items_to_billing_order(uuid,uuid,jsonb,text) to authenticated;

create or replace function public.record_billing_customer_credit(
 p_restaurant_id uuid,p_customer_id uuid,p_amount_paise bigint,p_entry_type text,p_reference text,p_description text default ''
) returns jsonb language plpgsql security definer set search_path='' as $$
declare v_customer public.billing_customers%rowtype;v_outstanding bigint;v_user uuid:=auth.uid();v_entry uuid;
begin
 if v_user is null or not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_amount_paise is null or p_amount_paise<=0 or p_entry_type not in ('charge','payment','advance','refund','adjustment') then raise exception 'Invalid customer ledger entry' using errcode='22023'; end if;
 select * into v_customer from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active for update;
 if not found then raise exception 'Customer not found' using errcode='P0002'; end if;
 select coalesce(sum(amount_paise),0) into v_outstanding from public.billing_customer_ledger where restaurant_id=p_restaurant_id and customer_id=p_customer_id;
 if p_entry_type='charge' and v_outstanding+p_amount_paise>v_customer.credit_limit_paise then raise exception 'Customer credit limit would be exceeded' using errcode='22023'; end if;
 insert into public.billing_customer_ledger(restaurant_id,customer_id,entry_type,amount_paise,reference,description,created_by)
 values(p_restaurant_id,p_customer_id,p_entry_type,case when p_entry_type in ('charge') then p_amount_paise else -p_amount_paise end,left(coalesce(p_reference,''),160),left(coalesce(p_description,''),500),v_user) returning id into v_entry;
 select coalesce(sum(amount_paise),0) into v_outstanding from public.billing_customer_ledger where restaurant_id=p_restaurant_id and customer_id=p_customer_id;
 return jsonb_build_object('entry_id',v_entry,'outstanding_paise',v_outstanding,'credit_limit_paise',v_customer.credit_limit_paise,'available_credit_paise',greatest(0,v_customer.credit_limit_paise-v_outstanding));
end $$;
revoke all on function public.record_billing_customer_credit(uuid,uuid,bigint,text,text,text) from public,anon;
grant execute on function public.record_billing_customer_credit(uuid,uuid,bigint,text,text,text) to authenticated;

create or replace function public.adjust_billing_customer_wallet(
 p_restaurant_id uuid,p_customer_id uuid,p_amount_paise bigint,p_type text,p_reference text
) returns bigint language plpgsql security definer set search_path='' as $$
declare v_customer public.billing_customers%rowtype;v_new bigint;v_user uuid:=auth.uid();
begin
 if v_user is null or not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_amount_paise is null or p_amount_paise<=0 or p_type not in ('top_up','payment','refund','adjustment') then raise exception 'Invalid wallet transaction' using errcode='22023'; end if;
 select * into v_customer from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active for update;
 if not found then raise exception 'Customer not found' using errcode='P0002'; end if;
 v_new:=v_customer.wallet_balance_paise+case when p_type in ('top_up','refund') then p_amount_paise else -p_amount_paise end;
 if v_new<0 then raise exception 'Insufficient wallet balance' using errcode='22023'; end if;
 update public.billing_customers set wallet_balance_paise=v_new,updated_at=now() where id=p_customer_id and restaurant_id=p_restaurant_id;
 insert into public.billing_customer_wallet_transactions(restaurant_id,customer_id,amount_paise,transaction_type,reference,created_by)
 values(p_restaurant_id,p_customer_id,case when p_type in ('top_up','refund') then p_amount_paise else -p_amount_paise end,p_type,left(coalesce(p_reference,''),160),v_user);
 return v_new;
end $$;
revoke all on function public.adjust_billing_customer_wallet(uuid,uuid,bigint,text,text) from public,anon;
grant execute on function public.adjust_billing_customer_wallet(uuid,uuid,bigint,text,text) to authenticated;

create or replace function public.adjust_billing_customer_loyalty(
 p_restaurant_id uuid,p_customer_id uuid,p_points bigint,p_type text,p_reference text
) returns bigint language plpgsql security definer set search_path='' as $$
declare v_customer public.billing_customers%rowtype;v_new bigint;v_user uuid:=auth.uid();
begin
 if v_user is null or not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_points is null or p_points<=0 or p_type not in ('earn','redeem','adjustment','expire') then raise exception 'Invalid loyalty transaction' using errcode='22023'; end if;
 select * into v_customer from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active for update;
 if not found then raise exception 'Customer not found' using errcode='P0002'; end if;
 v_new:=v_customer.loyalty_points+case when p_type='earn' then p_points else -p_points end;
 if v_new<0 then raise exception 'Insufficient loyalty points' using errcode='22023'; end if;
 update public.billing_customers set loyalty_points=v_new,updated_at=now() where id=p_customer_id and restaurant_id=p_restaurant_id;
 insert into public.billing_loyalty_transactions(restaurant_id,customer_id,points,transaction_type,reference,created_by)
 values(p_restaurant_id,p_customer_id,case when p_type='earn' then p_points else -p_points end,p_type,left(coalesce(p_reference,''),160),v_user);
 return v_new;
end $$;
revoke all on function public.adjust_billing_customer_loyalty(uuid,uuid,bigint,text,text) from public,anon;
grant execute on function public.adjust_billing_customer_loyalty(uuid,uuid,bigint,text,text) to authenticated;

commit;
notify pgrst

  or coalesce(v_item->>'quantity','') !~ '^[1-9][0-9]{0,2} using errcode='22023'; end if;
  v_qty:=(v_item->>'quantity')::integer;
  select * into v_menu from public.menu_items where id=(v_item->>'menu_item_id')::uuid and restaurant_id=p_restaurant_id and is_available=true;
  if not found then raise exception 'A selected menu item is unavailable' using errcode='55000'; end if;
  insert into public.restaurant_order_items(restaurant_id,order_id,menu_item_id,item_name,quantity,unit_price_paise,options,special_instructions)
  values(p_restaurant_id,p_order_id,v_menu.id,v_menu.name,v_qty,v_menu.price_paise,'[]'::jsonb,left(coalesce(v_item->>'special_instructions',''),500));
 end loop;
 update public.restaurant_orders set subtotal_paise=(select coalesce(sum(quantity*unit_price_paise),0)::integer from public.restaurant_order_items where restaurant_id=p_restaurant_id and order_id=p_order_id and status<>'cancelled'),updated_at=now()
 where id=p_order_id and restaurant_id=p_restaurant_id;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,p_order_id,'new','Main');
end $$;
revoke all on function public.add_items_to_billing_order(uuid,uuid,jsonb,text) from public,anon;
grant execute on function public.add_items_to_billing_order(uuid,uuid,jsonb,text) to authenticated;

create or replace function public.record_billing_customer_credit(
 p_restaurant_id uuid,p_customer_id uuid,p_amount_paise bigint,p_entry_type text,p_reference text,p_description text default ''
) returns jsonb language plpgsql security definer set search_path='' as $$
declare v_customer public.billing_customers%rowtype;v_outstanding bigint;v_user uuid:=auth.uid();v_entry uuid;
begin
 if v_user is null or not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_amount_paise is null or p_amount_paise<=0 or p_entry_type not in ('charge','payment','advance','refund','adjustment') then raise exception 'Invalid customer ledger entry' using errcode='22023'; end if;
 select * into v_customer from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active for update;
 if not found then raise exception 'Customer not found' using errcode='P0002'; end if;
 select coalesce(sum(amount_paise),0) into v_outstanding from public.billing_customer_ledger where restaurant_id=p_restaurant_id and customer_id=p_customer_id;
 if p_entry_type='charge' and v_outstanding+p_amount_paise>v_customer.credit_limit_paise then raise exception 'Customer credit limit would be exceeded' using errcode='22023'; end if;
 insert into public.billing_customer_ledger(restaurant_id,customer_id,entry_type,amount_paise,reference,description,created_by)
 values(p_restaurant_id,p_customer_id,p_entry_type,case when p_entry_type in ('charge') then p_amount_paise else -p_amount_paise end,left(coalesce(p_reference,''),160),left(coalesce(p_description,''),500),v_user) returning id into v_entry;
 select coalesce(sum(amount_paise),0) into v_outstanding from public.billing_customer_ledger where restaurant_id=p_restaurant_id and customer_id=p_customer_id;
 return jsonb_build_object('entry_id',v_entry,'outstanding_paise',v_outstanding,'credit_limit_paise',v_customer.credit_limit_paise,'available_credit_paise',greatest(0,v_customer.credit_limit_paise-v_outstanding));
end $$;
revoke all on function public.record_billing_customer_credit(uuid,uuid,bigint,text,text,text) from public,anon;
grant execute on function public.record_billing_customer_credit(uuid,uuid,bigint,text,text,text) to authenticated;

create or replace function public.adjust_billing_customer_wallet(
 p_restaurant_id uuid,p_customer_id uuid,p_amount_paise bigint,p_type text,p_reference text
) returns bigint language plpgsql security definer set search_path='' as $$
declare v_customer public.billing_customers%rowtype;v_new bigint;v_user uuid:=auth.uid();
begin
 if v_user is null or not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_amount_paise is null or p_amount_paise<=0 or p_type not in ('top_up','payment','refund','adjustment') then raise exception 'Invalid wallet transaction' using errcode='22023'; end if;
 select * into v_customer from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active for update;
 if not found then raise exception 'Customer not found' using errcode='P0002'; end if;
 v_new:=v_customer.wallet_balance_paise+case when p_type in ('top_up','refund') then p_amount_paise else -p_amount_paise end;
 if v_new<0 then raise exception 'Insufficient wallet balance' using errcode='22023'; end if;
 update public.billing_customers set wallet_balance_paise=v_new,updated_at=now() where id=p_customer_id and restaurant_id=p_restaurant_id;
 insert into public.billing_customer_wallet_transactions(restaurant_id,customer_id,amount_paise,transaction_type,reference,created_by)
 values(p_restaurant_id,p_customer_id,case when p_type in ('top_up','refund') then p_amount_paise else -p_amount_paise end,p_type,left(coalesce(p_reference,''),160),v_user);
 return v_new;
end $$;
revoke all on function public.adjust_billing_customer_wallet(uuid,uuid,bigint,text,text) from public,anon;
grant execute on function public.adjust_billing_customer_wallet(uuid,uuid,bigint,text,text) to authenticated;

create or replace function public.adjust_billing_customer_loyalty(
 p_restaurant_id uuid,p_customer_id uuid,p_points bigint,p_type text,p_reference text
) returns bigint language plpgsql security definer set search_path='' as $$
declare v_customer public.billing_customers%rowtype;v_new bigint;v_user uuid:=auth.uid();
begin
 if v_user is null or not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_points is null or p_points<=0 or p_type not in ('earn','redeem','adjustment','expire') then raise exception 'Invalid loyalty transaction' using errcode='22023'; end if;
 select * into v_customer from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active for update;
 if not found then raise exception 'Customer not found' using errcode='P0002'; end if;
 v_new:=v_customer.loyalty_points+case when p_type='earn' then p_points else -p_points end;
 if v_new<0 then raise exception 'Insufficient loyalty points' using errcode='22023'; end if;
 update public.billing_customers set loyalty_points=v_new,updated_at=now() where id=p_customer_id and restaurant_id=p_restaurant_id;
 insert into public.billing_loyalty_transactions(restaurant_id,customer_id,points,transaction_type,reference,created_by)
 values(p_restaurant_id,p_customer_id,case when p_type='earn' then p_points else -p_points end,p_type,left(coalesce(p_reference,''),160),v_user);
 return v_new;
end $$;
revoke all on function public.adjust_billing_customer_loyalty(uuid,uuid,bigint,text,text) from public,anon;
grant execute on function public.adjust_billing_customer_loyalty(uuid,uuid,bigint,text,text) to authenticated;

commit;
notify pgrst

   or coalesce(v_item->>'price_paise','') !~ '^[0-9]{1,9} using errcode='22023'; end if;
 end loop;
 if p_table_id is not null and not exists(select 1 from public.dining_tables where id=p_table_id and restaurant_id=p_restaurant_id) then raise exception 'Table not found' using errcode='P0002'; end if;
 if p_customer_id is not null and not exists(select 1 from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active) then raise exception 'Customer not found' using errcode='P0002'; end if;
 insert into public.billing_saved_bills(id,restaurant_id,created_by,customer_id,bill_name,order_type,table_id,customer_name,customer_phone,notes,items,state,updated_at)
 values(v_id,p_restaurant_id,v_user,p_customer_id,left(coalesce(nullif(trim(p_bill_name),''),'Held bill'),120),p_order_type,p_table_id,left(coalesce(p_customer_name,''),120),left(coalesce(p_customer_phone,''),20),left(coalesce(p_notes,''),1000),p_items,p_state,now())
 on conflict(id) do update set customer_id=excluded.customer_id,bill_name=excluded.bill_name,order_type=excluded.order_type,table_id=excluded.table_id,customer_name=excluded.customer_name,customer_phone=excluded.customer_phone,notes=excluded.notes,items=excluded.items,state=excluded.state,updated_at=now()
 where billing_saved_bills.restaurant_id=p_restaurant_id and billing_saved_bills.created_by=v_user;
 if not found then raise exception 'Saved bill not found or not owned by this cashier' using errcode='42501'; end if;
 return v_id;
end $$;
revoke all on function public.save_billing_bill(uuid,uuid,text,text,uuid,uuid,text,text,text,jsonb,text) from public,anon;
grant execute on function public.save_billing_bill(uuid,uuid,text,text,uuid,uuid,text,text,text,jsonb,text) to authenticated;

create or replace function public.transfer_billing_order(p_restaurant_id uuid,p_order_id uuid,p_target_table_id uuid,p_target_cashier_id uuid default null)
returns void language plpgsql security definer set search_path='' as $$
declare v_order public.restaurant_orders%rowtype;
begin
 if auth.uid() is null then raise exception 'Authentication required' using errcode='28000'; end if;
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then raise exception 'Manager approval required to transfer bills' using errcode='42501'; end if;
 select * into v_order from public.restaurant_orders where id=p_order_id and restaurant_id=p_restaurant_id for update;
 if not found or v_order.status in ('completed','cancelled','voided') then raise exception 'Only open orders can be transferred' using errcode='55000'; end if;
 if p_target_table_id is not null and not exists(select 1 from public.dining_tables where id=p_target_table_id and restaurant_id=p_restaurant_id and status in ('available','occupied')) then raise exception 'Target table is unavailable' using errcode='55000'; end if;
 if p_target_cashier_id is not null and not exists(select 1 from public.restaurant_memberships where restaurant_id=p_restaurant_id and user_id=p_target_cashier_id and status='active' and role in ('owner','manager','cashier')) then raise exception 'Target cashier is not an active billing user' using errcode='22023'; end if;
 update public.restaurant_orders set table_id=p_target_table_id,cashier_user_id=coalesce(p_target_cashier_id,cashier_user_id),updated_at=now()
 where id=p_order_id and restaurant_id=p_restaurant_id;
 if p_target_table_id is not null then update public.dining_tables set status='occupied',updated_at=now() where id=p_target_table_id and restaurant_id=p_restaurant_id; end if;
end $$;
revoke all on function public.transfer_billing_order(uuid,uuid,uuid,uuid) from public,anon;
grant execute on function public.transfer_billing_order(uuid,uuid,uuid,uuid) to authenticated;

create or replace function public.set_billing_order_customer(p_restaurant_id uuid,p_order_id uuid,p_customer_id uuid,p_customer_name text,p_customer_phone text)
returns void language plpgsql security definer set search_path='' as $$
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if not exists(select 1 from public.restaurant_orders where id=p_order_id and restaurant_id=p_restaurant_id and status not in ('completed','cancelled','voided')) then raise exception 'Only open orders can be changed' using errcode='55000'; end if;
 if p_customer_id is not null and not exists(select 1 from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active) then raise exception 'Customer not found' using errcode='P0002'; end if;
 update public.restaurant_orders set customer_id=p_customer_id,customer_name=left(coalesce(p_customer_name,''),120),customer_phone=left(coalesce(p_customer_phone,''),20),updated_at=now()
 where id=p_order_id and restaurant_id=p_restaurant_id;
end $$;
revoke all on function public.set_billing_order_customer(uuid,uuid,uuid,text,text) from public,anon;
grant execute on function public.set_billing_order_customer(uuid,uuid,uuid,text,text) to authenticated;


create or replace function public.update_billing_order_item(
 p_restaurant_id uuid,p_order_item_id uuid,p_quantity integer,p_special_instructions text,p_cancel boolean default false
) returns void language plpgsql security definer set search_path='' as $$
declare v_order_id uuid; v_status text;
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 select order_id,status into v_order_id,v_status from public.restaurant_order_items
 where id=p_order_item_id and restaurant_id=p_restaurant_id for update;
 if not found then raise exception 'Order item not found' using errcode='P0002'; end if;
 if not exists(select 1 from public.restaurant_orders where id=v_order_id and restaurant_id=p_restaurant_id and status not in ('completed','cancelled','voided')) then raise exception 'Only open orders can be edited' using errcode='55000'; end if;
 if p_cancel then
  update public.restaurant_order_items set status='cancelled',updated_at=now() where id=p_order_item_id and restaurant_id=p_restaurant_id;
 elsif p_quantity between 1 and 999 then
  update public.restaurant_order_items set quantity=p_quantity,special_instructions=left(coalesce(p_special_instructions,''),500),updated_at=now()
   where id=p_order_item_id and restaurant_id=p_restaurant_id;
 else raise exception 'Quantity must be between 1 and 999' using errcode='22023';
 end if;
 update public.restaurant_orders set subtotal_paise=(select coalesce(sum(quantity*unit_price_paise),0)::integer from public.restaurant_order_items where restaurant_id=p_restaurant_id and order_id=v_order_id and status<>'cancelled'),updated_at=now()
 where id=v_order_id and restaurant_id=p_restaurant_id;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,v_order_id,'new','Main');
end $$;
revoke all on function public.update_billing_order_item(uuid,uuid,integer,text,boolean) from public,anon;
grant execute on function public.update_billing_order_item(uuid,uuid,integer,text,boolean) to authenticated;

create or replace function public.cancel_billing_order(p_restaurant_id uuid,p_order_id uuid,p_reason text)
returns void language plpgsql security definer set search_path='' as $$
declare v_table uuid;
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 select table_id into v_table from public.restaurant_orders where id=p_order_id and restaurant_id=p_restaurant_id and status not in ('completed','cancelled','voided') for update;
 if not found then raise exception 'Order cannot be cancelled' using errcode='55000'; end if;
 update public.restaurant_order_items set status='cancelled',updated_at=now() where restaurant_id=p_restaurant_id and order_id=p_order_id and status<>'cancelled';
 update public.kitchen_tickets set status='cancelled',updated_at=now() where restaurant_id=p_restaurant_id and order_id=p_order_id;
 update public.restaurant_orders set status='cancelled',notes=concat_ws(E'\\n',nullif(notes,''),'Cancellation: '||left(coalesce(p_reason,'No reason supplied'),300)),updated_at=now()
 where id=p_order_id and restaurant_id=p_restaurant_id;
 if v_table is not null and not exists(select 1 from public.restaurant_orders where restaurant_id=p_restaurant_id and table_id=v_table and id<>p_order_id and status not in ('completed','cancelled','voided')) then
  update public.dining_tables set status='available',updated_at=now() where id=v_table and restaurant_id=p_restaurant_id;
 end if;
end $$;
revoke all on function public.cancel_billing_order(uuid,uuid,text) from public,anon;
grant execute on function public.cancel_billing_order(uuid,uuid,text) to authenticated;

create or replace function public.merge_billing_orders(p_restaurant_id uuid,p_target_order_id uuid,p_source_order_id uuid)
returns void language plpgsql security definer set search_path='' as $$
declare v_target public.restaurant_orders%rowtype; v_source public.restaurant_orders%rowtype;
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then raise exception 'Manager approval required to merge bills' using errcode='42501'; end if;
 if p_target_order_id=p_source_order_id then raise exception 'Choose two different bills' using errcode='22023'; end if;
 select * into v_target from public.restaurant_orders where id=p_target_order_id and restaurant_id=p_restaurant_id for update;
 select * into v_source from public.restaurant_orders where id=p_source_order_id and restaurant_id=p_restaurant_id for update;
 if v_target.id is null or v_source.id is null or v_target.status in ('completed','cancelled','voided') or v_source.status in ('completed','cancelled','voided') then raise exception 'Only open bills can be merged' using errcode='55000'; end if;
 update public.restaurant_order_items set order_id=p_target_order_id,updated_at=now() where restaurant_id=p_restaurant_id and order_id=p_source_order_id;
 update public.kitchen_tickets set status='cancelled',updated_at=now() where restaurant_id=p_restaurant_id and order_id=p_source_order_id;
 update public.restaurant_orders set status='cancelled',notes=concat_ws(E'\\n',nullif(notes,''),'Merged into order '||v_target.order_number),updated_at=now()
 where id=p_source_order_id and restaurant_id=p_restaurant_id;
 update public.restaurant_orders set subtotal_paise=(select coalesce(sum(quantity*unit_price_paise),0)::integer from public.restaurant_order_items where restaurant_id=p_restaurant_id and order_id=p_target_order_id and status<>'cancelled'),updated_at=now()
 where id=p_target_order_id and restaurant_id=p_restaurant_id;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,p_target_order_id,'new','Main');
end $$;
revoke all on function public.merge_billing_orders(uuid,uuid,uuid) from public,anon;
grant execute on function public.merge_billing_orders(uuid,uuid,uuid) to authenticated;

create or replace function public.reopen_billing_order(p_restaurant_id uuid,p_order_id uuid)
returns void language plpgsql security definer set search_path='' as $$
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then raise exception 'Only an owner or manager may reopen a bill' using errcode='42501'; end if;
 perform 1 from public.restaurant_orders where id=p_order_id and restaurant_id=p_restaurant_id and status='completed' for update;
 if not found then raise exception 'Only completed bills can be reopened' using errcode='55000'; end if;
 if exists(select 1 from public.payment_transactions where restaurant_id=p_restaurant_id and order_id=p_order_id and status in ('paid','partially_refunded')) then
  raise exception 'This bill has recorded payments. Process a controlled refund or adjustment before reopening.' using errcode='55000';
 end if;
 update public.restaurant_orders set status='submitted',updated_at=now() where id=p_order_id and restaurant_id=p_restaurant_id;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,p_order_id,'new','Main');
end $$;
revoke all on function public.reopen_billing_order(uuid,uuid) from public,anon;
grant execute on function public.reopen_billing_order(uuid,uuid) to authenticated;

create or replace function public.split_billing_order(p_restaurant_id uuid,p_source_order_id uuid,p_item_quantities jsonb)
returns uuid language plpgsql security definer set search_path='' as $$
declare v_source public.restaurant_orders%rowtype; v_new uuid; v_line record; v_item public.restaurant_order_items%rowtype; v_quantity integer; v_sub bigint:=0;
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then raise exception 'Manager approval required to split bills' using errcode='42501'; end if;
 if jsonb_typeof(p_item_quantities)<>'array' or jsonb_array_length(p_item_quantities)=0 then raise exception 'Select items to move to the new bill' using errcode='22023'; end if;
 select * into v_source from public.restaurant_orders where id=p_source_order_id and restaurant_id=p_restaurant_id for update;
 if not found or v_source.status in ('completed','cancelled','voided') then raise exception 'Only open bills can be split' using errcode='55000'; end if;
 insert into public.restaurant_orders(restaurant_id,table_id,source,status,guest_count,customer_name,customer_id,customer_phone,notes,subtotal_paise,discount_paise,tax_paise,total_paise,tax_mode,tax_rate,created_by,assigned_to,order_type)
 values(v_source.restaurant_id,v_source.table_id,v_source.source,'submitted',v_source.guest_count,v_source.customer_name,v_source.customer_id,v_source.customer_phone,'Split from order '||v_source.order_number,0,0,0,0,'none',0,auth.uid(),v_source.assigned_to,v_source.order_type)
 returning id into v_new;
 for v_line in select value from jsonb_array_elements(p_item_quantities) loop
  if coalesce(v_line.value->>'item_id','') !~* '^[0-9a-f-]{36}
 or coalesce(v_line.value->>'quantity','') !~ '^[1-9][0-9]{0,2}$' then
 then raise exception 'Invalid split item' using errcode='22023'; end if;
  v_quantity:=(v_line.value->>'quantity')::integer;
  select * into v_item from public.restaurant_order_items where id=(v_line.value->>'item_id')::uuid and restaurant_id=p_restaurant_id and order_id=p_source_order_id and status<>'cancelled' for update;
  if not found or v_quantity>v_item.quantity then raise exception 'Split quantity exceeds the remaining item quantity' using errcode='22023'; end if;
  insert into public.restaurant_order_items(restaurant_id,order_id,menu_item_id,item_name,quantity,unit_price_paise,options,special_instructions,status)
  values(p_restaurant_id,v_new,v_item.menu_item_id,v_item.item_name,v_quantity,v_item.unit_price_paise,v_item.options,v_item.special_instructions,'pending');
  if v_quantity=v_item.quantity then update public.restaurant_order_items set status='cancelled',updated_at=now() where id=v_item.id and restaurant_id=p_restaurant_id;
  else update public.restaurant_order_items set quantity=quantity-v_quantity,updated_at=now() where id=v_item.id and restaurant_id=p_restaurant_id; end if;
 end loop;
 select coalesce(sum(quantity*unit_price_paise),0)::bigint into v_sub from public.restaurant_order_items where restaurant_id=p_restaurant_id and order_id=v_new and status<>'cancelled';
 if v_sub=0 then raise exception 'No billable items were split' using errcode='22023'; end if;
 update public.restaurant_orders set subtotal_paise=v_sub::integer,total_paise=v_sub::integer where id=v_new and restaurant_id=p_restaurant_id;
 update public.restaurant_orders set subtotal_paise=(select coalesce(sum(quantity*unit_price_paise),0)::integer from public.restaurant_order_items where restaurant_id=p_restaurant_id and order_id=p_source_order_id and status<>'cancelled'),updated_at=now()
 where id=p_source_order_id and restaurant_id=p_restaurant_id;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,v_new,'new','Main');
 return v_new;
end $$;
revoke all on function public.split_billing_order(uuid,uuid,jsonb) from public,anon;
grant execute on function public.split_billing_order(uuid,uuid,jsonb) to authenticated;


create table if not exists public.billing_order_idempotency (
 restaurant_id uuid not null references public.restaurants(id) on delete restrict,
 idempotency_key text not null check(char_length(idempotency_key) between 8 and 160),
 order_id uuid not null,
 operation text not null check(operation in ('create','add_items')),
 created_at timestamptz not null default now(),
 primary key(restaurant_id,idempotency_key),
 foreign key(restaurant_id,order_id) references public.restaurant_orders(restaurant_id,id) on delete restrict
);
alter table public.billing_order_idempotency enable row level security;
revoke all on public.billing_order_idempotency from public,anon,authenticated;

create unique index if not exists restaurant_orders_billing_reference_uidx
 on public.restaurant_orders(restaurant_id,billing_reference) where billing_reference is not null;

create or replace function public.create_billing_order(
 p_restaurant_id uuid,p_order_type text,p_table_id uuid,p_customer_id uuid,
 p_customer_name text,p_customer_phone text,p_notes text,p_items jsonb,p_idempotency_key text
) returns uuid language plpgsql security definer set search_path='' as $$
declare v_user uuid:=auth.uid();v_order uuid;v_item jsonb;v_menu public.menu_items%rowtype;v_qty integer;v_sub bigint:=0;v_source text;
begin
 if v_user is null then raise exception 'Authentication required' using errcode='28000'; end if;
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_order_type not in ('dine_in','delivery','takeaway','counter') then raise exception 'Invalid order type' using errcode='22023'; end if;
 if p_idempotency_key is null or char_length(p_idempotency_key) not between 8 and 160 then raise exception 'A valid order reference is required' using errcode='22023'; end if;
 select order_id into v_order from public.billing_order_idempotency where restaurant_id=p_restaurant_id and idempotency_key=p_idempotency_key;
 if v_order is not null then return v_order; end if;
 if p_order_type='dine_in' then
  if p_table_id is null or not exists(select 1 from public.dining_tables where id=p_table_id and restaurant_id=p_restaurant_id and status='available') then raise exception 'Select an available table for dine-in' using errcode='55000'; end if;
 elsif p_table_id is not null then raise exception 'Only dine-in orders can use a table' using errcode='22023'; end if;
 if p_customer_id is not null and not exists(select 1 from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active) then raise exception 'Customer not found' using errcode='P0002'; end if;
 if jsonb_typeof(p_items)<>'array' or jsonb_array_length(p_items) not between 1 and 100 then raise exception 'Add one or more valid items' using errcode='22023'; end if;
 for v_item in select value from jsonb_array_elements(p_items) loop
  if coalesce(v_item->>'menu_item_id','') !~* '^[0-9a-f-]{36}
 or coalesce(v_item->>'quantity','') !~ '^[1-9][0-9]{0,2}$' then
 then raise exception 'Invalid order item or quantity' using errcode='22023'; end if;
  v_qty:=(v_item->>'quantity')::integer;
  select * into v_menu from public.menu_items where id=(v_item->>'menu_item_id')::uuid and restaurant_id=p_restaurant_id and is_available=true;
  if not found then raise exception 'A selected menu item is unavailable' using errcode='55000'; end if;
  v_sub:=v_sub+v_menu.price_paise::bigint*v_qty;
  if v_sub>100000000 then raise exception 'Order total exceeds the allowed limit' using errcode='22003'; end if;
 end loop;
 v_source:=case p_order_type when 'delivery' then 'delivery' when 'takeaway' then 'takeaway' when 'counter' then 'counter' else 'billing' end;
 insert into public.restaurant_orders(restaurant_id,created_by,cashier_user_id,table_id,order_type,source,status,guest_count,customer_id,customer_name,customer_phone,notes,subtotal_paise,discount_paise,tax_paise,total_paise,tax_mode,tax_rate,billing_reference,submitted_at)
 values(p_restaurant_id,v_user,v_user,p_table_id,p_order_type,v_source,'submitted',1,p_customer_id,left(coalesce(p_customer_name,''),120),left(coalesce(p_customer_phone,''),20),left(coalesce(p_notes,''),1000),v_sub::integer,0,0,v_sub::integer,'none',0,p_idempotency_key,now())
 returning id into v_order;
 for v_item in select value from jsonb_array_elements(p_items) loop
  v_qty:=(v_item->>'quantity')::integer;
  select * into v_menu from public.menu_items where id=(v_item->>'menu_item_id')::uuid and restaurant_id=p_restaurant_id and is_available=true;
  insert into public.restaurant_order_items(restaurant_id,order_id,menu_item_id,item_name,quantity,unit_price_paise,options,special_instructions)
  values(p_restaurant_id,v_order,v_menu.id,v_menu.name,v_qty,v_menu.price_paise,'[]'::jsonb,left(coalesce(v_item->>'special_instructions',''),500));
 end loop;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,v_order,'new','Main');
 if p_table_id is not null then update public.dining_tables set status='occupied',updated_at=now() where id=p_table_id and restaurant_id=p_restaurant_id; end if;
 insert into public.billing_order_idempotency(restaurant_id,idempotency_key,order_id,operation) values(p_restaurant_id,p_idempotency_key,v_order,'create');
 return v_order;
exception when unique_violation then
 select order_id into v_order from public.billing_order_idempotency where restaurant_id=p_restaurant_id and idempotency_key=p_idempotency_key;
 if v_order is not null then return v_order; end if;
 raise;
end $$;
revoke all on function public.create_billing_order(uuid,text,uuid,uuid,text,text,text,jsonb,text) from public,anon;
grant execute on function public.create_billing_order(uuid,text,uuid,uuid,text,text,text,jsonb,text) to authenticated;

create or replace function public.add_items_to_billing_order(
 p_restaurant_id uuid,p_order_id uuid,p_items jsonb,p_idempotency_key text
) returns void language plpgsql security definer set search_path='' as $$
declare v_order public.restaurant_orders%rowtype;v_item jsonb;v_menu public.menu_items%rowtype;v_qty integer;
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_idempotency_key is null or char_length(p_idempotency_key) not between 8 and 160 then raise exception 'A valid update reference is required' using errcode='22023'; end if;
 select * into v_order from public.restaurant_orders where id=p_order_id and restaurant_id=p_restaurant_id for update;
 if not found or v_order.status in ('completed','cancelled','voided') then raise exception 'Only open bills can be edited' using errcode='55000'; end if;
 if exists(select 1 from public.billing_order_idempotency where restaurant_id=p_restaurant_id and idempotency_key=p_idempotency_key) then return; end if;
 if jsonb_typeof(p_items)<>'array' or jsonb_array_length(p_items) not between 1 and 100 then raise exception 'Add one or more items' using errcode='22023'; end if;
 for v_item in select value from jsonb_array_elements(p_items) loop
  if coalesce(v_item->>'menu_item_id','') !~* '^[0-9a-f-]{36}
 or coalesce(v_item->>'quantity','') !~ '^[1-9][0-9]{0,2}$' then
 then raise exception 'Invalid order item' using errcode='22023'; end if;
  v_qty:=(v_item->>'quantity')::integer;
  select * into v_menu from public.menu_items where id=(v_item->>'menu_item_id')::uuid and restaurant_id=p_restaurant_id and is_available=true;
  if not found then raise exception 'A selected menu item is unavailable' using errcode='55000'; end if;
  insert into public.restaurant_order_items(restaurant_id,order_id,menu_item_id,item_name,quantity,unit_price_paise,options,special_instructions)
  values(p_restaurant_id,p_order_id,v_menu.id,v_menu.name,v_qty,v_menu.price_paise,'[]'::jsonb,left(coalesce(v_item->>'special_instructions',''),500));
 end loop;
 update public.restaurant_orders set subtotal_paise=(select coalesce(sum(quantity*unit_price_paise),0)::integer from public.restaurant_order_items where restaurant_id=p_restaurant_id and order_id=p_order_id and status<>'cancelled'),updated_at=now()
 where id=p_order_id and restaurant_id=p_restaurant_id;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,p_order_id,'new','Main');
end $$;
revoke all on function public.add_items_to_billing_order(uuid,uuid,jsonb,text) from public,anon;
grant execute on function public.add_items_to_billing_order(uuid,uuid,jsonb,text) to authenticated;

create or replace function public.record_billing_customer_credit(
 p_restaurant_id uuid,p_customer_id uuid,p_amount_paise bigint,p_entry_type text,p_reference text,p_description text default ''
) returns jsonb language plpgsql security definer set search_path='' as $$
declare v_customer public.billing_customers%rowtype;v_outstanding bigint;v_user uuid:=auth.uid();v_entry uuid;
begin
 if v_user is null or not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_amount_paise is null or p_amount_paise<=0 or p_entry_type not in ('charge','payment','advance','refund','adjustment') then raise exception 'Invalid customer ledger entry' using errcode='22023'; end if;
 select * into v_customer from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active for update;
 if not found then raise exception 'Customer not found' using errcode='P0002'; end if;
 select coalesce(sum(amount_paise),0) into v_outstanding from public.billing_customer_ledger where restaurant_id=p_restaurant_id and customer_id=p_customer_id;
 if p_entry_type='charge' and v_outstanding+p_amount_paise>v_customer.credit_limit_paise then raise exception 'Customer credit limit would be exceeded' using errcode='22023'; end if;
 insert into public.billing_customer_ledger(restaurant_id,customer_id,entry_type,amount_paise,reference,description,created_by)
 values(p_restaurant_id,p_customer_id,p_entry_type,case when p_entry_type in ('charge') then p_amount_paise else -p_amount_paise end,left(coalesce(p_reference,''),160),left(coalesce(p_description,''),500),v_user) returning id into v_entry;
 select coalesce(sum(amount_paise),0) into v_outstanding from public.billing_customer_ledger where restaurant_id=p_restaurant_id and customer_id=p_customer_id;
 return jsonb_build_object('entry_id',v_entry,'outstanding_paise',v_outstanding,'credit_limit_paise',v_customer.credit_limit_paise,'available_credit_paise',greatest(0,v_customer.credit_limit_paise-v_outstanding));
end $$;
revoke all on function public.record_billing_customer_credit(uuid,uuid,bigint,text,text,text) from public,anon;
grant execute on function public.record_billing_customer_credit(uuid,uuid,bigint,text,text,text) to authenticated;

create or replace function public.adjust_billing_customer_wallet(
 p_restaurant_id uuid,p_customer_id uuid,p_amount_paise bigint,p_type text,p_reference text
) returns bigint language plpgsql security definer set search_path='' as $$
declare v_customer public.billing_customers%rowtype;v_new bigint;v_user uuid:=auth.uid();
begin
 if v_user is null or not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_amount_paise is null or p_amount_paise<=0 or p_type not in ('top_up','payment','refund','adjustment') then raise exception 'Invalid wallet transaction' using errcode='22023'; end if;
 select * into v_customer from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active for update;
 if not found then raise exception 'Customer not found' using errcode='P0002'; end if;
 v_new:=v_customer.wallet_balance_paise+case when p_type in ('top_up','refund') then p_amount_paise else -p_amount_paise end;
 if v_new<0 then raise exception 'Insufficient wallet balance' using errcode='22023'; end if;
 update public.billing_customers set wallet_balance_paise=v_new,updated_at=now() where id=p_customer_id and restaurant_id=p_restaurant_id;
 insert into public.billing_customer_wallet_transactions(restaurant_id,customer_id,amount_paise,transaction_type,reference,created_by)
 values(p_restaurant_id,p_customer_id,case when p_type in ('top_up','refund') then p_amount_paise else -p_amount_paise end,p_type,left(coalesce(p_reference,''),160),v_user);
 return v_new;
end $$;
revoke all on function public.adjust_billing_customer_wallet(uuid,uuid,bigint,text,text) from public,anon;
grant execute on function public.adjust_billing_customer_wallet(uuid,uuid,bigint,text,text) to authenticated;

create or replace function public.adjust_billing_customer_loyalty(
 p_restaurant_id uuid,p_customer_id uuid,p_points bigint,p_type text,p_reference text
) returns bigint language plpgsql security definer set search_path='' as $$
declare v_customer public.billing_customers%rowtype;v_new bigint;v_user uuid:=auth.uid();
begin
 if v_user is null or not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_points is null or p_points<=0 or p_type not in ('earn','redeem','adjustment','expire') then raise exception 'Invalid loyalty transaction' using errcode='22023'; end if;
 select * into v_customer from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active for update;
 if not found then raise exception 'Customer not found' using errcode='P0002'; end if;
 v_new:=v_customer.loyalty_points+case when p_type='earn' then p_points else -p_points end;
 if v_new<0 then raise exception 'Insufficient loyalty points' using errcode='22023'; end if;
 update public.billing_customers set loyalty_points=v_new,updated_at=now() where id=p_customer_id and restaurant_id=p_restaurant_id;
 insert into public.billing_loyalty_transactions(restaurant_id,customer_id,points,transaction_type,reference,created_by)
 values(p_restaurant_id,p_customer_id,case when p_type='earn' then p_points else -p_points end,p_type,left(coalesce(p_reference,''),160),v_user);
 return v_new;
end $$;
revoke all on function public.adjust_billing_customer_loyalty(uuid,uuid,bigint,text,text) from public,anon;
grant execute on function public.adjust_billing_customer_loyalty(uuid,uuid,bigint,text,text) to authenticated;

commit;
notify pgrst
 then raise exception 'Invalid saved bill line' using errcode='22023'; end if;
 end loop;
 if p_table_id is not null and not exists(select 1 from public.dining_tables where id=p_table_id and restaurant_id=p_restaurant_id) then raise exception 'Table not found' using errcode='P0002'; end if;
 if p_customer_id is not null and not exists(select 1 from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active) then raise exception 'Customer not found' using errcode='P0002'; end if;
 insert into public.billing_saved_bills(id,restaurant_id,created_by,customer_id,bill_name,order_type,table_id,customer_name,customer_phone,notes,items,state,updated_at)
 values(v_id,p_restaurant_id,v_user,p_customer_id,left(coalesce(nullif(trim(p_bill_name),''),'Held bill'),120),p_order_type,p_table_id,left(coalesce(p_customer_name,''),120),left(coalesce(p_customer_phone,''),20),left(coalesce(p_notes,''),1000),p_items,p_state,now())
 on conflict(id) do update set customer_id=excluded.customer_id,bill_name=excluded.bill_name,order_type=excluded.order_type,table_id=excluded.table_id,customer_name=excluded.customer_name,customer_phone=excluded.customer_phone,notes=excluded.notes,items=excluded.items,state=excluded.state,updated_at=now()
 where billing_saved_bills.restaurant_id=p_restaurant_id and billing_saved_bills.created_by=v_user;
 if not found then raise exception 'Saved bill not found or not owned by this cashier' using errcode='42501'; end if;
 return v_id;
end $$;
revoke all on function public.save_billing_bill(uuid,uuid,text,text,uuid,uuid,text,text,text,jsonb,text) from public,anon;
grant execute on function public.save_billing_bill(uuid,uuid,text,text,uuid,uuid,text,text,text,jsonb,text) to authenticated;

create or replace function public.transfer_billing_order(p_restaurant_id uuid,p_order_id uuid,p_target_table_id uuid,p_target_cashier_id uuid default null)
returns void language plpgsql security definer set search_path='' as $$
declare v_order public.restaurant_orders%rowtype;
begin
 if auth.uid() is null then raise exception 'Authentication required' using errcode='28000'; end if;
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then raise exception 'Manager approval required to transfer bills' using errcode='42501'; end if;
 select * into v_order from public.restaurant_orders where id=p_order_id and restaurant_id=p_restaurant_id for update;
 if not found or v_order.status in ('completed','cancelled','voided') then raise exception 'Only open orders can be transferred' using errcode='55000'; end if;
 if p_target_table_id is not null and not exists(select 1 from public.dining_tables where id=p_target_table_id and restaurant_id=p_restaurant_id and status in ('available','occupied')) then raise exception 'Target table is unavailable' using errcode='55000'; end if;
 if p_target_cashier_id is not null and not exists(select 1 from public.restaurant_memberships where restaurant_id=p_restaurant_id and user_id=p_target_cashier_id and status='active' and role in ('owner','manager','cashier')) then raise exception 'Target cashier is not an active billing user' using errcode='22023'; end if;
 update public.restaurant_orders set table_id=p_target_table_id,cashier_user_id=coalesce(p_target_cashier_id,cashier_user_id),updated_at=now()
 where id=p_order_id and restaurant_id=p_restaurant_id;
 if p_target_table_id is not null then update public.dining_tables set status='occupied',updated_at=now() where id=p_target_table_id and restaurant_id=p_restaurant_id; end if;
end $$;
revoke all on function public.transfer_billing_order(uuid,uuid,uuid,uuid) from public,anon;
grant execute on function public.transfer_billing_order(uuid,uuid,uuid,uuid) to authenticated;

create or replace function public.set_billing_order_customer(p_restaurant_id uuid,p_order_id uuid,p_customer_id uuid,p_customer_name text,p_customer_phone text)
returns void language plpgsql security definer set search_path='' as $$
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if not exists(select 1 from public.restaurant_orders where id=p_order_id and restaurant_id=p_restaurant_id and status not in ('completed','cancelled','voided')) then raise exception 'Only open orders can be changed' using errcode='55000'; end if;
 if p_customer_id is not null and not exists(select 1 from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active) then raise exception 'Customer not found' using errcode='P0002'; end if;
 update public.restaurant_orders set customer_id=p_customer_id,customer_name=left(coalesce(p_customer_name,''),120),customer_phone=left(coalesce(p_customer_phone,''),20),updated_at=now()
 where id=p_order_id and restaurant_id=p_restaurant_id;
end $$;
revoke all on function public.set_billing_order_customer(uuid,uuid,uuid,text,text) from public,anon;
grant execute on function public.set_billing_order_customer(uuid,uuid,uuid,text,text) to authenticated;


create or replace function public.update_billing_order_item(
 p_restaurant_id uuid,p_order_item_id uuid,p_quantity integer,p_special_instructions text,p_cancel boolean default false
) returns void language plpgsql security definer set search_path='' as $$
declare v_order_id uuid; v_status text;
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 select order_id,status into v_order_id,v_status from public.restaurant_order_items
 where id=p_order_item_id and restaurant_id=p_restaurant_id for update;
 if not found then raise exception 'Order item not found' using errcode='P0002'; end if;
 if not exists(select 1 from public.restaurant_orders where id=v_order_id and restaurant_id=p_restaurant_id and status not in ('completed','cancelled','voided')) then raise exception 'Only open orders can be edited' using errcode='55000'; end if;
 if p_cancel then
  update public.restaurant_order_items set status='cancelled',updated_at=now() where id=p_order_item_id and restaurant_id=p_restaurant_id;
 elsif p_quantity between 1 and 999 then
  update public.restaurant_order_items set quantity=p_quantity,special_instructions=left(coalesce(p_special_instructions,''),500),updated_at=now()
   where id=p_order_item_id and restaurant_id=p_restaurant_id;
 else raise exception 'Quantity must be between 1 and 999' using errcode='22023';
 end if;
 update public.restaurant_orders set subtotal_paise=(select coalesce(sum(quantity*unit_price_paise),0)::integer from public.restaurant_order_items where restaurant_id=p_restaurant_id and order_id=v_order_id and status<>'cancelled'),updated_at=now()
 where id=v_order_id and restaurant_id=p_restaurant_id;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,v_order_id,'new','Main');
end $$;
revoke all on function public.update_billing_order_item(uuid,uuid,integer,text,boolean) from public,anon;
grant execute on function public.update_billing_order_item(uuid,uuid,integer,text,boolean) to authenticated;

create or replace function public.cancel_billing_order(p_restaurant_id uuid,p_order_id uuid,p_reason text)
returns void language plpgsql security definer set search_path='' as $$
declare v_table uuid;
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 select table_id into v_table from public.restaurant_orders where id=p_order_id and restaurant_id=p_restaurant_id and status not in ('completed','cancelled','voided') for update;
 if not found then raise exception 'Order cannot be cancelled' using errcode='55000'; end if;
 update public.restaurant_order_items set status='cancelled',updated_at=now() where restaurant_id=p_restaurant_id and order_id=p_order_id and status<>'cancelled';
 update public.kitchen_tickets set status='cancelled',updated_at=now() where restaurant_id=p_restaurant_id and order_id=p_order_id;
 update public.restaurant_orders set status='cancelled',notes=concat_ws(E'\\n',nullif(notes,''),'Cancellation: '||left(coalesce(p_reason,'No reason supplied'),300)),updated_at=now()
 where id=p_order_id and restaurant_id=p_restaurant_id;
 if v_table is not null and not exists(select 1 from public.restaurant_orders where restaurant_id=p_restaurant_id and table_id=v_table and id<>p_order_id and status not in ('completed','cancelled','voided')) then
  update public.dining_tables set status='available',updated_at=now() where id=v_table and restaurant_id=p_restaurant_id;
 end if;
end $$;
revoke all on function public.cancel_billing_order(uuid,uuid,text) from public,anon;
grant execute on function public.cancel_billing_order(uuid,uuid,text) to authenticated;

create or replace function public.merge_billing_orders(p_restaurant_id uuid,p_target_order_id uuid,p_source_order_id uuid)
returns void language plpgsql security definer set search_path='' as $$
declare v_target public.restaurant_orders%rowtype; v_source public.restaurant_orders%rowtype;
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then raise exception 'Manager approval required to merge bills' using errcode='42501'; end if;
 if p_target_order_id=p_source_order_id then raise exception 'Choose two different bills' using errcode='22023'; end if;
 select * into v_target from public.restaurant_orders where id=p_target_order_id and restaurant_id=p_restaurant_id for update;
 select * into v_source from public.restaurant_orders where id=p_source_order_id and restaurant_id=p_restaurant_id for update;
 if v_target.id is null or v_source.id is null or v_target.status in ('completed','cancelled','voided') or v_source.status in ('completed','cancelled','voided') then raise exception 'Only open bills can be merged' using errcode='55000'; end if;
 update public.restaurant_order_items set order_id=p_target_order_id,updated_at=now() where restaurant_id=p_restaurant_id and order_id=p_source_order_id;
 update public.kitchen_tickets set status='cancelled',updated_at=now() where restaurant_id=p_restaurant_id and order_id=p_source_order_id;
 update public.restaurant_orders set status='cancelled',notes=concat_ws(E'\\n',nullif(notes,''),'Merged into order '||v_target.order_number),updated_at=now()
 where id=p_source_order_id and restaurant_id=p_restaurant_id;
 update public.restaurant_orders set subtotal_paise=(select coalesce(sum(quantity*unit_price_paise),0)::integer from public.restaurant_order_items where restaurant_id=p_restaurant_id and order_id=p_target_order_id and status<>'cancelled'),updated_at=now()
 where id=p_target_order_id and restaurant_id=p_restaurant_id;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,p_target_order_id,'new','Main');
end $$;
revoke all on function public.merge_billing_orders(uuid,uuid,uuid) from public,anon;
grant execute on function public.merge_billing_orders(uuid,uuid,uuid) to authenticated;

create or replace function public.reopen_billing_order(p_restaurant_id uuid,p_order_id uuid)
returns void language plpgsql security definer set search_path='' as $$
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then raise exception 'Only an owner or manager may reopen a bill' using errcode='42501'; end if;
 perform 1 from public.restaurant_orders where id=p_order_id and restaurant_id=p_restaurant_id and status='completed' for update;
 if not found then raise exception 'Only completed bills can be reopened' using errcode='55000'; end if;
 if exists(select 1 from public.payment_transactions where restaurant_id=p_restaurant_id and order_id=p_order_id and status in ('paid','partially_refunded')) then
  raise exception 'This bill has recorded payments. Process a controlled refund or adjustment before reopening.' using errcode='55000';
 end if;
 update public.restaurant_orders set status='submitted',updated_at=now() where id=p_order_id and restaurant_id=p_restaurant_id;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,p_order_id,'new','Main');
end $$;
revoke all on function public.reopen_billing_order(uuid,uuid) from public,anon;
grant execute on function public.reopen_billing_order(uuid,uuid) to authenticated;

create or replace function public.split_billing_order(p_restaurant_id uuid,p_source_order_id uuid,p_item_quantities jsonb)
returns uuid language plpgsql security definer set search_path='' as $$
declare v_source public.restaurant_orders%rowtype; v_new uuid; v_line record; v_item public.restaurant_order_items%rowtype; v_quantity integer; v_sub bigint:=0;
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then raise exception 'Manager approval required to split bills' using errcode='42501'; end if;
 if jsonb_typeof(p_item_quantities)<>'array' or jsonb_array_length(p_item_quantities)=0 then raise exception 'Select items to move to the new bill' using errcode='22023'; end if;
 select * into v_source from public.restaurant_orders where id=p_source_order_id and restaurant_id=p_restaurant_id for update;
 if not found or v_source.status in ('completed','cancelled','voided') then raise exception 'Only open bills can be split' using errcode='55000'; end if;
 insert into public.restaurant_orders(restaurant_id,table_id,source,status,guest_count,customer_name,customer_id,customer_phone,notes,subtotal_paise,discount_paise,tax_paise,total_paise,tax_mode,tax_rate,created_by,assigned_to,order_type)
 values(v_source.restaurant_id,v_source.table_id,v_source.source,'submitted',v_source.guest_count,v_source.customer_name,v_source.customer_id,v_source.customer_phone,'Split from order '||v_source.order_number,0,0,0,0,'none',0,auth.uid(),v_source.assigned_to,v_source.order_type)
 returning id into v_new;
 for v_line in select value from jsonb_array_elements(p_item_quantities) loop
  if coalesce(v_line.value->>'item_id','') !~* '^[0-9a-f-]{36}
 or coalesce(v_line.value->>'quantity','') !~ '^[1-9][0-9]{0,2}$' then
 then raise exception 'Invalid split item' using errcode='22023'; end if;
  v_quantity:=(v_line.value->>'quantity')::integer;
  select * into v_item from public.restaurant_order_items where id=(v_line.value->>'item_id')::uuid and restaurant_id=p_restaurant_id and order_id=p_source_order_id and status<>'cancelled' for update;
  if not found or v_quantity>v_item.quantity then raise exception 'Split quantity exceeds the remaining item quantity' using errcode='22023'; end if;
  insert into public.restaurant_order_items(restaurant_id,order_id,menu_item_id,item_name,quantity,unit_price_paise,options,special_instructions,status)
  values(p_restaurant_id,v_new,v_item.menu_item_id,v_item.item_name,v_quantity,v_item.unit_price_paise,v_item.options,v_item.special_instructions,'pending');
  if v_quantity=v_item.quantity then update public.restaurant_order_items set status='cancelled',updated_at=now() where id=v_item.id and restaurant_id=p_restaurant_id;
  else update public.restaurant_order_items set quantity=quantity-v_quantity,updated_at=now() where id=v_item.id and restaurant_id=p_restaurant_id; end if;
 end loop;
 select coalesce(sum(quantity*unit_price_paise),0)::bigint into v_sub from public.restaurant_order_items where restaurant_id=p_restaurant_id and order_id=v_new and status<>'cancelled';
 if v_sub=0 then raise exception 'No billable items were split' using errcode='22023'; end if;
 update public.restaurant_orders set subtotal_paise=v_sub::integer,total_paise=v_sub::integer where id=v_new and restaurant_id=p_restaurant_id;
 update public.restaurant_orders set subtotal_paise=(select coalesce(sum(quantity*unit_price_paise),0)::integer from public.restaurant_order_items where restaurant_id=p_restaurant_id and order_id=p_source_order_id and status<>'cancelled'),updated_at=now()
 where id=p_source_order_id and restaurant_id=p_restaurant_id;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,v_new,'new','Main');
 return v_new;
end $$;
revoke all on function public.split_billing_order(uuid,uuid,jsonb) from public,anon;
grant execute on function public.split_billing_order(uuid,uuid,jsonb) to authenticated;


create table if not exists public.billing_order_idempotency (
 restaurant_id uuid not null references public.restaurants(id) on delete restrict,
 idempotency_key text not null check(char_length(idempotency_key) between 8 and 160),
 order_id uuid not null,
 operation text not null check(operation in ('create','add_items')),
 created_at timestamptz not null default now(),
 primary key(restaurant_id,idempotency_key),
 foreign key(restaurant_id,order_id) references public.restaurant_orders(restaurant_id,id) on delete restrict
);
alter table public.billing_order_idempotency enable row level security;
revoke all on public.billing_order_idempotency from public,anon,authenticated;

create unique index if not exists restaurant_orders_billing_reference_uidx
 on public.restaurant_orders(restaurant_id,billing_reference) where billing_reference is not null;

create or replace function public.create_billing_order(
 p_restaurant_id uuid,p_order_type text,p_table_id uuid,p_customer_id uuid,
 p_customer_name text,p_customer_phone text,p_notes text,p_items jsonb,p_idempotency_key text
) returns uuid language plpgsql security definer set search_path='' as $$
declare v_user uuid:=auth.uid();v_order uuid;v_item jsonb;v_menu public.menu_items%rowtype;v_qty integer;v_sub bigint:=0;v_source text;
begin
 if v_user is null then raise exception 'Authentication required' using errcode='28000'; end if;
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_order_type not in ('dine_in','delivery','takeaway','counter') then raise exception 'Invalid order type' using errcode='22023'; end if;
 if p_idempotency_key is null or char_length(p_idempotency_key) not between 8 and 160 then raise exception 'A valid order reference is required' using errcode='22023'; end if;
 select order_id into v_order from public.billing_order_idempotency where restaurant_id=p_restaurant_id and idempotency_key=p_idempotency_key;
 if v_order is not null then return v_order; end if;
 if p_order_type='dine_in' then
  if p_table_id is null or not exists(select 1 from public.dining_tables where id=p_table_id and restaurant_id=p_restaurant_id and status='available') then raise exception 'Select an available table for dine-in' using errcode='55000'; end if;
 elsif p_table_id is not null then raise exception 'Only dine-in orders can use a table' using errcode='22023'; end if;
 if p_customer_id is not null and not exists(select 1 from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active) then raise exception 'Customer not found' using errcode='P0002'; end if;
 if jsonb_typeof(p_items)<>'array' or jsonb_array_length(p_items) not between 1 and 100 then raise exception 'Add one or more valid items' using errcode='22023'; end if;
 for v_item in select value from jsonb_array_elements(p_items) loop
  if coalesce(v_item->>'menu_item_id','') !~* '^[0-9a-f-]{36}
 or coalesce(v_item->>'quantity','') !~ '^[1-9][0-9]{0,2}$' then
 then raise exception 'Invalid order item or quantity' using errcode='22023'; end if;
  v_qty:=(v_item->>'quantity')::integer;
  select * into v_menu from public.menu_items where id=(v_item->>'menu_item_id')::uuid and restaurant_id=p_restaurant_id and is_available=true;
  if not found then raise exception 'A selected menu item is unavailable' using errcode='55000'; end if;
  v_sub:=v_sub+v_menu.price_paise::bigint*v_qty;
  if v_sub>100000000 then raise exception 'Order total exceeds the allowed limit' using errcode='22003'; end if;
 end loop;
 v_source:=case p_order_type when 'delivery' then 'delivery' when 'takeaway' then 'takeaway' when 'counter' then 'counter' else 'billing' end;
 insert into public.restaurant_orders(restaurant_id,created_by,cashier_user_id,table_id,order_type,source,status,guest_count,customer_id,customer_name,customer_phone,notes,subtotal_paise,discount_paise,tax_paise,total_paise,tax_mode,tax_rate,billing_reference,submitted_at)
 values(p_restaurant_id,v_user,v_user,p_table_id,p_order_type,v_source,'submitted',1,p_customer_id,left(coalesce(p_customer_name,''),120),left(coalesce(p_customer_phone,''),20),left(coalesce(p_notes,''),1000),v_sub::integer,0,0,v_sub::integer,'none',0,p_idempotency_key,now())
 returning id into v_order;
 for v_item in select value from jsonb_array_elements(p_items) loop
  v_qty:=(v_item->>'quantity')::integer;
  select * into v_menu from public.menu_items where id=(v_item->>'menu_item_id')::uuid and restaurant_id=p_restaurant_id and is_available=true;
  insert into public.restaurant_order_items(restaurant_id,order_id,menu_item_id,item_name,quantity,unit_price_paise,options,special_instructions)
  values(p_restaurant_id,v_order,v_menu.id,v_menu.name,v_qty,v_menu.price_paise,'[]'::jsonb,left(coalesce(v_item->>'special_instructions',''),500));
 end loop;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,v_order,'new','Main');
 if p_table_id is not null then update public.dining_tables set status='occupied',updated_at=now() where id=p_table_id and restaurant_id=p_restaurant_id; end if;
 insert into public.billing_order_idempotency(restaurant_id,idempotency_key,order_id,operation) values(p_restaurant_id,p_idempotency_key,v_order,'create');
 return v_order;
exception when unique_violation then
 select order_id into v_order from public.billing_order_idempotency where restaurant_id=p_restaurant_id and idempotency_key=p_idempotency_key;
 if v_order is not null then return v_order; end if;
 raise;
end $$;
revoke all on function public.create_billing_order(uuid,text,uuid,uuid,text,text,text,jsonb,text) from public,anon;
grant execute on function public.create_billing_order(uuid,text,uuid,uuid,text,text,text,jsonb,text) to authenticated;

create or replace function public.add_items_to_billing_order(
 p_restaurant_id uuid,p_order_id uuid,p_items jsonb,p_idempotency_key text
) returns void language plpgsql security definer set search_path='' as $$
declare v_order public.restaurant_orders%rowtype;v_item jsonb;v_menu public.menu_items%rowtype;v_qty integer;
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_idempotency_key is null or char_length(p_idempotency_key) not between 8 and 160 then raise exception 'A valid update reference is required' using errcode='22023'; end if;
 select * into v_order from public.restaurant_orders where id=p_order_id and restaurant_id=p_restaurant_id for update;
 if not found or v_order.status in ('completed','cancelled','voided') then raise exception 'Only open bills can be edited' using errcode='55000'; end if;
 if exists(select 1 from public.billing_order_idempotency where restaurant_id=p_restaurant_id and idempotency_key=p_idempotency_key) then return; end if;
 if jsonb_typeof(p_items)<>'array' or jsonb_array_length(p_items) not between 1 and 100 then raise exception 'Add one or more items' using errcode='22023'; end if;
 for v_item in select value from jsonb_array_elements(p_items) loop
  if coalesce(v_item->>'menu_item_id','') !~* '^[0-9a-f-]{36}
 or coalesce(v_item->>'quantity','') !~ '^[1-9][0-9]{0,2}$' then
 then raise exception 'Invalid order item' using errcode='22023'; end if;
  v_qty:=(v_item->>'quantity')::integer;
  select * into v_menu from public.menu_items where id=(v_item->>'menu_item_id')::uuid and restaurant_id=p_restaurant_id and is_available=true;
  if not found then raise exception 'A selected menu item is unavailable' using errcode='55000'; end if;
  insert into public.restaurant_order_items(restaurant_id,order_id,menu_item_id,item_name,quantity,unit_price_paise,options,special_instructions)
  values(p_restaurant_id,p_order_id,v_menu.id,v_menu.name,v_qty,v_menu.price_paise,'[]'::jsonb,left(coalesce(v_item->>'special_instructions',''),500));
 end loop;
 update public.restaurant_orders set subtotal_paise=(select coalesce(sum(quantity*unit_price_paise),0)::integer from public.restaurant_order_items where restaurant_id=p_restaurant_id and order_id=p_order_id and status<>'cancelled'),updated_at=now()
 where id=p_order_id and restaurant_id=p_restaurant_id;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,p_order_id,'new','Main');
end $$;
revoke all on function public.add_items_to_billing_order(uuid,uuid,jsonb,text) from public,anon;
grant execute on function public.add_items_to_billing_order(uuid,uuid,jsonb,text) to authenticated;

create or replace function public.record_billing_customer_credit(
 p_restaurant_id uuid,p_customer_id uuid,p_amount_paise bigint,p_entry_type text,p_reference text,p_description text default ''
) returns jsonb language plpgsql security definer set search_path='' as $$
declare v_customer public.billing_customers%rowtype;v_outstanding bigint;v_user uuid:=auth.uid();v_entry uuid;
begin
 if v_user is null or not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_amount_paise is null or p_amount_paise<=0 or p_entry_type not in ('charge','payment','advance','refund','adjustment') then raise exception 'Invalid customer ledger entry' using errcode='22023'; end if;
 select * into v_customer from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active for update;
 if not found then raise exception 'Customer not found' using errcode='P0002'; end if;
 select coalesce(sum(amount_paise),0) into v_outstanding from public.billing_customer_ledger where restaurant_id=p_restaurant_id and customer_id=p_customer_id;
 if p_entry_type='charge' and v_outstanding+p_amount_paise>v_customer.credit_limit_paise then raise exception 'Customer credit limit would be exceeded' using errcode='22023'; end if;
 insert into public.billing_customer_ledger(restaurant_id,customer_id,entry_type,amount_paise,reference,description,created_by)
 values(p_restaurant_id,p_customer_id,p_entry_type,case when p_entry_type in ('charge') then p_amount_paise else -p_amount_paise end,left(coalesce(p_reference,''),160),left(coalesce(p_description,''),500),v_user) returning id into v_entry;
 select coalesce(sum(amount_paise),0) into v_outstanding from public.billing_customer_ledger where restaurant_id=p_restaurant_id and customer_id=p_customer_id;
 return jsonb_build_object('entry_id',v_entry,'outstanding_paise',v_outstanding,'credit_limit_paise',v_customer.credit_limit_paise,'available_credit_paise',greatest(0,v_customer.credit_limit_paise-v_outstanding));
end $$;
revoke all on function public.record_billing_customer_credit(uuid,uuid,bigint,text,text,text) from public,anon;
grant execute on function public.record_billing_customer_credit(uuid,uuid,bigint,text,text,text) to authenticated;

create or replace function public.adjust_billing_customer_wallet(
 p_restaurant_id uuid,p_customer_id uuid,p_amount_paise bigint,p_type text,p_reference text
) returns bigint language plpgsql security definer set search_path='' as $$
declare v_customer public.billing_customers%rowtype;v_new bigint;v_user uuid:=auth.uid();
begin
 if v_user is null or not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_amount_paise is null or p_amount_paise<=0 or p_type not in ('top_up','payment','refund','adjustment') then raise exception 'Invalid wallet transaction' using errcode='22023'; end if;
 select * into v_customer from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active for update;
 if not found then raise exception 'Customer not found' using errcode='P0002'; end if;
 v_new:=v_customer.wallet_balance_paise+case when p_type in ('top_up','refund') then p_amount_paise else -p_amount_paise end;
 if v_new<0 then raise exception 'Insufficient wallet balance' using errcode='22023'; end if;
 update public.billing_customers set wallet_balance_paise=v_new,updated_at=now() where id=p_customer_id and restaurant_id=p_restaurant_id;
 insert into public.billing_customer_wallet_transactions(restaurant_id,customer_id,amount_paise,transaction_type,reference,created_by)
 values(p_restaurant_id,p_customer_id,case when p_type in ('top_up','refund') then p_amount_paise else -p_amount_paise end,p_type,left(coalesce(p_reference,''),160),v_user);
 return v_new;
end $$;
revoke all on function public.adjust_billing_customer_wallet(uuid,uuid,bigint,text,text) from public,anon;
grant execute on function public.adjust_billing_customer_wallet(uuid,uuid,bigint,text,text) to authenticated;

create or replace function public.adjust_billing_customer_loyalty(
 p_restaurant_id uuid,p_customer_id uuid,p_points bigint,p_type text,p_reference text
) returns bigint language plpgsql security definer set search_path='' as $$
declare v_customer public.billing_customers%rowtype;v_new bigint;v_user uuid:=auth.uid();
begin
 if v_user is null or not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_points is null or p_points<=0 or p_type not in ('earn','redeem','adjustment','expire') then raise exception 'Invalid loyalty transaction' using errcode='22023'; end if;
 select * into v_customer from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active for update;
 if not found then raise exception 'Customer not found' using errcode='P0002'; end if;
 v_new:=v_customer.loyalty_points+case when p_type='earn' then p_points else -p_points end;
 if v_new<0 then raise exception 'Insufficient loyalty points' using errcode='22023'; end if;
 update public.billing_customers set loyalty_points=v_new,updated_at=now() where id=p_customer_id and restaurant_id=p_restaurant_id;
 insert into public.billing_loyalty_transactions(restaurant_id,customer_id,points,transaction_type,reference,created_by)
 values(p_restaurant_id,p_customer_id,case when p_type='earn' then p_points else -p_points end,p_type,left(coalesce(p_reference,''),160),v_user);
 return v_new;
end $$;
revoke all on function public.adjust_billing_customer_loyalty(uuid,uuid,bigint,text,text) from public,anon;
grant execute on function public.adjust_billing_customer_loyalty(uuid,uuid,bigint,text,text) to authenticated;

commit;
notify pgrst

  or coalesce(v_item->>'quantity','') !~ '^[1-9][0-9]{0,2} using errcode='22023'; end if;
  v_qty:=(v_item->>'quantity')::integer;
  select * into v_menu from public.menu_items where id=(v_item->>'menu_item_id')::uuid and restaurant_id=p_restaurant_id and is_available=true;
  if not found then raise exception 'A selected menu item is unavailable' using errcode='55000'; end if;
  v_sub:=v_sub+v_menu.price_paise::bigint*v_qty;
  if v_sub>100000000 then raise exception 'Order total exceeds the allowed limit' using errcode='22003'; end if;
 end loop;
 v_source:=case p_order_type when 'delivery' then 'delivery' when 'takeaway' then 'takeaway' when 'counter' then 'counter' else 'billing' end;
 insert into public.restaurant_orders(restaurant_id,created_by,cashier_user_id,table_id,order_type,source,status,guest_count,customer_id,customer_name,customer_phone,notes,subtotal_paise,discount_paise,tax_paise,total_paise,tax_mode,tax_rate,billing_reference,submitted_at)
 values(p_restaurant_id,v_user,v_user,p_table_id,p_order_type,v_source,'submitted',1,p_customer_id,left(coalesce(p_customer_name,''),120),left(coalesce(p_customer_phone,''),20),left(coalesce(p_notes,''),1000),v_sub::integer,0,0,v_sub::integer,'none',0,p_idempotency_key,now())
 returning id into v_order;
 for v_item in select value from jsonb_array_elements(p_items) loop
  v_qty:=(v_item->>'quantity')::integer;
  select * into v_menu from public.menu_items where id=(v_item->>'menu_item_id')::uuid and restaurant_id=p_restaurant_id and is_available=true;
  insert into public.restaurant_order_items(restaurant_id,order_id,menu_item_id,item_name,quantity,unit_price_paise,options,special_instructions)
  values(p_restaurant_id,v_order,v_menu.id,v_menu.name,v_qty,v_menu.price_paise,'[]'::jsonb,left(coalesce(v_item->>'special_instructions',''),500));
 end loop;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,v_order,'new','Main');
 if p_table_id is not null then update public.dining_tables set status='occupied',updated_at=now() where id=p_table_id and restaurant_id=p_restaurant_id; end if;
 insert into public.billing_order_idempotency(restaurant_id,idempotency_key,order_id,operation) values(p_restaurant_id,p_idempotency_key,v_order,'create');
 return v_order;
exception when unique_violation then
 select order_id into v_order from public.billing_order_idempotency where restaurant_id=p_restaurant_id and idempotency_key=p_idempotency_key;
 if v_order is not null then return v_order; end if;
 raise;
end $$;
revoke all on function public.create_billing_order(uuid,text,uuid,uuid,text,text,text,jsonb,text) from public,anon;
grant execute on function public.create_billing_order(uuid,text,uuid,uuid,text,text,text,jsonb,text) to authenticated;

create or replace function public.add_items_to_billing_order(
 p_restaurant_id uuid,p_order_id uuid,p_items jsonb,p_idempotency_key text
) returns void language plpgsql security definer set search_path='' as $$
declare v_order public.restaurant_orders%rowtype;v_item jsonb;v_menu public.menu_items%rowtype;v_qty integer;
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_idempotency_key is null or char_length(p_idempotency_key) not between 8 and 160 then raise exception 'A valid update reference is required' using errcode='22023'; end if;
 select * into v_order from public.restaurant_orders where id=p_order_id and restaurant_id=p_restaurant_id for update;
 if not found or v_order.status in ('completed','cancelled','voided') then raise exception 'Only open bills can be edited' using errcode='55000'; end if;
 if exists(select 1 from public.billing_order_idempotency where restaurant_id=p_restaurant_id and idempotency_key=p_idempotency_key) then return; end if;
 if jsonb_typeof(p_items)<>'array' or jsonb_array_length(p_items) not between 1 and 100 then raise exception 'Add one or more items' using errcode='22023'; end if;
 for v_item in select value from jsonb_array_elements(p_items) loop
  if coalesce(v_item->>'menu_item_id','') !~* '^[0-9a-f-]{36}
 or coalesce(v_item->>'quantity','') !~ '^[1-9][0-9]{0,2}$' then
 then raise exception 'Invalid order item' using errcode='22023'; end if;
  v_qty:=(v_item->>'quantity')::integer;
  select * into v_menu from public.menu_items where id=(v_item->>'menu_item_id')::uuid and restaurant_id=p_restaurant_id and is_available=true;
  if not found then raise exception 'A selected menu item is unavailable' using errcode='55000'; end if;
  insert into public.restaurant_order_items(restaurant_id,order_id,menu_item_id,item_name,quantity,unit_price_paise,options,special_instructions)
  values(p_restaurant_id,p_order_id,v_menu.id,v_menu.name,v_qty,v_menu.price_paise,'[]'::jsonb,left(coalesce(v_item->>'special_instructions',''),500));
 end loop;
 update public.restaurant_orders set subtotal_paise=(select coalesce(sum(quantity*unit_price_paise),0)::integer from public.restaurant_order_items where restaurant_id=p_restaurant_id and order_id=p_order_id and status<>'cancelled'),updated_at=now()
 where id=p_order_id and restaurant_id=p_restaurant_id;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,p_order_id,'new','Main');
end $$;
revoke all on function public.add_items_to_billing_order(uuid,uuid,jsonb,text) from public,anon;
grant execute on function public.add_items_to_billing_order(uuid,uuid,jsonb,text) to authenticated;

create or replace function public.record_billing_customer_credit(
 p_restaurant_id uuid,p_customer_id uuid,p_amount_paise bigint,p_entry_type text,p_reference text,p_description text default ''
) returns jsonb language plpgsql security definer set search_path='' as $$
declare v_customer public.billing_customers%rowtype;v_outstanding bigint;v_user uuid:=auth.uid();v_entry uuid;
begin
 if v_user is null or not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_amount_paise is null or p_amount_paise<=0 or p_entry_type not in ('charge','payment','advance','refund','adjustment') then raise exception 'Invalid customer ledger entry' using errcode='22023'; end if;
 select * into v_customer from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active for update;
 if not found then raise exception 'Customer not found' using errcode='P0002'; end if;
 select coalesce(sum(amount_paise),0) into v_outstanding from public.billing_customer_ledger where restaurant_id=p_restaurant_id and customer_id=p_customer_id;
 if p_entry_type='charge' and v_outstanding+p_amount_paise>v_customer.credit_limit_paise then raise exception 'Customer credit limit would be exceeded' using errcode='22023'; end if;
 insert into public.billing_customer_ledger(restaurant_id,customer_id,entry_type,amount_paise,reference,description,created_by)
 values(p_restaurant_id,p_customer_id,p_entry_type,case when p_entry_type in ('charge') then p_amount_paise else -p_amount_paise end,left(coalesce(p_reference,''),160),left(coalesce(p_description,''),500),v_user) returning id into v_entry;
 select coalesce(sum(amount_paise),0) into v_outstanding from public.billing_customer_ledger where restaurant_id=p_restaurant_id and customer_id=p_customer_id;
 return jsonb_build_object('entry_id',v_entry,'outstanding_paise',v_outstanding,'credit_limit_paise',v_customer.credit_limit_paise,'available_credit_paise',greatest(0,v_customer.credit_limit_paise-v_outstanding));
end $$;
revoke all on function public.record_billing_customer_credit(uuid,uuid,bigint,text,text,text) from public,anon;
grant execute on function public.record_billing_customer_credit(uuid,uuid,bigint,text,text,text) to authenticated;

create or replace function public.adjust_billing_customer_wallet(
 p_restaurant_id uuid,p_customer_id uuid,p_amount_paise bigint,p_type text,p_reference text
) returns bigint language plpgsql security definer set search_path='' as $$
declare v_customer public.billing_customers%rowtype;v_new bigint;v_user uuid:=auth.uid();
begin
 if v_user is null or not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_amount_paise is null or p_amount_paise<=0 or p_type not in ('top_up','payment','refund','adjustment') then raise exception 'Invalid wallet transaction' using errcode='22023'; end if;
 select * into v_customer from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active for update;
 if not found then raise exception 'Customer not found' using errcode='P0002'; end if;
 v_new:=v_customer.wallet_balance_paise+case when p_type in ('top_up','refund') then p_amount_paise else -p_amount_paise end;
 if v_new<0 then raise exception 'Insufficient wallet balance' using errcode='22023'; end if;
 update public.billing_customers set wallet_balance_paise=v_new,updated_at=now() where id=p_customer_id and restaurant_id=p_restaurant_id;
 insert into public.billing_customer_wallet_transactions(restaurant_id,customer_id,amount_paise,transaction_type,reference,created_by)
 values(p_restaurant_id,p_customer_id,case when p_type in ('top_up','refund') then p_amount_paise else -p_amount_paise end,p_type,left(coalesce(p_reference,''),160),v_user);
 return v_new;
end $$;
revoke all on function public.adjust_billing_customer_wallet(uuid,uuid,bigint,text,text) from public,anon;
grant execute on function public.adjust_billing_customer_wallet(uuid,uuid,bigint,text,text) to authenticated;

create or replace function public.adjust_billing_customer_loyalty(
 p_restaurant_id uuid,p_customer_id uuid,p_points bigint,p_type text,p_reference text
) returns bigint language plpgsql security definer set search_path='' as $$
declare v_customer public.billing_customers%rowtype;v_new bigint;v_user uuid:=auth.uid();
begin
 if v_user is null or not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_points is null or p_points<=0 or p_type not in ('earn','redeem','adjustment','expire') then raise exception 'Invalid loyalty transaction' using errcode='22023'; end if;
 select * into v_customer from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active for update;
 if not found then raise exception 'Customer not found' using errcode='P0002'; end if;
 v_new:=v_customer.loyalty_points+case when p_type='earn' then p_points else -p_points end;
 if v_new<0 then raise exception 'Insufficient loyalty points' using errcode='22023'; end if;
 update public.billing_customers set loyalty_points=v_new,updated_at=now() where id=p_customer_id and restaurant_id=p_restaurant_id;
 insert into public.billing_loyalty_transactions(restaurant_id,customer_id,points,transaction_type,reference,created_by)
 values(p_restaurant_id,p_customer_id,case when p_type='earn' then p_points else -p_points end,p_type,left(coalesce(p_reference,''),160),v_user);
 return v_new;
end $$;
revoke all on function public.adjust_billing_customer_loyalty(uuid,uuid,bigint,text,text) from public,anon;
grant execute on function public.adjust_billing_customer_loyalty(uuid,uuid,bigint,text,text) to authenticated;

commit;
notify pgrst

   or coalesce(v_item->>'price_paise','') !~ '^[0-9]{1,9} using errcode='22023'; end if;
 end loop;
 if p_table_id is not null and not exists(select 1 from public.dining_tables where id=p_table_id and restaurant_id=p_restaurant_id) then raise exception 'Table not found' using errcode='P0002'; end if;
 if p_customer_id is not null and not exists(select 1 from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active) then raise exception 'Customer not found' using errcode='P0002'; end if;
 insert into public.billing_saved_bills(id,restaurant_id,created_by,customer_id,bill_name,order_type,table_id,customer_name,customer_phone,notes,items,state,updated_at)
 values(v_id,p_restaurant_id,v_user,p_customer_id,left(coalesce(nullif(trim(p_bill_name),''),'Held bill'),120),p_order_type,p_table_id,left(coalesce(p_customer_name,''),120),left(coalesce(p_customer_phone,''),20),left(coalesce(p_notes,''),1000),p_items,p_state,now())
 on conflict(id) do update set customer_id=excluded.customer_id,bill_name=excluded.bill_name,order_type=excluded.order_type,table_id=excluded.table_id,customer_name=excluded.customer_name,customer_phone=excluded.customer_phone,notes=excluded.notes,items=excluded.items,state=excluded.state,updated_at=now()
 where billing_saved_bills.restaurant_id=p_restaurant_id and billing_saved_bills.created_by=v_user;
 if not found then raise exception 'Saved bill not found or not owned by this cashier' using errcode='42501'; end if;
 return v_id;
end $$;
revoke all on function public.save_billing_bill(uuid,uuid,text,text,uuid,uuid,text,text,text,jsonb,text) from public,anon;
grant execute on function public.save_billing_bill(uuid,uuid,text,text,uuid,uuid,text,text,text,jsonb,text) to authenticated;

create or replace function public.transfer_billing_order(p_restaurant_id uuid,p_order_id uuid,p_target_table_id uuid,p_target_cashier_id uuid default null)
returns void language plpgsql security definer set search_path='' as $$
declare v_order public.restaurant_orders%rowtype;
begin
 if auth.uid() is null then raise exception 'Authentication required' using errcode='28000'; end if;
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then raise exception 'Manager approval required to transfer bills' using errcode='42501'; end if;
 select * into v_order from public.restaurant_orders where id=p_order_id and restaurant_id=p_restaurant_id for update;
 if not found or v_order.status in ('completed','cancelled','voided') then raise exception 'Only open orders can be transferred' using errcode='55000'; end if;
 if p_target_table_id is not null and not exists(select 1 from public.dining_tables where id=p_target_table_id and restaurant_id=p_restaurant_id and status in ('available','occupied')) then raise exception 'Target table is unavailable' using errcode='55000'; end if;
 if p_target_cashier_id is not null and not exists(select 1 from public.restaurant_memberships where restaurant_id=p_restaurant_id and user_id=p_target_cashier_id and status='active' and role in ('owner','manager','cashier')) then raise exception 'Target cashier is not an active billing user' using errcode='22023'; end if;
 update public.restaurant_orders set table_id=p_target_table_id,cashier_user_id=coalesce(p_target_cashier_id,cashier_user_id),updated_at=now()
 where id=p_order_id and restaurant_id=p_restaurant_id;
 if p_target_table_id is not null then update public.dining_tables set status='occupied',updated_at=now() where id=p_target_table_id and restaurant_id=p_restaurant_id; end if;
end $$;
revoke all on function public.transfer_billing_order(uuid,uuid,uuid,uuid) from public,anon;
grant execute on function public.transfer_billing_order(uuid,uuid,uuid,uuid) to authenticated;

create or replace function public.set_billing_order_customer(p_restaurant_id uuid,p_order_id uuid,p_customer_id uuid,p_customer_name text,p_customer_phone text)
returns void language plpgsql security definer set search_path='' as $$
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if not exists(select 1 from public.restaurant_orders where id=p_order_id and restaurant_id=p_restaurant_id and status not in ('completed','cancelled','voided')) then raise exception 'Only open orders can be changed' using errcode='55000'; end if;
 if p_customer_id is not null and not exists(select 1 from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active) then raise exception 'Customer not found' using errcode='P0002'; end if;
 update public.restaurant_orders set customer_id=p_customer_id,customer_name=left(coalesce(p_customer_name,''),120),customer_phone=left(coalesce(p_customer_phone,''),20),updated_at=now()
 where id=p_order_id and restaurant_id=p_restaurant_id;
end $$;
revoke all on function public.set_billing_order_customer(uuid,uuid,uuid,text,text) from public,anon;
grant execute on function public.set_billing_order_customer(uuid,uuid,uuid,text,text) to authenticated;


create or replace function public.update_billing_order_item(
 p_restaurant_id uuid,p_order_item_id uuid,p_quantity integer,p_special_instructions text,p_cancel boolean default false
) returns void language plpgsql security definer set search_path='' as $$
declare v_order_id uuid; v_status text;
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 select order_id,status into v_order_id,v_status from public.restaurant_order_items
 where id=p_order_item_id and restaurant_id=p_restaurant_id for update;
 if not found then raise exception 'Order item not found' using errcode='P0002'; end if;
 if not exists(select 1 from public.restaurant_orders where id=v_order_id and restaurant_id=p_restaurant_id and status not in ('completed','cancelled','voided')) then raise exception 'Only open orders can be edited' using errcode='55000'; end if;
 if p_cancel then
  update public.restaurant_order_items set status='cancelled',updated_at=now() where id=p_order_item_id and restaurant_id=p_restaurant_id;
 elsif p_quantity between 1 and 999 then
  update public.restaurant_order_items set quantity=p_quantity,special_instructions=left(coalesce(p_special_instructions,''),500),updated_at=now()
   where id=p_order_item_id and restaurant_id=p_restaurant_id;
 else raise exception 'Quantity must be between 1 and 999' using errcode='22023';
 end if;
 update public.restaurant_orders set subtotal_paise=(select coalesce(sum(quantity*unit_price_paise),0)::integer from public.restaurant_order_items where restaurant_id=p_restaurant_id and order_id=v_order_id and status<>'cancelled'),updated_at=now()
 where id=v_order_id and restaurant_id=p_restaurant_id;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,v_order_id,'new','Main');
end $$;
revoke all on function public.update_billing_order_item(uuid,uuid,integer,text,boolean) from public,anon;
grant execute on function public.update_billing_order_item(uuid,uuid,integer,text,boolean) to authenticated;

create or replace function public.cancel_billing_order(p_restaurant_id uuid,p_order_id uuid,p_reason text)
returns void language plpgsql security definer set search_path='' as $$
declare v_table uuid;
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 select table_id into v_table from public.restaurant_orders where id=p_order_id and restaurant_id=p_restaurant_id and status not in ('completed','cancelled','voided') for update;
 if not found then raise exception 'Order cannot be cancelled' using errcode='55000'; end if;
 update public.restaurant_order_items set status='cancelled',updated_at=now() where restaurant_id=p_restaurant_id and order_id=p_order_id and status<>'cancelled';
 update public.kitchen_tickets set status='cancelled',updated_at=now() where restaurant_id=p_restaurant_id and order_id=p_order_id;
 update public.restaurant_orders set status='cancelled',notes=concat_ws(E'\\n',nullif(notes,''),'Cancellation: '||left(coalesce(p_reason,'No reason supplied'),300)),updated_at=now()
 where id=p_order_id and restaurant_id=p_restaurant_id;
 if v_table is not null and not exists(select 1 from public.restaurant_orders where restaurant_id=p_restaurant_id and table_id=v_table and id<>p_order_id and status not in ('completed','cancelled','voided')) then
  update public.dining_tables set status='available',updated_at=now() where id=v_table and restaurant_id=p_restaurant_id;
 end if;
end $$;
revoke all on function public.cancel_billing_order(uuid,uuid,text) from public,anon;
grant execute on function public.cancel_billing_order(uuid,uuid,text) to authenticated;

create or replace function public.merge_billing_orders(p_restaurant_id uuid,p_target_order_id uuid,p_source_order_id uuid)
returns void language plpgsql security definer set search_path='' as $$
declare v_target public.restaurant_orders%rowtype; v_source public.restaurant_orders%rowtype;
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then raise exception 'Manager approval required to merge bills' using errcode='42501'; end if;
 if p_target_order_id=p_source_order_id then raise exception 'Choose two different bills' using errcode='22023'; end if;
 select * into v_target from public.restaurant_orders where id=p_target_order_id and restaurant_id=p_restaurant_id for update;
 select * into v_source from public.restaurant_orders where id=p_source_order_id and restaurant_id=p_restaurant_id for update;
 if v_target.id is null or v_source.id is null or v_target.status in ('completed','cancelled','voided') or v_source.status in ('completed','cancelled','voided') then raise exception 'Only open bills can be merged' using errcode='55000'; end if;
 update public.restaurant_order_items set order_id=p_target_order_id,updated_at=now() where restaurant_id=p_restaurant_id and order_id=p_source_order_id;
 update public.kitchen_tickets set status='cancelled',updated_at=now() where restaurant_id=p_restaurant_id and order_id=p_source_order_id;
 update public.restaurant_orders set status='cancelled',notes=concat_ws(E'\\n',nullif(notes,''),'Merged into order '||v_target.order_number),updated_at=now()
 where id=p_source_order_id and restaurant_id=p_restaurant_id;
 update public.restaurant_orders set subtotal_paise=(select coalesce(sum(quantity*unit_price_paise),0)::integer from public.restaurant_order_items where restaurant_id=p_restaurant_id and order_id=p_target_order_id and status<>'cancelled'),updated_at=now()
 where id=p_target_order_id and restaurant_id=p_restaurant_id;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,p_target_order_id,'new','Main');
end $$;
revoke all on function public.merge_billing_orders(uuid,uuid,uuid) from public,anon;
grant execute on function public.merge_billing_orders(uuid,uuid,uuid) to authenticated;

create or replace function public.reopen_billing_order(p_restaurant_id uuid,p_order_id uuid)
returns void language plpgsql security definer set search_path='' as $$
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then raise exception 'Only an owner or manager may reopen a bill' using errcode='42501'; end if;
 perform 1 from public.restaurant_orders where id=p_order_id and restaurant_id=p_restaurant_id and status='completed' for update;
 if not found then raise exception 'Only completed bills can be reopened' using errcode='55000'; end if;
 if exists(select 1 from public.payment_transactions where restaurant_id=p_restaurant_id and order_id=p_order_id and status in ('paid','partially_refunded')) then
  raise exception 'This bill has recorded payments. Process a controlled refund or adjustment before reopening.' using errcode='55000';
 end if;
 update public.restaurant_orders set status='submitted',updated_at=now() where id=p_order_id and restaurant_id=p_restaurant_id;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,p_order_id,'new','Main');
end $$;
revoke all on function public.reopen_billing_order(uuid,uuid) from public,anon;
grant execute on function public.reopen_billing_order(uuid,uuid) to authenticated;

create or replace function public.split_billing_order(p_restaurant_id uuid,p_source_order_id uuid,p_item_quantities jsonb)
returns uuid language plpgsql security definer set search_path='' as $$
declare v_source public.restaurant_orders%rowtype; v_new uuid; v_line record; v_item public.restaurant_order_items%rowtype; v_quantity integer; v_sub bigint:=0;
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then raise exception 'Manager approval required to split bills' using errcode='42501'; end if;
 if jsonb_typeof(p_item_quantities)<>'array' or jsonb_array_length(p_item_quantities)=0 then raise exception 'Select items to move to the new bill' using errcode='22023'; end if;
 select * into v_source from public.restaurant_orders where id=p_source_order_id and restaurant_id=p_restaurant_id for update;
 if not found or v_source.status in ('completed','cancelled','voided') then raise exception 'Only open bills can be split' using errcode='55000'; end if;
 insert into public.restaurant_orders(restaurant_id,table_id,source,status,guest_count,customer_name,customer_id,customer_phone,notes,subtotal_paise,discount_paise,tax_paise,total_paise,tax_mode,tax_rate,created_by,assigned_to,order_type)
 values(v_source.restaurant_id,v_source.table_id,v_source.source,'submitted',v_source.guest_count,v_source.customer_name,v_source.customer_id,v_source.customer_phone,'Split from order '||v_source.order_number,0,0,0,0,'none',0,auth.uid(),v_source.assigned_to,v_source.order_type)
 returning id into v_new;
 for v_line in select value from jsonb_array_elements(p_item_quantities) loop
  if coalesce(v_line.value->>'item_id','') !~* '^[0-9a-f-]{36}
 or coalesce(v_line.value->>'quantity','') !~ '^[1-9][0-9]{0,2}$' then
 then raise exception 'Invalid split item' using errcode='22023'; end if;
  v_quantity:=(v_line.value->>'quantity')::integer;
  select * into v_item from public.restaurant_order_items where id=(v_line.value->>'item_id')::uuid and restaurant_id=p_restaurant_id and order_id=p_source_order_id and status<>'cancelled' for update;
  if not found or v_quantity>v_item.quantity then raise exception 'Split quantity exceeds the remaining item quantity' using errcode='22023'; end if;
  insert into public.restaurant_order_items(restaurant_id,order_id,menu_item_id,item_name,quantity,unit_price_paise,options,special_instructions,status)
  values(p_restaurant_id,v_new,v_item.menu_item_id,v_item.item_name,v_quantity,v_item.unit_price_paise,v_item.options,v_item.special_instructions,'pending');
  if v_quantity=v_item.quantity then update public.restaurant_order_items set status='cancelled',updated_at=now() where id=v_item.id and restaurant_id=p_restaurant_id;
  else update public.restaurant_order_items set quantity=quantity-v_quantity,updated_at=now() where id=v_item.id and restaurant_id=p_restaurant_id; end if;
 end loop;
 select coalesce(sum(quantity*unit_price_paise),0)::bigint into v_sub from public.restaurant_order_items where restaurant_id=p_restaurant_id and order_id=v_new and status<>'cancelled';
 if v_sub=0 then raise exception 'No billable items were split' using errcode='22023'; end if;
 update public.restaurant_orders set subtotal_paise=v_sub::integer,total_paise=v_sub::integer where id=v_new and restaurant_id=p_restaurant_id;
 update public.restaurant_orders set subtotal_paise=(select coalesce(sum(quantity*unit_price_paise),0)::integer from public.restaurant_order_items where restaurant_id=p_restaurant_id and order_id=p_source_order_id and status<>'cancelled'),updated_at=now()
 where id=p_source_order_id and restaurant_id=p_restaurant_id;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,v_new,'new','Main');
 return v_new;
end $$;
revoke all on function public.split_billing_order(uuid,uuid,jsonb) from public,anon;
grant execute on function public.split_billing_order(uuid,uuid,jsonb) to authenticated;


create table if not exists public.billing_order_idempotency (
 restaurant_id uuid not null references public.restaurants(id) on delete restrict,
 idempotency_key text not null check(char_length(idempotency_key) between 8 and 160),
 order_id uuid not null,
 operation text not null check(operation in ('create','add_items')),
 created_at timestamptz not null default now(),
 primary key(restaurant_id,idempotency_key),
 foreign key(restaurant_id,order_id) references public.restaurant_orders(restaurant_id,id) on delete restrict
);
alter table public.billing_order_idempotency enable row level security;
revoke all on public.billing_order_idempotency from public,anon,authenticated;

create unique index if not exists restaurant_orders_billing_reference_uidx
 on public.restaurant_orders(restaurant_id,billing_reference) where billing_reference is not null;

create or replace function public.create_billing_order(
 p_restaurant_id uuid,p_order_type text,p_table_id uuid,p_customer_id uuid,
 p_customer_name text,p_customer_phone text,p_notes text,p_items jsonb,p_idempotency_key text
) returns uuid language plpgsql security definer set search_path='' as $$
declare v_user uuid:=auth.uid();v_order uuid;v_item jsonb;v_menu public.menu_items%rowtype;v_qty integer;v_sub bigint:=0;v_source text;
begin
 if v_user is null then raise exception 'Authentication required' using errcode='28000'; end if;
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_order_type not in ('dine_in','delivery','takeaway','counter') then raise exception 'Invalid order type' using errcode='22023'; end if;
 if p_idempotency_key is null or char_length(p_idempotency_key) not between 8 and 160 then raise exception 'A valid order reference is required' using errcode='22023'; end if;
 select order_id into v_order from public.billing_order_idempotency where restaurant_id=p_restaurant_id and idempotency_key=p_idempotency_key;
 if v_order is not null then return v_order; end if;
 if p_order_type='dine_in' then
  if p_table_id is null or not exists(select 1 from public.dining_tables where id=p_table_id and restaurant_id=p_restaurant_id and status='available') then raise exception 'Select an available table for dine-in' using errcode='55000'; end if;
 elsif p_table_id is not null then raise exception 'Only dine-in orders can use a table' using errcode='22023'; end if;
 if p_customer_id is not null and not exists(select 1 from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active) then raise exception 'Customer not found' using errcode='P0002'; end if;
 if jsonb_typeof(p_items)<>'array' or jsonb_array_length(p_items) not between 1 and 100 then raise exception 'Add one or more valid items' using errcode='22023'; end if;
 for v_item in select value from jsonb_array_elements(p_items) loop
  if coalesce(v_item->>'menu_item_id','') !~* '^[0-9a-f-]{36}
 or coalesce(v_item->>'quantity','') !~ '^[1-9][0-9]{0,2}$' then
 then raise exception 'Invalid order item or quantity' using errcode='22023'; end if;
  v_qty:=(v_item->>'quantity')::integer;
  select * into v_menu from public.menu_items where id=(v_item->>'menu_item_id')::uuid and restaurant_id=p_restaurant_id and is_available=true;
  if not found then raise exception 'A selected menu item is unavailable' using errcode='55000'; end if;
  v_sub:=v_sub+v_menu.price_paise::bigint*v_qty;
  if v_sub>100000000 then raise exception 'Order total exceeds the allowed limit' using errcode='22003'; end if;
 end loop;
 v_source:=case p_order_type when 'delivery' then 'delivery' when 'takeaway' then 'takeaway' when 'counter' then 'counter' else 'billing' end;
 insert into public.restaurant_orders(restaurant_id,created_by,cashier_user_id,table_id,order_type,source,status,guest_count,customer_id,customer_name,customer_phone,notes,subtotal_paise,discount_paise,tax_paise,total_paise,tax_mode,tax_rate,billing_reference,submitted_at)
 values(p_restaurant_id,v_user,v_user,p_table_id,p_order_type,v_source,'submitted',1,p_customer_id,left(coalesce(p_customer_name,''),120),left(coalesce(p_customer_phone,''),20),left(coalesce(p_notes,''),1000),v_sub::integer,0,0,v_sub::integer,'none',0,p_idempotency_key,now())
 returning id into v_order;
 for v_item in select value from jsonb_array_elements(p_items) loop
  v_qty:=(v_item->>'quantity')::integer;
  select * into v_menu from public.menu_items where id=(v_item->>'menu_item_id')::uuid and restaurant_id=p_restaurant_id and is_available=true;
  insert into public.restaurant_order_items(restaurant_id,order_id,menu_item_id,item_name,quantity,unit_price_paise,options,special_instructions)
  values(p_restaurant_id,v_order,v_menu.id,v_menu.name,v_qty,v_menu.price_paise,'[]'::jsonb,left(coalesce(v_item->>'special_instructions',''),500));
 end loop;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,v_order,'new','Main');
 if p_table_id is not null then update public.dining_tables set status='occupied',updated_at=now() where id=p_table_id and restaurant_id=p_restaurant_id; end if;
 insert into public.billing_order_idempotency(restaurant_id,idempotency_key,order_id,operation) values(p_restaurant_id,p_idempotency_key,v_order,'create');
 return v_order;
exception when unique_violation then
 select order_id into v_order from public.billing_order_idempotency where restaurant_id=p_restaurant_id and idempotency_key=p_idempotency_key;
 if v_order is not null then return v_order; end if;
 raise;
end $$;
revoke all on function public.create_billing_order(uuid,text,uuid,uuid,text,text,text,jsonb,text) from public,anon;
grant execute on function public.create_billing_order(uuid,text,uuid,uuid,text,text,text,jsonb,text) to authenticated;

create or replace function public.add_items_to_billing_order(
 p_restaurant_id uuid,p_order_id uuid,p_items jsonb,p_idempotency_key text
) returns void language plpgsql security definer set search_path='' as $$
declare v_order public.restaurant_orders%rowtype;v_item jsonb;v_menu public.menu_items%rowtype;v_qty integer;
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_idempotency_key is null or char_length(p_idempotency_key) not between 8 and 160 then raise exception 'A valid update reference is required' using errcode='22023'; end if;
 select * into v_order from public.restaurant_orders where id=p_order_id and restaurant_id=p_restaurant_id for update;
 if not found or v_order.status in ('completed','cancelled','voided') then raise exception 'Only open bills can be edited' using errcode='55000'; end if;
 if exists(select 1 from public.billing_order_idempotency where restaurant_id=p_restaurant_id and idempotency_key=p_idempotency_key) then return; end if;
 if jsonb_typeof(p_items)<>'array' or jsonb_array_length(p_items) not between 1 and 100 then raise exception 'Add one or more items' using errcode='22023'; end if;
 for v_item in select value from jsonb_array_elements(p_items) loop
  if coalesce(v_item->>'menu_item_id','') !~* '^[0-9a-f-]{36}
 or coalesce(v_item->>'quantity','') !~ '^[1-9][0-9]{0,2}$' then
 then raise exception 'Invalid order item' using errcode='22023'; end if;
  v_qty:=(v_item->>'quantity')::integer;
  select * into v_menu from public.menu_items where id=(v_item->>'menu_item_id')::uuid and restaurant_id=p_restaurant_id and is_available=true;
  if not found then raise exception 'A selected menu item is unavailable' using errcode='55000'; end if;
  insert into public.restaurant_order_items(restaurant_id,order_id,menu_item_id,item_name,quantity,unit_price_paise,options,special_instructions)
  values(p_restaurant_id,p_order_id,v_menu.id,v_menu.name,v_qty,v_menu.price_paise,'[]'::jsonb,left(coalesce(v_item->>'special_instructions',''),500));
 end loop;
 update public.restaurant_orders set subtotal_paise=(select coalesce(sum(quantity*unit_price_paise),0)::integer from public.restaurant_order_items where restaurant_id=p_restaurant_id and order_id=p_order_id and status<>'cancelled'),updated_at=now()
 where id=p_order_id and restaurant_id=p_restaurant_id;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,p_order_id,'new','Main');
end $$;
revoke all on function public.add_items_to_billing_order(uuid,uuid,jsonb,text) from public,anon;
grant execute on function public.add_items_to_billing_order(uuid,uuid,jsonb,text) to authenticated;

create or replace function public.record_billing_customer_credit(
 p_restaurant_id uuid,p_customer_id uuid,p_amount_paise bigint,p_entry_type text,p_reference text,p_description text default ''
) returns jsonb language plpgsql security definer set search_path='' as $$
declare v_customer public.billing_customers%rowtype;v_outstanding bigint;v_user uuid:=auth.uid();v_entry uuid;
begin
 if v_user is null or not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_amount_paise is null or p_amount_paise<=0 or p_entry_type not in ('charge','payment','advance','refund','adjustment') then raise exception 'Invalid customer ledger entry' using errcode='22023'; end if;
 select * into v_customer from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active for update;
 if not found then raise exception 'Customer not found' using errcode='P0002'; end if;
 select coalesce(sum(amount_paise),0) into v_outstanding from public.billing_customer_ledger where restaurant_id=p_restaurant_id and customer_id=p_customer_id;
 if p_entry_type='charge' and v_outstanding+p_amount_paise>v_customer.credit_limit_paise then raise exception 'Customer credit limit would be exceeded' using errcode='22023'; end if;
 insert into public.billing_customer_ledger(restaurant_id,customer_id,entry_type,amount_paise,reference,description,created_by)
 values(p_restaurant_id,p_customer_id,p_entry_type,case when p_entry_type in ('charge') then p_amount_paise else -p_amount_paise end,left(coalesce(p_reference,''),160),left(coalesce(p_description,''),500),v_user) returning id into v_entry;
 select coalesce(sum(amount_paise),0) into v_outstanding from public.billing_customer_ledger where restaurant_id=p_restaurant_id and customer_id=p_customer_id;
 return jsonb_build_object('entry_id',v_entry,'outstanding_paise',v_outstanding,'credit_limit_paise',v_customer.credit_limit_paise,'available_credit_paise',greatest(0,v_customer.credit_limit_paise-v_outstanding));
end $$;
revoke all on function public.record_billing_customer_credit(uuid,uuid,bigint,text,text,text) from public,anon;
grant execute on function public.record_billing_customer_credit(uuid,uuid,bigint,text,text,text) to authenticated;

create or replace function public.adjust_billing_customer_wallet(
 p_restaurant_id uuid,p_customer_id uuid,p_amount_paise bigint,p_type text,p_reference text
) returns bigint language plpgsql security definer set search_path='' as $$
declare v_customer public.billing_customers%rowtype;v_new bigint;v_user uuid:=auth.uid();
begin
 if v_user is null or not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_amount_paise is null or p_amount_paise<=0 or p_type not in ('top_up','payment','refund','adjustment') then raise exception 'Invalid wallet transaction' using errcode='22023'; end if;
 select * into v_customer from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active for update;
 if not found then raise exception 'Customer not found' using errcode='P0002'; end if;
 v_new:=v_customer.wallet_balance_paise+case when p_type in ('top_up','refund') then p_amount_paise else -p_amount_paise end;
 if v_new<0 then raise exception 'Insufficient wallet balance' using errcode='22023'; end if;
 update public.billing_customers set wallet_balance_paise=v_new,updated_at=now() where id=p_customer_id and restaurant_id=p_restaurant_id;
 insert into public.billing_customer_wallet_transactions(restaurant_id,customer_id,amount_paise,transaction_type,reference,created_by)
 values(p_restaurant_id,p_customer_id,case when p_type in ('top_up','refund') then p_amount_paise else -p_amount_paise end,p_type,left(coalesce(p_reference,''),160),v_user);
 return v_new;
end $$;
revoke all on function public.adjust_billing_customer_wallet(uuid,uuid,bigint,text,text) from public,anon;
grant execute on function public.adjust_billing_customer_wallet(uuid,uuid,bigint,text,text) to authenticated;

create or replace function public.adjust_billing_customer_loyalty(
 p_restaurant_id uuid,p_customer_id uuid,p_points bigint,p_type text,p_reference text
) returns bigint language plpgsql security definer set search_path='' as $$
declare v_customer public.billing_customers%rowtype;v_new bigint;v_user uuid:=auth.uid();
begin
 if v_user is null or not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_points is null or p_points<=0 or p_type not in ('earn','redeem','adjustment','expire') then raise exception 'Invalid loyalty transaction' using errcode='22023'; end if;
 select * into v_customer from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active for update;
 if not found then raise exception 'Customer not found' using errcode='P0002'; end if;
 v_new:=v_customer.loyalty_points+case when p_type='earn' then p_points else -p_points end;
 if v_new<0 then raise exception 'Insufficient loyalty points' using errcode='22023'; end if;
 update public.billing_customers set loyalty_points=v_new,updated_at=now() where id=p_customer_id and restaurant_id=p_restaurant_id;
 insert into public.billing_loyalty_transactions(restaurant_id,customer_id,points,transaction_type,reference,created_by)
 values(p_restaurant_id,p_customer_id,case when p_type='earn' then p_points else -p_points end,p_type,left(coalesce(p_reference,''),160),v_user);
 return v_new;
end $$;
revoke all on function public.adjust_billing_customer_loyalty(uuid,uuid,bigint,text,text) from public,anon;
grant execute on function public.adjust_billing_customer_loyalty(uuid,uuid,bigint,text,text) to authenticated;

commit;
notify pgrst
 then raise exception 'Invalid saved bill line' using errcode='22023'; end if;
 end loop;
 if p_table_id is not null and not exists(select 1 from public.dining_tables where id=p_table_id and restaurant_id=p_restaurant_id) then raise exception 'Table not found' using errcode='P0002'; end if;
 if p_customer_id is not null and not exists(select 1 from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active) then raise exception 'Customer not found' using errcode='P0002'; end if;
 insert into public.billing_saved_bills(id,restaurant_id,created_by,customer_id,bill_name,order_type,table_id,customer_name,customer_phone,notes,items,state,updated_at)
 values(v_id,p_restaurant_id,v_user,p_customer_id,left(coalesce(nullif(trim(p_bill_name),''),'Held bill'),120),p_order_type,p_table_id,left(coalesce(p_customer_name,''),120),left(coalesce(p_customer_phone,''),20),left(coalesce(p_notes,''),1000),p_items,p_state,now())
 on conflict(id) do update set customer_id=excluded.customer_id,bill_name=excluded.bill_name,order_type=excluded.order_type,table_id=excluded.table_id,customer_name=excluded.customer_name,customer_phone=excluded.customer_phone,notes=excluded.notes,items=excluded.items,state=excluded.state,updated_at=now()
 where billing_saved_bills.restaurant_id=p_restaurant_id and billing_saved_bills.created_by=v_user;
 if not found then raise exception 'Saved bill not found or not owned by this cashier' using errcode='42501'; end if;
 return v_id;
end $$;
revoke all on function public.save_billing_bill(uuid,uuid,text,text,uuid,uuid,text,text,text,jsonb,text) from public,anon;
grant execute on function public.save_billing_bill(uuid,uuid,text,text,uuid,uuid,text,text,text,jsonb,text) to authenticated;

create or replace function public.transfer_billing_order(p_restaurant_id uuid,p_order_id uuid,p_target_table_id uuid,p_target_cashier_id uuid default null)
returns void language plpgsql security definer set search_path='' as $$
declare v_order public.restaurant_orders%rowtype;
begin
 if auth.uid() is null then raise exception 'Authentication required' using errcode='28000'; end if;
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then raise exception 'Manager approval required to transfer bills' using errcode='42501'; end if;
 select * into v_order from public.restaurant_orders where id=p_order_id and restaurant_id=p_restaurant_id for update;
 if not found or v_order.status in ('completed','cancelled','voided') then raise exception 'Only open orders can be transferred' using errcode='55000'; end if;
 if p_target_table_id is not null and not exists(select 1 from public.dining_tables where id=p_target_table_id and restaurant_id=p_restaurant_id and status in ('available','occupied')) then raise exception 'Target table is unavailable' using errcode='55000'; end if;
 if p_target_cashier_id is not null and not exists(select 1 from public.restaurant_memberships where restaurant_id=p_restaurant_id and user_id=p_target_cashier_id and status='active' and role in ('owner','manager','cashier')) then raise exception 'Target cashier is not an active billing user' using errcode='22023'; end if;
 update public.restaurant_orders set table_id=p_target_table_id,cashier_user_id=coalesce(p_target_cashier_id,cashier_user_id),updated_at=now()
 where id=p_order_id and restaurant_id=p_restaurant_id;
 if p_target_table_id is not null then update public.dining_tables set status='occupied',updated_at=now() where id=p_target_table_id and restaurant_id=p_restaurant_id; end if;
end $$;
revoke all on function public.transfer_billing_order(uuid,uuid,uuid,uuid) from public,anon;
grant execute on function public.transfer_billing_order(uuid,uuid,uuid,uuid) to authenticated;

create or replace function public.set_billing_order_customer(p_restaurant_id uuid,p_order_id uuid,p_customer_id uuid,p_customer_name text,p_customer_phone text)
returns void language plpgsql security definer set search_path='' as $$
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if not exists(select 1 from public.restaurant_orders where id=p_order_id and restaurant_id=p_restaurant_id and status not in ('completed','cancelled','voided')) then raise exception 'Only open orders can be changed' using errcode='55000'; end if;
 if p_customer_id is not null and not exists(select 1 from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active) then raise exception 'Customer not found' using errcode='P0002'; end if;
 update public.restaurant_orders set customer_id=p_customer_id,customer_name=left(coalesce(p_customer_name,''),120),customer_phone=left(coalesce(p_customer_phone,''),20),updated_at=now()
 where id=p_order_id and restaurant_id=p_restaurant_id;
end $$;
revoke all on function public.set_billing_order_customer(uuid,uuid,uuid,text,text) from public,anon;
grant execute on function public.set_billing_order_customer(uuid,uuid,uuid,text,text) to authenticated;


create or replace function public.update_billing_order_item(
 p_restaurant_id uuid,p_order_item_id uuid,p_quantity integer,p_special_instructions text,p_cancel boolean default false
) returns void language plpgsql security definer set search_path='' as $$
declare v_order_id uuid; v_status text;
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 select order_id,status into v_order_id,v_status from public.restaurant_order_items
 where id=p_order_item_id and restaurant_id=p_restaurant_id for update;
 if not found then raise exception 'Order item not found' using errcode='P0002'; end if;
 if not exists(select 1 from public.restaurant_orders where id=v_order_id and restaurant_id=p_restaurant_id and status not in ('completed','cancelled','voided')) then raise exception 'Only open orders can be edited' using errcode='55000'; end if;
 if p_cancel then
  update public.restaurant_order_items set status='cancelled',updated_at=now() where id=p_order_item_id and restaurant_id=p_restaurant_id;
 elsif p_quantity between 1 and 999 then
  update public.restaurant_order_items set quantity=p_quantity,special_instructions=left(coalesce(p_special_instructions,''),500),updated_at=now()
   where id=p_order_item_id and restaurant_id=p_restaurant_id;
 else raise exception 'Quantity must be between 1 and 999' using errcode='22023';
 end if;
 update public.restaurant_orders set subtotal_paise=(select coalesce(sum(quantity*unit_price_paise),0)::integer from public.restaurant_order_items where restaurant_id=p_restaurant_id and order_id=v_order_id and status<>'cancelled'),updated_at=now()
 where id=v_order_id and restaurant_id=p_restaurant_id;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,v_order_id,'new','Main');
end $$;
revoke all on function public.update_billing_order_item(uuid,uuid,integer,text,boolean) from public,anon;
grant execute on function public.update_billing_order_item(uuid,uuid,integer,text,boolean) to authenticated;

create or replace function public.cancel_billing_order(p_restaurant_id uuid,p_order_id uuid,p_reason text)
returns void language plpgsql security definer set search_path='' as $$
declare v_table uuid;
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 select table_id into v_table from public.restaurant_orders where id=p_order_id and restaurant_id=p_restaurant_id and status not in ('completed','cancelled','voided') for update;
 if not found then raise exception 'Order cannot be cancelled' using errcode='55000'; end if;
 update public.restaurant_order_items set status='cancelled',updated_at=now() where restaurant_id=p_restaurant_id and order_id=p_order_id and status<>'cancelled';
 update public.kitchen_tickets set status='cancelled',updated_at=now() where restaurant_id=p_restaurant_id and order_id=p_order_id;
 update public.restaurant_orders set status='cancelled',notes=concat_ws(E'\\n',nullif(notes,''),'Cancellation: '||left(coalesce(p_reason,'No reason supplied'),300)),updated_at=now()
 where id=p_order_id and restaurant_id=p_restaurant_id;
 if v_table is not null and not exists(select 1 from public.restaurant_orders where restaurant_id=p_restaurant_id and table_id=v_table and id<>p_order_id and status not in ('completed','cancelled','voided')) then
  update public.dining_tables set status='available',updated_at=now() where id=v_table and restaurant_id=p_restaurant_id;
 end if;
end $$;
revoke all on function public.cancel_billing_order(uuid,uuid,text) from public,anon;
grant execute on function public.cancel_billing_order(uuid,uuid,text) to authenticated;

create or replace function public.merge_billing_orders(p_restaurant_id uuid,p_target_order_id uuid,p_source_order_id uuid)
returns void language plpgsql security definer set search_path='' as $$
declare v_target public.restaurant_orders%rowtype; v_source public.restaurant_orders%rowtype;
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then raise exception 'Manager approval required to merge bills' using errcode='42501'; end if;
 if p_target_order_id=p_source_order_id then raise exception 'Choose two different bills' using errcode='22023'; end if;
 select * into v_target from public.restaurant_orders where id=p_target_order_id and restaurant_id=p_restaurant_id for update;
 select * into v_source from public.restaurant_orders where id=p_source_order_id and restaurant_id=p_restaurant_id for update;
 if v_target.id is null or v_source.id is null or v_target.status in ('completed','cancelled','voided') or v_source.status in ('completed','cancelled','voided') then raise exception 'Only open bills can be merged' using errcode='55000'; end if;
 update public.restaurant_order_items set order_id=p_target_order_id,updated_at=now() where restaurant_id=p_restaurant_id and order_id=p_source_order_id;
 update public.kitchen_tickets set status='cancelled',updated_at=now() where restaurant_id=p_restaurant_id and order_id=p_source_order_id;
 update public.restaurant_orders set status='cancelled',notes=concat_ws(E'\\n',nullif(notes,''),'Merged into order '||v_target.order_number),updated_at=now()
 where id=p_source_order_id and restaurant_id=p_restaurant_id;
 update public.restaurant_orders set subtotal_paise=(select coalesce(sum(quantity*unit_price_paise),0)::integer from public.restaurant_order_items where restaurant_id=p_restaurant_id and order_id=p_target_order_id and status<>'cancelled'),updated_at=now()
 where id=p_target_order_id and restaurant_id=p_restaurant_id;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,p_target_order_id,'new','Main');
end $$;
revoke all on function public.merge_billing_orders(uuid,uuid,uuid) from public,anon;
grant execute on function public.merge_billing_orders(uuid,uuid,uuid) to authenticated;

create or replace function public.reopen_billing_order(p_restaurant_id uuid,p_order_id uuid)
returns void language plpgsql security definer set search_path='' as $$
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then raise exception 'Only an owner or manager may reopen a bill' using errcode='42501'; end if;
 perform 1 from public.restaurant_orders where id=p_order_id and restaurant_id=p_restaurant_id and status='completed' for update;
 if not found then raise exception 'Only completed bills can be reopened' using errcode='55000'; end if;
 if exists(select 1 from public.payment_transactions where restaurant_id=p_restaurant_id and order_id=p_order_id and status in ('paid','partially_refunded')) then
  raise exception 'This bill has recorded payments. Process a controlled refund or adjustment before reopening.' using errcode='55000';
 end if;
 update public.restaurant_orders set status='submitted',updated_at=now() where id=p_order_id and restaurant_id=p_restaurant_id;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,p_order_id,'new','Main');
end $$;
revoke all on function public.reopen_billing_order(uuid,uuid) from public,anon;
grant execute on function public.reopen_billing_order(uuid,uuid) to authenticated;

create or replace function public.split_billing_order(p_restaurant_id uuid,p_source_order_id uuid,p_item_quantities jsonb)
returns uuid language plpgsql security definer set search_path='' as $$
declare v_source public.restaurant_orders%rowtype; v_new uuid; v_line record; v_item public.restaurant_order_items%rowtype; v_quantity integer; v_sub bigint:=0;
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then raise exception 'Manager approval required to split bills' using errcode='42501'; end if;
 if jsonb_typeof(p_item_quantities)<>'array' or jsonb_array_length(p_item_quantities)=0 then raise exception 'Select items to move to the new bill' using errcode='22023'; end if;
 select * into v_source from public.restaurant_orders where id=p_source_order_id and restaurant_id=p_restaurant_id for update;
 if not found or v_source.status in ('completed','cancelled','voided') then raise exception 'Only open bills can be split' using errcode='55000'; end if;
 insert into public.restaurant_orders(restaurant_id,table_id,source,status,guest_count,customer_name,customer_id,customer_phone,notes,subtotal_paise,discount_paise,tax_paise,total_paise,tax_mode,tax_rate,created_by,assigned_to,order_type)
 values(v_source.restaurant_id,v_source.table_id,v_source.source,'submitted',v_source.guest_count,v_source.customer_name,v_source.customer_id,v_source.customer_phone,'Split from order '||v_source.order_number,0,0,0,0,'none',0,auth.uid(),v_source.assigned_to,v_source.order_type)
 returning id into v_new;
 for v_line in select value from jsonb_array_elements(p_item_quantities) loop
  if coalesce(v_line.value->>'item_id','') !~* '^[0-9a-f-]{36}
 or coalesce(v_line.value->>'quantity','') !~ '^[1-9][0-9]{0,2}$' then
 then raise exception 'Invalid split item' using errcode='22023'; end if;
  v_quantity:=(v_line.value->>'quantity')::integer;
  select * into v_item from public.restaurant_order_items where id=(v_line.value->>'item_id')::uuid and restaurant_id=p_restaurant_id and order_id=p_source_order_id and status<>'cancelled' for update;
  if not found or v_quantity>v_item.quantity then raise exception 'Split quantity exceeds the remaining item quantity' using errcode='22023'; end if;
  insert into public.restaurant_order_items(restaurant_id,order_id,menu_item_id,item_name,quantity,unit_price_paise,options,special_instructions,status)
  values(p_restaurant_id,v_new,v_item.menu_item_id,v_item.item_name,v_quantity,v_item.unit_price_paise,v_item.options,v_item.special_instructions,'pending');
  if v_quantity=v_item.quantity then update public.restaurant_order_items set status='cancelled',updated_at=now() where id=v_item.id and restaurant_id=p_restaurant_id;
  else update public.restaurant_order_items set quantity=quantity-v_quantity,updated_at=now() where id=v_item.id and restaurant_id=p_restaurant_id; end if;
 end loop;
 select coalesce(sum(quantity*unit_price_paise),0)::bigint into v_sub from public.restaurant_order_items where restaurant_id=p_restaurant_id and order_id=v_new and status<>'cancelled';
 if v_sub=0 then raise exception 'No billable items were split' using errcode='22023'; end if;
 update public.restaurant_orders set subtotal_paise=v_sub::integer,total_paise=v_sub::integer where id=v_new and restaurant_id=p_restaurant_id;
 update public.restaurant_orders set subtotal_paise=(select coalesce(sum(quantity*unit_price_paise),0)::integer from public.restaurant_order_items where restaurant_id=p_restaurant_id and order_id=p_source_order_id and status<>'cancelled'),updated_at=now()
 where id=p_source_order_id and restaurant_id=p_restaurant_id;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,v_new,'new','Main');
 return v_new;
end $$;
revoke all on function public.split_billing_order(uuid,uuid,jsonb) from public,anon;
grant execute on function public.split_billing_order(uuid,uuid,jsonb) to authenticated;


create table if not exists public.billing_order_idempotency (
 restaurant_id uuid not null references public.restaurants(id) on delete restrict,
 idempotency_key text not null check(char_length(idempotency_key) between 8 and 160),
 order_id uuid not null,
 operation text not null check(operation in ('create','add_items')),
 created_at timestamptz not null default now(),
 primary key(restaurant_id,idempotency_key),
 foreign key(restaurant_id,order_id) references public.restaurant_orders(restaurant_id,id) on delete restrict
);
alter table public.billing_order_idempotency enable row level security;
revoke all on public.billing_order_idempotency from public,anon,authenticated;

create unique index if not exists restaurant_orders_billing_reference_uidx
 on public.restaurant_orders(restaurant_id,billing_reference) where billing_reference is not null;

create or replace function public.create_billing_order(
 p_restaurant_id uuid,p_order_type text,p_table_id uuid,p_customer_id uuid,
 p_customer_name text,p_customer_phone text,p_notes text,p_items jsonb,p_idempotency_key text
) returns uuid language plpgsql security definer set search_path='' as $$
declare v_user uuid:=auth.uid();v_order uuid;v_item jsonb;v_menu public.menu_items%rowtype;v_qty integer;v_sub bigint:=0;v_source text;
begin
 if v_user is null then raise exception 'Authentication required' using errcode='28000'; end if;
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_order_type not in ('dine_in','delivery','takeaway','counter') then raise exception 'Invalid order type' using errcode='22023'; end if;
 if p_idempotency_key is null or char_length(p_idempotency_key) not between 8 and 160 then raise exception 'A valid order reference is required' using errcode='22023'; end if;
 select order_id into v_order from public.billing_order_idempotency where restaurant_id=p_restaurant_id and idempotency_key=p_idempotency_key;
 if v_order is not null then return v_order; end if;
 if p_order_type='dine_in' then
  if p_table_id is null or not exists(select 1 from public.dining_tables where id=p_table_id and restaurant_id=p_restaurant_id and status='available') then raise exception 'Select an available table for dine-in' using errcode='55000'; end if;
 elsif p_table_id is not null then raise exception 'Only dine-in orders can use a table' using errcode='22023'; end if;
 if p_customer_id is not null and not exists(select 1 from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active) then raise exception 'Customer not found' using errcode='P0002'; end if;
 if jsonb_typeof(p_items)<>'array' or jsonb_array_length(p_items) not between 1 and 100 then raise exception 'Add one or more valid items' using errcode='22023'; end if;
 for v_item in select value from jsonb_array_elements(p_items) loop
  if coalesce(v_item->>'menu_item_id','') !~* '^[0-9a-f-]{36}
 or coalesce(v_item->>'quantity','') !~ '^[1-9][0-9]{0,2}$' then
 then raise exception 'Invalid order item or quantity' using errcode='22023'; end if;
  v_qty:=(v_item->>'quantity')::integer;
  select * into v_menu from public.menu_items where id=(v_item->>'menu_item_id')::uuid and restaurant_id=p_restaurant_id and is_available=true;
  if not found then raise exception 'A selected menu item is unavailable' using errcode='55000'; end if;
  v_sub:=v_sub+v_menu.price_paise::bigint*v_qty;
  if v_sub>100000000 then raise exception 'Order total exceeds the allowed limit' using errcode='22003'; end if;
 end loop;
 v_source:=case p_order_type when 'delivery' then 'delivery' when 'takeaway' then 'takeaway' when 'counter' then 'counter' else 'billing' end;
 insert into public.restaurant_orders(restaurant_id,created_by,cashier_user_id,table_id,order_type,source,status,guest_count,customer_id,customer_name,customer_phone,notes,subtotal_paise,discount_paise,tax_paise,total_paise,tax_mode,tax_rate,billing_reference,submitted_at)
 values(p_restaurant_id,v_user,v_user,p_table_id,p_order_type,v_source,'submitted',1,p_customer_id,left(coalesce(p_customer_name,''),120),left(coalesce(p_customer_phone,''),20),left(coalesce(p_notes,''),1000),v_sub::integer,0,0,v_sub::integer,'none',0,p_idempotency_key,now())
 returning id into v_order;
 for v_item in select value from jsonb_array_elements(p_items) loop
  v_qty:=(v_item->>'quantity')::integer;
  select * into v_menu from public.menu_items where id=(v_item->>'menu_item_id')::uuid and restaurant_id=p_restaurant_id and is_available=true;
  insert into public.restaurant_order_items(restaurant_id,order_id,menu_item_id,item_name,quantity,unit_price_paise,options,special_instructions)
  values(p_restaurant_id,v_order,v_menu.id,v_menu.name,v_qty,v_menu.price_paise,'[]'::jsonb,left(coalesce(v_item->>'special_instructions',''),500));
 end loop;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,v_order,'new','Main');
 if p_table_id is not null then update public.dining_tables set status='occupied',updated_at=now() where id=p_table_id and restaurant_id=p_restaurant_id; end if;
 insert into public.billing_order_idempotency(restaurant_id,idempotency_key,order_id,operation) values(p_restaurant_id,p_idempotency_key,v_order,'create');
 return v_order;
exception when unique_violation then
 select order_id into v_order from public.billing_order_idempotency where restaurant_id=p_restaurant_id and idempotency_key=p_idempotency_key;
 if v_order is not null then return v_order; end if;
 raise;
end $$;
revoke all on function public.create_billing_order(uuid,text,uuid,uuid,text,text,text,jsonb,text) from public,anon;
grant execute on function public.create_billing_order(uuid,text,uuid,uuid,text,text,text,jsonb,text) to authenticated;

create or replace function public.add_items_to_billing_order(
 p_restaurant_id uuid,p_order_id uuid,p_items jsonb,p_idempotency_key text
) returns void language plpgsql security definer set search_path='' as $$
declare v_order public.restaurant_orders%rowtype;v_item jsonb;v_menu public.menu_items%rowtype;v_qty integer;
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_idempotency_key is null or char_length(p_idempotency_key) not between 8 and 160 then raise exception 'A valid update reference is required' using errcode='22023'; end if;
 select * into v_order from public.restaurant_orders where id=p_order_id and restaurant_id=p_restaurant_id for update;
 if not found or v_order.status in ('completed','cancelled','voided') then raise exception 'Only open bills can be edited' using errcode='55000'; end if;
 if exists(select 1 from public.billing_order_idempotency where restaurant_id=p_restaurant_id and idempotency_key=p_idempotency_key) then return; end if;
 if jsonb_typeof(p_items)<>'array' or jsonb_array_length(p_items) not between 1 and 100 then raise exception 'Add one or more items' using errcode='22023'; end if;
 for v_item in select value from jsonb_array_elements(p_items) loop
  if coalesce(v_item->>'menu_item_id','') !~* '^[0-9a-f-]{36}
 or coalesce(v_item->>'quantity','') !~ '^[1-9][0-9]{0,2}$' then
 then raise exception 'Invalid order item' using errcode='22023'; end if;
  v_qty:=(v_item->>'quantity')::integer;
  select * into v_menu from public.menu_items where id=(v_item->>'menu_item_id')::uuid and restaurant_id=p_restaurant_id and is_available=true;
  if not found then raise exception 'A selected menu item is unavailable' using errcode='55000'; end if;
  insert into public.restaurant_order_items(restaurant_id,order_id,menu_item_id,item_name,quantity,unit_price_paise,options,special_instructions)
  values(p_restaurant_id,p_order_id,v_menu.id,v_menu.name,v_qty,v_menu.price_paise,'[]'::jsonb,left(coalesce(v_item->>'special_instructions',''),500));
 end loop;
 update public.restaurant_orders set subtotal_paise=(select coalesce(sum(quantity*unit_price_paise),0)::integer from public.restaurant_order_items where restaurant_id=p_restaurant_id and order_id=p_order_id and status<>'cancelled'),updated_at=now()
 where id=p_order_id and restaurant_id=p_restaurant_id;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,p_order_id,'new','Main');
end $$;
revoke all on function public.add_items_to_billing_order(uuid,uuid,jsonb,text) from public,anon;
grant execute on function public.add_items_to_billing_order(uuid,uuid,jsonb,text) to authenticated;

create or replace function public.record_billing_customer_credit(
 p_restaurant_id uuid,p_customer_id uuid,p_amount_paise bigint,p_entry_type text,p_reference text,p_description text default ''
) returns jsonb language plpgsql security definer set search_path='' as $$
declare v_customer public.billing_customers%rowtype;v_outstanding bigint;v_user uuid:=auth.uid();v_entry uuid;
begin
 if v_user is null or not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_amount_paise is null or p_amount_paise<=0 or p_entry_type not in ('charge','payment','advance','refund','adjustment') then raise exception 'Invalid customer ledger entry' using errcode='22023'; end if;
 select * into v_customer from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active for update;
 if not found then raise exception 'Customer not found' using errcode='P0002'; end if;
 select coalesce(sum(amount_paise),0) into v_outstanding from public.billing_customer_ledger where restaurant_id=p_restaurant_id and customer_id=p_customer_id;
 if p_entry_type='charge' and v_outstanding+p_amount_paise>v_customer.credit_limit_paise then raise exception 'Customer credit limit would be exceeded' using errcode='22023'; end if;
 insert into public.billing_customer_ledger(restaurant_id,customer_id,entry_type,amount_paise,reference,description,created_by)
 values(p_restaurant_id,p_customer_id,p_entry_type,case when p_entry_type in ('charge') then p_amount_paise else -p_amount_paise end,left(coalesce(p_reference,''),160),left(coalesce(p_description,''),500),v_user) returning id into v_entry;
 select coalesce(sum(amount_paise),0) into v_outstanding from public.billing_customer_ledger where restaurant_id=p_restaurant_id and customer_id=p_customer_id;
 return jsonb_build_object('entry_id',v_entry,'outstanding_paise',v_outstanding,'credit_limit_paise',v_customer.credit_limit_paise,'available_credit_paise',greatest(0,v_customer.credit_limit_paise-v_outstanding));
end $$;
revoke all on function public.record_billing_customer_credit(uuid,uuid,bigint,text,text,text) from public,anon;
grant execute on function public.record_billing_customer_credit(uuid,uuid,bigint,text,text,text) to authenticated;

create or replace function public.adjust_billing_customer_wallet(
 p_restaurant_id uuid,p_customer_id uuid,p_amount_paise bigint,p_type text,p_reference text
) returns bigint language plpgsql security definer set search_path='' as $$
declare v_customer public.billing_customers%rowtype;v_new bigint;v_user uuid:=auth.uid();
begin
 if v_user is null or not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_amount_paise is null or p_amount_paise<=0 or p_type not in ('top_up','payment','refund','adjustment') then raise exception 'Invalid wallet transaction' using errcode='22023'; end if;
 select * into v_customer from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active for update;
 if not found then raise exception 'Customer not found' using errcode='P0002'; end if;
 v_new:=v_customer.wallet_balance_paise+case when p_type in ('top_up','refund') then p_amount_paise else -p_amount_paise end;
 if v_new<0 then raise exception 'Insufficient wallet balance' using errcode='22023'; end if;
 update public.billing_customers set wallet_balance_paise=v_new,updated_at=now() where id=p_customer_id and restaurant_id=p_restaurant_id;
 insert into public.billing_customer_wallet_transactions(restaurant_id,customer_id,amount_paise,transaction_type,reference,created_by)
 values(p_restaurant_id,p_customer_id,case when p_type in ('top_up','refund') then p_amount_paise else -p_amount_paise end,p_type,left(coalesce(p_reference,''),160),v_user);
 return v_new;
end $$;
revoke all on function public.adjust_billing_customer_wallet(uuid,uuid,bigint,text,text) from public,anon;
grant execute on function public.adjust_billing_customer_wallet(uuid,uuid,bigint,text,text) to authenticated;

create or replace function public.adjust_billing_customer_loyalty(
 p_restaurant_id uuid,p_customer_id uuid,p_points bigint,p_type text,p_reference text
) returns bigint language plpgsql security definer set search_path='' as $$
declare v_customer public.billing_customers%rowtype;v_new bigint;v_user uuid:=auth.uid();
begin
 if v_user is null or not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_points is null or p_points<=0 or p_type not in ('earn','redeem','adjustment','expire') then raise exception 'Invalid loyalty transaction' using errcode='22023'; end if;
 select * into v_customer from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active for update;
 if not found then raise exception 'Customer not found' using errcode='P0002'; end if;
 v_new:=v_customer.loyalty_points+case when p_type='earn' then p_points else -p_points end;
 if v_new<0 then raise exception 'Insufficient loyalty points' using errcode='22023'; end if;
 update public.billing_customers set loyalty_points=v_new,updated_at=now() where id=p_customer_id and restaurant_id=p_restaurant_id;
 insert into public.billing_loyalty_transactions(restaurant_id,customer_id,points,transaction_type,reference,created_by)
 values(p_restaurant_id,p_customer_id,case when p_type='earn' then p_points else -p_points end,p_type,left(coalesce(p_reference,''),160),v_user);
 return v_new;
end $$;
revoke all on function public.adjust_billing_customer_loyalty(uuid,uuid,bigint,text,text) from public,anon;
grant execute on function public.adjust_billing_customer_loyalty(uuid,uuid,bigint,text,text) to authenticated;

commit;
notify pgrst
 then
  raise exception 'Invalid order item or quantity' using errcode='22023'; end if;
  v_qty:=(v_item->>'quantity')::integer;
  select * into v_menu from public.menu_items where id=(v_item->>'menu_item_id')::uuid and restaurant_id=p_restaurant_id and is_available=true;
  if not found then raise exception 'A selected menu item is unavailable' using errcode='55000'; end if;
  v_sub:=v_sub+v_menu.price_paise::bigint*v_qty;
  if v_sub>100000000 then raise exception 'Order total exceeds the allowed limit' using errcode='22003'; end if;
 end loop;
 v_source:=case p_order_type when 'delivery' then 'delivery' when 'takeaway' then 'takeaway' when 'counter' then 'counter' else 'billing' end;
 insert into public.restaurant_orders(restaurant_id,created_by,cashier_user_id,table_id,order_type,source,status,guest_count,customer_id,customer_name,customer_phone,notes,subtotal_paise,discount_paise,tax_paise,total_paise,tax_mode,tax_rate,billing_reference,submitted_at)
 values(p_restaurant_id,v_user,v_user,p_table_id,p_order_type,v_source,'submitted',1,p_customer_id,left(coalesce(p_customer_name,''),120),left(coalesce(p_customer_phone,''),20),left(coalesce(p_notes,''),1000),v_sub::integer,0,0,v_sub::integer,'none',0,p_idempotency_key,now())
 returning id into v_order;
 for v_item in select value from jsonb_array_elements(p_items) loop
  v_qty:=(v_item->>'quantity')::integer;
  select * into v_menu from public.menu_items where id=(v_item->>'menu_item_id')::uuid and restaurant_id=p_restaurant_id and is_available=true;
  insert into public.restaurant_order_items(restaurant_id,order_id,menu_item_id,item_name,quantity,unit_price_paise,options,special_instructions)
  values(p_restaurant_id,v_order,v_menu.id,v_menu.name,v_qty,v_menu.price_paise,'[]'::jsonb,left(coalesce(v_item->>'special_instructions',''),500));
 end loop;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,v_order,'new','Main');
 if p_table_id is not null then update public.dining_tables set status='occupied',updated_at=now() where id=p_table_id and restaurant_id=p_restaurant_id; end if;
 insert into public.billing_order_idempotency(restaurant_id,idempotency_key,order_id,operation) values(p_restaurant_id,p_idempotency_key,v_order,'create');
 return v_order;
exception when unique_violation then
 select order_id into v_order from public.billing_order_idempotency where restaurant_id=p_restaurant_id and idempotency_key=p_idempotency_key;
 if v_order is not null then return v_order; end if;
 raise;
end $$;
revoke all on function public.create_billing_order(uuid,text,uuid,uuid,text,text,text,jsonb,text) from public,anon;
grant execute on function public.create_billing_order(uuid,text,uuid,uuid,text,text,text,jsonb,text) to authenticated;

create or replace function public.add_items_to_billing_order(
 p_restaurant_id uuid,p_order_id uuid,p_items jsonb,p_idempotency_key text
) returns void language plpgsql security definer set search_path='' as $$
declare v_order public.restaurant_orders%rowtype;v_item jsonb;v_menu public.menu_items%rowtype;v_qty integer;
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_idempotency_key is null or char_length(p_idempotency_key) not between 8 and 160 then raise exception 'A valid update reference is required' using errcode='22023'; end if;
 select * into v_order from public.restaurant_orders where id=p_order_id and restaurant_id=p_restaurant_id for update;
 if not found or v_order.status in ('completed','cancelled','voided') then raise exception 'Only open bills can be edited' using errcode='55000'; end if;
 if exists(select 1 from public.billing_order_idempotency where restaurant_id=p_restaurant_id and idempotency_key=p_idempotency_key) then return; end if;
 if jsonb_typeof(p_items)<>'array' or jsonb_array_length(p_items) not between 1 and 100 then raise exception 'Add one or more items' using errcode='22023'; end if;
 for v_item in select value from jsonb_array_elements(p_items) loop
  if coalesce(v_item->>'menu_item_id','') !~* '^[0-9a-f-]{36}
 or coalesce(v_item->>'quantity','') !~ '^[1-9][0-9]{0,2}$' then
 then raise exception 'Invalid order item' using errcode='22023'; end if;
  v_qty:=(v_item->>'quantity')::integer;
  select * into v_menu from public.menu_items where id=(v_item->>'menu_item_id')::uuid and restaurant_id=p_restaurant_id and is_available=true;
  if not found then raise exception 'A selected menu item is unavailable' using errcode='55000'; end if;
  insert into public.restaurant_order_items(restaurant_id,order_id,menu_item_id,item_name,quantity,unit_price_paise,options,special_instructions)
  values(p_restaurant_id,p_order_id,v_menu.id,v_menu.name,v_qty,v_menu.price_paise,'[]'::jsonb,left(coalesce(v_item->>'special_instructions',''),500));
 end loop;
 update public.restaurant_orders set subtotal_paise=(select coalesce(sum(quantity*unit_price_paise),0)::integer from public.restaurant_order_items where restaurant_id=p_restaurant_id and order_id=p_order_id and status<>'cancelled'),updated_at=now()
 where id=p_order_id and restaurant_id=p_restaurant_id;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,p_order_id,'new','Main');
end $$;
revoke all on function public.add_items_to_billing_order(uuid,uuid,jsonb,text) from public,anon;
grant execute on function public.add_items_to_billing_order(uuid,uuid,jsonb,text) to authenticated;

create or replace function public.record_billing_customer_credit(
 p_restaurant_id uuid,p_customer_id uuid,p_amount_paise bigint,p_entry_type text,p_reference text,p_description text default ''
) returns jsonb language plpgsql security definer set search_path='' as $$
declare v_customer public.billing_customers%rowtype;v_outstanding bigint;v_user uuid:=auth.uid();v_entry uuid;
begin
 if v_user is null or not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_amount_paise is null or p_amount_paise<=0 or p_entry_type not in ('charge','payment','advance','refund','adjustment') then raise exception 'Invalid customer ledger entry' using errcode='22023'; end if;
 select * into v_customer from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active for update;
 if not found then raise exception 'Customer not found' using errcode='P0002'; end if;
 select coalesce(sum(amount_paise),0) into v_outstanding from public.billing_customer_ledger where restaurant_id=p_restaurant_id and customer_id=p_customer_id;
 if p_entry_type='charge' and v_outstanding+p_amount_paise>v_customer.credit_limit_paise then raise exception 'Customer credit limit would be exceeded' using errcode='22023'; end if;
 insert into public.billing_customer_ledger(restaurant_id,customer_id,entry_type,amount_paise,reference,description,created_by)
 values(p_restaurant_id,p_customer_id,p_entry_type,case when p_entry_type in ('charge') then p_amount_paise else -p_amount_paise end,left(coalesce(p_reference,''),160),left(coalesce(p_description,''),500),v_user) returning id into v_entry;
 select coalesce(sum(amount_paise),0) into v_outstanding from public.billing_customer_ledger where restaurant_id=p_restaurant_id and customer_id=p_customer_id;
 return jsonb_build_object('entry_id',v_entry,'outstanding_paise',v_outstanding,'credit_limit_paise',v_customer.credit_limit_paise,'available_credit_paise',greatest(0,v_customer.credit_limit_paise-v_outstanding));
end $$;
revoke all on function public.record_billing_customer_credit(uuid,uuid,bigint,text,text,text) from public,anon;
grant execute on function public.record_billing_customer_credit(uuid,uuid,bigint,text,text,text) to authenticated;

create or replace function public.adjust_billing_customer_wallet(
 p_restaurant_id uuid,p_customer_id uuid,p_amount_paise bigint,p_type text,p_reference text
) returns bigint language plpgsql security definer set search_path='' as $$
declare v_customer public.billing_customers%rowtype;v_new bigint;v_user uuid:=auth.uid();
begin
 if v_user is null or not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_amount_paise is null or p_amount_paise<=0 or p_type not in ('top_up','payment','refund','adjustment') then raise exception 'Invalid wallet transaction' using errcode='22023'; end if;
 select * into v_customer from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active for update;
 if not found then raise exception 'Customer not found' using errcode='P0002'; end if;
 v_new:=v_customer.wallet_balance_paise+case when p_type in ('top_up','refund') then p_amount_paise else -p_amount_paise end;
 if v_new<0 then raise exception 'Insufficient wallet balance' using errcode='22023'; end if;
 update public.billing_customers set wallet_balance_paise=v_new,updated_at=now() where id=p_customer_id and restaurant_id=p_restaurant_id;
 insert into public.billing_customer_wallet_transactions(restaurant_id,customer_id,amount_paise,transaction_type,reference,created_by)
 values(p_restaurant_id,p_customer_id,case when p_type in ('top_up','refund') then p_amount_paise else -p_amount_paise end,p_type,left(coalesce(p_reference,''),160),v_user);
 return v_new;
end $$;
revoke all on function public.adjust_billing_customer_wallet(uuid,uuid,bigint,text,text) from public,anon;
grant execute on function public.adjust_billing_customer_wallet(uuid,uuid,bigint,text,text) to authenticated;

create or replace function public.adjust_billing_customer_loyalty(
 p_restaurant_id uuid,p_customer_id uuid,p_points bigint,p_type text,p_reference text
) returns bigint language plpgsql security definer set search_path='' as $$
declare v_customer public.billing_customers%rowtype;v_new bigint;v_user uuid:=auth.uid();
begin
 if v_user is null or not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_points is null or p_points<=0 or p_type not in ('earn','redeem','adjustment','expire') then raise exception 'Invalid loyalty transaction' using errcode='22023'; end if;
 select * into v_customer from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active for update;
 if not found then raise exception 'Customer not found' using errcode='P0002'; end if;
 v_new:=v_customer.loyalty_points+case when p_type='earn' then p_points else -p_points end;
 if v_new<0 then raise exception 'Insufficient loyalty points' using errcode='22023'; end if;
 update public.billing_customers set loyalty_points=v_new,updated_at=now() where id=p_customer_id and restaurant_id=p_restaurant_id;
 insert into public.billing_loyalty_transactions(restaurant_id,customer_id,points,transaction_type,reference,created_by)
 values(p_restaurant_id,p_customer_id,case when p_type='earn' then p_points else -p_points end,p_type,left(coalesce(p_reference,''),160),v_user);
 return v_new;
end $$;
revoke all on function public.adjust_billing_customer_loyalty(uuid,uuid,bigint,text,text) from public,anon;
grant execute on function public.adjust_billing_customer_loyalty(uuid,uuid,bigint,text,text) to authenticated;

commit;
notify pgrst

   or coalesce(v_item->>'price_paise','') !~ '^[0-9]{1,9} using errcode='22023'; end if;
 end loop;
 if p_table_id is not null and not exists(select 1 from public.dining_tables where id=p_table_id and restaurant_id=p_restaurant_id) then raise exception 'Table not found' using errcode='P0002'; end if;
 if p_customer_id is not null and not exists(select 1 from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active) then raise exception 'Customer not found' using errcode='P0002'; end if;
 insert into public.billing_saved_bills(id,restaurant_id,created_by,customer_id,bill_name,order_type,table_id,customer_name,customer_phone,notes,items,state,updated_at)
 values(v_id,p_restaurant_id,v_user,p_customer_id,left(coalesce(nullif(trim(p_bill_name),''),'Held bill'),120),p_order_type,p_table_id,left(coalesce(p_customer_name,''),120),left(coalesce(p_customer_phone,''),20),left(coalesce(p_notes,''),1000),p_items,p_state,now())
 on conflict(id) do update set customer_id=excluded.customer_id,bill_name=excluded.bill_name,order_type=excluded.order_type,table_id=excluded.table_id,customer_name=excluded.customer_name,customer_phone=excluded.customer_phone,notes=excluded.notes,items=excluded.items,state=excluded.state,updated_at=now()
 where billing_saved_bills.restaurant_id=p_restaurant_id and billing_saved_bills.created_by=v_user;
 if not found then raise exception 'Saved bill not found or not owned by this cashier' using errcode='42501'; end if;
 return v_id;
end $$;
revoke all on function public.save_billing_bill(uuid,uuid,text,text,uuid,uuid,text,text,text,jsonb,text) from public,anon;
grant execute on function public.save_billing_bill(uuid,uuid,text,text,uuid,uuid,text,text,text,jsonb,text) to authenticated;

create or replace function public.transfer_billing_order(p_restaurant_id uuid,p_order_id uuid,p_target_table_id uuid,p_target_cashier_id uuid default null)
returns void language plpgsql security definer set search_path='' as $$
declare v_order public.restaurant_orders%rowtype;
begin
 if auth.uid() is null then raise exception 'Authentication required' using errcode='28000'; end if;
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then raise exception 'Manager approval required to transfer bills' using errcode='42501'; end if;
 select * into v_order from public.restaurant_orders where id=p_order_id and restaurant_id=p_restaurant_id for update;
 if not found or v_order.status in ('completed','cancelled','voided') then raise exception 'Only open orders can be transferred' using errcode='55000'; end if;
 if p_target_table_id is not null and not exists(select 1 from public.dining_tables where id=p_target_table_id and restaurant_id=p_restaurant_id and status in ('available','occupied')) then raise exception 'Target table is unavailable' using errcode='55000'; end if;
 if p_target_cashier_id is not null and not exists(select 1 from public.restaurant_memberships where restaurant_id=p_restaurant_id and user_id=p_target_cashier_id and status='active' and role in ('owner','manager','cashier')) then raise exception 'Target cashier is not an active billing user' using errcode='22023'; end if;
 update public.restaurant_orders set table_id=p_target_table_id,cashier_user_id=coalesce(p_target_cashier_id,cashier_user_id),updated_at=now()
 where id=p_order_id and restaurant_id=p_restaurant_id;
 if p_target_table_id is not null then update public.dining_tables set status='occupied',updated_at=now() where id=p_target_table_id and restaurant_id=p_restaurant_id; end if;
end $$;
revoke all on function public.transfer_billing_order(uuid,uuid,uuid,uuid) from public,anon;
grant execute on function public.transfer_billing_order(uuid,uuid,uuid,uuid) to authenticated;

create or replace function public.set_billing_order_customer(p_restaurant_id uuid,p_order_id uuid,p_customer_id uuid,p_customer_name text,p_customer_phone text)
returns void language plpgsql security definer set search_path='' as $$
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if not exists(select 1 from public.restaurant_orders where id=p_order_id and restaurant_id=p_restaurant_id and status not in ('completed','cancelled','voided')) then raise exception 'Only open orders can be changed' using errcode='55000'; end if;
 if p_customer_id is not null and not exists(select 1 from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active) then raise exception 'Customer not found' using errcode='P0002'; end if;
 update public.restaurant_orders set customer_id=p_customer_id,customer_name=left(coalesce(p_customer_name,''),120),customer_phone=left(coalesce(p_customer_phone,''),20),updated_at=now()
 where id=p_order_id and restaurant_id=p_restaurant_id;
end $$;
revoke all on function public.set_billing_order_customer(uuid,uuid,uuid,text,text) from public,anon;
grant execute on function public.set_billing_order_customer(uuid,uuid,uuid,text,text) to authenticated;


create or replace function public.update_billing_order_item(
 p_restaurant_id uuid,p_order_item_id uuid,p_quantity integer,p_special_instructions text,p_cancel boolean default false
) returns void language plpgsql security definer set search_path='' as $$
declare v_order_id uuid; v_status text;
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 select order_id,status into v_order_id,v_status from public.restaurant_order_items
 where id=p_order_item_id and restaurant_id=p_restaurant_id for update;
 if not found then raise exception 'Order item not found' using errcode='P0002'; end if;
 if not exists(select 1 from public.restaurant_orders where id=v_order_id and restaurant_id=p_restaurant_id and status not in ('completed','cancelled','voided')) then raise exception 'Only open orders can be edited' using errcode='55000'; end if;
 if p_cancel then
  update public.restaurant_order_items set status='cancelled',updated_at=now() where id=p_order_item_id and restaurant_id=p_restaurant_id;
 elsif p_quantity between 1 and 999 then
  update public.restaurant_order_items set quantity=p_quantity,special_instructions=left(coalesce(p_special_instructions,''),500),updated_at=now()
   where id=p_order_item_id and restaurant_id=p_restaurant_id;
 else raise exception 'Quantity must be between 1 and 999' using errcode='22023';
 end if;
 update public.restaurant_orders set subtotal_paise=(select coalesce(sum(quantity*unit_price_paise),0)::integer from public.restaurant_order_items where restaurant_id=p_restaurant_id and order_id=v_order_id and status<>'cancelled'),updated_at=now()
 where id=v_order_id and restaurant_id=p_restaurant_id;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,v_order_id,'new','Main');
end $$;
revoke all on function public.update_billing_order_item(uuid,uuid,integer,text,boolean) from public,anon;
grant execute on function public.update_billing_order_item(uuid,uuid,integer,text,boolean) to authenticated;

create or replace function public.cancel_billing_order(p_restaurant_id uuid,p_order_id uuid,p_reason text)
returns void language plpgsql security definer set search_path='' as $$
declare v_table uuid;
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 select table_id into v_table from public.restaurant_orders where id=p_order_id and restaurant_id=p_restaurant_id and status not in ('completed','cancelled','voided') for update;
 if not found then raise exception 'Order cannot be cancelled' using errcode='55000'; end if;
 update public.restaurant_order_items set status='cancelled',updated_at=now() where restaurant_id=p_restaurant_id and order_id=p_order_id and status<>'cancelled';
 update public.kitchen_tickets set status='cancelled',updated_at=now() where restaurant_id=p_restaurant_id and order_id=p_order_id;
 update public.restaurant_orders set status='cancelled',notes=concat_ws(E'\\n',nullif(notes,''),'Cancellation: '||left(coalesce(p_reason,'No reason supplied'),300)),updated_at=now()
 where id=p_order_id and restaurant_id=p_restaurant_id;
 if v_table is not null and not exists(select 1 from public.restaurant_orders where restaurant_id=p_restaurant_id and table_id=v_table and id<>p_order_id and status not in ('completed','cancelled','voided')) then
  update public.dining_tables set status='available',updated_at=now() where id=v_table and restaurant_id=p_restaurant_id;
 end if;
end $$;
revoke all on function public.cancel_billing_order(uuid,uuid,text) from public,anon;
grant execute on function public.cancel_billing_order(uuid,uuid,text) to authenticated;

create or replace function public.merge_billing_orders(p_restaurant_id uuid,p_target_order_id uuid,p_source_order_id uuid)
returns void language plpgsql security definer set search_path='' as $$
declare v_target public.restaurant_orders%rowtype; v_source public.restaurant_orders%rowtype;
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then raise exception 'Manager approval required to merge bills' using errcode='42501'; end if;
 if p_target_order_id=p_source_order_id then raise exception 'Choose two different bills' using errcode='22023'; end if;
 select * into v_target from public.restaurant_orders where id=p_target_order_id and restaurant_id=p_restaurant_id for update;
 select * into v_source from public.restaurant_orders where id=p_source_order_id and restaurant_id=p_restaurant_id for update;
 if v_target.id is null or v_source.id is null or v_target.status in ('completed','cancelled','voided') or v_source.status in ('completed','cancelled','voided') then raise exception 'Only open bills can be merged' using errcode='55000'; end if;
 update public.restaurant_order_items set order_id=p_target_order_id,updated_at=now() where restaurant_id=p_restaurant_id and order_id=p_source_order_id;
 update public.kitchen_tickets set status='cancelled',updated_at=now() where restaurant_id=p_restaurant_id and order_id=p_source_order_id;
 update public.restaurant_orders set status='cancelled',notes=concat_ws(E'\\n',nullif(notes,''),'Merged into order '||v_target.order_number),updated_at=now()
 where id=p_source_order_id and restaurant_id=p_restaurant_id;
 update public.restaurant_orders set subtotal_paise=(select coalesce(sum(quantity*unit_price_paise),0)::integer from public.restaurant_order_items where restaurant_id=p_restaurant_id and order_id=p_target_order_id and status<>'cancelled'),updated_at=now()
 where id=p_target_order_id and restaurant_id=p_restaurant_id;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,p_target_order_id,'new','Main');
end $$;
revoke all on function public.merge_billing_orders(uuid,uuid,uuid) from public,anon;
grant execute on function public.merge_billing_orders(uuid,uuid,uuid) to authenticated;

create or replace function public.reopen_billing_order(p_restaurant_id uuid,p_order_id uuid)
returns void language plpgsql security definer set search_path='' as $$
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then raise exception 'Only an owner or manager may reopen a bill' using errcode='42501'; end if;
 perform 1 from public.restaurant_orders where id=p_order_id and restaurant_id=p_restaurant_id and status='completed' for update;
 if not found then raise exception 'Only completed bills can be reopened' using errcode='55000'; end if;
 if exists(select 1 from public.payment_transactions where restaurant_id=p_restaurant_id and order_id=p_order_id and status in ('paid','partially_refunded')) then
  raise exception 'This bill has recorded payments. Process a controlled refund or adjustment before reopening.' using errcode='55000';
 end if;
 update public.restaurant_orders set status='submitted',updated_at=now() where id=p_order_id and restaurant_id=p_restaurant_id;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,p_order_id,'new','Main');
end $$;
revoke all on function public.reopen_billing_order(uuid,uuid) from public,anon;
grant execute on function public.reopen_billing_order(uuid,uuid) to authenticated;

create or replace function public.split_billing_order(p_restaurant_id uuid,p_source_order_id uuid,p_item_quantities jsonb)
returns uuid language plpgsql security definer set search_path='' as $$
declare v_source public.restaurant_orders%rowtype; v_new uuid; v_line record; v_item public.restaurant_order_items%rowtype; v_quantity integer; v_sub bigint:=0;
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then raise exception 'Manager approval required to split bills' using errcode='42501'; end if;
 if jsonb_typeof(p_item_quantities)<>'array' or jsonb_array_length(p_item_quantities)=0 then raise exception 'Select items to move to the new bill' using errcode='22023'; end if;
 select * into v_source from public.restaurant_orders where id=p_source_order_id and restaurant_id=p_restaurant_id for update;
 if not found or v_source.status in ('completed','cancelled','voided') then raise exception 'Only open bills can be split' using errcode='55000'; end if;
 insert into public.restaurant_orders(restaurant_id,table_id,source,status,guest_count,customer_name,customer_id,customer_phone,notes,subtotal_paise,discount_paise,tax_paise,total_paise,tax_mode,tax_rate,created_by,assigned_to,order_type)
 values(v_source.restaurant_id,v_source.table_id,v_source.source,'submitted',v_source.guest_count,v_source.customer_name,v_source.customer_id,v_source.customer_phone,'Split from order '||v_source.order_number,0,0,0,0,'none',0,auth.uid(),v_source.assigned_to,v_source.order_type)
 returning id into v_new;
 for v_line in select value from jsonb_array_elements(p_item_quantities) loop
  if coalesce(v_line.value->>'item_id','') !~* '^[0-9a-f-]{36}
 or coalesce(v_line.value->>'quantity','') !~ '^[1-9][0-9]{0,2}$' then
 then raise exception 'Invalid split item' using errcode='22023'; end if;
  v_quantity:=(v_line.value->>'quantity')::integer;
  select * into v_item from public.restaurant_order_items where id=(v_line.value->>'item_id')::uuid and restaurant_id=p_restaurant_id and order_id=p_source_order_id and status<>'cancelled' for update;
  if not found or v_quantity>v_item.quantity then raise exception 'Split quantity exceeds the remaining item quantity' using errcode='22023'; end if;
  insert into public.restaurant_order_items(restaurant_id,order_id,menu_item_id,item_name,quantity,unit_price_paise,options,special_instructions,status)
  values(p_restaurant_id,v_new,v_item.menu_item_id,v_item.item_name,v_quantity,v_item.unit_price_paise,v_item.options,v_item.special_instructions,'pending');
  if v_quantity=v_item.quantity then update public.restaurant_order_items set status='cancelled',updated_at=now() where id=v_item.id and restaurant_id=p_restaurant_id;
  else update public.restaurant_order_items set quantity=quantity-v_quantity,updated_at=now() where id=v_item.id and restaurant_id=p_restaurant_id; end if;
 end loop;
 select coalesce(sum(quantity*unit_price_paise),0)::bigint into v_sub from public.restaurant_order_items where restaurant_id=p_restaurant_id and order_id=v_new and status<>'cancelled';
 if v_sub=0 then raise exception 'No billable items were split' using errcode='22023'; end if;
 update public.restaurant_orders set subtotal_paise=v_sub::integer,total_paise=v_sub::integer where id=v_new and restaurant_id=p_restaurant_id;
 update public.restaurant_orders set subtotal_paise=(select coalesce(sum(quantity*unit_price_paise),0)::integer from public.restaurant_order_items where restaurant_id=p_restaurant_id and order_id=p_source_order_id and status<>'cancelled'),updated_at=now()
 where id=p_source_order_id and restaurant_id=p_restaurant_id;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,v_new,'new','Main');
 return v_new;
end $$;
revoke all on function public.split_billing_order(uuid,uuid,jsonb) from public,anon;
grant execute on function public.split_billing_order(uuid,uuid,jsonb) to authenticated;


create table if not exists public.billing_order_idempotency (
 restaurant_id uuid not null references public.restaurants(id) on delete restrict,
 idempotency_key text not null check(char_length(idempotency_key) between 8 and 160),
 order_id uuid not null,
 operation text not null check(operation in ('create','add_items')),
 created_at timestamptz not null default now(),
 primary key(restaurant_id,idempotency_key),
 foreign key(restaurant_id,order_id) references public.restaurant_orders(restaurant_id,id) on delete restrict
);
alter table public.billing_order_idempotency enable row level security;
revoke all on public.billing_order_idempotency from public,anon,authenticated;

create unique index if not exists restaurant_orders_billing_reference_uidx
 on public.restaurant_orders(restaurant_id,billing_reference) where billing_reference is not null;

create or replace function public.create_billing_order(
 p_restaurant_id uuid,p_order_type text,p_table_id uuid,p_customer_id uuid,
 p_customer_name text,p_customer_phone text,p_notes text,p_items jsonb,p_idempotency_key text
) returns uuid language plpgsql security definer set search_path='' as $$
declare v_user uuid:=auth.uid();v_order uuid;v_item jsonb;v_menu public.menu_items%rowtype;v_qty integer;v_sub bigint:=0;v_source text;
begin
 if v_user is null then raise exception 'Authentication required' using errcode='28000'; end if;
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_order_type not in ('dine_in','delivery','takeaway','counter') then raise exception 'Invalid order type' using errcode='22023'; end if;
 if p_idempotency_key is null or char_length(p_idempotency_key) not between 8 and 160 then raise exception 'A valid order reference is required' using errcode='22023'; end if;
 select order_id into v_order from public.billing_order_idempotency where restaurant_id=p_restaurant_id and idempotency_key=p_idempotency_key;
 if v_order is not null then return v_order; end if;
 if p_order_type='dine_in' then
  if p_table_id is null or not exists(select 1 from public.dining_tables where id=p_table_id and restaurant_id=p_restaurant_id and status='available') then raise exception 'Select an available table for dine-in' using errcode='55000'; end if;
 elsif p_table_id is not null then raise exception 'Only dine-in orders can use a table' using errcode='22023'; end if;
 if p_customer_id is not null and not exists(select 1 from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active) then raise exception 'Customer not found' using errcode='P0002'; end if;
 if jsonb_typeof(p_items)<>'array' or jsonb_array_length(p_items) not between 1 and 100 then raise exception 'Add one or more valid items' using errcode='22023'; end if;
 for v_item in select value from jsonb_array_elements(p_items) loop
  if coalesce(v_item->>'menu_item_id','') !~* '^[0-9a-f-]{36}
 or coalesce(v_item->>'quantity','') !~ '^[1-9][0-9]{0,2}$' then
 then raise exception 'Invalid order item or quantity' using errcode='22023'; end if;
  v_qty:=(v_item->>'quantity')::integer;
  select * into v_menu from public.menu_items where id=(v_item->>'menu_item_id')::uuid and restaurant_id=p_restaurant_id and is_available=true;
  if not found then raise exception 'A selected menu item is unavailable' using errcode='55000'; end if;
  v_sub:=v_sub+v_menu.price_paise::bigint*v_qty;
  if v_sub>100000000 then raise exception 'Order total exceeds the allowed limit' using errcode='22003'; end if;
 end loop;
 v_source:=case p_order_type when 'delivery' then 'delivery' when 'takeaway' then 'takeaway' when 'counter' then 'counter' else 'billing' end;
 insert into public.restaurant_orders(restaurant_id,created_by,cashier_user_id,table_id,order_type,source,status,guest_count,customer_id,customer_name,customer_phone,notes,subtotal_paise,discount_paise,tax_paise,total_paise,tax_mode,tax_rate,billing_reference,submitted_at)
 values(p_restaurant_id,v_user,v_user,p_table_id,p_order_type,v_source,'submitted',1,p_customer_id,left(coalesce(p_customer_name,''),120),left(coalesce(p_customer_phone,''),20),left(coalesce(p_notes,''),1000),v_sub::integer,0,0,v_sub::integer,'none',0,p_idempotency_key,now())
 returning id into v_order;
 for v_item in select value from jsonb_array_elements(p_items) loop
  v_qty:=(v_item->>'quantity')::integer;
  select * into v_menu from public.menu_items where id=(v_item->>'menu_item_id')::uuid and restaurant_id=p_restaurant_id and is_available=true;
  insert into public.restaurant_order_items(restaurant_id,order_id,menu_item_id,item_name,quantity,unit_price_paise,options,special_instructions)
  values(p_restaurant_id,v_order,v_menu.id,v_menu.name,v_qty,v_menu.price_paise,'[]'::jsonb,left(coalesce(v_item->>'special_instructions',''),500));
 end loop;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,v_order,'new','Main');
 if p_table_id is not null then update public.dining_tables set status='occupied',updated_at=now() where id=p_table_id and restaurant_id=p_restaurant_id; end if;
 insert into public.billing_order_idempotency(restaurant_id,idempotency_key,order_id,operation) values(p_restaurant_id,p_idempotency_key,v_order,'create');
 return v_order;
exception when unique_violation then
 select order_id into v_order from public.billing_order_idempotency where restaurant_id=p_restaurant_id and idempotency_key=p_idempotency_key;
 if v_order is not null then return v_order; end if;
 raise;
end $$;
revoke all on function public.create_billing_order(uuid,text,uuid,uuid,text,text,text,jsonb,text) from public,anon;
grant execute on function public.create_billing_order(uuid,text,uuid,uuid,text,text,text,jsonb,text) to authenticated;

create or replace function public.add_items_to_billing_order(
 p_restaurant_id uuid,p_order_id uuid,p_items jsonb,p_idempotency_key text
) returns void language plpgsql security definer set search_path='' as $$
declare v_order public.restaurant_orders%rowtype;v_item jsonb;v_menu public.menu_items%rowtype;v_qty integer;
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_idempotency_key is null or char_length(p_idempotency_key) not between 8 and 160 then raise exception 'A valid update reference is required' using errcode='22023'; end if;
 select * into v_order from public.restaurant_orders where id=p_order_id and restaurant_id=p_restaurant_id for update;
 if not found or v_order.status in ('completed','cancelled','voided') then raise exception 'Only open bills can be edited' using errcode='55000'; end if;
 if exists(select 1 from public.billing_order_idempotency where restaurant_id=p_restaurant_id and idempotency_key=p_idempotency_key) then return; end if;
 if jsonb_typeof(p_items)<>'array' or jsonb_array_length(p_items) not between 1 and 100 then raise exception 'Add one or more items' using errcode='22023'; end if;
 for v_item in select value from jsonb_array_elements(p_items) loop
  if coalesce(v_item->>'menu_item_id','') !~* '^[0-9a-f-]{36}
 or coalesce(v_item->>'quantity','') !~ '^[1-9][0-9]{0,2}$' then
 then raise exception 'Invalid order item' using errcode='22023'; end if;
  v_qty:=(v_item->>'quantity')::integer;
  select * into v_menu from public.menu_items where id=(v_item->>'menu_item_id')::uuid and restaurant_id=p_restaurant_id and is_available=true;
  if not found then raise exception 'A selected menu item is unavailable' using errcode='55000'; end if;
  insert into public.restaurant_order_items(restaurant_id,order_id,menu_item_id,item_name,quantity,unit_price_paise,options,special_instructions)
  values(p_restaurant_id,p_order_id,v_menu.id,v_menu.name,v_qty,v_menu.price_paise,'[]'::jsonb,left(coalesce(v_item->>'special_instructions',''),500));
 end loop;
 update public.restaurant_orders set subtotal_paise=(select coalesce(sum(quantity*unit_price_paise),0)::integer from public.restaurant_order_items where restaurant_id=p_restaurant_id and order_id=p_order_id and status<>'cancelled'),updated_at=now()
 where id=p_order_id and restaurant_id=p_restaurant_id;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,p_order_id,'new','Main');
end $$;
revoke all on function public.add_items_to_billing_order(uuid,uuid,jsonb,text) from public,anon;
grant execute on function public.add_items_to_billing_order(uuid,uuid,jsonb,text) to authenticated;

create or replace function public.record_billing_customer_credit(
 p_restaurant_id uuid,p_customer_id uuid,p_amount_paise bigint,p_entry_type text,p_reference text,p_description text default ''
) returns jsonb language plpgsql security definer set search_path='' as $$
declare v_customer public.billing_customers%rowtype;v_outstanding bigint;v_user uuid:=auth.uid();v_entry uuid;
begin
 if v_user is null or not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_amount_paise is null or p_amount_paise<=0 or p_entry_type not in ('charge','payment','advance','refund','adjustment') then raise exception 'Invalid customer ledger entry' using errcode='22023'; end if;
 select * into v_customer from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active for update;
 if not found then raise exception 'Customer not found' using errcode='P0002'; end if;
 select coalesce(sum(amount_paise),0) into v_outstanding from public.billing_customer_ledger where restaurant_id=p_restaurant_id and customer_id=p_customer_id;
 if p_entry_type='charge' and v_outstanding+p_amount_paise>v_customer.credit_limit_paise then raise exception 'Customer credit limit would be exceeded' using errcode='22023'; end if;
 insert into public.billing_customer_ledger(restaurant_id,customer_id,entry_type,amount_paise,reference,description,created_by)
 values(p_restaurant_id,p_customer_id,p_entry_type,case when p_entry_type in ('charge') then p_amount_paise else -p_amount_paise end,left(coalesce(p_reference,''),160),left(coalesce(p_description,''),500),v_user) returning id into v_entry;
 select coalesce(sum(amount_paise),0) into v_outstanding from public.billing_customer_ledger where restaurant_id=p_restaurant_id and customer_id=p_customer_id;
 return jsonb_build_object('entry_id',v_entry,'outstanding_paise',v_outstanding,'credit_limit_paise',v_customer.credit_limit_paise,'available_credit_paise',greatest(0,v_customer.credit_limit_paise-v_outstanding));
end $$;
revoke all on function public.record_billing_customer_credit(uuid,uuid,bigint,text,text,text) from public,anon;
grant execute on function public.record_billing_customer_credit(uuid,uuid,bigint,text,text,text) to authenticated;

create or replace function public.adjust_billing_customer_wallet(
 p_restaurant_id uuid,p_customer_id uuid,p_amount_paise bigint,p_type text,p_reference text
) returns bigint language plpgsql security definer set search_path='' as $$
declare v_customer public.billing_customers%rowtype;v_new bigint;v_user uuid:=auth.uid();
begin
 if v_user is null or not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_amount_paise is null or p_amount_paise<=0 or p_type not in ('top_up','payment','refund','adjustment') then raise exception 'Invalid wallet transaction' using errcode='22023'; end if;
 select * into v_customer from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active for update;
 if not found then raise exception 'Customer not found' using errcode='P0002'; end if;
 v_new:=v_customer.wallet_balance_paise+case when p_type in ('top_up','refund') then p_amount_paise else -p_amount_paise end;
 if v_new<0 then raise exception 'Insufficient wallet balance' using errcode='22023'; end if;
 update public.billing_customers set wallet_balance_paise=v_new,updated_at=now() where id=p_customer_id and restaurant_id=p_restaurant_id;
 insert into public.billing_customer_wallet_transactions(restaurant_id,customer_id,amount_paise,transaction_type,reference,created_by)
 values(p_restaurant_id,p_customer_id,case when p_type in ('top_up','refund') then p_amount_paise else -p_amount_paise end,p_type,left(coalesce(p_reference,''),160),v_user);
 return v_new;
end $$;
revoke all on function public.adjust_billing_customer_wallet(uuid,uuid,bigint,text,text) from public,anon;
grant execute on function public.adjust_billing_customer_wallet(uuid,uuid,bigint,text,text) to authenticated;

create or replace function public.adjust_billing_customer_loyalty(
 p_restaurant_id uuid,p_customer_id uuid,p_points bigint,p_type text,p_reference text
) returns bigint language plpgsql security definer set search_path='' as $$
declare v_customer public.billing_customers%rowtype;v_new bigint;v_user uuid:=auth.uid();
begin
 if v_user is null or not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_points is null or p_points<=0 or p_type not in ('earn','redeem','adjustment','expire') then raise exception 'Invalid loyalty transaction' using errcode='22023'; end if;
 select * into v_customer from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active for update;
 if not found then raise exception 'Customer not found' using errcode='P0002'; end if;
 v_new:=v_customer.loyalty_points+case when p_type='earn' then p_points else -p_points end;
 if v_new<0 then raise exception 'Insufficient loyalty points' using errcode='22023'; end if;
 update public.billing_customers set loyalty_points=v_new,updated_at=now() where id=p_customer_id and restaurant_id=p_restaurant_id;
 insert into public.billing_loyalty_transactions(restaurant_id,customer_id,points,transaction_type,reference,created_by)
 values(p_restaurant_id,p_customer_id,case when p_type='earn' then p_points else -p_points end,p_type,left(coalesce(p_reference,''),160),v_user);
 return v_new;
end $$;
revoke all on function public.adjust_billing_customer_loyalty(uuid,uuid,bigint,text,text) from public,anon;
grant execute on function public.adjust_billing_customer_loyalty(uuid,uuid,bigint,text,text) to authenticated;

commit;
notify pgrst
 then raise exception 'Invalid saved bill line' using errcode='22023'; end if;
 end loop;
 if p_table_id is not null and not exists(select 1 from public.dining_tables where id=p_table_id and restaurant_id=p_restaurant_id) then raise exception 'Table not found' using errcode='P0002'; end if;
 if p_customer_id is not null and not exists(select 1 from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active) then raise exception 'Customer not found' using errcode='P0002'; end if;
 insert into public.billing_saved_bills(id,restaurant_id,created_by,customer_id,bill_name,order_type,table_id,customer_name,customer_phone,notes,items,state,updated_at)
 values(v_id,p_restaurant_id,v_user,p_customer_id,left(coalesce(nullif(trim(p_bill_name),''),'Held bill'),120),p_order_type,p_table_id,left(coalesce(p_customer_name,''),120),left(coalesce(p_customer_phone,''),20),left(coalesce(p_notes,''),1000),p_items,p_state,now())
 on conflict(id) do update set customer_id=excluded.customer_id,bill_name=excluded.bill_name,order_type=excluded.order_type,table_id=excluded.table_id,customer_name=excluded.customer_name,customer_phone=excluded.customer_phone,notes=excluded.notes,items=excluded.items,state=excluded.state,updated_at=now()
 where billing_saved_bills.restaurant_id=p_restaurant_id and billing_saved_bills.created_by=v_user;
 if not found then raise exception 'Saved bill not found or not owned by this cashier' using errcode='42501'; end if;
 return v_id;
end $$;
revoke all on function public.save_billing_bill(uuid,uuid,text,text,uuid,uuid,text,text,text,jsonb,text) from public,anon;
grant execute on function public.save_billing_bill(uuid,uuid,text,text,uuid,uuid,text,text,text,jsonb,text) to authenticated;

create or replace function public.transfer_billing_order(p_restaurant_id uuid,p_order_id uuid,p_target_table_id uuid,p_target_cashier_id uuid default null)
returns void language plpgsql security definer set search_path='' as $$
declare v_order public.restaurant_orders%rowtype;
begin
 if auth.uid() is null then raise exception 'Authentication required' using errcode='28000'; end if;
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then raise exception 'Manager approval required to transfer bills' using errcode='42501'; end if;
 select * into v_order from public.restaurant_orders where id=p_order_id and restaurant_id=p_restaurant_id for update;
 if not found or v_order.status in ('completed','cancelled','voided') then raise exception 'Only open orders can be transferred' using errcode='55000'; end if;
 if p_target_table_id is not null and not exists(select 1 from public.dining_tables where id=p_target_table_id and restaurant_id=p_restaurant_id and status in ('available','occupied')) then raise exception 'Target table is unavailable' using errcode='55000'; end if;
 if p_target_cashier_id is not null and not exists(select 1 from public.restaurant_memberships where restaurant_id=p_restaurant_id and user_id=p_target_cashier_id and status='active' and role in ('owner','manager','cashier')) then raise exception 'Target cashier is not an active billing user' using errcode='22023'; end if;
 update public.restaurant_orders set table_id=p_target_table_id,cashier_user_id=coalesce(p_target_cashier_id,cashier_user_id),updated_at=now()
 where id=p_order_id and restaurant_id=p_restaurant_id;
 if p_target_table_id is not null then update public.dining_tables set status='occupied',updated_at=now() where id=p_target_table_id and restaurant_id=p_restaurant_id; end if;
end $$;
revoke all on function public.transfer_billing_order(uuid,uuid,uuid,uuid) from public,anon;
grant execute on function public.transfer_billing_order(uuid,uuid,uuid,uuid) to authenticated;

create or replace function public.set_billing_order_customer(p_restaurant_id uuid,p_order_id uuid,p_customer_id uuid,p_customer_name text,p_customer_phone text)
returns void language plpgsql security definer set search_path='' as $$
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if not exists(select 1 from public.restaurant_orders where id=p_order_id and restaurant_id=p_restaurant_id and status not in ('completed','cancelled','voided')) then raise exception 'Only open orders can be changed' using errcode='55000'; end if;
 if p_customer_id is not null and not exists(select 1 from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active) then raise exception 'Customer not found' using errcode='P0002'; end if;
 update public.restaurant_orders set customer_id=p_customer_id,customer_name=left(coalesce(p_customer_name,''),120),customer_phone=left(coalesce(p_customer_phone,''),20),updated_at=now()
 where id=p_order_id and restaurant_id=p_restaurant_id;
end $$;
revoke all on function public.set_billing_order_customer(uuid,uuid,uuid,text,text) from public,anon;
grant execute on function public.set_billing_order_customer(uuid,uuid,uuid,text,text) to authenticated;


create or replace function public.update_billing_order_item(
 p_restaurant_id uuid,p_order_item_id uuid,p_quantity integer,p_special_instructions text,p_cancel boolean default false
) returns void language plpgsql security definer set search_path='' as $$
declare v_order_id uuid; v_status text;
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 select order_id,status into v_order_id,v_status from public.restaurant_order_items
 where id=p_order_item_id and restaurant_id=p_restaurant_id for update;
 if not found then raise exception 'Order item not found' using errcode='P0002'; end if;
 if not exists(select 1 from public.restaurant_orders where id=v_order_id and restaurant_id=p_restaurant_id and status not in ('completed','cancelled','voided')) then raise exception 'Only open orders can be edited' using errcode='55000'; end if;
 if p_cancel then
  update public.restaurant_order_items set status='cancelled',updated_at=now() where id=p_order_item_id and restaurant_id=p_restaurant_id;
 elsif p_quantity between 1 and 999 then
  update public.restaurant_order_items set quantity=p_quantity,special_instructions=left(coalesce(p_special_instructions,''),500),updated_at=now()
   where id=p_order_item_id and restaurant_id=p_restaurant_id;
 else raise exception 'Quantity must be between 1 and 999' using errcode='22023';
 end if;
 update public.restaurant_orders set subtotal_paise=(select coalesce(sum(quantity*unit_price_paise),0)::integer from public.restaurant_order_items where restaurant_id=p_restaurant_id and order_id=v_order_id and status<>'cancelled'),updated_at=now()
 where id=v_order_id and restaurant_id=p_restaurant_id;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,v_order_id,'new','Main');
end $$;
revoke all on function public.update_billing_order_item(uuid,uuid,integer,text,boolean) from public,anon;
grant execute on function public.update_billing_order_item(uuid,uuid,integer,text,boolean) to authenticated;

create or replace function public.cancel_billing_order(p_restaurant_id uuid,p_order_id uuid,p_reason text)
returns void language plpgsql security definer set search_path='' as $$
declare v_table uuid;
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 select table_id into v_table from public.restaurant_orders where id=p_order_id and restaurant_id=p_restaurant_id and status not in ('completed','cancelled','voided') for update;
 if not found then raise exception 'Order cannot be cancelled' using errcode='55000'; end if;
 update public.restaurant_order_items set status='cancelled',updated_at=now() where restaurant_id=p_restaurant_id and order_id=p_order_id and status<>'cancelled';
 update public.kitchen_tickets set status='cancelled',updated_at=now() where restaurant_id=p_restaurant_id and order_id=p_order_id;
 update public.restaurant_orders set status='cancelled',notes=concat_ws(E'\\n',nullif(notes,''),'Cancellation: '||left(coalesce(p_reason,'No reason supplied'),300)),updated_at=now()
 where id=p_order_id and restaurant_id=p_restaurant_id;
 if v_table is not null and not exists(select 1 from public.restaurant_orders where restaurant_id=p_restaurant_id and table_id=v_table and id<>p_order_id and status not in ('completed','cancelled','voided')) then
  update public.dining_tables set status='available',updated_at=now() where id=v_table and restaurant_id=p_restaurant_id;
 end if;
end $$;
revoke all on function public.cancel_billing_order(uuid,uuid,text) from public,anon;
grant execute on function public.cancel_billing_order(uuid,uuid,text) to authenticated;

create or replace function public.merge_billing_orders(p_restaurant_id uuid,p_target_order_id uuid,p_source_order_id uuid)
returns void language plpgsql security definer set search_path='' as $$
declare v_target public.restaurant_orders%rowtype; v_source public.restaurant_orders%rowtype;
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then raise exception 'Manager approval required to merge bills' using errcode='42501'; end if;
 if p_target_order_id=p_source_order_id then raise exception 'Choose two different bills' using errcode='22023'; end if;
 select * into v_target from public.restaurant_orders where id=p_target_order_id and restaurant_id=p_restaurant_id for update;
 select * into v_source from public.restaurant_orders where id=p_source_order_id and restaurant_id=p_restaurant_id for update;
 if v_target.id is null or v_source.id is null or v_target.status in ('completed','cancelled','voided') or v_source.status in ('completed','cancelled','voided') then raise exception 'Only open bills can be merged' using errcode='55000'; end if;
 update public.restaurant_order_items set order_id=p_target_order_id,updated_at=now() where restaurant_id=p_restaurant_id and order_id=p_source_order_id;
 update public.kitchen_tickets set status='cancelled',updated_at=now() where restaurant_id=p_restaurant_id and order_id=p_source_order_id;
 update public.restaurant_orders set status='cancelled',notes=concat_ws(E'\\n',nullif(notes,''),'Merged into order '||v_target.order_number),updated_at=now()
 where id=p_source_order_id and restaurant_id=p_restaurant_id;
 update public.restaurant_orders set subtotal_paise=(select coalesce(sum(quantity*unit_price_paise),0)::integer from public.restaurant_order_items where restaurant_id=p_restaurant_id and order_id=p_target_order_id and status<>'cancelled'),updated_at=now()
 where id=p_target_order_id and restaurant_id=p_restaurant_id;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,p_target_order_id,'new','Main');
end $$;
revoke all on function public.merge_billing_orders(uuid,uuid,uuid) from public,anon;
grant execute on function public.merge_billing_orders(uuid,uuid,uuid) to authenticated;

create or replace function public.reopen_billing_order(p_restaurant_id uuid,p_order_id uuid)
returns void language plpgsql security definer set search_path='' as $$
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then raise exception 'Only an owner or manager may reopen a bill' using errcode='42501'; end if;
 perform 1 from public.restaurant_orders where id=p_order_id and restaurant_id=p_restaurant_id and status='completed' for update;
 if not found then raise exception 'Only completed bills can be reopened' using errcode='55000'; end if;
 if exists(select 1 from public.payment_transactions where restaurant_id=p_restaurant_id and order_id=p_order_id and status in ('paid','partially_refunded')) then
  raise exception 'This bill has recorded payments. Process a controlled refund or adjustment before reopening.' using errcode='55000';
 end if;
 update public.restaurant_orders set status='submitted',updated_at=now() where id=p_order_id and restaurant_id=p_restaurant_id;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,p_order_id,'new','Main');
end $$;
revoke all on function public.reopen_billing_order(uuid,uuid) from public,anon;
grant execute on function public.reopen_billing_order(uuid,uuid) to authenticated;

create or replace function public.split_billing_order(p_restaurant_id uuid,p_source_order_id uuid,p_item_quantities jsonb)
returns uuid language plpgsql security definer set search_path='' as $$
declare v_source public.restaurant_orders%rowtype; v_new uuid; v_line record; v_item public.restaurant_order_items%rowtype; v_quantity integer; v_sub bigint:=0;
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then raise exception 'Manager approval required to split bills' using errcode='42501'; end if;
 if jsonb_typeof(p_item_quantities)<>'array' or jsonb_array_length(p_item_quantities)=0 then raise exception 'Select items to move to the new bill' using errcode='22023'; end if;
 select * into v_source from public.restaurant_orders where id=p_source_order_id and restaurant_id=p_restaurant_id for update;
 if not found or v_source.status in ('completed','cancelled','voided') then raise exception 'Only open bills can be split' using errcode='55000'; end if;
 insert into public.restaurant_orders(restaurant_id,table_id,source,status,guest_count,customer_name,customer_id,customer_phone,notes,subtotal_paise,discount_paise,tax_paise,total_paise,tax_mode,tax_rate,created_by,assigned_to,order_type)
 values(v_source.restaurant_id,v_source.table_id,v_source.source,'submitted',v_source.guest_count,v_source.customer_name,v_source.customer_id,v_source.customer_phone,'Split from order '||v_source.order_number,0,0,0,0,'none',0,auth.uid(),v_source.assigned_to,v_source.order_type)
 returning id into v_new;
 for v_line in select value from jsonb_array_elements(p_item_quantities) loop
  if coalesce(v_line.value->>'item_id','') !~* '^[0-9a-f-]{36}
 or coalesce(v_line.value->>'quantity','') !~ '^[1-9][0-9]{0,2}$' then
 then raise exception 'Invalid split item' using errcode='22023'; end if;
  v_quantity:=(v_line.value->>'quantity')::integer;
  select * into v_item from public.restaurant_order_items where id=(v_line.value->>'item_id')::uuid and restaurant_id=p_restaurant_id and order_id=p_source_order_id and status<>'cancelled' for update;
  if not found or v_quantity>v_item.quantity then raise exception 'Split quantity exceeds the remaining item quantity' using errcode='22023'; end if;
  insert into public.restaurant_order_items(restaurant_id,order_id,menu_item_id,item_name,quantity,unit_price_paise,options,special_instructions,status)
  values(p_restaurant_id,v_new,v_item.menu_item_id,v_item.item_name,v_quantity,v_item.unit_price_paise,v_item.options,v_item.special_instructions,'pending');
  if v_quantity=v_item.quantity then update public.restaurant_order_items set status='cancelled',updated_at=now() where id=v_item.id and restaurant_id=p_restaurant_id;
  else update public.restaurant_order_items set quantity=quantity-v_quantity,updated_at=now() where id=v_item.id and restaurant_id=p_restaurant_id; end if;
 end loop;
 select coalesce(sum(quantity*unit_price_paise),0)::bigint into v_sub from public.restaurant_order_items where restaurant_id=p_restaurant_id and order_id=v_new and status<>'cancelled';
 if v_sub=0 then raise exception 'No billable items were split' using errcode='22023'; end if;
 update public.restaurant_orders set subtotal_paise=v_sub::integer,total_paise=v_sub::integer where id=v_new and restaurant_id=p_restaurant_id;
 update public.restaurant_orders set subtotal_paise=(select coalesce(sum(quantity*unit_price_paise),0)::integer from public.restaurant_order_items where restaurant_id=p_restaurant_id and order_id=p_source_order_id and status<>'cancelled'),updated_at=now()
 where id=p_source_order_id and restaurant_id=p_restaurant_id;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,v_new,'new','Main');
 return v_new;
end $$;
revoke all on function public.split_billing_order(uuid,uuid,jsonb) from public,anon;
grant execute on function public.split_billing_order(uuid,uuid,jsonb) to authenticated;


create table if not exists public.billing_order_idempotency (
 restaurant_id uuid not null references public.restaurants(id) on delete restrict,
 idempotency_key text not null check(char_length(idempotency_key) between 8 and 160),
 order_id uuid not null,
 operation text not null check(operation in ('create','add_items')),
 created_at timestamptz not null default now(),
 primary key(restaurant_id,idempotency_key),
 foreign key(restaurant_id,order_id) references public.restaurant_orders(restaurant_id,id) on delete restrict
);
alter table public.billing_order_idempotency enable row level security;
revoke all on public.billing_order_idempotency from public,anon,authenticated;

create unique index if not exists restaurant_orders_billing_reference_uidx
 on public.restaurant_orders(restaurant_id,billing_reference) where billing_reference is not null;

create or replace function public.create_billing_order(
 p_restaurant_id uuid,p_order_type text,p_table_id uuid,p_customer_id uuid,
 p_customer_name text,p_customer_phone text,p_notes text,p_items jsonb,p_idempotency_key text
) returns uuid language plpgsql security definer set search_path='' as $$
declare v_user uuid:=auth.uid();v_order uuid;v_item jsonb;v_menu public.menu_items%rowtype;v_qty integer;v_sub bigint:=0;v_source text;
begin
 if v_user is null then raise exception 'Authentication required' using errcode='28000'; end if;
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_order_type not in ('dine_in','delivery','takeaway','counter') then raise exception 'Invalid order type' using errcode='22023'; end if;
 if p_idempotency_key is null or char_length(p_idempotency_key) not between 8 and 160 then raise exception 'A valid order reference is required' using errcode='22023'; end if;
 select order_id into v_order from public.billing_order_idempotency where restaurant_id=p_restaurant_id and idempotency_key=p_idempotency_key;
 if v_order is not null then return v_order; end if;
 if p_order_type='dine_in' then
  if p_table_id is null or not exists(select 1 from public.dining_tables where id=p_table_id and restaurant_id=p_restaurant_id and status='available') then raise exception 'Select an available table for dine-in' using errcode='55000'; end if;
 elsif p_table_id is not null then raise exception 'Only dine-in orders can use a table' using errcode='22023'; end if;
 if p_customer_id is not null and not exists(select 1 from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active) then raise exception 'Customer not found' using errcode='P0002'; end if;
 if jsonb_typeof(p_items)<>'array' or jsonb_array_length(p_items) not between 1 and 100 then raise exception 'Add one or more valid items' using errcode='22023'; end if;
 for v_item in select value from jsonb_array_elements(p_items) loop
  if coalesce(v_item->>'menu_item_id','') !~* '^[0-9a-f-]{36}
 or coalesce(v_item->>'quantity','') !~ '^[1-9][0-9]{0,2}$' then
 then raise exception 'Invalid order item or quantity' using errcode='22023'; end if;
  v_qty:=(v_item->>'quantity')::integer;
  select * into v_menu from public.menu_items where id=(v_item->>'menu_item_id')::uuid and restaurant_id=p_restaurant_id and is_available=true;
  if not found then raise exception 'A selected menu item is unavailable' using errcode='55000'; end if;
  v_sub:=v_sub+v_menu.price_paise::bigint*v_qty;
  if v_sub>100000000 then raise exception 'Order total exceeds the allowed limit' using errcode='22003'; end if;
 end loop;
 v_source:=case p_order_type when 'delivery' then 'delivery' when 'takeaway' then 'takeaway' when 'counter' then 'counter' else 'billing' end;
 insert into public.restaurant_orders(restaurant_id,created_by,cashier_user_id,table_id,order_type,source,status,guest_count,customer_id,customer_name,customer_phone,notes,subtotal_paise,discount_paise,tax_paise,total_paise,tax_mode,tax_rate,billing_reference,submitted_at)
 values(p_restaurant_id,v_user,v_user,p_table_id,p_order_type,v_source,'submitted',1,p_customer_id,left(coalesce(p_customer_name,''),120),left(coalesce(p_customer_phone,''),20),left(coalesce(p_notes,''),1000),v_sub::integer,0,0,v_sub::integer,'none',0,p_idempotency_key,now())
 returning id into v_order;
 for v_item in select value from jsonb_array_elements(p_items) loop
  v_qty:=(v_item->>'quantity')::integer;
  select * into v_menu from public.menu_items where id=(v_item->>'menu_item_id')::uuid and restaurant_id=p_restaurant_id and is_available=true;
  insert into public.restaurant_order_items(restaurant_id,order_id,menu_item_id,item_name,quantity,unit_price_paise,options,special_instructions)
  values(p_restaurant_id,v_order,v_menu.id,v_menu.name,v_qty,v_menu.price_paise,'[]'::jsonb,left(coalesce(v_item->>'special_instructions',''),500));
 end loop;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,v_order,'new','Main');
 if p_table_id is not null then update public.dining_tables set status='occupied',updated_at=now() where id=p_table_id and restaurant_id=p_restaurant_id; end if;
 insert into public.billing_order_idempotency(restaurant_id,idempotency_key,order_id,operation) values(p_restaurant_id,p_idempotency_key,v_order,'create');
 return v_order;
exception when unique_violation then
 select order_id into v_order from public.billing_order_idempotency where restaurant_id=p_restaurant_id and idempotency_key=p_idempotency_key;
 if v_order is not null then return v_order; end if;
 raise;
end $$;
revoke all on function public.create_billing_order(uuid,text,uuid,uuid,text,text,text,jsonb,text) from public,anon;
grant execute on function public.create_billing_order(uuid,text,uuid,uuid,text,text,text,jsonb,text) to authenticated;

create or replace function public.add_items_to_billing_order(
 p_restaurant_id uuid,p_order_id uuid,p_items jsonb,p_idempotency_key text
) returns void language plpgsql security definer set search_path='' as $$
declare v_order public.restaurant_orders%rowtype;v_item jsonb;v_menu public.menu_items%rowtype;v_qty integer;
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_idempotency_key is null or char_length(p_idempotency_key) not between 8 and 160 then raise exception 'A valid update reference is required' using errcode='22023'; end if;
 select * into v_order from public.restaurant_orders where id=p_order_id and restaurant_id=p_restaurant_id for update;
 if not found or v_order.status in ('completed','cancelled','voided') then raise exception 'Only open bills can be edited' using errcode='55000'; end if;
 if exists(select 1 from public.billing_order_idempotency where restaurant_id=p_restaurant_id and idempotency_key=p_idempotency_key) then return; end if;
 if jsonb_typeof(p_items)<>'array' or jsonb_array_length(p_items) not between 1 and 100 then raise exception 'Add one or more items' using errcode='22023'; end if;
 for v_item in select value from jsonb_array_elements(p_items) loop
  if coalesce(v_item->>'menu_item_id','') !~* '^[0-9a-f-]{36}
 or coalesce(v_item->>'quantity','') !~ '^[1-9][0-9]{0,2}$' then
 then raise exception 'Invalid order item' using errcode='22023'; end if;
  v_qty:=(v_item->>'quantity')::integer;
  select * into v_menu from public.menu_items where id=(v_item->>'menu_item_id')::uuid and restaurant_id=p_restaurant_id and is_available=true;
  if not found then raise exception 'A selected menu item is unavailable' using errcode='55000'; end if;
  insert into public.restaurant_order_items(restaurant_id,order_id,menu_item_id,item_name,quantity,unit_price_paise,options,special_instructions)
  values(p_restaurant_id,p_order_id,v_menu.id,v_menu.name,v_qty,v_menu.price_paise,'[]'::jsonb,left(coalesce(v_item->>'special_instructions',''),500));
 end loop;
 update public.restaurant_orders set subtotal_paise=(select coalesce(sum(quantity*unit_price_paise),0)::integer from public.restaurant_order_items where restaurant_id=p_restaurant_id and order_id=p_order_id and status<>'cancelled'),updated_at=now()
 where id=p_order_id and restaurant_id=p_restaurant_id;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,p_order_id,'new','Main');
end $$;
revoke all on function public.add_items_to_billing_order(uuid,uuid,jsonb,text) from public,anon;
grant execute on function public.add_items_to_billing_order(uuid,uuid,jsonb,text) to authenticated;

create or replace function public.record_billing_customer_credit(
 p_restaurant_id uuid,p_customer_id uuid,p_amount_paise bigint,p_entry_type text,p_reference text,p_description text default ''
) returns jsonb language plpgsql security definer set search_path='' as $$
declare v_customer public.billing_customers%rowtype;v_outstanding bigint;v_user uuid:=auth.uid();v_entry uuid;
begin
 if v_user is null or not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_amount_paise is null or p_amount_paise<=0 or p_entry_type not in ('charge','payment','advance','refund','adjustment') then raise exception 'Invalid customer ledger entry' using errcode='22023'; end if;
 select * into v_customer from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active for update;
 if not found then raise exception 'Customer not found' using errcode='P0002'; end if;
 select coalesce(sum(amount_paise),0) into v_outstanding from public.billing_customer_ledger where restaurant_id=p_restaurant_id and customer_id=p_customer_id;
 if p_entry_type='charge' and v_outstanding+p_amount_paise>v_customer.credit_limit_paise then raise exception 'Customer credit limit would be exceeded' using errcode='22023'; end if;
 insert into public.billing_customer_ledger(restaurant_id,customer_id,entry_type,amount_paise,reference,description,created_by)
 values(p_restaurant_id,p_customer_id,p_entry_type,case when p_entry_type in ('charge') then p_amount_paise else -p_amount_paise end,left(coalesce(p_reference,''),160),left(coalesce(p_description,''),500),v_user) returning id into v_entry;
 select coalesce(sum(amount_paise),0) into v_outstanding from public.billing_customer_ledger where restaurant_id=p_restaurant_id and customer_id=p_customer_id;
 return jsonb_build_object('entry_id',v_entry,'outstanding_paise',v_outstanding,'credit_limit_paise',v_customer.credit_limit_paise,'available_credit_paise',greatest(0,v_customer.credit_limit_paise-v_outstanding));
end $$;
revoke all on function public.record_billing_customer_credit(uuid,uuid,bigint,text,text,text) from public,anon;
grant execute on function public.record_billing_customer_credit(uuid,uuid,bigint,text,text,text) to authenticated;

create or replace function public.adjust_billing_customer_wallet(
 p_restaurant_id uuid,p_customer_id uuid,p_amount_paise bigint,p_type text,p_reference text
) returns bigint language plpgsql security definer set search_path='' as $$
declare v_customer public.billing_customers%rowtype;v_new bigint;v_user uuid:=auth.uid();
begin
 if v_user is null or not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_amount_paise is null or p_amount_paise<=0 or p_type not in ('top_up','payment','refund','adjustment') then raise exception 'Invalid wallet transaction' using errcode='22023'; end if;
 select * into v_customer from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active for update;
 if not found then raise exception 'Customer not found' using errcode='P0002'; end if;
 v_new:=v_customer.wallet_balance_paise+case when p_type in ('top_up','refund') then p_amount_paise else -p_amount_paise end;
 if v_new<0 then raise exception 'Insufficient wallet balance' using errcode='22023'; end if;
 update public.billing_customers set wallet_balance_paise=v_new,updated_at=now() where id=p_customer_id and restaurant_id=p_restaurant_id;
 insert into public.billing_customer_wallet_transactions(restaurant_id,customer_id,amount_paise,transaction_type,reference,created_by)
 values(p_restaurant_id,p_customer_id,case when p_type in ('top_up','refund') then p_amount_paise else -p_amount_paise end,p_type,left(coalesce(p_reference,''),160),v_user);
 return v_new;
end $$;
revoke all on function public.adjust_billing_customer_wallet(uuid,uuid,bigint,text,text) from public,anon;
grant execute on function public.adjust_billing_customer_wallet(uuid,uuid,bigint,text,text) to authenticated;

create or replace function public.adjust_billing_customer_loyalty(
 p_restaurant_id uuid,p_customer_id uuid,p_points bigint,p_type text,p_reference text
) returns bigint language plpgsql security definer set search_path='' as $$
declare v_customer public.billing_customers%rowtype;v_new bigint;v_user uuid:=auth.uid();
begin
 if v_user is null or not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_points is null or p_points<=0 or p_type not in ('earn','redeem','adjustment','expire') then raise exception 'Invalid loyalty transaction' using errcode='22023'; end if;
 select * into v_customer from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active for update;
 if not found then raise exception 'Customer not found' using errcode='P0002'; end if;
 v_new:=v_customer.loyalty_points+case when p_type='earn' then p_points else -p_points end;
 if v_new<0 then raise exception 'Insufficient loyalty points' using errcode='22023'; end if;
 update public.billing_customers set loyalty_points=v_new,updated_at=now() where id=p_customer_id and restaurant_id=p_restaurant_id;
 insert into public.billing_loyalty_transactions(restaurant_id,customer_id,points,transaction_type,reference,created_by)
 values(p_restaurant_id,p_customer_id,case when p_type='earn' then p_points else -p_points end,p_type,left(coalesce(p_reference,''),160),v_user);
 return v_new;
end $$;
revoke all on function public.adjust_billing_customer_loyalty(uuid,uuid,bigint,text,text) from public,anon;
grant execute on function public.adjust_billing_customer_loyalty(uuid,uuid,bigint,text,text) to authenticated;

commit;
notify pgrst
 then
  raise exception 'Invalid order item' using errcode='22023'; end if;
  v_qty:=(v_item->>'quantity')::integer;
  select * into v_menu from public.menu_items where id=(v_item->>'menu_item_id')::uuid and restaurant_id=p_restaurant_id and is_available=true;
  if not found then raise exception 'A selected menu item is unavailable' using errcode='55000'; end if;
  insert into public.restaurant_order_items(restaurant_id,order_id,menu_item_id,item_name,quantity,unit_price_paise,options,special_instructions)
  values(p_restaurant_id,p_order_id,v_menu.id,v_menu.name,v_qty,v_menu.price_paise,'[]'::jsonb,left(coalesce(v_item->>'special_instructions',''),500));
 end loop;
 update public.restaurant_orders set subtotal_paise=(select coalesce(sum(quantity*unit_price_paise),0)::integer from public.restaurant_order_items where restaurant_id=p_restaurant_id and order_id=p_order_id and status<>'cancelled'),updated_at=now()
 where id=p_order_id and restaurant_id=p_restaurant_id;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,p_order_id,'new','Main');
end $$;
revoke all on function public.add_items_to_billing_order(uuid,uuid,jsonb,text) from public,anon;
grant execute on function public.add_items_to_billing_order(uuid,uuid,jsonb,text) to authenticated;

create or replace function public.record_billing_customer_credit(
 p_restaurant_id uuid,p_customer_id uuid,p_amount_paise bigint,p_entry_type text,p_reference text,p_description text default ''
) returns jsonb language plpgsql security definer set search_path='' as $$
declare v_customer public.billing_customers%rowtype;v_outstanding bigint;v_user uuid:=auth.uid();v_entry uuid;
begin
 if v_user is null or not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_amount_paise is null or p_amount_paise<=0 or p_entry_type not in ('charge','payment','advance','refund','adjustment') then raise exception 'Invalid customer ledger entry' using errcode='22023'; end if;
 select * into v_customer from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active for update;
 if not found then raise exception 'Customer not found' using errcode='P0002'; end if;
 select coalesce(sum(amount_paise),0) into v_outstanding from public.billing_customer_ledger where restaurant_id=p_restaurant_id and customer_id=p_customer_id;
 if p_entry_type='charge' and v_outstanding+p_amount_paise>v_customer.credit_limit_paise then raise exception 'Customer credit limit would be exceeded' using errcode='22023'; end if;
 insert into public.billing_customer_ledger(restaurant_id,customer_id,entry_type,amount_paise,reference,description,created_by)
 values(p_restaurant_id,p_customer_id,p_entry_type,case when p_entry_type in ('charge') then p_amount_paise else -p_amount_paise end,left(coalesce(p_reference,''),160),left(coalesce(p_description,''),500),v_user) returning id into v_entry;
 select coalesce(sum(amount_paise),0) into v_outstanding from public.billing_customer_ledger where restaurant_id=p_restaurant_id and customer_id=p_customer_id;
 return jsonb_build_object('entry_id',v_entry,'outstanding_paise',v_outstanding,'credit_limit_paise',v_customer.credit_limit_paise,'available_credit_paise',greatest(0,v_customer.credit_limit_paise-v_outstanding));
end $$;
revoke all on function public.record_billing_customer_credit(uuid,uuid,bigint,text,text,text) from public,anon;
grant execute on function public.record_billing_customer_credit(uuid,uuid,bigint,text,text,text) to authenticated;

create or replace function public.adjust_billing_customer_wallet(
 p_restaurant_id uuid,p_customer_id uuid,p_amount_paise bigint,p_type text,p_reference text
) returns bigint language plpgsql security definer set search_path='' as $$
declare v_customer public.billing_customers%rowtype;v_new bigint;v_user uuid:=auth.uid();
begin
 if v_user is null or not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_amount_paise is null or p_amount_paise<=0 or p_type not in ('top_up','payment','refund','adjustment') then raise exception 'Invalid wallet transaction' using errcode='22023'; end if;
 select * into v_customer from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active for update;
 if not found then raise exception 'Customer not found' using errcode='P0002'; end if;
 v_new:=v_customer.wallet_balance_paise+case when p_type in ('top_up','refund') then p_amount_paise else -p_amount_paise end;
 if v_new<0 then raise exception 'Insufficient wallet balance' using errcode='22023'; end if;
 update public.billing_customers set wallet_balance_paise=v_new,updated_at=now() where id=p_customer_id and restaurant_id=p_restaurant_id;
 insert into public.billing_customer_wallet_transactions(restaurant_id,customer_id,amount_paise,transaction_type,reference,created_by)
 values(p_restaurant_id,p_customer_id,case when p_type in ('top_up','refund') then p_amount_paise else -p_amount_paise end,p_type,left(coalesce(p_reference,''),160),v_user);
 return v_new;
end $$;
revoke all on function public.adjust_billing_customer_wallet(uuid,uuid,bigint,text,text) from public,anon;
grant execute on function public.adjust_billing_customer_wallet(uuid,uuid,bigint,text,text) to authenticated;

create or replace function public.adjust_billing_customer_loyalty(
 p_restaurant_id uuid,p_customer_id uuid,p_points bigint,p_type text,p_reference text
) returns bigint language plpgsql security definer set search_path='' as $$
declare v_customer public.billing_customers%rowtype;v_new bigint;v_user uuid:=auth.uid();
begin
 if v_user is null or not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_points is null or p_points<=0 or p_type not in ('earn','redeem','adjustment','expire') then raise exception 'Invalid loyalty transaction' using errcode='22023'; end if;
 select * into v_customer from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active for update;
 if not found then raise exception 'Customer not found' using errcode='P0002'; end if;
 v_new:=v_customer.loyalty_points+case when p_type='earn' then p_points else -p_points end;
 if v_new<0 then raise exception 'Insufficient loyalty points' using errcode='22023'; end if;
 update public.billing_customers set loyalty_points=v_new,updated_at=now() where id=p_customer_id and restaurant_id=p_restaurant_id;
 insert into public.billing_loyalty_transactions(restaurant_id,customer_id,points,transaction_type,reference,created_by)
 values(p_restaurant_id,p_customer_id,case when p_type='earn' then p_points else -p_points end,p_type,left(coalesce(p_reference,''),160),v_user);
 return v_new;
end $$;
revoke all on function public.adjust_billing_customer_loyalty(uuid,uuid,bigint,text,text) from public,anon;
grant execute on function public.adjust_billing_customer_loyalty(uuid,uuid,bigint,text,text) to authenticated;

commit;
notify pgrst

   or coalesce(v_item->>'price_paise','') !~ '^[0-9]{1,9} using errcode='22023'; end if;
 end loop;
 if p_table_id is not null and not exists(select 1 from public.dining_tables where id=p_table_id and restaurant_id=p_restaurant_id) then raise exception 'Table not found' using errcode='P0002'; end if;
 if p_customer_id is not null and not exists(select 1 from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active) then raise exception 'Customer not found' using errcode='P0002'; end if;
 insert into public.billing_saved_bills(id,restaurant_id,created_by,customer_id,bill_name,order_type,table_id,customer_name,customer_phone,notes,items,state,updated_at)
 values(v_id,p_restaurant_id,v_user,p_customer_id,left(coalesce(nullif(trim(p_bill_name),''),'Held bill'),120),p_order_type,p_table_id,left(coalesce(p_customer_name,''),120),left(coalesce(p_customer_phone,''),20),left(coalesce(p_notes,''),1000),p_items,p_state,now())
 on conflict(id) do update set customer_id=excluded.customer_id,bill_name=excluded.bill_name,order_type=excluded.order_type,table_id=excluded.table_id,customer_name=excluded.customer_name,customer_phone=excluded.customer_phone,notes=excluded.notes,items=excluded.items,state=excluded.state,updated_at=now()
 where billing_saved_bills.restaurant_id=p_restaurant_id and billing_saved_bills.created_by=v_user;
 if not found then raise exception 'Saved bill not found or not owned by this cashier' using errcode='42501'; end if;
 return v_id;
end $$;
revoke all on function public.save_billing_bill(uuid,uuid,text,text,uuid,uuid,text,text,text,jsonb,text) from public,anon;
grant execute on function public.save_billing_bill(uuid,uuid,text,text,uuid,uuid,text,text,text,jsonb,text) to authenticated;

create or replace function public.transfer_billing_order(p_restaurant_id uuid,p_order_id uuid,p_target_table_id uuid,p_target_cashier_id uuid default null)
returns void language plpgsql security definer set search_path='' as $$
declare v_order public.restaurant_orders%rowtype;
begin
 if auth.uid() is null then raise exception 'Authentication required' using errcode='28000'; end if;
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then raise exception 'Manager approval required to transfer bills' using errcode='42501'; end if;
 select * into v_order from public.restaurant_orders where id=p_order_id and restaurant_id=p_restaurant_id for update;
 if not found or v_order.status in ('completed','cancelled','voided') then raise exception 'Only open orders can be transferred' using errcode='55000'; end if;
 if p_target_table_id is not null and not exists(select 1 from public.dining_tables where id=p_target_table_id and restaurant_id=p_restaurant_id and status in ('available','occupied')) then raise exception 'Target table is unavailable' using errcode='55000'; end if;
 if p_target_cashier_id is not null and not exists(select 1 from public.restaurant_memberships where restaurant_id=p_restaurant_id and user_id=p_target_cashier_id and status='active' and role in ('owner','manager','cashier')) then raise exception 'Target cashier is not an active billing user' using errcode='22023'; end if;
 update public.restaurant_orders set table_id=p_target_table_id,cashier_user_id=coalesce(p_target_cashier_id,cashier_user_id),updated_at=now()
 where id=p_order_id and restaurant_id=p_restaurant_id;
 if p_target_table_id is not null then update public.dining_tables set status='occupied',updated_at=now() where id=p_target_table_id and restaurant_id=p_restaurant_id; end if;
end $$;
revoke all on function public.transfer_billing_order(uuid,uuid,uuid,uuid) from public,anon;
grant execute on function public.transfer_billing_order(uuid,uuid,uuid,uuid) to authenticated;

create or replace function public.set_billing_order_customer(p_restaurant_id uuid,p_order_id uuid,p_customer_id uuid,p_customer_name text,p_customer_phone text)
returns void language plpgsql security definer set search_path='' as $$
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if not exists(select 1 from public.restaurant_orders where id=p_order_id and restaurant_id=p_restaurant_id and status not in ('completed','cancelled','voided')) then raise exception 'Only open orders can be changed' using errcode='55000'; end if;
 if p_customer_id is not null and not exists(select 1 from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active) then raise exception 'Customer not found' using errcode='P0002'; end if;
 update public.restaurant_orders set customer_id=p_customer_id,customer_name=left(coalesce(p_customer_name,''),120),customer_phone=left(coalesce(p_customer_phone,''),20),updated_at=now()
 where id=p_order_id and restaurant_id=p_restaurant_id;
end $$;
revoke all on function public.set_billing_order_customer(uuid,uuid,uuid,text,text) from public,anon;
grant execute on function public.set_billing_order_customer(uuid,uuid,uuid,text,text) to authenticated;


create or replace function public.update_billing_order_item(
 p_restaurant_id uuid,p_order_item_id uuid,p_quantity integer,p_special_instructions text,p_cancel boolean default false
) returns void language plpgsql security definer set search_path='' as $$
declare v_order_id uuid; v_status text;
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 select order_id,status into v_order_id,v_status from public.restaurant_order_items
 where id=p_order_item_id and restaurant_id=p_restaurant_id for update;
 if not found then raise exception 'Order item not found' using errcode='P0002'; end if;
 if not exists(select 1 from public.restaurant_orders where id=v_order_id and restaurant_id=p_restaurant_id and status not in ('completed','cancelled','voided')) then raise exception 'Only open orders can be edited' using errcode='55000'; end if;
 if p_cancel then
  update public.restaurant_order_items set status='cancelled',updated_at=now() where id=p_order_item_id and restaurant_id=p_restaurant_id;
 elsif p_quantity between 1 and 999 then
  update public.restaurant_order_items set quantity=p_quantity,special_instructions=left(coalesce(p_special_instructions,''),500),updated_at=now()
   where id=p_order_item_id and restaurant_id=p_restaurant_id;
 else raise exception 'Quantity must be between 1 and 999' using errcode='22023';
 end if;
 update public.restaurant_orders set subtotal_paise=(select coalesce(sum(quantity*unit_price_paise),0)::integer from public.restaurant_order_items where restaurant_id=p_restaurant_id and order_id=v_order_id and status<>'cancelled'),updated_at=now()
 where id=v_order_id and restaurant_id=p_restaurant_id;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,v_order_id,'new','Main');
end $$;
revoke all on function public.update_billing_order_item(uuid,uuid,integer,text,boolean) from public,anon;
grant execute on function public.update_billing_order_item(uuid,uuid,integer,text,boolean) to authenticated;

create or replace function public.cancel_billing_order(p_restaurant_id uuid,p_order_id uuid,p_reason text)
returns void language plpgsql security definer set search_path='' as $$
declare v_table uuid;
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 select table_id into v_table from public.restaurant_orders where id=p_order_id and restaurant_id=p_restaurant_id and status not in ('completed','cancelled','voided') for update;
 if not found then raise exception 'Order cannot be cancelled' using errcode='55000'; end if;
 update public.restaurant_order_items set status='cancelled',updated_at=now() where restaurant_id=p_restaurant_id and order_id=p_order_id and status<>'cancelled';
 update public.kitchen_tickets set status='cancelled',updated_at=now() where restaurant_id=p_restaurant_id and order_id=p_order_id;
 update public.restaurant_orders set status='cancelled',notes=concat_ws(E'\\n',nullif(notes,''),'Cancellation: '||left(coalesce(p_reason,'No reason supplied'),300)),updated_at=now()
 where id=p_order_id and restaurant_id=p_restaurant_id;
 if v_table is not null and not exists(select 1 from public.restaurant_orders where restaurant_id=p_restaurant_id and table_id=v_table and id<>p_order_id and status not in ('completed','cancelled','voided')) then
  update public.dining_tables set status='available',updated_at=now() where id=v_table and restaurant_id=p_restaurant_id;
 end if;
end $$;
revoke all on function public.cancel_billing_order(uuid,uuid,text) from public,anon;
grant execute on function public.cancel_billing_order(uuid,uuid,text) to authenticated;

create or replace function public.merge_billing_orders(p_restaurant_id uuid,p_target_order_id uuid,p_source_order_id uuid)
returns void language plpgsql security definer set search_path='' as $$
declare v_target public.restaurant_orders%rowtype; v_source public.restaurant_orders%rowtype;
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then raise exception 'Manager approval required to merge bills' using errcode='42501'; end if;
 if p_target_order_id=p_source_order_id then raise exception 'Choose two different bills' using errcode='22023'; end if;
 select * into v_target from public.restaurant_orders where id=p_target_order_id and restaurant_id=p_restaurant_id for update;
 select * into v_source from public.restaurant_orders where id=p_source_order_id and restaurant_id=p_restaurant_id for update;
 if v_target.id is null or v_source.id is null or v_target.status in ('completed','cancelled','voided') or v_source.status in ('completed','cancelled','voided') then raise exception 'Only open bills can be merged' using errcode='55000'; end if;
 update public.restaurant_order_items set order_id=p_target_order_id,updated_at=now() where restaurant_id=p_restaurant_id and order_id=p_source_order_id;
 update public.kitchen_tickets set status='cancelled',updated_at=now() where restaurant_id=p_restaurant_id and order_id=p_source_order_id;
 update public.restaurant_orders set status='cancelled',notes=concat_ws(E'\\n',nullif(notes,''),'Merged into order '||v_target.order_number),updated_at=now()
 where id=p_source_order_id and restaurant_id=p_restaurant_id;
 update public.restaurant_orders set subtotal_paise=(select coalesce(sum(quantity*unit_price_paise),0)::integer from public.restaurant_order_items where restaurant_id=p_restaurant_id and order_id=p_target_order_id and status<>'cancelled'),updated_at=now()
 where id=p_target_order_id and restaurant_id=p_restaurant_id;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,p_target_order_id,'new','Main');
end $$;
revoke all on function public.merge_billing_orders(uuid,uuid,uuid) from public,anon;
grant execute on function public.merge_billing_orders(uuid,uuid,uuid) to authenticated;

create or replace function public.reopen_billing_order(p_restaurant_id uuid,p_order_id uuid)
returns void language plpgsql security definer set search_path='' as $$
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then raise exception 'Only an owner or manager may reopen a bill' using errcode='42501'; end if;
 perform 1 from public.restaurant_orders where id=p_order_id and restaurant_id=p_restaurant_id and status='completed' for update;
 if not found then raise exception 'Only completed bills can be reopened' using errcode='55000'; end if;
 if exists(select 1 from public.payment_transactions where restaurant_id=p_restaurant_id and order_id=p_order_id and status in ('paid','partially_refunded')) then
  raise exception 'This bill has recorded payments. Process a controlled refund or adjustment before reopening.' using errcode='55000';
 end if;
 update public.restaurant_orders set status='submitted',updated_at=now() where id=p_order_id and restaurant_id=p_restaurant_id;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,p_order_id,'new','Main');
end $$;
revoke all on function public.reopen_billing_order(uuid,uuid) from public,anon;
grant execute on function public.reopen_billing_order(uuid,uuid) to authenticated;

create or replace function public.split_billing_order(p_restaurant_id uuid,p_source_order_id uuid,p_item_quantities jsonb)
returns uuid language plpgsql security definer set search_path='' as $$
declare v_source public.restaurant_orders%rowtype; v_new uuid; v_line record; v_item public.restaurant_order_items%rowtype; v_quantity integer; v_sub bigint:=0;
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then raise exception 'Manager approval required to split bills' using errcode='42501'; end if;
 if jsonb_typeof(p_item_quantities)<>'array' or jsonb_array_length(p_item_quantities)=0 then raise exception 'Select items to move to the new bill' using errcode='22023'; end if;
 select * into v_source from public.restaurant_orders where id=p_source_order_id and restaurant_id=p_restaurant_id for update;
 if not found or v_source.status in ('completed','cancelled','voided') then raise exception 'Only open bills can be split' using errcode='55000'; end if;
 insert into public.restaurant_orders(restaurant_id,table_id,source,status,guest_count,customer_name,customer_id,customer_phone,notes,subtotal_paise,discount_paise,tax_paise,total_paise,tax_mode,tax_rate,created_by,assigned_to,order_type)
 values(v_source.restaurant_id,v_source.table_id,v_source.source,'submitted',v_source.guest_count,v_source.customer_name,v_source.customer_id,v_source.customer_phone,'Split from order '||v_source.order_number,0,0,0,0,'none',0,auth.uid(),v_source.assigned_to,v_source.order_type)
 returning id into v_new;
 for v_line in select value from jsonb_array_elements(p_item_quantities) loop
  if coalesce(v_line.value->>'item_id','') !~* '^[0-9a-f-]{36}
 or coalesce(v_line.value->>'quantity','') !~ '^[1-9][0-9]{0,2}$' then
 then raise exception 'Invalid split item' using errcode='22023'; end if;
  v_quantity:=(v_line.value->>'quantity')::integer;
  select * into v_item from public.restaurant_order_items where id=(v_line.value->>'item_id')::uuid and restaurant_id=p_restaurant_id and order_id=p_source_order_id and status<>'cancelled' for update;
  if not found or v_quantity>v_item.quantity then raise exception 'Split quantity exceeds the remaining item quantity' using errcode='22023'; end if;
  insert into public.restaurant_order_items(restaurant_id,order_id,menu_item_id,item_name,quantity,unit_price_paise,options,special_instructions,status)
  values(p_restaurant_id,v_new,v_item.menu_item_id,v_item.item_name,v_quantity,v_item.unit_price_paise,v_item.options,v_item.special_instructions,'pending');
  if v_quantity=v_item.quantity then update public.restaurant_order_items set status='cancelled',updated_at=now() where id=v_item.id and restaurant_id=p_restaurant_id;
  else update public.restaurant_order_items set quantity=quantity-v_quantity,updated_at=now() where id=v_item.id and restaurant_id=p_restaurant_id; end if;
 end loop;
 select coalesce(sum(quantity*unit_price_paise),0)::bigint into v_sub from public.restaurant_order_items where restaurant_id=p_restaurant_id and order_id=v_new and status<>'cancelled';
 if v_sub=0 then raise exception 'No billable items were split' using errcode='22023'; end if;
 update public.restaurant_orders set subtotal_paise=v_sub::integer,total_paise=v_sub::integer where id=v_new and restaurant_id=p_restaurant_id;
 update public.restaurant_orders set subtotal_paise=(select coalesce(sum(quantity*unit_price_paise),0)::integer from public.restaurant_order_items where restaurant_id=p_restaurant_id and order_id=p_source_order_id and status<>'cancelled'),updated_at=now()
 where id=p_source_order_id and restaurant_id=p_restaurant_id;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,v_new,'new','Main');
 return v_new;
end $$;
revoke all on function public.split_billing_order(uuid,uuid,jsonb) from public,anon;
grant execute on function public.split_billing_order(uuid,uuid,jsonb) to authenticated;


create table if not exists public.billing_order_idempotency (
 restaurant_id uuid not null references public.restaurants(id) on delete restrict,
 idempotency_key text not null check(char_length(idempotency_key) between 8 and 160),
 order_id uuid not null,
 operation text not null check(operation in ('create','add_items')),
 created_at timestamptz not null default now(),
 primary key(restaurant_id,idempotency_key),
 foreign key(restaurant_id,order_id) references public.restaurant_orders(restaurant_id,id) on delete restrict
);
alter table public.billing_order_idempotency enable row level security;
revoke all on public.billing_order_idempotency from public,anon,authenticated;

create unique index if not exists restaurant_orders_billing_reference_uidx
 on public.restaurant_orders(restaurant_id,billing_reference) where billing_reference is not null;

create or replace function public.create_billing_order(
 p_restaurant_id uuid,p_order_type text,p_table_id uuid,p_customer_id uuid,
 p_customer_name text,p_customer_phone text,p_notes text,p_items jsonb,p_idempotency_key text
) returns uuid language plpgsql security definer set search_path='' as $$
declare v_user uuid:=auth.uid();v_order uuid;v_item jsonb;v_menu public.menu_items%rowtype;v_qty integer;v_sub bigint:=0;v_source text;
begin
 if v_user is null then raise exception 'Authentication required' using errcode='28000'; end if;
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_order_type not in ('dine_in','delivery','takeaway','counter') then raise exception 'Invalid order type' using errcode='22023'; end if;
 if p_idempotency_key is null or char_length(p_idempotency_key) not between 8 and 160 then raise exception 'A valid order reference is required' using errcode='22023'; end if;
 select order_id into v_order from public.billing_order_idempotency where restaurant_id=p_restaurant_id and idempotency_key=p_idempotency_key;
 if v_order is not null then return v_order; end if;
 if p_order_type='dine_in' then
  if p_table_id is null or not exists(select 1 from public.dining_tables where id=p_table_id and restaurant_id=p_restaurant_id and status='available') then raise exception 'Select an available table for dine-in' using errcode='55000'; end if;
 elsif p_table_id is not null then raise exception 'Only dine-in orders can use a table' using errcode='22023'; end if;
 if p_customer_id is not null and not exists(select 1 from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active) then raise exception 'Customer not found' using errcode='P0002'; end if;
 if jsonb_typeof(p_items)<>'array' or jsonb_array_length(p_items) not between 1 and 100 then raise exception 'Add one or more valid items' using errcode='22023'; end if;
 for v_item in select value from jsonb_array_elements(p_items) loop
  if coalesce(v_item->>'menu_item_id','') !~* '^[0-9a-f-]{36}
 or coalesce(v_item->>'quantity','') !~ '^[1-9][0-9]{0,2}$' then
 then raise exception 'Invalid order item or quantity' using errcode='22023'; end if;
  v_qty:=(v_item->>'quantity')::integer;
  select * into v_menu from public.menu_items where id=(v_item->>'menu_item_id')::uuid and restaurant_id=p_restaurant_id and is_available=true;
  if not found then raise exception 'A selected menu item is unavailable' using errcode='55000'; end if;
  v_sub:=v_sub+v_menu.price_paise::bigint*v_qty;
  if v_sub>100000000 then raise exception 'Order total exceeds the allowed limit' using errcode='22003'; end if;
 end loop;
 v_source:=case p_order_type when 'delivery' then 'delivery' when 'takeaway' then 'takeaway' when 'counter' then 'counter' else 'billing' end;
 insert into public.restaurant_orders(restaurant_id,created_by,cashier_user_id,table_id,order_type,source,status,guest_count,customer_id,customer_name,customer_phone,notes,subtotal_paise,discount_paise,tax_paise,total_paise,tax_mode,tax_rate,billing_reference,submitted_at)
 values(p_restaurant_id,v_user,v_user,p_table_id,p_order_type,v_source,'submitted',1,p_customer_id,left(coalesce(p_customer_name,''),120),left(coalesce(p_customer_phone,''),20),left(coalesce(p_notes,''),1000),v_sub::integer,0,0,v_sub::integer,'none',0,p_idempotency_key,now())
 returning id into v_order;
 for v_item in select value from jsonb_array_elements(p_items) loop
  v_qty:=(v_item->>'quantity')::integer;
  select * into v_menu from public.menu_items where id=(v_item->>'menu_item_id')::uuid and restaurant_id=p_restaurant_id and is_available=true;
  insert into public.restaurant_order_items(restaurant_id,order_id,menu_item_id,item_name,quantity,unit_price_paise,options,special_instructions)
  values(p_restaurant_id,v_order,v_menu.id,v_menu.name,v_qty,v_menu.price_paise,'[]'::jsonb,left(coalesce(v_item->>'special_instructions',''),500));
 end loop;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,v_order,'new','Main');
 if p_table_id is not null then update public.dining_tables set status='occupied',updated_at=now() where id=p_table_id and restaurant_id=p_restaurant_id; end if;
 insert into public.billing_order_idempotency(restaurant_id,idempotency_key,order_id,operation) values(p_restaurant_id,p_idempotency_key,v_order,'create');
 return v_order;
exception when unique_violation then
 select order_id into v_order from public.billing_order_idempotency where restaurant_id=p_restaurant_id and idempotency_key=p_idempotency_key;
 if v_order is not null then return v_order; end if;
 raise;
end $$;
revoke all on function public.create_billing_order(uuid,text,uuid,uuid,text,text,text,jsonb,text) from public,anon;
grant execute on function public.create_billing_order(uuid,text,uuid,uuid,text,text,text,jsonb,text) to authenticated;

create or replace function public.add_items_to_billing_order(
 p_restaurant_id uuid,p_order_id uuid,p_items jsonb,p_idempotency_key text
) returns void language plpgsql security definer set search_path='' as $$
declare v_order public.restaurant_orders%rowtype;v_item jsonb;v_menu public.menu_items%rowtype;v_qty integer;
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_idempotency_key is null or char_length(p_idempotency_key) not between 8 and 160 then raise exception 'A valid update reference is required' using errcode='22023'; end if;
 select * into v_order from public.restaurant_orders where id=p_order_id and restaurant_id=p_restaurant_id for update;
 if not found or v_order.status in ('completed','cancelled','voided') then raise exception 'Only open bills can be edited' using errcode='55000'; end if;
 if exists(select 1 from public.billing_order_idempotency where restaurant_id=p_restaurant_id and idempotency_key=p_idempotency_key) then return; end if;
 if jsonb_typeof(p_items)<>'array' or jsonb_array_length(p_items) not between 1 and 100 then raise exception 'Add one or more items' using errcode='22023'; end if;
 for v_item in select value from jsonb_array_elements(p_items) loop
  if coalesce(v_item->>'menu_item_id','') !~* '^[0-9a-f-]{36}
 or coalesce(v_item->>'quantity','') !~ '^[1-9][0-9]{0,2}$' then
 then raise exception 'Invalid order item' using errcode='22023'; end if;
  v_qty:=(v_item->>'quantity')::integer;
  select * into v_menu from public.menu_items where id=(v_item->>'menu_item_id')::uuid and restaurant_id=p_restaurant_id and is_available=true;
  if not found then raise exception 'A selected menu item is unavailable' using errcode='55000'; end if;
  insert into public.restaurant_order_items(restaurant_id,order_id,menu_item_id,item_name,quantity,unit_price_paise,options,special_instructions)
  values(p_restaurant_id,p_order_id,v_menu.id,v_menu.name,v_qty,v_menu.price_paise,'[]'::jsonb,left(coalesce(v_item->>'special_instructions',''),500));
 end loop;
 update public.restaurant_orders set subtotal_paise=(select coalesce(sum(quantity*unit_price_paise),0)::integer from public.restaurant_order_items where restaurant_id=p_restaurant_id and order_id=p_order_id and status<>'cancelled'),updated_at=now()
 where id=p_order_id and restaurant_id=p_restaurant_id;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,p_order_id,'new','Main');
end $$;
revoke all on function public.add_items_to_billing_order(uuid,uuid,jsonb,text) from public,anon;
grant execute on function public.add_items_to_billing_order(uuid,uuid,jsonb,text) to authenticated;

create or replace function public.record_billing_customer_credit(
 p_restaurant_id uuid,p_customer_id uuid,p_amount_paise bigint,p_entry_type text,p_reference text,p_description text default ''
) returns jsonb language plpgsql security definer set search_path='' as $$
declare v_customer public.billing_customers%rowtype;v_outstanding bigint;v_user uuid:=auth.uid();v_entry uuid;
begin
 if v_user is null or not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_amount_paise is null or p_amount_paise<=0 or p_entry_type not in ('charge','payment','advance','refund','adjustment') then raise exception 'Invalid customer ledger entry' using errcode='22023'; end if;
 select * into v_customer from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active for update;
 if not found then raise exception 'Customer not found' using errcode='P0002'; end if;
 select coalesce(sum(amount_paise),0) into v_outstanding from public.billing_customer_ledger where restaurant_id=p_restaurant_id and customer_id=p_customer_id;
 if p_entry_type='charge' and v_outstanding+p_amount_paise>v_customer.credit_limit_paise then raise exception 'Customer credit limit would be exceeded' using errcode='22023'; end if;
 insert into public.billing_customer_ledger(restaurant_id,customer_id,entry_type,amount_paise,reference,description,created_by)
 values(p_restaurant_id,p_customer_id,p_entry_type,case when p_entry_type in ('charge') then p_amount_paise else -p_amount_paise end,left(coalesce(p_reference,''),160),left(coalesce(p_description,''),500),v_user) returning id into v_entry;
 select coalesce(sum(amount_paise),0) into v_outstanding from public.billing_customer_ledger where restaurant_id=p_restaurant_id and customer_id=p_customer_id;
 return jsonb_build_object('entry_id',v_entry,'outstanding_paise',v_outstanding,'credit_limit_paise',v_customer.credit_limit_paise,'available_credit_paise',greatest(0,v_customer.credit_limit_paise-v_outstanding));
end $$;
revoke all on function public.record_billing_customer_credit(uuid,uuid,bigint,text,text,text) from public,anon;
grant execute on function public.record_billing_customer_credit(uuid,uuid,bigint,text,text,text) to authenticated;

create or replace function public.adjust_billing_customer_wallet(
 p_restaurant_id uuid,p_customer_id uuid,p_amount_paise bigint,p_type text,p_reference text
) returns bigint language plpgsql security definer set search_path='' as $$
declare v_customer public.billing_customers%rowtype;v_new bigint;v_user uuid:=auth.uid();
begin
 if v_user is null or not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_amount_paise is null or p_amount_paise<=0 or p_type not in ('top_up','payment','refund','adjustment') then raise exception 'Invalid wallet transaction' using errcode='22023'; end if;
 select * into v_customer from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active for update;
 if not found then raise exception 'Customer not found' using errcode='P0002'; end if;
 v_new:=v_customer.wallet_balance_paise+case when p_type in ('top_up','refund') then p_amount_paise else -p_amount_paise end;
 if v_new<0 then raise exception 'Insufficient wallet balance' using errcode='22023'; end if;
 update public.billing_customers set wallet_balance_paise=v_new,updated_at=now() where id=p_customer_id and restaurant_id=p_restaurant_id;
 insert into public.billing_customer_wallet_transactions(restaurant_id,customer_id,amount_paise,transaction_type,reference,created_by)
 values(p_restaurant_id,p_customer_id,case when p_type in ('top_up','refund') then p_amount_paise else -p_amount_paise end,p_type,left(coalesce(p_reference,''),160),v_user);
 return v_new;
end $$;
revoke all on function public.adjust_billing_customer_wallet(uuid,uuid,bigint,text,text) from public,anon;
grant execute on function public.adjust_billing_customer_wallet(uuid,uuid,bigint,text,text) to authenticated;

create or replace function public.adjust_billing_customer_loyalty(
 p_restaurant_id uuid,p_customer_id uuid,p_points bigint,p_type text,p_reference text
) returns bigint language plpgsql security definer set search_path='' as $$
declare v_customer public.billing_customers%rowtype;v_new bigint;v_user uuid:=auth.uid();
begin
 if v_user is null or not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_points is null or p_points<=0 or p_type not in ('earn','redeem','adjustment','expire') then raise exception 'Invalid loyalty transaction' using errcode='22023'; end if;
 select * into v_customer from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active for update;
 if not found then raise exception 'Customer not found' using errcode='P0002'; end if;
 v_new:=v_customer.loyalty_points+case when p_type='earn' then p_points else -p_points end;
 if v_new<0 then raise exception 'Insufficient loyalty points' using errcode='22023'; end if;
 update public.billing_customers set loyalty_points=v_new,updated_at=now() where id=p_customer_id and restaurant_id=p_restaurant_id;
 insert into public.billing_loyalty_transactions(restaurant_id,customer_id,points,transaction_type,reference,created_by)
 values(p_restaurant_id,p_customer_id,case when p_type='earn' then p_points else -p_points end,p_type,left(coalesce(p_reference,''),160),v_user);
 return v_new;
end $$;
revoke all on function public.adjust_billing_customer_loyalty(uuid,uuid,bigint,text,text) from public,anon;
grant execute on function public.adjust_billing_customer_loyalty(uuid,uuid,bigint,text,text) to authenticated;

commit;
notify pgrst
 then raise exception 'Invalid saved bill line' using errcode='22023'; end if;
 end loop;
 if p_table_id is not null and not exists(select 1 from public.dining_tables where id=p_table_id and restaurant_id=p_restaurant_id) then raise exception 'Table not found' using errcode='P0002'; end if;
 if p_customer_id is not null and not exists(select 1 from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active) then raise exception 'Customer not found' using errcode='P0002'; end if;
 insert into public.billing_saved_bills(id,restaurant_id,created_by,customer_id,bill_name,order_type,table_id,customer_name,customer_phone,notes,items,state,updated_at)
 values(v_id,p_restaurant_id,v_user,p_customer_id,left(coalesce(nullif(trim(p_bill_name),''),'Held bill'),120),p_order_type,p_table_id,left(coalesce(p_customer_name,''),120),left(coalesce(p_customer_phone,''),20),left(coalesce(p_notes,''),1000),p_items,p_state,now())
 on conflict(id) do update set customer_id=excluded.customer_id,bill_name=excluded.bill_name,order_type=excluded.order_type,table_id=excluded.table_id,customer_name=excluded.customer_name,customer_phone=excluded.customer_phone,notes=excluded.notes,items=excluded.items,state=excluded.state,updated_at=now()
 where billing_saved_bills.restaurant_id=p_restaurant_id and billing_saved_bills.created_by=v_user;
 if not found then raise exception 'Saved bill not found or not owned by this cashier' using errcode='42501'; end if;
 return v_id;
end $$;
revoke all on function public.save_billing_bill(uuid,uuid,text,text,uuid,uuid,text,text,text,jsonb,text) from public,anon;
grant execute on function public.save_billing_bill(uuid,uuid,text,text,uuid,uuid,text,text,text,jsonb,text) to authenticated;

create or replace function public.transfer_billing_order(p_restaurant_id uuid,p_order_id uuid,p_target_table_id uuid,p_target_cashier_id uuid default null)
returns void language plpgsql security definer set search_path='' as $$
declare v_order public.restaurant_orders%rowtype;
begin
 if auth.uid() is null then raise exception 'Authentication required' using errcode='28000'; end if;
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then raise exception 'Manager approval required to transfer bills' using errcode='42501'; end if;
 select * into v_order from public.restaurant_orders where id=p_order_id and restaurant_id=p_restaurant_id for update;
 if not found or v_order.status in ('completed','cancelled','voided') then raise exception 'Only open orders can be transferred' using errcode='55000'; end if;
 if p_target_table_id is not null and not exists(select 1 from public.dining_tables where id=p_target_table_id and restaurant_id=p_restaurant_id and status in ('available','occupied')) then raise exception 'Target table is unavailable' using errcode='55000'; end if;
 if p_target_cashier_id is not null and not exists(select 1 from public.restaurant_memberships where restaurant_id=p_restaurant_id and user_id=p_target_cashier_id and status='active' and role in ('owner','manager','cashier')) then raise exception 'Target cashier is not an active billing user' using errcode='22023'; end if;
 update public.restaurant_orders set table_id=p_target_table_id,cashier_user_id=coalesce(p_target_cashier_id,cashier_user_id),updated_at=now()
 where id=p_order_id and restaurant_id=p_restaurant_id;
 if p_target_table_id is not null then update public.dining_tables set status='occupied',updated_at=now() where id=p_target_table_id and restaurant_id=p_restaurant_id; end if;
end $$;
revoke all on function public.transfer_billing_order(uuid,uuid,uuid,uuid) from public,anon;
grant execute on function public.transfer_billing_order(uuid,uuid,uuid,uuid) to authenticated;

create or replace function public.set_billing_order_customer(p_restaurant_id uuid,p_order_id uuid,p_customer_id uuid,p_customer_name text,p_customer_phone text)
returns void language plpgsql security definer set search_path='' as $$
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if not exists(select 1 from public.restaurant_orders where id=p_order_id and restaurant_id=p_restaurant_id and status not in ('completed','cancelled','voided')) then raise exception 'Only open orders can be changed' using errcode='55000'; end if;
 if p_customer_id is not null and not exists(select 1 from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active) then raise exception 'Customer not found' using errcode='P0002'; end if;
 update public.restaurant_orders set customer_id=p_customer_id,customer_name=left(coalesce(p_customer_name,''),120),customer_phone=left(coalesce(p_customer_phone,''),20),updated_at=now()
 where id=p_order_id and restaurant_id=p_restaurant_id;
end $$;
revoke all on function public.set_billing_order_customer(uuid,uuid,uuid,text,text) from public,anon;
grant execute on function public.set_billing_order_customer(uuid,uuid,uuid,text,text) to authenticated;


create or replace function public.update_billing_order_item(
 p_restaurant_id uuid,p_order_item_id uuid,p_quantity integer,p_special_instructions text,p_cancel boolean default false
) returns void language plpgsql security definer set search_path='' as $$
declare v_order_id uuid; v_status text;
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 select order_id,status into v_order_id,v_status from public.restaurant_order_items
 where id=p_order_item_id and restaurant_id=p_restaurant_id for update;
 if not found then raise exception 'Order item not found' using errcode='P0002'; end if;
 if not exists(select 1 from public.restaurant_orders where id=v_order_id and restaurant_id=p_restaurant_id and status not in ('completed','cancelled','voided')) then raise exception 'Only open orders can be edited' using errcode='55000'; end if;
 if p_cancel then
  update public.restaurant_order_items set status='cancelled',updated_at=now() where id=p_order_item_id and restaurant_id=p_restaurant_id;
 elsif p_quantity between 1 and 999 then
  update public.restaurant_order_items set quantity=p_quantity,special_instructions=left(coalesce(p_special_instructions,''),500),updated_at=now()
   where id=p_order_item_id and restaurant_id=p_restaurant_id;
 else raise exception 'Quantity must be between 1 and 999' using errcode='22023';
 end if;
 update public.restaurant_orders set subtotal_paise=(select coalesce(sum(quantity*unit_price_paise),0)::integer from public.restaurant_order_items where restaurant_id=p_restaurant_id and order_id=v_order_id and status<>'cancelled'),updated_at=now()
 where id=v_order_id and restaurant_id=p_restaurant_id;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,v_order_id,'new','Main');
end $$;
revoke all on function public.update_billing_order_item(uuid,uuid,integer,text,boolean) from public,anon;
grant execute on function public.update_billing_order_item(uuid,uuid,integer,text,boolean) to authenticated;

create or replace function public.cancel_billing_order(p_restaurant_id uuid,p_order_id uuid,p_reason text)
returns void language plpgsql security definer set search_path='' as $$
declare v_table uuid;
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 select table_id into v_table from public.restaurant_orders where id=p_order_id and restaurant_id=p_restaurant_id and status not in ('completed','cancelled','voided') for update;
 if not found then raise exception 'Order cannot be cancelled' using errcode='55000'; end if;
 update public.restaurant_order_items set status='cancelled',updated_at=now() where restaurant_id=p_restaurant_id and order_id=p_order_id and status<>'cancelled';
 update public.kitchen_tickets set status='cancelled',updated_at=now() where restaurant_id=p_restaurant_id and order_id=p_order_id;
 update public.restaurant_orders set status='cancelled',notes=concat_ws(E'\\n',nullif(notes,''),'Cancellation: '||left(coalesce(p_reason,'No reason supplied'),300)),updated_at=now()
 where id=p_order_id and restaurant_id=p_restaurant_id;
 if v_table is not null and not exists(select 1 from public.restaurant_orders where restaurant_id=p_restaurant_id and table_id=v_table and id<>p_order_id and status not in ('completed','cancelled','voided')) then
  update public.dining_tables set status='available',updated_at=now() where id=v_table and restaurant_id=p_restaurant_id;
 end if;
end $$;
revoke all on function public.cancel_billing_order(uuid,uuid,text) from public,anon;
grant execute on function public.cancel_billing_order(uuid,uuid,text) to authenticated;

create or replace function public.merge_billing_orders(p_restaurant_id uuid,p_target_order_id uuid,p_source_order_id uuid)
returns void language plpgsql security definer set search_path='' as $$
declare v_target public.restaurant_orders%rowtype; v_source public.restaurant_orders%rowtype;
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then raise exception 'Manager approval required to merge bills' using errcode='42501'; end if;
 if p_target_order_id=p_source_order_id then raise exception 'Choose two different bills' using errcode='22023'; end if;
 select * into v_target from public.restaurant_orders where id=p_target_order_id and restaurant_id=p_restaurant_id for update;
 select * into v_source from public.restaurant_orders where id=p_source_order_id and restaurant_id=p_restaurant_id for update;
 if v_target.id is null or v_source.id is null or v_target.status in ('completed','cancelled','voided') or v_source.status in ('completed','cancelled','voided') then raise exception 'Only open bills can be merged' using errcode='55000'; end if;
 update public.restaurant_order_items set order_id=p_target_order_id,updated_at=now() where restaurant_id=p_restaurant_id and order_id=p_source_order_id;
 update public.kitchen_tickets set status='cancelled',updated_at=now() where restaurant_id=p_restaurant_id and order_id=p_source_order_id;
 update public.restaurant_orders set status='cancelled',notes=concat_ws(E'\\n',nullif(notes,''),'Merged into order '||v_target.order_number),updated_at=now()
 where id=p_source_order_id and restaurant_id=p_restaurant_id;
 update public.restaurant_orders set subtotal_paise=(select coalesce(sum(quantity*unit_price_paise),0)::integer from public.restaurant_order_items where restaurant_id=p_restaurant_id and order_id=p_target_order_id and status<>'cancelled'),updated_at=now()
 where id=p_target_order_id and restaurant_id=p_restaurant_id;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,p_target_order_id,'new','Main');
end $$;
revoke all on function public.merge_billing_orders(uuid,uuid,uuid) from public,anon;
grant execute on function public.merge_billing_orders(uuid,uuid,uuid) to authenticated;

create or replace function public.reopen_billing_order(p_restaurant_id uuid,p_order_id uuid)
returns void language plpgsql security definer set search_path='' as $$
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then raise exception 'Only an owner or manager may reopen a bill' using errcode='42501'; end if;
 perform 1 from public.restaurant_orders where id=p_order_id and restaurant_id=p_restaurant_id and status='completed' for update;
 if not found then raise exception 'Only completed bills can be reopened' using errcode='55000'; end if;
 if exists(select 1 from public.payment_transactions where restaurant_id=p_restaurant_id and order_id=p_order_id and status in ('paid','partially_refunded')) then
  raise exception 'This bill has recorded payments. Process a controlled refund or adjustment before reopening.' using errcode='55000';
 end if;
 update public.restaurant_orders set status='submitted',updated_at=now() where id=p_order_id and restaurant_id=p_restaurant_id;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,p_order_id,'new','Main');
end $$;
revoke all on function public.reopen_billing_order(uuid,uuid) from public,anon;
grant execute on function public.reopen_billing_order(uuid,uuid) to authenticated;

create or replace function public.split_billing_order(p_restaurant_id uuid,p_source_order_id uuid,p_item_quantities jsonb)
returns uuid language plpgsql security definer set search_path='' as $$
declare v_source public.restaurant_orders%rowtype; v_new uuid; v_line record; v_item public.restaurant_order_items%rowtype; v_quantity integer; v_sub bigint:=0;
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then raise exception 'Manager approval required to split bills' using errcode='42501'; end if;
 if jsonb_typeof(p_item_quantities)<>'array' or jsonb_array_length(p_item_quantities)=0 then raise exception 'Select items to move to the new bill' using errcode='22023'; end if;
 select * into v_source from public.restaurant_orders where id=p_source_order_id and restaurant_id=p_restaurant_id for update;
 if not found or v_source.status in ('completed','cancelled','voided') then raise exception 'Only open bills can be split' using errcode='55000'; end if;
 insert into public.restaurant_orders(restaurant_id,table_id,source,status,guest_count,customer_name,customer_id,customer_phone,notes,subtotal_paise,discount_paise,tax_paise,total_paise,tax_mode,tax_rate,created_by,assigned_to,order_type)
 values(v_source.restaurant_id,v_source.table_id,v_source.source,'submitted',v_source.guest_count,v_source.customer_name,v_source.customer_id,v_source.customer_phone,'Split from order '||v_source.order_number,0,0,0,0,'none',0,auth.uid(),v_source.assigned_to,v_source.order_type)
 returning id into v_new;
 for v_line in select value from jsonb_array_elements(p_item_quantities) loop
  if coalesce(v_line.value->>'item_id','') !~* '^[0-9a-f-]{36}
 or coalesce(v_line.value->>'quantity','') !~ '^[1-9][0-9]{0,2}$' then
 then raise exception 'Invalid split item' using errcode='22023'; end if;
  v_quantity:=(v_line.value->>'quantity')::integer;
  select * into v_item from public.restaurant_order_items where id=(v_line.value->>'item_id')::uuid and restaurant_id=p_restaurant_id and order_id=p_source_order_id and status<>'cancelled' for update;
  if not found or v_quantity>v_item.quantity then raise exception 'Split quantity exceeds the remaining item quantity' using errcode='22023'; end if;
  insert into public.restaurant_order_items(restaurant_id,order_id,menu_item_id,item_name,quantity,unit_price_paise,options,special_instructions,status)
  values(p_restaurant_id,v_new,v_item.menu_item_id,v_item.item_name,v_quantity,v_item.unit_price_paise,v_item.options,v_item.special_instructions,'pending');
  if v_quantity=v_item.quantity then update public.restaurant_order_items set status='cancelled',updated_at=now() where id=v_item.id and restaurant_id=p_restaurant_id;
  else update public.restaurant_order_items set quantity=quantity-v_quantity,updated_at=now() where id=v_item.id and restaurant_id=p_restaurant_id; end if;
 end loop;
 select coalesce(sum(quantity*unit_price_paise),0)::bigint into v_sub from public.restaurant_order_items where restaurant_id=p_restaurant_id and order_id=v_new and status<>'cancelled';
 if v_sub=0 then raise exception 'No billable items were split' using errcode='22023'; end if;
 update public.restaurant_orders set subtotal_paise=v_sub::integer,total_paise=v_sub::integer where id=v_new and restaurant_id=p_restaurant_id;
 update public.restaurant_orders set subtotal_paise=(select coalesce(sum(quantity*unit_price_paise),0)::integer from public.restaurant_order_items where restaurant_id=p_restaurant_id and order_id=p_source_order_id and status<>'cancelled'),updated_at=now()
 where id=p_source_order_id and restaurant_id=p_restaurant_id;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,v_new,'new','Main');
 return v_new;
end $$;
revoke all on function public.split_billing_order(uuid,uuid,jsonb) from public,anon;
grant execute on function public.split_billing_order(uuid,uuid,jsonb) to authenticated;


create table if not exists public.billing_order_idempotency (
 restaurant_id uuid not null references public.restaurants(id) on delete restrict,
 idempotency_key text not null check(char_length(idempotency_key) between 8 and 160),
 order_id uuid not null,
 operation text not null check(operation in ('create','add_items')),
 created_at timestamptz not null default now(),
 primary key(restaurant_id,idempotency_key),
 foreign key(restaurant_id,order_id) references public.restaurant_orders(restaurant_id,id) on delete restrict
);
alter table public.billing_order_idempotency enable row level security;
revoke all on public.billing_order_idempotency from public,anon,authenticated;

create unique index if not exists restaurant_orders_billing_reference_uidx
 on public.restaurant_orders(restaurant_id,billing_reference) where billing_reference is not null;

create or replace function public.create_billing_order(
 p_restaurant_id uuid,p_order_type text,p_table_id uuid,p_customer_id uuid,
 p_customer_name text,p_customer_phone text,p_notes text,p_items jsonb,p_idempotency_key text
) returns uuid language plpgsql security definer set search_path='' as $$
declare v_user uuid:=auth.uid();v_order uuid;v_item jsonb;v_menu public.menu_items%rowtype;v_qty integer;v_sub bigint:=0;v_source text;
begin
 if v_user is null then raise exception 'Authentication required' using errcode='28000'; end if;
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_order_type not in ('dine_in','delivery','takeaway','counter') then raise exception 'Invalid order type' using errcode='22023'; end if;
 if p_idempotency_key is null or char_length(p_idempotency_key) not between 8 and 160 then raise exception 'A valid order reference is required' using errcode='22023'; end if;
 select order_id into v_order from public.billing_order_idempotency where restaurant_id=p_restaurant_id and idempotency_key=p_idempotency_key;
 if v_order is not null then return v_order; end if;
 if p_order_type='dine_in' then
  if p_table_id is null or not exists(select 1 from public.dining_tables where id=p_table_id and restaurant_id=p_restaurant_id and status='available') then raise exception 'Select an available table for dine-in' using errcode='55000'; end if;
 elsif p_table_id is not null then raise exception 'Only dine-in orders can use a table' using errcode='22023'; end if;
 if p_customer_id is not null and not exists(select 1 from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active) then raise exception 'Customer not found' using errcode='P0002'; end if;
 if jsonb_typeof(p_items)<>'array' or jsonb_array_length(p_items) not between 1 and 100 then raise exception 'Add one or more valid items' using errcode='22023'; end if;
 for v_item in select value from jsonb_array_elements(p_items) loop
  if coalesce(v_item->>'menu_item_id','') !~* '^[0-9a-f-]{36}
 or coalesce(v_item->>'quantity','') !~ '^[1-9][0-9]{0,2}$' then
 then raise exception 'Invalid order item or quantity' using errcode='22023'; end if;
  v_qty:=(v_item->>'quantity')::integer;
  select * into v_menu from public.menu_items where id=(v_item->>'menu_item_id')::uuid and restaurant_id=p_restaurant_id and is_available=true;
  if not found then raise exception 'A selected menu item is unavailable' using errcode='55000'; end if;
  v_sub:=v_sub+v_menu.price_paise::bigint*v_qty;
  if v_sub>100000000 then raise exception 'Order total exceeds the allowed limit' using errcode='22003'; end if;
 end loop;
 v_source:=case p_order_type when 'delivery' then 'delivery' when 'takeaway' then 'takeaway' when 'counter' then 'counter' else 'billing' end;
 insert into public.restaurant_orders(restaurant_id,created_by,cashier_user_id,table_id,order_type,source,status,guest_count,customer_id,customer_name,customer_phone,notes,subtotal_paise,discount_paise,tax_paise,total_paise,tax_mode,tax_rate,billing_reference,submitted_at)
 values(p_restaurant_id,v_user,v_user,p_table_id,p_order_type,v_source,'submitted',1,p_customer_id,left(coalesce(p_customer_name,''),120),left(coalesce(p_customer_phone,''),20),left(coalesce(p_notes,''),1000),v_sub::integer,0,0,v_sub::integer,'none',0,p_idempotency_key,now())
 returning id into v_order;
 for v_item in select value from jsonb_array_elements(p_items) loop
  v_qty:=(v_item->>'quantity')::integer;
  select * into v_menu from public.menu_items where id=(v_item->>'menu_item_id')::uuid and restaurant_id=p_restaurant_id and is_available=true;
  insert into public.restaurant_order_items(restaurant_id,order_id,menu_item_id,item_name,quantity,unit_price_paise,options,special_instructions)
  values(p_restaurant_id,v_order,v_menu.id,v_menu.name,v_qty,v_menu.price_paise,'[]'::jsonb,left(coalesce(v_item->>'special_instructions',''),500));
 end loop;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,v_order,'new','Main');
 if p_table_id is not null then update public.dining_tables set status='occupied',updated_at=now() where id=p_table_id and restaurant_id=p_restaurant_id; end if;
 insert into public.billing_order_idempotency(restaurant_id,idempotency_key,order_id,operation) values(p_restaurant_id,p_idempotency_key,v_order,'create');
 return v_order;
exception when unique_violation then
 select order_id into v_order from public.billing_order_idempotency where restaurant_id=p_restaurant_id and idempotency_key=p_idempotency_key;
 if v_order is not null then return v_order; end if;
 raise;
end $$;
revoke all on function public.create_billing_order(uuid,text,uuid,uuid,text,text,text,jsonb,text) from public,anon;
grant execute on function public.create_billing_order(uuid,text,uuid,uuid,text,text,text,jsonb,text) to authenticated;

create or replace function public.add_items_to_billing_order(
 p_restaurant_id uuid,p_order_id uuid,p_items jsonb,p_idempotency_key text
) returns void language plpgsql security definer set search_path='' as $$
declare v_order public.restaurant_orders%rowtype;v_item jsonb;v_menu public.menu_items%rowtype;v_qty integer;
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_idempotency_key is null or char_length(p_idempotency_key) not between 8 and 160 then raise exception 'A valid update reference is required' using errcode='22023'; end if;
 select * into v_order from public.restaurant_orders where id=p_order_id and restaurant_id=p_restaurant_id for update;
 if not found or v_order.status in ('completed','cancelled','voided') then raise exception 'Only open bills can be edited' using errcode='55000'; end if;
 if exists(select 1 from public.billing_order_idempotency where restaurant_id=p_restaurant_id and idempotency_key=p_idempotency_key) then return; end if;
 if jsonb_typeof(p_items)<>'array' or jsonb_array_length(p_items) not between 1 and 100 then raise exception 'Add one or more items' using errcode='22023'; end if;
 for v_item in select value from jsonb_array_elements(p_items) loop
  if coalesce(v_item->>'menu_item_id','') !~* '^[0-9a-f-]{36}
 or coalesce(v_item->>'quantity','') !~ '^[1-9][0-9]{0,2}$' then
 then raise exception 'Invalid order item' using errcode='22023'; end if;
  v_qty:=(v_item->>'quantity')::integer;
  select * into v_menu from public.menu_items where id=(v_item->>'menu_item_id')::uuid and restaurant_id=p_restaurant_id and is_available=true;
  if not found then raise exception 'A selected menu item is unavailable' using errcode='55000'; end if;
  insert into public.restaurant_order_items(restaurant_id,order_id,menu_item_id,item_name,quantity,unit_price_paise,options,special_instructions)
  values(p_restaurant_id,p_order_id,v_menu.id,v_menu.name,v_qty,v_menu.price_paise,'[]'::jsonb,left(coalesce(v_item->>'special_instructions',''),500));
 end loop;
 update public.restaurant_orders set subtotal_paise=(select coalesce(sum(quantity*unit_price_paise),0)::integer from public.restaurant_order_items where restaurant_id=p_restaurant_id and order_id=p_order_id and status<>'cancelled'),updated_at=now()
 where id=p_order_id and restaurant_id=p_restaurant_id;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,p_order_id,'new','Main');
end $$;
revoke all on function public.add_items_to_billing_order(uuid,uuid,jsonb,text) from public,anon;
grant execute on function public.add_items_to_billing_order(uuid,uuid,jsonb,text) to authenticated;

create or replace function public.record_billing_customer_credit(
 p_restaurant_id uuid,p_customer_id uuid,p_amount_paise bigint,p_entry_type text,p_reference text,p_description text default ''
) returns jsonb language plpgsql security definer set search_path='' as $$
declare v_customer public.billing_customers%rowtype;v_outstanding bigint;v_user uuid:=auth.uid();v_entry uuid;
begin
 if v_user is null or not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_amount_paise is null or p_amount_paise<=0 or p_entry_type not in ('charge','payment','advance','refund','adjustment') then raise exception 'Invalid customer ledger entry' using errcode='22023'; end if;
 select * into v_customer from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active for update;
 if not found then raise exception 'Customer not found' using errcode='P0002'; end if;
 select coalesce(sum(amount_paise),0) into v_outstanding from public.billing_customer_ledger where restaurant_id=p_restaurant_id and customer_id=p_customer_id;
 if p_entry_type='charge' and v_outstanding+p_amount_paise>v_customer.credit_limit_paise then raise exception 'Customer credit limit would be exceeded' using errcode='22023'; end if;
 insert into public.billing_customer_ledger(restaurant_id,customer_id,entry_type,amount_paise,reference,description,created_by)
 values(p_restaurant_id,p_customer_id,p_entry_type,case when p_entry_type in ('charge') then p_amount_paise else -p_amount_paise end,left(coalesce(p_reference,''),160),left(coalesce(p_description,''),500),v_user) returning id into v_entry;
 select coalesce(sum(amount_paise),0) into v_outstanding from public.billing_customer_ledger where restaurant_id=p_restaurant_id and customer_id=p_customer_id;
 return jsonb_build_object('entry_id',v_entry,'outstanding_paise',v_outstanding,'credit_limit_paise',v_customer.credit_limit_paise,'available_credit_paise',greatest(0,v_customer.credit_limit_paise-v_outstanding));
end $$;
revoke all on function public.record_billing_customer_credit(uuid,uuid,bigint,text,text,text) from public,anon;
grant execute on function public.record_billing_customer_credit(uuid,uuid,bigint,text,text,text) to authenticated;

create or replace function public.adjust_billing_customer_wallet(
 p_restaurant_id uuid,p_customer_id uuid,p_amount_paise bigint,p_type text,p_reference text
) returns bigint language plpgsql security definer set search_path='' as $$
declare v_customer public.billing_customers%rowtype;v_new bigint;v_user uuid:=auth.uid();
begin
 if v_user is null or not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_amount_paise is null or p_amount_paise<=0 or p_type not in ('top_up','payment','refund','adjustment') then raise exception 'Invalid wallet transaction' using errcode='22023'; end if;
 select * into v_customer from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active for update;
 if not found then raise exception 'Customer not found' using errcode='P0002'; end if;
 v_new:=v_customer.wallet_balance_paise+case when p_type in ('top_up','refund') then p_amount_paise else -p_amount_paise end;
 if v_new<0 then raise exception 'Insufficient wallet balance' using errcode='22023'; end if;
 update public.billing_customers set wallet_balance_paise=v_new,updated_at=now() where id=p_customer_id and restaurant_id=p_restaurant_id;
 insert into public.billing_customer_wallet_transactions(restaurant_id,customer_id,amount_paise,transaction_type,reference,created_by)
 values(p_restaurant_id,p_customer_id,case when p_type in ('top_up','refund') then p_amount_paise else -p_amount_paise end,p_type,left(coalesce(p_reference,''),160),v_user);
 return v_new;
end $$;
revoke all on function public.adjust_billing_customer_wallet(uuid,uuid,bigint,text,text) from public,anon;
grant execute on function public.adjust_billing_customer_wallet(uuid,uuid,bigint,text,text) to authenticated;

create or replace function public.adjust_billing_customer_loyalty(
 p_restaurant_id uuid,p_customer_id uuid,p_points bigint,p_type text,p_reference text
) returns bigint language plpgsql security definer set search_path='' as $$
declare v_customer public.billing_customers%rowtype;v_new bigint;v_user uuid:=auth.uid();
begin
 if v_user is null or not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_points is null or p_points<=0 or p_type not in ('earn','redeem','adjustment','expire') then raise exception 'Invalid loyalty transaction' using errcode='22023'; end if;
 select * into v_customer from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active for update;
 if not found then raise exception 'Customer not found' using errcode='P0002'; end if;
 v_new:=v_customer.loyalty_points+case when p_type='earn' then p_points else -p_points end;
 if v_new<0 then raise exception 'Insufficient loyalty points' using errcode='22023'; end if;
 update public.billing_customers set loyalty_points=v_new,updated_at=now() where id=p_customer_id and restaurant_id=p_restaurant_id;
 insert into public.billing_loyalty_transactions(restaurant_id,customer_id,points,transaction_type,reference,created_by)
 values(p_restaurant_id,p_customer_id,case when p_type='earn' then p_points else -p_points end,p_type,left(coalesce(p_reference,''),160),v_user);
 return v_new;
end $$;
revoke all on function public.adjust_billing_customer_loyalty(uuid,uuid,bigint,text,text) from public,anon;
grant execute on function public.adjust_billing_customer_loyalty(uuid,uuid,bigint,text,text) to authenticated;

commit;
notify pgrst

  or coalesce(v_item->>'quantity','') !~ '^[1-9][0-9]{0,2} using errcode='22023'; end if;
  v_qty:=(v_item->>'quantity')::integer;
  select * into v_menu from public.menu_items where id=(v_item->>'menu_item_id')::uuid and restaurant_id=p_restaurant_id and is_available=true;
  if not found then raise exception 'A selected menu item is unavailable' using errcode='55000'; end if;
  v_sub:=v_sub+v_menu.price_paise::bigint*v_qty;
  if v_sub>100000000 then raise exception 'Order total exceeds the allowed limit' using errcode='22003'; end if;
 end loop;
 v_source:=case p_order_type when 'delivery' then 'delivery' when 'takeaway' then 'takeaway' when 'counter' then 'counter' else 'billing' end;
 insert into public.restaurant_orders(restaurant_id,created_by,cashier_user_id,table_id,order_type,source,status,guest_count,customer_id,customer_name,customer_phone,notes,subtotal_paise,discount_paise,tax_paise,total_paise,tax_mode,tax_rate,billing_reference,submitted_at)
 values(p_restaurant_id,v_user,v_user,p_table_id,p_order_type,v_source,'submitted',1,p_customer_id,left(coalesce(p_customer_name,''),120),left(coalesce(p_customer_phone,''),20),left(coalesce(p_notes,''),1000),v_sub::integer,0,0,v_sub::integer,'none',0,p_idempotency_key,now())
 returning id into v_order;
 for v_item in select value from jsonb_array_elements(p_items) loop
  v_qty:=(v_item->>'quantity')::integer;
  select * into v_menu from public.menu_items where id=(v_item->>'menu_item_id')::uuid and restaurant_id=p_restaurant_id and is_available=true;
  insert into public.restaurant_order_items(restaurant_id,order_id,menu_item_id,item_name,quantity,unit_price_paise,options,special_instructions)
  values(p_restaurant_id,v_order,v_menu.id,v_menu.name,v_qty,v_menu.price_paise,'[]'::jsonb,left(coalesce(v_item->>'special_instructions',''),500));
 end loop;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,v_order,'new','Main');
 if p_table_id is not null then update public.dining_tables set status='occupied',updated_at=now() where id=p_table_id and restaurant_id=p_restaurant_id; end if;
 insert into public.billing_order_idempotency(restaurant_id,idempotency_key,order_id,operation) values(p_restaurant_id,p_idempotency_key,v_order,'create');
 return v_order;
exception when unique_violation then
 select order_id into v_order from public.billing_order_idempotency where restaurant_id=p_restaurant_id and idempotency_key=p_idempotency_key;
 if v_order is not null then return v_order; end if;
 raise;
end $$;
revoke all on function public.create_billing_order(uuid,text,uuid,uuid,text,text,text,jsonb,text) from public,anon;
grant execute on function public.create_billing_order(uuid,text,uuid,uuid,text,text,text,jsonb,text) to authenticated;

create or replace function public.add_items_to_billing_order(
 p_restaurant_id uuid,p_order_id uuid,p_items jsonb,p_idempotency_key text
) returns void language plpgsql security definer set search_path='' as $$
declare v_order public.restaurant_orders%rowtype;v_item jsonb;v_menu public.menu_items%rowtype;v_qty integer;
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_idempotency_key is null or char_length(p_idempotency_key) not between 8 and 160 then raise exception 'A valid update reference is required' using errcode='22023'; end if;
 select * into v_order from public.restaurant_orders where id=p_order_id and restaurant_id=p_restaurant_id for update;
 if not found or v_order.status in ('completed','cancelled','voided') then raise exception 'Only open bills can be edited' using errcode='55000'; end if;
 if exists(select 1 from public.billing_order_idempotency where restaurant_id=p_restaurant_id and idempotency_key=p_idempotency_key) then return; end if;
 if jsonb_typeof(p_items)<>'array' or jsonb_array_length(p_items) not between 1 and 100 then raise exception 'Add one or more items' using errcode='22023'; end if;
 for v_item in select value from jsonb_array_elements(p_items) loop
  if coalesce(v_item->>'menu_item_id','') !~* '^[0-9a-f-]{36}
 or coalesce(v_item->>'quantity','') !~ '^[1-9][0-9]{0,2}$' then
 then raise exception 'Invalid order item' using errcode='22023'; end if;
  v_qty:=(v_item->>'quantity')::integer;
  select * into v_menu from public.menu_items where id=(v_item->>'menu_item_id')::uuid and restaurant_id=p_restaurant_id and is_available=true;
  if not found then raise exception 'A selected menu item is unavailable' using errcode='55000'; end if;
  insert into public.restaurant_order_items(restaurant_id,order_id,menu_item_id,item_name,quantity,unit_price_paise,options,special_instructions)
  values(p_restaurant_id,p_order_id,v_menu.id,v_menu.name,v_qty,v_menu.price_paise,'[]'::jsonb,left(coalesce(v_item->>'special_instructions',''),500));
 end loop;
 update public.restaurant_orders set subtotal_paise=(select coalesce(sum(quantity*unit_price_paise),0)::integer from public.restaurant_order_items where restaurant_id=p_restaurant_id and order_id=p_order_id and status<>'cancelled'),updated_at=now()
 where id=p_order_id and restaurant_id=p_restaurant_id;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,p_order_id,'new','Main');
end $$;
revoke all on function public.add_items_to_billing_order(uuid,uuid,jsonb,text) from public,anon;
grant execute on function public.add_items_to_billing_order(uuid,uuid,jsonb,text) to authenticated;

create or replace function public.record_billing_customer_credit(
 p_restaurant_id uuid,p_customer_id uuid,p_amount_paise bigint,p_entry_type text,p_reference text,p_description text default ''
) returns jsonb language plpgsql security definer set search_path='' as $$
declare v_customer public.billing_customers%rowtype;v_outstanding bigint;v_user uuid:=auth.uid();v_entry uuid;
begin
 if v_user is null or not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_amount_paise is null or p_amount_paise<=0 or p_entry_type not in ('charge','payment','advance','refund','adjustment') then raise exception 'Invalid customer ledger entry' using errcode='22023'; end if;
 select * into v_customer from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active for update;
 if not found then raise exception 'Customer not found' using errcode='P0002'; end if;
 select coalesce(sum(amount_paise),0) into v_outstanding from public.billing_customer_ledger where restaurant_id=p_restaurant_id and customer_id=p_customer_id;
 if p_entry_type='charge' and v_outstanding+p_amount_paise>v_customer.credit_limit_paise then raise exception 'Customer credit limit would be exceeded' using errcode='22023'; end if;
 insert into public.billing_customer_ledger(restaurant_id,customer_id,entry_type,amount_paise,reference,description,created_by)
 values(p_restaurant_id,p_customer_id,p_entry_type,case when p_entry_type in ('charge') then p_amount_paise else -p_amount_paise end,left(coalesce(p_reference,''),160),left(coalesce(p_description,''),500),v_user) returning id into v_entry;
 select coalesce(sum(amount_paise),0) into v_outstanding from public.billing_customer_ledger where restaurant_id=p_restaurant_id and customer_id=p_customer_id;
 return jsonb_build_object('entry_id',v_entry,'outstanding_paise',v_outstanding,'credit_limit_paise',v_customer.credit_limit_paise,'available_credit_paise',greatest(0,v_customer.credit_limit_paise-v_outstanding));
end $$;
revoke all on function public.record_billing_customer_credit(uuid,uuid,bigint,text,text,text) from public,anon;
grant execute on function public.record_billing_customer_credit(uuid,uuid,bigint,text,text,text) to authenticated;

create or replace function public.adjust_billing_customer_wallet(
 p_restaurant_id uuid,p_customer_id uuid,p_amount_paise bigint,p_type text,p_reference text
) returns bigint language plpgsql security definer set search_path='' as $$
declare v_customer public.billing_customers%rowtype;v_new bigint;v_user uuid:=auth.uid();
begin
 if v_user is null or not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_amount_paise is null or p_amount_paise<=0 or p_type not in ('top_up','payment','refund','adjustment') then raise exception 'Invalid wallet transaction' using errcode='22023'; end if;
 select * into v_customer from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active for update;
 if not found then raise exception 'Customer not found' using errcode='P0002'; end if;
 v_new:=v_customer.wallet_balance_paise+case when p_type in ('top_up','refund') then p_amount_paise else -p_amount_paise end;
 if v_new<0 then raise exception 'Insufficient wallet balance' using errcode='22023'; end if;
 update public.billing_customers set wallet_balance_paise=v_new,updated_at=now() where id=p_customer_id and restaurant_id=p_restaurant_id;
 insert into public.billing_customer_wallet_transactions(restaurant_id,customer_id,amount_paise,transaction_type,reference,created_by)
 values(p_restaurant_id,p_customer_id,case when p_type in ('top_up','refund') then p_amount_paise else -p_amount_paise end,p_type,left(coalesce(p_reference,''),160),v_user);
 return v_new;
end $$;
revoke all on function public.adjust_billing_customer_wallet(uuid,uuid,bigint,text,text) from public,anon;
grant execute on function public.adjust_billing_customer_wallet(uuid,uuid,bigint,text,text) to authenticated;

create or replace function public.adjust_billing_customer_loyalty(
 p_restaurant_id uuid,p_customer_id uuid,p_points bigint,p_type text,p_reference text
) returns bigint language plpgsql security definer set search_path='' as $$
declare v_customer public.billing_customers%rowtype;v_new bigint;v_user uuid:=auth.uid();
begin
 if v_user is null or not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_points is null or p_points<=0 or p_type not in ('earn','redeem','adjustment','expire') then raise exception 'Invalid loyalty transaction' using errcode='22023'; end if;
 select * into v_customer from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active for update;
 if not found then raise exception 'Customer not found' using errcode='P0002'; end if;
 v_new:=v_customer.loyalty_points+case when p_type='earn' then p_points else -p_points end;
 if v_new<0 then raise exception 'Insufficient loyalty points' using errcode='22023'; end if;
 update public.billing_customers set loyalty_points=v_new,updated_at=now() where id=p_customer_id and restaurant_id=p_restaurant_id;
 insert into public.billing_loyalty_transactions(restaurant_id,customer_id,points,transaction_type,reference,created_by)
 values(p_restaurant_id,p_customer_id,case when p_type='earn' then p_points else -p_points end,p_type,left(coalesce(p_reference,''),160),v_user);
 return v_new;
end $$;
revoke all on function public.adjust_billing_customer_loyalty(uuid,uuid,bigint,text,text) from public,anon;
grant execute on function public.adjust_billing_customer_loyalty(uuid,uuid,bigint,text,text) to authenticated;

commit;
notify pgrst

   or coalesce(v_item->>'price_paise','') !~ '^[0-9]{1,9} using errcode='22023'; end if;
 end loop;
 if p_table_id is not null and not exists(select 1 from public.dining_tables where id=p_table_id and restaurant_id=p_restaurant_id) then raise exception 'Table not found' using errcode='P0002'; end if;
 if p_customer_id is not null and not exists(select 1 from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active) then raise exception 'Customer not found' using errcode='P0002'; end if;
 insert into public.billing_saved_bills(id,restaurant_id,created_by,customer_id,bill_name,order_type,table_id,customer_name,customer_phone,notes,items,state,updated_at)
 values(v_id,p_restaurant_id,v_user,p_customer_id,left(coalesce(nullif(trim(p_bill_name),''),'Held bill'),120),p_order_type,p_table_id,left(coalesce(p_customer_name,''),120),left(coalesce(p_customer_phone,''),20),left(coalesce(p_notes,''),1000),p_items,p_state,now())
 on conflict(id) do update set customer_id=excluded.customer_id,bill_name=excluded.bill_name,order_type=excluded.order_type,table_id=excluded.table_id,customer_name=excluded.customer_name,customer_phone=excluded.customer_phone,notes=excluded.notes,items=excluded.items,state=excluded.state,updated_at=now()
 where billing_saved_bills.restaurant_id=p_restaurant_id and billing_saved_bills.created_by=v_user;
 if not found then raise exception 'Saved bill not found or not owned by this cashier' using errcode='42501'; end if;
 return v_id;
end $$;
revoke all on function public.save_billing_bill(uuid,uuid,text,text,uuid,uuid,text,text,text,jsonb,text) from public,anon;
grant execute on function public.save_billing_bill(uuid,uuid,text,text,uuid,uuid,text,text,text,jsonb,text) to authenticated;

create or replace function public.transfer_billing_order(p_restaurant_id uuid,p_order_id uuid,p_target_table_id uuid,p_target_cashier_id uuid default null)
returns void language plpgsql security definer set search_path='' as $$
declare v_order public.restaurant_orders%rowtype;
begin
 if auth.uid() is null then raise exception 'Authentication required' using errcode='28000'; end if;
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then raise exception 'Manager approval required to transfer bills' using errcode='42501'; end if;
 select * into v_order from public.restaurant_orders where id=p_order_id and restaurant_id=p_restaurant_id for update;
 if not found or v_order.status in ('completed','cancelled','voided') then raise exception 'Only open orders can be transferred' using errcode='55000'; end if;
 if p_target_table_id is not null and not exists(select 1 from public.dining_tables where id=p_target_table_id and restaurant_id=p_restaurant_id and status in ('available','occupied')) then raise exception 'Target table is unavailable' using errcode='55000'; end if;
 if p_target_cashier_id is not null and not exists(select 1 from public.restaurant_memberships where restaurant_id=p_restaurant_id and user_id=p_target_cashier_id and status='active' and role in ('owner','manager','cashier')) then raise exception 'Target cashier is not an active billing user' using errcode='22023'; end if;
 update public.restaurant_orders set table_id=p_target_table_id,cashier_user_id=coalesce(p_target_cashier_id,cashier_user_id),updated_at=now()
 where id=p_order_id and restaurant_id=p_restaurant_id;
 if p_target_table_id is not null then update public.dining_tables set status='occupied',updated_at=now() where id=p_target_table_id and restaurant_id=p_restaurant_id; end if;
end $$;
revoke all on function public.transfer_billing_order(uuid,uuid,uuid,uuid) from public,anon;
grant execute on function public.transfer_billing_order(uuid,uuid,uuid,uuid) to authenticated;

create or replace function public.set_billing_order_customer(p_restaurant_id uuid,p_order_id uuid,p_customer_id uuid,p_customer_name text,p_customer_phone text)
returns void language plpgsql security definer set search_path='' as $$
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if not exists(select 1 from public.restaurant_orders where id=p_order_id and restaurant_id=p_restaurant_id and status not in ('completed','cancelled','voided')) then raise exception 'Only open orders can be changed' using errcode='55000'; end if;
 if p_customer_id is not null and not exists(select 1 from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active) then raise exception 'Customer not found' using errcode='P0002'; end if;
 update public.restaurant_orders set customer_id=p_customer_id,customer_name=left(coalesce(p_customer_name,''),120),customer_phone=left(coalesce(p_customer_phone,''),20),updated_at=now()
 where id=p_order_id and restaurant_id=p_restaurant_id;
end $$;
revoke all on function public.set_billing_order_customer(uuid,uuid,uuid,text,text) from public,anon;
grant execute on function public.set_billing_order_customer(uuid,uuid,uuid,text,text) to authenticated;


create or replace function public.update_billing_order_item(
 p_restaurant_id uuid,p_order_item_id uuid,p_quantity integer,p_special_instructions text,p_cancel boolean default false
) returns void language plpgsql security definer set search_path='' as $$
declare v_order_id uuid; v_status text;
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 select order_id,status into v_order_id,v_status from public.restaurant_order_items
 where id=p_order_item_id and restaurant_id=p_restaurant_id for update;
 if not found then raise exception 'Order item not found' using errcode='P0002'; end if;
 if not exists(select 1 from public.restaurant_orders where id=v_order_id and restaurant_id=p_restaurant_id and status not in ('completed','cancelled','voided')) then raise exception 'Only open orders can be edited' using errcode='55000'; end if;
 if p_cancel then
  update public.restaurant_order_items set status='cancelled',updated_at=now() where id=p_order_item_id and restaurant_id=p_restaurant_id;
 elsif p_quantity between 1 and 999 then
  update public.restaurant_order_items set quantity=p_quantity,special_instructions=left(coalesce(p_special_instructions,''),500),updated_at=now()
   where id=p_order_item_id and restaurant_id=p_restaurant_id;
 else raise exception 'Quantity must be between 1 and 999' using errcode='22023';
 end if;
 update public.restaurant_orders set subtotal_paise=(select coalesce(sum(quantity*unit_price_paise),0)::integer from public.restaurant_order_items where restaurant_id=p_restaurant_id and order_id=v_order_id and status<>'cancelled'),updated_at=now()
 where id=v_order_id and restaurant_id=p_restaurant_id;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,v_order_id,'new','Main');
end $$;
revoke all on function public.update_billing_order_item(uuid,uuid,integer,text,boolean) from public,anon;
grant execute on function public.update_billing_order_item(uuid,uuid,integer,text,boolean) to authenticated;

create or replace function public.cancel_billing_order(p_restaurant_id uuid,p_order_id uuid,p_reason text)
returns void language plpgsql security definer set search_path='' as $$
declare v_table uuid;
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 select table_id into v_table from public.restaurant_orders where id=p_order_id and restaurant_id=p_restaurant_id and status not in ('completed','cancelled','voided') for update;
 if not found then raise exception 'Order cannot be cancelled' using errcode='55000'; end if;
 update public.restaurant_order_items set status='cancelled',updated_at=now() where restaurant_id=p_restaurant_id and order_id=p_order_id and status<>'cancelled';
 update public.kitchen_tickets set status='cancelled',updated_at=now() where restaurant_id=p_restaurant_id and order_id=p_order_id;
 update public.restaurant_orders set status='cancelled',notes=concat_ws(E'\\n',nullif(notes,''),'Cancellation: '||left(coalesce(p_reason,'No reason supplied'),300)),updated_at=now()
 where id=p_order_id and restaurant_id=p_restaurant_id;
 if v_table is not null and not exists(select 1 from public.restaurant_orders where restaurant_id=p_restaurant_id and table_id=v_table and id<>p_order_id and status not in ('completed','cancelled','voided')) then
  update public.dining_tables set status='available',updated_at=now() where id=v_table and restaurant_id=p_restaurant_id;
 end if;
end $$;
revoke all on function public.cancel_billing_order(uuid,uuid,text) from public,anon;
grant execute on function public.cancel_billing_order(uuid,uuid,text) to authenticated;

create or replace function public.merge_billing_orders(p_restaurant_id uuid,p_target_order_id uuid,p_source_order_id uuid)
returns void language plpgsql security definer set search_path='' as $$
declare v_target public.restaurant_orders%rowtype; v_source public.restaurant_orders%rowtype;
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then raise exception 'Manager approval required to merge bills' using errcode='42501'; end if;
 if p_target_order_id=p_source_order_id then raise exception 'Choose two different bills' using errcode='22023'; end if;
 select * into v_target from public.restaurant_orders where id=p_target_order_id and restaurant_id=p_restaurant_id for update;
 select * into v_source from public.restaurant_orders where id=p_source_order_id and restaurant_id=p_restaurant_id for update;
 if v_target.id is null or v_source.id is null or v_target.status in ('completed','cancelled','voided') or v_source.status in ('completed','cancelled','voided') then raise exception 'Only open bills can be merged' using errcode='55000'; end if;
 update public.restaurant_order_items set order_id=p_target_order_id,updated_at=now() where restaurant_id=p_restaurant_id and order_id=p_source_order_id;
 update public.kitchen_tickets set status='cancelled',updated_at=now() where restaurant_id=p_restaurant_id and order_id=p_source_order_id;
 update public.restaurant_orders set status='cancelled',notes=concat_ws(E'\\n',nullif(notes,''),'Merged into order '||v_target.order_number),updated_at=now()
 where id=p_source_order_id and restaurant_id=p_restaurant_id;
 update public.restaurant_orders set subtotal_paise=(select coalesce(sum(quantity*unit_price_paise),0)::integer from public.restaurant_order_items where restaurant_id=p_restaurant_id and order_id=p_target_order_id and status<>'cancelled'),updated_at=now()
 where id=p_target_order_id and restaurant_id=p_restaurant_id;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,p_target_order_id,'new','Main');
end $$;
revoke all on function public.merge_billing_orders(uuid,uuid,uuid) from public,anon;
grant execute on function public.merge_billing_orders(uuid,uuid,uuid) to authenticated;

create or replace function public.reopen_billing_order(p_restaurant_id uuid,p_order_id uuid)
returns void language plpgsql security definer set search_path='' as $$
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then raise exception 'Only an owner or manager may reopen a bill' using errcode='42501'; end if;
 perform 1 from public.restaurant_orders where id=p_order_id and restaurant_id=p_restaurant_id and status='completed' for update;
 if not found then raise exception 'Only completed bills can be reopened' using errcode='55000'; end if;
 if exists(select 1 from public.payment_transactions where restaurant_id=p_restaurant_id and order_id=p_order_id and status in ('paid','partially_refunded')) then
  raise exception 'This bill has recorded payments. Process a controlled refund or adjustment before reopening.' using errcode='55000';
 end if;
 update public.restaurant_orders set status='submitted',updated_at=now() where id=p_order_id and restaurant_id=p_restaurant_id;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,p_order_id,'new','Main');
end $$;
revoke all on function public.reopen_billing_order(uuid,uuid) from public,anon;
grant execute on function public.reopen_billing_order(uuid,uuid) to authenticated;

create or replace function public.split_billing_order(p_restaurant_id uuid,p_source_order_id uuid,p_item_quantities jsonb)
returns uuid language plpgsql security definer set search_path='' as $$
declare v_source public.restaurant_orders%rowtype; v_new uuid; v_line record; v_item public.restaurant_order_items%rowtype; v_quantity integer; v_sub bigint:=0;
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then raise exception 'Manager approval required to split bills' using errcode='42501'; end if;
 if jsonb_typeof(p_item_quantities)<>'array' or jsonb_array_length(p_item_quantities)=0 then raise exception 'Select items to move to the new bill' using errcode='22023'; end if;
 select * into v_source from public.restaurant_orders where id=p_source_order_id and restaurant_id=p_restaurant_id for update;
 if not found or v_source.status in ('completed','cancelled','voided') then raise exception 'Only open bills can be split' using errcode='55000'; end if;
 insert into public.restaurant_orders(restaurant_id,table_id,source,status,guest_count,customer_name,customer_id,customer_phone,notes,subtotal_paise,discount_paise,tax_paise,total_paise,tax_mode,tax_rate,created_by,assigned_to,order_type)
 values(v_source.restaurant_id,v_source.table_id,v_source.source,'submitted',v_source.guest_count,v_source.customer_name,v_source.customer_id,v_source.customer_phone,'Split from order '||v_source.order_number,0,0,0,0,'none',0,auth.uid(),v_source.assigned_to,v_source.order_type)
 returning id into v_new;
 for v_line in select value from jsonb_array_elements(p_item_quantities) loop
  if coalesce(v_line.value->>'item_id','') !~* '^[0-9a-f-]{36}
 or coalesce(v_line.value->>'quantity','') !~ '^[1-9][0-9]{0,2}$' then
 then raise exception 'Invalid split item' using errcode='22023'; end if;
  v_quantity:=(v_line.value->>'quantity')::integer;
  select * into v_item from public.restaurant_order_items where id=(v_line.value->>'item_id')::uuid and restaurant_id=p_restaurant_id and order_id=p_source_order_id and status<>'cancelled' for update;
  if not found or v_quantity>v_item.quantity then raise exception 'Split quantity exceeds the remaining item quantity' using errcode='22023'; end if;
  insert into public.restaurant_order_items(restaurant_id,order_id,menu_item_id,item_name,quantity,unit_price_paise,options,special_instructions,status)
  values(p_restaurant_id,v_new,v_item.menu_item_id,v_item.item_name,v_quantity,v_item.unit_price_paise,v_item.options,v_item.special_instructions,'pending');
  if v_quantity=v_item.quantity then update public.restaurant_order_items set status='cancelled',updated_at=now() where id=v_item.id and restaurant_id=p_restaurant_id;
  else update public.restaurant_order_items set quantity=quantity-v_quantity,updated_at=now() where id=v_item.id and restaurant_id=p_restaurant_id; end if;
 end loop;
 select coalesce(sum(quantity*unit_price_paise),0)::bigint into v_sub from public.restaurant_order_items where restaurant_id=p_restaurant_id and order_id=v_new and status<>'cancelled';
 if v_sub=0 then raise exception 'No billable items were split' using errcode='22023'; end if;
 update public.restaurant_orders set subtotal_paise=v_sub::integer,total_paise=v_sub::integer where id=v_new and restaurant_id=p_restaurant_id;
 update public.restaurant_orders set subtotal_paise=(select coalesce(sum(quantity*unit_price_paise),0)::integer from public.restaurant_order_items where restaurant_id=p_restaurant_id and order_id=p_source_order_id and status<>'cancelled'),updated_at=now()
 where id=p_source_order_id and restaurant_id=p_restaurant_id;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,v_new,'new','Main');
 return v_new;
end $$;
revoke all on function public.split_billing_order(uuid,uuid,jsonb) from public,anon;
grant execute on function public.split_billing_order(uuid,uuid,jsonb) to authenticated;


create table if not exists public.billing_order_idempotency (
 restaurant_id uuid not null references public.restaurants(id) on delete restrict,
 idempotency_key text not null check(char_length(idempotency_key) between 8 and 160),
 order_id uuid not null,
 operation text not null check(operation in ('create','add_items')),
 created_at timestamptz not null default now(),
 primary key(restaurant_id,idempotency_key),
 foreign key(restaurant_id,order_id) references public.restaurant_orders(restaurant_id,id) on delete restrict
);
alter table public.billing_order_idempotency enable row level security;
revoke all on public.billing_order_idempotency from public,anon,authenticated;

create unique index if not exists restaurant_orders_billing_reference_uidx
 on public.restaurant_orders(restaurant_id,billing_reference) where billing_reference is not null;

create or replace function public.create_billing_order(
 p_restaurant_id uuid,p_order_type text,p_table_id uuid,p_customer_id uuid,
 p_customer_name text,p_customer_phone text,p_notes text,p_items jsonb,p_idempotency_key text
) returns uuid language plpgsql security definer set search_path='' as $$
declare v_user uuid:=auth.uid();v_order uuid;v_item jsonb;v_menu public.menu_items%rowtype;v_qty integer;v_sub bigint:=0;v_source text;
begin
 if v_user is null then raise exception 'Authentication required' using errcode='28000'; end if;
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_order_type not in ('dine_in','delivery','takeaway','counter') then raise exception 'Invalid order type' using errcode='22023'; end if;
 if p_idempotency_key is null or char_length(p_idempotency_key) not between 8 and 160 then raise exception 'A valid order reference is required' using errcode='22023'; end if;
 select order_id into v_order from public.billing_order_idempotency where restaurant_id=p_restaurant_id and idempotency_key=p_idempotency_key;
 if v_order is not null then return v_order; end if;
 if p_order_type='dine_in' then
  if p_table_id is null or not exists(select 1 from public.dining_tables where id=p_table_id and restaurant_id=p_restaurant_id and status='available') then raise exception 'Select an available table for dine-in' using errcode='55000'; end if;
 elsif p_table_id is not null then raise exception 'Only dine-in orders can use a table' using errcode='22023'; end if;
 if p_customer_id is not null and not exists(select 1 from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active) then raise exception 'Customer not found' using errcode='P0002'; end if;
 if jsonb_typeof(p_items)<>'array' or jsonb_array_length(p_items) not between 1 and 100 then raise exception 'Add one or more valid items' using errcode='22023'; end if;
 for v_item in select value from jsonb_array_elements(p_items) loop
  if coalesce(v_item->>'menu_item_id','') !~* '^[0-9a-f-]{36}
 or coalesce(v_item->>'quantity','') !~ '^[1-9][0-9]{0,2}$' then
 then raise exception 'Invalid order item or quantity' using errcode='22023'; end if;
  v_qty:=(v_item->>'quantity')::integer;
  select * into v_menu from public.menu_items where id=(v_item->>'menu_item_id')::uuid and restaurant_id=p_restaurant_id and is_available=true;
  if not found then raise exception 'A selected menu item is unavailable' using errcode='55000'; end if;
  v_sub:=v_sub+v_menu.price_paise::bigint*v_qty;
  if v_sub>100000000 then raise exception 'Order total exceeds the allowed limit' using errcode='22003'; end if;
 end loop;
 v_source:=case p_order_type when 'delivery' then 'delivery' when 'takeaway' then 'takeaway' when 'counter' then 'counter' else 'billing' end;
 insert into public.restaurant_orders(restaurant_id,created_by,cashier_user_id,table_id,order_type,source,status,guest_count,customer_id,customer_name,customer_phone,notes,subtotal_paise,discount_paise,tax_paise,total_paise,tax_mode,tax_rate,billing_reference,submitted_at)
 values(p_restaurant_id,v_user,v_user,p_table_id,p_order_type,v_source,'submitted',1,p_customer_id,left(coalesce(p_customer_name,''),120),left(coalesce(p_customer_phone,''),20),left(coalesce(p_notes,''),1000),v_sub::integer,0,0,v_sub::integer,'none',0,p_idempotency_key,now())
 returning id into v_order;
 for v_item in select value from jsonb_array_elements(p_items) loop
  v_qty:=(v_item->>'quantity')::integer;
  select * into v_menu from public.menu_items where id=(v_item->>'menu_item_id')::uuid and restaurant_id=p_restaurant_id and is_available=true;
  insert into public.restaurant_order_items(restaurant_id,order_id,menu_item_id,item_name,quantity,unit_price_paise,options,special_instructions)
  values(p_restaurant_id,v_order,v_menu.id,v_menu.name,v_qty,v_menu.price_paise,'[]'::jsonb,left(coalesce(v_item->>'special_instructions',''),500));
 end loop;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,v_order,'new','Main');
 if p_table_id is not null then update public.dining_tables set status='occupied',updated_at=now() where id=p_table_id and restaurant_id=p_restaurant_id; end if;
 insert into public.billing_order_idempotency(restaurant_id,idempotency_key,order_id,operation) values(p_restaurant_id,p_idempotency_key,v_order,'create');
 return v_order;
exception when unique_violation then
 select order_id into v_order from public.billing_order_idempotency where restaurant_id=p_restaurant_id and idempotency_key=p_idempotency_key;
 if v_order is not null then return v_order; end if;
 raise;
end $$;
revoke all on function public.create_billing_order(uuid,text,uuid,uuid,text,text,text,jsonb,text) from public,anon;
grant execute on function public.create_billing_order(uuid,text,uuid,uuid,text,text,text,jsonb,text) to authenticated;

create or replace function public.add_items_to_billing_order(
 p_restaurant_id uuid,p_order_id uuid,p_items jsonb,p_idempotency_key text
) returns void language plpgsql security definer set search_path='' as $$
declare v_order public.restaurant_orders%rowtype;v_item jsonb;v_menu public.menu_items%rowtype;v_qty integer;
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_idempotency_key is null or char_length(p_idempotency_key) not between 8 and 160 then raise exception 'A valid update reference is required' using errcode='22023'; end if;
 select * into v_order from public.restaurant_orders where id=p_order_id and restaurant_id=p_restaurant_id for update;
 if not found or v_order.status in ('completed','cancelled','voided') then raise exception 'Only open bills can be edited' using errcode='55000'; end if;
 if exists(select 1 from public.billing_order_idempotency where restaurant_id=p_restaurant_id and idempotency_key=p_idempotency_key) then return; end if;
 if jsonb_typeof(p_items)<>'array' or jsonb_array_length(p_items) not between 1 and 100 then raise exception 'Add one or more items' using errcode='22023'; end if;
 for v_item in select value from jsonb_array_elements(p_items) loop
  if coalesce(v_item->>'menu_item_id','') !~* '^[0-9a-f-]{36}
 or coalesce(v_item->>'quantity','') !~ '^[1-9][0-9]{0,2}$' then
 then raise exception 'Invalid order item' using errcode='22023'; end if;
  v_qty:=(v_item->>'quantity')::integer;
  select * into v_menu from public.menu_items where id=(v_item->>'menu_item_id')::uuid and restaurant_id=p_restaurant_id and is_available=true;
  if not found then raise exception 'A selected menu item is unavailable' using errcode='55000'; end if;
  insert into public.restaurant_order_items(restaurant_id,order_id,menu_item_id,item_name,quantity,unit_price_paise,options,special_instructions)
  values(p_restaurant_id,p_order_id,v_menu.id,v_menu.name,v_qty,v_menu.price_paise,'[]'::jsonb,left(coalesce(v_item->>'special_instructions',''),500));
 end loop;
 update public.restaurant_orders set subtotal_paise=(select coalesce(sum(quantity*unit_price_paise),0)::integer from public.restaurant_order_items where restaurant_id=p_restaurant_id and order_id=p_order_id and status<>'cancelled'),updated_at=now()
 where id=p_order_id and restaurant_id=p_restaurant_id;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,p_order_id,'new','Main');
end $$;
revoke all on function public.add_items_to_billing_order(uuid,uuid,jsonb,text) from public,anon;
grant execute on function public.add_items_to_billing_order(uuid,uuid,jsonb,text) to authenticated;

create or replace function public.record_billing_customer_credit(
 p_restaurant_id uuid,p_customer_id uuid,p_amount_paise bigint,p_entry_type text,p_reference text,p_description text default ''
) returns jsonb language plpgsql security definer set search_path='' as $$
declare v_customer public.billing_customers%rowtype;v_outstanding bigint;v_user uuid:=auth.uid();v_entry uuid;
begin
 if v_user is null or not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_amount_paise is null or p_amount_paise<=0 or p_entry_type not in ('charge','payment','advance','refund','adjustment') then raise exception 'Invalid customer ledger entry' using errcode='22023'; end if;
 select * into v_customer from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active for update;
 if not found then raise exception 'Customer not found' using errcode='P0002'; end if;
 select coalesce(sum(amount_paise),0) into v_outstanding from public.billing_customer_ledger where restaurant_id=p_restaurant_id and customer_id=p_customer_id;
 if p_entry_type='charge' and v_outstanding+p_amount_paise>v_customer.credit_limit_paise then raise exception 'Customer credit limit would be exceeded' using errcode='22023'; end if;
 insert into public.billing_customer_ledger(restaurant_id,customer_id,entry_type,amount_paise,reference,description,created_by)
 values(p_restaurant_id,p_customer_id,p_entry_type,case when p_entry_type in ('charge') then p_amount_paise else -p_amount_paise end,left(coalesce(p_reference,''),160),left(coalesce(p_description,''),500),v_user) returning id into v_entry;
 select coalesce(sum(amount_paise),0) into v_outstanding from public.billing_customer_ledger where restaurant_id=p_restaurant_id and customer_id=p_customer_id;
 return jsonb_build_object('entry_id',v_entry,'outstanding_paise',v_outstanding,'credit_limit_paise',v_customer.credit_limit_paise,'available_credit_paise',greatest(0,v_customer.credit_limit_paise-v_outstanding));
end $$;
revoke all on function public.record_billing_customer_credit(uuid,uuid,bigint,text,text,text) from public,anon;
grant execute on function public.record_billing_customer_credit(uuid,uuid,bigint,text,text,text) to authenticated;

create or replace function public.adjust_billing_customer_wallet(
 p_restaurant_id uuid,p_customer_id uuid,p_amount_paise bigint,p_type text,p_reference text
) returns bigint language plpgsql security definer set search_path='' as $$
declare v_customer public.billing_customers%rowtype;v_new bigint;v_user uuid:=auth.uid();
begin
 if v_user is null or not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_amount_paise is null or p_amount_paise<=0 or p_type not in ('top_up','payment','refund','adjustment') then raise exception 'Invalid wallet transaction' using errcode='22023'; end if;
 select * into v_customer from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active for update;
 if not found then raise exception 'Customer not found' using errcode='P0002'; end if;
 v_new:=v_customer.wallet_balance_paise+case when p_type in ('top_up','refund') then p_amount_paise else -p_amount_paise end;
 if v_new<0 then raise exception 'Insufficient wallet balance' using errcode='22023'; end if;
 update public.billing_customers set wallet_balance_paise=v_new,updated_at=now() where id=p_customer_id and restaurant_id=p_restaurant_id;
 insert into public.billing_customer_wallet_transactions(restaurant_id,customer_id,amount_paise,transaction_type,reference,created_by)
 values(p_restaurant_id,p_customer_id,case when p_type in ('top_up','refund') then p_amount_paise else -p_amount_paise end,p_type,left(coalesce(p_reference,''),160),v_user);
 return v_new;
end $$;
revoke all on function public.adjust_billing_customer_wallet(uuid,uuid,bigint,text,text) from public,anon;
grant execute on function public.adjust_billing_customer_wallet(uuid,uuid,bigint,text,text) to authenticated;

create or replace function public.adjust_billing_customer_loyalty(
 p_restaurant_id uuid,p_customer_id uuid,p_points bigint,p_type text,p_reference text
) returns bigint language plpgsql security definer set search_path='' as $$
declare v_customer public.billing_customers%rowtype;v_new bigint;v_user uuid:=auth.uid();
begin
 if v_user is null or not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_points is null or p_points<=0 or p_type not in ('earn','redeem','adjustment','expire') then raise exception 'Invalid loyalty transaction' using errcode='22023'; end if;
 select * into v_customer from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active for update;
 if not found then raise exception 'Customer not found' using errcode='P0002'; end if;
 v_new:=v_customer.loyalty_points+case when p_type='earn' then p_points else -p_points end;
 if v_new<0 then raise exception 'Insufficient loyalty points' using errcode='22023'; end if;
 update public.billing_customers set loyalty_points=v_new,updated_at=now() where id=p_customer_id and restaurant_id=p_restaurant_id;
 insert into public.billing_loyalty_transactions(restaurant_id,customer_id,points,transaction_type,reference,created_by)
 values(p_restaurant_id,p_customer_id,case when p_type='earn' then p_points else -p_points end,p_type,left(coalesce(p_reference,''),160),v_user);
 return v_new;
end $$;
revoke all on function public.adjust_billing_customer_loyalty(uuid,uuid,bigint,text,text) from public,anon;
grant execute on function public.adjust_billing_customer_loyalty(uuid,uuid,bigint,text,text) to authenticated;

commit;
notify pgrst
 then raise exception 'Invalid saved bill line' using errcode='22023'; end if;
 end loop;
 if p_table_id is not null and not exists(select 1 from public.dining_tables where id=p_table_id and restaurant_id=p_restaurant_id) then raise exception 'Table not found' using errcode='P0002'; end if;
 if p_customer_id is not null and not exists(select 1 from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active) then raise exception 'Customer not found' using errcode='P0002'; end if;
 insert into public.billing_saved_bills(id,restaurant_id,created_by,customer_id,bill_name,order_type,table_id,customer_name,customer_phone,notes,items,state,updated_at)
 values(v_id,p_restaurant_id,v_user,p_customer_id,left(coalesce(nullif(trim(p_bill_name),''),'Held bill'),120),p_order_type,p_table_id,left(coalesce(p_customer_name,''),120),left(coalesce(p_customer_phone,''),20),left(coalesce(p_notes,''),1000),p_items,p_state,now())
 on conflict(id) do update set customer_id=excluded.customer_id,bill_name=excluded.bill_name,order_type=excluded.order_type,table_id=excluded.table_id,customer_name=excluded.customer_name,customer_phone=excluded.customer_phone,notes=excluded.notes,items=excluded.items,state=excluded.state,updated_at=now()
 where billing_saved_bills.restaurant_id=p_restaurant_id and billing_saved_bills.created_by=v_user;
 if not found then raise exception 'Saved bill not found or not owned by this cashier' using errcode='42501'; end if;
 return v_id;
end $$;
revoke all on function public.save_billing_bill(uuid,uuid,text,text,uuid,uuid,text,text,text,jsonb,text) from public,anon;
grant execute on function public.save_billing_bill(uuid,uuid,text,text,uuid,uuid,text,text,text,jsonb,text) to authenticated;

create or replace function public.transfer_billing_order(p_restaurant_id uuid,p_order_id uuid,p_target_table_id uuid,p_target_cashier_id uuid default null)
returns void language plpgsql security definer set search_path='' as $$
declare v_order public.restaurant_orders%rowtype;
begin
 if auth.uid() is null then raise exception 'Authentication required' using errcode='28000'; end if;
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then raise exception 'Manager approval required to transfer bills' using errcode='42501'; end if;
 select * into v_order from public.restaurant_orders where id=p_order_id and restaurant_id=p_restaurant_id for update;
 if not found or v_order.status in ('completed','cancelled','voided') then raise exception 'Only open orders can be transferred' using errcode='55000'; end if;
 if p_target_table_id is not null and not exists(select 1 from public.dining_tables where id=p_target_table_id and restaurant_id=p_restaurant_id and status in ('available','occupied')) then raise exception 'Target table is unavailable' using errcode='55000'; end if;
 if p_target_cashier_id is not null and not exists(select 1 from public.restaurant_memberships where restaurant_id=p_restaurant_id and user_id=p_target_cashier_id and status='active' and role in ('owner','manager','cashier')) then raise exception 'Target cashier is not an active billing user' using errcode='22023'; end if;
 update public.restaurant_orders set table_id=p_target_table_id,cashier_user_id=coalesce(p_target_cashier_id,cashier_user_id),updated_at=now()
 where id=p_order_id and restaurant_id=p_restaurant_id;
 if p_target_table_id is not null then update public.dining_tables set status='occupied',updated_at=now() where id=p_target_table_id and restaurant_id=p_restaurant_id; end if;
end $$;
revoke all on function public.transfer_billing_order(uuid,uuid,uuid,uuid) from public,anon;
grant execute on function public.transfer_billing_order(uuid,uuid,uuid,uuid) to authenticated;

create or replace function public.set_billing_order_customer(p_restaurant_id uuid,p_order_id uuid,p_customer_id uuid,p_customer_name text,p_customer_phone text)
returns void language plpgsql security definer set search_path='' as $$
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if not exists(select 1 from public.restaurant_orders where id=p_order_id and restaurant_id=p_restaurant_id and status not in ('completed','cancelled','voided')) then raise exception 'Only open orders can be changed' using errcode='55000'; end if;
 if p_customer_id is not null and not exists(select 1 from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active) then raise exception 'Customer not found' using errcode='P0002'; end if;
 update public.restaurant_orders set customer_id=p_customer_id,customer_name=left(coalesce(p_customer_name,''),120),customer_phone=left(coalesce(p_customer_phone,''),20),updated_at=now()
 where id=p_order_id and restaurant_id=p_restaurant_id;
end $$;
revoke all on function public.set_billing_order_customer(uuid,uuid,uuid,text,text) from public,anon;
grant execute on function public.set_billing_order_customer(uuid,uuid,uuid,text,text) to authenticated;


create or replace function public.update_billing_order_item(
 p_restaurant_id uuid,p_order_item_id uuid,p_quantity integer,p_special_instructions text,p_cancel boolean default false
) returns void language plpgsql security definer set search_path='' as $$
declare v_order_id uuid; v_status text;
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 select order_id,status into v_order_id,v_status from public.restaurant_order_items
 where id=p_order_item_id and restaurant_id=p_restaurant_id for update;
 if not found then raise exception 'Order item not found' using errcode='P0002'; end if;
 if not exists(select 1 from public.restaurant_orders where id=v_order_id and restaurant_id=p_restaurant_id and status not in ('completed','cancelled','voided')) then raise exception 'Only open orders can be edited' using errcode='55000'; end if;
 if p_cancel then
  update public.restaurant_order_items set status='cancelled',updated_at=now() where id=p_order_item_id and restaurant_id=p_restaurant_id;
 elsif p_quantity between 1 and 999 then
  update public.restaurant_order_items set quantity=p_quantity,special_instructions=left(coalesce(p_special_instructions,''),500),updated_at=now()
   where id=p_order_item_id and restaurant_id=p_restaurant_id;
 else raise exception 'Quantity must be between 1 and 999' using errcode='22023';
 end if;
 update public.restaurant_orders set subtotal_paise=(select coalesce(sum(quantity*unit_price_paise),0)::integer from public.restaurant_order_items where restaurant_id=p_restaurant_id and order_id=v_order_id and status<>'cancelled'),updated_at=now()
 where id=v_order_id and restaurant_id=p_restaurant_id;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,v_order_id,'new','Main');
end $$;
revoke all on function public.update_billing_order_item(uuid,uuid,integer,text,boolean) from public,anon;
grant execute on function public.update_billing_order_item(uuid,uuid,integer,text,boolean) to authenticated;

create or replace function public.cancel_billing_order(p_restaurant_id uuid,p_order_id uuid,p_reason text)
returns void language plpgsql security definer set search_path='' as $$
declare v_table uuid;
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 select table_id into v_table from public.restaurant_orders where id=p_order_id and restaurant_id=p_restaurant_id and status not in ('completed','cancelled','voided') for update;
 if not found then raise exception 'Order cannot be cancelled' using errcode='55000'; end if;
 update public.restaurant_order_items set status='cancelled',updated_at=now() where restaurant_id=p_restaurant_id and order_id=p_order_id and status<>'cancelled';
 update public.kitchen_tickets set status='cancelled',updated_at=now() where restaurant_id=p_restaurant_id and order_id=p_order_id;
 update public.restaurant_orders set status='cancelled',notes=concat_ws(E'\\n',nullif(notes,''),'Cancellation: '||left(coalesce(p_reason,'No reason supplied'),300)),updated_at=now()
 where id=p_order_id and restaurant_id=p_restaurant_id;
 if v_table is not null and not exists(select 1 from public.restaurant_orders where restaurant_id=p_restaurant_id and table_id=v_table and id<>p_order_id and status not in ('completed','cancelled','voided')) then
  update public.dining_tables set status='available',updated_at=now() where id=v_table and restaurant_id=p_restaurant_id;
 end if;
end $$;
revoke all on function public.cancel_billing_order(uuid,uuid,text) from public,anon;
grant execute on function public.cancel_billing_order(uuid,uuid,text) to authenticated;

create or replace function public.merge_billing_orders(p_restaurant_id uuid,p_target_order_id uuid,p_source_order_id uuid)
returns void language plpgsql security definer set search_path='' as $$
declare v_target public.restaurant_orders%rowtype; v_source public.restaurant_orders%rowtype;
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then raise exception 'Manager approval required to merge bills' using errcode='42501'; end if;
 if p_target_order_id=p_source_order_id then raise exception 'Choose two different bills' using errcode='22023'; end if;
 select * into v_target from public.restaurant_orders where id=p_target_order_id and restaurant_id=p_restaurant_id for update;
 select * into v_source from public.restaurant_orders where id=p_source_order_id and restaurant_id=p_restaurant_id for update;
 if v_target.id is null or v_source.id is null or v_target.status in ('completed','cancelled','voided') or v_source.status in ('completed','cancelled','voided') then raise exception 'Only open bills can be merged' using errcode='55000'; end if;
 update public.restaurant_order_items set order_id=p_target_order_id,updated_at=now() where restaurant_id=p_restaurant_id and order_id=p_source_order_id;
 update public.kitchen_tickets set status='cancelled',updated_at=now() where restaurant_id=p_restaurant_id and order_id=p_source_order_id;
 update public.restaurant_orders set status='cancelled',notes=concat_ws(E'\\n',nullif(notes,''),'Merged into order '||v_target.order_number),updated_at=now()
 where id=p_source_order_id and restaurant_id=p_restaurant_id;
 update public.restaurant_orders set subtotal_paise=(select coalesce(sum(quantity*unit_price_paise),0)::integer from public.restaurant_order_items where restaurant_id=p_restaurant_id and order_id=p_target_order_id and status<>'cancelled'),updated_at=now()
 where id=p_target_order_id and restaurant_id=p_restaurant_id;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,p_target_order_id,'new','Main');
end $$;
revoke all on function public.merge_billing_orders(uuid,uuid,uuid) from public,anon;
grant execute on function public.merge_billing_orders(uuid,uuid,uuid) to authenticated;

create or replace function public.reopen_billing_order(p_restaurant_id uuid,p_order_id uuid)
returns void language plpgsql security definer set search_path='' as $$
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then raise exception 'Only an owner or manager may reopen a bill' using errcode='42501'; end if;
 perform 1 from public.restaurant_orders where id=p_order_id and restaurant_id=p_restaurant_id and status='completed' for update;
 if not found then raise exception 'Only completed bills can be reopened' using errcode='55000'; end if;
 if exists(select 1 from public.payment_transactions where restaurant_id=p_restaurant_id and order_id=p_order_id and status in ('paid','partially_refunded')) then
  raise exception 'This bill has recorded payments. Process a controlled refund or adjustment before reopening.' using errcode='55000';
 end if;
 update public.restaurant_orders set status='submitted',updated_at=now() where id=p_order_id and restaurant_id=p_restaurant_id;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,p_order_id,'new','Main');
end $$;
revoke all on function public.reopen_billing_order(uuid,uuid) from public,anon;
grant execute on function public.reopen_billing_order(uuid,uuid) to authenticated;

create or replace function public.split_billing_order(p_restaurant_id uuid,p_source_order_id uuid,p_item_quantities jsonb)
returns uuid language plpgsql security definer set search_path='' as $$
declare v_source public.restaurant_orders%rowtype; v_new uuid; v_line record; v_item public.restaurant_order_items%rowtype; v_quantity integer; v_sub bigint:=0;
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then raise exception 'Manager approval required to split bills' using errcode='42501'; end if;
 if jsonb_typeof(p_item_quantities)<>'array' or jsonb_array_length(p_item_quantities)=0 then raise exception 'Select items to move to the new bill' using errcode='22023'; end if;
 select * into v_source from public.restaurant_orders where id=p_source_order_id and restaurant_id=p_restaurant_id for update;
 if not found or v_source.status in ('completed','cancelled','voided') then raise exception 'Only open bills can be split' using errcode='55000'; end if;
 insert into public.restaurant_orders(restaurant_id,table_id,source,status,guest_count,customer_name,customer_id,customer_phone,notes,subtotal_paise,discount_paise,tax_paise,total_paise,tax_mode,tax_rate,created_by,assigned_to,order_type)
 values(v_source.restaurant_id,v_source.table_id,v_source.source,'submitted',v_source.guest_count,v_source.customer_name,v_source.customer_id,v_source.customer_phone,'Split from order '||v_source.order_number,0,0,0,0,'none',0,auth.uid(),v_source.assigned_to,v_source.order_type)
 returning id into v_new;
 for v_line in select value from jsonb_array_elements(p_item_quantities) loop
  if coalesce(v_line.value->>'item_id','') !~* '^[0-9a-f-]{36}
 or coalesce(v_line.value->>'quantity','') !~ '^[1-9][0-9]{0,2}$' then
 then raise exception 'Invalid split item' using errcode='22023'; end if;
  v_quantity:=(v_line.value->>'quantity')::integer;
  select * into v_item from public.restaurant_order_items where id=(v_line.value->>'item_id')::uuid and restaurant_id=p_restaurant_id and order_id=p_source_order_id and status<>'cancelled' for update;
  if not found or v_quantity>v_item.quantity then raise exception 'Split quantity exceeds the remaining item quantity' using errcode='22023'; end if;
  insert into public.restaurant_order_items(restaurant_id,order_id,menu_item_id,item_name,quantity,unit_price_paise,options,special_instructions,status)
  values(p_restaurant_id,v_new,v_item.menu_item_id,v_item.item_name,v_quantity,v_item.unit_price_paise,v_item.options,v_item.special_instructions,'pending');
  if v_quantity=v_item.quantity then update public.restaurant_order_items set status='cancelled',updated_at=now() where id=v_item.id and restaurant_id=p_restaurant_id;
  else update public.restaurant_order_items set quantity=quantity-v_quantity,updated_at=now() where id=v_item.id and restaurant_id=p_restaurant_id; end if;
 end loop;
 select coalesce(sum(quantity*unit_price_paise),0)::bigint into v_sub from public.restaurant_order_items where restaurant_id=p_restaurant_id and order_id=v_new and status<>'cancelled';
 if v_sub=0 then raise exception 'No billable items were split' using errcode='22023'; end if;
 update public.restaurant_orders set subtotal_paise=v_sub::integer,total_paise=v_sub::integer where id=v_new and restaurant_id=p_restaurant_id;
 update public.restaurant_orders set subtotal_paise=(select coalesce(sum(quantity*unit_price_paise),0)::integer from public.restaurant_order_items where restaurant_id=p_restaurant_id and order_id=p_source_order_id and status<>'cancelled'),updated_at=now()
 where id=p_source_order_id and restaurant_id=p_restaurant_id;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,v_new,'new','Main');
 return v_new;
end $$;
revoke all on function public.split_billing_order(uuid,uuid,jsonb) from public,anon;
grant execute on function public.split_billing_order(uuid,uuid,jsonb) to authenticated;


create table if not exists public.billing_order_idempotency (
 restaurant_id uuid not null references public.restaurants(id) on delete restrict,
 idempotency_key text not null check(char_length(idempotency_key) between 8 and 160),
 order_id uuid not null,
 operation text not null check(operation in ('create','add_items')),
 created_at timestamptz not null default now(),
 primary key(restaurant_id,idempotency_key),
 foreign key(restaurant_id,order_id) references public.restaurant_orders(restaurant_id,id) on delete restrict
);
alter table public.billing_order_idempotency enable row level security;
revoke all on public.billing_order_idempotency from public,anon,authenticated;

create unique index if not exists restaurant_orders_billing_reference_uidx
 on public.restaurant_orders(restaurant_id,billing_reference) where billing_reference is not null;

create or replace function public.create_billing_order(
 p_restaurant_id uuid,p_order_type text,p_table_id uuid,p_customer_id uuid,
 p_customer_name text,p_customer_phone text,p_notes text,p_items jsonb,p_idempotency_key text
) returns uuid language plpgsql security definer set search_path='' as $$
declare v_user uuid:=auth.uid();v_order uuid;v_item jsonb;v_menu public.menu_items%rowtype;v_qty integer;v_sub bigint:=0;v_source text;
begin
 if v_user is null then raise exception 'Authentication required' using errcode='28000'; end if;
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_order_type not in ('dine_in','delivery','takeaway','counter') then raise exception 'Invalid order type' using errcode='22023'; end if;
 if p_idempotency_key is null or char_length(p_idempotency_key) not between 8 and 160 then raise exception 'A valid order reference is required' using errcode='22023'; end if;
 select order_id into v_order from public.billing_order_idempotency where restaurant_id=p_restaurant_id and idempotency_key=p_idempotency_key;
 if v_order is not null then return v_order; end if;
 if p_order_type='dine_in' then
  if p_table_id is null or not exists(select 1 from public.dining_tables where id=p_table_id and restaurant_id=p_restaurant_id and status='available') then raise exception 'Select an available table for dine-in' using errcode='55000'; end if;
 elsif p_table_id is not null then raise exception 'Only dine-in orders can use a table' using errcode='22023'; end if;
 if p_customer_id is not null and not exists(select 1 from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active) then raise exception 'Customer not found' using errcode='P0002'; end if;
 if jsonb_typeof(p_items)<>'array' or jsonb_array_length(p_items) not between 1 and 100 then raise exception 'Add one or more valid items' using errcode='22023'; end if;
 for v_item in select value from jsonb_array_elements(p_items) loop
  if coalesce(v_item->>'menu_item_id','') !~* '^[0-9a-f-]{36}
 or coalesce(v_item->>'quantity','') !~ '^[1-9][0-9]{0,2}$' then
 then raise exception 'Invalid order item or quantity' using errcode='22023'; end if;
  v_qty:=(v_item->>'quantity')::integer;
  select * into v_menu from public.menu_items where id=(v_item->>'menu_item_id')::uuid and restaurant_id=p_restaurant_id and is_available=true;
  if not found then raise exception 'A selected menu item is unavailable' using errcode='55000'; end if;
  v_sub:=v_sub+v_menu.price_paise::bigint*v_qty;
  if v_sub>100000000 then raise exception 'Order total exceeds the allowed limit' using errcode='22003'; end if;
 end loop;
 v_source:=case p_order_type when 'delivery' then 'delivery' when 'takeaway' then 'takeaway' when 'counter' then 'counter' else 'billing' end;
 insert into public.restaurant_orders(restaurant_id,created_by,cashier_user_id,table_id,order_type,source,status,guest_count,customer_id,customer_name,customer_phone,notes,subtotal_paise,discount_paise,tax_paise,total_paise,tax_mode,tax_rate,billing_reference,submitted_at)
 values(p_restaurant_id,v_user,v_user,p_table_id,p_order_type,v_source,'submitted',1,p_customer_id,left(coalesce(p_customer_name,''),120),left(coalesce(p_customer_phone,''),20),left(coalesce(p_notes,''),1000),v_sub::integer,0,0,v_sub::integer,'none',0,p_idempotency_key,now())
 returning id into v_order;
 for v_item in select value from jsonb_array_elements(p_items) loop
  v_qty:=(v_item->>'quantity')::integer;
  select * into v_menu from public.menu_items where id=(v_item->>'menu_item_id')::uuid and restaurant_id=p_restaurant_id and is_available=true;
  insert into public.restaurant_order_items(restaurant_id,order_id,menu_item_id,item_name,quantity,unit_price_paise,options,special_instructions)
  values(p_restaurant_id,v_order,v_menu.id,v_menu.name,v_qty,v_menu.price_paise,'[]'::jsonb,left(coalesce(v_item->>'special_instructions',''),500));
 end loop;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,v_order,'new','Main');
 if p_table_id is not null then update public.dining_tables set status='occupied',updated_at=now() where id=p_table_id and restaurant_id=p_restaurant_id; end if;
 insert into public.billing_order_idempotency(restaurant_id,idempotency_key,order_id,operation) values(p_restaurant_id,p_idempotency_key,v_order,'create');
 return v_order;
exception when unique_violation then
 select order_id into v_order from public.billing_order_idempotency where restaurant_id=p_restaurant_id and idempotency_key=p_idempotency_key;
 if v_order is not null then return v_order; end if;
 raise;
end $$;
revoke all on function public.create_billing_order(uuid,text,uuid,uuid,text,text,text,jsonb,text) from public,anon;
grant execute on function public.create_billing_order(uuid,text,uuid,uuid,text,text,text,jsonb,text) to authenticated;

create or replace function public.add_items_to_billing_order(
 p_restaurant_id uuid,p_order_id uuid,p_items jsonb,p_idempotency_key text
) returns void language plpgsql security definer set search_path='' as $$
declare v_order public.restaurant_orders%rowtype;v_item jsonb;v_menu public.menu_items%rowtype;v_qty integer;
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_idempotency_key is null or char_length(p_idempotency_key) not between 8 and 160 then raise exception 'A valid update reference is required' using errcode='22023'; end if;
 select * into v_order from public.restaurant_orders where id=p_order_id and restaurant_id=p_restaurant_id for update;
 if not found or v_order.status in ('completed','cancelled','voided') then raise exception 'Only open bills can be edited' using errcode='55000'; end if;
 if exists(select 1 from public.billing_order_idempotency where restaurant_id=p_restaurant_id and idempotency_key=p_idempotency_key) then return; end if;
 if jsonb_typeof(p_items)<>'array' or jsonb_array_length(p_items) not between 1 and 100 then raise exception 'Add one or more items' using errcode='22023'; end if;
 for v_item in select value from jsonb_array_elements(p_items) loop
  if coalesce(v_item->>'menu_item_id','') !~* '^[0-9a-f-]{36}
 or coalesce(v_item->>'quantity','') !~ '^[1-9][0-9]{0,2}$' then
 then raise exception 'Invalid order item' using errcode='22023'; end if;
  v_qty:=(v_item->>'quantity')::integer;
  select * into v_menu from public.menu_items where id=(v_item->>'menu_item_id')::uuid and restaurant_id=p_restaurant_id and is_available=true;
  if not found then raise exception 'A selected menu item is unavailable' using errcode='55000'; end if;
  insert into public.restaurant_order_items(restaurant_id,order_id,menu_item_id,item_name,quantity,unit_price_paise,options,special_instructions)
  values(p_restaurant_id,p_order_id,v_menu.id,v_menu.name,v_qty,v_menu.price_paise,'[]'::jsonb,left(coalesce(v_item->>'special_instructions',''),500));
 end loop;
 update public.restaurant_orders set subtotal_paise=(select coalesce(sum(quantity*unit_price_paise),0)::integer from public.restaurant_order_items where restaurant_id=p_restaurant_id and order_id=p_order_id and status<>'cancelled'),updated_at=now()
 where id=p_order_id and restaurant_id=p_restaurant_id;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,p_order_id,'new','Main');
end $$;
revoke all on function public.add_items_to_billing_order(uuid,uuid,jsonb,text) from public,anon;
grant execute on function public.add_items_to_billing_order(uuid,uuid,jsonb,text) to authenticated;

create or replace function public.record_billing_customer_credit(
 p_restaurant_id uuid,p_customer_id uuid,p_amount_paise bigint,p_entry_type text,p_reference text,p_description text default ''
) returns jsonb language plpgsql security definer set search_path='' as $$
declare v_customer public.billing_customers%rowtype;v_outstanding bigint;v_user uuid:=auth.uid();v_entry uuid;
begin
 if v_user is null or not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_amount_paise is null or p_amount_paise<=0 or p_entry_type not in ('charge','payment','advance','refund','adjustment') then raise exception 'Invalid customer ledger entry' using errcode='22023'; end if;
 select * into v_customer from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active for update;
 if not found then raise exception 'Customer not found' using errcode='P0002'; end if;
 select coalesce(sum(amount_paise),0) into v_outstanding from public.billing_customer_ledger where restaurant_id=p_restaurant_id and customer_id=p_customer_id;
 if p_entry_type='charge' and v_outstanding+p_amount_paise>v_customer.credit_limit_paise then raise exception 'Customer credit limit would be exceeded' using errcode='22023'; end if;
 insert into public.billing_customer_ledger(restaurant_id,customer_id,entry_type,amount_paise,reference,description,created_by)
 values(p_restaurant_id,p_customer_id,p_entry_type,case when p_entry_type in ('charge') then p_amount_paise else -p_amount_paise end,left(coalesce(p_reference,''),160),left(coalesce(p_description,''),500),v_user) returning id into v_entry;
 select coalesce(sum(amount_paise),0) into v_outstanding from public.billing_customer_ledger where restaurant_id=p_restaurant_id and customer_id=p_customer_id;
 return jsonb_build_object('entry_id',v_entry,'outstanding_paise',v_outstanding,'credit_limit_paise',v_customer.credit_limit_paise,'available_credit_paise',greatest(0,v_customer.credit_limit_paise-v_outstanding));
end $$;
revoke all on function public.record_billing_customer_credit(uuid,uuid,bigint,text,text,text) from public,anon;
grant execute on function public.record_billing_customer_credit(uuid,uuid,bigint,text,text,text) to authenticated;

create or replace function public.adjust_billing_customer_wallet(
 p_restaurant_id uuid,p_customer_id uuid,p_amount_paise bigint,p_type text,p_reference text
) returns bigint language plpgsql security definer set search_path='' as $$
declare v_customer public.billing_customers%rowtype;v_new bigint;v_user uuid:=auth.uid();
begin
 if v_user is null or not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_amount_paise is null or p_amount_paise<=0 or p_type not in ('top_up','payment','refund','adjustment') then raise exception 'Invalid wallet transaction' using errcode='22023'; end if;
 select * into v_customer from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active for update;
 if not found then raise exception 'Customer not found' using errcode='P0002'; end if;
 v_new:=v_customer.wallet_balance_paise+case when p_type in ('top_up','refund') then p_amount_paise else -p_amount_paise end;
 if v_new<0 then raise exception 'Insufficient wallet balance' using errcode='22023'; end if;
 update public.billing_customers set wallet_balance_paise=v_new,updated_at=now() where id=p_customer_id and restaurant_id=p_restaurant_id;
 insert into public.billing_customer_wallet_transactions(restaurant_id,customer_id,amount_paise,transaction_type,reference,created_by)
 values(p_restaurant_id,p_customer_id,case when p_type in ('top_up','refund') then p_amount_paise else -p_amount_paise end,p_type,left(coalesce(p_reference,''),160),v_user);
 return v_new;
end $$;
revoke all on function public.adjust_billing_customer_wallet(uuid,uuid,bigint,text,text) from public,anon;
grant execute on function public.adjust_billing_customer_wallet(uuid,uuid,bigint,text,text) to authenticated;

create or replace function public.adjust_billing_customer_loyalty(
 p_restaurant_id uuid,p_customer_id uuid,p_points bigint,p_type text,p_reference text
) returns bigint language plpgsql security definer set search_path='' as $$
declare v_customer public.billing_customers%rowtype;v_new bigint;v_user uuid:=auth.uid();
begin
 if v_user is null or not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_points is null or p_points<=0 or p_type not in ('earn','redeem','adjustment','expire') then raise exception 'Invalid loyalty transaction' using errcode='22023'; end if;
 select * into v_customer from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active for update;
 if not found then raise exception 'Customer not found' using errcode='P0002'; end if;
 v_new:=v_customer.loyalty_points+case when p_type='earn' then p_points else -p_points end;
 if v_new<0 then raise exception 'Insufficient loyalty points' using errcode='22023'; end if;
 update public.billing_customers set loyalty_points=v_new,updated_at=now() where id=p_customer_id and restaurant_id=p_restaurant_id;
 insert into public.billing_loyalty_transactions(restaurant_id,customer_id,points,transaction_type,reference,created_by)
 values(p_restaurant_id,p_customer_id,case when p_type='earn' then p_points else -p_points end,p_type,left(coalesce(p_reference,''),160),v_user);
 return v_new;
end $$;
revoke all on function public.adjust_billing_customer_loyalty(uuid,uuid,bigint,text,text) from public,anon;
grant execute on function public.adjust_billing_customer_loyalty(uuid,uuid,bigint,text,text) to authenticated;

commit;
notify pgrst
 then
  raise exception 'Invalid order item or quantity' using errcode='22023'; end if;
  v_qty:=(v_item->>'quantity')::integer;
  select * into v_menu from public.menu_items where id=(v_item->>'menu_item_id')::uuid and restaurant_id=p_restaurant_id and is_available=true;
  if not found then raise exception 'A selected menu item is unavailable' using errcode='55000'; end if;
  v_sub:=v_sub+v_menu.price_paise::bigint*v_qty;
  if v_sub>100000000 then raise exception 'Order total exceeds the allowed limit' using errcode='22003'; end if;
 end loop;
 v_source:=case p_order_type when 'delivery' then 'delivery' when 'takeaway' then 'takeaway' when 'counter' then 'counter' else 'billing' end;
 insert into public.restaurant_orders(restaurant_id,created_by,cashier_user_id,table_id,order_type,source,status,guest_count,customer_id,customer_name,customer_phone,notes,subtotal_paise,discount_paise,tax_paise,total_paise,tax_mode,tax_rate,billing_reference,submitted_at)
 values(p_restaurant_id,v_user,v_user,p_table_id,p_order_type,v_source,'submitted',1,p_customer_id,left(coalesce(p_customer_name,''),120),left(coalesce(p_customer_phone,''),20),left(coalesce(p_notes,''),1000),v_sub::integer,0,0,v_sub::integer,'none',0,p_idempotency_key,now())
 returning id into v_order;
 for v_item in select value from jsonb_array_elements(p_items) loop
  v_qty:=(v_item->>'quantity')::integer;
  select * into v_menu from public.menu_items where id=(v_item->>'menu_item_id')::uuid and restaurant_id=p_restaurant_id and is_available=true;
  insert into public.restaurant_order_items(restaurant_id,order_id,menu_item_id,item_name,quantity,unit_price_paise,options,special_instructions)
  values(p_restaurant_id,v_order,v_menu.id,v_menu.name,v_qty,v_menu.price_paise,'[]'::jsonb,left(coalesce(v_item->>'special_instructions',''),500));
 end loop;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,v_order,'new','Main');
 if p_table_id is not null then update public.dining_tables set status='occupied',updated_at=now() where id=p_table_id and restaurant_id=p_restaurant_id; end if;
 insert into public.billing_order_idempotency(restaurant_id,idempotency_key,order_id,operation) values(p_restaurant_id,p_idempotency_key,v_order,'create');
 return v_order;
exception when unique_violation then
 select order_id into v_order from public.billing_order_idempotency where restaurant_id=p_restaurant_id and idempotency_key=p_idempotency_key;
 if v_order is not null then return v_order; end if;
 raise;
end $$;
revoke all on function public.create_billing_order(uuid,text,uuid,uuid,text,text,text,jsonb,text) from public,anon;
grant execute on function public.create_billing_order(uuid,text,uuid,uuid,text,text,text,jsonb,text) to authenticated;

create or replace function public.add_items_to_billing_order(
 p_restaurant_id uuid,p_order_id uuid,p_items jsonb,p_idempotency_key text
) returns void language plpgsql security definer set search_path='' as $$
declare v_order public.restaurant_orders%rowtype;v_item jsonb;v_menu public.menu_items%rowtype;v_qty integer;
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_idempotency_key is null or char_length(p_idempotency_key) not between 8 and 160 then raise exception 'A valid update reference is required' using errcode='22023'; end if;
 select * into v_order from public.restaurant_orders where id=p_order_id and restaurant_id=p_restaurant_id for update;
 if not found or v_order.status in ('completed','cancelled','voided') then raise exception 'Only open bills can be edited' using errcode='55000'; end if;
 if exists(select 1 from public.billing_order_idempotency where restaurant_id=p_restaurant_id and idempotency_key=p_idempotency_key) then return; end if;
 if jsonb_typeof(p_items)<>'array' or jsonb_array_length(p_items) not between 1 and 100 then raise exception 'Add one or more items' using errcode='22023'; end if;
 for v_item in select value from jsonb_array_elements(p_items) loop
  if coalesce(v_item->>'menu_item_id','') !~* '^[0-9a-f-]{36}
 or coalesce(v_item->>'quantity','') !~ '^[1-9][0-9]{0,2}$' then
 then raise exception 'Invalid order item' using errcode='22023'; end if;
  v_qty:=(v_item->>'quantity')::integer;
  select * into v_menu from public.menu_items where id=(v_item->>'menu_item_id')::uuid and restaurant_id=p_restaurant_id and is_available=true;
  if not found then raise exception 'A selected menu item is unavailable' using errcode='55000'; end if;
  insert into public.restaurant_order_items(restaurant_id,order_id,menu_item_id,item_name,quantity,unit_price_paise,options,special_instructions)
  values(p_restaurant_id,p_order_id,v_menu.id,v_menu.name,v_qty,v_menu.price_paise,'[]'::jsonb,left(coalesce(v_item->>'special_instructions',''),500));
 end loop;
 update public.restaurant_orders set subtotal_paise=(select coalesce(sum(quantity*unit_price_paise),0)::integer from public.restaurant_order_items where restaurant_id=p_restaurant_id and order_id=p_order_id and status<>'cancelled'),updated_at=now()
 where id=p_order_id and restaurant_id=p_restaurant_id;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,p_order_id,'new','Main');
end $$;
revoke all on function public.add_items_to_billing_order(uuid,uuid,jsonb,text) from public,anon;
grant execute on function public.add_items_to_billing_order(uuid,uuid,jsonb,text) to authenticated;

create or replace function public.record_billing_customer_credit(
 p_restaurant_id uuid,p_customer_id uuid,p_amount_paise bigint,p_entry_type text,p_reference text,p_description text default ''
) returns jsonb language plpgsql security definer set search_path='' as $$
declare v_customer public.billing_customers%rowtype;v_outstanding bigint;v_user uuid:=auth.uid();v_entry uuid;
begin
 if v_user is null or not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_amount_paise is null or p_amount_paise<=0 or p_entry_type not in ('charge','payment','advance','refund','adjustment') then raise exception 'Invalid customer ledger entry' using errcode='22023'; end if;
 select * into v_customer from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active for update;
 if not found then raise exception 'Customer not found' using errcode='P0002'; end if;
 select coalesce(sum(amount_paise),0) into v_outstanding from public.billing_customer_ledger where restaurant_id=p_restaurant_id and customer_id=p_customer_id;
 if p_entry_type='charge' and v_outstanding+p_amount_paise>v_customer.credit_limit_paise then raise exception 'Customer credit limit would be exceeded' using errcode='22023'; end if;
 insert into public.billing_customer_ledger(restaurant_id,customer_id,entry_type,amount_paise,reference,description,created_by)
 values(p_restaurant_id,p_customer_id,p_entry_type,case when p_entry_type in ('charge') then p_amount_paise else -p_amount_paise end,left(coalesce(p_reference,''),160),left(coalesce(p_description,''),500),v_user) returning id into v_entry;
 select coalesce(sum(amount_paise),0) into v_outstanding from public.billing_customer_ledger where restaurant_id=p_restaurant_id and customer_id=p_customer_id;
 return jsonb_build_object('entry_id',v_entry,'outstanding_paise',v_outstanding,'credit_limit_paise',v_customer.credit_limit_paise,'available_credit_paise',greatest(0,v_customer.credit_limit_paise-v_outstanding));
end $$;
revoke all on function public.record_billing_customer_credit(uuid,uuid,bigint,text,text,text) from public,anon;
grant execute on function public.record_billing_customer_credit(uuid,uuid,bigint,text,text,text) to authenticated;

create or replace function public.adjust_billing_customer_wallet(
 p_restaurant_id uuid,p_customer_id uuid,p_amount_paise bigint,p_type text,p_reference text
) returns bigint language plpgsql security definer set search_path='' as $$
declare v_customer public.billing_customers%rowtype;v_new bigint;v_user uuid:=auth.uid();
begin
 if v_user is null or not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_amount_paise is null or p_amount_paise<=0 or p_type not in ('top_up','payment','refund','adjustment') then raise exception 'Invalid wallet transaction' using errcode='22023'; end if;
 select * into v_customer from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active for update;
 if not found then raise exception 'Customer not found' using errcode='P0002'; end if;
 v_new:=v_customer.wallet_balance_paise+case when p_type in ('top_up','refund') then p_amount_paise else -p_amount_paise end;
 if v_new<0 then raise exception 'Insufficient wallet balance' using errcode='22023'; end if;
 update public.billing_customers set wallet_balance_paise=v_new,updated_at=now() where id=p_customer_id and restaurant_id=p_restaurant_id;
 insert into public.billing_customer_wallet_transactions(restaurant_id,customer_id,amount_paise,transaction_type,reference,created_by)
 values(p_restaurant_id,p_customer_id,case when p_type in ('top_up','refund') then p_amount_paise else -p_amount_paise end,p_type,left(coalesce(p_reference,''),160),v_user);
 return v_new;
end $$;
revoke all on function public.adjust_billing_customer_wallet(uuid,uuid,bigint,text,text) from public,anon;
grant execute on function public.adjust_billing_customer_wallet(uuid,uuid,bigint,text,text) to authenticated;

create or replace function public.adjust_billing_customer_loyalty(
 p_restaurant_id uuid,p_customer_id uuid,p_points bigint,p_type text,p_reference text
) returns bigint language plpgsql security definer set search_path='' as $$
declare v_customer public.billing_customers%rowtype;v_new bigint;v_user uuid:=auth.uid();
begin
 if v_user is null or not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_points is null or p_points<=0 or p_type not in ('earn','redeem','adjustment','expire') then raise exception 'Invalid loyalty transaction' using errcode='22023'; end if;
 select * into v_customer from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active for update;
 if not found then raise exception 'Customer not found' using errcode='P0002'; end if;
 v_new:=v_customer.loyalty_points+case when p_type='earn' then p_points else -p_points end;
 if v_new<0 then raise exception 'Insufficient loyalty points' using errcode='22023'; end if;
 update public.billing_customers set loyalty_points=v_new,updated_at=now() where id=p_customer_id and restaurant_id=p_restaurant_id;
 insert into public.billing_loyalty_transactions(restaurant_id,customer_id,points,transaction_type,reference,created_by)
 values(p_restaurant_id,p_customer_id,case when p_type='earn' then p_points else -p_points end,p_type,left(coalesce(p_reference,''),160),v_user);
 return v_new;
end $$;
revoke all on function public.adjust_billing_customer_loyalty(uuid,uuid,bigint,text,text) from public,anon;
grant execute on function public.adjust_billing_customer_loyalty(uuid,uuid,bigint,text,text) to authenticated;

commit;
notify pgrst

   or coalesce(v_item->>'price_paise','') !~ '^[0-9]{1,9} using errcode='22023'; end if;
 end loop;
 if p_table_id is not null and not exists(select 1 from public.dining_tables where id=p_table_id and restaurant_id=p_restaurant_id) then raise exception 'Table not found' using errcode='P0002'; end if;
 if p_customer_id is not null and not exists(select 1 from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active) then raise exception 'Customer not found' using errcode='P0002'; end if;
 insert into public.billing_saved_bills(id,restaurant_id,created_by,customer_id,bill_name,order_type,table_id,customer_name,customer_phone,notes,items,state,updated_at)
 values(v_id,p_restaurant_id,v_user,p_customer_id,left(coalesce(nullif(trim(p_bill_name),''),'Held bill'),120),p_order_type,p_table_id,left(coalesce(p_customer_name,''),120),left(coalesce(p_customer_phone,''),20),left(coalesce(p_notes,''),1000),p_items,p_state,now())
 on conflict(id) do update set customer_id=excluded.customer_id,bill_name=excluded.bill_name,order_type=excluded.order_type,table_id=excluded.table_id,customer_name=excluded.customer_name,customer_phone=excluded.customer_phone,notes=excluded.notes,items=excluded.items,state=excluded.state,updated_at=now()
 where billing_saved_bills.restaurant_id=p_restaurant_id and billing_saved_bills.created_by=v_user;
 if not found then raise exception 'Saved bill not found or not owned by this cashier' using errcode='42501'; end if;
 return v_id;
end $$;
revoke all on function public.save_billing_bill(uuid,uuid,text,text,uuid,uuid,text,text,text,jsonb,text) from public,anon;
grant execute on function public.save_billing_bill(uuid,uuid,text,text,uuid,uuid,text,text,text,jsonb,text) to authenticated;

create or replace function public.transfer_billing_order(p_restaurant_id uuid,p_order_id uuid,p_target_table_id uuid,p_target_cashier_id uuid default null)
returns void language plpgsql security definer set search_path='' as $$
declare v_order public.restaurant_orders%rowtype;
begin
 if auth.uid() is null then raise exception 'Authentication required' using errcode='28000'; end if;
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then raise exception 'Manager approval required to transfer bills' using errcode='42501'; end if;
 select * into v_order from public.restaurant_orders where id=p_order_id and restaurant_id=p_restaurant_id for update;
 if not found or v_order.status in ('completed','cancelled','voided') then raise exception 'Only open orders can be transferred' using errcode='55000'; end if;
 if p_target_table_id is not null and not exists(select 1 from public.dining_tables where id=p_target_table_id and restaurant_id=p_restaurant_id and status in ('available','occupied')) then raise exception 'Target table is unavailable' using errcode='55000'; end if;
 if p_target_cashier_id is not null and not exists(select 1 from public.restaurant_memberships where restaurant_id=p_restaurant_id and user_id=p_target_cashier_id and status='active' and role in ('owner','manager','cashier')) then raise exception 'Target cashier is not an active billing user' using errcode='22023'; end if;
 update public.restaurant_orders set table_id=p_target_table_id,cashier_user_id=coalesce(p_target_cashier_id,cashier_user_id),updated_at=now()
 where id=p_order_id and restaurant_id=p_restaurant_id;
 if p_target_table_id is not null then update public.dining_tables set status='occupied',updated_at=now() where id=p_target_table_id and restaurant_id=p_restaurant_id; end if;
end $$;
revoke all on function public.transfer_billing_order(uuid,uuid,uuid,uuid) from public,anon;
grant execute on function public.transfer_billing_order(uuid,uuid,uuid,uuid) to authenticated;

create or replace function public.set_billing_order_customer(p_restaurant_id uuid,p_order_id uuid,p_customer_id uuid,p_customer_name text,p_customer_phone text)
returns void language plpgsql security definer set search_path='' as $$
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if not exists(select 1 from public.restaurant_orders where id=p_order_id and restaurant_id=p_restaurant_id and status not in ('completed','cancelled','voided')) then raise exception 'Only open orders can be changed' using errcode='55000'; end if;
 if p_customer_id is not null and not exists(select 1 from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active) then raise exception 'Customer not found' using errcode='P0002'; end if;
 update public.restaurant_orders set customer_id=p_customer_id,customer_name=left(coalesce(p_customer_name,''),120),customer_phone=left(coalesce(p_customer_phone,''),20),updated_at=now()
 where id=p_order_id and restaurant_id=p_restaurant_id;
end $$;
revoke all on function public.set_billing_order_customer(uuid,uuid,uuid,text,text) from public,anon;
grant execute on function public.set_billing_order_customer(uuid,uuid,uuid,text,text) to authenticated;


create or replace function public.update_billing_order_item(
 p_restaurant_id uuid,p_order_item_id uuid,p_quantity integer,p_special_instructions text,p_cancel boolean default false
) returns void language plpgsql security definer set search_path='' as $$
declare v_order_id uuid; v_status text;
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 select order_id,status into v_order_id,v_status from public.restaurant_order_items
 where id=p_order_item_id and restaurant_id=p_restaurant_id for update;
 if not found then raise exception 'Order item not found' using errcode='P0002'; end if;
 if not exists(select 1 from public.restaurant_orders where id=v_order_id and restaurant_id=p_restaurant_id and status not in ('completed','cancelled','voided')) then raise exception 'Only open orders can be edited' using errcode='55000'; end if;
 if p_cancel then
  update public.restaurant_order_items set status='cancelled',updated_at=now() where id=p_order_item_id and restaurant_id=p_restaurant_id;
 elsif p_quantity between 1 and 999 then
  update public.restaurant_order_items set quantity=p_quantity,special_instructions=left(coalesce(p_special_instructions,''),500),updated_at=now()
   where id=p_order_item_id and restaurant_id=p_restaurant_id;
 else raise exception 'Quantity must be between 1 and 999' using errcode='22023';
 end if;
 update public.restaurant_orders set subtotal_paise=(select coalesce(sum(quantity*unit_price_paise),0)::integer from public.restaurant_order_items where restaurant_id=p_restaurant_id and order_id=v_order_id and status<>'cancelled'),updated_at=now()
 where id=v_order_id and restaurant_id=p_restaurant_id;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,v_order_id,'new','Main');
end $$;
revoke all on function public.update_billing_order_item(uuid,uuid,integer,text,boolean) from public,anon;
grant execute on function public.update_billing_order_item(uuid,uuid,integer,text,boolean) to authenticated;

create or replace function public.cancel_billing_order(p_restaurant_id uuid,p_order_id uuid,p_reason text)
returns void language plpgsql security definer set search_path='' as $$
declare v_table uuid;
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 select table_id into v_table from public.restaurant_orders where id=p_order_id and restaurant_id=p_restaurant_id and status not in ('completed','cancelled','voided') for update;
 if not found then raise exception 'Order cannot be cancelled' using errcode='55000'; end if;
 update public.restaurant_order_items set status='cancelled',updated_at=now() where restaurant_id=p_restaurant_id and order_id=p_order_id and status<>'cancelled';
 update public.kitchen_tickets set status='cancelled',updated_at=now() where restaurant_id=p_restaurant_id and order_id=p_order_id;
 update public.restaurant_orders set status='cancelled',notes=concat_ws(E'\\n',nullif(notes,''),'Cancellation: '||left(coalesce(p_reason,'No reason supplied'),300)),updated_at=now()
 where id=p_order_id and restaurant_id=p_restaurant_id;
 if v_table is not null and not exists(select 1 from public.restaurant_orders where restaurant_id=p_restaurant_id and table_id=v_table and id<>p_order_id and status not in ('completed','cancelled','voided')) then
  update public.dining_tables set status='available',updated_at=now() where id=v_table and restaurant_id=p_restaurant_id;
 end if;
end $$;
revoke all on function public.cancel_billing_order(uuid,uuid,text) from public,anon;
grant execute on function public.cancel_billing_order(uuid,uuid,text) to authenticated;

create or replace function public.merge_billing_orders(p_restaurant_id uuid,p_target_order_id uuid,p_source_order_id uuid)
returns void language plpgsql security definer set search_path='' as $$
declare v_target public.restaurant_orders%rowtype; v_source public.restaurant_orders%rowtype;
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then raise exception 'Manager approval required to merge bills' using errcode='42501'; end if;
 if p_target_order_id=p_source_order_id then raise exception 'Choose two different bills' using errcode='22023'; end if;
 select * into v_target from public.restaurant_orders where id=p_target_order_id and restaurant_id=p_restaurant_id for update;
 select * into v_source from public.restaurant_orders where id=p_source_order_id and restaurant_id=p_restaurant_id for update;
 if v_target.id is null or v_source.id is null or v_target.status in ('completed','cancelled','voided') or v_source.status in ('completed','cancelled','voided') then raise exception 'Only open bills can be merged' using errcode='55000'; end if;
 update public.restaurant_order_items set order_id=p_target_order_id,updated_at=now() where restaurant_id=p_restaurant_id and order_id=p_source_order_id;
 update public.kitchen_tickets set status='cancelled',updated_at=now() where restaurant_id=p_restaurant_id and order_id=p_source_order_id;
 update public.restaurant_orders set status='cancelled',notes=concat_ws(E'\\n',nullif(notes,''),'Merged into order '||v_target.order_number),updated_at=now()
 where id=p_source_order_id and restaurant_id=p_restaurant_id;
 update public.restaurant_orders set subtotal_paise=(select coalesce(sum(quantity*unit_price_paise),0)::integer from public.restaurant_order_items where restaurant_id=p_restaurant_id and order_id=p_target_order_id and status<>'cancelled'),updated_at=now()
 where id=p_target_order_id and restaurant_id=p_restaurant_id;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,p_target_order_id,'new','Main');
end $$;
revoke all on function public.merge_billing_orders(uuid,uuid,uuid) from public,anon;
grant execute on function public.merge_billing_orders(uuid,uuid,uuid) to authenticated;

create or replace function public.reopen_billing_order(p_restaurant_id uuid,p_order_id uuid)
returns void language plpgsql security definer set search_path='' as $$
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then raise exception 'Only an owner or manager may reopen a bill' using errcode='42501'; end if;
 perform 1 from public.restaurant_orders where id=p_order_id and restaurant_id=p_restaurant_id and status='completed' for update;
 if not found then raise exception 'Only completed bills can be reopened' using errcode='55000'; end if;
 if exists(select 1 from public.payment_transactions where restaurant_id=p_restaurant_id and order_id=p_order_id and status in ('paid','partially_refunded')) then
  raise exception 'This bill has recorded payments. Process a controlled refund or adjustment before reopening.' using errcode='55000';
 end if;
 update public.restaurant_orders set status='submitted',updated_at=now() where id=p_order_id and restaurant_id=p_restaurant_id;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,p_order_id,'new','Main');
end $$;
revoke all on function public.reopen_billing_order(uuid,uuid) from public,anon;
grant execute on function public.reopen_billing_order(uuid,uuid) to authenticated;

create or replace function public.split_billing_order(p_restaurant_id uuid,p_source_order_id uuid,p_item_quantities jsonb)
returns uuid language plpgsql security definer set search_path='' as $$
declare v_source public.restaurant_orders%rowtype; v_new uuid; v_line record; v_item public.restaurant_order_items%rowtype; v_quantity integer; v_sub bigint:=0;
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then raise exception 'Manager approval required to split bills' using errcode='42501'; end if;
 if jsonb_typeof(p_item_quantities)<>'array' or jsonb_array_length(p_item_quantities)=0 then raise exception 'Select items to move to the new bill' using errcode='22023'; end if;
 select * into v_source from public.restaurant_orders where id=p_source_order_id and restaurant_id=p_restaurant_id for update;
 if not found or v_source.status in ('completed','cancelled','voided') then raise exception 'Only open bills can be split' using errcode='55000'; end if;
 insert into public.restaurant_orders(restaurant_id,table_id,source,status,guest_count,customer_name,customer_id,customer_phone,notes,subtotal_paise,discount_paise,tax_paise,total_paise,tax_mode,tax_rate,created_by,assigned_to,order_type)
 values(v_source.restaurant_id,v_source.table_id,v_source.source,'submitted',v_source.guest_count,v_source.customer_name,v_source.customer_id,v_source.customer_phone,'Split from order '||v_source.order_number,0,0,0,0,'none',0,auth.uid(),v_source.assigned_to,v_source.order_type)
 returning id into v_new;
 for v_line in select value from jsonb_array_elements(p_item_quantities) loop
  if coalesce(v_line.value->>'item_id','') !~* '^[0-9a-f-]{36}
 or coalesce(v_line.value->>'quantity','') !~ '^[1-9][0-9]{0,2}$' then
 then raise exception 'Invalid split item' using errcode='22023'; end if;
  v_quantity:=(v_line.value->>'quantity')::integer;
  select * into v_item from public.restaurant_order_items where id=(v_line.value->>'item_id')::uuid and restaurant_id=p_restaurant_id and order_id=p_source_order_id and status<>'cancelled' for update;
  if not found or v_quantity>v_item.quantity then raise exception 'Split quantity exceeds the remaining item quantity' using errcode='22023'; end if;
  insert into public.restaurant_order_items(restaurant_id,order_id,menu_item_id,item_name,quantity,unit_price_paise,options,special_instructions,status)
  values(p_restaurant_id,v_new,v_item.menu_item_id,v_item.item_name,v_quantity,v_item.unit_price_paise,v_item.options,v_item.special_instructions,'pending');
  if v_quantity=v_item.quantity then update public.restaurant_order_items set status='cancelled',updated_at=now() where id=v_item.id and restaurant_id=p_restaurant_id;
  else update public.restaurant_order_items set quantity=quantity-v_quantity,updated_at=now() where id=v_item.id and restaurant_id=p_restaurant_id; end if;
 end loop;
 select coalesce(sum(quantity*unit_price_paise),0)::bigint into v_sub from public.restaurant_order_items where restaurant_id=p_restaurant_id and order_id=v_new and status<>'cancelled';
 if v_sub=0 then raise exception 'No billable items were split' using errcode='22023'; end if;
 update public.restaurant_orders set subtotal_paise=v_sub::integer,total_paise=v_sub::integer where id=v_new and restaurant_id=p_restaurant_id;
 update public.restaurant_orders set subtotal_paise=(select coalesce(sum(quantity*unit_price_paise),0)::integer from public.restaurant_order_items where restaurant_id=p_restaurant_id and order_id=p_source_order_id and status<>'cancelled'),updated_at=now()
 where id=p_source_order_id and restaurant_id=p_restaurant_id;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,v_new,'new','Main');
 return v_new;
end $$;
revoke all on function public.split_billing_order(uuid,uuid,jsonb) from public,anon;
grant execute on function public.split_billing_order(uuid,uuid,jsonb) to authenticated;


create table if not exists public.billing_order_idempotency (
 restaurant_id uuid not null references public.restaurants(id) on delete restrict,
 idempotency_key text not null check(char_length(idempotency_key) between 8 and 160),
 order_id uuid not null,
 operation text not null check(operation in ('create','add_items')),
 created_at timestamptz not null default now(),
 primary key(restaurant_id,idempotency_key),
 foreign key(restaurant_id,order_id) references public.restaurant_orders(restaurant_id,id) on delete restrict
);
alter table public.billing_order_idempotency enable row level security;
revoke all on public.billing_order_idempotency from public,anon,authenticated;

create unique index if not exists restaurant_orders_billing_reference_uidx
 on public.restaurant_orders(restaurant_id,billing_reference) where billing_reference is not null;

create or replace function public.create_billing_order(
 p_restaurant_id uuid,p_order_type text,p_table_id uuid,p_customer_id uuid,
 p_customer_name text,p_customer_phone text,p_notes text,p_items jsonb,p_idempotency_key text
) returns uuid language plpgsql security definer set search_path='' as $$
declare v_user uuid:=auth.uid();v_order uuid;v_item jsonb;v_menu public.menu_items%rowtype;v_qty integer;v_sub bigint:=0;v_source text;
begin
 if v_user is null then raise exception 'Authentication required' using errcode='28000'; end if;
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_order_type not in ('dine_in','delivery','takeaway','counter') then raise exception 'Invalid order type' using errcode='22023'; end if;
 if p_idempotency_key is null or char_length(p_idempotency_key) not between 8 and 160 then raise exception 'A valid order reference is required' using errcode='22023'; end if;
 select order_id into v_order from public.billing_order_idempotency where restaurant_id=p_restaurant_id and idempotency_key=p_idempotency_key;
 if v_order is not null then return v_order; end if;
 if p_order_type='dine_in' then
  if p_table_id is null or not exists(select 1 from public.dining_tables where id=p_table_id and restaurant_id=p_restaurant_id and status='available') then raise exception 'Select an available table for dine-in' using errcode='55000'; end if;
 elsif p_table_id is not null then raise exception 'Only dine-in orders can use a table' using errcode='22023'; end if;
 if p_customer_id is not null and not exists(select 1 from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active) then raise exception 'Customer not found' using errcode='P0002'; end if;
 if jsonb_typeof(p_items)<>'array' or jsonb_array_length(p_items) not between 1 and 100 then raise exception 'Add one or more valid items' using errcode='22023'; end if;
 for v_item in select value from jsonb_array_elements(p_items) loop
  if coalesce(v_item->>'menu_item_id','') !~* '^[0-9a-f-]{36}
 or coalesce(v_item->>'quantity','') !~ '^[1-9][0-9]{0,2}$' then
 then raise exception 'Invalid order item or quantity' using errcode='22023'; end if;
  v_qty:=(v_item->>'quantity')::integer;
  select * into v_menu from public.menu_items where id=(v_item->>'menu_item_id')::uuid and restaurant_id=p_restaurant_id and is_available=true;
  if not found then raise exception 'A selected menu item is unavailable' using errcode='55000'; end if;
  v_sub:=v_sub+v_menu.price_paise::bigint*v_qty;
  if v_sub>100000000 then raise exception 'Order total exceeds the allowed limit' using errcode='22003'; end if;
 end loop;
 v_source:=case p_order_type when 'delivery' then 'delivery' when 'takeaway' then 'takeaway' when 'counter' then 'counter' else 'billing' end;
 insert into public.restaurant_orders(restaurant_id,created_by,cashier_user_id,table_id,order_type,source,status,guest_count,customer_id,customer_name,customer_phone,notes,subtotal_paise,discount_paise,tax_paise,total_paise,tax_mode,tax_rate,billing_reference,submitted_at)
 values(p_restaurant_id,v_user,v_user,p_table_id,p_order_type,v_source,'submitted',1,p_customer_id,left(coalesce(p_customer_name,''),120),left(coalesce(p_customer_phone,''),20),left(coalesce(p_notes,''),1000),v_sub::integer,0,0,v_sub::integer,'none',0,p_idempotency_key,now())
 returning id into v_order;
 for v_item in select value from jsonb_array_elements(p_items) loop
  v_qty:=(v_item->>'quantity')::integer;
  select * into v_menu from public.menu_items where id=(v_item->>'menu_item_id')::uuid and restaurant_id=p_restaurant_id and is_available=true;
  insert into public.restaurant_order_items(restaurant_id,order_id,menu_item_id,item_name,quantity,unit_price_paise,options,special_instructions)
  values(p_restaurant_id,v_order,v_menu.id,v_menu.name,v_qty,v_menu.price_paise,'[]'::jsonb,left(coalesce(v_item->>'special_instructions',''),500));
 end loop;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,v_order,'new','Main');
 if p_table_id is not null then update public.dining_tables set status='occupied',updated_at=now() where id=p_table_id and restaurant_id=p_restaurant_id; end if;
 insert into public.billing_order_idempotency(restaurant_id,idempotency_key,order_id,operation) values(p_restaurant_id,p_idempotency_key,v_order,'create');
 return v_order;
exception when unique_violation then
 select order_id into v_order from public.billing_order_idempotency where restaurant_id=p_restaurant_id and idempotency_key=p_idempotency_key;
 if v_order is not null then return v_order; end if;
 raise;
end $$;
revoke all on function public.create_billing_order(uuid,text,uuid,uuid,text,text,text,jsonb,text) from public,anon;
grant execute on function public.create_billing_order(uuid,text,uuid,uuid,text,text,text,jsonb,text) to authenticated;

create or replace function public.add_items_to_billing_order(
 p_restaurant_id uuid,p_order_id uuid,p_items jsonb,p_idempotency_key text
) returns void language plpgsql security definer set search_path='' as $$
declare v_order public.restaurant_orders%rowtype;v_item jsonb;v_menu public.menu_items%rowtype;v_qty integer;
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_idempotency_key is null or char_length(p_idempotency_key) not between 8 and 160 then raise exception 'A valid update reference is required' using errcode='22023'; end if;
 select * into v_order from public.restaurant_orders where id=p_order_id and restaurant_id=p_restaurant_id for update;
 if not found or v_order.status in ('completed','cancelled','voided') then raise exception 'Only open bills can be edited' using errcode='55000'; end if;
 if exists(select 1 from public.billing_order_idempotency where restaurant_id=p_restaurant_id and idempotency_key=p_idempotency_key) then return; end if;
 if jsonb_typeof(p_items)<>'array' or jsonb_array_length(p_items) not between 1 and 100 then raise exception 'Add one or more items' using errcode='22023'; end if;
 for v_item in select value from jsonb_array_elements(p_items) loop
  if coalesce(v_item->>'menu_item_id','') !~* '^[0-9a-f-]{36}
 or coalesce(v_item->>'quantity','') !~ '^[1-9][0-9]{0,2}$' then
 then raise exception 'Invalid order item' using errcode='22023'; end if;
  v_qty:=(v_item->>'quantity')::integer;
  select * into v_menu from public.menu_items where id=(v_item->>'menu_item_id')::uuid and restaurant_id=p_restaurant_id and is_available=true;
  if not found then raise exception 'A selected menu item is unavailable' using errcode='55000'; end if;
  insert into public.restaurant_order_items(restaurant_id,order_id,menu_item_id,item_name,quantity,unit_price_paise,options,special_instructions)
  values(p_restaurant_id,p_order_id,v_menu.id,v_menu.name,v_qty,v_menu.price_paise,'[]'::jsonb,left(coalesce(v_item->>'special_instructions',''),500));
 end loop;
 update public.restaurant_orders set subtotal_paise=(select coalesce(sum(quantity*unit_price_paise),0)::integer from public.restaurant_order_items where restaurant_id=p_restaurant_id and order_id=p_order_id and status<>'cancelled'),updated_at=now()
 where id=p_order_id and restaurant_id=p_restaurant_id;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,p_order_id,'new','Main');
end $$;
revoke all on function public.add_items_to_billing_order(uuid,uuid,jsonb,text) from public,anon;
grant execute on function public.add_items_to_billing_order(uuid,uuid,jsonb,text) to authenticated;

create or replace function public.record_billing_customer_credit(
 p_restaurant_id uuid,p_customer_id uuid,p_amount_paise bigint,p_entry_type text,p_reference text,p_description text default ''
) returns jsonb language plpgsql security definer set search_path='' as $$
declare v_customer public.billing_customers%rowtype;v_outstanding bigint;v_user uuid:=auth.uid();v_entry uuid;
begin
 if v_user is null or not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_amount_paise is null or p_amount_paise<=0 or p_entry_type not in ('charge','payment','advance','refund','adjustment') then raise exception 'Invalid customer ledger entry' using errcode='22023'; end if;
 select * into v_customer from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active for update;
 if not found then raise exception 'Customer not found' using errcode='P0002'; end if;
 select coalesce(sum(amount_paise),0) into v_outstanding from public.billing_customer_ledger where restaurant_id=p_restaurant_id and customer_id=p_customer_id;
 if p_entry_type='charge' and v_outstanding+p_amount_paise>v_customer.credit_limit_paise then raise exception 'Customer credit limit would be exceeded' using errcode='22023'; end if;
 insert into public.billing_customer_ledger(restaurant_id,customer_id,entry_type,amount_paise,reference,description,created_by)
 values(p_restaurant_id,p_customer_id,p_entry_type,case when p_entry_type in ('charge') then p_amount_paise else -p_amount_paise end,left(coalesce(p_reference,''),160),left(coalesce(p_description,''),500),v_user) returning id into v_entry;
 select coalesce(sum(amount_paise),0) into v_outstanding from public.billing_customer_ledger where restaurant_id=p_restaurant_id and customer_id=p_customer_id;
 return jsonb_build_object('entry_id',v_entry,'outstanding_paise',v_outstanding,'credit_limit_paise',v_customer.credit_limit_paise,'available_credit_paise',greatest(0,v_customer.credit_limit_paise-v_outstanding));
end $$;
revoke all on function public.record_billing_customer_credit(uuid,uuid,bigint,text,text,text) from public,anon;
grant execute on function public.record_billing_customer_credit(uuid,uuid,bigint,text,text,text) to authenticated;

create or replace function public.adjust_billing_customer_wallet(
 p_restaurant_id uuid,p_customer_id uuid,p_amount_paise bigint,p_type text,p_reference text
) returns bigint language plpgsql security definer set search_path='' as $$
declare v_customer public.billing_customers%rowtype;v_new bigint;v_user uuid:=auth.uid();
begin
 if v_user is null or not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_amount_paise is null or p_amount_paise<=0 or p_type not in ('top_up','payment','refund','adjustment') then raise exception 'Invalid wallet transaction' using errcode='22023'; end if;
 select * into v_customer from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active for update;
 if not found then raise exception 'Customer not found' using errcode='P0002'; end if;
 v_new:=v_customer.wallet_balance_paise+case when p_type in ('top_up','refund') then p_amount_paise else -p_amount_paise end;
 if v_new<0 then raise exception 'Insufficient wallet balance' using errcode='22023'; end if;
 update public.billing_customers set wallet_balance_paise=v_new,updated_at=now() where id=p_customer_id and restaurant_id=p_restaurant_id;
 insert into public.billing_customer_wallet_transactions(restaurant_id,customer_id,amount_paise,transaction_type,reference,created_by)
 values(p_restaurant_id,p_customer_id,case when p_type in ('top_up','refund') then p_amount_paise else -p_amount_paise end,p_type,left(coalesce(p_reference,''),160),v_user);
 return v_new;
end $$;
revoke all on function public.adjust_billing_customer_wallet(uuid,uuid,bigint,text,text) from public,anon;
grant execute on function public.adjust_billing_customer_wallet(uuid,uuid,bigint,text,text) to authenticated;

create or replace function public.adjust_billing_customer_loyalty(
 p_restaurant_id uuid,p_customer_id uuid,p_points bigint,p_type text,p_reference text
) returns bigint language plpgsql security definer set search_path='' as $$
declare v_customer public.billing_customers%rowtype;v_new bigint;v_user uuid:=auth.uid();
begin
 if v_user is null or not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_points is null or p_points<=0 or p_type not in ('earn','redeem','adjustment','expire') then raise exception 'Invalid loyalty transaction' using errcode='22023'; end if;
 select * into v_customer from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active for update;
 if not found then raise exception 'Customer not found' using errcode='P0002'; end if;
 v_new:=v_customer.loyalty_points+case when p_type='earn' then p_points else -p_points end;
 if v_new<0 then raise exception 'Insufficient loyalty points' using errcode='22023'; end if;
 update public.billing_customers set loyalty_points=v_new,updated_at=now() where id=p_customer_id and restaurant_id=p_restaurant_id;
 insert into public.billing_loyalty_transactions(restaurant_id,customer_id,points,transaction_type,reference,created_by)
 values(p_restaurant_id,p_customer_id,case when p_type='earn' then p_points else -p_points end,p_type,left(coalesce(p_reference,''),160),v_user);
 return v_new;
end $$;
revoke all on function public.adjust_billing_customer_loyalty(uuid,uuid,bigint,text,text) from public,anon;
grant execute on function public.adjust_billing_customer_loyalty(uuid,uuid,bigint,text,text) to authenticated;

commit;
notify pgrst
 then raise exception 'Invalid saved bill line' using errcode='22023'; end if;
 end loop;
 if p_table_id is not null and not exists(select 1 from public.dining_tables where id=p_table_id and restaurant_id=p_restaurant_id) then raise exception 'Table not found' using errcode='P0002'; end if;
 if p_customer_id is not null and not exists(select 1 from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active) then raise exception 'Customer not found' using errcode='P0002'; end if;
 insert into public.billing_saved_bills(id,restaurant_id,created_by,customer_id,bill_name,order_type,table_id,customer_name,customer_phone,notes,items,state,updated_at)
 values(v_id,p_restaurant_id,v_user,p_customer_id,left(coalesce(nullif(trim(p_bill_name),''),'Held bill'),120),p_order_type,p_table_id,left(coalesce(p_customer_name,''),120),left(coalesce(p_customer_phone,''),20),left(coalesce(p_notes,''),1000),p_items,p_state,now())
 on conflict(id) do update set customer_id=excluded.customer_id,bill_name=excluded.bill_name,order_type=excluded.order_type,table_id=excluded.table_id,customer_name=excluded.customer_name,customer_phone=excluded.customer_phone,notes=excluded.notes,items=excluded.items,state=excluded.state,updated_at=now()
 where billing_saved_bills.restaurant_id=p_restaurant_id and billing_saved_bills.created_by=v_user;
 if not found then raise exception 'Saved bill not found or not owned by this cashier' using errcode='42501'; end if;
 return v_id;
end $$;
revoke all on function public.save_billing_bill(uuid,uuid,text,text,uuid,uuid,text,text,text,jsonb,text) from public,anon;
grant execute on function public.save_billing_bill(uuid,uuid,text,text,uuid,uuid,text,text,text,jsonb,text) to authenticated;

create or replace function public.transfer_billing_order(p_restaurant_id uuid,p_order_id uuid,p_target_table_id uuid,p_target_cashier_id uuid default null)
returns void language plpgsql security definer set search_path='' as $$
declare v_order public.restaurant_orders%rowtype;
begin
 if auth.uid() is null then raise exception 'Authentication required' using errcode='28000'; end if;
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then raise exception 'Manager approval required to transfer bills' using errcode='42501'; end if;
 select * into v_order from public.restaurant_orders where id=p_order_id and restaurant_id=p_restaurant_id for update;
 if not found or v_order.status in ('completed','cancelled','voided') then raise exception 'Only open orders can be transferred' using errcode='55000'; end if;
 if p_target_table_id is not null and not exists(select 1 from public.dining_tables where id=p_target_table_id and restaurant_id=p_restaurant_id and status in ('available','occupied')) then raise exception 'Target table is unavailable' using errcode='55000'; end if;
 if p_target_cashier_id is not null and not exists(select 1 from public.restaurant_memberships where restaurant_id=p_restaurant_id and user_id=p_target_cashier_id and status='active' and role in ('owner','manager','cashier')) then raise exception 'Target cashier is not an active billing user' using errcode='22023'; end if;
 update public.restaurant_orders set table_id=p_target_table_id,cashier_user_id=coalesce(p_target_cashier_id,cashier_user_id),updated_at=now()
 where id=p_order_id and restaurant_id=p_restaurant_id;
 if p_target_table_id is not null then update public.dining_tables set status='occupied',updated_at=now() where id=p_target_table_id and restaurant_id=p_restaurant_id; end if;
end $$;
revoke all on function public.transfer_billing_order(uuid,uuid,uuid,uuid) from public,anon;
grant execute on function public.transfer_billing_order(uuid,uuid,uuid,uuid) to authenticated;

create or replace function public.set_billing_order_customer(p_restaurant_id uuid,p_order_id uuid,p_customer_id uuid,p_customer_name text,p_customer_phone text)
returns void language plpgsql security definer set search_path='' as $$
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if not exists(select 1 from public.restaurant_orders where id=p_order_id and restaurant_id=p_restaurant_id and status not in ('completed','cancelled','voided')) then raise exception 'Only open orders can be changed' using errcode='55000'; end if;
 if p_customer_id is not null and not exists(select 1 from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active) then raise exception 'Customer not found' using errcode='P0002'; end if;
 update public.restaurant_orders set customer_id=p_customer_id,customer_name=left(coalesce(p_customer_name,''),120),customer_phone=left(coalesce(p_customer_phone,''),20),updated_at=now()
 where id=p_order_id and restaurant_id=p_restaurant_id;
end $$;
revoke all on function public.set_billing_order_customer(uuid,uuid,uuid,text,text) from public,anon;
grant execute on function public.set_billing_order_customer(uuid,uuid,uuid,text,text) to authenticated;


create or replace function public.update_billing_order_item(
 p_restaurant_id uuid,p_order_item_id uuid,p_quantity integer,p_special_instructions text,p_cancel boolean default false
) returns void language plpgsql security definer set search_path='' as $$
declare v_order_id uuid; v_status text;
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 select order_id,status into v_order_id,v_status from public.restaurant_order_items
 where id=p_order_item_id and restaurant_id=p_restaurant_id for update;
 if not found then raise exception 'Order item not found' using errcode='P0002'; end if;
 if not exists(select 1 from public.restaurant_orders where id=v_order_id and restaurant_id=p_restaurant_id and status not in ('completed','cancelled','voided')) then raise exception 'Only open orders can be edited' using errcode='55000'; end if;
 if p_cancel then
  update public.restaurant_order_items set status='cancelled',updated_at=now() where id=p_order_item_id and restaurant_id=p_restaurant_id;
 elsif p_quantity between 1 and 999 then
  update public.restaurant_order_items set quantity=p_quantity,special_instructions=left(coalesce(p_special_instructions,''),500),updated_at=now()
   where id=p_order_item_id and restaurant_id=p_restaurant_id;
 else raise exception 'Quantity must be between 1 and 999' using errcode='22023';
 end if;
 update public.restaurant_orders set subtotal_paise=(select coalesce(sum(quantity*unit_price_paise),0)::integer from public.restaurant_order_items where restaurant_id=p_restaurant_id and order_id=v_order_id and status<>'cancelled'),updated_at=now()
 where id=v_order_id and restaurant_id=p_restaurant_id;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,v_order_id,'new','Main');
end $$;
revoke all on function public.update_billing_order_item(uuid,uuid,integer,text,boolean) from public,anon;
grant execute on function public.update_billing_order_item(uuid,uuid,integer,text,boolean) to authenticated;

create or replace function public.cancel_billing_order(p_restaurant_id uuid,p_order_id uuid,p_reason text)
returns void language plpgsql security definer set search_path='' as $$
declare v_table uuid;
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 select table_id into v_table from public.restaurant_orders where id=p_order_id and restaurant_id=p_restaurant_id and status not in ('completed','cancelled','voided') for update;
 if not found then raise exception 'Order cannot be cancelled' using errcode='55000'; end if;
 update public.restaurant_order_items set status='cancelled',updated_at=now() where restaurant_id=p_restaurant_id and order_id=p_order_id and status<>'cancelled';
 update public.kitchen_tickets set status='cancelled',updated_at=now() where restaurant_id=p_restaurant_id and order_id=p_order_id;
 update public.restaurant_orders set status='cancelled',notes=concat_ws(E'\\n',nullif(notes,''),'Cancellation: '||left(coalesce(p_reason,'No reason supplied'),300)),updated_at=now()
 where id=p_order_id and restaurant_id=p_restaurant_id;
 if v_table is not null and not exists(select 1 from public.restaurant_orders where restaurant_id=p_restaurant_id and table_id=v_table and id<>p_order_id and status not in ('completed','cancelled','voided')) then
  update public.dining_tables set status='available',updated_at=now() where id=v_table and restaurant_id=p_restaurant_id;
 end if;
end $$;
revoke all on function public.cancel_billing_order(uuid,uuid,text) from public,anon;
grant execute on function public.cancel_billing_order(uuid,uuid,text) to authenticated;

create or replace function public.merge_billing_orders(p_restaurant_id uuid,p_target_order_id uuid,p_source_order_id uuid)
returns void language plpgsql security definer set search_path='' as $$
declare v_target public.restaurant_orders%rowtype; v_source public.restaurant_orders%rowtype;
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then raise exception 'Manager approval required to merge bills' using errcode='42501'; end if;
 if p_target_order_id=p_source_order_id then raise exception 'Choose two different bills' using errcode='22023'; end if;
 select * into v_target from public.restaurant_orders where id=p_target_order_id and restaurant_id=p_restaurant_id for update;
 select * into v_source from public.restaurant_orders where id=p_source_order_id and restaurant_id=p_restaurant_id for update;
 if v_target.id is null or v_source.id is null or v_target.status in ('completed','cancelled','voided') or v_source.status in ('completed','cancelled','voided') then raise exception 'Only open bills can be merged' using errcode='55000'; end if;
 update public.restaurant_order_items set order_id=p_target_order_id,updated_at=now() where restaurant_id=p_restaurant_id and order_id=p_source_order_id;
 update public.kitchen_tickets set status='cancelled',updated_at=now() where restaurant_id=p_restaurant_id and order_id=p_source_order_id;
 update public.restaurant_orders set status='cancelled',notes=concat_ws(E'\\n',nullif(notes,''),'Merged into order '||v_target.order_number),updated_at=now()
 where id=p_source_order_id and restaurant_id=p_restaurant_id;
 update public.restaurant_orders set subtotal_paise=(select coalesce(sum(quantity*unit_price_paise),0)::integer from public.restaurant_order_items where restaurant_id=p_restaurant_id and order_id=p_target_order_id and status<>'cancelled'),updated_at=now()
 where id=p_target_order_id and restaurant_id=p_restaurant_id;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,p_target_order_id,'new','Main');
end $$;
revoke all on function public.merge_billing_orders(uuid,uuid,uuid) from public,anon;
grant execute on function public.merge_billing_orders(uuid,uuid,uuid) to authenticated;

create or replace function public.reopen_billing_order(p_restaurant_id uuid,p_order_id uuid)
returns void language plpgsql security definer set search_path='' as $$
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then raise exception 'Only an owner or manager may reopen a bill' using errcode='42501'; end if;
 perform 1 from public.restaurant_orders where id=p_order_id and restaurant_id=p_restaurant_id and status='completed' for update;
 if not found then raise exception 'Only completed bills can be reopened' using errcode='55000'; end if;
 if exists(select 1 from public.payment_transactions where restaurant_id=p_restaurant_id and order_id=p_order_id and status in ('paid','partially_refunded')) then
  raise exception 'This bill has recorded payments. Process a controlled refund or adjustment before reopening.' using errcode='55000';
 end if;
 update public.restaurant_orders set status='submitted',updated_at=now() where id=p_order_id and restaurant_id=p_restaurant_id;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,p_order_id,'new','Main');
end $$;
revoke all on function public.reopen_billing_order(uuid,uuid) from public,anon;
grant execute on function public.reopen_billing_order(uuid,uuid) to authenticated;

create or replace function public.split_billing_order(p_restaurant_id uuid,p_source_order_id uuid,p_item_quantities jsonb)
returns uuid language plpgsql security definer set search_path='' as $$
declare v_source public.restaurant_orders%rowtype; v_new uuid; v_line record; v_item public.restaurant_order_items%rowtype; v_quantity integer; v_sub bigint:=0;
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then raise exception 'Manager approval required to split bills' using errcode='42501'; end if;
 if jsonb_typeof(p_item_quantities)<>'array' or jsonb_array_length(p_item_quantities)=0 then raise exception 'Select items to move to the new bill' using errcode='22023'; end if;
 select * into v_source from public.restaurant_orders where id=p_source_order_id and restaurant_id=p_restaurant_id for update;
 if not found or v_source.status in ('completed','cancelled','voided') then raise exception 'Only open bills can be split' using errcode='55000'; end if;
 insert into public.restaurant_orders(restaurant_id,table_id,source,status,guest_count,customer_name,customer_id,customer_phone,notes,subtotal_paise,discount_paise,tax_paise,total_paise,tax_mode,tax_rate,created_by,assigned_to,order_type)
 values(v_source.restaurant_id,v_source.table_id,v_source.source,'submitted',v_source.guest_count,v_source.customer_name,v_source.customer_id,v_source.customer_phone,'Split from order '||v_source.order_number,0,0,0,0,'none',0,auth.uid(),v_source.assigned_to,v_source.order_type)
 returning id into v_new;
 for v_line in select value from jsonb_array_elements(p_item_quantities) loop
  if coalesce(v_line.value->>'item_id','') !~* '^[0-9a-f-]{36}
 or coalesce(v_line.value->>'quantity','') !~ '^[1-9][0-9]{0,2}$' then
 then raise exception 'Invalid split item' using errcode='22023'; end if;
  v_quantity:=(v_line.value->>'quantity')::integer;
  select * into v_item from public.restaurant_order_items where id=(v_line.value->>'item_id')::uuid and restaurant_id=p_restaurant_id and order_id=p_source_order_id and status<>'cancelled' for update;
  if not found or v_quantity>v_item.quantity then raise exception 'Split quantity exceeds the remaining item quantity' using errcode='22023'; end if;
  insert into public.restaurant_order_items(restaurant_id,order_id,menu_item_id,item_name,quantity,unit_price_paise,options,special_instructions,status)
  values(p_restaurant_id,v_new,v_item.menu_item_id,v_item.item_name,v_quantity,v_item.unit_price_paise,v_item.options,v_item.special_instructions,'pending');
  if v_quantity=v_item.quantity then update public.restaurant_order_items set status='cancelled',updated_at=now() where id=v_item.id and restaurant_id=p_restaurant_id;
  else update public.restaurant_order_items set quantity=quantity-v_quantity,updated_at=now() where id=v_item.id and restaurant_id=p_restaurant_id; end if;
 end loop;
 select coalesce(sum(quantity*unit_price_paise),0)::bigint into v_sub from public.restaurant_order_items where restaurant_id=p_restaurant_id and order_id=v_new and status<>'cancelled';
 if v_sub=0 then raise exception 'No billable items were split' using errcode='22023'; end if;
 update public.restaurant_orders set subtotal_paise=v_sub::integer,total_paise=v_sub::integer where id=v_new and restaurant_id=p_restaurant_id;
 update public.restaurant_orders set subtotal_paise=(select coalesce(sum(quantity*unit_price_paise),0)::integer from public.restaurant_order_items where restaurant_id=p_restaurant_id and order_id=p_source_order_id and status<>'cancelled'),updated_at=now()
 where id=p_source_order_id and restaurant_id=p_restaurant_id;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,v_new,'new','Main');
 return v_new;
end $$;
revoke all on function public.split_billing_order(uuid,uuid,jsonb) from public,anon;
grant execute on function public.split_billing_order(uuid,uuid,jsonb) to authenticated;


create table if not exists public.billing_order_idempotency (
 restaurant_id uuid not null references public.restaurants(id) on delete restrict,
 idempotency_key text not null check(char_length(idempotency_key) between 8 and 160),
 order_id uuid not null,
 operation text not null check(operation in ('create','add_items')),
 created_at timestamptz not null default now(),
 primary key(restaurant_id,idempotency_key),
 foreign key(restaurant_id,order_id) references public.restaurant_orders(restaurant_id,id) on delete restrict
);
alter table public.billing_order_idempotency enable row level security;
revoke all on public.billing_order_idempotency from public,anon,authenticated;

create unique index if not exists restaurant_orders_billing_reference_uidx
 on public.restaurant_orders(restaurant_id,billing_reference) where billing_reference is not null;

create or replace function public.create_billing_order(
 p_restaurant_id uuid,p_order_type text,p_table_id uuid,p_customer_id uuid,
 p_customer_name text,p_customer_phone text,p_notes text,p_items jsonb,p_idempotency_key text
) returns uuid language plpgsql security definer set search_path='' as $$
declare v_user uuid:=auth.uid();v_order uuid;v_item jsonb;v_menu public.menu_items%rowtype;v_qty integer;v_sub bigint:=0;v_source text;
begin
 if v_user is null then raise exception 'Authentication required' using errcode='28000'; end if;
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_order_type not in ('dine_in','delivery','takeaway','counter') then raise exception 'Invalid order type' using errcode='22023'; end if;
 if p_idempotency_key is null or char_length(p_idempotency_key) not between 8 and 160 then raise exception 'A valid order reference is required' using errcode='22023'; end if;
 select order_id into v_order from public.billing_order_idempotency where restaurant_id=p_restaurant_id and idempotency_key=p_idempotency_key;
 if v_order is not null then return v_order; end if;
 if p_order_type='dine_in' then
  if p_table_id is null or not exists(select 1 from public.dining_tables where id=p_table_id and restaurant_id=p_restaurant_id and status='available') then raise exception 'Select an available table for dine-in' using errcode='55000'; end if;
 elsif p_table_id is not null then raise exception 'Only dine-in orders can use a table' using errcode='22023'; end if;
 if p_customer_id is not null and not exists(select 1 from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active) then raise exception 'Customer not found' using errcode='P0002'; end if;
 if jsonb_typeof(p_items)<>'array' or jsonb_array_length(p_items) not between 1 and 100 then raise exception 'Add one or more valid items' using errcode='22023'; end if;
 for v_item in select value from jsonb_array_elements(p_items) loop
  if coalesce(v_item->>'menu_item_id','') !~* '^[0-9a-f-]{36}
 or coalesce(v_item->>'quantity','') !~ '^[1-9][0-9]{0,2}$' then
 then raise exception 'Invalid order item or quantity' using errcode='22023'; end if;
  v_qty:=(v_item->>'quantity')::integer;
  select * into v_menu from public.menu_items where id=(v_item->>'menu_item_id')::uuid and restaurant_id=p_restaurant_id and is_available=true;
  if not found then raise exception 'A selected menu item is unavailable' using errcode='55000'; end if;
  v_sub:=v_sub+v_menu.price_paise::bigint*v_qty;
  if v_sub>100000000 then raise exception 'Order total exceeds the allowed limit' using errcode='22003'; end if;
 end loop;
 v_source:=case p_order_type when 'delivery' then 'delivery' when 'takeaway' then 'takeaway' when 'counter' then 'counter' else 'billing' end;
 insert into public.restaurant_orders(restaurant_id,created_by,cashier_user_id,table_id,order_type,source,status,guest_count,customer_id,customer_name,customer_phone,notes,subtotal_paise,discount_paise,tax_paise,total_paise,tax_mode,tax_rate,billing_reference,submitted_at)
 values(p_restaurant_id,v_user,v_user,p_table_id,p_order_type,v_source,'submitted',1,p_customer_id,left(coalesce(p_customer_name,''),120),left(coalesce(p_customer_phone,''),20),left(coalesce(p_notes,''),1000),v_sub::integer,0,0,v_sub::integer,'none',0,p_idempotency_key,now())
 returning id into v_order;
 for v_item in select value from jsonb_array_elements(p_items) loop
  v_qty:=(v_item->>'quantity')::integer;
  select * into v_menu from public.menu_items where id=(v_item->>'menu_item_id')::uuid and restaurant_id=p_restaurant_id and is_available=true;
  insert into public.restaurant_order_items(restaurant_id,order_id,menu_item_id,item_name,quantity,unit_price_paise,options,special_instructions)
  values(p_restaurant_id,v_order,v_menu.id,v_menu.name,v_qty,v_menu.price_paise,'[]'::jsonb,left(coalesce(v_item->>'special_instructions',''),500));
 end loop;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,v_order,'new','Main');
 if p_table_id is not null then update public.dining_tables set status='occupied',updated_at=now() where id=p_table_id and restaurant_id=p_restaurant_id; end if;
 insert into public.billing_order_idempotency(restaurant_id,idempotency_key,order_id,operation) values(p_restaurant_id,p_idempotency_key,v_order,'create');
 return v_order;
exception when unique_violation then
 select order_id into v_order from public.billing_order_idempotency where restaurant_id=p_restaurant_id and idempotency_key=p_idempotency_key;
 if v_order is not null then return v_order; end if;
 raise;
end $$;
revoke all on function public.create_billing_order(uuid,text,uuid,uuid,text,text,text,jsonb,text) from public,anon;
grant execute on function public.create_billing_order(uuid,text,uuid,uuid,text,text,text,jsonb,text) to authenticated;

create or replace function public.add_items_to_billing_order(
 p_restaurant_id uuid,p_order_id uuid,p_items jsonb,p_idempotency_key text
) returns void language plpgsql security definer set search_path='' as $$
declare v_order public.restaurant_orders%rowtype;v_item jsonb;v_menu public.menu_items%rowtype;v_qty integer;
begin
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_idempotency_key is null or char_length(p_idempotency_key) not between 8 and 160 then raise exception 'A valid update reference is required' using errcode='22023'; end if;
 select * into v_order from public.restaurant_orders where id=p_order_id and restaurant_id=p_restaurant_id for update;
 if not found or v_order.status in ('completed','cancelled','voided') then raise exception 'Only open bills can be edited' using errcode='55000'; end if;
 if exists(select 1 from public.billing_order_idempotency where restaurant_id=p_restaurant_id and idempotency_key=p_idempotency_key) then return; end if;
 if jsonb_typeof(p_items)<>'array' or jsonb_array_length(p_items) not between 1 and 100 then raise exception 'Add one or more items' using errcode='22023'; end if;
 for v_item in select value from jsonb_array_elements(p_items) loop
  if coalesce(v_item->>'menu_item_id','') !~* '^[0-9a-f-]{36}
 or coalesce(v_item->>'quantity','') !~ '^[1-9][0-9]{0,2}$' then
 then raise exception 'Invalid order item' using errcode='22023'; end if;
  v_qty:=(v_item->>'quantity')::integer;
  select * into v_menu from public.menu_items where id=(v_item->>'menu_item_id')::uuid and restaurant_id=p_restaurant_id and is_available=true;
  if not found then raise exception 'A selected menu item is unavailable' using errcode='55000'; end if;
  insert into public.restaurant_order_items(restaurant_id,order_id,menu_item_id,item_name,quantity,unit_price_paise,options,special_instructions)
  values(p_restaurant_id,p_order_id,v_menu.id,v_menu.name,v_qty,v_menu.price_paise,'[]'::jsonb,left(coalesce(v_item->>'special_instructions',''),500));
 end loop;
 update public.restaurant_orders set subtotal_paise=(select coalesce(sum(quantity*unit_price_paise),0)::integer from public.restaurant_order_items where restaurant_id=p_restaurant_id and order_id=p_order_id and status<>'cancelled'),updated_at=now()
 where id=p_order_id and restaurant_id=p_restaurant_id;
 insert into public.kitchen_tickets(restaurant_id,order_id,status,station) values(p_restaurant_id,p_order_id,'new','Main');
end $$;
revoke all on function public.add_items_to_billing_order(uuid,uuid,jsonb,text) from public,anon;
grant execute on function public.add_items_to_billing_order(uuid,uuid,jsonb,text) to authenticated;

create or replace function public.record_billing_customer_credit(
 p_restaurant_id uuid,p_customer_id uuid,p_amount_paise bigint,p_entry_type text,p_reference text,p_description text default ''
) returns jsonb language plpgsql security definer set search_path='' as $$
declare v_customer public.billing_customers%rowtype;v_outstanding bigint;v_user uuid:=auth.uid();v_entry uuid;
begin
 if v_user is null or not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_amount_paise is null or p_amount_paise<=0 or p_entry_type not in ('charge','payment','advance','refund','adjustment') then raise exception 'Invalid customer ledger entry' using errcode='22023'; end if;
 select * into v_customer from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active for update;
 if not found then raise exception 'Customer not found' using errcode='P0002'; end if;
 select coalesce(sum(amount_paise),0) into v_outstanding from public.billing_customer_ledger where restaurant_id=p_restaurant_id and customer_id=p_customer_id;
 if p_entry_type='charge' and v_outstanding+p_amount_paise>v_customer.credit_limit_paise then raise exception 'Customer credit limit would be exceeded' using errcode='22023'; end if;
 insert into public.billing_customer_ledger(restaurant_id,customer_id,entry_type,amount_paise,reference,description,created_by)
 values(p_restaurant_id,p_customer_id,p_entry_type,case when p_entry_type in ('charge') then p_amount_paise else -p_amount_paise end,left(coalesce(p_reference,''),160),left(coalesce(p_description,''),500),v_user) returning id into v_entry;
 select coalesce(sum(amount_paise),0) into v_outstanding from public.billing_customer_ledger where restaurant_id=p_restaurant_id and customer_id=p_customer_id;
 return jsonb_build_object('entry_id',v_entry,'outstanding_paise',v_outstanding,'credit_limit_paise',v_customer.credit_limit_paise,'available_credit_paise',greatest(0,v_customer.credit_limit_paise-v_outstanding));
end $$;
revoke all on function public.record_billing_customer_credit(uuid,uuid,bigint,text,text,text) from public,anon;
grant execute on function public.record_billing_customer_credit(uuid,uuid,bigint,text,text,text) to authenticated;

create or replace function public.adjust_billing_customer_wallet(
 p_restaurant_id uuid,p_customer_id uuid,p_amount_paise bigint,p_type text,p_reference text
) returns bigint language plpgsql security definer set search_path='' as $$
declare v_customer public.billing_customers%rowtype;v_new bigint;v_user uuid:=auth.uid();
begin
 if v_user is null or not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_amount_paise is null or p_amount_paise<=0 or p_type not in ('top_up','payment','refund','adjustment') then raise exception 'Invalid wallet transaction' using errcode='22023'; end if;
 select * into v_customer from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active for update;
 if not found then raise exception 'Customer not found' using errcode='P0002'; end if;
 v_new:=v_customer.wallet_balance_paise+case when p_type in ('top_up','refund') then p_amount_paise else -p_amount_paise end;
 if v_new<0 then raise exception 'Insufficient wallet balance' using errcode='22023'; end if;
 update public.billing_customers set wallet_balance_paise=v_new,updated_at=now() where id=p_customer_id and restaurant_id=p_restaurant_id;
 insert into public.billing_customer_wallet_transactions(restaurant_id,customer_id,amount_paise,transaction_type,reference,created_by)
 values(p_restaurant_id,p_customer_id,case when p_type in ('top_up','refund') then p_amount_paise else -p_amount_paise end,p_type,left(coalesce(p_reference,''),160),v_user);
 return v_new;
end $$;
revoke all on function public.adjust_billing_customer_wallet(uuid,uuid,bigint,text,text) from public,anon;
grant execute on function public.adjust_billing_customer_wallet(uuid,uuid,bigint,text,text) to authenticated;

create or replace function public.adjust_billing_customer_loyalty(
 p_restaurant_id uuid,p_customer_id uuid,p_points bigint,p_type text,p_reference text
) returns bigint language plpgsql security definer set search_path='' as $$
declare v_customer public.billing_customers%rowtype;v_new bigint;v_user uuid:=auth.uid();
begin
 if v_user is null or not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_points is null or p_points<=0 or p_type not in ('earn','redeem','adjustment','expire') then raise exception 'Invalid loyalty transaction' using errcode='22023'; end if;
 select * into v_customer from public.billing_customers where id=p_customer_id and restaurant_id=p_restaurant_id and is_active for update;
 if not found then raise exception 'Customer not found' using errcode='P0002'; end if;
 v_new:=v_customer.loyalty_points+case when p_type='earn' then p_points else -p_points end;
 if v_new<0 then raise exception 'Insufficient loyalty points' using errcode='22023'; end if;
 update public.billing_customers set loyalty_points=v_new,updated_at=now() where id=p_customer_id and restaurant_id=p_restaurant_id;
 insert into public.billing_loyalty_transactions(restaurant_id,customer_id,points,transaction_type,reference,created_by)
 values(p_restaurant_id,p_customer_id,case when p_type='earn' then p_points else -p_points end,p_type,left(coalesce(p_reference,''),160),v_user);
 return v_new;
end $$;
revoke all on function public.adjust_billing_customer_loyalty(uuid,uuid,bigint,text,text) from public,anon;
grant execute on function public.adjust_billing_customer_loyalty(uuid,uuid,bigint,text,text) to authenticated;

commit;
notify pgrst
