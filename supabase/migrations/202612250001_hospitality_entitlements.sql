-- Separately paid Hospitality entitlement. Existing free POS access is untouched.
begin;

create table if not exists public.hospitality_access_requests (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants(id) on delete restrict,
  requested_by uuid not null references auth.users(id) on delete restrict,
  status text not null default 'pending' check (status in ('pending','approved','rejected','cancelled')),
  customer_note text,
  created_at timestamptz not null default now(),
  reviewed_at timestamptz,
  reviewed_by uuid references auth.users(id) on delete set null,
  review_note text
);
create index if not exists hospitality_access_requests_restaurant_created_idx
  on public.hospitality_access_requests(restaurant_id, created_at desc);
create unique index if not exists hospitality_access_one_pending_request_idx
  on public.hospitality_access_requests(restaurant_id) where status='pending';

create table if not exists public.hospitality_entitlements (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null unique references public.restaurants(id) on delete restrict,
  status text not null default 'inactive' check (status in ('inactive','active','suspended','revoked','expired')),
  starts_at timestamptz,
  expires_at timestamptz,
  payment_reference text,
  payment_method text check (payment_method is null or payment_method in ('cash','upi','bank_transfer','card_terminal','other')),
  amount_paise bigint check (amount_paise is null or amount_paise > 0),
  verified_by uuid references auth.users(id) on delete set null,
  verified_at timestamptz,
  source_request_id uuid references public.hospitality_access_requests(id) on delete restrict,
  admin_note text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  check (expires_at is null or starts_at is null or expires_at > starts_at),
  check (status <> 'active' or (starts_at is not null and payment_reference is not null and amount_paise is not null and verified_by is not null and verified_at is not null))
);
create index if not exists hospitality_entitlements_status_expiry_idx
  on public.hospitality_entitlements(status, expires_at);

create table if not exists public.hospitality_entitlement_events (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants(id) on delete restrict,
  entitlement_id uuid references public.hospitality_entitlements(id) on delete restrict,
  request_id uuid references public.hospitality_access_requests(id) on delete restrict,
  actor_user_id uuid references auth.users(id) on delete set null,
  action text not null check (action in ('requested','approved','rejected','activated','renewed','suspended','revoked','expired')),
  details jsonb not null default '{}'::jsonb check (jsonb_typeof(details)='object'),
  created_at timestamptz not null default now()
);
create index if not exists hospitality_entitlement_events_restaurant_idx
  on public.hospitality_entitlement_events(restaurant_id, created_at desc);

alter table public.hospitality_access_requests enable row level security;
alter table public.hospitality_entitlements enable row level security;
alter table public.hospitality_entitlement_events enable row level security;
revoke all on public.hospitality_access_requests, public.hospitality_entitlements, public.hospitality_entitlement_events from anon, authenticated;
grant select, insert, update, delete on public.hospitality_access_requests, public.hospitality_entitlements, public.hospitality_entitlement_events to service_role;

create or replace function public.restaurant_has_hospitality_entitlement(p_restaurant_id uuid)
returns boolean
language sql stable security definer set search_path=''
as $$
  select exists (
    select 1
    from public.restaurant_memberships m
    join public.hospitality_entitlements h on h.restaurant_id=m.restaurant_id
    where m.restaurant_id=p_restaurant_id
      and m.user_id=(select auth.uid())
      and m.status='active'
      and h.status='active'
      and h.starts_at <= now()
      and (h.expires_at is null or h.expires_at > now())
  );
$$;
revoke all on function public.restaurant_has_hospitality_entitlement(uuid) from public, anon;
grant execute on function public.restaurant_has_hospitality_entitlement(uuid) to authenticated, service_role;


-- All request and entitlement transitions are atomic with their audit event.
create or replace function public.request_hospitality_access(
  p_actor_user_id uuid,
  p_restaurant_id uuid,
  p_customer_note text default null
)
returns table(request_id uuid, request_status text, request_created_at timestamptz, already_pending boolean)
language plpgsql security definer set search_path=''
as $
declare v_request public.hospitality_access_requests%rowtype; v_created boolean := false;
begin
  if auth.role()<>'service_role' then raise exception 'Trusted service required' using errcode='42501'; end if;
  if not exists(select 1 from public.restaurant_memberships m where m.restaurant_id=p_restaurant_id and m.user_id=p_actor_user_id and m.status='active' and m.role='owner') then
    raise exception 'Active restaurant owner membership required' using errcode='42501';
  end if;
  if exists(select 1 from public.hospitality_entitlements h where h.restaurant_id=p_restaurant_id and h.status='active' and h.starts_at<=now() and (h.expires_at is null or h.expires_at>now())) then
    raise exception 'Hospitality is already active' using errcode='23505';
  end if;
  insert into public.hospitality_access_requests(restaurant_id,requested_by,customer_note)
  values(p_restaurant_id,p_actor_user_id,left(nullif(trim(coalesce(p_customer_note,'')),''),1000))
  on conflict (restaurant_id) where status='pending' do nothing
  returning * into v_request;
  v_created := found;
  if not v_created then
    select * into v_request from public.hospitality_access_requests r where r.restaurant_id=p_restaurant_id and r.status='pending';
  end if;
  if v_created then
    insert into public.hospitality_entitlement_events(restaurant_id,request_id,actor_user_id,action,details)
    values(p_restaurant_id,v_request.id,p_actor_user_id,'requested',jsonb_build_object('customer_note',v_request.customer_note));
  end if;
  return query select v_request.id,v_request.status,v_request.created_at,not v_created;
