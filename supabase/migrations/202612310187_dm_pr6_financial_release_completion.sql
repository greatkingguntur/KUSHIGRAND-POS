-- DM-PR6 completion: outlet-aware finance reports, manual review audit and safe retry controls.
begin;

alter table public.delivery_settlement_lines
  add column if not exists reviewed_at timestamptz,
  add column if not exists reviewed_by uuid references auth.users(id) on delete set null,
  add column if not exists review_note text;

create or replace view public.delivery_financial_release_report
with (security_invoker=true) as
select
 d.restaurant_id,
 d.id as delivery_order_id,
 d.order_number,
 d.source as provider_key,
 d.outlet_name,
 d.outlet_reference,
 d.status as order_status,
 d.created_at as order_created_at,
 d.subtotal_paise as gross_item_sales_paise,
 d.tax_paise as gst_tax_paise,
 d.delivery_fee_paise,
 d.discount_paise as restaurant_discount_paise,
 d.total_paise as order_total_paise,
 coalesce(pay.captured_paise,0) as captured_paise,
 coalesce(pay.failed_attempts,0) as payment_failure_count,
 coalesce(ref.refunded_paise,0) as refunded_paise,
 coalesce(sett.commission_paise,0) as platform_commission_paise,
 coalesce(sett.promotional_cost_paise,0) as promotional_cost_paise,
 coalesce(sett.tax_withheld_paise,0) as tax_withheld_paise,
 coalesce(sett.net_payout_paise,0) as net_payout_paise,
 coalesce(sett.settlement_line_count,0) as settlement_line_count,
 coalesce(sett.unresolved_line_count,0) as unresolved_settlement_line_count,
 d.cancellation_reason
from public.delivery_orders d
left join lateral (
 select sum(amount_paise) filter(where payment_status='captured') as captured_paise,
        count(*) filter(where payment_status='failed') as failed_attempts
 from public.delivery_payments p
 where p.restaurant_id=d.restaurant_id and p.delivery_order_id=d.id
) pay on true
left join lateral (
 select sum(amount_paise) filter(where refund_status='processed') as refunded_paise
 from public.delivery_payment_refunds r
 where r.restaurant_id=d.restaurant_id and r.delivery_order_id=d.id
) ref on true
left join lateral (
 select sum(l.commission_paise) as commission_paise,
        sum(l.promotional_cost_paise) as promotional_cost_paise,
        sum(l.tax_withheld_paise) as tax_withheld_paise,
        sum(l.net_payout_paise) as net_payout_paise,
        count(*) as settlement_line_count,
        count(*) filter(where l.line_status<>'matched') as unresolved_line_count
 from public.delivery_settlement_lines l
 where l.restaurant_id=d.restaurant_id and l.delivery_order_id=d.id
) sett on true;

create or replace view public.delivery_integration_health
with (security_invoker=true) as
select
 c.restaurant_id,c.id as connection_id,c.provider_key,c.display_name,
 c.connection_status,c.credentials_configured,c.live_enabled,
 c.last_webhook_at,c.last_sync_at,c.last_error,
 coalesce(ev.pending_events,0) as pending_events,
 coalesce(ev.failed_events,0) as failed_events,
 coalesce(ev.processed_events,0) as processed_events,
 coalesce(ob.pending_status_updates,0) as pending_status_updates,
 coalesce(ob.failed_status_updates,0) as failed_status_updates,
 ev.last_event_at,
 greatest(coalesce(ev.failed_events,0),0)+greatest(coalesce(ob.failed_status_updates,0),0) as recovery_queue_count
