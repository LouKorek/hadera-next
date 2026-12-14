-- Hadera Next · the test edit of 14.12.2026 leaves no decision behind
--
-- The first real round trip through a workbook in Excel Online (14.12.2026, 21:52 and 22:12 club time) changed the
-- end date of one contract by a day and changed it back. Both edits were applied as designed, so the field ended on its
-- original value but marked "a person decides", and the open finding "the sheets do not agree" about that field closed
-- as if somebody had decided it. Nobody did: it was a test. This takes that one claim away, so the sheets decide the
-- field again and the finding is open again for a person. The two edits stay in workbook_edits and in the log.
-- Touches one row at most, only while everything still is exactly as the test left it. Safe to run twice; on any other
-- database (a local one, another club) it does nothing.
do $$
declare v_c constant uuid := 'ba6b94de-fd62-46ed-abbe-1ed389a3bc1e'; v_p uuid; v_n int;
begin
  select project_id into v_p from public.contracts where id = v_c and ends_on = date '2027-05-30';
  if v_p is null then return; end if;
  if (select count(*) from public.workbook_edits e
       where e.contract_id = v_c and e.field = 'ends_on' and e.status = 'applied' and e.applied_how = 'auto'
         and e.created_at >= timestamptz '2026-12-14 19:00+00' and e.created_at < timestamptz '2026-12-14 21:00+00') <> 2 then
    return;
  end if;
  delete from public.contract_claims
   where contract_id = v_c and field = 'ends_on' and source = 'manual' and value = '2027-05-30'
     and at >= timestamptz '2026-12-14 20:00+00' and at < timestamptz '2026-12-14 21:00+00';
  get diagnostics v_n = row_count;
  if v_n = 0 then return; end if;
  insert into public.audit_log (project_id, actor, action, entity, entity_id, detail)
  values (v_p, null, 'workbook.test_cleanup', 'contract', v_c::text,
          jsonb_build_object('field', 'ends_on', 'removed', 'manual claim left by the test edits of 14.12.2026', 'value', '2027-05-30'));
  perform public.review_build_inner(v_p);
end $$;

select public.lock_api();
