-- PR5D: tenant-scoped hospitality GST configuration and immutable guest invoices.
begin;
create table if not exists public.hospitality_tax_settings (
 restaurant_id uuid primary key references public.restaurants(id) on delete restrict,
 gst_enabled boolean not null default false,
 gstin text check(gstin is null or gstin ~ '^[0-9A-Z]{15}$'),
 supply_type text not null default 'intra_state' check(supply_type in ('intra_state','inter_state')),
 gst_rate_bps integer not null default 0 check(gst_rate_bps between 0 and 2800),
 invoice_prefix text not null default 'HOTEL' check(invoice_prefix ~ '^[A-Z0-9-]{1,12}$'),
 updated_at timestamptz not null default now(),
 updated_by uuid references auth.users(id) on delete set null
);
alter table public.hospitality_tax_settings enable row level security;
drop policy if exists hospitality_tax_settings_read on public.hospitality_tax_settings;
create policy hospitality_tax_settings_read on public.hospitality_tax_settings for select to authenticated
 using(public.has_restaurant_role(restaurant_id,array['owner','manager']));
revoke all on public.hospitality_tax_settings from anon,authenticated;
grant select on public.hospitality_tax_settings to authenticated;

create table if not exists public.hospitality_invoice_counters (
 restaurant_id uuid primary key references public.restaurants(id) on delete restrict,
 last_number bigint not null default 0 check(last_number>=0)
);
alter table public.hospitality_invoice_counters enable row level security;
revoke all on public.hospitality_invoice_counters from anon,authenticated;

create table if not exists public.hospitality_invoices (
 id uuid primary key default gen_random_uuid(), restaurant_id uuid not null references public.restaurants(id) on delete restrict,
 folio_id uuid not null, stay_id uuid not null, invoice_number text not null, invoice_issued_at timestamptz not null default now(),
 guest_name text not null, room_number text not null, check_in_at timestamptz, check_out_at timestamptz,
 gst_enabled boolean not null, gstin text, supply_type text not null check(supply_type in ('intra_state','inter_state')),
 gst_rate_bps integer not null check(gst_rate_bps between 0 and 2800),
 taxable_paise bigint not null check(taxable_paise>=0), cgst_paise bigint not null default 0 check(cgst_paise>=0),
 sgst_paise bigint not null default 0 check(sgst_paise>=0), igst_paise bigint not null default 0 check(igst_paise>=0),
 total_tax_paise bigint not null check(total_tax_paise=cgst_paise+sgst_paise+igst_paise),
 total_paise bigint not null check(total_paise=taxable_paise+total_tax_paise),
 paid_paise bigint not null check(paid_paise>=0 and paid_paise<=total_paise),
 balance_paise bigint not null check(balance_paise=total_paise-paid_paise), created_by uuid references auth.users(id) on delete set null,
 unique(restaurant_id,id), unique(restaurant_id,invoice_number), unique(restaurant_id,folio_id),
 foreign key(restaurant_id,folio_id) references public.hospitality_guest_folios(restaurant_id,id) on delete restrict,
 foreign key(restaurant_id,stay_id) references public.hospitality_guest_stays(restaurant_id,id) on delete restrict
);
create index if not exists hospitality_invoices_history_idx on public.hospitality_invoices(restaurant_id,invoice_issued_at desc);
create table if not exists public.hospitality_invoice_lines (
 id uuid primary key default gen_random_uuid(), restaurant_id uuid not null references public.restaurants(id) on delete restrict,
 invoice_id uuid not null, source_charge_id uuid, description text not null, quantity numeric(10,3) not null check(quantity>0),
 unit_amount_paise bigint not null check(unit_amount_paise>=0), taxable_paise bigint not null check(taxable_paise>=0),
 tax_paise bigint not null check(tax_paise>=0), total_paise bigint not null check(total_paise=taxable_paise+tax_paise),
 unique(restaurant_id,id),
 foreign key(restaurant_id,invoice_id) references public.hospitality_invoices(restaurant_id,id) on delete restrict
);
create index if not exists hospitality_invoice_lines_order_idx on public.hospitality_invoice_lines(restaurant_id,invoice_id);
alter table public.hospitality_guest_folios enable row level security;
alter table public.hospitality_folio_charges enable row level security;
alter table public.hospitality_folio_payments enable row level security;
grant select on public.hospitality_guest_folios,public.hospitality_folio_charges,public.hospitality_folio_payments to authenticated;
drop policy if exists hospitality_guest_folios_read on public.hospitality_guest_folios;
create policy hospitality_guest_folios_read on public.hospitality_guest_folios for select to authenticated using(public.has_restaurant_role(restaurant_id,array['owner','manager','server']));
drop policy if exists hospitality_folio_charges_read on public.hospitality_folio_charges;
create policy hospitality_folio_charges_read on public.hospitality_folio_charges for select to authenticated using(public.has_restaurant_role(restaurant_id,array['owner','manager','server']));
drop policy if exists hospitality_folio_payments_read on public.hospitality_folio_payments;
create policy hospitality_folio_payments_read on public.hospitality_folio_payments for select to authenticated using(public.has_restaurant_role(restaurant_id,array['owner','manager','server']));
alter table public.hospitality_invoices enable row level security;
alter table public.hospitality_invoice_lines enable row level security;
revoke all on public.hospitality_invoices,public.hospitality_invoice_lines from anon,authenticated;
grant select on public.hospitality_invoices,public.hospitality_invoice_lines to authenticated;
drop policy if exists hospitality_invoices_read on public.hospitality_invoices;
create policy hospitality_invoices_read on public.hospitality_invoices for select to authenticated
 using(public.has_restaurant_role(restaurant_id,array['owner','manager','server']));
