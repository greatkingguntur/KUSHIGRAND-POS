-- Final Funtastik POS restaurant pricing and paid-trial checkout.
-- Prices are INR paise; annual pricing is 10 monthly payments (two months free).
begin;
insert into public.subscription_plans (code,name,description,monthly_price_paise,annual_price_paise,trial_days,trial_price_paise,max_devices,max_staff,features,is_active)
values
('starter','Starter','Core restaurant operations: Master POS, Billing POS and Kitchen POS with basic KOT.',59900,599000,7,9900,2,5,
 jsonb_build_object('enabled_apps',jsonb_build_array('master','billing','kitchen'),'features',jsonb_build_array('menu_management','variants_addons','bill_level_gst','split_payments','discounts','receipts','basic_reports','basic_kot')),true),
('growth','Growth','Connected service operations with all four POS apps, table management and advanced kitchen workflows.',89900,899000,7,9900,5,15,
 jsonb_build_object('enabled_apps',jsonb_build_array('master','billing','waiter','kitchen'),'features',jsonb_build_array('all_starter_features','waiter_pos','table_floor_management','advanced_kds_kot','inventory_stock','refunds','payment_reconciliation')),true),
('professional','Professional','Advanced restaurant management, reporting, inventory workflows and staff governance.',139900,1399000,7,9900,10,30,
 jsonb_build_object('enabled_apps',jsonb_build_array('master','billing','waiter','kitchen'),'features',jsonb_build_array('all_growth_features','advanced_inventory','recipes_purchases','reservations','customer_management','advanced_analytics','staff_permissions','audit_history','priority_support')),true)
on conflict(code) do update set name=excluded.name,description=excluded.description,monthly_price_paise=excluded.monthly_price_paise,annual_price_paise=excluded.annual_price_paise,trial_days=excluded.trial_days,trial_price_paise=excluded.trial_price_paise,max_devices=excluded.max_devices,max_staff=excluded.max_staff,features=excluded.features,is_active=true,updated_at=now();

create unique index if not exists subscription_payment_receipts_one_paid_trial_per_restaurant_idx\n  on public.subscription_payment_receipts(restaurant_id) where purpose='paid_trial' and status='verified';\n\nalter table public.razorpay_subscription_orders drop constraint if exists razorpay_subscription_orders_billing_period_check;
alter table public.razorpay_subscription_orders add constraint razorpay_subscription_orders_billing_period_check check (billing_period in ('trial','monthly','annual'));

create or replace function public.activate_razorpay_subscription(p_order_id text,p_payment_id text,p_amount_paise integer,p_currency text)
returns uuid language plpgsql security definer set search_path = ''
as $$
declare
 v_order public.razorpay_subscription_orders%rowtype;
 v_plan public.subscription_plans%rowtype;
 v_subscription_id uuid;
 v_start timestamptz := now();
 v_end timestamptz;
 v_receipt_purpose text;
 v_subscription_status text;
