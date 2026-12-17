-- PR2 Billing: restaurant GST profile, tax bands, discount rules, immutable invoices and print-job ledger.
begin;

create table if not exists public.billing_tax_profiles (
  restaurant_id uuid primary key references public.restaurants(id) on delete cascade,
  legal_name text not null default '',
  gstin text,
  registered_address text not null default '',
  state_code char(2),
  state_name text not null default '',
  gst_enabled boolean not null default false,
  prices_tax_inclusive boolean not null default false,
  invoice_prefix text not null default 'INV',
  financial_year_start_month smallint not null default 4 check(financial_year_start_month between 1 and 12),
  updated_by uuid references auth.users(id),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint billing_tax_profiles_gstin_check check(gstin is null or gstin ~ '^[0-9A-Z]{15}$'),
  constraint billing_tax_profiles_state_check check(state_code is null or state_code ~ '^[0-9]{2}$'),
  constraint billing_tax_profiles_prefix_check check(invoice_prefix ~ '^[A-Z0-9-]{1,12}$')
);

create table if not exists public.billing_tax_rates (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants(id) on delete cascade,
  name text not null check(char_length(trim(name)) between 1 and 80),
  rate_bps integer not null check(rate_bps between 0 and 2800),
  applies_to text not null default 'all' check(applies_to in ('all','item','category')),
  target_id text,
  is_inclusive boolean not null default false,
  is_exempt boolean not null default false,
  is_active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique(restaurant_id,id)
);
create index if not exists billing_tax_rates_active_idx on public.billing_tax_rates(restaurant_id,is_active);

create table if not exists public.billing_discount_rules (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants(id) on delete cascade,
  name text not null check(char_length(trim(name)) between 1 and 120),
  discount_type text not null check(discount_type in ('percentage','fixed','bogo','buy_x_get_y')),
  scope text not null default 'bill' check(scope in ('bill','item','category','customer')),
  value numeric(10,2) not null default 0 check(value>=0),
  coupon_code text,
  starts_at timestamptz,
  ends_at timestamptz,
  customer_id uuid,
  requires_manager_approval boolean not null default false,
  max_discount_paise integer check(max_discount_paise is null or max_discount_paise>=0),
  is_active boolean not null default true,
  created_by uuid references auth.users(id),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint billing_discount_window_check check(ends_at is null or starts_at is null or ends_at>starts_at),
  constraint billing_discount_coupon_check check(coupon_code is null or coupon_code=upper(trim(coupon_code)))
);
create index if not exists billing_discount_rules_lookup_idx on public.billing_discount_rules(restaurant_id,is_active,coupon_code);

create table if not exists public.billing_invoice_counters (
  restaurant_id uuid not null references public.restaurants(id) on delete cascade,
  financial_year text not null check(financial_year ~ '^[0-9]{4}-[0-9]{2}$'),
  last_number bigint not null default 0 check(last_number>=0),
  primary key(restaurant_id,financial_year)
);

create table if not exists public.billing_invoices (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants(id) on delete restrict,
  order_id uuid not null,
  invoice_type text not null default 'tax_invoice' check(invoice_type in ('tax_invoice','receipt','proforma','credit_note','debit_note')),
  invoice_number text not null,
  financial_year text not null,
  status text not null default 'issued' check(status in ('issued','cancelled')),
  customer_name text not null default '',
  customer_phone text not null default '',
  customer_gstin text,
  business_name text,
  supplier_name text not null default '',
  supplier_gstin text,
  supplier_address text not null default '',
  supplier_state_code char(2),
  supply_type text not null default 'intra_state' check(supply_type in ('intra_state','inter_state')),
  taxable_paise bigint not null default 0 check(taxable_paise>=0),
  discount_paise bigint not null default 0 check(discount_paise>=0),
  cgst_paise bigint not null default 0 check(cgst_paise>=0),
  sgst_paise bigint not null default 0 check(sgst_paise>=0),
  igst_paise bigint not null default 0 check(igst_paise>=0),
  total_tax_paise bigint not null default 0 check(total_tax_paise>=0),
  total_paise bigint not null default 0 check(total_paise>=0),
  issued_at timestamptz not null default now(),
  cancelled_at timestamptz,
  cancellation_reason text,
  created_by uuid references auth.users(id),
  created_at timestamptz not null default now(),
  unique(restaurant_id,id),
  unique(restaurant_id,invoice_number),
  unique(restaurant_id,order_id,invoice_type)
);
create index if not exists billing_invoices_history_idx on public.billing_invoices(restaurant_id,issued_at desc);

