-- PR4: Cash operations, cashier shifts, expenses, vendors and accounting foundations.
begin;

-- Cash drawer master and auditable operating sessions.
create table if not exists public.billing_cash_drawers (
 id uuid primary key default gen_random_uuid(),
 restaurant_id uuid not null references public.restaurants(id) on delete restrict,
 name text not null check(char_length(trim(name)) between 1 and 80),
 location text not null default '',
 is_active boolean not null default true,
 created_by uuid references auth.users(id),
 created_at timestamptz not null default now(),
 unique(restaurant_id,id),
 unique(restaurant_id,name)
);

create table if not exists public.billing_cashier_shifts (
 id uuid primary key default gen_random_uuid(),
 restaurant_id uuid not null references public.restaurants(id) on delete restrict,
 cashier_user_id uuid not null references auth.users(id) on delete restrict,
 drawer_id uuid,
 status text not null default 'open' check(status in ('open','closed','approved','disputed')),
 opening_float_paise bigint not null default 0 check(opening_float_paise>=0),
 expected_cash_paise bigint not null default 0,
 counted_cash_paise bigint check(counted_cash_paise>=0),
 variance_paise bigint,
 opened_at timestamptz not null default now(),
 closed_at timestamptz,
 closed_by uuid references auth.users(id),
 approved_by uuid references auth.users(id),
 approved_at timestamptz,
 handover_to uuid references auth.users(id),
 handover_notes text not null default '',
 closing_notes text not null default '',
 created_at timestamptz not null default now(),
 updated_at timestamptz not null default now(),
 foreign key(restaurant_id,drawer_id) references public.billing_cash_drawers(restaurant_id,id) on delete restrict,
 unique(restaurant_id,id)
);
create unique index if not exists billing_cashier_one_open_shift_per_user
 on public.billing_cashier_shifts(restaurant_id,cashier_user_id) where status='open';
create index if not exists billing_cashier_shifts_drawer_idx
 on public.billing_cashier_shifts(restaurant_id,drawer_id,opened_at desc);

create table if not exists public.billing_cash_drawer_transactions (
 id uuid primary key default gen_random_uuid(),
 restaurant_id uuid not null references public.restaurants(id) on delete restrict,
 shift_id uuid not null,
 transaction_type text not null check(transaction_type in ('opening_float','cash_sale','cash_refund','cash_in','cash_out','paid_in','paid_out','petty_cash','adjustment')),
 direction text not null check(direction in ('in','out')),
 amount_paise bigint not null check(amount_paise>0),
 reference_type text,
 reference_id uuid,
 description text not null default '',
 idempotency_key text not null check(char_length(idempotency_key) between 8 and 160),
 created_by uuid not null references auth.users(id),
 created_at timestamptz not null default now(),
 unique(restaurant_id,idempotency_key),
 foreign key(restaurant_id,shift_id) references public.billing_cashier_shifts(restaurant_id,id) on delete restrict
);
create index if not exists billing_cash_drawer_transactions_shift_idx
 on public.billing_cash_drawer_transactions(restaurant_id,shift_id,created_at);

-- Expense categories, expense records, approvals and payment tracking.
create table if not exists public.billing_expense_categories (
 id uuid primary key default gen_random_uuid(),
 restaurant_id uuid not null references public.restaurants(id) on delete restrict,
 name text not null check(char_length(trim(name)) between 1 and 100),
 account_code text,
 is_active boolean not null default true,
 created_at timestamptz not null default now(),
 unique(restaurant_id,id),
 unique(restaurant_id,name)
);
create table if not exists public.billing_expenses (
 id uuid primary key default gen_random_uuid(),
 restaurant_id uuid not null references public.restaurants(id) on delete restrict,
 category_id uuid,
 vendor_id uuid,
 amount_paise bigint not null check(amount_paise>0),
 tax_paise bigint not null default 0 check(tax_paise>=0),
 expense_date date not null default current_date,
 due_date date,
 description text not null check(char_length(trim(description)) between 1 and 500),
 status text not null default 'draft' check(status in ('draft','submitted','approved','rejected','partially_paid','paid','void')),
 recurrence text not null default 'none' check(recurrence in ('none','weekly','monthly','quarterly','yearly')),
 recurrence_parent_id uuid,
 attachment_path text,
 payment_method text check(payment_method in ('cash','upi','card','bank_transfer','other')),
 payment_reference text,
 paid_amount_paise bigint not null default 0 check(paid_amount_paise>=0 and paid_amount_paise<=amount_paise+tax_paise),
 created_by uuid not null references auth.users(id),
 approved_by uuid references auth.users(id),
 approved_at timestamptz,
 created_at timestamptz not null default now(),
 updated_at timestamptz not null default now(),
 foreign key(restaurant_id,category_id) references public.billing_expense_categories(restaurant_id,id) on delete restrict,
 unique(restaurant_id,id)
);
create index if not exists billing_expenses_due_idx on public.billing_expenses(restaurant_id,due_date) where status not in ('paid','void');
create index if not exists billing_expenses_date_idx on public.billing_expenses(restaurant_id,expense_date desc);

