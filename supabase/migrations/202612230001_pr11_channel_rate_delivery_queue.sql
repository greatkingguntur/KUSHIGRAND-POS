-- PR11: durable per-channel outbound rate publication queue.
begin;

create table if not exists public.hotel_channel_rate_jobs (
  id uuid primary key default gen_random_uuid(),
  hotel_id uuid not null references public.hotel_properties(id) on delete cascade,
  connection_id uuid not null,
  tariff_id uuid not null,
  stay_date date not null,
  operation text not null default 'rate_push' check (operation = 'rate_push'),
  status text not null default 'queued'
    check (status in ('queued','processing','succeeded','retry','dead_letter','blocked')),
  attempts integer not null default 0 check (attempts between 0 and 1000),
  next_attempt_at timestamptz not null default now(),
  last_error text,
  payload jsonb not null default '{}'::jsonb check (jsonb_typeof(payload) = 'object'),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  foreign key (hotel_id, connection_id)
    references public.hotel_channel_connections(hotel_id, id) on delete cascade,
  foreign key (hotel_id, tariff_id)
    references public.hotel_tariffs(hotel_id, id) on delete cascade,
  unique (connection_id, tariff_id, stay_date)
);

create index if not exists hotel_channel_rate_jobs_due_idx
  on public.hotel_channel_rate_jobs(status, next_attempt_at)
  where status in ('queued','retry');
create index if not exists hotel_channel_rate_jobs_hotel_idx
  on public.hotel_channel_rate_jobs(hotel_id, updated_at desc);

alter table public.hotel_channel_rate_jobs enable row level security;
revoke all on public.hotel_channel_rate_jobs from anon, authenticated;
grant all on public.hotel_channel_rate_jobs to service_role;

comment on table public.hotel_channel_rate_jobs is
  'Durable, idempotent outbound rate publication work. A provider adapter must claim and deliver jobs; queued is not evidence of OTA publication.';

commit;
notify pgrst, 'reload schema';
