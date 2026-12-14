-- The SharePoint sync, without Microsoft: what the function would send is sent here by hand, through the same entry
-- points and as the same role. Tickets, the clock, delta pages (new, changed, unchanged, renamed, moved, deleted),
-- the same result as the manual load of the same folder, a person's values surviving, removed files, the reading queue
-- and its daily limit, notifications and their dedupe, and who may call what. Invented names only. Rolls back.
\set ON_ERROR_STOP 0
begin;
create or replace function pg_temp.ok(p_name text, p_cond boolean) returns void language plpgsql as $$
begin raise notice '% %', case when coalesce(p_cond, false) then 'PASS' else 'FAIL' end, p_name; end $$;
create or replace function pg_temp.as_user(p uuid) returns void language plpgsql as $$
begin perform set_config('request.jwt.claim.sub', coalesce(p::text, ''), true); end $$;
create or replace function pg_temp.try_as(p_role text, p_user uuid, p_sql text) returns text language plpgsql as $$
declare v text;
begin
  perform set_config('request.jwt.claim.sub', coalesce(p_user::text, ''), true);
  execute format('set local role %I', p_role);
  begin
    execute p_sql into v;
  exception when insufficient_privilege then reset role; return 'DENIED';
  when others then reset role; return 'ERROR ' || sqlerrm;
  end;
  reset role; return coalesce(v, 'null');
end $$;
-- an error code, or OK
create or replace function pg_temp.err(p_sql text) returns text language plpgsql as $$
begin execute p_sql; return 'OK'; exception when others then return sqlerrm; end $$;
create or replace function net.http_post(url text, body jsonb default '{}', params jsonb default '{}', headers jsonb default '{}', timeout_milliseconds int default 1000)
returns bigint language sql as $$ select 1::bigint $$;
-- one item of a delta page, as the function sends it
create or replace function pg_temp.it(p_id text, p_name text, p_parent text, p_folder boolean default false, p_size bigint default null,
                                      p_hash text default null, p_deleted boolean default false, p_mod text default '2026-12-01T10:00:00Z') returns jsonb
language sql as $$ select jsonb_strip_nulls(jsonb_build_object('id', p_id, 'name', case when not p_deleted then p_name end, 'parent_id', p_parent,
  'folder', p_folder, 'deleted', p_deleted, 'size', p_size, 'modified', case when not p_folder and not p_deleted then p_mod end, 'hash', p_hash, 'etag', '"' || p_id || ',1"')) $$;
-- a run the function holds: started by the clock (or a person), its ticket opened
create or replace function pg_temp.open(p_proj uuid) returns uuid language plpgsql as $$
declare v_ticket uuid;
begin
  perform pg_temp.as_user(null);
  if not exists (select 1 from public.sync_runs where project_id = p_proj and status = 'running') then
    perform public.sync_start_inner(p_proj, 'sync', 'clock', null);
  end if;
  select ticket into v_ticket from public.sync_runs where project_id = p_proj and status = 'running';
  return (public.sync_ticket_open(v_ticket)->>'run_id')::uuid;
end $$;
-- what the function does with a page's work: every file fetched and stored, every workbook read
create temp table sheet_fixture (path text primary key, rows jsonb);
create or replace function pg_temp.work(p_run uuid, p_page jsonb) returns int language plpgsql as $$
declare w jsonb; v_n int := 0;
begin
  for w in select * from jsonb_array_elements(p_page->'work') loop
    if (w->>'upload')::boolean then perform public.sync_file_stored(p_run, (w->>'file_id')::uuid, coalesce((w->>'size')::bigint, 0)); end if;
    if (w->>'parse')::boolean then perform public.sync_sheet(p_run, (w->>'file_id')::uuid, coalesce((select rows from sheet_fixture where path = w->>'path'), '[]')); end if;
    v_n := v_n + 1;
  end loop;
  return v_n;
end $$;
-- a whole run of one page
create or replace function pg_temp.sync(p_proj uuid, p_items jsonb, p_delta text default 'delta-next', p_stats jsonb default '{"status":"ok"}') returns jsonb language plpgsql as $$
declare v_run uuid := pg_temp.open(p_proj); v_page jsonb;
begin
  perform public.sync_resolved(v_run, 'site-1', 'drive-1', 'F');
  v_page := public.sync_page(v_run, p_items);
  perform pg_temp.work(v_run, v_page);
  perform public.sync_page_done(v_run, null, p_delta);
  perform public.sync_finish(v_run, p_stats);
  return jsonb_build_object('run', v_run, 'page', v_page);
end $$;
-- everything the load produces, without ids or times: two loads of the same folder must give the same
create or replace function pg_temp.snap() returns jsonb language sql as $$ select jsonb_build_object(
  'files', (select jsonb_agg(jsonb_build_array(f.path, f.name, f.ext, f.folder, f.player_folder, f.kind, f.size, f.modified_at, p.full_name, f.removed_at is null,
                                              f.uploaded_at is not null, f.read_at is not null, f.rows_read, f.storage_path = f.project_id || '/' || f.id || '.' || coalesce(f.ext, 'bin')) order by f.path)
              from public.files f left join public.players p on p.id = f.player_id),
  'sheet_rows', (select jsonb_agg(jsonb_build_array(s.file_path, s.sheet, s.row_key, s.kind, s.data, p.full_name) order by s.file_path, s.sheet, s.row_key)
                   from public.sheet_rows s left join public.players p on p.id = s.player_id),
  'players', (select jsonb_agg(jsonb_build_array(p.full_name, p.first_name, p.last_name, p.name_check) order by p.full_name) from public.players p),
  'squad', (select jsonb_agg(jsonb_build_array(p.full_name, t.name, tp.status, tp.source) order by p.full_name, t.name)
              from public.team_players tp join public.players p on p.id = tp.player_id join public.teams t on t.id = tp.team_id),
  'aliases', (select jsonb_agg(a.alias order by a.alias) from public.player_aliases a),
  'unmatched', (select jsonb_agg(jsonb_build_array(u.source, u.name) order by u.source, u.name) from public.unmatched_names u),
  'contracts', (select jsonb_agg(jsonb_build_array(p.full_name, c.origin, c.signed, c.starts_on, c.ends_on, c.ends_text, c.monthly_agorot, c.pay_months, c.season_total_agorot) order by p.full_name)
                  from public.contracts c join public.players p on p.id = c.player_id),
  'claims', (select jsonb_agg(jsonb_build_array(p.full_name, cl.field, cl.source, cl.origin, cl.value) order by p.full_name, cl.field, cl.source, cl.origin)
               from public.contract_claims cl join public.contracts c on c.id = cl.contract_id join public.players p on p.id = c.player_id),
  'payments', (select jsonb_agg(jsonb_build_array(p.full_name, y.month, y.amount_agorot, y.source) order by p.full_name, y.month)
                 from public.payments y join public.players p on p.id = y.player_id),
  'review', (select jsonb_agg(jsonb_build_array(i.kind, i.severity, i.status, p.full_name, i.data - 'file_id') order by i.kind, p.full_name, i.data::text)
               from public.review_items i left join public.players p on p.id = i.player_id where i.status <> 'gone')) $$;