-- Vendor master, supplier invoices and payment allocations.
create table if not exists public.billing_vendors (
 id uuid primary key default gen_random_uuid(),
 restaurant_id uuid not null references public.restaurants(id) on delete restrict,
 name text not null check(char_length(trim(name)) between 1 and 160),
 contact_name text not null default '',
 phone text not null default '',
 email text not null default '',
 gstin text,
 address jsonb not null default '{}'::jsonb check(jsonb_typeof(address)='object'),
 opening_balance_paise bigint not null default 0,
 notes text not null default '',
 is_active boolean not null default true,
 created_by uuid references auth.users(id),
 created_at timestamptz not null default now(),
 updated_at timestamptz not null default now(),
 unique(restaurant_id,id)
);
create index if not exists billing_vendors_name_idx on public.billing_vendors(restaurant_id,lower(name));
create table if not exists public.billing_vendor_bills (
 id uuid primary key default gen_random_uuid(),
 restaurant_id uuid not null references public.restaurants(id) on delete restrict,
 vendor_id uuid not null,
 bill_number text not null,
 bill_date date not null default current_date,
 due_date date,
 subtotal_paise bigint not null check(subtotal_paise>=0),
 tax_paise bigint not null default 0 check(tax_paise>=0),
 total_paise bigint not null check(total_paise>0),
 paid_paise bigint not null default 0 check(paid_paise>=0 and paid_paise<=total_paise),
 status text not null default 'unpaid' check(status in ('unpaid','partially_paid','paid','disputed','void')),
 attachment_path text,
 notes text not null default '',
 created_by uuid not null references auth.users(id),
 created_at timestamptz not null default now(),
 updated_at timestamptz not null default now(),
 foreign key(restaurant_id,vendor_id) references public.billing_vendors(restaurant_id,id) on delete restrict,
 unique(restaurant_id,id),
 unique(restaurant_id,vendor_id,bill_number)
);
create index if not exists billing_vendor_bills_due_idx on public.billing_vendor_bills(restaurant_id,due_date) where status in ('unpaid','partially_paid');
create table if not exists public.billing_vendor_payments (
 id uuid primary key default gen_random_uuid(),
 restaurant_id uuid not null references public.restaurants(id) on delete restrict,
 vendor_id uuid not null,
 bill_id uuid,
 amount_paise bigint not null check(amount_paise>0),
 payment_method text not null check(payment_method in ('cash','upi','card','bank_transfer','other')),
 payment_reference text,
 paid_at timestamptz not null default now(),
 idempotency_key text not null check(char_length(idempotency_key) between 8 and 160),
 notes text not null default '',
 created_by uuid not null references auth.users(id),
 created_at timestamptz not null default now(),
 foreign key(restaurant_id,vendor_id) references public.billing_vendors(restaurant_id,id) on delete restrict,
 foreign key(restaurant_id,bill_id) references public.billing_vendor_bills(restaurant_id,id) on delete restrict,
 unique(restaurant_id,idempotency_key)
);
create index if not exists billing_vendor_payments_vendor_idx on public.billing_vendor_payments(restaurant_id,vendor_id,paid_at desc);

-- Chart of accounts is separate from journal lines so account metadata can evolve safely.
create table if not exists public.billing_chart_of_accounts (
 id uuid primary key default gen_random_uuid(),
 restaurant_id uuid not null references public.restaurants(id) on delete restrict,
 account_code text not null check(account_code ~ '^[A-Z0-9_-]{2,32}$'),
 account_name text not null check(char_length(trim(account_name)) between 1 and 120),
 account_type text not null check(account_type in ('asset','liability','equity','income','expense')),
 parent_account_id uuid,
 is_system boolean not null default false,
 is_active boolean not null default true,
 created_at timestamptz not null default now(),
 foreign key(restaurant_id,parent_account_id) references public.billing_chart_of_accounts(restaurant_id,id) on delete restrict,
 unique(restaurant_id,id),
 unique(restaurant_id,account_code)
);