create table if not exists public.billing_invoice_lines (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants(id) on delete restrict,
  invoice_id uuid not null,
  source_order_item_id uuid,
  item_name text not null,
  quantity numeric(12,3) not null check(quantity>0),
  unit_price_paise bigint not null check(unit_price_paise>=0),
  taxable_paise bigint not null check(taxable_paise>=0),
  tax_rate_bps integer not null default 0 check(tax_rate_bps between 0 and 2800),
  tax_paise bigint not null default 0 check(tax_paise>=0),
  total_paise bigint not null check(total_paise>=0),
  created_at timestamptz not null default now(),
  foreign key(restaurant_id,invoice_id) references public.billing_invoices(restaurant_id,id) on delete restrict
);
create index if not exists billing_invoice_lines_invoice_idx on public.billing_invoice_lines(restaurant_id,invoice_id);

create table if not exists public.billing_print_jobs (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants(id) on delete cascade,
  order_id uuid,
  invoice_id uuid,
  ticket_type text not null check(ticket_type in ('customer_receipt','kitchen_kot','bar_kot','station_kot','invoice')),
  printer_name text not null default '',
  station_id text,
  payload jsonb not null default '{}'::jsonb,
  status text not null default 'queued' check(status in ('queued','printing','printed','failed','cancelled')),
  attempts integer not null default 0 check(attempts>=0),
  idempotency_key text not null check(char_length(idempotency_key) between 8 and 160),
  last_error text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique(restaurant_id,id),
  unique(restaurant_id,idempotency_key)
);
create index if not exists billing_print_jobs_queue_idx on public.billing_print_jobs(restaurant_id,status,created_at);

do $$
declare t text;
begin
 foreach t in array array['billing_tax_profiles','billing_tax_rates','billing_discount_rules','billing_invoice_counters','billing_invoices','billing_invoice_lines','billing_print_jobs'] loop
  execute format('alter table public.%I enable row level security',t);
  execute format('revoke all on public.%I from anon,public',t);
  execute format('grant select on public.%I to authenticated',t);
  execute format('drop policy if exists %I on public.%I',t||'_read',t);
  execute format('create policy %I on public.%I for select to authenticated using (public.has_restaurant_role(restaurant_id,array[''owner'',''manager'',''cashier'']))',t||'_read',t);
 end loop;
end $$;

create or replace function public.configure_billing_tax_profile(
 p_restaurant_id uuid,p_legal_name text,p_gstin text,p_registered_address text,p_state_code text,
 p_state_name text,p_gst_enabled boolean,p_prices_tax_inclusive boolean,p_invoice_prefix text default 'INV'
) returns void language plpgsql security definer set search_path=''
as $$
begin
 if auth.uid() is null then raise exception 'Authentication required' using errcode='28000'; end if;
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then raise exception 'Only owner or manager can configure GST' using errcode='42501'; end if;
 if coalesce(trim(p_legal_name),'')='' or coalesce(trim(p_registered_address),'')='' or
    (p_gst_enabled and (coalesce(p_gstin,'') !~ '^[0-9A-Z]{15}$' or coalesce(p_state_code,'') !~ '^[0-9]{2}$')) or
    (p_gstin is not null and p_gstin !~ '^[0-9A-Z]{15}$') or
    coalesce(p_invoice_prefix,'') !~ '^[A-Z0-9-]{1,12}$' then
   raise exception 'Invalid GST profile details' using errcode='22023';
 end if;
 insert into public.billing_tax_profiles(restaurant_id,legal_name,gstin,registered_address,state_code,state_name,gst_enabled,prices_tax_inclusive,invoice_prefix,updated_by)
 values(p_restaurant_id,trim(p_legal_name),nullif(trim(p_gstin),''),trim(p_registered_address),nullif(trim(p_state_code),''),trim(coalesce(p_state_name,'')),p_gst_enabled,p_prices_tax_inclusive,upper(p_invoice_prefix),auth.uid())
 on conflict(restaurant_id) do update set legal_name=excluded.legal_name,gstin=excluded.gstin,registered_address=excluded.registered_address,
 state_code=excluded.state_code,state_name=excluded.state_name,gst_enabled=excluded.gst_enabled,prices_tax_inclusive=excluded.prices_tax_inclusive,
 invoice_prefix=excluded.invoice_prefix,updated_by=auth.uid(),updated_at=now();
