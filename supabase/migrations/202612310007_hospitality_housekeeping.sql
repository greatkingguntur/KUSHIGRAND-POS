create table if not exists public.hospitality_housekeeping_tasks (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants(id) on delete cascade,
  room_id uuid not null,
  task_type text not null check (task_type in ('cleaning','inspection','maintenance','linen','minibar','turndown')),
  status text not null default 'pending' check (status in ('pending','in_progress','completed','cancelled')),
  assigned_to text,
  due_at timestamptz,
  notes text,
  created_by uuid references auth.users(id) on delete set null,
  updated_by uuid references auth.users(id) on delete set null,
  completed_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint hospitality_housekeeping_room_tenant_fk
    foreign key (restaurant_id, room_id)
    references public.hospitality_rooms(restaurant_id, id)
    on delete restrict,
  constraint hospitality_housekeeping_assignee_length
    check (assigned_to is null or char_length(assigned_to) <= 120),
  constraint hospitality_housekeeping_notes_length
    check (notes is null or char_length(notes) <= 2000),
  constraint hospitality_housekeeping_completion_consistency
    check ((status = 'completed') = (completed_at is not null))
);

create index if not exists hospitality_housekeeping_restaurant_status_idx
  on public.hospitality_housekeeping_tasks (restaurant_id, status, due_at);

create index if not exists hospitality_housekeeping_room_idx
  on public.hospitality_housekeeping_tasks (restaurant_id, room_id, created_at desc);

alter table public.hospitality_housekeeping_tasks enable row level security;
revoke all on public.hospitality_housekeeping_tasks from anon, authenticated;
grant all on public.hospitality_housekeeping_tasks to service_role;

comment on table public.hospitality_housekeeping_tasks is
  'Tenant-scoped housekeeping and maintenance tasks. Access is mediated by the hospitality-housekeeping Edge Function.';