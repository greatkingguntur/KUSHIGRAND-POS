-- PR4G: tenant-safe laundry reporting and operational audit views.
-- Built on the laundry order, workflow, linen and folio foundations already in main.
begin;

create index if not exists hotel_laundry_orders_received_reporting_idx
  on public.hotel_laundry_orders (hotel_id, received_at, status);
create index if not exists hotel_laundry_orders_billing_reporting_idx
  on public.hotel_laundry_orders (hotel_id, billing_status, received_at);
create index if not exists hotel_laundry_status_events_audit_idx
  on public.hotel_laundry_status_events (hotel_id, created_at desc, order_id);
create index if not exists hotel_laundry_items_service_reporting_idx
  on public.hotel_laundry_order_items (hotel_id, service_id, order_id);
create index if not exists hotel_linen_items_reorder_reporting_idx
  on public.hotel_linen_items (hotel_id, is_active, on_hand, reorder_level);

-- Daily intake and fulfillment totals. security_invoker ensures underlying RLS
-- policies are evaluated as the requesting authenticated user.
create or replace view public.hotel_laundry_daily_summary
with (security_invoker = true) as
select
  o.hotel_id,
  date_trunc('day', o.received_at)::date as business_date,
  count(*) as order_count,
  count(*) filter (where o.status = 'delivered') as delivered_count,
  count(*) filter (where o.status = 'cancelled') as cancelled_count,
  coalesce(sum(o.total_amount), 0)::numeric(14,2) as order_value,
  coalesce(sum(o.total_amount) filter (where o.billing_status in ('posted','paid')), 0)::numeric(14,2) as posted_value,
  coalesce(sum(o.total_amount) filter (where o.billing_status = 'unposted'), 0)::numeric(14,2) as unposted_value
from public.hotel_laundry_orders o
group by o.hotel_id, date_trunc('day', o.received_at)::date;

-- Current work pipeline by hotel and status.
create or replace view public.hotel_laundry_status_summary
with (security_invoker = true) as
select
  o.hotel_id,
  o.status,
  count(*) as order_count,
  coalesce(sum(o.total_amount), 0)::numeric(14,2) as order_value,
  min(o.received_at) as oldest_received_at
from public.hotel_laundry_orders o
group by o.hotel_id, o.status;

-- Service performance and sales; cancelled orders are excluded.
create or replace view public.hotel_laundry_service_summary
with (security_invoker = true) as
select
  i.hotel_id,
  i.service_id,
  i.service_name_snapshot,
  count(distinct i.order_id) as order_count,
  coalesce(sum(i.quantity), 0)::numeric(14,2) as quantity_processed,
  coalesce(sum(i.line_total), 0)::numeric(14,2) as service_value
from public.hotel_laundry_order_items i
join public.hotel_laundry_orders o
  on o.hotel_id = i.hotel_id and o.id = i.order_id
where o.status <> 'cancelled'
group by i.hotel_id, i.service_id, i.service_name_snapshot;

-- Reorder candidates, scoped through the linen table's member RLS policy.
create or replace view public.hotel_linen_reorder_alerts
with (security_invoker = true) as
select
  li.hotel_id,
  li.id as linen_item_id,
  li.item_code,
  li.item_name,
  li.category,
  li.on_hand,
  li.reorder_level,
  li.unit_name,
  (li.reorder_level - li.on_hand)::numeric(14,2) as suggested_reorder_quantity
from public.hotel_linen_items li
where li.is_active and li.on_hand <= li.reorder_level;

-- Read-only operational audit trail for laundry order state changes.
create or replace view public.hotel_laundry_order_audit
with (security_invoker = true) as
select
  e.hotel_id,
  e.id as event_id,
  e.order_id,
  o.order_number,
  e.from_status,
  e.to_status,
  e.notes,
  e.actor_user_id,
  e.created_at as event_at
from public.hotel_laundry_status_events e
join public.hotel_laundry_orders o
  on o.hotel_id = e.hotel_id and o.id = e.order_id;

revoke all on public.hotel_laundry_daily_summary,
  public.hotel_laundry_status_summary,
  public.hotel_laundry_service_summary,
  public.hotel_linen_reorder_alerts,
  public.hotel_laundry_order_audit from anon, public;
grant select on public.hotel_laundry_daily_summary,
  public.hotel_laundry_status_summary,
  public.hotel_laundry_service_summary,
  public.hotel_linen_reorder_alerts,
  public.hotel_laundry_order_audit to authenticated;

commit;
