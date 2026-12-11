-- PR3: salary basis, effective-dated salary revisions and department salary defaults.
begin;

alter table public.payroll_employee_salary_profiles
  add column if not exists salary_basis text not null default 'monthly'
    check (salary_basis in ('monthly','daily','hourly'));

create table if not exists public.payroll_salary_revisions (
 id uuid primary key default gen_random_uuid(),
 restaurant_id uuid not null,
 employee_salary_profile_id uuid not null,
 salary_structure_id uuid,
 salary_basis text not null check(salary_basis in ('monthly','daily','hourly')),
 pay_frequency text not null check(pay_frequency in ('weekly','biweekly','semimonthly','monthly','quarterly','annual')),
 basic_salary numeric(14,2) not null check(basic_salary>=0),
 gross_salary numeric(14,2) not null check(gross_salary>=0),
 currency_code text not null check(currency_code ~ '^[A-Z]{3}$'),
 effective_from date not null,
 effective_to date,
 component_snapshot jsonb not null default '[]'::jsonb check(jsonb_typeof(component_snapshot)='array'),
 change_reason text not null default '',
 created_by uuid references auth.users(id) on delete set null,
 created_at timestamptz not null default now(),
 foreign key(restaurant_id,employee_salary_profile_id)
  references public.payroll_employee_salary_profiles(restaurant_id,id) on delete cascade,
 foreign key(restaurant_id,salary_structure_id)
  references public.payroll_salary_structures(restaurant_id,id) on delete restrict,
 check(effective_to is null or effective_to>=effective_from),
 unique(restaurant_id,employee_salary_profile_id,effective_from)
);
create index if not exists payroll_salary_revisions_employee_dates
 on public.payroll_salary_revisions(restaurant_id,employee_salary_profile_id,effective_from desc);

create table if not exists public.payroll_department_salary_configs (
 id uuid primary key default gen_random_uuid(),
 restaurant_id uuid not null references public.restaurants(id) on delete restrict,
 department text not null check(char_length(trim(department)) between 1 and 120),
 salary_structure_id uuid not null,
 salary_basis text not null default 'monthly' check(salary_basis in ('monthly','daily','hourly')),
 default_basic_salary numeric(14,2) not null default 0 check(default_basic_salary>=0),
 currency_code text not null default 'INR' check(currency_code ~ '^[A-Z]{3}$'),
 is_active boolean not null default true,
 effective_from date not null default current_date,
 effective_to date,
 created_by uuid not null default auth.uid() references auth.users(id) on delete restrict,
 created_at timestamptz not null default now(),
 updated_at timestamptz not null default now(),
 foreign key(restaurant_id,salary_structure_id)
  references public.payroll_salary_structures(restaurant_id,id) on delete restrict,
 check(effective_to is null or effective_to>=effective_from),
 unique(restaurant_id,department,effective_from),
 -- Required target key for tenant-scoped composite foreign keys.
 unique(restaurant_id,id)
);
create index if not exists payroll_department_salary_configs_lookup
 on public.payroll_department_salary_configs(restaurant_id,department,effective_from desc)
 where is_active;

create table if not exists public.payroll_department_salary_components (
 id uuid primary key default gen_random_uuid(),
 restaurant_id uuid not null,
 department_config_id uuid not null,
 salary_component_id uuid not null,
 calculation_type text not null default 'fixed' check(calculation_type in ('fixed','percentage')),
 amount numeric(14,2) not null default 0 check(amount>=0),
 percentage numeric(8,4) check(percentage is null or percentage between 0 and 100),
 created_by uuid not null default auth.uid() references auth.users(id) on delete restrict,
 created_at timestamptz not null default now(),
 foreign key(restaurant_id,department_config_id)
  references public.payroll_department_salary_configs(restaurant_id,id) on delete cascade,
 foreign key(restaurant_id,salary_component_id)
  references public.payroll_salary_components(restaurant_id,id) on delete restrict,
 check((calculation_type='fixed' and percentage is null) or
       (calculation_type='percentage' and percentage is not null)),
 unique(restaurant_id,department_config_id,salary_component_id)
);

