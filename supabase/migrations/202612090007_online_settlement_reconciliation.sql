-- Normalized marketplace settlement ingestion and reconciliation ledger.
-- Provider-specific field semantics remain in the approved partner adapter.
begin;

create table if not exists public.online_settlement_batches (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants(id) on delete restrict,
  connection_id uuid not null,
  channel text not null check (channel in ('swiggy','zomato')),
  external_settlement_id text not null,
  currency_code char(3) not null default 'INR' check (currency_code = 'INR'),
  period_start timestamptz,
  period_end timestamptz,
  reported_line_count integer not null default 0 check (reported_line_count >= 0),
  batch_status text not null default 'received'
    check (batch_status in ('received','reconciled','needs_review','failed')),
  received_at timestamptz not null default now(),
  created_at timestamptz not null default now(),
  unique (restaurant_id, channel, external_settlement_id),
  unique (restaurant_id, id),
  foreign key (restaurant_id, connection_id)
    references public.online_channel_connections(restaurant_id,id) on delete restrict
);

create table if not exists public.online_settlement_lines (
  id uuid primary key default gen_random_uuid(),
  restaurant_id uuid not null references public.restaurants(id) on delete restrict,
  batch_id uuid not null,
  order_id uuid,
  channel text not null check (channel in ('swiggy','zomato')),
  external_line_id text not null,
  external_order_id text,
  reported_order_amount_paise bigint not null check (reported_order_amount_paise >= 0),
  commission_paise bigint not null default 0 check (commission_paise >= 0),
  tax_withheld_paise bigint not null default 0 check (tax_withheld_paise >= 0),
  restaurant_discount_paise bigint not null default 0 check (restaurant_discount_paise >= 0),
  other_adjustment_paise bigint not null default 0,
  net_payout_paise bigint not null check (net_payout_paise >= 0),
  settlement_reference text,
  line_status text not null default 'unmatched'
    check (line_status in ('matched','variance','unmatched')),
  amount_variance_paise bigint,
  created_at timestamptz not null default now(),
  unique (restaurant_id, channel, external_line_id),
  foreign key (restaurant_id,batch_id)
    references public.online_settlement_batches(restaurant_id,id) on delete restrict,
  foreign key (restaurant_id,order_id)
    references public.online_orders(restaurant_id,id) on delete restrict
);

create index if not exists online_settlement_batches_period_idx
  on public.online_settlement_batches(restaurant_id,channel,period_end desc);
create index if not exists online_settlement_lines_batch_idx
  on public.online_settlement_lines(restaurant_id,batch_id,created_at);
create index if not exists online_settlement_lines_order_idx
  on public.online_settlement_lines(restaurant_id,order_id)
  where order_id is not null;

alter table public.online_settlement_batches enable row level security;
alter table public.online_settlement_lines enable row level security;
revoke all on public.online_settlement_batches,public.online_settlement_lines from anon;
grant select on public.online_settlement_batches,public.online_settlement_lines to authenticated;
drop policy if exists "online settlements read admins" on public.online_settlement_batches;
create policy "online settlements read admins"
  on public.online_settlement_batches for select to authenticated
  using (public.has_restaurant_role(restaurant_id,array['owner','manager']));
drop policy if exists "online settlement lines read admins" on public.online_settlement_lines;
create policy "online settlement lines read admins"
  on public.online_settlement_lines for select to authenticated
  using (public.has_restaurant_role(restaurant_id,array['owner','manager']));

create or replace function public.ingest_online_settlement(
  p_restaurant_id uuid,
  p_connection_id uuid,
  p_channel text,
  p_external_settlement_id text,
  p_period_start timestamptz,
  p_period_end timestamptz,
  p_lines jsonb
)
returns table(batch_id uuid, inserted boolean, inserted_lines integer)
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_status text;
  v_batch_id uuid;
  v_inserted boolean := false;
  v_expected integer;
  v_inserted_lines integer := 0;
