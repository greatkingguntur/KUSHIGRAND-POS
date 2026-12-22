begin;
-- A processed refund retry must match the recorded external reference as well as method.
do $migration$
declare
  v_definition text;
  v_old text := 'if v_refund.refund_method<>p_refund_method then';
  v_new text := 'if v_refund.refund_method<>p_refund_method or v_refund.reference is distinct from nullif(trim(p_reference), '''') then';
begin
  select pg_get_functiondef('public.complete_hospitality_folio_refund(uuid,uuid,text,text)'::regprocedure)
    into v_definition;
  if position(v_old in v_definition)=0 then
    raise exception 'Expected processed-refund retry guard was not found; refusing unsafe migration';
  end if;
  execute replace(v_definition,v_old,v_new);
end;
$migration$;
commit;
notify pgrst,'reload schema';
