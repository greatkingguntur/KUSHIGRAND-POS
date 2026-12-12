-- DM-PR6: delivery payment ledger, marketplace payout reconciliation and delivery analytics.
begin;

create table if not exists public.delivery_payments (
 id uuid primary key default gen_random_uuid(),
 restaurant_id uuid not null,
 delivery_order_id uuid not null,
 payment_method text not null check(payment_method in ('cod','upi','razorpay','online')),
 provider_key text not null default 'manual' check(provider_key in ('manual','razorpay','swiggy','zomato','upi')),
 provider_payment_id text,
 idempotency_key text not null,
 amount_paise bigint not null check(amount_paise>0),
 currency_code char(3) not null default 'INR' check(currency_code='INR'),
 payment_status text not null default 'pending' check(payment_status in ('pending','authorized','captured','failed','cancelled')),
 failure_code text,
 failure_message text,
 paid_at timestamptz,
 metadata jsonb not null default '{}'::jsonb check(jsonb_typeof(metadata)='object'),
 created_by uuid references auth.users(id) on delete set null,
 created_at timestamptz not null default now(),
 updated_at timestamptz not null default now(),
 unique(restaurant_id,id),
 unique(restaurant_id,idempotency_key),
 foreign key(restaurant_id,delivery_order_id) references public.delivery_orders(restaurant_id,id) on delete restrict
);
create unique index if not exists delivery_payments_provider_uidx
 on public.delivery_payments(provider_key,provider_payment_id) where provider_payment_id is not null;
create index if not exists delivery_payments_order_idx
 on public.delivery_payments(restaurant_id,delivery_order_id,created_at desc);

create table if not exists public.delivery_payment_refunds (
 id uuid primary key default gen_random_uuid(),
 restaurant_id uuid not null,
 payment_id uuid not null,
 delivery_order_id uuid not null,
 provider_refund_id text,
 idempotency_key text not null,
 amount_paise bigint not null check(amount_paise>0),
 refund_status text not null default 'pending' check(refund_status in ('pending','processed','failed','cancelled')),
 reason text not null default '',
 processed_at timestamptz,
 created_by uuid references auth.users(id) on delete set null,
 created_at timestamptz not null default now(),
 unique(restaurant_id,idempotency_key),
 foreign key(restaurant_id,payment_id) references public.delivery_payments(restaurant_id,id) on delete restrict,
 foreign key(restaurant_id,delivery_order_id) references public.delivery_orders(restaurant_id,id) on delete restrict
);
create unique index if not exists delivery_refunds_provider_uidx
 on public.delivery_payment_refunds(provider_refund_id) where provider_refund_id is not null;

create table if not exists public.delivery_settlement_batches (
 id uuid primary key default gen_random_uuid(),
 restaurant_id uuid not null references public.restaurants(id) on delete restrict,
 connection_id uuid not null,
 provider_key text not null check(provider_key in ('swiggy','zomato')),
 external_settlement_id text not null,
 period_start timestamptz,
 period_end timestamptz,
 currency_code char(3) not null default 'INR' check(currency_code='INR'),
 reported_line_count integer not null default 0 check(reported_line_count between 0 and 5000),
 batch_status text not null default 'received' check(batch_status in ('received','reconciled','needs_review','failed')),
 received_at timestamptz not null default now(),
 unique(restaurant_id,id),
 unique(restaurant_id,provider_key,external_settlement_id),
 foreign key(restaurant_id,connection_id) references public.delivery_partner_connections(restaurant_id,id) on delete restrict
);
create table if not exists public.delivery_settlement_lines (
 id uuid primary key default gen_random_uuid(),
 restaurant_id uuid not null,
 batch_id uuid not null,
 delivery_order_id uuid,
 external_line_id text not null,
 external_order_id text,
 gross_sales_paise bigint not null check(gross_sales_paise>=0),
 commission_paise bigint not null default 0 check(commission_paise>=0),
 delivery_fee_paise bigint not null default 0 check(delivery_fee_paise>=0),
 discount_paise bigint not null default 0 check(discount_paise>=0),
 promotional_cost_paise bigint not null default 0 check(promotional_cost_paise>=0),
 tax_withheld_paise bigint not null default 0 check(tax_withheld_paise>=0),
 other_adjustment_paise bigint not null default 0,
 refund_paise bigint not null default 0 check(refund_paise>=0),
 net_payout_paise bigint not null check(net_payout_paise>=0),
 expected_net_payout_paise bigint,
 variance_paise bigint,
 line_status text not null default 'unmatched' check(line_status in ('matched','variance','unmatched','not_comparable')),
 created_at timestamptz not null default now(),
 unique(restaurant_id,batch_id,external_line_id),
 foreign key(restaurant_id,batch_id) references public.delivery_settlement_batches(restaurant_id,id) on delete restrict,
 foreign key(restaurant_id,delivery_order_id) references public.delivery_orders(restaurant_id,id) on delete restrict
);
create index if not exists delivery_settlement_period_idx on public.delivery_settlement_batches(restaurant_id,provider_key,period_end desc);
create index if not exists delivery_settlement_lines_order_idx on public.delivery_settlement_lines(restaurant_id,delivery_order_id) where delivery_order_id is not null;

