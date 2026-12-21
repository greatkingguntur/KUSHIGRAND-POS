-- PR4 financial and room-allocation concurrency protection.
begin;
create table if not exists public.billing_financial_mutation_audit (
 id bigint generated always as identity primary key, restaurant_id uuid not null references public.restaurants(id) on delete restrict,
 entity_type text not null, entity_id uuid not null, action text not null check(action in ('insert','update','delete')),
 actor_id uuid references auth.users(id) on delete set null, idempotency_key text, before_state jsonb, after_state jsonb,
 created_at timestamptz not null default now()
);
create index if not exists billing_financial_mutation_audit_entity_idx on public.billing_financial_mutation_audit(restaurant_id,entity_type,entity_id,created_at desc);
alter table public.billing_financial_mutation_audit enable row level security;
revoke all on public.billing_financial_mutation_audit from public,anon,authenticated;
grant select,insert on public.billing_financial_mutation_audit to service_role;

create or replace function public.audit_billing_financial_mutation()
returns trigger language plpgsql security definer set search_path=''
as $$
declare r jsonb; b jsonb; a jsonb; rid uuid; eid uuid;
begin
 if tg_op='DELETE' then r:=to_jsonb(old); b:=r; a:=null;
 elsif tg_op='UPDATE' then r:=to_jsonb(new); b:=to_jsonb(old); a:=r;
 else r:=to_jsonb(new); b:=null; a:=r; end if;
 rid:=nullif(r->>'restaurant_id','')::uuid;
 eid:=coalesce(nullif(r->>'id','')::uuid,nullif(r->>'payment_transaction_id','')::uuid);
 if rid is not null and eid is not null then
  insert into public.billing_financial_mutation_audit(restaurant_id,entity_type,entity_id,action,actor_id,idempotency_key,before_state,after_state)
  values(rid,tg_table_name,eid,lower(tg_op),auth.uid(),nullif(r->>'idempotency_key',''),
   case when b is null then null else jsonb_strip_nulls(jsonb_build_object('status',b->'status','amount_paise',b->'amount_paise','refunded_amount_paise',b->'refunded_amount_paise','paid_paise',b->'paid_paise','payment_status',b->'payment_status')) end,
   case when a is null then null else jsonb_strip_nulls(jsonb_build_object('status',a->'status','amount_paise',a->'amount_paise','refunded_amount_paise',a->'refunded_amount_paise','paid_paise',a->'paid_paise','payment_status',a->'payment_status')) end);
 end if;
 if tg_op='DELETE' then return old; else return new; end if;
end; $$;
revoke all on function public.audit_billing_financial_mutation() from public,anon,authenticated;

create or replace function public.lock_billing_payment_mutation()
returns trigger language plpgsql security definer set search_path=''
as $$
declare oid uuid; rid uuid;
begin
 if tg_op='DELETE' then oid:=old.order_id; rid:=old.restaurant_id; else oid:=new.order_id; rid:=new.restaurant_id; end if;
 if oid is not null then
  perform pg_advisory_xact_lock(hashtextextended(rid::text||':billing-order:'||oid::text,0));
  perform 1 from public.restaurant_orders where restaurant_id=rid and id=oid for update;
  if not found then raise exception 'Payment order does not belong to this restaurant' using errcode='23503'; end if;
 end if;
 if tg_op='DELETE' then return old; else return new; end if;
end; $$;
revoke all on function public.lock_billing_payment_mutation() from public,anon,authenticated;
drop trigger if exists payment_transactions_financial_lock on public.payment_transactions;
create trigger payment_transactions_financial_lock before insert or update or delete on public.payment_transactions
for each row execute function public.lock_billing_payment_mutation();

create unique index if not exists payment_transactions_pr4_idempotency_idx on public.payment_transactions(restaurant_id,idempotency_key);
create unique index if not exists billing_refunds_pr4_idempotency_idx on public.billing_refunds(restaurant_id,idempotency_key);
create unique index if not exists billing_payment_attempts_pr4_idempotency_idx on public.billing_payment_attempts(restaurant_id,idempotency_key);
create unique index if not exists billing_settlement_items_pr4_payment_once_idx on public.billing_settlement_items(restaurant_id,payment_attempt_id);

