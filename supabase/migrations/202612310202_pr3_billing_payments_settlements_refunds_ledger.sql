-- PR3: payment attempts, settlement reconciliation, customer balances and append-only double-entry journal.
begin;

create table if not exists public.billing_payment_attempts (
 id uuid primary key default gen_random_uuid(),
 restaurant_id uuid not null references public.restaurants(id) on delete restrict,
 order_id uuid,
 payment_transaction_id uuid,
 provider text not null default 'manual' check(provider in ('manual','razorpay','other')),
 method text not null check(method in ('cash','upi','card','bank_transfer','wallet','gift_card','customer_credit','advance','razorpay','other')),
 amount_paise bigint not null check(amount_paise>0 and amount_paise<=1000000000),
 currency char(3) not null default 'INR' check(currency='INR'),
 status text not null default 'initiated' check(status in ('initiated','pending','authorized','captured','failed','cancelled','refunded','partially_refunded')),
 idempotency_key text not null check(char_length(idempotency_key) between 8 and 160),
 provider_order_id text,
 provider_payment_id text,
 transaction_reference text,
 failure_code text,
 failure_message text,
 metadata jsonb not null default '{}'::jsonb check(jsonb_typeof(metadata)='object'),
 created_by uuid references auth.users(id),
 created_at timestamptz not null default now(),
 updated_at timestamptz not null default now(),
 unique(restaurant_id,id),
 unique(restaurant_id,idempotency_key),
 unique(restaurant_id,provider_payment_id)
);
create index if not exists billing_payment_attempts_order_idx on public.billing_payment_attempts(restaurant_id,order_id,created_at desc);
create index if not exists billing_payment_attempts_status_idx on public.billing_payment_attempts(restaurant_id,status,created_at);

create table if not exists public.billing_gateway_settlements (
 id uuid primary key default gen_random_uuid(),
 restaurant_id uuid not null references public.restaurants(id) on delete restrict,
 provider text not null check(provider in ('razorpay','other')),
 provider_settlement_id text not null,
 gross_paise bigint not null check(gross_paise>=0),
 fee_paise bigint not null default 0 check(fee_paise>=0),
 tax_on_fee_paise bigint not null default 0 check(tax_on_fee_paise>=0),
 net_paise bigint not null check(net_paise>=0),
 currency char(3) not null default 'INR' check(currency='INR'),
 status text not null default 'pending' check(status in ('pending','settled','reconciled','disputed')),
 settled_at timestamptz,
 raw_summary jsonb not null default '{}'::jsonb,
 created_at timestamptz not null default now(),
 unique(restaurant_id,provider,provider_settlement_id),
 unique(restaurant_id,id),
 check(net_paise=gross_paise-fee_paise-tax_on_fee_paise)
);
create table if not exists public.billing_settlement_items (
 id uuid primary key default gen_random_uuid(),
 restaurant_id uuid not null references public.restaurants(id) on delete restrict,
 settlement_id uuid not null,
 payment_attempt_id uuid not null,
 gross_paise bigint not null check(gross_paise>0),
 fee_paise bigint not null default 0 check(fee_paise>=0),
 net_paise bigint not null check(net_paise=gross_paise-fee_paise),
 matched boolean not null default false,
 matched_at timestamptz,
 unique(restaurant_id,settlement_id,payment_attempt_id),
 foreign key(restaurant_id,settlement_id) references public.billing_gateway_settlements(restaurant_id,id) on delete restrict,
 foreign key(restaurant_id,payment_attempt_id) references public.billing_payment_attempts(restaurant_id,id) on delete restrict
);

create table if not exists public.billing_journal_entries (
 id uuid primary key default gen_random_uuid(),
 restaurant_id uuid not null references public.restaurants(id) on delete restrict,
 source_type text not null check(source_type in ('payment','refund','sale','tax','discount','gateway_fee','settlement','receivable','payable','adjustment')),
 source_id uuid not null,
 idempotency_key text not null check(char_length(idempotency_key) between 8 and 160),
 description text not null default '',
 posted_at timestamptz not null default now(),
 posted_by uuid references auth.users(id),
 created_at timestamptz not null default now(),
 unique(restaurant_id,id),
 unique(restaurant_id,idempotency_key)
);
create table if not exists public.billing_journal_lines (
 id uuid primary key default gen_random_uuid(),
 restaurant_id uuid not null references public.restaurants(id) on delete restrict,
 journal_entry_id uuid not null,
 account_code text not null check(account_code ~ '^[A-Z0-9_-]{2,32}$'),
 account_name text not null,
 debit_paise bigint not null default 0 check(debit_paise>=0),
 credit_paise bigint not null default 0 check(credit_paise>=0),
 created_at timestamptz not null default now(),
 foreign key(restaurant_id,journal_entry_id) references public.billing_journal_entries(restaurant_id,id) on delete restrict,
 check((debit_paise>0 and credit_paise=0) or (credit_paise>0 and debit_paise=0))
);
create index if not exists billing_journal_lines_account_idx on public.billing_journal_lines(restaurant_id,account_code,created_at);

