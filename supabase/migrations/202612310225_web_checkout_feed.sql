-- Preserve 202612310209 checkout rules and publish captures before completion.
begin;
create or replace function public.complete_billing_checkout(
 p_restaurant_id uuid,p_order_id uuid,p_discount_paise integer,p_tax_mode text,p_tax_rate numeric,
 p_payments jsonb,p_idempotency_key text
) returns jsonb
language plpgsql security definer set search_path=''
as $$
declare
 v_device uuid; v_capture public.payment_transactions%rowtype;
 v_user uuid:=auth.uid(); v_order public.restaurant_orders%rowtype;
 v_subtotal bigint; v_discount integer; v_tax integer; v_total integer;
 v_paid bigint:=0; v_already_paid bigint:=0; v_due integer; v_payment record; v_method text; v_amount integer; v_key text;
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
 select coalesce(sum(amount_paise-refunded_amount_paise),0)::bigint into v_already_paid
 from public.payment_transactions where restaurant_id=p_restaurant_id and order_id=p_order_id and status in ('paid','partially_refunded');
 v_due:=greatest(0,v_total-v_already_paid)::integer;
 if v_paid<=0 or v_paid>v_due then raise exception 'Payment must be greater than zero and cannot exceed the outstanding balance' using errcode='22023'; end if;
 if exists(select 1 from public.payment_transactions where restaurant_id=p_restaurant_id and idempotency_key like p_idempotency_key||':%') then
   raise exception 'Checkout reference already used' using errcode='23505';
 end if;
 -- Reuse the same tenant-scoped Web source as the order lifecycle feed.
 select id into v_device from public.pos_devices
 where restaurant_id=p_restaurant_id and platform='web'
   and display_name='Web POS Sync' and status='active'
 order by created_at,id limit 1;
 if v_device is null then
   insert into public.pos_devices(restaurant_id,display_name,app_role,platform,status,registered_by)
   select id,'Web POS Sync','master','web','active',created_by
   from public.restaurants where id=p_restaurant_id and status='active'
   returning id into strict v_device;
 end if;
 for v_payment in select value,ordinality from jsonb_array_elements(p_payments) with ordinality as p(value,ordinality) loop
   v_method:=v_payment.value->>'method'; v_amount:=(v_payment.value->>'amount_paise')::integer;
   v_key:=p_idempotency_key||':'||substr(md5(v_payment.ordinality::text||':'||v_method||':'||v_amount::text||':'||coalesce(v_payment.value->>'reference','')),1,24);
   insert into public.payment_transactions(restaurant_id,order_id,method,amount_paise,status,reference,idempotency_key,received_by,paid_at)
   values(p_restaurant_id,p_order_id,v_method,v_amount,'paid',nullif(left(coalesce(v_payment.value->>'reference',''),120),''),v_key,v_user,now())
   returning * into v_capture;
   -- Emit only the RPC's new captures. Terminal ingestion already emits its own.
   insert into public.cloud_change_events(
     restaurant_id,source_device_id,entity_type,entity_id,operation,schema_version,payload
   ) values (
     p_restaurant_id,v_device,'payment',v_capture.id::text,'upsert',1,
     jsonb_build_object('id',v_capture.id::text,'order_id',coalesce(v_order.sync_source_id,p_order_id::text),
       'method',v_capture.method,'provider','manual','amount_paise',v_capture.amount_paise,
       'reference_number',v_capture.reference,'checkout_total_paise',v_total,
       'created_at_utc_ms',(extract(epoch from v_capture.paid_at)*1000)::bigint)
   );
 end loop;
 update public.restaurant_orders set subtotal_paise=v_subtotal::integer,discount_paise=v_discount,tax_paise=v_tax,total_paise=v_total,tax_mode=p_tax_mode,tax_rate=p_tax_rate,
 paid_paise=(v_already_paid+v_paid)::integer,
 payment_status=case when v_already_paid+v_paid>=v_total then 'paid' else 'partial' end,
 status=case when v_already_paid+v_paid>=v_total then 'completed' else status end,
 completed_at=case when v_already_paid+v_paid>=v_total then now() else null end,updated_at=now()
 where id=p_order_id and restaurant_id=p_restaurant_id;
 if v_already_paid+v_paid>=v_total and v_order.table_id is not null then
   update public.dining_tables set status='available',updated_at=now()
   where id=v_order.table_id and restaurant_id=p_restaurant_id
     and not exists(select 1 from public.restaurant_orders o where o.restaurant_id=p_restaurant_id and o.table_id=v_order.table_id and o.id<>p_order_id and o.status not in ('completed','cancelled','voided'));
 end if;
 return jsonb_build_object('order_id',p_order_id,'status',case when v_already_paid+v_paid>=v_total then 'completed' else 'partially_paid' end,'subtotal_paise',v_subtotal,'discount_paise',v_discount,'service_charge_paise',v_service,'tax_paise',v_tax,'tax_mode',p_tax_mode,'tax_rate',p_tax_rate,'total_paise',v_total,'paid_paise',v_already_paid+v_paid,'due_paise',greatest(0,v_total-v_already_paid-v_paid),'idempotent',false);
end; $$;

revoke all on function public.complete_billing_checkout(uuid,uuid,integer,text,numeric,jsonb,text) from public,anon;
grant execute on function public.complete_billing_checkout(uuid,uuid,integer,text,numeric,jsonb,text) to authenticated;
commit;
