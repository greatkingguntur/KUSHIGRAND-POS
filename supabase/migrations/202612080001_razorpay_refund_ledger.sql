-- Durable, concurrency-safe Razorpay refund reservations and reconciliation.
begin;

create table if not exists public.razorpay_refunds (
  id uuid primary key default gen_random_uuid(),
  payment_intent_id uuid not null references public.razorpay_payment_intents(id) on delete restrict,
  restaurant_id uuid not null references public.restaurants(id) on delete restrict,
  device_id uuid not null references public.pos_devices(id) on delete restrict,
  razorpay_payment_id text not null,
  razorpay_refund_id text unique,
  idempotency_key text not null check (idempotency_key ~ '^[A-Za-z0-9_-]{10,128}$'),
  amount_paise integer not null check (amount_paise >= 100),
  reason text not null check (char_length(trim(reason)) between 1 and 500),
  status text not null default 'creating'
    check (status in ('creating','pending','processed','failed')),
  failure_code text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique(payment_intent_id, idempotency_key)
);
create index if not exists razorpay_refunds_intent_status_idx
  on public.razorpay_refunds(payment_intent_id, status);

alter table public.razorpay_refunds enable row level security;
revoke all on public.razorpay_refunds from public, anon, authenticated;
grant select, insert, update, delete on public.razorpay_refunds to service_role;

create or replace function public.reserve_razorpay_refund(
  p_intent_id uuid,
  p_restaurant_id uuid,
  p_device_id uuid,
  p_amount_paise integer,
  p_idempotency_key text,
  p_reason text
) returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare
  v_intent public.razorpay_payment_intents%rowtype;
  v_existing public.razorpay_refunds%rowtype;
  v_reserved bigint;
  v_refund public.razorpay_refunds%rowtype;
begin
  if p_amount_paise is null or p_amount_paise < 100
     or p_idempotency_key is null
     or p_idempotency_key !~ '^[A-Za-z0-9_-]{10,128}$'
     or p_reason is null or char_length(trim(p_reason)) not between 1 and 500 then
    raise exception 'invalid_refund_request' using errcode = '22023';
  end if;

  select * into v_intent
    from public.razorpay_payment_intents
   where id = p_intent_id and restaurant_id = p_restaurant_id and device_id = p_device_id
   for update;
  if not found then
    raise exception 'payment_intent_not_found' using errcode = 'P0002';
  end if;
  if v_intent.status not in ('captured','refunded') or v_intent.razorpay_payment_id is null then
    raise exception 'payment_not_captured' using errcode = '22023';
  end if;

  select * into v_existing from public.razorpay_refunds
   where payment_intent_id = p_intent_id and idempotency_key = p_idempotency_key;
  if found then
    if v_existing.amount_paise <> p_amount_paise or v_existing.reason <> trim(p_reason) then
      raise exception 'refund_idempotency_conflict' using errcode = '23505';
    end if;
    return jsonb_build_object(
      'id', v_existing.id, 'status', v_existing.status,
      'amount_paise', v_existing.amount_paise,
      'razorpay_payment_id', v_existing.razorpay_payment_id,
      'razorpay_refund_id', v_existing.razorpay_refund_id
    );
  end if;

  select coalesce(sum(amount_paise), 0) into v_reserved
    from public.razorpay_refunds
   where payment_intent_id = p_intent_id and status in ('creating','pending','processed');
  if v_reserved + p_amount_paise > v_intent.amount_paise then
    raise exception 'refund_exceeds_remaining_balance' using errcode = '22023';
  end if;

  insert into public.razorpay_refunds(
    payment_intent_id, restaurant_id, device_id, razorpay_payment_id,
    idempotency_key, amount_paise, reason, status
  ) values (
    p_intent_id, p_restaurant_id, p_device_id, v_intent.razorpay_payment_id,
    p_idempotency_key, p_amount_paise, trim(p_reason), 'creating'
  ) returning * into v_refund;

  return jsonb_build_object(
    'id', v_refund.id, 'status', v_refund.status,
    'amount_paise', v_refund.amount_paise,
    'razorpay_payment_id', v_refund.razorpay_payment_id,
    'razorpay_refund_id', v_refund.razorpay_refund_id
  );
end;
$$;

revoke all on function public.reserve_razorpay_refund(uuid,uuid,uuid,integer,text,text) from public, anon, authenticated;
grant execute on function public.reserve_razorpay_refund(uuid,uuid,uuid,integer,text,text) to service_role;

commit;