create table if not exists public.billing_financial_audit (
 id bigint generated always as identity primary key,
 restaurant_id uuid not null references public.restaurants(id) on delete restrict,
 actor_id uuid references auth.users(id),
 entity_type text not null,
 entity_id uuid not null,
 action text not null,
 before_data jsonb,
 after_data jsonb,
 request_id text,
 created_at timestamptz not null default now()
);
create index if not exists billing_financial_audit_entity_idx on public.billing_financial_audit(restaurant_id,entity_type,entity_id,created_at desc);

create table if not exists public.billing_refund_requests (
 id uuid primary key default gen_random_uuid(),
 restaurant_id uuid not null references public.restaurants(id) on delete restrict,
 payment_transaction_id uuid not null,
 amount_paise bigint not null check(amount_paise>0),
 reason text not null check(char_length(trim(reason)) between 1 and 500),
 status text not null default 'requested' check(status in ('requested','approved','rejected','processed','failed')),
 requested_by uuid not null references auth.users(id),
 reviewed_by uuid references auth.users(id),
 reviewed_at timestamptz,
 refund_id uuid,
 idempotency_key text not null check(char_length(idempotency_key) between 8 and 160),
 created_at timestamptz not null default now(),
 updated_at timestamptz not null default now(),
 unique(restaurant_id,idempotency_key)
);

do $$
declare t text;
begin
 foreach t in array array['billing_payment_attempts','billing_gateway_settlements','billing_settlement_items','billing_journal_entries','billing_journal_lines','billing_financial_audit','billing_refund_requests'] loop
  execute format('alter table public.%I enable row level security',t);
  execute format('revoke all on public.%I from anon, public',t);
  execute format('grant select on public.%I to authenticated',t);
  execute format('drop policy if exists %I on public.%I',t||'_billing_read',t);
  execute format('create policy %I on public.%I for select to authenticated using (public.has_restaurant_role(restaurant_id,array[''owner'',''manager'']))',t||'_billing_read',t);
 end loop;
end $$;

create or replace function public.post_billing_journal(
 p_restaurant_id uuid,p_source_type text,p_source_id uuid,p_idempotency_key text,p_description text,p_lines jsonb
) returns uuid language plpgsql security definer set search_path=''
as $$
declare v_user uuid:=auth.uid(); v_id uuid; v_line jsonb; v_debits numeric:=0; v_credits numeric:=0;
begin
 if v_user is null then raise exception 'Authentication required' using errcode='28000'; end if;
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then raise exception 'Financial ledger access required' using errcode='42501'; end if;
 if p_source_type not in ('payment','refund','sale','tax','discount','gateway_fee','settlement','receivable','payable','adjustment')
 or p_idempotency_key is null or char_length(p_idempotency_key) not between 8 and 160
 or jsonb_typeof(p_lines)<>'array' or jsonb_array_length(p_lines)<2 or jsonb_array_length(p_lines)>40 then
  raise exception 'Invalid journal entry' using errcode='22023';
 end if;
 if exists(select 1 from public.billing_journal_entries where restaurant_id=p_restaurant_id and idempotency_key=p_idempotency_key) then
  select id into v_id from public.billing_journal_entries where restaurant_id=p_restaurant_id and idempotency_key=p_idempotency_key;
  return v_id;
 end if;
 for v_line in select value from jsonb_array_elements(p_lines) loop
  if coalesce(v_line->>'account_code','') !~ '^[A-Z0-9_-]{2,32}$'
   or coalesce(v_line->>'account_name','')=''
   or coalesce(v_line->>'debit_paise','0') !~ '^[0-9]+$'
   or coalesce(v_line->>'credit_paise','0') !~ '^[0-9]+$'
   or ((v_line->>'debit_paise')::numeric>0 and (v_line->>'credit_paise')::numeric>0)
   or ((v_line->>'debit_paise')::numeric=0 and (v_line->>'credit_paise')::numeric=0) then
    raise exception 'Invalid journal line' using errcode='22023';
  end if;
  v_debits:=v_debits+(v_line->>'debit_paise')::numeric;
  v_credits:=v_credits+(v_line->>'credit_paise')::numeric;
 end loop;
 if v_debits=0 or v_debits<>v_credits then raise exception 'Journal debits and credits must balance' using errcode='22023'; end if;
 insert into public.billing_journal_entries(restaurant_id,source_type,source_id,idempotency_key,description,posted_by)
 values(p_restaurant_id,p_source_type,p_source_id,p_idempotency_key,left(coalesce(p_description,''),300),v_user) returning id into v_id;
 for v_line in select value from jsonb_array_elements(p_lines) loop
  insert into public.billing_journal_lines(restaurant_id,journal_entry_id,account_code,account_name,debit_paise,credit_paise)
  values(p_restaurant_id,v_id,v_line->>'account_code',left(v_line->>'account_name',120),
   (v_line->>'debit_paise')::bigint,(v_line->>'credit_paise')::bigint);
 end loop;
 insert into public.billing_financial_audit(restaurant_id,actor_id,entity_type,entity_id,action,after_data)
 values(p_restaurant_id,v_user,'journal_entry',v_id,'posted',jsonb_build_object('source_type',p_source_type,'source_id',p_source_id,'debits_paise',v_debits,'credits_paise',v_credits));
 return v_id;
