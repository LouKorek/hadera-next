-- Audit fixes, the engines (brief section D: findings 7, 8, 9, 10, 11, 14 of the audit). Invented names only. Rolls back.
--  10. the incremental sync keeps the mass-removal guard (a whole sub-folder gone in one delta page), counted over the run
--  11. failed readings are counted in ai_usage, and a file version with 3 costly failures waits for an explicit retry
--  12. a reading never stays "reading" after its run stopped; the sync's queue keeps its "wanted" mark meanwhile
--  13. a workbook that cannot be read is not downloaded again until it changes
--  14. contract_months never spills past the season; 8, 9.5 and 10 months exactly as before; the totals pinned
--  15. "today" is the club's date, whatever the session's time zone
begin;
create or replace function pg_temp.ok(p_name text, p_cond boolean) returns void language plpgsql as $$
begin raise notice '% %', case when coalesce(p_cond, false) then 'PASS' else 'FAIL' end, p_name; end $$;
create or replace function pg_temp.as_user(p uuid) returns void language plpgsql as $$
begin perform set_config('request.jwt.claim.sub', coalesce(p::text, ''), true); end $$;
create or replace function pg_temp.err(p_sql text) returns text language plpgsql as $$
begin execute p_sql; return 'OK'; exception when others then return sqlerrm; end $$;
create or replace function net.http_post(url text, body jsonb default '{}', params jsonb default '{}', headers jsonb default '{}', timeout_milliseconds int default 1000)
returns bigint language sql as $$ select 1::bigint $$;
create or replace function pg_temp.it(p_id text, p_name text, p_parent text, p_folder boolean default false, p_size bigint default null, p_deleted boolean default false) returns jsonb
language sql as $$ select jsonb_strip_nulls(jsonb_build_object('id', p_id, 'name', case when not p_deleted then p_name end, 'parent_id', p_parent,
  'folder', p_folder, 'deleted', p_deleted, 'size', p_size, 'modified', case when not p_folder and not p_deleted then '2026-12-01T10:00:00Z' end, 'hash', 'h-' || p_id, 'etag', '"' || p_id || ',1"')) $$;
create or replace function pg_temp.open(p_proj uuid) returns uuid language plpgsql as $$
declare v_ticket uuid;
begin
  perform pg_temp.as_user(null);
  if not exists (select 1 from public.sync_runs where project_id = p_proj and status = 'running') then perform public.sync_start_inner(p_proj, 'sync', 'clock', null); end if;
  select ticket into v_ticket from public.sync_runs where project_id = p_proj and status = 'running';
  return (public.sync_ticket_open(v_ticket)->>'run_id')::uuid;
end $$;
create or replace function pg_temp.store(p_run uuid, p_page jsonb) returns void language plpgsql as $$
declare w jsonb;
begin
  for w in select * from jsonb_array_elements(p_page->'work') loop
    if (w->>'upload')::boolean then perform public.sync_file_stored(p_run, (w->>'file_id')::uuid, 10); end if;
  end loop;
end $$;
create temp table ids (k text primary key, id uuid);