create temp table ids (k text primary key, id uuid);
grant all on ids to authenticated, service_role;

-- ───────── the people, and the folder ─────────
do $$
declare v_proj uuid; v_owner uuid;
begin
  select id into v_proj from public.projects where slug = 'hadera';
  perform public.setup_owner('owner1', 'Owner One');
  select id into v_owner from public.profiles where username = 'owner1';
  perform pg_temp.as_user(v_owner);
  insert into ids values ('proj', v_proj), ('owner', v_owner),
    ('admin', (public.admin_create_user('admin1', 'Admin One', 'admin')->>'id')::uuid),
    ('fin', (public.admin_create_user('fin1', 'Finance One', 'finance')->>'id')::uuid),
    ('coach', (public.admin_create_user('coach1', 'Coach One', 'coach', null, (select array_agg(id) from public.departments))->>'id')::uuid),
    ('view', (public.admin_create_user('view1', 'Viewer One', 'observer')->>'id')::uuid);
  insert into sheet_fixture values ('רשימות.xlsx', '[
    {"sheet":"נוער","kind":"roster","key":"012345678","roster":{"full_name":"דוגמה ראשון","team":"נוער","id_number":"012345678"},
     "data":{"full_name":"דוגמה ראשון","monthly":1500,"pay_months":10,"season_cost":15000,"end":"2027-06-30","signed":"כן"}},
    {"sheet":"נוער","kind":"roster","key":"023456789","roster":{"full_name":"דוגמה שני","team":"נוער","id_number":"023456789"},
     "data":{"full_name":"דוגמה שני","monthly":2000,"pay_months":10,"season_cost":20000,"signed":"לא"}},
    {"sheet":"שחקנים","kind":"player_pay","key":"012345678","roster":{"full_name":"דוגמה ראשון","team":"נוער","id_number":"012345678"},
     "data":{"full_name":"דוגמה ראשון","id_number":"012345678","monthly":1500,"pay_months":10,"season_cost":15000,"paid":{"2026-08":1500,"2026-09":1500}}}]');
end $$;

-- the folder "Hadera System" (item F) in the library (root R), as the manual load and the sync see it
create temp table fixture (id text, name text, parent text, folder boolean, size bigint, hash text, path text);
insert into fixture values
  ('R', 'root', null, true, null, null, null), ('F', 'Hadera System', 'R', true, null, null, null),
  ('Y', 'חוזי נוער', 'F', true, null, null, null), ('S', 'חוזי שחקנים בוגרים', 'F', true, null, null, null),
  ('P1', 'דוגמה ראשון', 'Y', true, null, null, null), ('P2', 'לא ידוע כלל', 'Y', true, null, null, null), ('P3', 'בוגר לדוגמה', 'S', true, null, null, null),
  ('x1', 'רשימות.xlsx', 'F', false, 50000, 'h-x1', 'רשימות.xlsx'),
  ('c1', 'הסכם.pdf', 'P1', false, 120000, 'h-c1', 'חוזי נוער/דוגמה ראשון/הסכם.pdf'),
  ('c2', 'הסכם.pdf', 'P2', false, 130000, 'h-c2', 'חוזי נוער/לא ידוע כלל/הסכם.pdf'),
  ('c3', 'טופס.pdf', 'P3', false, 0, 'h-c3', 'חוזי שחקנים בוגרים/בוגר לדוגמה/טופס.pdf'),
  ('o1', 'מכתב.docx', 'F', false, 900, 'h-o1', 'מכתב.docx'),
  -- not the club's folder, an Office lock file, a hidden file: the manual load leaves them out, so does the sync
  ('z1', 'אחר.pdf', 'R', false, 10, 'h-z1', null), ('z2', '~$רשימות.xlsx', 'F', false, 10, 'h-z2', null), ('z3', '.DS_Store', 'F', false, 10, 'h-z3', null);
create or replace function pg_temp.items() returns jsonb language sql as $$
  select jsonb_agg(pg_temp.it(id, name, parent, folder, size, hash) order by folder desc, id) from fixture $$;

-- ───────── the same folder, by hand ─────────
savepoint before_manual;
do $$
declare v_res jsonb; r jsonb; v_sheet jsonb;
begin
  perform pg_temp.as_user((select id from ids where k = 'owner'));
  v_res := public.files_register((select jsonb_agg(jsonb_build_object('path', path, 'size', size, 'modified', '2026-12-01T10:00:00.000Z')) from fixture where path is not null));
  for r in select * from jsonb_array_elements(v_res->'files') loop
    if (r->>'upload')::boolean then perform public.files_uploaded((r->>'id')::uuid); end if;
  end loop;
  for r in select * from jsonb_array_elements(v_res->'files') where value->>'kind' = 'sheet' loop
    v_sheet := (select rows from sheet_fixture where path = r->>'path');
    perform public.import_sheet_rows(r->>'path', v_sheet);
    perform public.files_sheet_read((r->>'id')::uuid, jsonb_array_length(v_sheet));
  end loop;
  perform public.files_link_players();
  perform public.contracts_build();
  perform public.payments_build();
  perform public.sync_run_finish((v_res->>'run_id')::uuid, '{}');