end $$;
revoke all on function public.post_billing_journal(uuid,text,uuid,text,text,jsonb) from public,anon;
grant execute on function public.post_billing_journal(uuid,text,uuid,text,text,jsonb) to authenticated;

create or replace function public.record_billing_payment_attempt(
 p_restaurant_id uuid,p_order_id uuid,p_method text,p_provider text,p_amount_paise bigint,
 p_idempotency_key text,p_reference text default null,p_provider_order_id text default null,
 p_provider_payment_id text default null,p_status text default 'captured',p_metadata jsonb default '{}'::jsonb
) returns uuid language plpgsql security definer set search_path=''
as $$
declare v_user uuid:=auth.uid(); v_id uuid; v_order public.restaurant_orders%rowtype;
begin
 if v_user is null then raise exception 'Authentication required' using errcode='28000'; end if;
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Billing access required' using errcode='42501'; end if;
 if p_method not in ('cash','upi','card','bank_transfer','wallet','gift_card','customer_credit','advance','razorpay','other')
 or p_provider not in ('manual','razorpay','other') or p_status not in ('initiated','pending','authorized','captured','failed','cancelled')
 or p_amount_paise is null or p_amount_paise<=0 or p_amount_paise>1000000000
 or p_idempotency_key is null or char_length(p_idempotency_key) not between 8 and 160 then
  raise exception 'Invalid payment attempt' using errcode='22023';
 end if;
 if p_order_id is not null then
  select * into v_order from public.restaurant_orders where id=p_order_id and restaurant_id=p_restaurant_id for update;
  if not found then raise exception 'Order not found' using errcode='P0002'; end if;
 end if;
 select id into v_id from public.billing_payment_attempts where restaurant_id=p_restaurant_id and idempotency_key=p_idempotency_key;
 if found then return v_id; end if;
 insert into public.billing_payment_attempts(restaurant_id,order_id,provider,method,amount_paise,status,idempotency_key,provider_order_id,provider_payment_id,transaction_reference,metadata,created_by)
 values(p_restaurant_id,p_order_id,p_provider,p_method,p_amount_paise,p_status,p_idempotency_key,p_provider_order_id,p_provider_payment_id,left(coalesce(p_reference,''),160),coalesce(p_metadata,'{}'::jsonb),v_user)
 returning id into v_id;
 insert into public.billing_financial_audit(restaurant_id,actor_id,entity_type,entity_id,action,after_data)
 values(p_restaurant_id,v_user,'payment_attempt',v_id,'created',jsonb_build_object('method',p_method,'provider',p_provider,'amount_paise',p_amount_paise,'status',p_status));
 return v_id;
end $$;
revoke all on function public.record_billing_payment_attempt(uuid,uuid,text,text,bigint,text,text,text,text,text,jsonb) from public,anon;
grant execute on function public.record_billing_payment_attempt(uuid,uuid,text,text,bigint,text,text,text,text,text,jsonb) to authenticated;

