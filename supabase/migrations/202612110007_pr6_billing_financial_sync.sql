-- PR6: restaurant billing and financial synchronization.
-- Cloud-side financial ledgers are append-only, tenant-scoped and written only
-- through the trusted sync writer or role-gated RPCs.
begin;

alter table public.payment_transactions
  add column if not exists split_bill_id uuid;

create table if not exists public.restaurant_split_bills (
  id uuid primary key,
  restaurant_id uuid not null references public.restaurants(id) on delete restrict,
  order_id uuid not null,
  bill_number text not null check (char_length(trim(bill_number)) between 1 and 80),
  total_paise bigint not null check (total_paise >= 0 and total_paise <= 1000000000),
  discount_paise bigint not null default 0 check (discount_paise >= 0),
  tax_adjustment_paise bigint not null default 0 check (tax_adjustment_paise >= 0),
  service_charge_paise bigint not null default 0 check (service_charge_paise >= 0),
  status text not null default 'open' check (status in ('open','paid','void')),
  idempotency_key text not null check (char_length(idempotency_key) between 8 and 160),
  created_at timestamptz not null default now(),
  unique (restaurant_id,id),
  unique (restaurant_id,idempotency_key),
  unique (restaurant_id,bill_number),
  foreign key (restaurant_id,order_id) references public.restaurant_orders(restaurant_id,id) on delete restrict,
  check (discount_paise <= total_paise)
);
create index if not exists restaurant_split_bills_order_idx
 on public.restaurant_split_bills(restaurant_id,order_id,created_at);
alter table public.payment_transactions add constraint payment_transactions_split_bill_fk
 foreign key (restaurant_id,split_bill_id)
 references public.restaurant_split_bills(restaurant_id,id) on delete restrict;


create table if not exists public.restaurant_split_bill_items (
  id uuid primary key,
  restaurant_id uuid not null references public.restaurants(id) on delete restrict,
  split_bill_id uuid not null,
  order_item_id uuid not null,
  quantity numeric(10,3) not null check (quantity > 0 and quantity <= 10000),
  line_total_paise bigint not null check (line_total_paise >= 0),
  unique (restaurant_id,id),
  unique (restaurant_id,split_bill_id,order_item_id),
  foreign key (restaurant_id,split_bill_id) references public.restaurant_split_bills(restaurant_id,id) on delete restrict,
  foreign key (restaurant_id,order_item_id) references public.restaurant_order_items(restaurant_id,id) on delete restrict
);

create table if not exists public.restaurant_receipt_prints (
  id uuid primary key,
  restaurant_id uuid not null references public.restaurants(id) on delete restrict,
  order_id uuid not null,
  split_bill_id uuid,
  format text not null check (format in ('pdf','thermal')),
  idempotency_key text not null check (char_length(idempotency_key) between 8 and 160),
  printed_by uuid references auth.users(id) on delete set null,
  printed_at timestamptz not null default now(),
  unique (restaurant_id,id),
  unique (restaurant_id,idempotency_key),
  foreign key (restaurant_id,order_id) references public.restaurant_orders(restaurant_id,id) on delete restrict,
  foreign key (restaurant_id,split_bill_id) references public.restaurant_split_bills(restaurant_id,id) on delete restrict
);
create index if not exists restaurant_receipt_prints_order_idx
 on public.restaurant_receipt_prints(restaurant_id,order_id,printed_at desc);

create table if not exists public.restaurant_cash_drawer_sessions (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants(id) on delete restrict,
  drawer_name text not null default 'Main cash drawer' check (char_length(trim(drawer_name)) between 2 and 80),
  opened_by uuid references auth.users(id) on delete set null,
  opened_at timestamptz not null default now(),
  opening_float_paise bigint not null check (opening_float_paise between 0 and 1000000000),
  status text not null default 'open' check (status in ('open','closed')),
  closed_by uuid references auth.users(id) on delete set null,
  closed_at timestamptz,
  expected_cash_paise bigint,
  actual_cash_paise bigint,
  variance_paise bigint,
  closing_note text check (closing_note is null or char_length(closing_note)<=500),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (restaurant_id,id),
  check ((status='open' and closed_at is null and closed_by is null and actual_cash_paise is null and variance_paise is null)
      or (status='closed' and closed_at is not null and actual_cash_paise is not null
          and expected_cash_paise is not null and variance_paise=actual_cash_paise-expected_cash_paise))
);
create unique index if not exists restaurant_cash_drawer_one_open_per_restaurant
 on public.restaurant_cash_drawer_sessions(restaurant_id) where status='open';
create index if not exists restaurant_cash_drawer_history_idx
 on public.restaurant_cash_drawer_sessions(restaurant_id,opened_at desc);

create table if not exists public.restaurant_cash_drawer_movements (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants(id) on delete restrict,
  session_id uuid not null,
  movement_type text not null check (movement_type in ('cash_in','cash_out')),
  amount_paise bigint not null check (amount_paise between 1 and 100000000),
  reason text not null check (char_length(trim(reason)) between 3 and 240),
  reference text check (reference is null or char_length(reference)<=120),
  idempotency_key text not null check (char_length(idempotency_key) between 8 and 160),
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  unique (restaurant_id,id),
  unique (restaurant_id,idempotency_key),
  foreign key (restaurant_id,session_id) references public.restaurant_cash_drawer_sessions(restaurant_id,id) on delete restrict
);
create index if not exists restaurant_cash_drawer_movements_history_idx
 on public.restaurant_cash_drawer_movements(restaurant_id,session_id,created_at);

