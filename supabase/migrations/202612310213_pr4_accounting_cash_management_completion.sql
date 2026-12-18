-- PR4 completion: operational accounting workflows, daily close and reconciliations.
begin;

create table if not exists public.billing_day_closings (
 id uuid primary key default gen_random_uuid(),
 restaurant_id uuid not null references public.restaurants(id) on delete restrict,
 business_date date not null,
 status text not null default 'closed' check(status in ('closed','reopened')),
 summary jsonb not null check(jsonb_typeof(summary)='object'),
 notes text not null default '',
 closed_by uuid not null references auth.users(id),
 closed_at timestamptz not null default now(),
 reopened_by uuid references auth.users(id),
 reopened_at timestamptz,
 unique(restaurant_id,business_date)
);
alter table public.billing_day_closings enable row level security;
revoke all on public.billing_day_closings from anon,public;
revoke insert,update,delete,truncate,references,trigger on public.billing_day_closings from authenticated;
grant select on public.billing_day_closings to authenticated;
drop policy if exists billing_day_closings_read on public.billing_day_closings;
create policy billing_day_closings_read on public.billing_day_closings for select to authenticated
 using(public.has_restaurant_role(restaurant_id,array['owner','manager']));

-- Reconciliation is based on captured payment attempts, not order totals or initiated attempts.
create or replace view public.billing_payment_mode_reconciliation_v with(security_invoker=true) as
select restaurant_id,(created_at at time zone 'Asia/Kolkata')::date business_date,method,
 count(*)::bigint captured_transactions,sum(amount_paise)::bigint captured_paise
from public.billing_payment_attempts where status='captured'
group by restaurant_id,(created_at at time zone 'Asia/Kolkata')::date,method;

create or replace view public.billing_gst_summary_v with(security_invoker=true) as
select restaurant_id,(created_at at time zone 'Asia/Kolkata')::date business_date,
 coalesce(tax_mode,'none') tax_mode,coalesce(tax_rate,0)::numeric tax_rate,
 count(*)::bigint order_count,sum(greatest(0,coalesce(subtotal_paise,0)-coalesce(discount_paise,0)))::bigint taxable_paise,
 sum(coalesce(tax_paise,0))::bigint tax_paise,
 case when coalesce(tax_mode,'none')='cgst_sgst' then (sum(coalesce(tax_paise,0))/2)::bigint else 0::bigint end cgst_paise,
 case when coalesce(tax_mode,'none')='cgst_sgst' then (sum(coalesce(tax_paise,0))-sum(coalesce(tax_paise,0))/2)::bigint else 0::bigint end sgst_paise,
 case when coalesce(tax_mode,'none')='igst' then sum(coalesce(tax_paise,0))::bigint else 0::bigint end igst_paise
from public.restaurant_orders where status='completed'
group by restaurant_id,(created_at at time zone 'Asia/Kolkata')::date,coalesce(tax_mode,'none'),coalesce(tax_rate,0);

create or replace view public.billing_customer_outstanding_v with(security_invoker=true) as
select l.restaurant_id,l.customer_id,c.full_name customer_name,c.phone,
 sum(l.amount_paise)::bigint outstanding_paise,max(l.created_at) last_activity_at
from public.billing_customer_ledger l join public.billing_customers c on c.restaurant_id=l.restaurant_id and c.id=l.customer_id
group by l.restaurant_id,l.customer_id,c.full_name,c.phone
having sum(l.amount_paise)>0;

create or replace view public.billing_expense_payables_v with(security_invoker=true) as
select e.restaurant_id,e.id expense_id,e.description,e.expense_date,e.due_date,e.status,
 e.amount_paise+e.tax_paise total_paise,e.paid_amount_paise,
 (e.amount_paise+e.tax_paise-e.paid_amount_paise)::bigint outstanding_paise,
 c.name category_name,v.name vendor_name
from public.billing_expenses e
left join public.billing_expense_categories c on c.restaurant_id=e.restaurant_id and c.id=e.category_id
left join public.billing_vendors v on v.restaurant_id=e.restaurant_id and v.id=e.vendor_id
where e.status not in ('paid','void','rejected');

