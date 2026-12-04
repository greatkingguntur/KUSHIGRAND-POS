-- Razorpay payment intent and webhook ledger.
begin;

create table if not exists public.razorpay_payment_intents (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants(id) on delete restrict,
  device_id uuid not null references public.pos_devices(id) on delete restrict,
  local_order_id text not null check (char_length(trim(local_order_id)) between 1 and 128),
  local_bill_id text check (local_bill_id is null or char_length(trim(local_bill_id)) between 1 and 128),
  idempotency_key text not null check (char_length(trim(idempotency_key)) between 16 and 128),
  razorpay_order_id text unique,
  razorpay_payment_id text unique,
  amount_paise integer not null check (amount_paise > 0),
  currency text not null default 'INR' check (currency = 'INR'),
  status text not null default 'creating'
    check (status in ('creating','created','authorized','captured','failed','refunded','rejected')),
  failure_code text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique(restaurant_id, device_id, idempotency_key)
);
create index if not exists razorpay_payment_intents_order_idx
  on public.razorpay_payment_intents(restaurant_id, local_order_id, created_at desc);

create table if not exists public.razorpay_webhook_events (
  event_id text primary key check (char_length(event_id) between 1 and 128),
  event_type text not null,
  payload jsonb not null,
  received_at timestamptz not null default now(),
  processed_at timestamptz,
  processing_error text
);
alter table public.razorpay_payment_intents enable row level security;
alter table public.razorpay_webhook_events enable row level security;
revoke all on public.razorpay_payment_intents, public.razorpay_webhook_events
  from public, anon, authenticated;
grant select, insert, update, delete on public.razorpay_payment_intents,
  public.razorpay_webhook_events to service_role;

commit;