create table if not exists public.restaurant_credit_notes (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants(id) on delete restrict,
  order_id uuid not null,
  payment_transaction_id uuid not null,
  billing_refund_id uuid not null,
  credit_note_number bigint generated always as identity,
  idempotency_key text not null check (char_length(idempotency_key) between 8 and 160),
  reason text not null check (char_length(trim(reason)) between 3 and 300),
  total_paise bigint not null check (total_paise > 0),
  taxable_paise bigint not null check (taxable_paise >= 0),
  cgst_paise bigint not null default 0 check (cgst_paise >= 0),
  sgst_paise bigint not null default 0 check (sgst_paise >= 0),
  igst_paise bigint not null default 0 check (igst_paise >= 0),
  issued_by uuid references auth.users(id) on delete set null,
  issued_at timestamptz not null default now(),
  unique (restaurant_id,id),
  unique (restaurant_id,idempotency_key),
  unique (restaurant_id,billing_refund_id),
  unique (restaurant_id,credit_note_number),
  foreign key (restaurant_id,order_id) references public.restaurant_orders(restaurant_id,id) on delete restrict,
  foreign key (restaurant_id,payment_transaction_id) references public.payment_transactions(restaurant_id,id) on delete restrict,
  foreign key (restaurant_id,billing_refund_id) references public.billing_refunds(restaurant_id,id) on delete restrict,
  check (total_paise = taxable_paise + cgst_paise + sgst_paise + igst_paise)
);
create index if not exists restaurant_credit_notes_order_idx
 on public.restaurant_credit_notes(restaurant_id,order_id,issued_at desc);

-- Read-only access for authenticated tenant members. All financial writes are
-- performed by SECURITY DEFINER functions after explicit role validation.
do $$
declare t text;
begin
 foreach t in array array[
  'restaurant_split_bills','restaurant_split_bill_items','restaurant_receipt_prints',
  'restaurant_cash_drawer_sessions','restaurant_cash_drawer_movements','restaurant_credit_notes'
 ] loop
  execute format('alter table public.%I enable row level security',t);
  execute format('revoke all on public.%I from public,anon,authenticated',t);
  execute format('grant select on public.%I to authenticated',t);
  execute format('grant all on public.%I to service_role',t);
  execute format('create policy %I on public.%I for select to authenticated using (public.is_restaurant_member(restaurant_id))',
    t||'_tenant_read',t);
 end loop;
end $$;
revoke all on public.payment_transactions from anon;
grant select on public.payment_transactions to authenticated;

-- Preserve the PR5 canonical order/KOT handler and add financial event types.
alter function public.apply_sync_canonical_entity(uuid,uuid,text,text,text,jsonb)
 rename to apply_sync_canonical_entity_pr6_base;

create or replace function public.apply_sync_canonical_entity(
 p_actor_user_id uuid,p_restaurant_id uuid,p_entity_type text,p_entity_id text,
 p_operation text,p_payload jsonb
) returns void
language plpgsql security definer set search_path=''
as $$
declare
 v_role text; v_id uuid; v_order_id uuid; v_bill_id uuid; v_item_id uuid;
 v_method text; v_amount bigint; v_key text; v_existing uuid; v_payment_id uuid;
 v_payment public.payment_transactions%rowtype; v_refund public.billing_refunds%rowtype;
 v_now timestamptz; v_created timestamptz; v_item jsonb;