begin
 if auth.role() <> 'service_role' then raise exception 'Trusted service required' using errcode='42501'; end if;
 select * into v_order from public.razorpay_subscription_orders where razorpay_order_id=p_order_id for update;
 if not found then raise exception 'Subscription payment order not found' using errcode='P0002'; end if;
 if v_order.amount_paise <> p_amount_paise or v_order.currency <> p_currency or p_currency <> 'INR' then raise exception 'Payment amount or currency mismatch' using errcode='22023'; end if;
 if v_order.status='captured' then
   if v_order.razorpay_payment_id <> p_payment_id then raise exception 'Order already captured by a different payment' using errcode='23505'; end if;
   return v_order.activated_subscription_id;
 end if;
 if v_order.status <> 'created' then raise exception 'Subscription payment order is not payable' using errcode='22023'; end if;
 select * into v_plan from public.subscription_plans where id=v_order.plan_id and is_active for update;
 if not found then raise exception 'Subscription plan is unavailable' using errcode='22023'; end if;
 if v_order.billing_period='trial' then
   if v_plan.trial_days < 1 or v_plan.trial_price_paise <> v_order.amount_paise then raise exception 'Paid trial price or duration does not match the active plan' using errcode='22023'; end if;
   if exists(select 1 from public.subscription_payment_receipts where restaurant_id=v_order.restaurant_id and purpose='paid_trial' and status='verified') then raise exception 'A paid trial has already been used for this restaurant' using errcode='23505'; end if;
   v_end := v_start + make_interval(days => v_plan.trial_days);
   v_receipt_purpose := 'paid_trial';
   v_subscription_status := 'trialing';
 else
   if v_order.amount_paise <> (case when v_order.billing_period='monthly' then v_plan.monthly_price_paise else v_plan.annual_price_paise end) then raise exception 'Plan price changed after order creation' using errcode='22023'; end if;
   v_end := case when v_order.billing_period='monthly' then v_start + interval '1 month' else v_start + interval '1 year' end;
   v_receipt_purpose := 'subscription';
   v_subscription_status := 'active';
 end if;
 insert into public.subscription_payment_receipts(restaurant_id,plan_id,purpose,amount_paise,currency,provider,provider_payment_reference,status,review_status)
 values(v_order.restaurant_id,v_order.plan_id,v_receipt_purpose,v_order.amount_paise,'INR','razorpay',p_payment_id,'verified','pending');
 insert into public.restaurant_subscriptions(restaurant_id,plan_id,status,current_period_starts_at,current_period_ends_at,trial_started_at,trial_ends_at,trial_payment_reference,trial_fee_paise,trial_paid_at,cancelled_at,grace_ends_at)
 values(v_order.restaurant_id,v_order.plan_id,v_subscription_status,
   case when v_subscription_status='active' then v_start else null end,
   case when v_subscription_status='active' then v_end else null end,
   case when v_subscription_status='trialing' then v_start else null end,
   case when v_subscription_status='trialing' then v_end else null end,
   case when v_subscription_status='trialing' then p_payment_id else null end,
   case when v_subscription_status='trialing' then v_order.amount_paise else null end,
   case when v_subscription_status='trialing' then v_start else null end,null,null)
 on conflict(restaurant_id) do update set plan_id=excluded.plan_id,status=excluded.status,
   current_period_starts_at=excluded.current_period_starts_at,current_period_ends_at=excluded.current_period_ends_at,
   trial_started_at=excluded.trial_started_at,trial_ends_at=excluded.trial_ends_at,
   trial_payment_reference=excluded.trial_payment_reference,trial_fee_paise=excluded.trial_fee_paise,
   trial_paid_at=excluded.trial_paid_at,cancelled_at=null,grace_ends_at=null,updated_at=now()
 returning id into v_subscription_id;
 update public.razorpay_subscription_orders set status='captured',razorpay_payment_id=p_payment_id,activated_subscription_id=v_subscription_id,paid_at=now(),updated_at=now() where id=v_order.id;
 insert into public.platform_audit_events(actor_user_id,action,target_type,target_id,details)
 values(v_order.created_by,case when v_subscription_status='trialing' then 'paid_trial_activated_after_razorpay_payment' else 'subscription_activated_after_razorpay_payment' end,
 'restaurant_subscription',v_subscription_id::text,jsonb_build_object('restaurant_id',v_order.restaurant_id,'plan_id',v_order.plan_id,'payment_id',p_payment_id,'order_id',p_order_id,'amount_paise',p_amount_paise,'currency','INR','billing_period',v_order.billing_period,'review_status','pending'));
 return v_subscription_id;
end;
$$;
revoke all on function public.activate_razorpay_subscription(text,text,integer,text) from public,anon,authenticated;
grant execute on function public.activate_razorpay_subscription(text,text,integer,text) to service_role;
commit;