create or replace function public.create_billing_cash_drawer(
 p_restaurant_id uuid,p_name text,p_location text default ''
) returns uuid language plpgsql security definer set search_path='' as $$
declare v_id uuid;
begin
 if auth.uid() is null or not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then raise exception 'Owner or manager access required' using errcode='42501'; end if;
 if char_length(trim(coalesce(p_name,''))) not between 1 and 80 then raise exception 'Drawer name is required' using errcode='22023'; end if;
 insert into public.billing_cash_drawers(restaurant_id,name,location,created_by)
 values(p_restaurant_id,trim(p_name),left(coalesce(p_location,''),160),auth.uid()) returning id into v_id;
 return v_id;
end $$;

create or replace function public.create_billing_expense_category(
 p_restaurant_id uuid,p_name text,p_account_code text default null
) returns uuid language plpgsql security definer set search_path='' as $$
declare v_id uuid;
begin
 if auth.uid() is null or not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then raise exception 'Owner or manager access required' using errcode='42501'; end if;
 if char_length(trim(coalesce(p_name,''))) not between 1 and 100 then raise exception 'Category name is required' using errcode='22023'; end if;
 insert into public.billing_expense_categories(restaurant_id,name,account_code)
 values(p_restaurant_id,trim(p_name),nullif(trim(coalesce(p_account_code,'')),'')) returning id into v_id;
 return v_id;
end $$;

create or replace function public.create_billing_expense(
 p_restaurant_id uuid,p_category_id uuid,p_vendor_id uuid,p_amount_paise bigint,p_tax_paise bigint,
 p_expense_date date,p_due_date date,p_description text,p_payment_method text default null
) returns uuid language plpgsql security definer set search_path='' as $$
declare v_id uuid;
begin
 if auth.uid() is null or not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then raise exception 'Owner or manager access required' using errcode='42501'; end if;
 if p_amount_paise<=0 or coalesce(p_tax_paise,0)<0 or char_length(trim(coalesce(p_description,''))) not between 1 and 500 then raise exception 'Invalid expense details' using errcode='22023'; end if;
 if p_category_id is not null and not exists(select 1 from public.billing_expense_categories where restaurant_id=p_restaurant_id and id=p_category_id and is_active) then raise exception 'Expense category not found' using errcode='22023'; end if;
 if p_vendor_id is not null and not exists(select 1 from public.billing_vendors where restaurant_id=p_restaurant_id and id=p_vendor_id and is_active) then raise exception 'Vendor not found' using errcode='22023'; end if;
 insert into public.billing_expenses(restaurant_id,category_id,vendor_id,amount_paise,tax_paise,expense_date,due_date,description,status,payment_method,created_by)
 values(p_restaurant_id,p_category_id,p_vendor_id,p_amount_paise,coalesce(p_tax_paise,0),coalesce(p_expense_date,current_date),p_due_date,trim(p_description),'submitted',p_payment_method,auth.uid())
 returning id into v_id;
 return v_id;
end $$;

create or replace function public.pay_billing_expense(
 p_restaurant_id uuid,p_expense_id uuid,p_amount_paise bigint,p_payment_method text,p_payment_reference text default null
) returns bigint language plpgsql security definer set search_path='' as $$
declare v_e public.billing_expenses%rowtype;v_paid bigint;v_total bigint;
begin
 if auth.uid() is null or not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then raise exception 'Owner or manager access required' using errcode='42501'; end if;
 if p_amount_paise<=0 or p_payment_method not in ('cash','upi','card','bank_transfer','other') then raise exception 'Invalid expense payment' using errcode='22023'; end if;
 select * into v_e from public.billing_expenses where restaurant_id=p_restaurant_id and id=p_expense_id for update;
 if not found or v_e.status not in ('approved','partially_paid') then raise exception 'Expense must be approved before payment' using errcode='55000'; end if;
 v_total:=v_e.amount_paise+v_e.tax_paise;v_paid:=v_e.paid_amount_paise+p_amount_paise;
 if v_paid>v_total then raise exception 'Payment exceeds expense balance' using errcode='22023'; end if;
 update public.billing_expenses set paid_amount_paise=v_paid,status=case when v_paid=v_total then 'paid' else 'partially_paid' end,
 payment_method=p_payment_method,payment_reference=left(coalesce(p_payment_reference,''),160),updated_at=now()
 where restaurant_id=p_restaurant_id and id=p_expense_id;
 insert into public.billing_financial_audit(restaurant_id,actor_id,entity_type,entity_id,action,after_data)
 values(p_restaurant_id,auth.uid(),'expense',p_expense_id,'payment_recorded',jsonb_build_object('amount_paise',p_amount_paise,'paid_amount_paise',v_paid,'payment_method',p_payment_method));
 return v_total-v_paid;
