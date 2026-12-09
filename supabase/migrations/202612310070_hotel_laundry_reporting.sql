-- PR4G: operational reporting views, scoped to the caller's hotel memberships.
begin;
create index if not exists hotel_laundry_orders_received_reporting_idx
 on public.hotel_laundry_orders(hotel_id,received_at,status);
create index if not exists hotel_laundry_orders_billing_reporting_idx
 on public.hotel_laundry_orders(hotel_id,billing_status,received_at);
create or replace view public.hotel_laundry_daily_summary
with (security_invoker=true) as
 select hotel_id,date_trunc('day',received_at)::date as business_date,
        count(*) as order_count,
        count(*) filter(where status='delivered') as delivered_count,
        count(*) filter(where status='cancelled') as cancelled_count,
        sum(total_amount) as order_value,
        sum(total_amount) filter(where billing_status in ('posted','paid')) as posted_value
 from public.hotel_laundry_orders
 group by hotel_id,date_trunc('day',received_at)::date;
create or replace view public.hotel_laundry_status_summary
with (security_invoker=true) as
 select hotel_id,status,count(*) as order_count,
        sum(total_amount) as order_value
 from public.hotel_laundry_orders
 group by hotel_id,status;
create or replace view public.hotel_laundry_service_summary
with (security_invoker=true) as
 select i.hotel_id,i.service_id,i.service_name_snapshot,
        count(distinct i.order_id) as order_count,
        sum(i.quantity) as quantity_processed,
        sum(i.line_total) as service_value
 from public.hotel_laundry_order_items i
 join public.hotel_laundry_orders o on o.hotel_id=i.hotel_id and o.id=i.order_id
 where o.status<>'cancelled'
 group by i.hotel_id,i.service_id,i.service_name_snapshot;
create or replace view public.hotel_linen_reorder_alerts
with (security_invoker=true) as
 select hotel_id,id,item_code,item_name,category,on_hand,reorder_level,unit_name
 from public.hotel_linen_items where is_active and on_hand<=reorder_level;
grant select on public.hotel_laundry_daily_summary,public.hotel_laundry_status_summary,
 public.hotel_laundry_service_summary,public.hotel_linen_reorder_alerts to authenticated;
commit;