-- Optional accounting exports/integrations remain disabled until configured by an owner.
create table if not exists public.billing_accounting_integrations (
 id uuid primary key default gen_random_uuid(),
 restaurant_id uuid not null references public.restaurants(id) on delete restrict,
 provider text not null check(provider in ('tally','zoho_books')),
 enabled boolean not null default false,
 configuration jsonb not null default '{}'::jsonb check(jsonb_typeof(configuration)='object'),
 last_exported_at timestamptz,
 last_export_status text,
 created_by uuid references auth.users(id),
 updated_at timestamptz not null default now(),
 unique(restaurant_id,provider)
);

-- Tenant-scoped read access; all mutations go through role-checked RPCs or existing server paths.
do $$
declare t text;
begin
 foreach t in array array[
  'billing_cash_drawers','billing_cashier_shifts','billing_cash_drawer_transactions',
  'billing_expense_categories','billing_expenses','billing_vendors','billing_vendor_bills',
  'billing_vendor_payments','billing_chart_of_accounts','billing_accounting_integrations'
 ] loop
  execute format('alter table public.%I enable row level security',t);
  execute format('revoke all on public.%I from anon, public',t);
  execute format('grant select on public.%I to authenticated',t);
  execute format('drop policy if exists %I on public.%I',t||'_pr4_read',t);
  execute format('create policy %I on public.%I for select to authenticated using (public.has_restaurant_role(restaurant_id,array[''owner'',''manager'',''cashier'']))',t||'_pr4_read',t);
 end loop;
end $$;

-- Seed standard accounts idempotently for each restaurant.
insert into public.billing_chart_of_accounts(restaurant_id,account_code,account_name,account_type,is_system)
select r.id,a.code,a.name,a.kind,true
from public.restaurants r
cross join (values
 ('CASH','Cash on Hand','asset'),
 ('BANK','Bank Accounts','asset'),
 ('AR','Customer Receivables','asset'),
 ('INVENTORY','Inventory','asset'),
 ('AP','Vendor Payables','liability'),
 ('CUSTOMER_ADV','Customer Advances','liability'),
 ('GST_PAYABLE','GST Payable','liability'),
 ('OWNER_CAPITAL','Owner Capital','equity'),
 ('SALES','Sales Revenue','income'),
 ('OTHER_INCOME','Other Income','income'),
 ('COGS','Cost of Goods Sold','expense'),
 ('OPERATING_EXP','Operating Expenses','expense'),
 ('TAX_EXP','Tax and Duties','expense'),
 ('DISCOUNTS','Sales Discounts','expense')
) as a(code,name,kind)
on conflict(restaurant_id,account_code) do nothing;

-- Open a cashier shift with an opening float and opening drawer transaction.
create or replace function public.open_billing_cashier_shift(
 p_restaurant_id uuid,p_drawer_id uuid,p_opening_float_paise bigint,p_idempotency_key text
) returns uuid language plpgsql security definer set search_path=''
as $$
declare v_user uuid:=auth.uid(); v_shift uuid;
begin
 if v_user is null then raise exception 'Authentication required' using errcode='28000'; end if;
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Cashier access required' using errcode='42501'; end if;
 if p_opening_float_paise<0 or p_opening_float_paise>100000000 then raise exception 'Invalid opening float' using errcode='22023'; end if;
 if p_idempotency_key is null or char_length(p_idempotency_key) not between 8 and 160 then raise exception 'Invalid idempotency key' using errcode='22023'; end if;
 if p_drawer_id is not null and not exists(select 1 from public.billing_cash_drawers where restaurant_id=p_restaurant_id and id=p_drawer_id and is_active) then raise exception 'Drawer not found or inactive' using errcode='22023'; end if;
 select id into v_shift from public.billing_cashier_shifts where restaurant_id=p_restaurant_id and cashier_user_id=v_user and status='open' for update;
 if v_shift is not null then raise exception 'Cashier already has an open shift' using errcode='23505'; end if;
 insert into public.billing_cashier_shifts(restaurant_id,cashier_user_id,drawer_id,opening_float_paise,expected_cash_paise)
 values(p_restaurant_id,v_user,p_drawer_id,p_opening_float_paise,p_opening_float_paise) returning id into v_shift;
 if p_opening_float_paise>0 then
  insert into public.billing_cash_drawer_transactions(restaurant_id,shift_id,transaction_type,direction,amount_paise,description,idempotency_key,created_by)
  values(p_restaurant_id,v_shift,'opening_float','in',p_opening_float_paise,'Opening cash float',p_idempotency_key,v_user);
 end if;
 return v_shift;
