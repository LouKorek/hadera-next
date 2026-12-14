-- Hadera Next · the test payment of 14.12.2026 is taken away
--
-- The first real edit of the payments workbook in Excel Online (14.12.2026, 23:42 club time): 1 ₪ was typed in an
-- empty December cell of one player. The next run read it and recorded it as designed: one payment of 1 ₪ "from the
-- system's Excel workbook". It was a test, nobody was paid. This removes that one payment, so the month is empty
-- again and the workbook is written again without it. The edit stays in workbook_edits and both steps in the log.
-- Touches one row at most, only while it still is exactly as the test left it. Safe to run twice; on any other
-- database (a local one, another club) it does nothing.
do $$
declare v_id constant uuid := 'c11c36fe-c980-45a2-a5eb-91fb92948929'; p public.payments;
begin
  select * into p from public.payments
   where id = v_id and source = 'manual' and amount_agorot = 100 and month = date '2026-12-01'
     and note like 'מחוברת Excel של המערכת%'
     and created_at >= timestamptz '2026-12-14 21:40+00' and created_at < timestamptz '2026-12-14 21:50+00';
  if p.id is null then return; end if;
  delete from public.payments where id = v_id;
  insert into public.audit_log (project_id, actor, action, entity, entity_id, detail)
  values (p.project_id, null, 'workbook.test_cleanup', 'payment', p.player_id::text,
          jsonb_build_object('month', p.month, 'removed', 'payment recorded by the test edit of 14.12.2026', 'amount_agorot', p.amount_agorot));
  update public.workbooks set force_write = true, updated_at = now() where project_id = p.project_id and kind = 'payments';
  perform public.review_build_inner(p.project_id);
end $$;

select public.lock_api();