alter table public.delivery_payments enable row level security;
alter table public.delivery_payment_refunds enable row level security;
alter table public.delivery_settlement_batches enable row level security;
alter table public.delivery_settlement_lines enable row level security;
revoke all on public.delivery_payments,public.delivery_payment_refunds,public.delivery_settlement_batches,public.delivery_settlement_lines from anon,authenticated;
grant select on public.delivery_payments,public.delivery_payment_refunds,public.delivery_settlement_batches,public.delivery_settlement_lines to authenticated;
create policy delivery_payments_admin_read on public.delivery_payments for select to authenticated using(public.has_restaurant_role(restaurant_id,array['owner','manager']));
create policy delivery_refunds_admin_read on public.delivery_payment_refunds for select to authenticated using(public.has_restaurant_role(restaurant_id,array['owner','manager']));
create policy delivery_settlements_admin_read on public.delivery_settlement_batches for select to authenticated using(public.has_restaurant_role(restaurant_id,array['owner','manager']));
create policy delivery_settlement_lines_admin_read on public.delivery_settlement_lines for select to authenticated using(public.has_restaurant_role(restaurant_id,array['owner','manager']));

-- Idempotent payment capture/failure recording. User initiated COD/UPI records are owner/manager only;
-- provider webhooks must use service_role and provide the provider's immutable payment identifier.
create or replace function public.record_delivery_payment(
 p_restaurant_id uuid,p_delivery_order_id uuid,p_payment_method text,p_provider_key text,
 p_idempotency_key text,p_amount_paise bigint,p_payment_status text,
 p_provider_payment_id text default null,p_failure_code text default null,
 p_failure_message text default null,p_metadata jsonb default '{}'::jsonb
) returns uuid language plpgsql security definer set search_path='' as $$
declare v_order public.delivery_orders%rowtype; v_id uuid; v_existing uuid;
begin
 if coalesce(auth.role(),'')<>'service_role' and
   (auth.uid() is null or not public.has_restaurant_role(p_restaurant_id,array['owner','manager'])) then
  raise exception 'delivery_payment_access_denied' using errcode='42501';
 end if;
 if p_payment_method not in ('cod','upi','razorpay','online') or p_provider_key not in ('manual','razorpay','swiggy','zomato','upi')
  or p_payment_status not in ('pending','authorized','captured','failed','cancelled')
  or nullif(trim(coalesce(p_idempotency_key,'')),'') is null or p_amount_paise<=0
  or jsonb_typeof(coalesce(p_metadata,'{}'::jsonb))<>'object' then
  raise exception 'invalid_delivery_payment' using errcode='22023';
 end if;
 select * into v_order from public.delivery_orders where restaurant_id=p_restaurant_id and id=p_delivery_order_id for update;
 if not found then raise exception 'delivery_order_not_found' using errcode='P0002'; end if;
 select id into v_existing from public.delivery_payments where restaurant_id=p_restaurant_id and idempotency_key=p_idempotency_key;
 if v_existing is not null then return v_existing; end if;
 if p_payment_status='captured' and p_amount_paise>v_order.total_paise then
  raise exception 'payment_exceeds_delivery_order_total' using errcode='22023';
 end if;
 insert into public.delivery_payments(restaurant_id,delivery_order_id,payment_method,provider_key,provider_payment_id,
  idempotency_key,amount_paise,payment_status,failure_code,failure_message,paid_at,metadata,created_by)
 values(p_restaurant_id,p_delivery_order_id,p_payment_method,p_provider_key,nullif(trim(coalesce(p_provider_payment_id,'')),''),
  trim(p_idempotency_key),p_amount_paise,p_payment_status,p_failure_code,p_failure_message,
  case when p_payment_status='captured' then now() else null end,coalesce(p_metadata,'{}'::jsonb),auth.uid())
 returning id into v_id;
 return v_id;