end $$;

-- Cash-in/out and paid-in/out are immutable movements tied to an open shift.
create or replace function public.record_billing_cash_movement(
 p_restaurant_id uuid,p_shift_id uuid,p_transaction_type text,p_direction text,
 p_amount_paise bigint,p_description text,p_idempotency_key text
) returns uuid language plpgsql security definer set search_path=''
as $$
declare v_user uuid:=auth.uid(); v_id uuid;
begin
 if v_user is null then raise exception 'Authentication required' using errcode='28000'; end if;
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Cash drawer access required' using errcode='42501'; end if;
 if p_transaction_type not in ('cash_in','cash_out','paid_in','paid_out','petty_cash','adjustment')
  or p_direction not in ('in','out') or p_amount_paise<=0
  or p_idempotency_key is null or char_length(p_idempotency_key) not between 8 and 160 then
  raise exception 'Invalid cash movement' using errcode='22023';
 end if;
 if exists(select 1 from public.billing_cash_drawer_transactions where restaurant_id=p_restaurant_id and idempotency_key=p_idempotency_key) then
  select id into v_id from public.billing_cash_drawer_transactions where restaurant_id=p_restaurant_id and idempotency_key=p_idempotency_key;
  return v_id;
 end if;
 perform 1 from public.billing_cashier_shifts where restaurant_id=p_restaurant_id and id=p_shift_id
  and status='open' and (cashier_user_id=v_user or public.has_restaurant_role(p_restaurant_id,array['owner','manager'])) for update;
 if not found then raise exception 'Open shift not found or not accessible' using errcode='42501'; end if;
 insert into public.billing_cash_drawer_transactions(restaurant_id,shift_id,transaction_type,direction,amount_paise,description,idempotency_key,created_by)
 values(p_restaurant_id,p_shift_id,p_transaction_type,p_direction,p_amount_paise,left(coalesce(p_description,''),500),p_idempotency_key,v_user)
 returning id into v_id;
 update public.billing_cashier_shifts set expected_cash_paise=expected_cash_paise+case when p_direction='in' then p_amount_paise else -p_amount_paise end,updated_at=now()
 where restaurant_id=p_restaurant_id and id=p_shift_id;
 return v_id;
end $$;

-- Close shift using a counted balance; variance is stored for approval/review.
create or replace function public.close_billing_cashier_shift(
 p_restaurant_id uuid,p_shift_id uuid,p_counted_cash_paise bigint,p_closing_notes text
) returns bigint language plpgsql security definer set search_path=''
as $$
declare v_user uuid:=auth.uid(); v_expected bigint; v_cashier uuid; v_variance bigint;
begin
 if v_user is null then raise exception 'Authentication required' using errcode='28000'; end if;
 if p_counted_cash_paise<0 then raise exception 'Counted cash cannot be negative' using errcode='22023'; end if;
 select expected_cash_paise,cashier_user_id into v_expected,v_cashier
 from public.billing_cashier_shifts where restaurant_id=p_restaurant_id and id=p_shift_id and status='open' for update;
 if not found then raise exception 'Open shift not found' using errcode='P0002'; end if;
 if v_cashier<>v_user and not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then raise exception 'Cannot close another cashier shift' using errcode='42501'; end if;
 v_variance:=p_counted_cash_paise-v_expected;
 update public.billing_cashier_shifts set status='closed',counted_cash_paise=p_counted_cash_paise,variance_paise=v_variance,
  closed_at=now(),closed_by=v_user,closing_notes=left(coalesce(p_closing_notes,''),1000),updated_at=now()
 where restaurant_id=p_restaurant_id and id=p_shift_id;
 return v_variance;
end $$;

-- Manager/owner approval is required before an expense can be paid.
create or replace function public.review_billing_expense(
 p_restaurant_id uuid,p_expense_id uuid,p_approve boolean
) returns uuid language plpgsql security definer set search_path=''
as $$
declare v_user uuid:=auth.uid(); v_status text;
begin
 if v_user is null then raise exception 'Authentication required' using errcode='28000'; end if;
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then raise exception 'Expense approval requires owner or manager' using errcode='42501'; end if;
 select status into v_status from public.billing_expenses where restaurant_id=p_restaurant_id and id=p_expense_id for update;
 if not found or v_status not in ('submitted','approved','rejected') then raise exception 'Expense cannot be reviewed in its current state' using errcode='22023'; end if;
 update public.billing_expenses set status=case when p_approve then 'approved' else 'rejected' end,
  approved_by=case when p_approve then v_user else null end,approved_at=case when p_approve then now() else null end,updated_at=now()
 where restaurant_id=p_restaurant_id and id=p_expense_id;
 return p_expense_id;