end $$;
select pg_temp.snap()::text as manual_snap \gset
rollback to savepoint before_manual;

-- ───────── the same folder, by the sync ─────────
do $$
declare v_proj uuid := (select id from ids where k = 'proj'); v_owner uuid := (select id from ids where k = 'owner'); v jsonb; v_run uuid; v_t uuid; v_txt text; v_page jsonb;
begin
  -- tickets
  perform pg_temp.as_user(v_owner);
  v := public.sync_request();
  perform pg_temp.ok('"sync now" starts a run with a ticket', v->>'status' = 'started' and (select ticket from public.sync_runs where id = (v->>'run_id')::uuid) is not null
    and (select trigger from public.sync_runs where id = (v->>'run_id')::uuid) = 'person');
  perform pg_temp.ok('a second "sync now" while one runs is refused', pg_temp.err('select public.sync_request()') = 'err.sync_busy');
  perform pg_temp.ok('"check the connection" waits for the run too', pg_temp.err('select public.sync_check()') = 'err.sync_busy');
  v_run := (v->>'run_id')::uuid;
  perform pg_temp.as_user(null);
  perform pg_temp.ok('a run not opened yet cannot report', pg_temp.err(format('select public.sync_page(%L, ''[]'')', v_run)) = 'err.ticket');
  select ticket into v_t from public.sync_runs where id = v_run;
  v := public.sync_ticket_open(v_t);
  perform pg_temp.ok('the ticket opens the run: the place to read, the teams and the season, never a key',
    (v->>'run_id')::uuid = v_run and v->'config'->>'folder' = 'Hadera System' and v->'config'->>'host' = 'haderafc.sharepoint.com'
    and v->'config'->>'library' = 'Documents' and jsonb_array_length(v->'teams') >= 5 and (v->>'season_start_year')::int = 2026
    and (v->>'budget_ms')::int = 100000 and v::text !~* 'secret|client_id|tenant');
  perform pg_temp.ok('a ticket is good once', pg_temp.err(format('select public.sync_ticket_open(%L)', v_t)) = 'err.ticket'
    and (select ticket from public.sync_runs where id = v_run) is null);
  -- the run that holds the folder
  perform public.sync_resolved(v_run, 'site-1', 'drive-1', 'F');
  v_page := public.sync_page(v_run, pg_temp.items());
  perform pg_temp.ok('the first page: the five files of the folder, nothing outside it, no lock file, no hidden file',
    (select count(*) from public.files) = 5 and not exists (select 1 from public.files where name in ('אחר.pdf', '~$רשימות.xlsx', '.DS_Store')));
  perform pg_temp.ok('paths are those of the manual load (walked up by id to the folder)',
    (select array_agg(path order by path) from public.files) = (select array_agg(path order by path) from fixture where path is not null));
  perform pg_temp.ok('every new file is to fetch, the workbook also to read', jsonb_array_length(v_page->'work') = 5
    and (select bool_and((w->>'upload')::boolean) from jsonb_array_elements(v_page->'work') w)
    and (select count(*) from jsonb_array_elements(v_page->'work') w where (w->>'parse')::boolean) = 1);
  perform pg_temp.ok('the store path is the manual load''s: <project>/<file id>.<ext>',
    (select bool_and(storage_path = project_id || '/' || id || '.' || ext and source = 'sharepoint' and sp_item_id is not null and uploaded_at is null) from public.files));
  perform pg_temp.ok('a file of 0 bytes is a file like any other', (select size from public.files where name = 'טופס.pdf') = 0
    and exists (select 1 from jsonb_array_elements(v_page->'work') w where w->>'path' like '%טופס.pdf' and (w->>'upload')::boolean));
  perform pg_temp.work(v_run, v_page);
  perform pg_temp.ok('stored files are marked, their bytes counted', (select count(*) from public.files where uploaded_at is not null) = 5
    and (select bytes_downloaded from public.sync_runs where id = v_run) = 50000 + 120000 + 130000 + 900);
  perform pg_temp.ok('the workbook''s rows went in through import_sheet_rows', (select count(*) from public.sheet_rows) = 3
    and (select rows_read from public.files where name = 'רשימות.xlsx') = 3);
  perform public.sync_page_done(v_run, null, 'delta-1');
  perform pg_temp.ok('the last page closes the round and keeps the delta link', (select delta_link from public.sync_state where project_id = v_proj) = 'delta-1'
    and (select next_link is null and round_id is null from public.sync_state where project_id = v_proj));
  perform public.sync_finish(v_run, '{"status":"ok","duration_ms":4200}');
  perform pg_temp.ok('a good run: connected, recorded with its counts', (select connection from public.sync_state where project_id = v_proj) = 'ok'
    and (select status = 'ok' and files_new = 5 and files_seen = 5 and duration_ms = 4200 and finished_at is not null from public.sync_runs where id = v_run));
  perform pg_temp.ok('a finished run takes no more reports', pg_temp.err(format('select public.sync_page(%L, ''[]'')', v_run)) = 'err.ticket');
end $$;
select pg_temp.snap()::text as sync_snap \gset
select pg_temp.ok('the same folder by the sync and by hand: the same files, sheets, players, contracts, payments and review list',
                  :'sync_snap'::jsonb = :'manual_snap'::jsonb);
select pg_temp.ok('(the same, part by part: files ' || ((:'sync_snap'::jsonb)->'files' = (:'manual_snap'::jsonb)->'files') || ', contracts '
                  || ((:'sync_snap'::jsonb)->'contracts' = (:'manual_snap'::jsonb)->'contracts') || ', payments ' || ((:'sync_snap'::jsonb)->'payments' = (:'manual_snap'::jsonb)->'payments')
                  || ', review ' || ((:'sync_snap'::jsonb)->'review' = (:'manual_snap'::jsonb)->'review') || ')',
                  (:'sync_snap'::jsonb)->'players' = (:'manual_snap'::jsonb)->'players' and (:'sync_snap'::jsonb)->'claims' = (:'manual_snap'::jsonb)->'claims');