begin
  if coalesce(auth.role(),'') <> 'service_role' then
    raise exception 'Trusted service role required' using errcode = '42501';
  end if;
  if p_restaurant_id is null or p_connection_id is null
     or p_channel is null or p_channel not in ('swiggy','zomato')
     or nullif(trim(coalesce(p_external_settlement_id,'')),'') is null
     or char_length(p_external_settlement_id) > 200
     or p_lines is null or jsonb_typeof(p_lines) <> 'array' then
    raise exception 'Invalid normalized settlement batch' using errcode = '22023';
  end if;
  if p_period_start is not null and p_period_end is not null and p_period_end < p_period_start then
    raise exception 'Settlement period end precedes start' using errcode = '22023';
  end if;

  select c.connection_status into v_status
    from public.online_channel_connections c
   where c.restaurant_id=p_restaurant_id and c.id=p_connection_id and c.channel=p_channel
   for share;
  if v_status is distinct from 'active' then
    raise exception 'Online channel connection is not active' using errcode = '55000';
  end if;

  select count(*) into v_expected from jsonb_array_elements(p_lines);
  if v_expected < 1 or v_expected > 1000 then
    raise exception 'Settlement batch must contain 1 to 1000 lines' using errcode = '22023';
  end if;

  insert into public.online_settlement_batches(
    restaurant_id,connection_id,channel,external_settlement_id,
    period_start,period_end,reported_line_count
  ) values (
    p_restaurant_id,p_connection_id,p_channel,trim(p_external_settlement_id),
    p_period_start,p_period_end,v_expected
  )
  on conflict (restaurant_id,channel,external_settlement_id) do nothing
  returning id into v_batch_id;

  v_inserted := v_batch_id is not null;
  if v_batch_id is null then
    select b.id into v_batch_id from public.online_settlement_batches b
     where b.restaurant_id=p_restaurant_id and b.channel=p_channel
       and b.external_settlement_id=trim(p_external_settlement_id);
    return query select v_batch_id,false,0;
    return;
  end if;

  insert into public.online_settlement_lines(
    restaurant_id,batch_id,order_id,channel,external_line_id,external_order_id,
    reported_order_amount_paise,commission_paise,tax_withheld_paise,
    restaurant_discount_paise,other_adjustment_paise,net_payout_paise,
    settlement_reference
  )
  select p_restaurant_id,v_batch_id,o.id,p_channel,trim(x.external_line_id),
         nullif(trim(coalesce(x.external_order_id,'')),''),
         x.reported_order_amount_paise,coalesce(x.commission_paise,0),
         coalesce(x.tax_withheld_paise,0),coalesce(x.restaurant_discount_paise,0),
         coalesce(x.other_adjustment_paise,0),x.net_payout_paise,
         nullif(trim(coalesce(x.settlement_reference,'')),'')
    from jsonb_to_recordset(p_lines) as x(
      external_line_id text,
      external_order_id text,
      reported_order_amount_paise bigint,
      commission_paise bigint,
      tax_withheld_paise bigint,
      restaurant_discount_paise bigint,
      other_adjustment_paise bigint,
      net_payout_paise bigint,
      settlement_reference text
    )
    left join public.online_orders o
      on o.restaurant_id=p_restaurant_id
     and o.channel=p_channel
     and o.external_order_id=x.external_order_id
   where x.external_line_id is not null
     and char_length(trim(x.external_line_id)) between 1 and 200
     and x.reported_order_amount_paise >= 0
     and coalesce(x.commission_paise,0) >= 0
     and coalesce(x.tax_withheld_paise,0) >= 0
     and coalesce(x.restaurant_discount_paise,0) >= 0
     and x.net_payout_paise >= 0
  on conflict (restaurant_id,channel,external_line_id) do nothing;

  get diagnostics v_inserted_lines = row_count;
  if v_inserted_lines <> v_expected then
    raise exception 'Settlement contains invalid or duplicate line identifiers' using errcode = '22023';
  end if;

  update public.online_settlement_lines l
     set line_status = case
           when l.order_id is null then 'unmatched'
           when l.reported_order_amount_paise = o.total_paise then 'matched'
           else 'variance'
         end,
         amount_variance_paise = case
           when l.order_id is null then null
           else l.reported_order_amount_paise - o.total_paise
         end
    from public.online_orders o
   where l.restaurant_id=p_restaurant_id and l.batch_id=v_batch_id
     and l.order_id=o.id and o.restaurant_id=l.restaurant_id;

  update public.online_settlement_batches b
     set batch_status = case
       when exists(select 1 from public.online_settlement_lines l
                    where l.restaurant_id=p_restaurant_id and l.batch_id=v_batch_id
                      and l.line_status in ('variance','unmatched'))
         then 'needs_review' else 'reconciled' end
   where b.restaurant_id=p_restaurant_id and b.id=v_batch_id;

  return query select v_batch_id,v_inserted,v_inserted_lines;
end;
$$;

revoke all on function public.ingest_online_settlement(uuid,uuid,text,text,timestamptz,timestamptz,jsonb)
  from public,anon,authenticated;
grant execute on function public.ingest_online_settlement(uuid,uuid,text,text,timestamptz,timestamptz,jsonb)
  to service_role;

commit;
notify pgrst,'reload schema';