end $$;

create or replace function public.create_billing_vendor_bill(
 p_restaurant_id uuid,p_vendor_id uuid,p_bill_number text,p_bill_date date,p_due_date date,
 p_subtotal_paise bigint,p_tax_paise bigint,p_notes text default ''
) returns uuid language plpgsql security definer set search_path='' as $$
declare v_id uuid;v_total bigint;
begin
 if auth.uid() is null or not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then raise exception 'Owner or manager access required' using errcode='42501'; end if;
 if char_length(trim(coalesce(p_bill_number,''))) not between 1 and 80 or p_subtotal_paise<0 or coalesce(p_tax_paise,0)<0 then raise exception 'Invalid supplier bill' using errcode='22023'; end if;
 if not exists(select 1 from public.billing_vendors where restaurant_id=p_restaurant_id and id=p_vendor_id and is_active) then raise exception 'Supplier not found' using errcode='22023'; end if;
 v_total:=p_subtotal_paise+coalesce(p_tax_paise,0);if v_total<=0 then raise exception 'Bill total must be greater than zero' using errcode='22023';end if;
 insert into public.billing_vendor_bills(restaurant_id,vendor_id,bill_number,bill_date,due_date,subtotal_paise,tax_paise,total_paise,created_by,notes)
 values(p_restaurant_id,p_vendor_id,trim(p_bill_number),coalesce(p_bill_date,current_date),p_due_date,p_subtotal_paise,p_tax_paise,v_total,auth.uid(),left(coalesce(p_notes,''),500))
 returning id into v_id;return v_id;
end $$;

create or replace function public.close_billing_day(
 p_restaurant_id uuid,p_business_date date,p_notes text default ''
) returns uuid language plpgsql security definer set search_path='' as $$
declare v_user uuid:=auth.uid();v_id uuid;v_summary jsonb;
begin
 if v_user is null or not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then raise exception 'Only owner or manager can close the day' using errcode='42501'; end if;
 if p_business_date is null or p_business_date>current_date then raise exception 'Invalid business date' using errcode='22023'; end if;
 if exists(select 1 from public.billing_day_closings where restaurant_id=p_restaurant_id and business_date=p_business_date and status='closed') then raise exception 'Business day is already closed' using errcode='23505'; end if;
 select jsonb_build_object(
  'business_date',p_business_date,
  'orders',coalesce((select count(*) from public.restaurant_orders where restaurant_id=p_restaurant_id and status='completed' and (created_at at time zone 'Asia/Kolkata')::date=p_business_date),0),
  'gross_sales_paise',coalesce((select sum(total_paise) from public.restaurant_orders where restaurant_id=p_restaurant_id and status='completed' and (created_at at time zone 'Asia/Kolkata')::date=p_business_date),0),
  'captured_payments_paise',coalesce((select sum(amount_paise) from public.billing_payment_attempts where restaurant_id=p_restaurant_id and status='captured' and (created_at at time zone 'Asia/Kolkata')::date=p_business_date),0),
  'refunds_requested_paise',coalesce((select sum(amount_paise) from public.billing_refund_requests where restaurant_id=p_restaurant_id and status in ('requested','approved','processed') and (created_at at time zone 'Asia/Kolkata')::date=p_business_date),0),
  'expenses_paise',coalesce((select sum(amount_paise+tax_paise) from public.billing_expenses where restaurant_id=p_restaurant_id and status not in ('void','rejected') and expense_date=p_business_date),0),
  'cash_variance_paise',coalesce((select sum(variance_paise) from public.billing_cashier_shifts where restaurant_id=p_restaurant_id and (closed_at at time zone 'Asia/Kolkata')::date=p_business_date),0),
  'payment_modes',coalesce((select jsonb_agg(jsonb_build_object('method',method,'captured_paise',captured_paise)) from public.billing_payment_mode_reconciliation_v where restaurant_id=p_restaurant_id and business_date=p_business_date),'[]'::jsonb)
 ) into v_summary;
 insert into public.billing_day_closings(restaurant_id,business_date,summary,notes,closed_by)
 values(p_restaurant_id,p_business_date,v_summary,left(coalesce(p_notes,''),1000),v_user)
 on conflict(restaurant_id,business_date) do update set status='closed',summary=excluded.summary,notes=excluded.notes,closed_by=excluded.closed_by,closed_at=now(),reopened_by=null,reopened_at=null
 returning id into v_id;
 return v_id;
