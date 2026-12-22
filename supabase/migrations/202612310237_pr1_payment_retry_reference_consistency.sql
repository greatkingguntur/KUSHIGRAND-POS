begin;
-- Preserve the deployed settlement implementation while tightening retry identity.
do $migration$
declare
  v_definition text;
  v_old text := 'and folio_id=p_folio_id and amount_paise=v_amount and payment_method=v_method';
  v_new text := 'and folio_id=p_folio_id and amount_paise=v_amount and payment_method=v_method and reference is not distinct from v_reference';
begin
  select pg_get_functiondef('public.settle_hospitality_guest_folio(uuid,uuid,jsonb,bigint,text,uuid)'::regprocedure) into v_definition;
  if length(v_definition) - length(replace(v_definition, v_old, '')) <> 2 * length(v_old) then
    raise exception 'Expected exactly two settlement retry predicates; refusing unsafe migration';
  end if;
  execute replace(v_definition, v_old, v_new);
end;
$migration$;
commit;
notify pgrst, 'reload schema';
