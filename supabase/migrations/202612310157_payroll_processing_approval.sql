-- PR5: payroll processing workflow, approvals, locking, reopening and immutable history.
begin;

create table if not exists public.payroll_processing_workflows (
 id uuid primary key default gen_random_uuid(),
 restaurant_id uuid not null,
 payroll_run_id uuid not null,
 workflow_status text not null default 'draft'
  check(workflow_status in ('draft','submitted','approved','locked','reopened','rejected')),
 submitted_by uuid references auth.users(id) on delete set null,
 submitted_at timestamptz,
 reviewed_by uuid references auth.users(id) on delete set null,
 reviewed_at timestamptz,
 locked_by uuid references auth.users(id) on delete set null,
 locked_at timestamptz,
 reopened_by uuid references auth.users(id) on delete set null,
 reopened_at timestamptz,
 review_note text not null default '',
 reopen_reason text not null default '',
 created_at timestamptz not null default now(),
 updated_at timestamptz not null default now(),
 foreign key(restaurant_id,payroll_run_id)
  references public.payroll_calculation_runs(restaurant_id,id) on delete restrict,
 unique(restaurant_id,payroll_run_id), unique(restaurant_id,id),
 check((workflow_status not in ('submitted','approved','locked') or submitted_at is not null)),
 check((workflow_status not in ('approved','locked') or reviewed_at is not null)),
 check((workflow_status<>'locked' or locked_at is not null)),
 check((workflow_status<>'reopened' or (reopened_at is not null and length(trim(reopen_reason))>0)))
);
create index if not exists payroll_processing_workflows_status_period
 on public.payroll_processing_workflows(restaurant_id,workflow_status,created_at desc);

create table if not exists public.payroll_processing_history (
 id bigint generated always as identity primary key,
 restaurant_id uuid not null,
 payroll_run_id uuid not null,
 workflow_id uuid not null,
 action text not null check(action in ('generated','submitted','approved','rejected','locked','reopened','bulk_generated')),
 actor_id uuid references auth.users(id) on delete set null,
 details jsonb not null default '{}'::jsonb,
 created_at timestamptz not null default now(),
 foreign key(restaurant_id,payroll_run_id)
  references public.payroll_calculation_runs(restaurant_id,id) on delete restrict,
 foreign key(restaurant_id,workflow_id)
  references public.payroll_processing_workflows(restaurant_id,id) on delete restrict
);
create index if not exists payroll_processing_history_run_time
 on public.payroll_processing_history(restaurant_id,payroll_run_id,created_at desc);

-- Employee-wise salary breakdown is exposed through the existing calculation lines
-- joined to the employee profile; this view never permits writes.
create or replace view public.payroll_employee_salary_breakdown
with (security_invoker=true) as
 select i.restaurant_id,i.payroll_run_id,i.employee_salary_profile_id,
  p.employee_name,p.employee_code,i.salary_basis,i.currency_code,
  i.period_days,i.present_days,i.unpaid_days,i.paid_leave_days,
  i.worked_minutes,i.overtime_minutes,i.basic_earned,i.component_earnings,
  i.overtime_earnings,i.adjustment_earnings,i.gross_pay,i.absence_deductions,
  i.component_deductions,i.adjustment_deductions,i.total_deductions,i.net_pay,
  r.period_start,r.period_end,r.status as calculation_status,
  coalesce(w.workflow_status,'draft') as workflow_status
 from public.payroll_calculation_items i
 join public.payroll_employee_salary_profiles p
  on p.restaurant_id=i.restaurant_id and p.id=i.employee_salary_profile_id
 join public.payroll_calculation_runs r
  on r.restaurant_id=i.restaurant_id and r.id=i.payroll_run_id
 left join public.payroll_processing_workflows w
  on w.restaurant_id=i.restaurant_id and w.payroll_run_id=i.payroll_run_id;

create or replace function public.payroll_record_workflow_event(
 p_restaurant_id uuid,p_run_id uuid,p_workflow_id uuid,p_action text,p_details jsonb default '{}'::jsonb
) returns void language sql security definer set search_path='' as $$
 insert into public.payroll_processing_history(restaurant_id,payroll_run_id,workflow_id,action,actor_id,details)
 values(p_restaurant_id,p_run_id,p_workflow_id,p_action,auth.uid(),coalesce(p_details,'{}'::jsonb));
$$;

