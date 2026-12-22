begin;
-- Keep retries against the direct folio-payment RPC bound to the full tender identity.
do $migration$
declare
  v_definition text;
  v_old text := 'if v_existing.folio_id<>p_folio_id or v_existing.amount_paise<>p_amount_paise or v_existing.payment_method<>p_payment_method then';
  v_new text := 'if v_existing.folio_id<>p_folio_id or v_existing.amount_paise<>p_amount_paise or v_existing.payment_method<>p_payment_method or v_existing.reference is distinct from nullif(trim(p_reference), '''') then';
begin
  select pg_get_functiondef('public.record_hospitality_folio_payment(uuid,uuid,bigint,text,uuid,text,text)'::regprocedure)
    into v_definition;
  if position(v_old in v_definition)=0 then
    raise exception 'Expected folio payment idempotency predicate was not found; refusing unsafe migration';
  end if;
  execute replace(v_definition, v_old, v_new);
end;
$migration$;
commit;
notify pgrst, 'reload schema';