do $$
declare t text;
begin
 foreach t in array array['payment_transactions','billing_refunds','billing_gateway_refunds','billing_payment_attempts','billing_refund_requests','billing_gateway_settlements','billing_settlement_items','billing_journal_entries','restaurant_receipt_prints','restaurant_split_bills','restaurant_credit_notes','restaurant_cash_drawer_sessions','restaurant_cash_drawer_movements'] loop
  if to_regclass('public.'||t) is not null then
   execute format('drop trigger if exists %I on public.%I',t||'_pr4_financial_audit',t);
   execute format('create trigger %I after insert or update or delete on public.%I for each row execute function public.audit_billing_financial_mutation()',t||'_pr4_financial_audit',t);
  end if;
 end loop;
end $$;

create table if not exists public.hotel_room_allocation_decisions (
 id uuid primary key default gen_random_uuid(), hotel_id uuid not null references public.hotel_properties(id) on delete cascade,
 reservation_id uuid not null, idempotency_key text not null check(char_length(idempotency_key) between 8 and 160),
 requested_room_ids uuid[] not null default '{}', status text not null check(status in ('accepted','conflict')),
 conflict_code text, conflict_message text, actor_id uuid references auth.users(id) on delete set null,
 created_at timestamptz not null default now(), unique(hotel_id,idempotency_key),
 foreign key(hotel_id,reservation_id) references public.hotel_reservations(hotel_id,id) on delete restrict
);
create index if not exists hotel_room_allocation_decisions_reservation_idx on public.hotel_room_allocation_decisions(hotel_id,reservation_id,created_at desc);
alter table public.hotel_room_allocation_decisions enable row level security;
revoke all on public.hotel_room_allocation_decisions from public,anon,authenticated;
grant select,insert on public.hotel_room_allocation_decisions to service_role;

create or replace function public.lock_hotel_room_allocation_mutation()
returns trigger language plpgsql security definer set search_path=''
as $$
declare hid uuid; rid uuid;
begin
 if tg_op='DELETE' then hid:=old.hotel_id; rid:=old.room_id; else hid:=new.hotel_id; rid:=new.room_id; end if;
 perform pg_advisory_xact_lock(hashtextextended(hid::text||':room-allocation:'||rid::text,0));
 if tg_op<>'DELETE' then
  if new.check_out_date<=new.check_in_date then raise exception 'Check-out must be after check-in' using errcode='23514'; end if;
  perform 1 from public.hotel_rooms where hotel_id=hid and id=rid for update;
  if not found then raise exception 'Room does not belong to this hotel' using errcode='23503'; end if;
 end if;
 if tg_op='DELETE' then return old; else return new; end if;
end; $$;
revoke all on function public.lock_hotel_room_allocation_mutation() from public,anon,authenticated;
drop trigger if exists hotel_room_allocations_pr4_lock on public.hotel_reservation_room_allocations;
create trigger hotel_room_allocations_pr4_lock before insert or update or delete on public.hotel_reservation_room_allocations
for each row execute function public.lock_hotel_room_allocation_mutation();
drop trigger if exists hotel_reservations_pr4_room_lock on public.hotel_reservations;
create trigger hotel_reservations_pr4_room_lock before insert or update of room_id,check_in_date,check_out_date,status on public.hotel_reservations
for each row when (new.room_id is not null) execute function public.lock_hotel_room_allocation_mutation();

create or replace function public.hotel_try_assign_reservation_rooms(p_reservation_id uuid,p_room_ids uuid[],p_idempotency_key text)
returns jsonb language plpgsql security invoker set search_path=''
as $$
declare r public.hotel_reservations%rowtype; e public.hotel_room_allocation_decisions%rowtype;
 s text:='accepted'; c text; m text; assigned public.hotel_reservations%rowtype;