end $$;
revoke all on function public.configure_billing_tax_profile(uuid,text,text,text,text,text,boolean,boolean,text) from public,anon;
grant execute on function public.configure_billing_tax_profile(uuid,text,text,text,text,text,boolean,boolean,text) to authenticated;

create or replace function public.issue_billing_invoice(p_restaurant_id uuid,p_order_id uuid,p_invoice_type text default 'tax_invoice')
returns uuid language plpgsql security definer set search_path=''
as $$
declare
 v_user uuid:=auth.uid(); v_order public.restaurant_orders%rowtype; v_profile public.billing_tax_profiles%rowtype;
 v_existing uuid; v_invoice uuid; v_fy text; v_fy_start date; v_number bigint; v_prefix text;
 v_taxable bigint; v_tax bigint; v_cgst bigint:=0; v_sgst bigint:=0; v_igst bigint:=0; v_supply text:='intra_state';
 v_line record; v_line_tax bigint; v_line_taxable bigint; v_total bigint; v_customer record; v_customer_gstin text; v_customer_name text; v_customer_phone text; v_business_name text;
begin
 if v_user is null then raise exception 'Authentication required' using errcode='28000'; end if;
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Invoice access required' using errcode='42501'; end if;
 if p_invoice_type not in ('tax_invoice','receipt','proforma') then raise exception 'Unsupported invoice type' using errcode='22023'; end if;
 select * into v_order from public.restaurant_orders where restaurant_id=p_restaurant_id and id=p_order_id for update;
 if not found then raise exception 'Order not found' using errcode='P0002'; end if;
 if v_order.status<>'completed' then raise exception 'Only completed orders can be invoiced' using errcode='55000'; end if;
 select id into v_existing from public.billing_invoices where restaurant_id=p_restaurant_id and order_id=p_order_id and invoice_type=p_invoice_type;
 if found then return v_existing; end if;
 select * into v_profile from public.billing_tax_profiles where restaurant_id=p_restaurant_id;
 select gstin,business_name,full_name,phone into v_customer from public.billing_customers
  where restaurant_id=p_restaurant_id and id=v_order.customer_id;
 v_customer_gstin:=coalesce(v_customer.gstin,nullif(v_order.customer_gstin,'')); 
 v_customer_name:=coalesce(nullif(v_customer.full_name,''),v_order.customer_name,'');
 v_customer_phone:=coalesce(nullif(v_customer.phone,''),v_order.customer_phone,'');
 v_business_name:=v_customer.business_name;
 v_taxable:=greatest(0,coalesce(v_order.subtotal_paise,0)-coalesce(v_order.discount_paise,0));
 v_tax:=greatest(0,coalesce(v_order.tax_paise,0)); v_total:=coalesce(v_order.total_paise,v_taxable+v_tax);
 if p_invoice_type='tax_invoice' and not coalesce(v_profile.gst_enabled,false) then raise exception 'Configure and enable GST before issuing a tax invoice' using errcode='55000'; end if;
 if coalesce(v_profile.gst_enabled,false) and v_tax>0 then
   v_supply:=case when v_customer_gstin is not null and substring(v_customer_gstin,1,2)<>coalesce(v_profile.state_code,'') then 'inter_state' else 'intra_state' end;
   -- Checkout tax is authoritative; split it according to the supplier/customer GST state codes.
   if v_supply='inter_state' then v_igst:=v_tax; else v_cgst:=v_tax/2; v_sgst:=v_tax-v_cgst; end if;
 end if;
 v_fy_start:=case when extract(month from current_date)>=4 then make_date(extract(year from current_date)::int,4,1) else make_date(extract(year from current_date)::int-1,4,1) end;
 v_fy:=to_char(v_fy_start,'YYYY')||'-'||to_char((extract(year from v_fy_start)::int+1)%100,'FM00');
 insert into public.billing_invoice_counters(restaurant_id,financial_year,last_number) values(p_restaurant_id,v_fy,0) on conflict do nothing;
 update public.billing_invoice_counters set last_number=last_number+1 where restaurant_id=p_restaurant_id and financial_year=v_fy returning last_number into v_number;
 v_prefix:=coalesce(nullif(v_profile.invoice_prefix,''),'INV');
 insert into public.billing_invoices(restaurant_id,order_id,invoice_type,invoice_number,financial_year,customer_name,customer_phone,
  customer_gstin,business_name,supplier_name,supplier_gstin,supplier_address,supplier_state_code,supply_type,taxable_paise,discount_paise,
  cgst_paise,sgst_paise,igst_paise,total_tax_paise,total_paise,created_by)
 values(p_restaurant_id,p_order_id,p_invoice_type,v_prefix||'/'||v_fy||'/'||lpad(v_number::text,6,'0'),v_fy,
  coalesce(v_customer_name,''),coalesce(v_customer_phone,''),v_customer_gstin,
  coalesce(v_customer.business_name,''),coalesce(v_profile.legal_name,''),v_profile.gstin,coalesce(v_profile.registered_address,''),v_profile.state_code,v_supply,
  v_taxable,coalesce(v_order.discount_paise,0),v_cgst,v_sgst,v_igst,v_tax,v_total,v_user)
 returning id into v_invoice;
 for v_line in select id,item_name,quantity,unit_price_paise from public.restaurant_order_items
  where restaurant_id=p_restaurant_id and order_id=p_order_id and status<>'cancelled' order by created_at,id loop
  v_line_taxable:=case when coalesce(v_order.subtotal_paise,0)=0 then 0 else round((v_line.quantity*v_line.unit_price_paise)::numeric*v_taxable/v_order.subtotal_paise)::bigint end;
  v_line_tax:=case when v_taxable=0 then 0 else round(v_tax::numeric*v_line_taxable/v_taxable)::bigint end;
  insert into public.billing_invoice_lines(restaurant_id,invoice_id,source_order_item_id,item_name,quantity,unit_price_paise,taxable_paise,tax_rate_bps,tax_paise,total_paise)
  values(p_restaurant_id,v_invoice,v_line.id,v_line.item_name,v_line.quantity,v_line.unit_price_paise,v_line_taxable,
   case when v_taxable=0 then 0 else round(v_tax::numeric*10000/v_taxable)::integer end,v_line_tax,v_line_taxable+v_line_tax);
 end loop;
 return v_invoice;