create or replace function public.submit_payroll_for_approval(p_run_id uuid)
returns boolean language plpgsql security definer set search_path='' as $$
declare v public.payroll_calculation_runs%rowtype; w public.payroll_processing_workflows%rowtype;
begin
 select * into v from public.payroll_calculation_runs where id=p_run_id for update;
 if not found or not public.can_manage_payroll(v.restaurant_id) then raise exception 'Payroll manager access required' using errcode='42501'; end if;
 if v.status<>'validated' then raise exception 'Validate payroll before submitting for approval'; end if;
 insert into public.payroll_processing_workflows(restaurant_id,payroll_run_id)
 values(v.restaurant_id,v.id) on conflict(restaurant_id,payroll_run_id) do nothing;
 select * into w from public.payroll_processing_workflows where restaurant_id=v.restaurant_id and payroll_run_id=v.id for update;
 if w.workflow_status not in ('draft','reopened','rejected') then raise exception 'Payroll is not in a submittable state'; end if;
 update public.payroll_processing_workflows set workflow_status='submitted',submitted_by=auth.uid(),submitted_at=now(),
  reviewed_by=null,reviewed_at=null,review_note='',updated_at=now() where id=w.id;
 perform public.payroll_record_workflow_event(v.restaurant_id,v.id,w.id,'submitted','{}'::jsonb);
 return true;
end $$;

create or replace function public.review_payroll_run(p_run_id uuid,p_approve boolean,p_note text default '')
returns boolean language plpgsql security definer set search_path='' as $$
declare v public.payroll_calculation_runs%rowtype; w public.payroll_processing_workflows%rowtype;
begin
 select * into v from public.payroll_calculation_runs where id=p_run_id for update;
 if not found or not public.can_manage_payroll(v.restaurant_id) then raise exception 'Payroll reviewer access required' using errcode='42501'; end if;
 select * into w from public.payroll_processing_workflows where restaurant_id=v.restaurant_id and payroll_run_id=v.id for update;
 if not found or w.workflow_status<>'submitted' then raise exception 'Only submitted payroll can be reviewed'; end if;
 update public.payroll_processing_workflows set workflow_status=case when p_approve then 'approved' else 'rejected' end,
  reviewed_by=auth.uid(),reviewed_at=now(),review_note=coalesce(p_note,''),updated_at=now() where id=w.id;
 perform public.payroll_record_workflow_event(v.restaurant_id,v.id,w.id,
  case when p_approve then 'approved' else 'rejected' end,jsonb_build_object('note',coalesce(p_note,'')));
 return true;
end $$;

create or replace function public.lock_payroll_run(p_run_id uuid)
returns boolean language plpgsql security definer set search_path='' as $$
declare v public.payroll_calculation_runs%rowtype; w public.payroll_processing_workflows%rowtype;
begin
 select * into v from public.payroll_calculation_runs where id=p_run_id for update;
 if not found or not public.can_manage_payroll(v.restaurant_id) then raise exception 'Payroll manager access required' using errcode='42501'; end if;
 select * into w from public.payroll_processing_workflows where restaurant_id=v.restaurant_id and payroll_run_id=v.id for update;
 if not found or w.workflow_status<>'approved' then raise exception 'Only approved payroll can be locked'; end if;
 update public.payroll_processing_workflows set workflow_status='locked',locked_by=auth.uid(),locked_at=now(),updated_at=now() where id=w.id;
 perform public.payroll_record_workflow_event(v.restaurant_id,v.id,w.id,'locked','{}'::jsonb);
 return true;
end $$;

create or replace function public.reopen_payroll_run(p_run_id uuid,p_reason text)
returns boolean language plpgsql security definer set search_path='' as $$
declare v public.payroll_calculation_runs%rowtype; w public.payroll_processing_workflows%rowtype;
begin
 select * into v from public.payroll_calculation_runs where id=p_run_id for update;
 if not found or not public.can_manage_payroll(v.restaurant_id) then raise exception 'Authorized payroll administrator access required' using errcode='42501'; end if;
 if length(trim(coalesce(p_reason,'')))<8 then raise exception 'A reason of at least 8 characters is required'; end if;
 select * into w from public.payroll_processing_workflows where restaurant_id=v.restaurant_id and payroll_run_id=v.id for update;
 if not found or w.workflow_status<>'locked' then raise exception 'Only locked payroll can be reopened'; end if;
 update public.payroll_processing_workflows set workflow_status='reopened',reopened_by=auth.uid(),
  reopened_at=now(),reopen_reason=trim(p_reason),updated_at=now() where id=w.id;
 -- Keep calculation totals and the original approval/lock event history intact.
 perform public.payroll_record_workflow_event(v.restaurant_id,v.id,w.id,'reopened',jsonb_build_object('reason',trim(p_reason)));
 return true;
end $$;