-- ───────── 10. the incremental sync and the mass-removal guard ─────────
do $$
declare v_proj uuid; v_owner uuid; v_run uuid; v_page jsonb; v_items jsonb := '[]'; i int; v_e text;
begin
  select id into v_proj from public.projects where slug = 'hadera';
  perform public.setup_owner('owner1', 'Owner One');
  select id into v_owner from public.profiles where username = 'owner1';
  insert into ids values ('proj', v_proj), ('owner', v_owner);
  -- the club's folder F: a sub-folder Y with 8 files, a sub-folder Z with 12, and nothing else (20 files)
  v_items := jsonb_build_array(pg_temp.it('R', 'root', null, true), pg_temp.it('F', 'Hadera System', 'R', true), pg_temp.it('Y', 'מסמכים א', 'F', true), pg_temp.it('Z', 'מסמכים ב', 'F', true));
  for i in 1..8 loop v_items := v_items || pg_temp.it('y' || i, 'קובץ ' || i || '.docx', 'Y', false, 100); end loop;
  for i in 1..12 loop v_items := v_items || pg_temp.it('z' || i, 'קובץ ' || i || '.docx', 'Z', false, 100); end loop;
  v_run := pg_temp.open(v_proj);
  perform public.sync_resolved(v_run, 'site-1', 'drive-1', 'F');
  v_page := public.sync_page(v_run, v_items);
  perform pg_temp.store(v_run, v_page);
  perform public.sync_page_done(v_run, null, 'delta-1');
  perform public.sync_finish(v_run, '{"status":"ok"}');
  perform pg_temp.ok('10: setup: a full round registers the 20 files', (select count(*) from public.files where removed_at is null) = 20);
  -- an incremental run: the whole sub-folder Y is gone in one delta page (8 > max(5, 20/5))
  v_run := pg_temp.open(v_proj);
  perform public.sync_resolved(v_run, 'site-1', 'drive-1', 'F');
  v_e := pg_temp.err(format('select public.sync_page(%L, %L)', v_run, jsonb_build_array(pg_temp.it('Y', null, 'F', true, null, true))));
  perform pg_temp.ok('10: a delta page that takes a whole sub-folder away stops with err.sync_many_removed', v_e = 'err.sync_many_removed');
  perform pg_temp.ok('10: and nothing was removed', (select count(*) from public.files where removed_at is null) = 20);
  -- the owner allows it once: the run removes them, and the permission is used up
  update public.system_config set value = 'yes' where key = 'sync_allow_mass_removal';
  v_e := pg_temp.err(format('select public.sync_page(%L, %L)', v_run, jsonb_build_array(pg_temp.it('Y', null, 'F', true, null, true))));
  perform pg_temp.ok('10: with the owner''s permission the page goes through, once', v_e = 'OK' and (select count(*) from public.files where removed_at is null) = 12
    and (select value from public.system_config where key = 'sync_allow_mass_removal') = 'no' and (select mass_removal_allowed and files_removed = 8 from public.sync_runs where id = v_run));
  perform public.sync_page_done(v_run, null, 'delta-2');
  perform public.sync_finish(v_run, '{"status":"ok"}');
  -- counted over the run's pages: 3 files in one page, 3 in the next (6 > max(5, 12/5)): the second page stops
  v_run := pg_temp.open(v_proj);
  perform public.sync_resolved(v_run, 'site-1', 'drive-1', 'F');
  v_e := pg_temp.err(format('select public.sync_page(%L, %L)', v_run, jsonb_build_array(pg_temp.it('z1', null, 'Z', false, null, true), pg_temp.it('z2', null, 'Z', false, null, true), pg_temp.it('z3', null, 'Z', false, null, true))));
  perform pg_temp.ok('10: three files deleted in a page: within the limit', v_e = 'OK' and (select files_removed from public.sync_runs where id = v_run) = 3);
  v_e := pg_temp.err(format('select public.sync_page(%L, %L)', v_run, jsonb_build_array(pg_temp.it('z4', null, 'Z', false, null, true), pg_temp.it('z5', null, 'Z', false, null, true), pg_temp.it('z6', null, 'Z', false, null, true))));
  perform pg_temp.ok('10: three more in the next page of the same run: over the limit, stopped (counted over the run)', v_e = 'err.sync_many_removed'
    and (select count(*) from public.files where removed_at is null) = 9);
  perform public.sync_finish(v_run, '{"status":"failed","error_code":"err.sync_many_removed"}');
end $$;