drop policy if exists hospitality_invoice_lines_read on public.hospitality_invoice_lines;
create policy hospitality_invoice_lines_read on public.hospitality_invoice_lines for select to authenticated
 using(public.has_restaurant_role(restaurant_id,array['owner','manager','server']));

create or replace function public.configure_hospitality_gst(p_restaurant_id uuid,p_gst_enabled boolean,p_gstin text,
 p_supply_type text,p_gst_rate_bps integer,p_invoice_prefix text default 'HOTEL')
returns void language plpgsql security definer set search_path=''
as $$
begin
 if auth.uid() is null then raise exception 'Authentication required' using errcode='28000'; end if;
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager']) then raise exception 'GST settings require owner or manager access' using errcode='42501'; end if;
 if p_gst_enabled is null or p_supply_type not in ('intra_state','inter_state') or p_gst_rate_bps is null
  or p_gst_rate_bps not between 0 and 2800 or coalesce(p_invoice_prefix,'') !~ '^[A-Z0-9-]{1,12}$'
  or (p_gst_enabled and p_gst_rate_bps=0) or (p_gstin is not null and p_gstin !~ '^[0-9A-Z]{15}$') then
  raise exception 'Invalid GST configuration' using errcode='22023'; end if;
 insert into public.hospitality_tax_settings(restaurant_id,gst_enabled,gstin,supply_type,gst_rate_bps,invoice_prefix,updated_by)
 values(p_restaurant_id,p_gst_enabled,nullif(trim(p_gstin),''),p_supply_type,p_gst_rate_bps,coalesce(p_invoice_prefix,'HOTEL'),auth.uid())
 on conflict(restaurant_id) do update set gst_enabled=excluded.gst_enabled,gstin=excluded.gstin,
 supply_type=excluded.supply_type,gst_rate_bps=excluded.gst_rate_bps,invoice_prefix=excluded.invoice_prefix,updated_at=now(),updated_by=auth.uid();
end;
$$;
revoke all on function public.configure_hospitality_gst(uuid,boolean,text,text,integer,text) from public,anon;
grant execute on function public.configure_hospitality_gst(uuid,boolean,text,text,integer,text) to authenticated;

create or replace function public.issue_hospitality_invoice(p_restaurant_id uuid,p_folio_id uuid)
returns uuid language plpgsql security definer set search_path=''
as $$
declare
 v_user uuid:=auth.uid(); v_folio public.hospitality_guest_folios%rowtype; v_stay public.hospitality_guest_stays%rowtype;
 v_room public.hospitality_rooms%rowtype; v_guest public.hospitality_guests%rowtype; v_tax public.hospitality_tax_settings%rowtype;
 v_invoice uuid; v_number bigint; v_prefix text:='HOTEL'; v_rate integer:=0; v_taxable bigint; v_cgst bigint:=0;
 v_sgst bigint:=0; v_igst bigint:=0; v_tax_total bigint:=0; v_total bigint; v_line record;
 v_line_tax bigint; v_line_taxable bigint; v_name text;
