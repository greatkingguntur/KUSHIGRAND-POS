-- Globally unique daily kiosk tokens across all terminals for each restaurant outlet.
begin;

create table if not exists public.kiosk_order_token_sequences (
  restaurant_id uuid not null references public.restaurants(id) on delete cascade,
  outlet_id text not null check (char_length(trim(outlet_id)) between 1 and 100),
  business_day date not null,
  last_token bigint not null default 0 check (last_token >= 0),
  updated_at timestamptz not null default now(),
  primary key (restaurant_id, outlet_id, business_day)
);

create table if not exists public.kiosk_order_tokens (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null,
  outlet_id text not null,
  business_day date not null,
  order_id uuid not null,
  token_number bigint not null check (token_number > 0),
  created_at timestamptz not null default now(),
  foreign key (restaurant_id, outlet_id, business_day)
    references public.kiosk_order_token_sequences(restaurant_id, outlet_id, business_day)
    on delete cascade,
  unique (restaurant_id, outlet_id, business_day, order_id),
  unique (restaurant_id, outlet_id, business_day, token_number)
);

alter table public.kiosk_order_token_sequences enable row level security;
alter table public.kiosk_order_tokens enable row level security;
revoke all on public.kiosk_order_token_sequences from public, anon, authenticated;
revoke all on public.kiosk_order_tokens from public, anon, authenticated;

create or replace function public.allocate_kiosk_order_token(
  p_restaurant_id uuid,
  p_outlet_id text,
  p_business_day date,
  p_order_id uuid
) returns bigint
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_token bigint;
begin
  if auth.uid() is null then
    raise exception 'Authentication required' using errcode = '28000';
  end if;
  if p_restaurant_id is null or p_order_id is null
     or nullif(trim(coalesce(p_outlet_id, '')), '') is null
     or char_length(p_outlet_id) > 100 or p_business_day is null then
    raise exception 'Invalid kiosk token request' using errcode = '22023';
  end if;
  if not public.has_restaurant_role(p_restaurant_id, array['owner','manager']) then
    raise exception 'Owner or manager access required' using errcode = '42501';
  end if;

  select token_number into v_token
    from public.kiosk_order_tokens
   where restaurant_id = p_restaurant_id and outlet_id = trim(p_outlet_id)
     and business_day = p_business_day and order_id = p_order_id;
  if v_token is not null then return v_token; end if;

  insert into public.kiosk_order_token_sequences(
    restaurant_id, outlet_id, business_day, last_token
  ) values (p_restaurant_id, trim(p_outlet_id), p_business_day, 1)
  on conflict (restaurant_id, outlet_id, business_day)
  do update set last_token = public.kiosk_order_token_sequences.last_token + 1,
                updated_at = now()
  returning last_token into v_token;

  insert into public.kiosk_order_tokens(
    restaurant_id, outlet_id, business_day, order_id, token_number
  ) values (p_restaurant_id, trim(p_outlet_id), p_business_day, p_order_id, v_token);

  return v_token;
end;
$$;

revoke all on function public.allocate_kiosk_order_token(uuid,text,date,uuid) from public, anon;
grant execute on function public.allocate_kiosk_order_token(uuid,text,date,uuid) to authenticated;

commit;
notify pgrst, 'reload schema';