begin
 -- PR5 waiter/KOT implementation remains the canonical delegate for all its
 -- entity types: kot_item_status, kot_item_cancelled, kot_item_modified and
 -- order snapshots containing kot_tickets. Financial entities are handled
 -- here without replacing the existing PR5 state machine.
 if p_entity_type not in ('payment','split_bill','receipt_print','refund') then
  perform public.apply_sync_canonical_entity_pr6_base(
   p_actor_user_id,p_restaurant_id,p_entity_type,p_entity_id,p_operation,p_payload);
  return;
 end if;
 if p_operation<>'upsert' or p_actor_user_id is null or p_restaurant_id is null
   or p_entity_id is null or p_payload is null or jsonb_typeof(p_payload)<>'object' then
  raise exception 'Invalid financial sync operation' using errcode='22023';
 end if;
 select m.role into v_role from public.restaurant_memberships m
 join public.restaurants r on r.id=m.restaurant_id
 where m.restaurant_id=p_restaurant_id and m.user_id=p_actor_user_id
   and m.status='active' and r.status='active';
 if not found then raise exception 'Active restaurant membership required' using errcode='42501'; end if;
 perform set_config('app.sync_ingestion','true',true);
 if p_payload ? 'id' and p_payload->>'id'<>p_entity_id then
  raise exception 'Financial payload ID does not match operation identity' using errcode='22023';
 end if;
 v_id:=p_entity_id::uuid;
 v_now:=now();

 if p_entity_type='split_bill' then
  if v_role not in ('owner','manager','server','cashier') then raise exception 'Billing access required' using errcode='42501'; end if;
  v_order_id:=(p_payload->>'order_id')::uuid;
  v_key:=p_payload->>'idempotency_key';
  if v_key is null or char_length(v_key) not between 8 and 160
    or coalesce(p_payload->>'total_paise','') !~ '^[0-9]{1,12}$'
    or jsonb_typeof(p_payload->'items')<>'array'
    or jsonb_array_length(p_payload->'items') not between 1 and 200 then
   raise exception 'Invalid split bill snapshot' using errcode='22023';
  end if;
  if not exists(select 1 from public.restaurant_orders where restaurant_id=p_restaurant_id and id=v_order_id) then
   raise exception 'Split bill order not found' using errcode='P0002';
  end if;
  insert into public.restaurant_split_bills(id,restaurant_id,order_id,bill_number,total_paise,
   discount_paise,tax_adjustment_paise,service_charge_paise,status,idempotency_key,created_at)
  values(v_id,p_restaurant_id,v_order_id,trim(p_payload->>'bill_number'),
   (p_payload->>'total_paise')::bigint,coalesce((p_payload->>'discount_paise')::bigint,0),
   coalesce((p_payload->>'tax_adjustment_paise')::bigint,0),coalesce((p_payload->>'service_charge_paise')::bigint,0),
   coalesce(p_payload->>'status','open'),v_key,
   to_timestamp(coalesce((p_payload->>'created_at_utc_ms')::numeric,extract(epoch from now())*1000)/1000))
  on conflict (restaurant_id,id) do nothing;
  select id into v_existing from public.restaurant_split_bills where restaurant_id=p_restaurant_id and id=v_id;
  if v_existing is null then raise exception 'Split bill could not be stored' using errcode='23503'; end if;
  for v_item in select value from jsonb_array_elements(p_payload->'items') loop
   if coalesce(v_item->>'id','')='' or coalesce(v_item->>'order_item_id','')=''
    or coalesce(v_item->>'quantity_milli','') !~ '^[0-9]{1,10}$'
    or coalesce(v_item->>'line_total_paise','') !~ '^[0-9]{1,12}$' then
    raise exception 'Invalid split bill item snapshot' using errcode='22023';
   end if;
   select id into v_item_id from public.restaurant_order_items
    where restaurant_id=p_restaurant_id
      and (id::text=v_item->>'order_item_id' or sync_source_id=v_item->>'order_item_id')
    limit 1;
   if v_item_id is null then raise exception 'Split bill source item not found' using errcode='P0002'; end if;
   insert into public.restaurant_split_bill_items(id,restaurant_id,split_bill_id,order_item_id,quantity,line_total_paise)
   values((v_item->>'id')::uuid,p_restaurant_id,v_id,v_item_id,
    (v_item->>'quantity_milli')::numeric/1000,(v_item->>'line_total_paise')::bigint)
   on conflict (restaurant_id,id) do nothing;
  end loop;
  return;
 end if;

 if p_entity_type='payment' then
  if v_role not in ('owner','manager','cashier') then raise exception 'Payment collection access required' using errcode='42501'; end if;
  v_order_id:=(p_payload->>'order_id')::uuid;
  v_bill_id:=nullif(p_payload->>'bill_id','')::uuid;
  v_method:=p_payload->>'method';
  if v_method not in ('cash','upi','card','other')
    or coalesce(p_payload->>'amount_paise','') !~ '^[0-9]{1,12}$'
    or (p_payload->>'amount_paise')::bigint<=0
    or not exists(select 1 from public.restaurant_orders where restaurant_id=p_restaurant_id and id=v_order_id) then
   raise exception 'Invalid payment snapshot' using errcode='22023';
  end if;
  if v_bill_id is not null and not exists(select 1 from public.restaurant_split_bills
    where restaurant_id=p_restaurant_id and id=v_bill_id and order_id=v_order_id) then
   raise exception 'Payment split bill does not belong to the order' using errcode='23503';
  end if;
  v_key:='sync:'||p_restaurant_id::text||':'||p_entity_id;
  v_created:=to_timestamp(coalesce((p_payload->>'created_at_utc_ms')::numeric,extract(epoch from now())*1000)/1000);
  insert into public.payment_transactions(id,restaurant_id,order_id,split_bill_id,method,amount_paise,
    status,reference,idempotency_key,received_by,paid_at,created_at,updated_at)
  values(v_id,p_restaurant_id,v_order_id,v_bill_id,v_method,(p_payload->>'amount_paise')::integer,
    'paid',nullif(left(coalesce(p_payload->>'reference_number',''),120),''),v_key,p_actor_user_id,v_created,v_created,v_now)
  on conflict (restaurant_id,id) do nothing;
  if not exists(select 1 from public.payment_transactions where restaurant_id=p_restaurant_id and id=v_id
    and order_id=v_order_id and amount_paise=(p_payload->>'amount_paise')::integer and method=v_method
    and split_bill_id is not distinct from v_bill_id) then
   raise exception 'Payment identity was reused with different details' using errcode='23505';
  end if;
  if v_bill_id is not null then
   update public.restaurant_split_bills b set status='paid'
    where b.restaurant_id=p_restaurant_id and b.id=v_bill_id
     and (select coalesce(sum(pt.amount_paise),0) from public.payment_transactions pt
       where pt.restaurant_id=p_restaurant_id and pt.split_bill_id=v_bill_id
        and pt.status in ('paid','partially_refunded','refunded'))>=b.total_paise;
  end if;
  update public.restaurant_orders o set status='completed',completed_at=coalesce(completed_at,now()),updated_at=now()
   where o.restaurant_id=p_restaurant_id and o.id=v_order_id and o.status='served'
    and (select coalesce(sum(pt.amount_paise),0) from public.payment_transactions pt
      where pt.restaurant_id=p_restaurant_id and pt.order_id=v_order_id
       and pt.status in ('paid','partially_refunded','refunded'))>=o.total_paise;
  return;
 end if;

 if p_entity_type='receipt_print' then
  if v_role not in ('owner','manager','cashier') then raise exception 'Receipt access required' using errcode='42501'; end if;
  v_order_id:=(p_payload->>'order_id')::uuid;
  v_bill_id:=nullif(p_payload->>'bill_id','')::uuid;
  v_key:=p_payload->>'idempotency_key';
  if p_payload->>'format' not in ('pdf','thermal') or v_key is null
   or char_length(v_key) not between 8 and 160
   or not exists(select 1 from public.restaurant_orders where restaurant_id=p_restaurant_id and id=v_order_id) then
   raise exception 'Invalid receipt print snapshot' using errcode='22023';
  end if;
  insert into public.restaurant_receipt_prints(id,restaurant_id,order_id,split_bill_id,format,idempotency_key,printed_by,printed_at)
  values(v_id,p_restaurant_id,v_order_id,v_bill_id,p_payload->>'format',v_key,p_actor_user_id,
   to_timestamp(coalesce((p_payload->>'created_at_utc_ms')::numeric,extract(epoch from now())*1000)/1000))
  on conflict (restaurant_id,id) do nothing;
  return;
 end if;

 if p_entity_type='refund' then
  if v_role not in ('owner','manager') then raise exception 'Only an owner or manager may process refunds' using errcode='42501'; end if;
  v_payment_id:=(p_payload->>'payment_id')::uuid;
  if coalesce(p_payload->>'amount_paise','') !~ '^[0-9]{1,12}$'
   or (p_payload->>'amount_paise')::integer<=0 then raise exception 'Invalid refund amount' using errcode='22023'; end if;
  select * into v_payment from public.payment_transactions where restaurant_id=p_restaurant_id
   and id=v_payment_id for update;
  if not found or v_payment.status not in ('paid','partially_refunded') then
   raise exception 'Payment is not refundable' using errcode='55000';
  end if;
  v_key:=coalesce(nullif(p_payload->>'idempotency_key',''),'sync-refund:'||p_entity_id);
  insert into public.billing_refunds(restaurant_id,payment_transaction_id,amount_paise,reason,idempotency_key,processed_by)
  values(p_restaurant_id,v_payment_id,(p_payload->>'amount_paise')::integer,
   left(coalesce(p_payload->>'reason',''),300),v_key,p_actor_user_id)
  on conflict (restaurant_id,idempotency_key) do nothing;
  if not exists(select 1 from public.billing_refunds where restaurant_id=p_restaurant_id
    and idempotency_key=v_key and payment_transaction_id=v_payment_id
    and amount_paise=(p_payload->>'amount_paise')::integer
    and reason=left(coalesce(p_payload->>'reason',''),300)) then
   raise exception 'Refund idempotency key was reused with different details' using errcode='23505';
  end if;
  select coalesce(sum(amount_paise),0)::integer into v_amount from public.billing_refunds
   where restaurant_id=p_restaurant_id and payment_transaction_id=v_payment_id;
  if v_amount>v_payment.amount_paise then raise exception 'Refunds exceed captured payment' using errcode='22003'; end if;
  update public.payment_transactions set refunded_amount_paise=v_amount,
   status=case when v_amount=amount_paise then 'refunded' else 'partially_refunded' end,
   refunded_at=case when v_amount=amount_paise then now() else refunded_at end,updated_at=now()
  where restaurant_id=p_restaurant_id and id=v_payment_id;
  return;
 end if;