begin
 if p_idempotency_key is null or char_length(p_idempotency_key) not between 8 and 160 or coalesce(cardinality(p_room_ids),0)>20 then raise exception 'Invalid room allocation request' using errcode='22023'; end if;
 select * into r from public.hotel_reservations where id=p_reservation_id for update;
 if not found then raise exception 'Reservation not found' using errcode='P0002'; end if;
 if not public.has_hotel_admin_access(r.hotel_id) then raise exception 'Hotel administrator access required' using errcode='42501'; end if;
 select * into e from public.hotel_room_allocation_decisions where hotel_id=r.hotel_id and idempotency_key=p_idempotency_key;
 if found then
  if e.reservation_id<>p_reservation_id or e.requested_room_ids<>coalesce(p_room_ids,'{}'::uuid[]) then raise exception 'Room allocation idempotency key reused with different content' using errcode='23505'; end if;
  return jsonb_build_object('status',e.status,'decision_id',e.id,'conflict_code',e.conflict_code,'conflict_message',e.conflict_message,'idempotent',true);
 end if;
 begin
  assigned:=public.hotel_assign_reservation_rooms(p_reservation_id,coalesce(p_room_ids,'{}'::uuid[]));
 exception when exclusion_violation or unique_violation or check_violation then
  s:='conflict'; c:=sqlstate; m:=left(sqlerrm,500);
 end;
 insert into public.hotel_room_allocation_decisions(hotel_id,reservation_id,idempotency_key,requested_room_ids,status,conflict_code,conflict_message,actor_id)
 values(r.hotel_id,p_reservation_id,p_idempotency_key,coalesce(p_room_ids,'{}'::uuid[]),s,c,m,auth.uid()) returning * into e;
 return jsonb_build_object('status',s,'decision_id',e.id,'reservation_id',p_reservation_id,'conflict_code',c,'conflict_message',m,'idempotent',false);
end; $$;
revoke all on function public.hotel_try_assign_reservation_rooms(uuid,uuid[],text) from public,anon;
grant execute on function public.hotel_try_assign_reservation_rooms(uuid,uuid[],text) to authenticated;

create table if not exists public.hotel_room_allocation_audit (
 id bigint generated always as identity primary key, hotel_id uuid not null references public.hotel_properties(id) on delete cascade,
 allocation_id uuid, reservation_id uuid not null, room_id uuid,
 action text not null check(action in ('insert','update','delete')), actor_id uuid references auth.users(id) on delete set null,
 before_state jsonb, after_state jsonb, created_at timestamptz not null default now()
);
create index if not exists hotel_room_allocation_audit_reservation_idx on public.hotel_room_allocation_audit(hotel_id,reservation_id,created_at desc);
alter table public.hotel_room_allocation_audit enable row level security;
revoke all on public.hotel_room_allocation_audit from public,anon,authenticated;
grant select,insert on public.hotel_room_allocation_audit to service_role;
create or replace function public.audit_hotel_room_allocation_mutation()
returns trigger language plpgsql security definer set search_path=''
as $$
declare r jsonb; b jsonb; a jsonb;
begin
 if tg_op='DELETE' then r:=to_jsonb(old); b:=r; a:=null;
 elsif tg_op='UPDATE' then r:=to_jsonb(new); b:=to_jsonb(old); a:=r;
 else r:=to_jsonb(new); b:=null; a:=r; end if;
 insert into public.hotel_room_allocation_audit(hotel_id,allocation_id,reservation_id,room_id,action,actor_id,before_state,after_state)
 values((r->>'hotel_id')::uuid,case when tg_table_name='hotel_reservation_room_allocations' then nullif(r->>'id','')::uuid else null end,coalesce(nullif(r->>'reservation_id','')::uuid,nullif(r->>'id','')::uuid),nullif(r->>'room_id','')::uuid,lower(tg_op),auth.uid(),
 case when b is null then null else jsonb_build_object('check_in_date',b->'check_in_date','check_out_date',b->'check_out_date','is_active',b->'is_active') end,
 case when a is null then null else jsonb_build_object('check_in_date',a->'check_in_date','check_out_date',a->'check_out_date','is_active',a->'is_active') end);
 if tg_op='DELETE' then return old; else return new; end if;
end; $$;
revoke all on function public.audit_hotel_room_allocation_mutation() from public,anon,authenticated;
drop trigger if exists hotel_room_allocations_pr4_audit on public.hotel_reservation_room_allocations;
create trigger hotel_room_allocations_pr4_audit after insert or update or delete on public.hotel_reservation_room_allocations
for each row execute function public.audit_hotel_room_allocation_mutation();
drop trigger if exists hotel_reservations_pr4_audit on public.hotel_reservations;
create trigger hotel_reservations_pr4_audit after insert or update of room_id,check_in_date,check_out_date,status or delete on public.hotel_reservations
for each row execute function public.audit_hotel_room_allocation_mutation();

