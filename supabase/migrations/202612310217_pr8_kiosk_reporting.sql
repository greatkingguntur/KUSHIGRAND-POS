-- PR8: secure kiosk daily sales and operational reporting.
begin;

create or replace function public.get_kiosk_sales_report(
 p_restaurant_id uuid,
 p_from timestamptz default now()-interval '30 days',
 p_to timestamptz default now()
) returns table(
 business_day date,
 orders_count bigint,
 gross_sales_paise bigint,
 collected_paise bigint,
 unpaid_orders bigint
)
language plpgsql
security definer
set search_path=''
as $kiosk_report$
begin
 if auth.uid() is null then raise exception 'Authentication required' using errcode='28000'; end if;
 if p_restaurant_id is null or p_from is null or p_to is null or p_to<=p_from or p_to-p_from>interval '366 days' then
  raise exception 'Invalid kiosk report date range' using errcode='22023';
 end if;
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then
  raise exception 'Owner or manager access required' using errcode='42501';
 end if;
 return query
 select t.business_day,
        count(distinct t.order_id)::bigint,
        coalesce(sum(o.total_paise),0)::bigint,
        coalesce(sum(coalesce(p.paid_paise,0)),0)::bigint,
        count(distinct t.order_id) filter(where coalesce(p.paid_paise,0)<coalesce(o.total_paise,0))::bigint
 from public.kiosk_order_tokens t
 join public.restaurant_orders o on o.restaurant_id=t.restaurant_id and o.id=t.order_id
 left join lateral (
   select coalesce(sum(pt.amount_paise-pt.refunded_amount_paise),0)::bigint paid_paise
   from public.payment_transactions pt
   where pt.restaurant_id=t.restaurant_id and pt.order_id=t.order_id
     and pt.status in ('paid','partially_refunded')
 ) p on true
 where t.restaurant_id=p_restaurant_id
   and t.created_at>=p_from and t.created_at<p_to
 group by t.business_day
 order by t.business_day desc;
end;
$kiosk_report$;
revoke all on function public.get_kiosk_sales_report(uuid,timestamptz,timestamptz) from public,anon;
grant execute on function public.get_kiosk_sales_report(uuid,timestamptz,timestamptz) to authenticated;

commit;
notify pgrst,'reload schema';