end;
$$;

revoke all on function public.apply_sync_canonical_entity(uuid,uuid,text,text,text,jsonb) from public,anon,authenticated;
grant execute on function public.apply_sync_canonical_entity(uuid,uuid,text,text,text,jsonb) to service_role;
grant execute on function public.apply_sync_canonical_entity_pr6_base(uuid,uuid,text,text,text,jsonb) to service_role;

-- Correct checkout total so service charges are included in the exact amount
-- required from mixed tender entries. GST remains computed on discounted
-- taxable value; service charge is an explicit separate bill component.
create or replace function public.complete_billing_checkout(
 p_restaurant_id uuid,p_order_id uuid,p_discount_paise integer,p_tax_mode text,p_tax_rate numeric,
 p_payments jsonb,p_idempotency_key text
) returns jsonb
language plpgsql security definer set search_path=''
as $$
declare
 v_user uuid:=auth.uid(); v_order public.restaurant_orders%rowtype;
 v_subtotal bigint; v_discount integer; v_tax integer; v_total integer;
 v_paid bigint:=0; v_payment record; v_method text; v_amount integer; v_key text;
 v_taxable bigint; v_service integer;
begin
 if v_user is null then raise exception 'Authentication required' using errcode='28000'; end if;
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_idempotency_key is null or char_length(p_idempotency_key) not between 8 and 160 then raise exception 'A valid checkout reference is required' using errcode='22023'; end if;
 select * into v_order from public.restaurant_orders where id=p_order_id and restaurant_id=p_restaurant_id for update;
 if not found then raise exception 'Order not found' using errcode='P0002'; end if;
 if v_order.status in ('completed','cancelled','voided') then
  if exists(select 1 from public.payment_transactions where restaurant_id=p_restaurant_id and order_id=p_order_id and idempotency_key like p_idempotency_key||':%') then
   return jsonb_build_object('order_id',p_order_id,'status','completed','total_paise',v_order.total_paise,'idempotent',true);
  end if;
  raise exception 'This order cannot be checked out in its current state' using errcode='55000';
 end if;
 select coalesce(round(sum(quantity*unit_price_paise))::bigint,0) into v_subtotal
 from public.restaurant_order_items where restaurant_id=p_restaurant_id and order_id=p_order_id and status<>'cancelled';
 if v_subtotal<=0 or v_subtotal>100000000 then raise exception 'Order has no billable items or exceeds the checkout limit' using errcode='22003'; end if;
 if p_discount_paise is null or p_discount_paise<0 or p_discount_paise>v_subtotal then raise exception 'Invalid discount amount' using errcode='22023'; end if;
 if p_tax_mode not in ('none','cgst_sgst','igst') or p_tax_rate is null or p_tax_rate<0 or p_tax_rate>100 or (p_tax_mode='none' and p_tax_rate<>0) then raise exception 'Invalid tax configuration' using errcode='22023'; end if;
 v_discount:=p_discount_paise; v_taxable:=v_subtotal-v_discount;
 v_tax:=round(v_taxable*p_tax_rate/100.0)::integer;
 v_service:=coalesce(v_order.service_charge_paise,0);
 v_total:=(v_taxable+v_tax+v_service)::integer;
 if p_payments is null or jsonb_typeof(p_payments)<>'array' or jsonb_array_length(p_payments) not between 1 and 10 then raise exception 'Add one or more payment methods' using errcode='22023'; end if;
 for v_payment in select value from jsonb_array_elements(p_payments) loop
  v_method:=v_payment.value->>'method';
  if v_method not in ('cash','upi','card','other') then raise exception 'Unsupported payment method' using errcode='22023'; end if;
  if coalesce(v_payment.value->>'amount_paise','') !~ '^[0-9]+$' then raise exception 'Invalid payment amount' using errcode='22023'; end if;
  v_amount:=(v_payment.value->>'amount_paise')::integer;
  if v_amount<=0 then raise exception 'Payment amounts must be positive' using errcode='22023'; end if;
  v_paid:=v_paid+v_amount;
 end loop;
 if v_paid<>v_total then raise exception 'Payment total must exactly match the bill total' using errcode='22023'; end if;
 if exists(select 1 from public.payment_transactions where restaurant_id=p_restaurant_id and idempotency_key like p_idempotency_key||':%') then
  raise exception 'Checkout reference already used' using errcode='23505';
 end if;
 for v_payment in select value,ordinality from jsonb_array_elements(p_payments) with ordinality as p(value,ordinality) loop
  v_method:=v_payment.value->>'method'; v_amount:=(v_payment.value->>'amount_paise')::integer;
  v_key:=p_idempotency_key||':'||substr(md5(v_payment.ordinality::text||':'||v_method||':'||v_amount::text||':'||coalesce(v_payment.value->>'reference','')),1,24);
  insert into public.payment_transactions(restaurant_id,order_id,method,amount_paise,status,reference,idempotency_key,received_by,paid_at)
  values(p_restaurant_id,p_order_id,v_method,v_amount,'paid',nullif(left(coalesce(v_payment.value->>'reference',''),120),''),v_key,v_user,now());
 end loop;
 update public.restaurant_orders set subtotal_paise=v_subtotal::integer,discount_paise=v_discount,tax_paise=v_tax,
  total_paise=v_total,tax_mode=p_tax_mode,tax_rate=p_tax_rate,status='completed',completed_at=now(),updated_at=now()
 where id=p_order_id and restaurant_id=p_restaurant_id;
 if v_order.table_id is not null then
  update public.dining_tables set status='available',updated_at=now()
  where id=v_order.table_id and restaurant_id=p_restaurant_id
   and not exists(select 1 from public.restaurant_orders o where o.restaurant_id=p_restaurant_id and o.table_id=v_order.table_id and o.id<>p_order_id and o.status not in ('completed','cancelled','voided'));
 end if;
 return jsonb_build_object('order_id',p_order_id,'status','completed','subtotal_paise',v_subtotal,
  'discount_paise',v_discount,'service_charge_paise',v_service,'tax_paise',v_tax,
  'tax_mode',p_tax_mode,'tax_rate',p_tax_rate,'total_paise',v_total,'paid_paise',v_paid,'idempotent',false);