end $$;
revoke all on function public.record_delivery_payment(uuid,uuid,text,text,text,bigint,text,text,text,text,jsonb) from public,anon;
grant execute on function public.record_delivery_payment(uuid,uuid,text,text,text,bigint,text,text,text,text,jsonb) to authenticated,service_role;

create or replace function public.record_delivery_refund(
 p_restaurant_id uuid,p_payment_id uuid,p_idempotency_key text,p_amount_paise bigint,
 p_reason text,p_refund_status text default 'pending',p_provider_refund_id text default null
) returns uuid language plpgsql security definer set search_path='' as $$
declare v_payment public.delivery_payments%rowtype; v_refund uuid; v_total bigint;
begin
 if coalesce(auth.role(),'')<>'service_role' and
   (auth.uid() is null or not public.has_restaurant_role(p_restaurant_id,array['owner','manager'])) then
  raise exception 'delivery_refund_access_denied' using errcode='42501';
 end if;
 select * into v_payment from public.delivery_payments where restaurant_id=p_restaurant_id and id=p_payment_id for update;
 if not found or v_payment.payment_status<>'captured' then raise exception 'captured_payment_required' using errcode='55000'; end if;
 if p_amount_paise<=0 or p_refund_status not in ('pending','processed','failed','cancelled')
  or nullif(trim(coalesce(p_idempotency_key,'')),'') is null then raise exception 'invalid_delivery_refund' using errcode='22023'; end if;
 select coalesce(sum(amount_paise),0) into v_total from public.delivery_payment_refunds
  where restaurant_id=p_restaurant_id and payment_id=p_payment_id and refund_status in ('pending','processed');
 if v_total+p_amount_paise>v_payment.amount_paise then raise exception 'refund_exceeds_captured_payment' using errcode='22023'; end if;
 insert into public.delivery_payment_refunds(restaurant_id,payment_id,delivery_order_id,provider_refund_id,idempotency_key,amount_paise,refund_status,reason,processed_at,created_by)
 values(p_restaurant_id,p_payment_id,v_payment.delivery_order_id,nullif(trim(coalesce(p_provider_refund_id,'')),''),trim(p_idempotency_key),p_amount_paise,p_refund_status,coalesce(p_reason,''),case when p_refund_status='processed' then now() end,auth.uid())
 on conflict(restaurant_id,idempotency_key) do nothing returning id into v_refund;
 if v_refund is null then select id into v_refund from public.delivery_payment_refunds where restaurant_id=p_restaurant_id and idempotency_key=p_idempotency_key; end if;
 return v_refund;
end $$;
revoke all on function public.record_delivery_refund(uuid,uuid,text,bigint,text,text,text) from public,anon;
grant execute on function public.record_delivery_refund(uuid,uuid,text,bigint,text,text,text) to authenticated,service_role;

