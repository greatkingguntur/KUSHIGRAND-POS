-- DM-PR4: Swiggy partner readiness gates and richer menu availability mapping.
begin;
alter table public.delivery_marketplace_item_mappings
 add column if not exists provider_item_available boolean not null default true,
 add column if not exists availability_synced_at timestamptz,
 add column if not exists provider_modifier_map jsonb not null default '{}'::jsonb
  check(jsonb_typeof(provider_modifier_map)='object');
create table if not exists public.delivery_swiggy_onboarding (
 id uuid primary key default gen_random_uuid(),
 restaurant_id uuid not null references public.restaurants(id) on delete cascade,
 connection_id uuid not null,
 partner_application_reference text, partner_approved_at timestamptz,
 official_api_spec_version text, official_api_spec_received_at timestamptz,
 sandbox_access_confirmed_at timestamptz, sandbox_verified_at timestamptz,
 production_credentials_verified_at timestamptz, webhook_contract_verified_at timestamptz,
 settlement_contract_verified_at timestamptz, onboarding_notes text not null default '',
 updated_by uuid references auth.users(id) on delete set null,
 created_at timestamptz not null default now(), updated_at timestamptz not null default now(),
 unique(connection_id),
 foreign key(restaurant_id,connection_id)
  references public.delivery_partner_connections(restaurant_id,id) on delete cascade
);
create index if not exists delivery_swiggy_onboarding_tenant_idx
 on public.delivery_swiggy_onboarding(restaurant_id,updated_at desc);
alter table public.delivery_swiggy_onboarding enable row level security;
revoke all on public.delivery_swiggy_onboarding from anon,authenticated;
grant select,insert,update on public.delivery_swiggy_onboarding to authenticated;
create policy delivery_swiggy_onboarding_admin_read on public.delivery_swiggy_onboarding
 for select to authenticated using(public.has_restaurant_role(restaurant_id,array['owner','manager']));
create policy delivery_swiggy_onboarding_admin_write on public.delivery_swiggy_onboarding
 for all to authenticated using(public.has_restaurant_role(restaurant_id,array['owner','manager']))
 with check(public.has_restaurant_role(restaurant_id,array['owner','manager']));
create or replace function public.guard_swiggy_live_enablement()
returns trigger language plpgsql security definer set search_path='' as $$
declare v_ready boolean;
begin
 if new.provider_key='swiggy' and new.live_enabled and
   (tg_op='INSERT' or old.live_enabled is distinct from new.live_enabled) then
  select exists(select 1 from public.delivery_swiggy_onboarding o
   where o.connection_id=new.id and o.restaurant_id=new.restaurant_id
    and o.partner_approved_at is not null
    and nullif(trim(coalesce(o.official_api_spec_version,'')),'') is not null
    and o.official_api_spec_received_at is not null
    and o.sandbox_access_confirmed_at is not null and o.sandbox_verified_at is not null
    and o.production_credentials_verified_at is not null and o.webhook_contract_verified_at is not null)
   and new.credentials_configured and new.external_account_reference is not null into v_ready;
  if not coalesce(v_ready,false) then
   raise exception 'swiggy_partner_onboarding_incomplete' using errcode='55000';
  end if;
 end if;
 return new;
end $$;
drop trigger if exists delivery_swiggy_live_enablement_guard on public.delivery_partner_connections;
create trigger delivery_swiggy_live_enablement_guard
 before insert or update of live_enabled,provider_key on public.delivery_partner_connections
 for each row execute function public.guard_swiggy_live_enablement();
comment on table public.delivery_swiggy_onboarding is
 'Swiggy partner onboarding evidence; live activation requires partner approval, official spec, sandbox, production credentials and webhook verification.';
commit;
notify pgrst,'reload schema';
