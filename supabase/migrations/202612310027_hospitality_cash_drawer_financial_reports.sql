-- PR5G: tenant-scoped hotel cash drawers, reconciliation and financial reporting.
begin;

create table if not exists public.hospitality_cash_drawer_sessions (
 id uuid primary key default gen_random_uuid(),
 restaurant_id uuid not null references public.restaurants(id) on delete restrict,
 drawer_name text not null default 'Main cash drawer' check(char_length(trim(drawer_name)) between 2 and 80),
 opened_by uuid references auth.users(id) on delete set null,
 opened_at timestamptz not null default now(),
 opening_float_paise bigint not null check(opening_float_paise>=0 and opening_float_paise<=1000000000),
 status text not null default 'open' check(status in ('open','closed')),
 closed_by uuid references auth.users(id) on delete set null,
 closed_at timestamptz,
 expected_cash_paise bigint,
 actual_cash_paise bigint,
 variance_paise bigint,
 closing_note text check(closing_note is null or char_length(closing_note)<=500),
 created_at timestamptz not null default now(),
 updated_at timestamptz not null default now(),
 unique(restaurant_id,id),
 check((status='open' and closed_at is null and closed_by is null and actual_cash_paise is null and variance_paise is null)
    or (status='closed' and closed_at is not null and actual_cash_paise is not null and expected_cash_paise is not null and variance_paise=actual_cash_paise-expected_cash_paise))
);
create unique index if not exists hospitality_cash_drawer_one_open_per_restaurant
 on public.hospitality_cash_drawer_sessions(restaurant_id) where status='open';
create index if not exists hospitality_cash_drawer_history_idx
 on public.hospitality_cash_drawer_sessions(restaurant_id,opened_at desc);

create table if not exists public.hospitality_cash_drawer_movements (
 id uuid primary key default gen_random_uuid(),
 restaurant_id uuid not null references public.restaurants(id) on delete restrict,
 session_id uuid not null,
 movement_type text not null check(movement_type in ('cash_in','cash_out')),
 amount_paise bigint not null check(amount_paise>0 and amount_paise<=100000000),
 reason text not null check(char_length(trim(reason)) between 3 and 240),
 reference text check(reference is null or char_length(reference)<=120),
 idempotency_key uuid not null,
 created_by uuid references auth.users(id) on delete set null,
 created_at timestamptz not null default now(),
 unique(restaurant_id,id),
 unique(restaurant_id,idempotency_key),
 foreign key(restaurant_id,session_id) references public.hospitality_cash_drawer_sessions(restaurant_id,id) on delete restrict
);
create index if not exists hospitality_cash_drawer_movements_history_idx
 on public.hospitality_cash_drawer_movements(restaurant_id,session_id,created_at);

alter table public.hospitality_cash_drawer_sessions enable row level security;
alter table public.hospitality_cash_drawer_movements enable row level security;
revoke all on public.hospitality_cash_drawer_sessions,public.hospitality_cash_drawer_movements from anon,authenticated;
grant all on public.hospitality_cash_drawer_sessions,public.hospitality_cash_drawer_movements to service_role;
grant select on public.hospitality_cash_drawer_sessions,public.hospitality_cash_drawer_movements to authenticated;
create policy hospitality_cash_drawer_sessions_read on public.hospitality_cash_drawer_sessions
 for select to authenticated using(public.has_restaurant_role(restaurant_id,array['owner','manager','server']));
create policy hospitality_cash_drawer_movements_read on public.hospitality_cash_drawer_movements
 for select to authenticated using(public.has_restaurant_role(restaurant_id,array['owner','manager','server']));

create or replace function public.open_hospitality_cash_drawer(
 p_restaurant_id uuid,p_drawer_name text,p_opening_float_paise bigint
) returns uuid language plpgsql security definer set search_path=''
as $$
declare v_user uuid:=auth.uid(); v_id uuid;
begin
 if v_user is null then raise exception 'Authentication required' using errcode='28000'; end if;
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then
  raise exception 'Only an owner or manager can open a cash drawer' using errcode='42501'; end if;
 if char_length(trim(coalesce(p_drawer_name,''))) not between 2 and 80
  or p_opening_float_paise is null or p_opening_float_paise<0 or p_opening_float_paise>1000000000 then
  raise exception 'Enter a valid drawer name and opening float' using errcode='22023'; end if;
 insert into public.hospitality_cash_drawer_sessions(restaurant_id,drawer_name,opened_by,opening_float_paise)
 values(p_restaurant_id,trim(p_drawer_name),v_user,p_opening_float_paise) returning id into v_id;
 return v_id;
exception when unique_violation then
 raise exception 'This cash drawer already has an open session' using errcode='23505';
end; $$;