end;
$$;
revoke all on function public.complete_billing_checkout(uuid,uuid,integer,text,numeric,jsonb,text) from public,anon;
grant execute on function public.complete_billing_checkout(uuid,uuid,integer,text,numeric,jsonb,text) to authenticated;

-- Cash drawer actions are transactional and idempotent; the expected balance
-- reconciles opening float, cash tender, cash refunds and manual movements.
create or replace function public.open_restaurant_cash_drawer(
 p_restaurant_id uuid,p_drawer_name text,p_opening_float_paise bigint
) returns uuid language plpgsql security definer set search_path=''
as $$
declare v_user uuid:=auth.uid(); v_id uuid;
begin
 if v_user is null then raise exception 'Authentication required' using errcode='28000'; end if;
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Cash drawer access required' using errcode='42501'; end if;
 if p_opening_float_paise is null or p_opening_float_paise<0 or p_opening_float_paise>1000000000
  or char_length(trim(coalesce(p_drawer_name,'Main cash drawer'))) not between 2 and 80 then
  raise exception 'Invalid drawer opening details' using errcode='22023';
 end if;
 insert into public.restaurant_cash_drawer_sessions(restaurant_id,drawer_name,opened_by,opening_float_paise)
 values(p_restaurant_id,coalesce(nullif(trim(p_drawer_name),''),'Main cash drawer'),v_user,p_opening_float_paise)
 returning id into v_id;
 return v_id;