-- The active Web/Hotel POS reservation schema uses hospitality_* tables.
create table if not exists public.hospitality_room_reservation_conflicts(
 id uuid primary key default gen_random_uuid(), restaurant_id uuid not null references public.restaurants(id) on delete restrict,
 reservation_id uuid, room_id uuid not null, operation text not null check(operation in ('create','update','cancel','extend_stay','change_room','check_in')),
 request_payload jsonb not null default '{}'::jsonb check(jsonb_typeof(request_payload)='object'),
 conflict_code text, conflict_message text not null, actor_id uuid references auth.users(id) on delete set null,
 created_at timestamptz not null default now(),
 foreign key(restaurant_id,reservation_id) references public.hospitality_reservations(restaurant_id,id) on delete set null,
 foreign key(restaurant_id,room_id) references public.hospitality_rooms(restaurant_id,id) on delete restrict
);
alter table public.hospitality_room_reservation_conflicts enable row level security;
revoke all on public.hospitality_room_reservation_conflicts from public,anon,authenticated;
grant select,insert on public.hospitality_room_reservation_conflicts to service_role;

create table if not exists public.hospitality_room_reservation_audit(
 id bigint generated always as identity primary key, restaurant_id uuid not null references public.restaurants(id) on delete restrict,
 reservation_id uuid not null, room_id uuid not null, action text not null check(action in ('insert','update','delete')),
 actor_id uuid references auth.users(id) on delete set null, before_state jsonb, after_state jsonb, created_at timestamptz not null default now(),
 foreign key(restaurant_id,reservation_id) references public.hospitality_reservations(restaurant_id,id) on delete restrict,
 foreign key(restaurant_id,room_id) references public.hospitality_rooms(restaurant_id,id) on delete restrict
);
create index if not exists hospitality_room_reservation_audit_history_idx on public.hospitality_room_reservation_audit(restaurant_id,reservation_id,created_at desc);
alter table public.hospitality_room_reservation_audit enable row level security;
revoke all on public.hospitality_room_reservation_audit from public,anon,authenticated;
grant select,insert on public.hospitality_room_reservation_audit to service_role;

create or replace function public.guard_hospitality_room_reservation_overlap()
returns trigger language plpgsql security definer set search_path=''
as $
declare v_rooms uuid[];
begin
 if tg_op='DELETE' then return old; end if;
 if new.check_out_at<=new.check_in_at then raise exception 'Invalid reservation period' using errcode='23514'; end if;
 if tg_op='UPDATE' then v_rooms:=array(select distinct x from unnest(array[old.room_id,new.room_id]) x order by x);
 else v_rooms:=array[new.room_id]; end if;
 perform pg_advisory_xact_lock(hashtextextended(x::text,0)) from unnest(v_rooms) x;
 perform 1 from public.hospitality_rooms where restaurant_id=new.restaurant_id and id=new.room_id and is_active for update;
 if not found then raise exception 'Room is not active in this restaurant' using errcode='23503'; end if;
 if new.status in ('pending','confirmed','checked_in') and exists(
  select 1 from public.hospitality_reservations r where r.restaurant_id=new.restaurant_id and r.room_id=new.room_id
   and r.id is distinct from new.id and r.status in ('pending','confirmed','checked_in')
   and tstzrange(r.check_in_at,r.check_out_at,'[)') && tstzrange(new.check_in_at,new.check_out_at,'[)')
 ) then raise exception 'room_already_reserved' using errcode='23P01'; end if;
 return new;
end; $;
revoke all on function public.guard_hospitality_room_reservation_overlap() from public,anon,authenticated;
drop trigger if exists hospitality_reservations_pr4_overlap_guard on public.hospitality_reservations;
create trigger hospitality_reservations_pr4_overlap_guard before insert or update of room_id,check_in_at,check_out_at,status
on public.hospitality_reservations for each row execute function public.guard_hospitality_room_reservation_overlap();