create or replace function public.capture_payroll_salary_revision()
returns trigger language plpgsql security definer set search_path=''
as $salary_revision$
declare v_components jsonb;
begin
 if tg_op='UPDATE' and
   (old.salary_basis is not distinct from new.salary_basis
    and old.basic_salary is not distinct from new.basic_salary
    and old.gross_salary is not distinct from new.gross_salary
    and old.pay_frequency is not distinct from new.pay_frequency
    and old.salary_structure_id is not distinct from new.salary_structure_id
    and old.effective_from is not distinct from new.effective_from
    and old.currency_code is not distinct from new.currency_code) then
   return new;
 end if;
 select coalesce(jsonb_agg(jsonb_build_object(
   'component_id',c.salary_component_id,'amount',c.amount,
   'calculation_type',c.calculation_type,'percentage',c.percentage
 ) order by c.created_at),'[]'::jsonb)
 into v_components
 from public.payroll_employee_salary_components c
 where c.restaurant_id=new.restaurant_id
   and c.employee_salary_profile_id=new.id
   and c.effective_from<=new.effective_from
   and (c.effective_to is null or c.effective_to>=new.effective_from);

 if tg_op='UPDATE' then
   update public.payroll_salary_revisions
    set effective_to=(new.effective_from-1)
    where restaurant_id=new.restaurant_id
      and employee_salary_profile_id=new.id
      and effective_to is null and effective_from<new.effective_from;
 end if;

 insert into public.payroll_salary_revisions(
  restaurant_id,employee_salary_profile_id,salary_structure_id,salary_basis,
  pay_frequency,basic_salary,gross_salary,currency_code,effective_from,
  component_snapshot,change_reason,created_by
 ) values (
  new.restaurant_id,new.id,new.salary_structure_id,new.salary_basis,
  new.pay_frequency,new.basic_salary,new.gross_salary,new.currency_code,
  new.effective_from,v_components,
  case when tg_op='INSERT' then 'Initial salary setup' else 'Salary revision' end,
  coalesce(new.updated_by,new.created_by,auth.uid())
 )
 on conflict(restaurant_id,employee_salary_profile_id,effective_from)
 do update set salary_structure_id=excluded.salary_structure_id,
  salary_basis=excluded.salary_basis,pay_frequency=excluded.pay_frequency,
  basic_salary=excluded.basic_salary,gross_salary=excluded.gross_salary,
  currency_code=excluded.currency_code,component_snapshot=excluded.component_snapshot,
  change_reason=excluded.change_reason;
 return new;
end;
$salary_revision$;

drop trigger if exists payroll_salary_revision_capture on public.payroll_employee_salary_profiles;
create trigger payroll_salary_revision_capture
 after insert or update of salary_structure_id,salary_basis,pay_frequency,basic_salary,gross_salary,currency_code,effective_from
 on public.payroll_employee_salary_profiles
 for each row execute function public.capture_payroll_salary_revision();

alter table public.payroll_salary_revisions enable row level security;
alter table public.payroll_department_salary_configs enable row level security;
alter table public.payroll_department_salary_components enable row level security;

create policy payroll_salary_revisions_read on public.payroll_salary_revisions
 for select to authenticated using(public.can_manage_payroll(restaurant_id));
create policy payroll_salary_revisions_insert on public.payroll_salary_revisions
 for insert to authenticated with check(public.can_manage_payroll(restaurant_id));
create policy payroll_salary_revisions_update on public.payroll_salary_revisions
 for update to authenticated using(public.can_manage_payroll(restaurant_id))
 with check(public.can_manage_payroll(restaurant_id));
create policy payroll_department_salary_configs_read on public.payroll_department_salary_configs
 for select to authenticated using(public.can_manage_payroll(restaurant_id));
create policy payroll_department_salary_configs_manage on public.payroll_department_salary_configs
 for all to authenticated using(public.can_manage_payroll(restaurant_id))
 with check(public.can_manage_payroll(restaurant_id) and created_by=(select auth.uid()));
create policy payroll_department_salary_components_read on public.payroll_department_salary_components
 for select to authenticated using(public.can_manage_payroll(restaurant_id));
create policy payroll_department_salary_components_manage on public.payroll_department_salary_components
 for all to authenticated using(public.can_manage_payroll(restaurant_id))
 with check(public.can_manage_payroll(restaurant_id) and created_by=(select auth.uid()));

revoke all on public.payroll_salary_revisions,public.payroll_department_salary_configs,
 public.payroll_department_salary_components from anon;
grant select,insert,update on public.payroll_salary_revisions to authenticated;
grant select,insert,update,delete on public.payroll_department_salary_configs,
 public.payroll_department_salary_components to authenticated;
grant all on public.payroll_salary_revisions,public.payroll_department_salary_configs,
 public.payroll_department_salary_components to service_role;
revoke all on function public.capture_payroll_salary_revision() from public,anon,authenticated;

drop trigger if exists payroll_department_salary_configs_audit on public.payroll_department_salary_configs;
create trigger payroll_department_salary_configs_audit before insert or update or delete
 on public.payroll_department_salary_configs for each row execute function public.audit_payroll_change();

commit;