end; $$;

create or replace function public.record_restaurant_cash_drawer_movement(
 p_restaurant_id uuid,p_session_id uuid,p_movement_type text,p_amount_paise bigint,
 p_reason text,p_idempotency_key text,p_reference text default null
) returns uuid language plpgsql security definer set search_path=''
as $$
declare v_user uuid:=auth.uid(); v_id uuid;
begin
 if v_user is null then raise exception 'Authentication required' using errcode='28000'; end if;
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Cash drawer access required' using errcode='42501'; end if;
 if p_movement_type not in ('cash_in','cash_out') or p_amount_paise not between 1 and 100000000
  or char_length(trim(coalesce(p_reason,''))) not between 3 and 240
  or p_idempotency_key is null or char_length(p_idempotency_key) not between 8 and 160 then
  raise exception 'Invalid cash movement' using errcode='22023';
 end if;
 perform pg_advisory_xact_lock(hashtextextended(p_restaurant_id::text||':'||p_idempotency_key,0));
 if not exists(select 1 from public.restaurant_cash_drawer_sessions where restaurant_id=p_restaurant_id and id=p_session_id and status='open' for update) then
  raise exception 'An open cash drawer session is required' using errcode='55000';
 end if;
 select id into v_id from public.restaurant_cash_drawer_movements
  where restaurant_id=p_restaurant_id and idempotency_key=p_idempotency_key;
 if v_id is not null then
  if not exists(select 1 from public.restaurant_cash_drawer_movements
   where restaurant_id=p_restaurant_id and id=v_id and session_id=p_session_id
    and movement_type=p_movement_type and amount_paise=p_amount_paise
    and reason=trim(p_reason) and reference is not distinct from nullif(left(p_reference,120),'')) then
   raise exception 'Cash movement idempotency key was reused with different details' using errcode='23505';
  end if;
  return v_id;
 end if;
 insert into public.restaurant_cash_drawer_movements(restaurant_id,session_id,movement_type,amount_paise,reason,reference,idempotency_key,created_by)
 values(p_restaurant_id,p_session_id,p_movement_type,p_amount_paise,trim(p_reason),nullif(left(p_reference,120),''),p_idempotency_key,v_user)
 returning id into v_id;
 return v_id;
end; $$;

create or replace function public.close_restaurant_cash_drawer(
 p_restaurant_id uuid,p_session_id uuid,p_actual_cash_paise bigint,p_closing_note text default null
) returns jsonb language plpgsql security definer set search_path=''
as $$
declare v_user uuid:=auth.uid(); v_session public.restaurant_cash_drawer_sessions%rowtype;
 v_cash_sales bigint; v_cash_refunds bigint; v_in bigint; v_out bigint; v_expected bigint; v_variance bigint;