end $$;

-- Vendor bill payment is idempotent and atomically updates bill balance/status.
create or replace function public.record_billing_vendor_payment(
 p_restaurant_id uuid,p_vendor_id uuid,p_bill_id uuid,p_amount_paise bigint,
 p_payment_method text,p_payment_reference text,p_idempotency_key text
) returns uuid language plpgsql security definer set search_path=''
as $$
declare v_user uuid:=auth.uid(); v_payment uuid; v_total bigint; v_paid bigint;
begin
 if v_user is null then raise exception 'Authentication required' using errcode='28000'; end if;
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then raise exception 'Vendor payment requires owner or manager' using errcode='42501'; end if;
 if p_amount_paise<=0 or p_payment_method not in ('cash','upi','card','bank_transfer','other')
  or p_idempotency_key is null or char_length(p_idempotency_key) not between 8 and 160 then raise exception 'Invalid vendor payment' using errcode='22023'; end if;
 select id into v_payment from public.billing_vendor_payments where restaurant_id=p_restaurant_id and idempotency_key=p_idempotency_key;
 if v_payment is not null then return v_payment; end if;
 if p_bill_id is not null then
  select total_paise,paid_paise into v_total,v_paid from public.billing_vendor_bills
   where restaurant_id=p_restaurant_id and id=p_bill_id and vendor_id=p_vendor_id and status<>'void' for update;
  if not found or v_paid+p_amount_paise>v_total then raise exception 'Vendor bill not found or payment exceeds outstanding balance' using errcode='22023'; end if;
 end if;
 insert into public.billing_vendor_payments(restaurant_id,vendor_id,bill_id,amount_paise,payment_method,payment_reference,idempotency_key,created_by)
 values(p_restaurant_id,p_vendor_id,p_bill_id,p_amount_paise,p_payment_method,left(coalesce(p_payment_reference,''),160),p_idempotency_key,v_user)
 returning id into v_payment;
 if p_bill_id is not null then
  update public.billing_vendor_bills set paid_paise=paid_paise+p_amount_paise,
   status=case when paid_paise+p_amount_paise=total_paise then 'paid' else 'partially_paid' end,updated_at=now()
  where restaurant_id=p_restaurant_id and id=p_bill_id;
 end if;
 return v_payment;
end $$;

-- Accounting report foundations derived only from posted journal lines.
create or replace view public.billing_trial_balance
with (security_invoker=true) as
select l.restaurant_id,l.account_code,l.account_name,
 sum(l.debit_paise)::bigint as debit_paise,
 sum(l.credit_paise)::bigint as credit_paise,
 (sum(l.debit_paise)-sum(l.credit_paise))::bigint as net_debit_paise
from public.billing_journal_lines l
join public.billing_journal_entries e on e.restaurant_id=l.restaurant_id and e.id=l.journal_entry_id
group by l.restaurant_id,l.account_code,l.account_name;

create or replace view public.billing_profit_and_loss
with (security_invoker=true) as
select restaurant_id,account_code,account_name,
 case when account_code in ('SALES','OTHER_INCOME') then sum(credit_paise-debit_paise)
      else sum(debit_paise-credit_paise) end::bigint as balance_paise
from public.billing_journal_lines
where account_code in ('SALES','OTHER_INCOME','COGS','OPERATING_EXP','TAX_EXP','DISCOUNTS')
group by restaurant_id,account_code,account_name;

create or replace view public.billing_balance_sheet
with (security_invoker=true) as
select restaurant_id,account_code,account_name,
 case when account_code in ('ASSET','CASH','BANK','AR','INVENTORY') then sum(debit_paise-credit_paise)
      else sum(credit_paise-debit_paise) end::bigint as balance_paise
from public.billing_journal_lines
where account_code in ('CASH','BANK','AR','INVENTORY','AP','CUSTOMER_ADV','GST_PAYABLE','OWNER_CAPITAL')
group by restaurant_id,account_code,account_name;

grant select on public.billing_trial_balance,public.billing_profit_and_loss,public.billing_balance_sheet to authenticated;

-- Restrict direct mutation of cash movements; use the validated RPC above.
revoke insert,update,delete on public.billing_cash_drawer_transactions from anon,authenticated;
revoke insert,update,delete on public.billing_vendor_payments from anon,authenticated;
revoke insert,update,delete on public.billing_journal_entries,public.billing_journal_lines,public.billing_financial_audit from anon,authenticated;

commit;