create or replace function public.generate_monthly_payroll(p_restaurant_id uuid,p_month date)
returns uuid language plpgsql security definer set search_path='' as $$
declare v_start date; v_end date; v_run uuid; v_workflow uuid;
begin
 if not public.can_manage_payroll(p_restaurant_id) then raise exception 'Payroll manager access required' using errcode='42501'; end if;
 if p_month is null then raise exception 'Payroll month is required'; end if;
 v_start:=date_trunc('month',p_month)::date; v_end:=(date_trunc('month',p_month)+interval '1 month - 1 day')::date;
 v_run:=public.calculate_payroll_run(p_restaurant_id,v_start,v_end);
 insert into public.payroll_processing_workflows(restaurant_id,payroll_run_id)
 values(p_restaurant_id,v_run) on conflict(restaurant_id,payroll_run_id) do nothing;
 select id into v_workflow from public.payroll_processing_workflows where restaurant_id=p_restaurant_id and payroll_run_id=v_run;
 perform public.payroll_record_workflow_event(p_restaurant_id,v_run,v_workflow,'generated',
  jsonb_build_object('period_start',v_start,'period_end',v_end,'employee_count',
   (select employee_count from public.payroll_calculation_runs where id=v_run)));
 return v_run;
end $$;

create or replace function public.bulk_generate_monthly_payroll(p_restaurant_ids uuid[],p_month date)
returns table(restaurant_id uuid,payroll_run_id uuid,success boolean,error_message text)
language plpgsql security definer set search_path='' as $$
declare v_restaurant uuid; v_run uuid;
begin
 if p_month is null or coalesce(array_length(p_restaurant_ids,1),0)=0 then raise exception 'Select a month and at least one restaurant'; end if;
 foreach v_restaurant in array p_restaurant_ids loop
  begin
   v_run:=public.generate_monthly_payroll(v_restaurant,p_month);
   return query select v_restaurant,v_run,true,null::text;
  exception when others then
   return query select v_restaurant,null::uuid,false,sqlerrm;
  end;
 end loop;
end $$;

alter table public.payroll_processing_workflows enable row level security;
alter table public.payroll_processing_history enable row level security;
create policy payroll_processing_workflows_read on public.payroll_processing_workflows
 for select to authenticated using(public.can_manage_payroll(restaurant_id));
create policy payroll_processing_history_read on public.payroll_processing_history
 for select to authenticated using(public.can_manage_payroll(restaurant_id));
revoke all on public.payroll_processing_workflows,public.payroll_processing_history from anon;
grant select on public.payroll_processing_workflows,public.payroll_processing_history to authenticated;
grant all on public.payroll_processing_workflows,public.payroll_processing_history to service_role;
grant select on public.payroll_employee_salary_breakdown to authenticated,service_role;

revoke all on function public.payroll_record_workflow_event(uuid,uuid,uuid,text,jsonb) from public,anon,authenticated;
revoke all on function public.submit_payroll_for_approval(uuid) from public,anon,authenticated;
revoke all on function public.review_payroll_run(uuid,boolean,text) from public,anon,authenticated;
revoke all on function public.lock_payroll_run(uuid) from public,anon,authenticated;
revoke all on function public.reopen_payroll_run(uuid,text) from public,anon,authenticated;
revoke all on function public.generate_monthly_payroll(uuid,date) from public,anon,authenticated;
revoke all on function public.bulk_generate_monthly_payroll(uuid[],date) from public,anon,authenticated;
grant execute on function public.submit_payroll_for_approval(uuid) to authenticated,service_role;
grant execute on function public.review_payroll_run(uuid,boolean,text) to authenticated,service_role;
grant execute on function public.lock_payroll_run(uuid) to authenticated,service_role;
grant execute on function public.reopen_payroll_run(uuid,text) to authenticated,service_role;
grant execute on function public.generate_monthly_payroll(uuid,date) to authenticated,service_role;
grant execute on function public.bulk_generate_monthly_payroll(uuid[],date) to authenticated,service_role;


-- Enforce the lock at the data layer as well as in the workflow UI/RPCs.
create or replace function public.prevent_locked_payroll_mutation()
returns trigger language plpgsql security definer set search_path='' as $$
declare v_restaurant uuid; v_run uuid; v_state text;
begin
 v_restaurant:=case when tg_op='DELETE' then old.restaurant_id else new.restaurant_id end;
 v_run:=case when tg_op='DELETE' then old.id else new.id end;
 if tg_table_name='payroll_calculation_items' then
  v_run:=case when tg_op='DELETE' then old.payroll_run_id else new.payroll_run_id end;
 end if;
 select workflow_status into v_state from public.payroll_processing_workflows
  where restaurant_id=v_restaurant and payroll_run_id=v_run;
 if v_state='locked' then raise exception 'Payroll is locked; an authorized reopen is required before changes'; end if;
 if tg_op='DELETE' then return old; end if;
 return new;
end $$;
create trigger payroll_runs_prevent_locked_mutation
 before update or delete on public.payroll_calculation_runs
 for each row execute function public.prevent_locked_payroll_mutation();
create trigger payroll_items_prevent_locked_mutation
 before insert or update or delete on public.payroll_calculation_items
 for each row execute function public.prevent_locked_payroll_mutation();
revoke all on function public.prevent_locked_payroll_mutation() from public,anon,authenticated;

commit;