create or replace function public.request_billing_refund(
 p_restaurant_id uuid,p_payment_transaction_id uuid,p_amount_paise bigint,p_reason text,p_idempotency_key text
) returns uuid language plpgsql security definer set search_path=''
as $$
declare v_user uuid:=auth.uid(); v_payment public.payment_transactions%rowtype; v_id uuid;
begin
 if v_user is null then raise exception 'Authentication required' using errcode='28000'; end if;
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','cashier']) then raise exception 'Refund request access required' using errcode='42501'; end if;
 if p_amount_paise is null or p_amount_paise<=0 or coalesce(trim(p_reason),'')='' or char_length(p_reason)>500
 or p_idempotency_key is null or char_length(p_idempotency_key) not between 8 and 160 then raise exception 'Invalid refund request' using errcode='22023'; end if;
 select * into v_payment from public.payment_transactions where id=p_payment_transaction_id and restaurant_id=p_restaurant_id for update;
 if not found or v_payment.status not in ('paid','partially_refunded') then raise exception 'Payment is not refundable' using errcode='55000'; end if;
 if p_amount_paise>v_payment.amount_paise-v_payment.refunded_amount_paise then raise exception 'Refund exceeds remaining captured amount' using errcode='22023'; end if;
 insert into public.billing_refund_requests(restaurant_id,payment_transaction_id,amount_paise,reason,requested_by,idempotency_key)
 values(p_restaurant_id,p_payment_transaction_id,p_amount_paise,trim(p_reason),v_user,p_idempotency_key)
 on conflict(restaurant_id,idempotency_key) do update set updated_at=now()
 returning id into v_id;
 insert into public.billing_financial_audit(restaurant_id,actor_id,entity_type,entity_id,action,after_data)
 values(p_restaurant_id,v_user,'refund_request',v_id,'requested',jsonb_build_object('amount_paise',p_amount_paise,'reason',left(p_reason,500)));
 return v_id;
end $$;
revoke all on function public.request_billing_refund(uuid,uuid,bigint,text,text) from public,anon;
grant execute on function public.request_billing_refund(uuid,uuid,bigint,text,text) to authenticated;

create or replace function public.review_billing_refund(
 p_restaurant_id uuid,p_refund_request_id uuid,p_approve boolean
) returns void language plpgsql security definer set search_path=''
as $$
declare v_user uuid:=auth.uid(); v_req public.billing_refund_requests%rowtype;
begin
 if v_user is null then raise exception 'Authentication required' using errcode='28000'; end if;
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then raise exception 'Only owner or manager can approve refunds' using errcode='42501'; end if;
 select * into v_req from public.billing_refund_requests where id=p_refund_request_id and restaurant_id=p_restaurant_id for update;
 if not found or v_req.status<>'requested' then raise exception 'Refund request is not awaiting review' using errcode='55000'; end if;
 if v_req.requested_by=v_user then raise exception 'Refund requester cannot approve their own request' using errcode='42501'; end if;
 update public.billing_refund_requests set status=case when p_approve then 'approved' else 'rejected' end,reviewed_by=v_user,reviewed_at=now(),updated_at=now()
 where id=p_refund_request_id and restaurant_id=p_restaurant_id;
 insert into public.billing_financial_audit(restaurant_id,actor_id,entity_type,entity_id,action,after_data)
 values(p_restaurant_id,v_user,'refund_request',p_refund_request_id,case when p_approve then 'approved' else 'rejected' end,jsonb_build_object('requested_by',v_req.requested_by,'amount_paise',v_req.amount_paise));
end $$;
revoke all on function public.review_billing_refund(uuid,uuid,boolean) from public,anon;
grant execute on function public.review_billing_refund(uuid,uuid,boolean) to authenticated;

create or replace function public.prevent_billing_financial_mutation()
returns trigger language plpgsql set search_path=''
as $$
begin
 raise exception 'Financial ledger records are immutable' using errcode='55000';
end $$;
drop trigger if exists billing_journal_entries_immutable on public.billing_journal_entries;
create trigger billing_journal_entries_immutable before update or delete on public.billing_journal_entries for each row execute function public.prevent_billing_financial_mutation();
drop trigger if exists billing_journal_lines_immutable on public.billing_journal_lines;
create trigger billing_journal_lines_immutable before update or delete on public.billing_journal_lines for each row execute function public.prevent_billing_financial_mutation();
drop trigger if exists billing_financial_audit_immutable on public.billing_financial_audit;
create trigger billing_financial_audit_immutable before update or delete on public.billing_financial_audit for each row execute function public.prevent_billing_financial_mutation();

commit;
notify pgrst,'reload schema';
