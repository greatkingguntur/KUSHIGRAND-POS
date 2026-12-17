-- PR1: Advanced Billing POS, order lifecycle and customer management.
begin;

alter table public.restaurant_orders
  add column if not exists customer_id uuid,
  add column if not exists customer_phone text,
  add column if not exists cashier_user_id uuid references auth.users(id) on delete set null,
  add column if not exists billing_reference text;

create table if not exists public.billing_customers (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants(id) on delete restrict,
  full_name text not null check (char_length(trim(full_name)) between 1 and 120),
  phone text not null check (phone ~ '^\\+?[0-9]{8,15}$'),
  email text,
  gstin text,
  business_name text,
  billing_address jsonb not null default '{}'::jsonb check (jsonb_typeof(billing_address)='object'),
  notes text not null default '',
  credit_limit_paise bigint not null default 0 check (credit_limit_paise>=0),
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
 foreign key(restaurant_id,customer_id) references public.billing_customers(restaurant_id,id) on delete set null,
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
   or coalesce(v_item->>'quantity','') !~ '^[1-9][0-9]{0,2}$'
   or coalesce(v_item->>'price_paise','') !~ '^[0-9]{1,9}$' then raise exception 'Invalid saved bill line' using errcode='22023'; end if;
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

commit;
notify pgrst,'reload schema';