end $$;

create or replace view public.billing_daily_financial_summary_v with(security_invoker=true) as
select restaurant_id,(created_at at time zone 'Asia/Kolkata')::date business_date,
 count(*) filter(where status='completed')::bigint completed_orders,
 coalesce(sum(total_paise) filter(where status='completed'),0)::bigint gross_sales_paise,
 coalesce(sum(discount_paise) filter(where status='completed'),0)::bigint discounts_paise,
 coalesce(sum(tax_paise) filter(where status='completed'),0)::bigint tax_collected_paise
from public.restaurant_orders group by restaurant_id,(created_at at time zone 'Asia/Kolkata')::date;

grant select on public.billing_payment_mode_reconciliation_v,public.billing_gst_summary_v,
 public.billing_customer_outstanding_v,public.billing_expense_payables_v,public.billing_daily_financial_summary_v to authenticated;

revoke all on function public.create_billing_cash_drawer(uuid,text,text) from public,anon;
revoke all on function public.create_billing_expense_category(uuid,text,text) from public,anon;
revoke all on function public.create_billing_expense(uuid,uuid,uuid,bigint,bigint,date,date,text,text) from public,anon;
revoke all on function public.pay_billing_expense(uuid,uuid,bigint,text,text) from public,anon;
revoke all on function public.create_billing_vendor_bill(uuid,uuid,text,date,date,bigint,bigint,text) from public,anon;
revoke all on function public.close_billing_day(uuid,date,text) from public,anon;
grant execute on function public.create_billing_cash_drawer(uuid,text,text),
 public.create_billing_expense_category(uuid,text,text),
 public.create_billing_expense(uuid,uuid,uuid,bigint,bigint,date,date,text,text),
 public.pay_billing_expense(uuid,uuid,bigint,text,text),
 public.create_billing_vendor_bill(uuid,uuid,text,date,date,bigint,bigint,text),
 public.close_billing_day(uuid,date,text) to authenticated;


create or replace function public.create_billing_vendor(
 p_restaurant_id uuid,p_name text,p_contact_name text default '',p_phone text default '',p_email text default '',p_gstin text default ''
) returns uuid language plpgsql security definer set search_path='' as $
declare v_id uuid;
begin
 if auth.uid() is null or not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then raise exception 'Owner or manager access required' using errcode='42501'; end if;
 if char_length(trim(coalesce(p_name,''))) not between 1 and 160 then raise exception 'Supplier name is required' using errcode='22023'; end if;
 if coalesce(p_email,'')<>'' and p_email !~* '^[A-Z0-9._%+-]+@[A-Z0-9.-]+[.][A-Z]{2,}$' then raise exception 'Invalid supplier email' using errcode='22023';
commit;
 then raise exception 'Invalid supplier email' using errcode='22023'; end if;
 if coalesce(p_gstin,'')<>'' and p_gstin !~ '^[0-9A-Z]{15}
commit;
 then raise exception 'Invalid GSTIN' using errcode='22023'; end if;
 insert into public.billing_vendors(restaurant_id,name,contact_name,phone,email,gstin,created_by)
 values(p_restaurant_id,trim(p_name),left(coalesce(p_contact_name,''),120),left(coalesce(p_phone,''),20),left(coalesce(p_email,''),254),nullif(p_gstin,''),auth.uid()) returning id into v_id;
 return v_id;
end $;
revoke all on function public.create_billing_vendor(uuid,text,text,text,text,text) from public,anon;
grant execute on function public.create_billing_vendor(uuid,text,text,text,text,text) to authenticated;