-- Normalized settlement import. Provider-specific statement/API parsing is performed by the authorized adapter.
create or replace function public.ingest_delivery_settlement(
 p_restaurant_id uuid,p_connection_id uuid,p_provider_key text,p_external_settlement_id text,
 p_period_start timestamptz,p_period_end timestamptz,p_lines jsonb
) returns table(batch_id uuid,inserted boolean,inserted_lines integer)
language plpgsql security definer set search_path='' as $$
declare v_batch uuid; v_inserted boolean:=false; v_expected integer; v_added integer:=0; v_state text;
begin
 if coalesce(auth.role(),'')<>'service_role' then raise exception 'service_role_required' using errcode='42501'; end if;
 if p_provider_key not in ('swiggy','zomato') or nullif(trim(coalesce(p_external_settlement_id,'')),'') is null
  or jsonb_typeof(p_lines)<>'array' or jsonb_array_length(p_lines)<1 or jsonb_array_length(p_lines)>5000
  or (p_period_start is not null and p_period_end is not null and p_period_end<p_period_start) then
  raise exception 'invalid_delivery_settlement_batch' using errcode='22023';
 end if;
 select connection_status into v_state from public.delivery_partner_connections
  where restaurant_id=p_restaurant_id and id=p_connection_id and provider_key=p_provider_key for share;
 if v_state is distinct from 'active' then raise exception 'marketplace_connection_not_active' using errcode='55000'; end if;
 v_expected:=jsonb_array_length(p_lines);
 insert into public.delivery_settlement_batches(restaurant_id,connection_id,provider_key,external_settlement_id,period_start,period_end,reported_line_count)
 values(p_restaurant_id,p_connection_id,p_provider_key,trim(p_external_settlement_id),p_period_start,p_period_end,v_expected)
 on conflict(restaurant_id,provider_key,external_settlement_id) do nothing returning id into v_batch;
 v_inserted:=v_batch is not null;
 if v_batch is null then
  select id into v_batch from public.delivery_settlement_batches where restaurant_id=p_restaurant_id and provider_key=p_provider_key and external_settlement_id=trim(p_external_settlement_id);
  return query select v_batch,false,0; return;
 end if;
 insert into public.delivery_settlement_lines(restaurant_id,batch_id,delivery_order_id,external_line_id,external_order_id,
  gross_sales_paise,commission_paise,delivery_fee_paise,discount_paise,promotional_cost_paise,tax_withheld_paise,
  other_adjustment_paise,refund_paise,net_payout_paise,expected_net_payout_paise,variance_paise,line_status)
 select p_restaurant_id,v_batch,dol.delivery_order_id,x.external_line_id,x.external_order_id,
  x.gross_sales_paise,coalesce(x.commission_paise,0),coalesce(x.delivery_fee_paise,0),coalesce(x.discount_paise,0),
  coalesce(x.promotional_cost_paise,0),coalesce(x.tax_withheld_paise,0),coalesce(x.other_adjustment_paise,0),
  coalesce(x.refund_paise,0),x.net_payout_paise,
  case when dol.delivery_order_id is null then null else x.gross_sales_paise-coalesce(x.commission_paise,0)-coalesce(x.discount_paise,0)-coalesce(x.promotional_cost_paise,0)-coalesce(x.tax_withheld_paise,0)-coalesce(x.refund_paise,0)+coalesce(x.other_adjustment_paise,0) end,
  case when dol.delivery_order_id is null then null else x.net_payout_paise-(x.gross_sales_paise-coalesce(x.commission_paise,0)-coalesce(x.discount_paise,0)-coalesce(x.promotional_cost_paise,0)-coalesce(x.tax_withheld_paise,0)-coalesce(x.refund_paise,0)+coalesce(x.other_adjustment_paise,0)) end,
  case when dol.delivery_order_id is null then 'unmatched' when x.net_payout_paise=(x.gross_sales_paise-coalesce(x.commission_paise,0)-coalesce(x.discount_paise,0)-coalesce(x.promotional_cost_paise,0)-coalesce(x.tax_withheld_paise,0)-coalesce(x.refund_paise,0)+coalesce(x.other_adjustment_paise,0)) then 'matched' else 'variance' end
 from jsonb_to_recordset(p_lines) x(external_line_id text,external_order_id text,gross_sales_paise bigint,commission_paise bigint,delivery_fee_paise bigint,discount_paise bigint,promotional_cost_paise bigint,tax_withheld_paise bigint,other_adjustment_paise bigint,refund_paise bigint,net_payout_paise bigint)
 left join public.delivery_marketplace_order_links dol on dol.restaurant_id=p_restaurant_id and dol.connection_id=p_connection_id and dol.provider_order_id=x.external_order_id
 where x.external_line_id is not null and char_length(trim(x.external_line_id)) between 1 and 200
  and x.gross_sales_paise>=0 and coalesce(x.commission_paise,0)>=0 and coalesce(x.delivery_fee_paise,0)>=0
  and coalesce(x.discount_paise,0)>=0 and coalesce(x.promotional_cost_paise,0)>=0 and coalesce(x.tax_withheld_paise,0)>=0
  and coalesce(x.refund_paise,0)>=0 and x.net_payout_paise>=0
 on conflict(restaurant_id,batch_id,external_line_id) do nothing;
 get diagnostics v_added=row_count;
 if v_added<>v_expected then raise exception 'invalid_or_duplicate_delivery_settlement_lines' using errcode='22023'; end if;
 update public.delivery_settlement_batches set batch_status=case when exists(
  select 1 from public.delivery_settlement_lines where restaurant_id=p_restaurant_id and batch_id=v_batch and line_status<>'matched'
 ) then 'needs_review' else 'reconciled' end where restaurant_id=p_restaurant_id and id=v_batch;
 return query select v_batch,v_inserted,v_added;