from public.delivery_partner_connections c
left join lateral (
 select count(*) filter(where processing_status in ('received','processing','retry')) as pending_events,
        count(*) filter(where processing_status='failed') as failed_events,
        count(*) filter(where processing_status='processed') as processed_events,
        max(received_at) as last_event_at
 from public.delivery_marketplace_webhook_events e
 where e.restaurant_id=c.restaurant_id and e.connection_id=c.id
) ev on true
left join lateral (
 select count(*) filter(where delivery_status in ('pending','processing','retry')) as pending_status_updates,
        count(*) filter(where delivery_status='failed') as failed_status_updates
 from public.delivery_marketplace_status_outbox o
 where o.restaurant_id=c.restaurant_id and o.connection_id=c.id
) ob on true;

grant select on public.delivery_financial_release_report,public.delivery_integration_health to authenticated;

create or replace function public.review_delivery_settlement_line(
 p_restaurant_id uuid,p_line_id uuid,p_review_note text
) returns void language plpgsql security definer set search_path='' as $$
declare v_line public.delivery_settlement_lines%rowtype;
begin
 if auth.uid() is null or not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then
  raise exception 'delivery_settlement_review_access_denied' using errcode='42501';
 end if;
 if nullif(trim(coalesce(p_review_note,'')),'') is null then
  raise exception 'settlement_review_note_required' using errcode='22023';
 end if;
 select * into v_line from public.delivery_settlement_lines
  where restaurant_id=p_restaurant_id and id=p_line_id for update;
 if not found then raise exception 'delivery_settlement_line_not_found' using errcode='P0002'; end if;
 update public.delivery_settlement_lines
 set reviewed_at=now(),reviewed_by=auth.uid(),review_note=left(trim(p_review_note),1000),
     line_status=case when expected_net_payout_paise is not null and variance_paise=0
       then 'matched' else 'not_comparable' end
 where restaurant_id=p_restaurant_id and id=p_line_id;
 update public.delivery_settlement_batches b
 set batch_status=case when exists(
   select 1 from public.delivery_settlement_lines l
   where l.restaurant_id=p_restaurant_id and l.batch_id=b.id and l.line_status<>'matched'
  ) then 'needs_review' else 'reconciled' end
 where b.restaurant_id=p_restaurant_id and b.id=v_line.batch_id;
end $$;
revoke all on function public.review_delivery_settlement_line(uuid,uuid,text) from public,anon;
grant execute on function public.review_delivery_settlement_line(uuid,uuid,text) to authenticated;

create or replace function public.retry_delivery_marketplace_event(
 p_restaurant_id uuid,p_event_id uuid
) returns void language plpgsql security definer set search_path='' as $$
begin
 if auth.uid() is null or not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then
  raise exception 'delivery_event_recovery_access_denied' using errcode='42501';
 end if;
 update public.delivery_marketplace_webhook_events
 set processing_status='retry',last_error=null,received_at=now()
 where restaurant_id=p_restaurant_id and id=p_event_id
   and processing_status in ('failed','retry');
 if not found then raise exception 'retryable_delivery_event_not_found' using errcode='P0002'; end if;
end $$;
revoke all on function public.retry_delivery_marketplace_event(uuid,uuid) from public,anon;
grant execute on function public.retry_delivery_marketplace_event(uuid,uuid) to authenticated;

create or replace function public.retry_delivery_marketplace_status(
 p_restaurant_id uuid,p_outbox_id uuid
) returns void language plpgsql security definer set search_path='' as $$
begin
 if auth.uid() is null or not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then
  raise exception 'delivery_status_recovery_access_denied' using errcode='42501';
 end if;
 update public.delivery_marketplace_status_outbox
 set delivery_status='retry',attempts=0,next_attempt_at=now(),last_error=null
 where restaurant_id=p_restaurant_id and id=p_outbox_id
   and delivery_status in ('failed','retry');
 if not found then raise exception 'retryable_delivery_status_not_found' using errcode='P0002'; end if;
end $$;
revoke all on function public.retry_delivery_marketplace_status(uuid,uuid) from public,anon;
grant execute on function public.retry_delivery_marketplace_status(uuid,uuid) to authenticated;

commit;
notify pgrst,'reload schema';