begin
 if v_user is null then raise exception 'Authentication required' using errcode='28000'; end if;
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Cash drawer access required' using errcode='42501'; end if;
 if p_actual_cash_paise is null or p_actual_cash_paise<0 or char_length(coalesce(p_closing_note,''))>500 then raise exception 'Invalid closing count' using errcode='22023'; end if;
 select * into v_session from public.restaurant_cash_drawer_sessions where restaurant_id=p_restaurant_id and id=p_session_id for update;
 if not found or v_session.status<>'open' then raise exception 'Open cash drawer session not found' using errcode='55000'; end if;
 select coalesce(sum(amount_paise),0) into v_cash_sales from public.payment_transactions
  where restaurant_id=p_restaurant_id and method='cash' and status in ('paid','partially_refunded','refunded')
   and paid_at>=v_session.opened_at and paid_at<=now();
 select coalesce(sum(br.amount_paise),0) into v_cash_refunds from public.billing_refunds br
  join public.payment_transactions pt on pt.restaurant_id=br.restaurant_id and pt.id=br.payment_transaction_id
  where br.restaurant_id=p_restaurant_id and pt.method='cash' and br.created_at>=v_session.opened_at;
 select coalesce(sum(amount_paise) filter(where movement_type='cash_in'),0),
        coalesce(sum(amount_paise) filter(where movement_type='cash_out'),0)
  into v_in,v_out from public.restaurant_cash_drawer_movements
  where restaurant_id=p_restaurant_id and session_id=p_session_id;
 v_expected:=v_session.opening_float_paise+v_cash_sales-v_cash_refunds+v_in-v_out;
 if v_expected<0 then raise exception 'Cash ledger has a negative expected balance' using errcode='55000'; end if;
 v_variance:=p_actual_cash_paise-v_expected;
 update public.restaurant_cash_drawer_sessions set status='closed',closed_by=v_user,closed_at=now(),
  expected_cash_paise=v_expected,actual_cash_paise=p_actual_cash_paise,variance_paise=v_variance,
  closing_note=nullif(trim(p_closing_note),''),updated_at=now()
 where restaurant_id=p_restaurant_id and id=p_session_id;
 return jsonb_build_object('session_id',p_session_id,'expected_cash_paise',v_expected,
  'actual_cash_paise',p_actual_cash_paise,'variance_paise',v_variance,'status','closed');
end; $$;

create or replace function public.issue_restaurant_credit_note(
 p_restaurant_id uuid,p_refund_id uuid,p_reason text,p_idempotency_key text
) returns jsonb language plpgsql security definer set search_path=''
as $$
declare v_user uuid:=auth.uid(); v_refund public.billing_refunds%rowtype;
 v_payment public.payment_transactions%rowtype; v_order public.restaurant_orders%rowtype;
 v_total bigint; v_taxable bigint; v_cgst bigint; v_sgst bigint; v_igst bigint; v_id uuid;
begin
 if v_user is null then raise exception 'Authentication required' using errcode='28000'; end if;
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then raise exception 'Credit-note approval requires owner or manager access' using errcode='42501'; end if;
 if char_length(trim(coalesce(p_reason,''))) not between 3 and 300
  or p_idempotency_key is null or char_length(p_idempotency_key) not between 8 and 160 then
  raise exception 'A reason and idempotency key are required' using errcode='22023';
 end if;
 select * into v_refund from public.billing_refunds where restaurant_id=p_restaurant_id and id=p_refund_id for update;
 if not found then raise exception 'Refund not found' using errcode='P0002'; end if;
 if exists(select 1 from public.restaurant_credit_notes where restaurant_id=p_restaurant_id and idempotency_key=p_idempotency_key) then
  return (select jsonb_build_object('id',id,'credit_note_number',credit_note_number,'idempotent',true)
   from public.restaurant_credit_notes where restaurant_id=p_restaurant_id and idempotency_key=p_idempotency_key);
 end if;
 select * into v_payment from public.payment_transactions where restaurant_id=p_restaurant_id and id=v_refund.payment_transaction_id;
 select * into v_order from public.restaurant_orders where restaurant_id=p_restaurant_id and id=v_payment.order_id;
 v_total:=v_refund.amount_paise;
 v_taxable:=case when v_order.total_paise=0 then 0 else round(v_total*(v_order.subtotal_paise-v_order.discount_paise)::numeric/v_order.total_paise)::bigint end;
 v_cgst:=case when v_order.total_paise=0 then 0 else round(v_total*v_order.cgst_paise::numeric/v_order.total_paise)::bigint end;
 v_sgst:=case when v_order.total_paise=0 then 0 else round(v_total*v_order.sgst_paise::numeric/v_order.total_paise)::bigint end;
 v_igst:=case when v_order.total_paise=0 then 0 else round(v_total*v_order.igst_paise::numeric/v_order.total_paise)::bigint end;
 -- Normalize rounding to the actual refunded amount while preserving GST components.
 if v_taxable+v_cgst+v_sgst+v_igst<>v_total then
  v_taxable:=greatest(0,v_total-v_cgst-v_sgst-v_igst);
 end if;
 insert into public.restaurant_credit_notes(restaurant_id,order_id,payment_transaction_id,billing_refund_id,
  idempotency_key,reason,total_paise,taxable_paise,cgst_paise,sgst_paise,igst_paise,issued_by)
 values(p_restaurant_id,v_order.id,v_payment.id,v_refund.id,p_idempotency_key,trim(p_reason),
  v_total,v_taxable,v_cgst,v_sgst,v_igst,v_user)
 returning id into v_id;
 return (select jsonb_build_object('id',id,'credit_note_number',credit_note_number,'total_paise',total_paise,'idempotent',false)
  from public.restaurant_credit_notes where id=v_id and restaurant_id=p_restaurant_id);
end; $$;