create or replace function public.record_hospitality_cash_drawer_movement(
 p_restaurant_id uuid,p_session_id uuid,p_movement_type text,p_amount_paise bigint,
 p_reason text,p_idempotency_key uuid,p_reference text default null
) returns uuid language plpgsql security definer set search_path=''
as $$
declare v_user uuid:=auth.uid(); v_session public.hospitality_cash_drawer_sessions%rowtype;
 v_existing public.hospitality_cash_drawer_movements%rowtype; v_id uuid;
begin
 if v_user is null then raise exception 'Authentication required' using errcode='28000'; end if;
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then
  raise exception 'Only an owner or manager can record drawer adjustments' using errcode='42501'; end if;
 if p_movement_type not in ('cash_in','cash_out') or p_amount_paise is null or p_amount_paise<=0
  or p_amount_paise>100000000 or p_idempotency_key is null
  or char_length(trim(coalesce(p_reason,''))) not between 3 and 240
  or coalesce(char_length(p_reference),0)>120 then
  raise exception 'Invalid cash movement details' using errcode='22023'; end if;
 select * into v_session from public.hospitality_cash_drawer_sessions
  where restaurant_id=p_restaurant_id and id=p_session_id for update;
 if not found or v_session.status<>'open' then raise exception 'Open cash drawer session not found' using errcode='55000'; end if;
 select * into v_existing from public.hospitality_cash_drawer_movements
  where restaurant_id=p_restaurant_id and idempotency_key=p_idempotency_key;
 if found then
  if v_existing.session_id<>p_session_id or v_existing.movement_type<>p_movement_type
   or v_existing.amount_paise<>p_amount_paise or v_existing.reason<>trim(p_reason) then
   raise exception 'Idempotency key was used for a different movement' using errcode='22023'; end if;
  return v_existing.id;
 end if;
 insert into public.hospitality_cash_drawer_movements(restaurant_id,session_id,movement_type,amount_paise,reason,reference,idempotency_key,created_by)
 values(p_restaurant_id,p_session_id,p_movement_type,p_amount_paise,trim(p_reason),nullif(trim(p_reference),''),p_idempotency_key,v_user)
 returning id into v_id;
 return v_id;
end; $$;

create or replace function public.close_hospitality_cash_drawer(
 p_restaurant_id uuid,p_session_id uuid,p_actual_cash_paise bigint,p_closing_note text default null
) returns jsonb language plpgsql security definer set search_path=''
as $$
declare v_user uuid:=auth.uid(); v_session public.hospitality_cash_drawer_sessions%rowtype;
 v_cash_sales bigint:=0; v_cash_refunds bigint:=0; v_cash_in bigint:=0; v_cash_out bigint:=0; v_expected bigint;
begin
 if v_user is null then raise exception 'Authentication required' using errcode='28000'; end if;
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then
  raise exception 'Only an owner or manager can close and reconcile a cash drawer' using errcode='42501'; end if;
 if p_actual_cash_paise is null or p_actual_cash_paise<0 or p_actual_cash_paise>10000000000
  or coalesce(char_length(p_closing_note),0)>500 then raise exception 'Invalid closing cash or note' using errcode='22023'; end if;
 select * into v_session from public.hospitality_cash_drawer_sessions
  where restaurant_id=p_restaurant_id and id=p_session_id for update;
 if not found or v_session.status<>'open' then raise exception 'Open cash drawer session not found' using errcode='55000'; end if;
 select coalesce(sum(p.amount_paise),0) into v_cash_sales
 from public.hospitality_folio_payments p
 where p.restaurant_id=p_restaurant_id and p.payment_method='cash'
  and p.received_at>=v_session.opened_at and p.received_at<=now();
 select coalesce(sum(r.amount_paise),0) into v_cash_refunds
 from public.hospitality_folio_refunds r
 where r.restaurant_id=p_restaurant_id and r.status='processed' and r.refund_method='cash'
  and r.processed_at>=v_session.opened_at and r.processed_at<=now();
 select coalesce(sum(amount_paise) filter(where movement_type='cash_in'),0),
        coalesce(sum(amount_paise) filter(where movement_type='cash_out'),0)
 into v_cash_in,v_cash_out from public.hospitality_cash_drawer_movements
 where restaurant_id=p_restaurant_id and session_id=p_session_id;
 v_expected:=v_session.opening_float_paise+v_cash_sales-v_cash_refunds+v_cash_in-v_cash_out;
 if v_expected<0 then raise exception 'Cash ledger is negative; resolve movements before closing' using errcode='55000'; end if;
 update public.hospitality_cash_drawer_sessions set status='closed',closed_by=v_user,closed_at=now(),
  expected_cash_paise=v_expected,actual_cash_paise=p_actual_cash_paise,
  variance_paise=p_actual_cash_paise-v_expected,closing_note=nullif(trim(p_closing_note),''),
  updated_at=now() where restaurant_id=p_restaurant_id and id=p_session_id;
 return jsonb_build_object('session_id',p_session_id,'opening_float_paise',v_session.opening_float_paise,
  'cash_sales_paise',v_cash_sales,'cash_refunds_paise',v_cash_refunds,'cash_in_paise',v_cash_in,
  'cash_out_paise',v_cash_out,'expected_cash_paise',v_expected,'actual_cash_paise',p_actual_cash_paise,
  'variance_paise',p_actual_cash_paise-v_expected,'closed_at',now());