begin
 if v_user is null then raise exception 'Authentication required' using errcode='28000'; end if;
 if not public.has_restaurant_role(p_restaurant_id,array['owner','manager','server']) then raise exception 'Invoice access required' using errcode='42501'; end if;
 select * into v_folio from public.hospitality_guest_folios where restaurant_id=p_restaurant_id and id=p_folio_id for update;
 if not found then raise exception 'Guest folio not found' using errcode='P0002'; end if;
 select id into v_invoice from public.hospitality_invoices where restaurant_id=p_restaurant_id and folio_id=p_folio_id;
 if found then return v_invoice; end if;
 if v_folio.status<>'open' then raise exception 'Only open folios can be invoiced' using errcode='55000'; end if;
 select * into v_stay from public.hospitality_guest_stays where restaurant_id=p_restaurant_id and id=v_folio.stay_id;
 if not found then raise exception 'Guest stay not found' using errcode='P0002'; end if;
 select * into v_room from public.hospitality_rooms where restaurant_id=p_restaurant_id and id=v_stay.room_id;
 if not found then raise exception 'Stay room not found' using errcode='P0002'; end if;
 select * into v_guest from public.hospitality_guests where restaurant_id=p_restaurant_id and id=v_stay.primary_guest_id;
 v_name:=coalesce(nullif(trim(v_guest.full_name),''),'Guest');
 select * into v_tax from public.hospitality_tax_settings where restaurant_id=p_restaurant_id;
 if found and v_tax.gst_enabled then v_rate:=v_tax.gst_rate_bps; v_prefix:=v_tax.invoice_prefix; end if;
 v_taxable:=greatest(0,v_folio.subtotal_paise-v_folio.discount_paise);
 for v_line in select id,description,quantity,unit_amount_paise,amount_paise from public.hospitality_folio_charges
  where restaurant_id=p_restaurant_id and folio_id=p_folio_id order by created_at,id loop
  v_line_taxable:=case when v_folio.subtotal_paise=0 then 0 else round(v_line.amount_paise::numeric*v_taxable/v_folio.subtotal_paise)::bigint end;
  v_line_tax:=case when v_rate=0 then 0 else round(v_line_taxable::numeric*v_rate/10000)::bigint end;
  v_tax_total:=v_tax_total+v_line_tax;
 end loop;
 v_total:=v_taxable+v_tax_total;
 if v_folio.paid_paise>v_total then raise exception 'Existing payments exceed invoice total; review folio before issuing' using errcode='22003'; end if;
 if coalesce(v_tax.supply_type,'intra_state')='inter_state' then v_igst:=v_tax_total;
 else v_cgst:=v_tax_total/2; v_sgst:=v_tax_total-v_cgst; end if;
 insert into public.hospitality_invoice_counters(restaurant_id,last_number) values(p_restaurant_id,0) on conflict(restaurant_id) do nothing;
 update public.hospitality_invoice_counters set last_number=last_number+1 where restaurant_id=p_restaurant_id returning last_number into v_number;
 insert into public.hospitality_invoices(restaurant_id,folio_id,stay_id,invoice_number,guest_name,room_number,check_in_at,check_out_at,
  gst_enabled,gstin,supply_type,gst_rate_bps,taxable_paise,cgst_paise,sgst_paise,igst_paise,total_tax_paise,total_paise,paid_paise,balance_paise,created_by)
 values(p_restaurant_id,p_folio_id,v_stay.id,v_prefix||'-'||to_char(now(),'YYYY')||'-'||lpad(v_number::text,6,'0'),
  v_name,v_room.room_number,v_stay.actual_check_in_at,v_stay.actual_check_out_at,coalesce(v_tax.gst_enabled,false),v_tax.gstin,
  coalesce(v_tax.supply_type,'intra_state'),v_rate,v_taxable,v_cgst,v_sgst,v_igst,v_tax_total,v_total,v_folio.paid_paise,v_total-v_folio.paid_paise,v_user)
 returning id into v_invoice;
 for v_line in select id,description,quantity,unit_amount_paise,amount_paise from public.hospitality_folio_charges
  where restaurant_id=p_restaurant_id and folio_id=p_folio_id order by created_at,id loop
  v_line_taxable:=case when v_folio.subtotal_paise=0 then 0 else round(v_line.amount_paise::numeric*v_taxable/v_folio.subtotal_paise)::bigint end;
  v_line_tax:=case when v_rate=0 then 0 else round(v_line_taxable::numeric*v_rate/10000)::bigint end;
  insert into public.hospitality_invoice_lines(restaurant_id,invoice_id,source_charge_id,description,quantity,unit_amount_paise,taxable_paise,tax_paise,total_paise)
  values(p_restaurant_id,v_invoice,v_line.id,v_line.description,v_line.quantity,v_line.unit_amount_paise,v_line_taxable,v_line_tax,v_line_taxable+v_line_tax);
 end loop;
 update public.hospitality_guest_folios set tax_paise=v_tax_total,total_paise=v_total,updated_at=now()
  where restaurant_id=p_restaurant_id and id=p_folio_id;
 return v_invoice;
end;
$$;
revoke all on function public.issue_hospitality_invoice(uuid,uuid) from public,anon;
grant execute on function public.issue_hospitality_invoice(uuid,uuid) to authenticated;
commit;
notify pgrst,'reload schema';