revoke all on function public.open_restaurant_cash_drawer(uuid,text,bigint) from public,anon;
revoke all on function public.record_restaurant_cash_drawer_movement(uuid,uuid,text,bigint,text,text,text) from public,anon;
revoke all on function public.close_restaurant_cash_drawer(uuid,uuid,bigint,text) from public,anon;
revoke all on function public.issue_restaurant_credit_note(uuid,uuid,text,text) from public,anon;
grant execute on function public.open_restaurant_cash_drawer(uuid,text,bigint) to authenticated;
grant execute on function public.record_restaurant_cash_drawer_movement(uuid,uuid,text,bigint,text,text,text) to authenticated;
grant execute on function public.close_restaurant_cash_drawer(uuid,uuid,bigint,text) to authenticated;
grant execute on function public.issue_restaurant_credit_note(uuid,uuid,text,text) to authenticated;

commit;
notify pgrst,'reload schema';


-- Rebind the trusted ingestion entry point to the PR6 financial-aware handler.
create or replace function public.ingest_sync_operation(
  p_actor_user_id uuid,
  p_restaurant_id uuid,
  p_device_id uuid,
  p_idempotency_key text,
  p_entity_type text,
  p_entity_id text,
  p_operation text,
  p_schema_version integer,
  p_payload jsonb
) returns jsonb
language plpgsql security definer set search_path=''
as $$
declare
  v_existing public.sync_operation_receipts%rowtype;
  v_receipt_id uuid;
  v_change_id uuid;
  v_sequence_id bigint;
  v_app_role text;
begin
  if p_actor_user_id is null or p_restaurant_id is null or p_device_id is null then
    raise exception 'Actor, restaurant and device are required' using errcode='22023';
  end if;
  if not exists(select 1 from public.restaurant_memberships m join public.restaurants r on r.id=m.restaurant_id
    where m.restaurant_id=p_restaurant_id and m.user_id=p_actor_user_id and m.status='active' and r.status='active') then
    raise exception 'Active restaurant membership required' using errcode='42501';
  end if;
  select d.app_role into v_app_role from public.pos_devices d
   where d.id=p_device_id and d.restaurant_id=p_restaurant_id and d.status='active';
  if not found then raise exception 'Active POS device required' using errcode='42501'; end if;
  if not public.restaurant_has_app_entitlement(p_restaurant_id,v_app_role) then
    raise exception 'An active subscription with this POS app entitlement is required' using errcode='42501';
  end if;
  if p_idempotency_key is null or char_length(p_idempotency_key) not between 8 and 160
   or p_entity_type is null or char_length(p_entity_type) not between 1 and 80
   or p_entity_id is null or char_length(p_entity_id) not between 1 and 160
   or p_operation not in ('upsert','delete','command') or p_schema_version is null or p_schema_version<1
   or p_payload is null or jsonb_typeof(p_payload)<>'object' then
    raise exception 'Invalid sync operation' using errcode='22023';
  end if;
  insert into public.sync_operation_receipts(restaurant_id,device_id,actor_user_id,idempotency_key,
    entity_type,entity_id,operation,schema_version,payload,outcome)
  values(p_restaurant_id,p_device_id,p_actor_user_id,p_idempotency_key,p_entity_type,p_entity_id,
    p_operation,p_schema_version,p_payload,'accepted')
  on conflict (restaurant_id,device_id,idempotency_key) do nothing returning id into v_receipt_id;
  if v_receipt_id is null then
    select * into v_existing from public.sync_operation_receipts
     where restaurant_id=p_restaurant_id and device_id=p_device_id and idempotency_key=p_idempotency_key;
    if v_existing.payload<>p_payload or v_existing.entity_type<>p_entity_type or v_existing.entity_id<>p_entity_id
     or v_existing.operation<>p_operation or v_existing.schema_version<>p_schema_version then
      raise exception 'Idempotency key was already used for a different operation' using errcode='22023';
    end if;
    return jsonb_build_object('status','duplicate','receipt_id',v_existing.id,
      'change_id',v_existing.response->'change_id','sequence_id',v_existing.response->'sequence_id');
  end if;
  perform public.apply_sync_canonical_entity(p_actor_user_id,p_restaurant_id,p_entity_type,
    p_entity_id,p_operation,p_payload);
  insert into public.cloud_change_events(restaurant_id,source_device_id,entity_type,entity_id,operation,schema_version,payload)
  values(p_restaurant_id,p_device_id,p_entity_type,p_entity_id,p_operation,p_schema_version,p_payload)
  returning id,sequence_id into v_change_id,v_sequence_id;
  update public.sync_operation_receipts set response=jsonb_build_object('change_id',v_change_id,'sequence_id',v_sequence_id)
   where id=v_receipt_id;
  update public.pos_devices set last_seen_at=now(),updated_at=now() where id=p_device_id and restaurant_id=p_restaurant_id;
  insert into public.audit_events(restaurant_id,actor_user_id,device_id,action,entity_type,entity_id)
  values(p_restaurant_id,p_actor_user_id,p_device_id,'sync_operation_applied',p_entity_type,p_entity_id);
  return jsonb_build_object('status','accepted','receipt_id',v_receipt_id,'change_id',v_change_id,'sequence_id',v_sequence_id);
end;
$$;
revoke all on function public.ingest_sync_operation(uuid,uuid,uuid,text,text,text,text,integer,jsonb) from public,anon,authenticated;
grant execute on function public.ingest_sync_operation(uuid,uuid,uuid,text,text,text,text,integer,jsonb) to service_role;