end $$;
revoke all on function public.issue_billing_invoice(uuid,uuid,text) from public,anon;
grant execute on function public.issue_billing_invoice(uuid,uuid,text) to authenticated;

create or replace function public.enqueue_billing_print_job(
 p_restaurant_id uuid,p_order_id uuid,p_ticket_type text,p_printer_name text,p_station_id text,
 p_payload jsonb,p_idempotency_key text
) returns uuid language plpgsql security definer set search_path=''
as $$
declare v_user uuid:=auth.uid(); v_id uuid;
begin
 if v_user is null then raise exception 'Authentication required' using errcode='28000'; end if;
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier','kitchen']) then raise exception 'Printing access required' using errcode='42501'; end if;
 if p_ticket_type not in ('customer_receipt','kitchen_kot','bar_kot','station_kot','invoice') or
    p_idempotency_key is null or char_length(p_idempotency_key) not between 8 and 160 or
    jsonb_typeof(coalesce(p_payload,'{}'::jsonb))<>'object' then raise exception 'Invalid print job' using errcode='22023'; end if;
 insert into public.billing_print_jobs(restaurant_id,order_id,ticket_type,printer_name,station_id,payload,idempotency_key)
 values(p_restaurant_id,p_order_id,p_ticket_type,left(coalesce(p_printer_name,''),120),nullif(left(coalesce(p_station_id,''),120),''),coalesce(p_payload,'{}'::jsonb),p_idempotency_key)
 on conflict(restaurant_id,idempotency_key) do update set updated_at=now()
 returning id into v_id;
 return v_id;
end $$;
revoke all on function public.enqueue_billing_print_job(uuid,uuid,text,text,text,jsonb,text) from public,anon;
grant execute on function public.enqueue_billing_print_job(uuid,uuid,text,text,text,jsonb,text) to authenticated;

commit;
notify pgrst,'reload schema';
