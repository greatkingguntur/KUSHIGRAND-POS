-- DM-PR5: Zomato POS partner onboarding evidence and production activation guard.
begin;
create table if not exists public.delivery_zomato_onboarding (
 id uuid primary key default gen_random_uuid(),
 restaurant_id uuid not null references public.restaurants(id) on delete cascade,
 connection_id uuid not null,
 partner_application_reference text,
 partner_approved_at timestamptz,
 vendor_onboarding_accepted_at timestamptz,
 nda_executed_at timestamptz,
 official_api_spec_version text,
 official_api_spec_received_at timestamptz,
 sandbox_access_confirmed_at timestamptz,
 sandbox_verified_at timestamptz,
 production_credentials_verified_at timestamptz,
 webhook_contract_verified_at timestamptz,
 feature_demo_accepted_at timestamptz,
 legal_agreement_executed_at timestamptz,
 pilot_accepted_at timestamptz,
 external_account_reference text,
 eligibility_restaurant_count integer check(eligibility_restaurant_count is null or eligibility_restaurant_count>=0),
 eligibility_monthly_order_volume integer check(eligibility_monthly_order_volume is null or eligibility_monthly_order_volume>=0),
 commercial_terms_reference text,
 commercial_terms_reviewed_at timestamptz,
 dedicated_oncall_channel_configured_at timestamptz,
 uptime_slo_reviewed_at timestamptz,
 settlement_contract_verified_at timestamptz,
 onboarding_notes text not null default '',
 updated_by uuid references auth.users(id) on delete set null,
 created_at timestamptz not null default now(),
 updated_at timestamptz not null default now(),
 unique(connection_id),
 foreign key(restaurant_id,connection_id)
  references public.delivery_partner_connections(restaurant_id,id) on delete cascade
);
create index if not exists delivery_zomato_onboarding_tenant_idx
 on public.delivery_zomato_onboarding(restaurant_id,updated_at desc);
alter table public.delivery_zomato_onboarding enable row level security;
revoke all on public.delivery_zomato_onboarding from anon,authenticated;
grant select,insert,update on public.delivery_zomato_onboarding to authenticated;
create policy delivery_zomato_onboarding_admin_read on public.delivery_zomato_onboarding
 for select to authenticated using(public.has_restaurant_role(restaurant_id,array['owner','manager']));
create policy delivery_zomato_onboarding_admin_write on public.delivery_zomato_onboarding
 for all to authenticated using(public.has_restaurant_role(restaurant_id,array['owner','manager']))
 with check(public.has_restaurant_role(restaurant_id,array['owner','manager']));

create or replace function public.guard_zomato_live_enablement()
returns trigger language plpgsql security definer set search_path='' as $$
declare v_ready boolean;
begin
 if new.provider_key='zomato' and new.live_enabled and
   (tg_op='INSERT' or old.live_enabled is distinct from new.live_enabled) then
  select exists(select 1 from public.delivery_zomato_onboarding o
   where o.connection_id=new.id and o.restaurant_id=new.restaurant_id
    and o.partner_approved_at is not null
    and o.vendor_onboarding_accepted_at is not null and o.nda_executed_at is not null
    and nullif(trim(coalesce(o.official_api_spec_version,'')),'') is not null
    and o.official_api_spec_received_at is not null
    and o.sandbox_access_confirmed_at is not null and o.sandbox_verified_at is not null
    and o.production_credentials_verified_at is not null and o.webhook_contract_verified_at is not null
    and o.feature_demo_accepted_at is not null and o.legal_agreement_executed_at is not null
    and o.pilot_accepted_at is not null
    and nullif(trim(coalesce(o.external_account_reference,'')),'') is not null)
   and new.credentials_configured and new.external_account_reference is not null into v_ready;
  if not coalesce(v_ready,false) then
   raise exception 'zomato_partner_onboarding_incomplete' using errcode='55000';
  end if;
 end if;
 return new;
end $$;
drop trigger if exists delivery_zomato_live_enablement_guard on public.delivery_partner_connections;
create trigger delivery_zomato_live_enablement_guard
 before insert or update of live_enabled,provider_key on public.delivery_partner_connections
 for each row execute function public.guard_zomato_live_enablement();
comment on table public.delivery_zomato_onboarding is
 'Zomato POS vendor onboarding evidence. Production activation requires partner approval, vendor form, NDA, official spec, sandbox, credentials, webhook verification, demo, legal agreement and pilot acceptance.';
commit;
notify pgrst,'reload schema';