-- Do not allow drawer cash-out to push expected physical cash below zero.
create or replace function public.record_billing_cash_movement(
 p_restaurant_id uuid,p_shift_id uuid,p_transaction_type text,p_direction text,
 p_amount_paise bigint,p_description text,p_idempotency_key text
) returns uuid language plpgsql security definer set search_path='' as $pr4cash$
declare v_user uuid:=auth.uid();v_id uuid;v_expected bigint;
begin
 if v_user is null then raise exception 'Authentication required' using errcode='28000'; end if;
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Cash drawer access required' using errcode='42501'; end if;
 if p_transaction_type not in ('cash_in','cash_out','paid_in','paid_out','petty_cash','adjustment') or p_direction not in ('in','out') or p_amount_paise<=0 or p_idempotency_key is null or char_length(p_idempotency_key) not between 8 and 160 then raise exception 'Invalid cash movement' using errcode='22023'; end if;
 select id into v_id from public.billing_cash_drawer_transactions where restaurant_id=p_restaurant_id and idempotency_key=p_idempotency_key;
 if v_id is not null then return v_id; end if;
 select expected_cash_paise into v_expected from public.billing_cashier_shifts
 where restaurant_id=p_restaurant_id and id=p_shift_id and status='open'
 and (cashier_user_id=v_user or public.has_restaurant_role(p_restaurant_id,array['owner','manager'])) for update;
 if not found then raise exception 'Open shift not found or not accessible' using errcode='42501'; end if;
 if p_direction='out' and p_amount_paise>v_expected then raise exception 'Cash out exceeds expected drawer balance' using errcode='22023'; end if;
 insert into public.billing_cash_drawer_transactions(restaurant_id,shift_id,transaction_type,direction,amount_paise,description,idempotency_key,created_by)
 values(p_restaurant_id,p_shift_id,p_transaction_type,p_direction,p_amount_paise,left(coalesce(p_description,''),500),p_idempotency_key,v_user) returning id into v_id;
 update public.billing_cashier_shifts set expected_cash_paise=expected_cash_paise+case when p_direction='in' then p_amount_paise else -p_amount_paise end,updated_at=now()
 where restaurant_id=p_restaurant_id and id=p_shift_id;
 return v_id;
end $pr4cash$;
revoke all on function public.record_billing_cash_movement(uuid,uuid,text,text,bigint,text,text) from public,anon;
grant execute on function public.record_billing_cash_movement(uuid,uuid,text,text,bigint,text,text) to authenticated;

-- Captured cash receipts are posted into the cashier's active drawer exactly once.
create or replace function public.post_captured_cash_to_drawer() returns trigger
language plpgsql security definer set search_path='' as $pr4$
declare v_shift uuid;v_user uuid;
begin
 if new.status<>'captured' or new.method<>'cash' or (tg_op='UPDATE' and old.status='captured') then return new; end if;
 v_user:=coalesce(new.created_by,auth.uid());
 select id into v_shift from public.billing_cashier_shifts
 where restaurant_id=new.restaurant_id and cashier_user_id=v_user and status='open'
 order by opened_at desc limit 1 for update;
 if v_shift is null then return new; end if;
 insert into public.billing_cash_drawer_transactions(restaurant_id,shift_id,transaction_type,direction,amount_paise,reference_type,reference_id,description,idempotency_key,created_by)
 values(new.restaurant_id,v_shift,'cash_sale','in',new.amount_paise,'payment_attempt',new.id,'Captured cash payment','payment:'||new.id::text,coalesce(v_user,new.created_by))
 on conflict(restaurant_id,idempotency_key) do nothing;
 if found then update public.billing_cashier_shifts set expected_cash_paise=expected_cash_paise+new.amount_paise,updated_at=now() where restaurant_id=new.restaurant_id and id=v_shift; end if;
 return new;
end $pr4$;
drop trigger if exists billing_cash_payment_to_drawer on public.billing_payment_attempts;
create trigger billing_cash_payment_to_drawer after insert or update of status on public.billing_payment_attempts
for each row execute function public.post_captured_cash_to_drawer();

notify pgrst,'reload schema';
commit;