select pg_temp.ok('the snapshot is not empty: players, a contract with a monthly sum, two payments, an unknown folder',
                  jsonb_array_length((:'sync_snap'::jsonb)->'players') = 3 and jsonb_array_length((:'sync_snap'::jsonb)->'payments') = 2
                  and jsonb_array_length((:'sync_snap'::jsonb)->'unmatched') = 1);

-- ───────── changes, moves, removals, a person's values ─────────
do $$
declare v_proj uuid := (select id from ids where k = 'proj'); v_owner uuid := (select id from ids where k = 'owner'); v jsonb; v_c1 uuid; v_p1 uuid; v_contract uuid;
  v_x1 uuid; v_c2 uuid; v_n int; v_pay uuid; v_item uuid;
begin
  select id, player_id into v_c1, v_p1 from public.files where sp_item_id = 'c1';
  select id into v_x1 from public.files where sp_item_id = 'x1';
  select id into v_contract from public.contracts where player_id = v_p1;
  -- a person's values
  perform pg_temp.as_user(v_owner);
  perform public.contract_update(v_contract, '{"monthly_agorot": 180000}');
  v_pay := public.payment_add(v_p1, '2026-10-01', 150000, '2026-10-05', 'בהעברה');
  update public.review_items set status = 'open' where false;
  select id into v_item from public.review_items where status = 'open' order by kind limit 1;
  if v_item is not null then perform public.review_decide(v_item, 'dismiss', null, 'לא רלוונטי'); end if;

  v := pg_temp.sync(v_proj, '[]', 'delta-2');
  perform pg_temp.ok('nothing changed: an empty page, no work, nothing rebuilt', jsonb_array_length(v->'page'->'work') = 0
    and (select files_seen = 0 and files_new = 0 and files_changed = 0 and status = 'ok' from public.sync_runs where id = (v->>'run')::uuid));

  -- the same items again (the feed may repeat): unchanged
  v := pg_temp.sync(v_proj, pg_temp.items(), 'delta-3');
  perform pg_temp.ok('the same items again: nothing to fetch, nothing counted as changed', jsonb_array_length(v->'page'->'work') = 0
    and (select files_seen = 5 and files_changed = 0 and files_new = 0 from public.sync_runs where id = (v->>'run')::uuid));

  -- the workbook changes: the sheet says 2,500 a month now
  update sheet_fixture set rows = jsonb_set(rows, '{0,data,monthly}', '2500');
  v := pg_temp.sync(v_proj, jsonb_build_array(pg_temp.it('x1', 'רשימות.xlsx', 'F', false, 51000, 'h-x1-b', false, '2026-12-05T10:00:00Z')), 'delta-4');
  perform pg_temp.ok('a changed workbook (its hash) is fetched and read again', (select files_changed = 1 and files_uploaded = 1 and sheets_read = 1 from public.sync_runs where id = (v->>'run')::uuid)
    and (select size = 51000 and sp_hash = 'h-x1-b' and uploaded_at is not null from public.files where id = v_x1));
  perform pg_temp.ok('the same row, keyed by the same path', (select count(*) from public.files where path = 'רשימות.xlsx') = 1 and (select id from public.files where path = 'רשימות.xlsx') = v_x1);
  perform pg_temp.ok('a person''s monthly sum survives the new sheet', (select monthly_agorot from public.contracts where id = v_contract) = 180000
    and exists (select 1 from public.contract_claims where contract_id = v_contract and source = 'sheet' and value = '2500'));
  perform pg_temp.ok('a payment typed in survives', exists (select 1 from public.payments where id = v_pay and source = 'manual'));
  perform pg_temp.ok('a review decision survives the rebuild', v_item is null or (select status from public.review_items where id = v_item) in ('dismissed', 'gone'));

  -- renamed in the same folder: the same row goes along, nothing fetched again, no new reading
  insert into public.doc_reads (project_id, file_id, status, file_modified_at) values (v_proj, v_c1, 'done', (select modified_at from public.files where id = v_c1))
  on conflict (file_id) do update set status = 'done', run_id = null, file_modified_at = excluded.file_modified_at;
  perform pg_temp.ok('the first sync sent its three new contracts to the reader (within the limit)', (select count(*) from public.sync_read_log) = 3);
  v := pg_temp.sync(v_proj, jsonb_build_array(pg_temp.it('c1', 'הסכם חתום.pdf', 'P1', false, 120000, 'h-c1')), 'delta-5');
  perform pg_temp.ok('a renamed file keeps its row, its stored copy and its player', (select path = 'חוזי נוער/דוגמה ראשון/הסכם חתום.pdf' and player_id = v_p1 and uploaded_at is not null from public.files where id = v_c1)
    and jsonb_array_length(v->'page'->'work') = 0 and (select files_moved from public.sync_runs where id = (v->>'run')::uuid) = 1);
  perform pg_temp.ok('a rename asks for no new reading', (select sync_read_wanted_at is null from public.files where id = v_c1));

  -- moved to another player's folder: same row, the player follows the folder
  insert into public.contract_claims (contract_id, field, source, origin, value, confidence, file_id) values (v_contract, 'ends_on', 'document', 'x', '2028-06-30', 'high', v_c1);
  v := pg_temp.sync(v_proj, jsonb_build_array(pg_temp.it('P4', 'דוגמה שני', 'Y', true), pg_temp.it('c1', 'הסכם חתום.pdf', 'P4', false, 120000, 'h-c1')), 'delta-6');
  perform pg_temp.ok('moved to another player''s folder: the same row, now his', (select path = 'חוזי נוער/דוגמה שני/הסכם חתום.pdf' and player_id = (select id from public.players where name_key = public.name_key('דוגמה שני')) from public.files where id = v_c1));
  perform pg_temp.ok('what the file said for the first player no longer speaks for him', not exists (select 1 from public.contract_claims where file_id = v_c1 and contract_id = v_contract));

  -- a folder renamed: the paths below it follow (the feed sends the folder only)
  v := pg_temp.sync(v_proj, jsonb_build_array(pg_temp.it('Y', 'חוזי נוער 2026', 'F', true)), 'delta-7');
  perform pg_temp.ok('a renamed folder renames the paths of its files', (select count(*) from public.files where path like 'חוזי נוער 2026/%' and removed_at is null) = 2
    and not exists (select 1 from public.files where path like 'חוזי נוער/%' and removed_at is null));

  -- deleted: removed, never deleted
  select id into v_c2 from public.files where sp_item_id = 'c2';
  v := pg_temp.sync(v_proj, jsonb_build_array(pg_temp.it('c2', null, null, false, null, null, true)), 'delta-8');
  perform pg_temp.ok('a deleted file is marked removed, the row stays', (select removed_at is not null from public.files where id = v_c2)
    and (select files_removed from public.sync_runs where id = (v->>'run')::uuid) = 1);
  -- moved out of the club's folder: removed as well
  v := pg_temp.sync(v_proj, jsonb_build_array(pg_temp.it('o1', 'מכתב.docx', 'R', false, 900, 'h-o1')), 'delta-9');
  perform pg_temp.ok('a file moved out of the folder is removed', (select removed_at is not null from public.files where sp_item_id = 'o1'));
  -- and back: the same row returns
  v := pg_temp.sync(v_proj, jsonb_build_array(pg_temp.it('o1', 'מכתב.docx', 'F', false, 900, 'h-o1')), 'delta-10');
  perform pg_temp.ok('a file that comes back gets its own row back, without fetching it again',
    (select removed_at is null from public.files where sp_item_id = 'o1') and (select count(*) from public.files where sp_item_id = 'o1') = 1 and jsonb_array_length(v->'page'->'work') = 0);
  -- a deleted folder takes its files along
  v := pg_temp.sync(v_proj, jsonb_build_array(pg_temp.it('S', null, null, true, null, null, true)), 'delta-11');
  perform pg_temp.ok('a deleted folder removes the files below it', (select removed_at is not null from public.files where sp_item_id = 'c3'));

  -- 410: everything again from scratch; what is not seen in the full round has left
  v := jsonb_build_object('run', pg_temp.open(v_proj));
  perform public.sync_resolved((v->>'run')::uuid, 'site-1', 'drive-1', 'F');
  perform public.sync_resync((v->>'run')::uuid);
  perform pg_temp.ok('410: the delta link is dropped, a full round starts', (select delta_link is null and next_link is null from public.sync_state where project_id = v_proj));
  perform pg_temp.work((v->>'run')::uuid, public.sync_page((v->>'run')::uuid, jsonb_build_array(pg_temp.it('R', 'root', null, true), pg_temp.it('F', 'Hadera System', 'R', true),
     pg_temp.it('x1', 'רשימות.xlsx', 'F', false, 51000, 'h-x1-b', false, '2026-12-05T10:00:00Z'))));
  perform public.sync_page_done((v->>'run')::uuid, 'next-page-1', null);
  perform pg_temp.ok('a round under way keeps where it is: the next link', (select next_link from public.sync_state where project_id = v_proj) = 'next-page-1');
  perform pg_temp.work((v->>'run')::uuid, public.sync_page((v->>'run')::uuid, jsonb_build_array(pg_temp.it('o1', 'מכתב.docx', 'F', false, 900, 'h-o1'))));
  perform public.sync_page_done((v->>'run')::uuid, null, 'delta-12');
  perform public.sync_finish((v->>'run')::uuid, '{"status":"ok"}');
  perform pg_temp.ok('after the full round only what was seen is in the folder', (select count(*) from public.files where removed_at is null) = 2
    and (select removed_at is not null from public.files where id = v_c1) and (select resyncs from public.sync_runs where id = (v->>'run')::uuid) = 1);

  -- a full round that sees nothing where there were files: a wrong setting, not a club that deleted everything
  v := jsonb_build_object('run', pg_temp.open(v_proj));
  perform public.sync_resolved((v->>'run')::uuid, 'site-1', 'drive-1', 'F');
  perform public.sync_resync((v->>'run')::uuid);
  perform public.sync_page((v->>'run')::uuid, '[]');
  perform pg_temp.ok('an empty full round removes nothing', pg_temp.err(format('select public.sync_page_done(%L, null, ''delta-x'')', v->>'run')) = 'err.sync_folder_empty'
    and (select count(*) from public.files where removed_at is null) = 2);
  perform public.sync_finish((v->>'run')::uuid, '{"status":"failed","error_code":"err.sync_folder_empty"}');

  -- many files gone at once: nothing is removed until the owner of the database allows one such round
  insert into public.files (project_id, path, name, kind, folder, size, modified_at, uploaded_at, storage_path)
  select v_proj, 'extra/guard-' || g || '.pdf', 'guard-' || g || '.pdf', 'other', 'extra', 10, now(), now(), 'x/guard-' || g from generate_series(1, 30) g;
  v := jsonb_build_object('run', pg_temp.open(v_proj));
  perform public.sync_resolved((v->>'run')::uuid, 'site-1', 'drive-1', 'F');
  perform public.sync_resync((v->>'run')::uuid);
  perform public.sync_page((v->>'run')::uuid, '[]');
  update public.files set sync_round = (select round_id from public.sync_state where project_id = v_proj) where project_id = v_proj and path like 'extra/guard-%' and path < 'extra/guard-2';
  perform pg_temp.ok('a round that would remove most files stops and removes nothing',
    pg_temp.err(format('select public.sync_page_done(%L, null, ''delta-y'')', v->>'run')) = 'err.sync_many_removed'
    and (select count(*) from public.files where project_id = v_proj and path like 'extra/guard-%' and removed_at is null) = 30
    and (select delta_link is distinct from 'delta-y' from public.sync_state where project_id = v_proj));
  update public.system_config set value = 'yes' where key = 'sync_allow_mass_removal';
  perform public.sync_page_done((v->>'run')::uuid, null, 'delta-y');
  perform pg_temp.ok('once allowed, that one round removes them, and the permission is used up',
    (select count(*) from public.files where project_id = v_proj and path like 'extra/guard-%' and removed_at is null) < 30
    and (select value from public.system_config where key = 'sync_allow_mass_removal') = 'no');
  perform public.sync_finish((v->>'run')::uuid, '{"status":"ok"}');
