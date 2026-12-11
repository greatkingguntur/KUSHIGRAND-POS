-- PR1: Payroll foundation, tenant-scoped salary setup, permissions and audit.
begin;
create table if not exists public.payroll_salary_structures (
 id uuid primary key default gen_random_uuid(), restaurant_id uuid not null references public.restaurants(id) on delete restrict,
 name text not null check (char_length(trim(name)) between 2 and 120), description text,
 pay_frequency text not null default 'monthly' check (pay_frequency in ('weekly','biweekly','semimonthly','monthly','quarterly','annual')),
 currency_code text not null default 'INR' check (currency_code ~ '^[A-Z]{3}$'), is_active boolean not null default true,
 created_by uuid not null default auth.uid() references auth.users(id) on delete restrict,
 created_at timestamptz not null default now(), updated_at timestamptz not null default now(),
 unique (restaurant_id,id), unique (restaurant_id,name)
);
create table if not exists public.payroll_salary_components (
 id uuid primary key default gen_random_uuid(), restaurant_id uuid not null references public.restaurants(id) on delete restrict,
 name text not null check (char_length(trim(name)) between 1 and 100),
 component_type text not null check (component_type in ('earning','allowance','deduction','employer_contribution')),
 calculation_type text not null default 'fixed' check (calculation_type in ('fixed','percentage')),
 default_amount numeric(14,2) not null default 0 check (default_amount >= 0),
 percentage_of text check (percentage_of in ('basic','gross','ctc')),
 is_taxable boolean not null default true, is_statutory boolean not null default false, is_active boolean not null default true,
 display_order integer not null default 0, created_by uuid not null default auth.uid() references auth.users(id) on delete restrict,
 created_at timestamptz not null default now(), updated_at timestamptz not null default now(),
 unique (restaurant_id,id), unique (restaurant_id,name),
 check (calculation_type <> 'percentage' or percentage_of is not null)
);
create table if not exists public.payroll_employee_salary_profiles (
 id uuid primary key default gen_random_uuid(), restaurant_id uuid not null references public.restaurants(id) on delete restrict,
 employee_code text not null check (char_length(trim(employee_code)) between 1 and 40),
 employee_name text not null check (char_length(trim(employee_name)) between 1 and 160),
 email text, phone text, auth_user_id uuid references auth.users(id) on delete set null,
 department text, designation text, date_of_joining date,
 employment_status text not null default 'active' check (employment_status in ('active','on_leave','suspended','terminated')),
 salary_structure_id uuid, pay_frequency text not null default 'monthly'
 check (pay_frequency in ('weekly','biweekly','semimonthly','monthly','quarterly','annual')),
 basic_salary numeric(14,2) not null default 0 check (basic_salary >= 0),
 gross_salary numeric(14,2) not null default 0 check (gross_salary >= 0),
 currency_code text not null default 'INR' check (currency_code ~ '^[A-Z]{3}$'),
 effective_from date not null default current_date, effective_to date, notes text,
 created_by uuid not null default auth.uid() references auth.users(id) on delete restrict,
 updated_by uuid references auth.users(id) on delete set null,
 created_at timestamptz not null default now(), updated_at timestamptz not null default now(),
 unique (restaurant_id,id), unique (restaurant_id,employee_code),
 foreign key (restaurant_id,salary_structure_id) references public.payroll_salary_structures(restaurant_id,id) on delete restrict,
 check (effective_to is null or effective_to >= effective_from)
);
create index if not exists payroll_salary_profiles_restaurant_status_idx
 on public.payroll_employee_salary_profiles(restaurant_id,employment_status,employee_name);
create index if not exists payroll_salary_profiles_auth_user_idx
 on public.payroll_employee_salary_profiles(restaurant_id,auth_user_id) where auth_user_id is not null;