end $$;
revoke all on function public.ingest_delivery_settlement(uuid,uuid,text,text,timestamptz,timestamptz,jsonb) from public,anon,authenticated;
grant execute on function public.ingest_delivery_settlement(uuid,uuid,text,text,timestamptz,timestamptz,jsonb) to service_role;

create or replace view public.delivery_financial_analytics with (security_invoker=true) as
select d.restaurant_id,d.id as delivery_order_id,d.order_number,d.source,d.status,d.created_at,
 d.accepted_at,d.preparation_started_at,d.ready_at,d.picked_up_at,d.delivered_at,
 d.subtotal_paise as gross_item_sales_paise,d.tax_paise,d.delivery_fee_paise,
 d.discount_paise as order_discount_paise,d.total_paise,
 coalesce(pay.captured_paise,0) as captured_payment_paise,
 coalesce(ref.refunded_paise,0) as refunded_paise,
 coalesce(sett.commission_paise,0) as marketplace_commission_paise,
 coalesce(sett.promotional_cost_paise,0) as promotional_cost_paise,
 coalesce(sett.net_payout_paise,0) as marketplace_net_payout_paise,
 coalesce(rider.rider_cost_paise,0) as rider_cost_paise,
 extract(epoch from (d.ready_at-d.preparation_started_at))/60.0 as preparation_minutes_actual,
 extract(epoch from (d.delivered_at-d.picked_up_at))/60.0 as delivery_minutes_actual,
 (d.delivered_at is not null and d.promised_at is not null and d.delivered_at>d.promised_at) as delivered_late,
 case when d.delivered_at is not null and d.picked_up_at is not null then true else false end as delivery_completed
from public.delivery_orders d
left join lateral(select sum(amount_paise) captured_paise from public.delivery_payments p where p.restaurant_id=d.restaurant_id and p.delivery_order_id=d.id and p.payment_status='captured') pay on true
left join lateral(select sum(amount_paise) refunded_paise from public.delivery_payment_refunds r where r.restaurant_id=d.restaurant_id and r.delivery_order_id=d.id and r.refund_status='processed') ref on true
left join lateral(select sum(l.commission_paise) commission_paise,sum(l.promotional_cost_paise) promotional_cost_paise,sum(l.net_payout_paise) net_payout_paise from public.delivery_settlement_lines l where l.restaurant_id=d.restaurant_id and l.delivery_order_id=d.id) sett on true
left join lateral(select sum(r.incentive_per_delivery_paise) rider_cost_paise from public.delivery_rider_assignments a join public.delivery_riders r on r.restaurant_id=a.restaurant_id and r.id=a.rider_id where a.restaurant_id=d.restaurant_id and a.delivery_order_id=d.id and a.status='completed') rider on true;
grant select on public.delivery_financial_analytics to authenticated;

commit;
notify pgrst,'reload schema';