end $$;

-- ───────── the reading queue and its daily limit; the notifications ─────────
do $$
declare v_proj uuid := (select id from ids where k = 'proj'); v jsonb; v_items jsonb; v_run uuid; i int; v_n int;
begin
  -- the next day (the three of the first sync were yesterday's): twelve new contracts at once
  update public.sync_read_log set day = day - 1;
  select jsonb_agg(pg_temp.it('n' || g, 'חוזה ' || g || '.pdf', 'P9', false, 1000 + g, 'h-n' || g)) into v_items from generate_series(1, 12) g;
  v := pg_temp.sync(v_proj, jsonb_build_array(pg_temp.it('Y2', 'חוזי ילדים', 'F', true), pg_temp.it('P9', 'דוגמה שני', 'Y2', true)) || v_items, 'delta-20');
  v_run := (v->>'run')::uuid;
  perform pg_temp.ok('twelve new contracts, ten read today (the limit), two wait', (select contracts_queued = 10 and contracts_waiting = 2 from public.sync_runs where id = v_run));
  perform pg_temp.ok('they went to the existing reader: an active reading run with ten files',
    (select count(*) from public.doc_reads d join public.doc_runs r on r.id = d.run_id where r.status = 'active' and r.mode = 'read' and d.file_id in (select id from public.files where sp_item_id like 'n%')) = 10);
  perform pg_temp.ok('the reader was started (a file reading, its ticket out)', (select count(*) from public.doc_reads where status = 'reading') >= 1);
  perform pg_temp.ok('today''s count is ten', (select count(*) from public.sync_read_log where project_id = v_proj and day = (now() at time zone 'Asia/Jerusalem')::date) = 10);
  perform pg_temp.ok('owners and admins hear of the changes, with how many wait', (select count(*) from public.notifications where type = 'sync.changes' and dedupe_key = 'sync.changes:' || v_run) = 2
    and (select (data->>'n')::int = 12 and (data->>'waiting')::int = 2 from public.notifications where type = 'sync.changes' and dedupe_key = 'sync.changes:' || v_run limit 1));
  perform pg_temp.ok('finance, a coach and a viewer do not', not exists (select 1 from public.notifications n where n.type like 'sync.%'
    and n.user_id in (select id from ids where k in ('fin', 'coach', 'view'))));
  perform pg_temp.ok('push messages for it carry no words: type and route only', not exists (select 1 from public.push_outbox where type = 'sync.changes' and route <> '/sync'));
  -- the same day: nothing more is read by itself
  v := pg_temp.sync(v_proj, jsonb_build_array(pg_temp.it('n13', 'חוזה 13.pdf', 'P9', false, 2000, 'h-n13')), 'delta-21');
  perform pg_temp.ok('the same day, above the limit: nothing more is sent, three wait', (select contracts_queued = 0 and contracts_waiting = 3 from public.sync_runs where id = (v->>'run')::uuid));
  -- the owner allows more
  perform pg_temp.as_user((select id from ids where k = 'owner'));
  perform public.sync_settings_set('{"auto_read_per_day": 12}');
  v := pg_temp.sync(v_proj, '[]', 'delta-22');
  perform pg_temp.ok('a higher limit sends the next two, oldest first', (select contracts_queued = 2 and contracts_waiting = 1 from public.sync_runs where id = (v->>'run')::uuid)
    and (select sync_read_wanted_at is not null from public.files where sp_item_id = 'n13'));
  perform pg_temp.ok('no changes, no notification', not exists (select 1 from public.notifications where dedupe_key = 'sync.changes:' || (v->>'run')));
  -- a file read and not changed since is not sent again
  update public.doc_reads set status = 'done', run_id = null, file_modified_at = (select modified_at from public.files f where f.id = doc_reads.file_id)
   where file_id in (select id from public.files where sp_item_id like 'n%');
  v := pg_temp.sync(v_proj, (select jsonb_agg(pg_temp.it('n' || g, 'חוזה ' || g || '.pdf', 'P9', false, 1000 + g, 'h-n' || g)) from generate_series(1, 3) g), 'delta-23');
  perform pg_temp.ok('a contract read and unchanged is not read again', (select contracts_queued from public.sync_runs where id = (v->>'run')::uuid) = 0
    and jsonb_array_length(v->'page'->'work') = 0);
  -- a changed contract is wanted again
  v := pg_temp.sync(v_proj, jsonb_build_array(pg_temp.it('n1', 'חוזה 1.pdf', 'P9', false, 5000, 'h-n1-b', false, '2026-12-10T10:00:00Z')), 'delta-24');
  perform pg_temp.ok('a changed contract is fetched again and wanted for reading', (select files_changed from public.sync_runs where id = (v->>'run')::uuid) = 1
    and ((select sync_read_wanted_at is not null from public.files where sp_item_id = 'n1') or (select contracts_queued from public.sync_runs where id = (v->>'run')::uuid) = 1));

  -- failures: three in a row tell owners and admins once
  for i in 1..4 loop
    v_run := pg_temp.open(v_proj);
    perform public.sync_finish(v_run, '{"status":"failed","error_code":"err.sync_auth","graph_code":"AADSTS7000215"}');
  end loop;
  perform pg_temp.ok('two failures say nothing; the third tells owners and admins; the fourth does not repeat it',
    (select count(*) from public.notifications where type = 'sync.error') = 2 and (select fail_streak from public.sync_state where project_id = v_proj) = 4);
  perform pg_temp.ok('the failure keeps a short code and the Microsoft code, nothing else', (select last_error_code = 'err.sync_auth' and last_graph_code = 'AADSTS7000215' and connection = 'error'
    from public.sync_state where project_id = v_proj) and (select data from public.notifications where type = 'sync.error' limit 1) ?& array['code', 'graph']);
  v_run := pg_temp.open(v_proj);
  perform public.sync_finish(v_run, '{"status":"failed","error_code":"some long text with a token abc","graph_code":"<b>x y</b>"}');
  perform pg_temp.ok('a code that is not a code is stored as err.sync_unknown, a strange Microsoft code not at all',
    (select error_code = 'err.sync_unknown' and graph_code is null from public.sync_runs where id = v_run));
  v_run := pg_temp.open(v_proj);
  perform public.sync_finish(v_run, '{"status":"ok"}');
  perform pg_temp.ok('a good run resets the count', (select fail_streak = 0 and not error_notified and connection = 'ok' from public.sync_state where project_id = v_proj));
  for i in 1..3 loop v_run := pg_temp.open(v_proj); perform public.sync_finish(v_run, '{"status":"failed","error_code":"err.sync_network"}'); end loop;
  perform pg_temp.ok('three new failures after a good run tell again, once', (select count(*) from public.notifications where type = 'sync.error') = 4);

  -- not set up: no failure, no notification, the missing names (never values)
  v_run := pg_temp.open(v_proj);
  perform public.sync_finish(v_run, '{"status":"failed","error_code":"err.sync_not_set_up","missing":["secret","tenant","Bearer xyz"]}');
  perform pg_temp.ok('"not set up yet" is not a failure: no notification, the names of what is missing', (select status from public.sync_runs where id = v_run) = 'not_set_up'
    and (select connection = 'not_configured' and missing = array['tenant', 'secret'] and fail_streak = 3 from public.sync_state where project_id = v_proj)
    and (select count(*) from public.notifications where type = 'sync.error') = 4);

  -- a check: the steps are kept, nothing is built
  perform public.sync_start_inner(v_proj, 'check', 'person', null);
  v_run := (public.sync_ticket_open((select ticket from public.sync_runs where project_id = v_proj and status = 'running'))->>'run_id')::uuid;
  perform public.sync_finish(v_run, '{"status":"ok","steps":[{"step":"token","ok":true},{"step":"site","ok":true},{"step":"folder","ok":true}]}');
  perform pg_temp.ok('a check keeps its three steps and connects', (select jsonb_array_length(last_check) = 3 and connection = 'ok' and not_set_up_at is null from public.sync_state where project_id = v_proj));
end $$;

-- ───────── the clock ─────────
do $$
declare v_proj uuid := (select id from ids where k = 'proj'); v text; v_run uuid;
begin
  perform pg_temp.as_user(null);
  update public.sync_runs set started_at = now() - interval '1 minute' where project_id = v_proj and mode = 'sync' and trigger <> 'files';
  perform pg_temp.ok('the clock starts nothing by itself until it is switched on', public.sync_tick_inner(v_proj) = 'off' and (select value from public.system_config where key = 'sync_auto') = 'off');
  update public.system_config set value = 'on' where key = 'sync_auto';
  perform pg_temp.ok('the clock waits sync_every_minutes after the last sync', public.sync_tick_inner(v_proj) = 'waiting');
  update public.sync_runs set started_at = started_at - interval '16 minutes' where project_id = v_proj;
  v := public.sync_tick_inner(v_proj);
  perform pg_temp.ok('after 15 minutes the clock starts a run', v = 'started' and (select trigger from public.sync_runs where status = 'running') = 'clock');
  perform pg_temp.ok('while it runs the clock starts nothing', public.sync_tick_inner(v_proj) = 'running');
  update public.sync_runs set last_beat_at = now() - interval '11 minutes', started_at = now() - interval '11 minutes' where status = 'running';
  v := public.sync_tick_inner(v_proj);
  perform pg_temp.ok('a run silent for 10 minutes is closed as failed (timeout)',
    exists (select 1 from public.sync_runs where error_code = 'err.sync_timeout' and status = 'failed') and not exists (select 1 from public.sync_runs where status = 'running'));
  update public.sync_runs set started_at = started_at - interval '16 minutes' where project_id = v_proj;
  perform pg_temp.ok('and the next run starts when it is due', public.sync_tick_inner(v_proj) = 'started');
  -- not set up in the last hour: the clock leaves it alone
  v_run := (public.sync_ticket_open((select ticket from public.sync_runs where status = 'running'))->>'run_id')::uuid;
  perform public.sync_finish(v_run, '{"status":"failed","error_code":"err.sync_not_set_up","missing":["client"]}');
  update public.sync_runs set started_at = now() - interval '30 minutes' where id = v_run;
  perform pg_temp.ok('"not set up" an hour ago or less: the clock waits', public.sync_tick_inner(v_proj) = 'waiting');
  update public.sync_state set not_set_up_at = now() - interval '61 minutes' where project_id = v_proj;
  perform pg_temp.ok('after the hour it tries again', public.sync_tick_inner(v_proj) = 'started');
  -- a run that stopped at its time budget: the next look continues at once
  v_run := (public.sync_ticket_open((select ticket from public.sync_runs where status = 'running'))->>'run_id')::uuid;
  perform public.sync_finish(v_run, '{"status":"partial"}');
  perform pg_temp.ok('a run that stopped at its time budget continues at the next look', public.sync_tick_inner(v_proj) = 'started');
  v_run := (public.sync_ticket_open((select ticket from public.sync_runs where status = 'running'))->>'run_id')::uuid;
  perform public.sync_finish(v_run, '{"status":"ok"}');
  -- an expired ticket
  update public.sync_runs set started_at = now() - interval '1 hour' where project_id = v_proj;
  perform public.sync_tick_inner(v_proj);
  update public.sync_runs set ticket_expires_at = now() - interval '1 second' where status = 'running';
  perform pg_temp.ok('an expired ticket opens nothing', pg_temp.err(format('select public.sync_ticket_open(%L)', (select ticket from public.sync_runs where status = 'running'))) = 'err.ticket');
  update public.sync_runs set status = 'failed', finished_at = now() where status = 'running';
  -- the owner's own rhythm
  update public.system_config set value = '60' where key = 'sync_every_minutes';
  update public.sync_runs set started_at = now() - interval '20 minutes' where id = (select id from public.sync_runs where project_id = v_proj and mode = 'sync' order by started_at desc limit 1);
  update public.sync_runs set started_at = now() - interval '2 hours' where project_id = v_proj and started_at > now() - interval '19 minutes';
  perform pg_temp.ok('every 60 minutes: 20 minutes after the last one it waits', public.sync_tick_inner(v_proj) = 'waiting');
  perform pg_temp.ok('the clock is scheduled every 5 minutes', (select schedule from cron.job where jobname = 'sync_tick') = '*/5 * * * *');
end $$;

-- ───────── who may do what ─────────
do $$
declare v_proj uuid := (select id from ids where k = 'proj'); v_owner uuid := (select id from ids where k = 'owner'); v_admin uuid := (select id from ids where k = 'admin');
  v_fin uuid := (select id from ids where k = 'fin'); v_coach uuid := (select id from ids where k = 'coach'); v_view uuid := (select id from ids where k = 'view'); v text; u uuid;
begin
  v := pg_temp.try_as('authenticated', v_owner, 'select public.sync_status()::text');
  perform pg_temp.ok('the owner sees the state, the settings, the runs and the next run', (v::jsonb)->'settings'->>'folder' = 'Hadera System'
    and jsonb_array_length((v::jsonb)->'runs') > 5 and (v::jsonb) ? 'next_run_at' and ((v::jsonb)->>'can_edit')::boolean and v !~ 'delta-|next-page|drive-1');
  perform pg_temp.ok('an admin sees it too', pg_temp.try_as('authenticated', v_admin, 'select public.sync_status()->>''connection''') in ('ok', 'error', 'not_configured'));
  foreach u in array array[v_fin, v_coach, v_view] loop
    perform pg_temp.ok('finance, coach, viewer: no sync screen (' || (select k from ids where id = u) || ')',
      pg_temp.try_as('authenticated', u, 'select public.sync_status()::text') = 'ERROR err.not_allowed'
      and pg_temp.try_as('authenticated', u, 'select public.sync_request()::text') = 'ERROR err.admin_only'
      and pg_temp.try_as('authenticated', u, 'select public.sync_check()::text') = 'ERROR err.admin_only'
      and pg_temp.try_as('authenticated', u, 'select public.sync_settings_set(''{"every_minutes":30}'')::text') = 'ERROR err.admin_only');
  end loop;
  perform pg_temp.ok('signed out: nothing of the sync', pg_temp.try_as('anon', null, 'select public.sync_status()::text') = 'DENIED'
    and pg_temp.try_as('anon', null, 'select public.sync_request()::text') = 'DENIED' and pg_temp.try_as('anon', null, 'select count(*) from public.sync_runs') = 'DENIED');
  perform pg_temp.ok('a signed-in user cannot call what only the function calls', pg_temp.try_as('authenticated', v_owner, format('select public.sync_ticket_open(%L)::text', gen_random_uuid())) = 'DENIED'
    and pg_temp.try_as('authenticated', v_owner, format('select public.sync_page(%L, ''[]'')::text', gen_random_uuid())) = 'DENIED'
    and pg_temp.try_as('authenticated', v_owner, format('select public.sync_finish(%L, ''{}'')::text', gen_random_uuid())) = 'DENIED'
    and pg_temp.try_as('authenticated', v_owner, format('select public.sync_sheet(%L, %L, ''[]'')::text', gen_random_uuid(), gen_random_uuid())) = 'DENIED');
  perform pg_temp.ok('the function (service role) can open a ticket; a wrong one is refused', pg_temp.try_as('service_role', null, format('select public.sync_ticket_open(%L)::text', gen_random_uuid())) = 'ERROR err.ticket');
  perform pg_temp.ok('the clock and the helpers: nobody from outside, not even the service role',
    pg_temp.try_as('service_role', null, 'select public.sync_tick()::text') = 'DENIED' and pg_temp.try_as('authenticated', v_owner, 'select public.sync_tick()::text') = 'DENIED'
    and pg_temp.try_as('service_role', null, format('select public.sync_start_inner(%L, ''sync'', ''clock'', null)::text', v_proj)) = 'DENIED'
    and pg_temp.try_as('authenticated', v_owner, format('select public.files_link_players_inner(%L)::text', v_proj)) = 'DENIED');
  perform pg_temp.ok('system settings are never read directly by a signed-in user', pg_temp.try_as('authenticated', v_owner, 'select count(*) from public.system_config') = 'DENIED');
  perform pg_temp.ok('a run''s ticket and the delta link are not readable', pg_temp.try_as('authenticated', v_owner, 'select count(ticket) from public.sync_runs') = 'DENIED'
    and pg_temp.try_as('authenticated', v_owner, 'select count(delta_link) from public.sync_state') = 'DENIED'
    and pg_temp.try_as('authenticated', v_owner, 'select count(status) from public.sync_runs')::int > 0);
  perform pg_temp.ok('the items of the library are not readable', pg_temp.try_as('authenticated', v_owner, 'select count(*) from public.sync_items') = 'DENIED'
    and pg_temp.try_as('authenticated', v_owner, 'select count(*) from public.sync_read_log') = 'DENIED');
  -- settings
  perform pg_temp.as_user(v_owner);
  perform pg_temp.ok('settings are checked: 2 minutes, a bad host, an empty folder', pg_temp.err('select public.sync_settings_set(''{"every_minutes":2}'')') = 'err.sync_every_invalid'
    and pg_temp.err('select public.sync_settings_set(''{"host":"not a host"}'')') = 'err.sync_host_invalid'
    and pg_temp.err('select public.sync_settings_set(''{"folder":""}'')') = 'err.sync_folder_invalid'
    and pg_temp.err('select public.sync_settings_set(''{"secret":"x"}'')') = 'err.value_invalid');
  perform public.sync_settings_set('{"folder":"Hadera System 2027","every_minutes":30}');
  perform pg_temp.ok('a new folder: a full round next, and the manual load follows the same folder',
    (select drive_id is null and delta_link is null from public.sync_state where project_id = v_proj)
    and (select sharepoint_root from public.projects where id = v_proj) = 'Hadera System 2027' and public.doc_config('sync_every_minutes') = '30');
  perform pg_temp.ok('the change is in the audit log', exists (select 1 from public.audit_log where action = 'sync.settings'));
end $$;
rollback;