create table if not exists public.payroll_employee_salary_components (
 id uuid primary key default gen_random_uuid(), restaurant_id uuid not null,
 employee_salary_profile_id uuid not null, salary_component_id uuid not null,
 amount numeric(14,2) not null default 0 check (amount >= 0),
 calculation_type text not null default 'fixed' check (calculation_type in ('fixed','percentage')),
 percentage numeric(8,4) check (percentage is null or percentage between 0 and 100),
 effective_from date not null default current_date, effective_to date,
 created_by uuid not null default auth.uid() references auth.users(id) on delete restrict,
 created_at timestamptz not null default now(), updated_at timestamptz not null default now(),
 foreign key (restaurant_id,employee_salary_profile_id)
 references public.payroll_employee_salary_profiles(restaurant_id,id) on delete cascade,
 foreign key (restaurant_id,salary_component_id)
 references public.payroll_salary_components(restaurant_id,id) on delete restrict,
 check (effective_to is null or effective_to >= effective_from),
 check ((calculation_type='fixed' and percentage is null) or (calculation_type='percentage' and percentage is not null))
);
create unique index if not exists payroll_employee_component_effective_unique
 on public.payroll_employee_salary_components(restaurant_id,employee_salary_profile_id,salary_component_id,effective_from);
create index if not exists payroll_employee_components_employee_idx
 on public.payroll_employee_salary_components(restaurant_id,employee_salary_profile_id);
create table if not exists public.payroll_audit_history (
 id uuid primary key default gen_random_uuid(), restaurant_id uuid not null references public.restaurants(id) on delete restrict,
 actor_user_id uuid references auth.users(id) on delete set null,
 action text not null check (char_length(trim(action)) between 1 and 80),
 entity_type text not null, entity_id uuid not null, old_values jsonb, new_values jsonb,
 created_at timestamptz not null default now()
);
create index if not exists payroll_audit_restaurant_created_idx
 on public.payroll_audit_history(restaurant_id,created_at desc);