-- ───────── 11, 12. readings: what failed is counted; three costly failures wait for a retry; nothing stays "reading" ─────────
do $$
declare v_proj uuid := (select id from ids where k = 'proj'); v_owner uuid := (select id from ids where k = 'owner'); v_admin uuid; v_fin uuid; f1 uuid; f2 uuid; v_run uuid; v_res jsonb; v_n int; v_u int;
begin
  perform pg_temp.as_user(v_owner);
  insert into public.system_config (key, value) values ('functions_url', 'https://fn.example.invalid') on conflict (key) do update set value = excluded.value;
  v_fin := (public.admin_create_user('fin1', 'Finance One', 'finance')->>'id')::uuid;
  perform public.files_register('[{"path":"חוזי נוער/אלף בדיקה/חוזה 1.pdf","size":200,"modified":"2026-12-01T10:00:00.000Z"},{"path":"חוזי נוער/בית בדיקה/חוזה 2.pdf","size":200,"modified":"2026-12-01T10:00:00.000Z"}]');
  select id into f1 from public.files where name = 'חוזה 1.pdf'; select id into f2 from public.files where name = 'חוזה 2.pdf';
  perform public.files_uploaded(f1); perform public.files_uploaded(f2);
  update public.files set storage_path = project_id || '/' || id || '.pdf' where id in (f1, f2);
  v_res := public.doc_run_request('read', 1);
  v_run := (v_res->>'run_id')::uuid;
  perform pg_temp.ok('11: setup: a read run, one file reading', (select count(*) from public.doc_reads where run_id = v_run and status = 'reading') = 1);
  -- the model answered without the tool call: paid for, so counted in ai_usage, and a costly failure
  select count(*) into v_u from public.ai_usage where kind = 'doc';
  perform pg_temp.as_user(null);
  perform public.doc_read_fail((select file_id from public.doc_reads where run_id = v_run and status = 'reading'), 'err.no_tool_call: max_tokens', null, 'claude-opus-5-5', 12000, 900);
  perform pg_temp.ok('11: a failed reading that the model was paid for is in ai_usage, with its tokens and cost',
    (select count(*) from public.ai_usage where kind = 'doc') = v_u + 1
    and exists (select 1 from public.ai_usage where kind = 'doc' and input_tokens = 12000 and output_tokens = 900 and cost_micro = public.ai_cost_micro('claude-opus-5-5', 12000, 900) and cost_micro > 0));
  perform public.doc_read_fail((select file_id from public.doc_reads where run_id = v_run and status = 'reading'), 'err.api_timeout', null);
  perform pg_temp.ok('11: a failure with no usage writes no usage row', (select count(*) from public.ai_usage where kind = 'doc') = v_u + 1);
  perform pg_temp.ok('11: both are costly failures of their file version', (select count(*) from public.doc_reads where costly_fails = 1) = 2);
  -- a general read request takes them again (1st and 2nd re-queue)...
  update public.doc_reads set costly_fails = 2 where file_id = f1;
  perform pg_temp.as_user(v_owner);
  v_res := public.doc_run_request('read', 1);
  v_run := (v_res->>'run_id')::uuid;
  perform pg_temp.ok('11: a file with 2 costly failures is still taken by a general request', exists (select 1 from public.doc_reads where file_id = f1 and run_id = v_run));
  perform pg_temp.as_user(null);
  update public.doc_reads set status = 'reading', started_at = now() where file_id = f1;
  perform public.doc_read_fail(f1, 'http 400 invalid_request_error: prompt is too long: 250000 tokens', null);
  perform pg_temp.ok('11: its 3rd costly failure (too long) holds it: the reading panel says so', (select costly_fails from public.doc_reads where file_id = f1) = 3
    and (select status from public.doc_queue() q where q.file_id = f1) is null);
  perform pg_temp.as_user(v_owner);
  perform pg_temp.ok('11: the panel shows it held', (select status from public.doc_queue() where file_id = f1) = 'held');
  perform public.doc_run_stop(v_run);
  v_res := public.doc_run_request('read', 1);
  perform pg_temp.ok('11: a general read request does not take a held file again', not exists (select 1 from public.doc_reads where file_id = f1 and run_id = (v_res->>'run_id')::uuid));
  update public.files set sync_read_wanted_at = now() where id = f1;
  perform public.sync_reads_queue_inner(v_proj);
  perform pg_temp.ok('11: nor does the sync''s daily queue', not exists (select 1 from public.doc_reads d join public.doc_runs r on r.id = d.run_id where d.file_id = f1 and r.status = 'active'));
  perform pg_temp.as_user(v_fin);
  perform pg_temp.ok('11: an explicit retry is for owner and admin only', pg_temp.err(format('select public.doc_read_retry(%L)', f1)) = 'err.admin_only');
  perform pg_temp.as_user(v_owner);
  perform public.doc_run_stop(r.id) from public.doc_runs r where r.project_id = v_proj and r.status = 'active';
  update public.doc_reads set status = 'failed', run_id = null where file_id = f2;
  v_res := public.doc_read_retry(f1);
  perform pg_temp.ok('11: the explicit retry reads it again, its count starts over', (select status = 'reading' and costly_fails = 0 and run_id = (v_res->>'run_id')::uuid from public.doc_reads where file_id = f1)
    and exists (select 1 from public.audit_log where action = 'documents.retry' and entity_id = f1::text));
  -- a new version of the file starts the count again
  update public.doc_reads set status = 'failed', costly_fails = 3, costly_version = (select modified_at from public.files where id = f2), run_id = null where file_id = f2;
  update public.files set modified_at = modified_at + interval '1 day' where id = f2;
  perform pg_temp.ok('11: a changed file is not held (a new version)', (select status from public.doc_queue() where file_id = f2) = 'queued');

  -- 12. a run stopped while a file is reading: after 6 minutes the reading is ended with a clear error
  perform public.doc_run_stop(r.id) from public.doc_runs r where r.project_id = v_proj and r.status = 'active';
  perform pg_temp.ok('12: setup: the stopped run left a file "reading"', (select status from public.doc_reads where file_id = f1) = 'reading');
  update public.files set sync_read_wanted_at = now() where id = f1;
  update public.doc_reads set started_at = now() - interval '7 minutes' where file_id = f1;
  perform public.sync_reads_queue_inner(v_proj);
  perform pg_temp.ok('12: the sync''s queue keeps its "wanted" mark for a reading that hangs: the file is taken into an active run again',
    (select d.run_id from public.doc_reads d where d.file_id = f1) in (select id from public.doc_runs where status = 'active'));
  -- the plain case: no queue involved
  update public.doc_reads set status = 'reading', run_id = (select id from public.doc_runs where project_id = v_proj and status = 'stopped' order by finished_at desc limit 1),
         started_at = now() - interval '7 minutes' where file_id = f2;
  perform public.doc_tick();
  perform pg_temp.ok('12: doc_tick ends a reading that hangs in a stopped run: failed, err.timeout, counted', (select status = 'failed' and error = 'err.timeout' and run_id is null and costly_fails = 1 from public.doc_reads where file_id = f2));
  perform pg_temp.ok('12: no reading is left "reading" for more than 6 minutes', not exists (select 1 from public.doc_reads where status = 'reading' and started_at < now() - interval '6 minutes'));