end;
$;

create or replace function public.admin_set_hospitality_entitlement(
  p_actor_user_id uuid,
  p_restaurant_id uuid,
  p_action text,
  p_request_id uuid default null,
  p_payment_reference text default null,
  p_payment_method text default null,
  p_amount_paise bigint default null,
  p_duration_days integer default null,
  p_admin_note text default null
)
returns uuid
language plpgsql security definer set search_path=''
as $
declare v_entitlement_id uuid; v_status text; v_event text; v_now timestamptz:=now();
begin
  if auth.role()<>'service_role' then raise exception 'Trusted service required' using errcode='42501'; end if;
  if not exists(select 1 from public.platform_admins a where a.user_id=p_actor_user_id and a.status='active') then
    raise exception 'Active Platform Super Admin required' using errcode='42501';
  end if;
  if not exists(select 1 from public.restaurants r where r.id=p_restaurant_id) then raise exception 'Restaurant not found' using errcode='P0002'; end if;

  if p_action in ('activate','renew') then
    if length(trim(coalesce(p_payment_reference,'')))<3
      or p_payment_method not in ('cash','upi','bank_transfer','card_terminal','other')
      or coalesce(p_amount_paise,0)<=0
      or coalesce(p_duration_days,0) not between 1 and 3650 then
      raise exception 'Verified payment reference, method, amount and duration are required' using errcode='22023';
    end if;
    if p_request_id is not null and not exists(select 1 from public.hospitality_access_requests r where r.id=p_request_id and r.restaurant_id=p_restaurant_id and r.status='pending') then
      raise exception 'Pending request not found for this restaurant' using errcode='P0002';
    end if;
    insert into public.hospitality_entitlements(
      restaurant_id,status,starts_at,expires_at,payment_reference,payment_method,amount_paise,
      verified_by,verified_at,source_request_id,admin_note,updated_at
    ) values (
      p_restaurant_id,'active',v_now,v_now+make_interval(days=>p_duration_days),trim(p_payment_reference),
      p_payment_method,p_amount_paise,p_actor_user_id,v_now,p_request_id,left(nullif(trim(coalesce(p_admin_note,'')),''),1000),v_now
    )
    on conflict(restaurant_id) do update set
      status='active',starts_at=excluded.starts_at,expires_at=excluded.expires_at,
      payment_reference=excluded.payment_reference,payment_method=excluded.payment_method,
      amount_paise=excluded.amount_paise,verified_by=excluded.verified_by,verified_at=excluded.verified_at,
      source_request_id=excluded.source_request_id,admin_note=excluded.admin_note,updated_at=v_now
    returning id into v_entitlement_id;
    if p_request_id is not null then
      update public.hospitality_access_requests set status='approved',reviewed_at=v_now,reviewed_by=p_actor_user_id,
        review_note='Payment verified and Hospitality activated.' where id=p_request_id and restaurant_id=p_restaurant_id and status='pending';
    end if;
    v_event:=case when p_action='renew' then 'renewed' else 'activated' end;
  elsif p_action='reject' then
    if p_request_id is null then raise exception 'Request ID is required' using errcode='22023'; end if;
    update public.hospitality_access_requests set status='rejected',reviewed_at=v_now,reviewed_by=p_actor_user_id,
      review_note=left(nullif(trim(coalesce(p_admin_note,'')),''),1000)
    where id=p_request_id and restaurant_id=p_restaurant_id and status='pending';
    if not found then raise exception 'Pending request not found' using errcode='P0002'; end if;
    select h.id into v_entitlement_id from public.hospitality_entitlements h where h.restaurant_id=p_restaurant_id;
    v_event:='rejected';
  elsif p_action in ('suspend','revoke','expire') then
    v_status:=case p_action when 'suspend' then 'suspended' when 'revoke' then 'revoked' else 'expired' end;
    update public.hospitality_entitlements set status=v_status,admin_note=left(nullif(trim(coalesce(p_admin_note,'')),''),1000),updated_at=v_now
    where restaurant_id=p_restaurant_id returning id into v_entitlement_id;
    if v_entitlement_id is null then raise exception 'Hospitality entitlement not found' using errcode='P0002'; end if;
    v_event:=v_status;
  else
    raise exception 'Unsupported Hospitality entitlement action' using errcode='22023';
  end if;

  insert into public.hospitality_entitlement_events(restaurant_id,entitlement_id,request_id,actor_user_id,action,details)
  values(p_restaurant_id,v_entitlement_id,p_request_id,p_actor_user_id,v_event,
    jsonb_build_object('payment_reference',case when p_action in ('activate','renew') then trim(p_payment_reference) else null end,
      'amount_paise',case when p_action in ('activate','renew') then p_amount_paise else null end,
      'payment_method',case when p_action in ('activate','renew') then p_payment_method else null end,
      'duration_days',case when p_action in ('activate','renew') then p_duration_days else null end,
      'note',left(nullif(trim(coalesce(p_admin_note,'')),''),1000)));
  return v_entitlement_id;
end;
$;
revoke all on function public.request_hospitality_access(uuid,uuid,text) from public,anon,authenticated;
revoke all on function public.admin_set_hospitality_entitlement(uuid,uuid,text,uuid,text,text,bigint,integer,text) from public,anon,authenticated;
grant execute on function public.request_hospitality_access(uuid,uuid,text) to service_role;
grant execute on function public.admin_set_hospitality_entitlement(uuid,uuid,text,uuid,text,text,bigint,integer,text) to service_role;

commit;