create or replace function public.audit_hospitality_room_reservation()
returns trigger language plpgsql security definer set search_path=''
as $
declare r public.hospitality_reservations%rowtype; b jsonb; a jsonb;
begin
 if tg_op='DELETE' then r:=old; b:=to_jsonb(old); a:=null;
 elsif tg_op='UPDATE' then r:=new; b:=to_jsonb(old); a:=to_jsonb(new);
 else r:=new; b:=null; a:=to_jsonb(new); end if;
 insert into public.hospitality_room_reservation_audit(restaurant_id,reservation_id,room_id,action,actor_id,before_state,after_state)
 values(r.restaurant_id,r.id,r.room_id,lower(tg_op),auth.uid(),
 case when b is null then null else jsonb_build_object('room_id',b->'room_id','check_in_at',b->'check_in_at','check_out_at',b->'check_out_at','status',b->'status') end,
 case when a is null then null else jsonb_build_object('room_id',a->'room_id','check_in_at',a->'check_in_at','check_out_at',a->'check_out_at','status',a->'status') end);
 if tg_op='DELETE' then return old; else return new; end if;
end; $;
revoke all on function public.audit_hospitality_room_reservation() from public,anon,authenticated;
drop trigger if exists hospitality_reservations_pr4_audit on public.hospitality_reservations;
create trigger hospitality_reservations_pr4_audit after insert or update or delete on public.hospitality_reservations
for each row execute function public.audit_hospitality_room_reservation();

-- Reusing a refund key with different financial data is a conflict, not a successful retry.
create or replace function public.record_billing_refund(p_restaurant_id uuid,p_payment_transaction_id uuid,p_amount_paise integer,p_reason text,p_idempotency_key text)
returns jsonb language plpgsql security definer set search_path=''
as $
declare u uuid:=auth.uid(); p public.payment_transactions%rowtype; e public.billing_refunds%rowtype; rid uuid; n integer;
begin
 if u is null then raise exception 'Authentication required' using errcode='28000'; end if;
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then raise exception 'Only an owner or manager may process refunds' using errcode='42501'; end if;
 if p_idempotency_key is null or char_length(p_idempotency_key) not between 8 and 160 or p_amount_paise is null or p_amount_paise<=0 then raise exception 'Invalid refund request' using errcode='22023'; end if;
 select * into e from public.billing_refunds where restaurant_id=p_restaurant_id and idempotency_key=p_idempotency_key for update;
 if found then
  if e.payment_transaction_id<>p_payment_transaction_id or e.amount_paise<>p_amount_paise or e.reason<>left(coalesce(p_reason,''),300) then raise exception 'Refund idempotency key reused with different financial details' using errcode='23505'; end if;
  return jsonb_build_object('refund_id',e.id,'idempotent',true);
 end if;
 select * into p from public.payment_transactions where id=p_payment_transaction_id and restaurant_id=p_restaurant_id for update;
 if not found or p.status not in ('paid','partially_refunded') then raise exception 'Payment is not refundable' using errcode='55000'; end if;
 if p_amount_paise>p.amount_paise-p.refunded_amount_paise then raise exception 'Refund exceeds remaining captured amount' using errcode='22023'; end if;
 insert into public.billing_refunds(restaurant_id,payment_transaction_id,amount_paise,reason,idempotency_key,processed_by)
 values(p_restaurant_id,p_payment_transaction_id,p_amount_paise,left(coalesce(p_reason,''),300),p_idempotency_key,u) returning id into rid;
 n:=p.refunded_amount_paise+p_amount_paise;
 update public.payment_transactions set refunded_amount_paise=n,status=case when n=amount_paise then 'refunded' else 'partially_refunded' end,
 refunded_at=case when n=amount_paise then now() else refunded_at end,updated_at=now()
 where id=p_payment_transaction_id and restaurant_id=p_restaurant_id;
 return jsonb_build_object('refund_id',rid,'refunded_amount_paise',n,'remaining_paise',p.amount_paise-n,'idempotent',false);
end; $;
revoke all on function public.record_billing_refund(uuid,uuid,integer,text,text) from public,anon;
grant execute on function public.record_billing_refund(uuid,uuid,integer,text,text) to authenticated;

commit;
notify pgrst,'reload schema';