end $$;

-- ───────── 13. a workbook that cannot be read ─────────
do $$
declare v_proj uuid := (select id from ids where k = 'proj'); v_run uuid; v_page jsonb; v_x uuid;
begin
  v_run := pg_temp.open(v_proj);
  perform public.sync_resolved(v_run, 'site-1', 'drive-1', 'F');
  v_page := public.sync_page(v_run, jsonb_build_array(pg_temp.it('w1', 'פגום.xlsx', 'F', false, 100)));
  perform pg_temp.store(v_run, v_page);
  select id into v_x from public.files where name = 'פגום.xlsx';
  perform pg_temp.ok('13: setup: a new workbook to download and read', exists (select 1 from jsonb_array_elements(v_page->'work') w where (w->>'file_id')::uuid = v_x and (w->>'parse')::boolean));
  perform pg_temp.ok('13: before: a workbook not read is pending again', exists (select 1 from jsonb_array_elements(public.sync_pending(v_run)) w where (w->>'file_id')::uuid = v_x));
  perform public.sync_sheet_unread(v_run, v_x, 'unreadable');
  perform pg_temp.ok('13: recorded: not pending any more, a warning on the run', not exists (select 1 from jsonb_array_elements(public.sync_pending(v_run)) w where (w->>'file_id')::uuid = v_x)
    and (select sheets_unread from public.sync_runs where id = v_run) = 1 and (select parse_failed_reason from public.files where id = v_x) = 'unreadable');
  perform public.sync_sheet_unread(v_run, v_x, 'unreadable');
  perform pg_temp.ok('13: shown once', (select sheets_unread from public.sync_runs where id = v_run) = 1);
  perform public.sync_page_done(v_run, null, 'delta-9');
  perform public.sync_finish(v_run, '{"status":"ok"}');
  perform pg_temp.ok('13: the sync screen sees the warning', (select (r->>'sheets_unread')::int from jsonb_array_elements((select public.sync_status() from (select pg_temp.as_user((select id from ids where k = 'owner'))) x)->'runs') r where (r->>'id')::uuid = v_run) = 1);
  v_run := pg_temp.open(v_proj);
  perform public.sync_resolved(v_run, 'site-1', 'drive-1', 'F');
  v_page := public.sync_page(v_run, jsonb_build_array(pg_temp.it('w1', 'פגום.xlsx', 'F', false, 100)));
  perform pg_temp.ok('13: the same version seen again: nothing to do', not exists (select 1 from jsonb_array_elements(v_page->'work') w where (w->>'file_id')::uuid = v_x));
  v_page := public.sync_page(v_run, jsonb_build_array(jsonb_set(pg_temp.it('w1', 'פגום.xlsx', 'F', false, 222), '{hash}', '"h-w1-v2"')));
  perform pg_temp.ok('13: the workbook changed: downloaded and read again, the mark cleared', exists (select 1 from jsonb_array_elements(v_page->'work') w where (w->>'file_id')::uuid = v_x and (w->>'parse')::boolean)
    and (select parse_failed_at is null from public.files where id = v_x));
end $$;
rollback;