end; $$;

create or replace function public.get_hospitality_financial_report(
 p_restaurant_id uuid,p_from timestamptz,p_to timestamptz
) returns jsonb language plpgsql stable security definer set search_path=''
as $$
declare v_result jsonb;
begin
 if auth.uid() is null then raise exception 'Authentication required' using errcode='28000'; end if;
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then
  raise exception 'Financial report access requires owner or manager role' using errcode='42501'; end if;
 if p_from is null or p_to is null or p_to<=p_from or p_to-p_from>interval '367 days' then
  raise exception 'Choose a valid report period up to 366 days' using errcode='22023'; end if;
 select jsonb_build_object(
  'period_from',p_from,'period_to',p_to,
  'gross_collections_paise',coalesce((select sum(amount_paise) from public.hospitality_folio_payments
    where restaurant_id=p_restaurant_id and received_at>=p_from and received_at<p_to),0),
  'cash_collections_paise',coalesce((select sum(amount_paise) from public.hospitality_folio_payments
    where restaurant_id=p_restaurant_id and payment_method='cash' and received_at>=p_from and received_at<p_to),0),
  'upi_collections_paise',coalesce((select sum(amount_paise) from public.hospitality_folio_payments
    where restaurant_id=p_restaurant_id and payment_method='upi' and received_at>=p_from and received_at<p_to),0),
  'card_collections_paise',coalesce((select sum(amount_paise) from public.hospitality_folio_payments
    where restaurant_id=p_restaurant_id and payment_method='card' and received_at>=p_from and received_at<p_to),0),
  'bank_collections_paise',coalesce((select sum(amount_paise) from public.hospitality_folio_payments
    where restaurant_id=p_restaurant_id and payment_method='bank_transfer' and received_at>=p_from and received_at<p_to),0),
  'refunds_paise',coalesce((select sum(amount_paise) from public.hospitality_folio_refunds
    where restaurant_id=p_restaurant_id and status='processed' and processed_at>=p_from and processed_at<p_to),0),
  'cash_refunds_paise',coalesce((select sum(amount_paise) from public.hospitality_folio_refunds
    where restaurant_id=p_restaurant_id and status='processed' and refund_method='cash' and processed_at>=p_from and processed_at<p_to),0),
  'net_collections_paise',
    coalesce((select sum(amount_paise) from public.hospitality_folio_payments where restaurant_id=p_restaurant_id and received_at>=p_from and received_at<p_to),0)
    -coalesce((select sum(amount_paise) from public.hospitality_folio_refunds where restaurant_id=p_restaurant_id and status='processed' and processed_at>=p_from and processed_at<p_to),0),
  'invoices_issued',coalesce((select count(*) from public.hospitality_invoices where restaurant_id=p_restaurant_id and invoice_issued_at>=p_from and invoice_issued_at<p_to),0),
  'tax_invoiced_paise',coalesce((select sum(total_tax_paise) from public.hospitality_invoices where restaurant_id=p_restaurant_id and issued_at>=p_from and issued_at<p_to),0),
  'credit_notes_paise',coalesce((select sum(total_paise) from public.hospitality_credit_notes where restaurant_id=p_restaurant_id and issued_at>=p_from and issued_at<p_to),0),
  'drawer_sessions_closed',coalesce((select count(*) from public.hospitality_cash_drawer_sessions where restaurant_id=p_restaurant_id and status='closed' and closed_at>=p_from and closed_at<p_to),0),
  'drawer_variance_paise',coalesce((select sum(variance_paise) from public.hospitality_cash_drawer_sessions where restaurant_id=p_restaurant_id and status='closed' and closed_at>=p_from and closed_at<p_to),0)
 ) into v_result;
 return v_result;
end; $$;

revoke all on function public.open_hospitality_cash_drawer(uuid,text,bigint) from public,anon;
revoke all on function public.record_hospitality_cash_drawer_movement(uuid,uuid,text,bigint,text,uuid,text) from public,anon;
revoke all on function public.close_hospitality_cash_drawer(uuid,uuid,bigint,text) from public,anon;
revoke all on function public.get_hospitality_financial_report(uuid,timestamptz,timestamptz) from public,anon;
grant execute on function public.open_hospitality_cash_drawer(uuid,text,bigint) to authenticated;
grant execute on function public.record_hospitality_cash_drawer_movement(uuid,uuid,text,bigint,text,uuid,text) to authenticated;
grant execute on function public.close_hospitality_cash_drawer(uuid,uuid,bigint,text) to authenticated;
grant execute on function public.get_hospitality_financial_report(uuid,timestamptz,timestamptz) to authenticated;

commit;
notify pgrst,'reload schema';