create or replace function public.can_manage_payroll(p_restaurant_id uuid)
returns boolean language sql stable security definer set search_path=''
as $$
 select exists (
  select 1 from public.restaurant_memberships m join public.restaurants r on r.id=m.restaurant_id
  where m.restaurant_id=p_restaurant_id and m.user_id=(select auth.uid())
   and m.status='active' and r.status='active'
   and (lower(m.role) in ('owner','manager')
    or coalesce((m.permissions #>> '{payroll,manage}')::boolean,false)
    or coalesce((m.permissions #>> '{payroll,admin}')::boolean,false))
 );
$$;
create or replace function public.audit_payroll_change()
returns trigger language plpgsql security definer set search_path=''
as $$
declare v_restaurant_id uuid; v_entity_id uuid;
begin
 if tg_op='DELETE' then
  v_restaurant_id:=old.restaurant_id; v_entity_id:=old.id;
  insert into public.payroll_audit_history(restaurant_id,actor_user_id,action,entity_type,entity_id,old_values)
  values(v_restaurant_id,auth.uid(),'delete',tg_table_name,v_entity_id,to_jsonb(old)); return old;
 elsif tg_op='UPDATE' then
  v_restaurant_id:=new.restaurant_id; v_entity_id:=new.id; new.updated_at:=now();
  if tg_table_name='payroll_employee_salary_profiles' then new.updated_by:=auth.uid(); end if;
  insert into public.payroll_audit_history(restaurant_id,actor_user_id,action,entity_type,entity_id,old_values,new_values)
  values(v_restaurant_id,auth.uid(),'update',tg_table_name,v_entity_id,to_jsonb(old),to_jsonb(new)); return new;
 else
  v_restaurant_id:=new.restaurant_id; v_entity_id:=new.id;
  insert into public.payroll_audit_history(restaurant_id,actor_user_id,action,entity_type,entity_id,new_values)
  values(v_restaurant_id,auth.uid(),'insert',tg_table_name,v_entity_id,to_jsonb(new)); return new;
 end if;
end;
$$;
revoke all on function public.can_manage_payroll(uuid) from public,anon;
grant execute on function public.can_manage_payroll(uuid) to authenticated,service_role;
revoke all on function public.audit_payroll_change() from public,anon,authenticated;
alter table public.payroll_salary_structures enable row level security;
alter table public.payroll_salary_components enable row level security;
alter table public.payroll_employee_salary_profiles enable row level security;
alter table public.payroll_employee_salary_components enable row level security;
alter table public.payroll_audit_history enable row level security;
create policy payroll_salary_structures_read on public.payroll_salary_structures for select to authenticated using(public.can_manage_payroll(restaurant_id));
create policy payroll_salary_structures_insert on public.payroll_salary_structures for insert to authenticated with check(public.can_manage_payroll(restaurant_id) and created_by=(select auth.uid()));
create policy payroll_salary_structures_update on public.payroll_salary_structures for update to authenticated using(public.can_manage_payroll(restaurant_id)) with check(public.can_manage_payroll(restaurant_id));
create policy payroll_salary_structures_delete on public.payroll_salary_structures for delete to authenticated using(public.can_manage_payroll(restaurant_id));
create policy payroll_salary_components_read on public.payroll_salary_components for select to authenticated using(public.can_manage_payroll(restaurant_id));
create policy payroll_salary_components_insert on public.payroll_salary_components for insert to authenticated with check(public.can_manage_payroll(restaurant_id) and created_by=(select auth.uid()));
create policy payroll_salary_components_update on public.payroll_salary_components for update to authenticated using(public.can_manage_payroll(restaurant_id)) with check(public.can_manage_payroll(restaurant_id));
create policy payroll_salary_components_delete on public.payroll_salary_components for delete to authenticated using(public.can_manage_payroll(restaurant_id));
create policy payroll_salary_profiles_read on public.payroll_employee_salary_profiles for select to authenticated using(public.can_manage_payroll(restaurant_id));
create policy payroll_salary_profiles_insert on public.payroll_employee_salary_profiles for insert to authenticated with check(public.can_manage_payroll(restaurant_id) and created_by=(select auth.uid()));
create policy payroll_salary_profiles_update on public.payroll_employee_salary_profiles for update to authenticated using(public.can_manage_payroll(restaurant_id)) with check(public.can_manage_payroll(restaurant_id));
create policy payroll_salary_profiles_delete on public.payroll_employee_salary_profiles for delete to authenticated using(public.can_manage_payroll(restaurant_id));
create policy payroll_employee_components_read on public.payroll_employee_salary_components for select to authenticated using(public.can_manage_payroll(restaurant_id));
create policy payroll_employee_components_insert on public.payroll_employee_salary_components for insert to authenticated with check(public.can_manage_payroll(restaurant_id) and created_by=(select auth.uid()));
create policy payroll_employee_components_update on public.payroll_employee_salary_components for update to authenticated using(public.can_manage_payroll(restaurant_id)) with check(public.can_manage_payroll(restaurant_id));
create policy payroll_employee_components_delete on public.payroll_employee_salary_components for delete to authenticated using(public.can_manage_payroll(restaurant_id));
create policy payroll_audit_read on public.payroll_audit_history for select to authenticated using(public.can_manage_payroll(restaurant_id));
revoke all on public.payroll_salary_structures,public.payroll_salary_components,public.payroll_employee_salary_profiles,
 public.payroll_employee_salary_components,public.payroll_audit_history from anon;
grant select,insert,update,delete on public.payroll_salary_structures,public.payroll_salary_components,
 public.payroll_employee_salary_profiles,public.payroll_employee_salary_components to authenticated;
grant select on public.payroll_audit_history to authenticated;
grant all on public.payroll_salary_structures,public.payroll_salary_components,public.payroll_employee_salary_profiles,
 public.payroll_employee_salary_components,public.payroll_audit_history to service_role;
drop trigger if exists payroll_salary_structures_audit on public.payroll_salary_structures;
create trigger payroll_salary_structures_audit before insert or update or delete on public.payroll_salary_structures for each row execute function public.audit_payroll_change();
drop trigger if exists payroll_salary_components_audit on public.payroll_salary_components;
create trigger payroll_salary_components_audit before insert or update or delete on public.payroll_salary_components for each row execute function public.audit_payroll_change();
drop trigger if exists payroll_salary_profiles_audit on public.payroll_employee_salary_profiles;
create trigger payroll_salary_profiles_audit before insert or update or delete on public.payroll_employee_salary_profiles for each row execute function public.audit_payroll_change();
drop trigger if exists payroll_employee_components_audit on public.payroll_employee_salary_components;
create trigger payroll_employee_components_audit before insert or update or delete on public.payroll_employee_salary_components for each row execute function public.audit_payroll_change();
commit;
