-- The system's own workbooks (stage 9c), without Microsoft: what the function would send is sent here by hand, through
-- the same entry points and as the same role. The switch (off by default), the content of each workbook against the
-- screens' functions (rows, values, totals, exact dates), the three-way comparison in every case in both modes, the
-- review kinds and their decisions, rights, privacy, the sub-folder left out of the read sync and of the manual load,
-- settings, idempotence. Invented names only. Rolls back.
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
create or replace function pg_temp.err(p_sql text) returns text language plpgsql as $$
begin execute p_sql; return 'OK'; exception when others then return sqlerrm; end $$;
create or replace function net.http_post(url text, body jsonb default '{}', params jsonb default '{}', headers jsonb default '{}', timeout_milliseconds int default 1000)
returns bigint language sql as $$ select 1::bigint $$;
-- a run the function holds (started by the clock, its ticket opened), as the function would see it
create or replace function pg_temp.open(p_proj uuid) returns uuid language plpgsql as $$
declare v_ticket uuid; v_user text := current_setting('request.jwt.claim.sub', true); v_run uuid;
begin
  perform pg_temp.as_user(null);
  perform public.sync_start_inner(p_proj, 'sync', 'clock', null);
  select ticket into v_ticket from public.sync_runs where project_id = p_proj and status = 'running';
  v_run := (public.sync_ticket_open(v_ticket)->>'run_id')::uuid;
  perform set_config('request.jwt.claim.sub', coalesce(v_user, ''), true);
  return v_run;
end $$;
create or replace function pg_temp.finish(p_run uuid) returns void language plpgsql as $$
begin perform public.sync_finish(p_run, '{"status":"ok"}'); end $$;
-- the function writes every workbook the database plans (SharePoint answers with an item id and an eTag)
create or replace function pg_temp.write_all(p_run uuid) returns int language plpgsql as $$
declare x jsonb; v_n int := 0;
begin
  for x in select * from jsonb_array_elements(public.workbook_plan(p_run)) loop
    perform public.workbook_written(p_run, x->>'key', coalesce(x->>'item_id', 'item:' || (x->>'key')), '"e' || md5(random()::text) || '"', x->>'hash');
    v_n := v_n + 1;
  end loop;
  return v_n;
end $$;
-- a whole round of the write step: start, (reads), plan and write, finish
-- (as the function: nobody signed in)
create or replace function pg_temp.round(p_proj uuid) returns int language plpgsql as $$
declare v_run uuid := pg_temp.open(p_proj); v_n int; v_user text := current_setting('request.jwt.claim.sub', true);
begin
  perform pg_temp.as_user(null);
  perform public.workbook_start(v_run);
  v_n := pg_temp.write_all(v_run);
  perform pg_temp.finish(v_run);
  perform set_config('request.jwt.claim.sub', coalesce(v_user, ''), true);
  return v_n;
end $$;
-- what the reader gives for a workbook as it was written (nobody changed it)
create or replace function pg_temp.back(p_proj uuid, p_key text) returns jsonb language sql as $$
  select jsonb_build_object('problems', '[]'::jsonb, 'rows', (select jsonb_agg(jsonb_build_object('id', i, 'cells', coalesce(w.snapshot->'e'->i, '{}') || coalesce(w.snapshot->'o'->i, '{}'), 'bad', '{}'::jsonb) order by o)
                                                             from jsonb_array_elements_text(w.snapshot->'ids') with ordinality x(i, o)))
    from public.workbooks w where w.project_id = p_proj and w.key = p_key $$;
create or replace function pg_temp.cell(p jsonb, p_id uuid, p_key text, p_val text) returns jsonb language sql as $$
  select jsonb_set(p, '{rows}', (select jsonb_agg(case when r->>'id' = p_id::text then jsonb_set(r, array['cells', p_key], coalesce(to_jsonb(p_val), 'null'::jsonb)) else r end order by o)
                                   from jsonb_array_elements(p->'rows') with ordinality x(r, o))) $$;
create or replace function pg_temp.bad(p jsonb, p_id uuid, p_key text, p_raw text) returns jsonb language sql as $$
  select jsonb_set(p, '{rows}', (select jsonb_agg(case when r->>'id' = p_id::text then jsonb_set(jsonb_set(r, array['cells', p_key], 'null'), array['bad', p_key], to_jsonb(p_raw)) else r end order by o)
                                   from jsonb_array_elements(p->'rows') with ordinality x(r, o))) $$;
-- one read back in its own run: the function read the file (its eTag changed) and hands it over
create or replace function pg_temp.read(p_proj uuid, p_key text, p_read jsonb, p_by text default 'דנה כספים', p_write boolean default false) returns jsonb language plpgsql as $$
declare v_run uuid := pg_temp.open(p_proj); v jsonb; v_user text := current_setting('request.jwt.claim.sub', true);
begin
  perform pg_temp.as_user(null);
  perform public.workbook_start(v_run);
  v := public.workbook_read(v_run, p_key, '"r' || md5(random()::text) || '"', p_by, '2026-12-14T09:30:00Z', p_read);
  if p_write then perform pg_temp.write_all(v_run); end if;
  perform pg_temp.finish(v_run);
  perform set_config('request.jwt.claim.sub', coalesce(v_user, ''), true);
  return v;
end $$;
create or replace function pg_temp.edits(p_key text, p_status text default 'pending') returns setof public.workbook_edits language sql as $$
  select e.* from public.workbook_edits e join public.workbooks w on w.id = e.workbook_id where w.key = p_key and e.status = p_status order by e.created_at $$;
create or replace function pg_temp.item(p_edit uuid) returns public.review_items language sql as $$
  select * from public.review_items where fingerprint = 'workbook_edit:' || p_edit $$;
-- every key anywhere in a JSON document
create or replace function pg_temp.keys(j jsonb) returns setof text language sql as $$
  with recursive w(v) as (select j union all
    select c.v from w cross join lateral (
      select e.value from jsonb_each(case when jsonb_typeof(w.v) = 'object' then w.v else '{}' end) e
      union all select x from jsonb_array_elements(case when jsonb_typeof(w.v) = 'array' then w.v else '[]' end) x) c(v))
  select distinct k from w, jsonb_object_keys(case when jsonb_typeof(w.v) = 'object' then w.v else '{}' end) k $$;

do $$
declare v_proj uuid; v_season uuid; v_owner uuid; v_admin uuid; v_fin uuid; v_coach uuid; v_obs uuid; t_youth uuid; t_seniors uuid;
  a uuid; b uuid; c uuid; d uuid; ca uuid; cb uuid; cd uuid; fd uuid; k_youth text; k_seniors text; k_pay text;
  v jsonb; v2 jsonb; r jsonb; s text; n int; m int; e public.workbook_edits; e2 public.workbook_edits; it public.review_items; w public.workbooks; v_run uuid; v_ok boolean; vx jsonb;
begin
  select id into v_proj from public.projects where slug = 'hadera';
  select id into v_season from public.seasons where project_id = v_proj and is_current;
  select id into t_youth from public.teams where project_id = v_proj and name = 'נוער';
  select id into t_seniors from public.teams where project_id = v_proj and name = 'בוגרים';
  insert into public.system_config (key, value) values ('functions_url', 'https://example.invalid/functions/v1') on conflict (key) do nothing;
  perform public.setup_owner('owner1', 'Owner One');
  select id into v_owner from public.profiles where username = 'owner1';
  perform pg_temp.as_user(v_owner);
  v_admin := (public.admin_create_user('admin1', 'Admin One', 'admin')->>'id')::uuid;
  v_fin := (public.admin_create_user('fin1', 'Finance One', 'finance')->>'id')::uuid;
  v_coach := (public.admin_create_user('coach1', 'Coach One', 'coach', null, (select array_agg(id) from public.departments))->>'id')::uuid;
  v_obs := (public.admin_create_user('obs1', 'Viewer One', 'observer')->>'id')::uuid;
  perform public.import_sheet_rows('lists.xls', '[
    {"sheet":"נוער","kind":"roster","key":"1","roster":{"full_name":"אלף בדיקה","team":"נוער","id_number":"000000018","birth_date":"2009-03-03"},"data":{"monthly":"1500.55","pay_months":"10","season_cost":"15005.5","signed":"כן","end":"29.2.2028","start":"1.7.2026"}},
    {"sheet":"נוער","kind":"roster","key":"2","roster":{"full_name":"בית בדיקה","team":"נוער"},"data":{"monthly":"1000","pay_months":"10","signed":"כן","end":"30.6.2027"}},
    {"sheet":"נוער","kind":"roster","key":"3","roster":{"full_name":"גימל בדיקה","team":"נוער","id_number":"000000026"},"data":{}},
    {"sheet":"בוגרים","kind":"roster","key":"4","roster":{"full_name":"דלת בוגר","team":"בוגרים","birth_date":"1999-01-01"},"data":{"monthly":"12000","pay_months":"12","season_cost":"144000","signed":"כן","end":"31.5.2027"}}]');
  perform public.import_sheet_rows('pay.xls', '[
    {"sheet":"שחקנים","kind":"player_pay","key":"1","roster":{"full_name":"אלף בדיקה","team":"נוער"},"data":{"paid":{"2026-08":1500.55,"2026-09":1500.55}}},
    {"sheet":"שחקנים","kind":"player_pay","key":"4","roster":{"full_name":"דלת בוגר","team":"בוגרים"},"data":{"paid":{"2026-07":12000,"2026-08":12000}}}]');
  perform public.files_register('[{"path":"חוזי בוגרים/דלת בוגר/חוזה דלת.pdf","size":200,"modified":"2026-12-01T10:00:00.000Z"}]');
  perform public.files_link_players();
  perform public.contracts_build(); perform public.payments_build();
  select id into a from public.players where name_key = public.name_key('אלף בדיקה');
  select id into b from public.players where name_key = public.name_key('בית בדיקה');
  select id into c from public.players where name_key = public.name_key('גימל בדיקה');
  select id into d from public.players where name_key = public.name_key('דלת בוגר');
  select id into ca from public.contracts where player_id = a and season_id = v_season;
  select id into cb from public.contracts where player_id = b and season_id = v_season;
  select id into cd from public.contracts where player_id = d and season_id = v_season;
  select id into fd from public.files where name = 'חוזה דלת.pdf';
  -- a signed contract of דלת read with certainty: it decides his end of contract
  perform public.files_uploaded(fd);
  perform public.doc_read_finish(fd, 'claude-opus-5-5', 1, 100, 50, '{"doc_kind":"annex","ends_on":"2027-06-30","is_minor":false,
     "signatures":{"player":true,"club":true},"confidence":{"ends_on":"high"}}');
  perform public.payment_add(a, '2026-10-01', 100000, '2026-11-05', 'העברה');
  -- what must never reach a workbook: identity numbers, a parent, an address, a phone
  update public.player_private set address = 'רחוב בדיקה 7, חדרה' where player_id = c;
  insert into public.player_guardians (player_id, project_id, full_name, relation, phone, id_number) values (c, v_proj, 'הורה בדיקה', 'parent', '050-1234567', '000000034');
  k_youth := 'contracts:' || t_youth; k_seniors := 'contracts:' || t_seniors; k_pay := 'payments:' || v_season;

  -- ───────── A. Off by default, settings, rights ─────────
  v := public.sync_settings_get();
  perform pg_temp.ok('off by default: nothing is written until the switch is on, changes go to review', (v->>'write')::boolean = false and v->>'workbook_edits' = 'review');
  v_run := pg_temp.open(v_proj);
  perform pg_temp.ok('switch off: the write step is not even started', (public.workbook_start(v_run)->>'on')::boolean = false
    and not exists (select 1 from public.workbooks where project_id = v_proj));
  perform pg_temp.ok('switch off: the database refuses to plan a write', pg_temp.err(format('select public.workbook_plan(%L)', v_run)) = 'err.sync_write_off');
  perform pg_temp.ok('switch off: the database refuses what was read and the sub-folder', pg_temp.err(format('select public.workbook_read(%L, %L, %L, null, null, %L)', v_run, k_pay, 'e', '{"rows":[]}')) = 'err.sync_write_off'
    and pg_temp.err(format('select public.workbook_folder(%L, %L)', v_run, 'S')) = 'err.sync_write_off');
  perform pg_temp.finish(v_run);
  s := pg_temp.try_as('authenticated', v_fin, 'select public.sync_settings_set(''{"write":true}'')::text');
  perform pg_temp.ok('finance cannot switch the workbooks on', s = 'ERROR err.admin_only');
  s := pg_temp.try_as('authenticated', v_admin, 'select public.sync_settings_set(''{"write":"yes"}'')::text');
  perform pg_temp.ok('the switch takes only true or false', s = 'ERROR err.sync_write_invalid');
  s := pg_temp.try_as('authenticated', v_admin, 'select public.sync_settings_set(''{"workbook_edits":"auto"}'')::text');
  perform pg_temp.ok('changes made in a workbook: only review or apply', s = 'ERROR err.workbook_edits_invalid');
  n := (select count(*) from public.audit_log where action = 'sync.settings');
  s := pg_temp.try_as('authenticated', v_admin, 'select public.sync_settings_set(''{"write":true}'')->>''write''');
  perform pg_temp.ok('an admin switches it on; the audit line says so', s = 'true' and (select value from public.system_config where key = 'sync_write') = 'on'
    and (select count(*) from public.audit_log where action = 'sync.settings' and detail->>'write' = 'true') = 1 and (select count(*) from public.audit_log where action = 'sync.settings') = n + 1);
  perform pg_temp.ok('the status shows the switch, the folder and the names that will be made', pg_temp.try_as('authenticated', v_owner,
    'select (s->''settings''->>''write'') || ''|'' || (s->''workbooks''->>''folder'') || ''|'' || (s->''workbooks''->''names'')::text from public.sync_status() s')
    = 'true|Hadera Next|["חוזים ושחקנים – בוגרים.xlsx", "חוזים ושחקנים – נוער.xlsx", "תשלומים – 2026-27.xlsx"]');
  perform pg_temp.ok('a coach does not see the Sync screen', pg_temp.try_as('authenticated', v_coach, 'select public.sync_status()::text') = 'ERROR err.not_allowed');
  perform pg_temp.ok('nobody signed out reaches the status or the settings', pg_temp.try_as('anon', null, 'select public.sync_status()::text') = 'DENIED'
    and pg_temp.try_as('anon', null, 'select public.sync_settings_set(''{"write":false}'')::text') = 'DENIED');
  perform pg_temp.ok('the function''s entry points: not for a signed-in person', pg_temp.try_as('authenticated', v_owner, format('select public.workbook_start(%L)::text', gen_random_uuid())) = 'DENIED'
    and pg_temp.try_as('authenticated', v_owner, format('select public.workbook_plan(%L)::text', gen_random_uuid())) = 'DENIED'
    and pg_temp.try_as('authenticated', v_owner, format('select public.workbook_read(%L, %L, null, null, null, %L)::text', gen_random_uuid(), 'x', '{}')) = 'DENIED');
  perform pg_temp.ok('...but for the function (service role) only', has_function_privilege('service_role', 'public.workbook_plan(uuid)', 'execute')
    and has_function_privilege('service_role', 'public.workbook_written(uuid,text,text,text,text)', 'execute')
    and not has_function_privilege('anon', 'public.workbook_written(uuid,text,text,text,text)', 'execute')
    and not has_function_privilege('authenticated', 'public.workbook_edit_apply(uuid,text)', 'execute')
    and not has_function_privilege('service_role', 'public.workbook_edit_apply(uuid,text)', 'execute'));
  perform pg_temp.ok('the tables are not readable through the API', pg_temp.try_as('authenticated', v_owner, 'select count(*)::text from public.workbooks') = 'DENIED'
    and pg_temp.try_as('authenticated', v_owner, 'select count(*)::text from public.workbook_edits') = 'DENIED'
    and (select relrowsecurity from pg_class where oid = 'public.workbooks'::regclass) and (select relrowsecurity from pg_class where oid = 'public.workbook_edits'::regclass));

  -- ───────── B. The sub-folder is never club data ─────────
  perform pg_temp.ok('a path in the sub-folder is not a club file; the same name deeper is', not public.sync_path_ok('Hadera Next/חוזים ושחקנים – נוער.xlsx')
    and not public.sync_path_ok('Hadera Next') and public.sync_path_ok('חוזי נוער/Hadera Next/חוזה.pdf') and public.sync_path_ok('רשימות.xlsx'));
  v_run := pg_temp.open(v_proj);
  perform public.sync_resolved(v_run, 'site-1', 'drive-1', 'F');
  v := public.sync_page(v_run, '[{"id":"S","name":"Hadera Next","parent_id":"F","folder":true,"deleted":false},
    {"id":"W1","name":"חוזים ושחקנים – נוער.xlsx","parent_id":"S","folder":false,"deleted":false,"size":9000,"modified":"2026-12-14T08:00:00Z","hash":"h1"},
    {"id":"W2","name":"תשלומים – 2026-27.xlsx","parent_id":"S","folder":false,"deleted":false,"size":9000,"modified":"2026-12-14T08:00:00Z","hash":"h2"},
    {"id":"K1","name":"קובץ מועדון.xlsx","parent_id":"F","folder":false,"deleted":false,"size":100,"modified":"2026-12-14T08:00:00Z","hash":"k1"}]');
  perform pg_temp.ok('the sync: the workbooks of the sub-folder are not registered, not fetched, not counted; the club''s file is',
    jsonb_array_length(v->'work') = 1 and v->'work'->0->>'path' = 'קובץ מועדון.xlsx'
    and not exists (select 1 from public.files where project_id = v_proj and path like 'Hadera Next/%')
    and (select files_seen from public.sync_runs where id = v_run) = 1);
  perform pg_temp.finish(v_run);
  v := public.files_register('[{"path":"Hadera Next/תשלומים – 2026-27.xlsx","size":9000,"modified":"2026-12-14T08:00:00.000Z"},{"path":"רשימות נוספות.xlsx","size":10,"modified":"2026-12-14T08:00:00.000Z"}]');
  perform pg_temp.ok('the manual load: the sub-folder is left out, the rest is registered and counted', jsonb_array_length(v->'files') = 1 and v->'files'->0->>'path' = 'רשימות נוספות.xlsx'
    and (select files_seen from public.sync_runs where id = (v->>'run_id')::uuid) = 1 and not exists (select 1 from public.files where path like 'Hadera Next/%'));

  -- ───────── C. The content: the same values the screens show ─────────
  perform public.workbooks_ensure(v_proj);
  perform pg_temp.ok('one workbook per team with players, and the payments of the season', (select array_agg(name order by name) from public.workbooks where project_id = v_proj and state <> 'retired')
    = array['חוזים ושחקנים – בוגרים.xlsx', 'חוזים ושחקנים – נוער.xlsx', 'תשלומים – 2026-27.xlsx']);
  select * into w from public.workbooks where key = k_youth;
  v := public.workbook_content(w);
  perform pg_temp.ok('contracts workbook: one row per player of the team''s squad', jsonb_array_length(v->'rows') = (select count(*) from public.squad_list(v_season, t_youth))
    and (select bool_and(exists (select 1 from public.squad_list(v_season, t_youth) q where q.player_id::text = x->>'id')) from jsonb_array_elements(v->'rows') x));
  select bool_and(x->'cells'->>'monthly_agorot' is not distinct from l.monthly_agorot::text and x->'cells'->>'pay_months' is not distinct from trim_scale(l.pay_months)::text
                  and x->'cells'->>'season_total_agorot' is not distinct from l.season_total_agorot::text and x->'cells'->>'starts_on' is not distinct from l.starts_on::text
                  and x->'cells'->>'ends_on' is not distinct from l.ends_on::text and x->'cells'->>'signed' is not distinct from l.signed::text)
    into v_ok from jsonb_array_elements(v->'rows') x join public.contracts_list(v_season) l on l.player_id::text = x->>'id';
  perform pg_temp.ok('contracts workbook: every value as contracts_list gives it to the screen', v_ok and (select count(*) from jsonb_array_elements(v->'rows') x where x->>'cid' is not null) = 2);
  vx := (select q from jsonb_array_elements(v->'rows') q where q->>'id' = a::text);
  perform pg_temp.ok('exact: 1,500.55 ₪ is 150055 agorot, the end is the 29th of February 2028, the start the 1st of July 2026',
    vx->'cells'->>'monthly_agorot' = '150055' and vx->'cells'->>'season_total_agorot' = '1500550' and vx->'cells'->>'ends_on' = '2028-02-29' and vx->'cells'->>'starts_on' = '2026-07-01');
  perform pg_temp.ok('the year of birth only, the state in words, the file and the open items', vx->'cells'->>'birth_year' = '2009' and vx->'cells'->>'state' = 'פעיל'
    and vx->'cells'->>'has_file' = 'false' and (vx->'cells'->>'open_items')::int = (select count(*) from public.review_items where player_id = a and status = 'open'));
  vx := (select q from jsonb_array_elements(v->'rows') q where q->>'id' = c::text);
  perform pg_temp.ok('a player without a contract: nothing to change in his row', vx->'edit' = '[]'::jsonb and vx->'cells'->>'state' = 'אין חוזה' and vx->>'cid' is null);
  vx := (select q from jsonb_array_elements(public.workbook_content((select ww from public.workbooks ww where key = k_seniors))->'rows') q where q->>'id' = d::text);
  perform pg_temp.ok('who decides each value, in words: the signed contract decides the end, the sheets the rest', vx->'cells'->>'decides' = 'חוזה חתום: סיום · גיליון: חתימה, שכר, חודשים, סה"כ'
    and vx->'cells'->>'ends_on' = '2027-06-30' and vx->'cells'->>'has_file' = 'true');
  select * into w from public.workbooks where key = k_pay;
  v := public.workbook_content(w);
  perform pg_temp.ok('payments workbook: one row per player with a contract, as payments_table', (select array_agg(x->>'id' order by x->>'id') from jsonb_array_elements(v->'rows') x)
    = (select array_agg(p.player_id::text order by p.player_id::text) from public.payments_table(v_season) p where p.contract_id is not null));
  select bool_and(x->'cells'->>'monthly_agorot' is not distinct from p.monthly_agorot::text and x->'cells'->>'season_due_agorot' = p.season_due_agorot::text
                  and x->'cells'->>'due_to_date_agorot' = p.due_to_date_agorot::text and x->'cells'->>'paid_agorot' = p.paid_agorot::text
                  and x->'cells'->>'balance_agorot' = (p.due_to_date_agorot - p.paid_agorot)::text
                  and (select bool_and(x->'cells'->>('m:' || to_char((mm->>'month')::date, 'YYYY-MM')) is not distinct from mm->>'paid') from jsonb_array_elements(p.months) mm))
    into v_ok from jsonb_array_elements(v->'rows') x join public.payments_table(v_season) p on p.player_id::text = x->>'id';
  perform pg_temp.ok('payments workbook: every sum and every month as the payments screen shows it', v_ok);
  perform pg_temp.ok('payments workbook: the month recorded by a person (1,000 ₪) and the sheet''s months', (select q->'cells'->>'m:2026-10' from jsonb_array_elements(v->'rows') q where q->>'id' = a::text) = '100000'
    and (select q->'cells'->>'m:2026-08' from jsonb_array_elements(v->'rows') q where q->>'id' = a::text) = '150055');
  perform pg_temp.ok('payments workbook: the totals row, from the database', v->'totals'->'cells'->>'paid_agorot' = (select sum(paid_agorot)::text from public.payments_table(v_season) where contract_id is not null)
    and v->'totals'->'cells'->>'season_due_agorot' = (select sum(season_due_agorot)::text from public.payments_table(v_season) where contract_id is not null)
    and v->'totals'->'cells'->>'m:2026-08' = '1350055' and v->'totals'->'cells'->>'m:2026-07' = '1200000' and v->'totals'->>'id' = 'total');
  perform pg_temp.ok('payments workbook: one column a month of the season, July to June, each editable', (select count(*) from jsonb_array_elements(v->'layout') l where l->>'key' like 'm:%' and (l->>'editable')::boolean) = 12
    and (select l->>'title' from jsonb_array_elements(v->'layout') l where l->>'key' = 'm:2026-07') = 'יולי 2026');
  perform pg_temp.ok('only the allowlisted columns are editable', (select array_agg(l->>'key' order by l->>'key') from jsonb_array_elements(public.workbook_columns('contracts', v_season)) l where (l->>'editable')::boolean)
    = array['ends_on', 'monthly_agorot', 'pay_months', 'season_total_agorot', 'signed', 'starts_on']
    and (select count(*) from jsonb_array_elements(public.workbook_columns('payments', v_season)) l where (l->>'editable')::boolean and l->>'key' not like 'm:%') = 0);
  v_ok := true;
  for w in select * from public.workbooks where project_id = v_proj loop
    v := public.workbook_content(w);
    if exists (select 1 from pg_temp.keys(v) k where k ~* '(id_number|guardian|parent|address|phone|birth_date)') or v::text ~ '(000000018|000000026|000000034|050-1234567|רחוב בדיקה|הורה בדיקה)' then v_ok := false; end if;
  end loop;
  perform pg_temp.ok('privacy: no identity number, parent, address or phone in any workbook', v_ok);

  -- ───────── D. The first write, and nothing twice ─────────
  n := pg_temp.round(v_proj);
  perform pg_temp.ok('the first round writes the three workbooks', n = 3 and (select count(*) from public.workbooks where project_id = v_proj and state = 'written' and item_id is not null) = 3);
  select * into w from public.workbooks where key = k_youth;
  perform pg_temp.ok('what was written is kept to compare with: the hash and the cells', w.written_hash = md5(public.workbook_content(w)::text)
    and w.snapshot = public.workbook_snapshot(public.workbook_content(w)) and w.layout = public.workbook_columns('contracts', v_season));
  v_run := pg_temp.open(v_proj);
  perform public.workbook_start(v_run);
  perform pg_temp.ok('nothing changed: nothing to write', jsonb_array_length(public.workbook_plan(v_run)) = 0);
  n := (select count(*) from public.review_items);
  perform public.workbook_read(v_run, k_youth, '"same"', 'דנה כספים', now(), pg_temp.back(v_proj, k_youth));
  perform pg_temp.ok('a workbook read back unchanged: nothing new on the review list, nothing to write', (select count(*) from public.review_items) = n
    and jsonb_array_length(public.workbook_plan(v_run)) = 0 and not exists (select 1 from public.workbook_edits));
  perform pg_temp.finish(v_run);
  v_run := pg_temp.open(v_proj);
  perform public.workbook_start(v_run);
  perform public.contract_update_inner(cb, '{"ends_on":"2027-05-31"}');
  v := public.workbook_plan(v_run);
  perform pg_temp.ok('a change in the system: only the workbooks it touches are written, once a run', jsonb_array_length(v) = 1 and v->0->>'key' = k_youth
    and jsonb_array_length(public.workbook_plan(v_run)) = 0);
  perform public.workbook_written(v_run, v->0->>'key', v->0->>'item_id', '"e2"', v->0->>'hash');
  perform pg_temp.finish(v_run);

  -- ───────── E. Three ways, changes go to review (the default) ─────────
  v := pg_temp.read(v_proj, k_youth, pg_temp.cell(pg_temp.back(v_proj, k_youth), a, 'monthly_agorot', '160000'));
  select * into e from pg_temp.edits(k_youth);
  it := pg_temp.item(e.id);
  perform pg_temp.ok('one cell changed: one change waiting, never applied by itself', (v->>'edits')::int = 1 and e.reason = 'edit' and e.workbook_value = '160000'
    and e.base_value = '150055' and (select monthly_agorot from public.contracts where id = ca) = 150055);
  perform pg_temp.ok('its finding: kind, area, the field, both values, who and when', it.kind = 'workbook_edit' and it.status = 'open' and public.review_area(it.kind) = 'contracts'
    and it.player_id = a and it.contract_id = ca and it.data->>'field' = 'monthly_agorot' and it.data->>'system_value' = '150055' and it.data->>'workbook_value' = '160000'
    and it.data->>'edited_by' = 'דנה כספים' and (it.data->>'edited_at')::timestamptz = '2026-12-14T09:30:00Z' and it.data->>'workbook' = 'חוזים ושחקנים – נוער.xlsx');
  select * into w from public.workbooks where key = k_youth;
  perform pg_temp.ok('the workbook keeps the person''s value while it waits', w.state = 'edited' and w.last_modified_by = 'דנה כספים'
    and (select q->'cells'->>'monthly_agorot' from jsonb_array_elements(public.workbook_content(w)->'rows') q where q->>'id' = a::text) = '160000'
    and (select q->'cells'->>'monthly_agorot' from jsonb_array_elements(public.workbook_content(w, false)->'rows') q where q->>'id' = a::text) = '150055');
  v := pg_temp.read(v_proj, k_youth, pg_temp.cell(pg_temp.back(v_proj, k_youth), a, 'monthly_agorot', '160000'), 'דנה כספים', true);
  perform pg_temp.ok('the same change read again: nothing new', (v->>'edits')::int = 0 and (select count(*) from public.workbook_edits) = 1);
  n := (select count(*) from public.change_log where contract_id = ca);
  perform pg_temp.as_user(v_owner);
  perform public.review_decide(it.id, 'accept');
  perform pg_temp.ok('accept: the workbook''s value is a person''s decision', (select monthly_agorot from public.contracts where id = ca) = 160000
    and exists (select 1 from public.contract_claims where contract_id = ca and field = 'monthly_agorot' and source = 'manual' and value = '160000')
    and (select count(*) from public.change_log where contract_id = ca and field = 'monthly_agorot' and source = 'manual' and new_value = '160000') = 1);
  perform pg_temp.ok('accept: the audit line says it came from the workbook, from whom', exists (select 1 from public.audit_log where action = 'workbook.apply' and actor = v_owner
    and detail->>'from' = 'workbook' and detail->>'workbook' = 'חוזים ושחקנים – נוער.xlsx' and detail->>'edited_by' = 'דנה כספים' and detail->>'how' = 'accept' and detail->>'value' = '160000'));
  perform pg_temp.ok('accept: the change is applied and the finding done', (select status from public.workbook_edits where id = e.id) = 'applied' and (pg_temp.item(e.id)).status = 'done');
  perform pg_temp.ok('the next load of the sheets keeps the person''s value', (public.contracts_build_inner(v_proj) is not null) and (select monthly_agorot from public.contracts where id = ca) = 160000);
  perform pg_temp.round(v_proj);
  -- dismiss: the system's value stays and goes back into the workbook
  v := pg_temp.read(v_proj, k_youth, pg_temp.cell(pg_temp.back(v_proj, k_youth), b, 'pay_months', '11'));
  select * into e from pg_temp.edits(k_youth);
  perform public.review_decide((pg_temp.item(e.id)).id, 'dismiss', null, 'טעות הקלדה');
  select * into w from public.workbooks where key = k_youth;
  perform pg_temp.ok('dismiss: the system''s value stays, and the next write puts it back', (select pay_months from public.contracts where id = cb) = 10
    and (select status from public.workbook_edits where id = e.id) = 'dismissed' and w.force_write
    and (select q->'cells'->>'pay_months' from jsonb_array_elements(public.workbook_content(w)->'rows') q where q->>'id' = b::text) = '10');
  perform pg_temp.ok('dismiss: the workbook is written again', pg_temp.round(v_proj) = 1 and (select snapshot->'e'->b::text->>'pay_months' from public.workbooks where key = k_youth) = '10');
  -- both sides changed
  perform public.contract_update(cb, '{"monthly_agorot":110000}');
  v := pg_temp.read(v_proj, k_youth, pg_temp.cell(pg_temp.back(v_proj, k_youth), b, 'monthly_agorot', '120000'));
  select * into e from pg_temp.edits(k_youth);
  perform pg_temp.ok('both sides changed the same cell: review, high, with the value written before', e.reason = 'both' and e.base_value = '100000' and e.system_value = '110000'
    and e.workbook_value = '120000' and (pg_temp.item(e.id)).severity = 'high' and (select monthly_agorot from public.contracts where id = cb) = 110000);
  perform public.review_decide((pg_temp.item(e.id)).id, 'dismiss');
  perform pg_temp.round(v_proj);
  -- values the system does not take
  r := pg_temp.back(v_proj, k_youth);
  r := pg_temp.bad(r, a, 'monthly_agorot', 'אלף שקל');
  r := pg_temp.cell(r, a, 'pay_months', '13');
  r := pg_temp.cell(r, a, 'season_total_agorot', '-500');
  r := pg_temp.bad(r, a, 'ends_on', '31.02.2028');
  r := pg_temp.cell(r, b, 'monthly_agorot', '99999999999');
  r := pg_temp.cell(r, b, 'ends_on', null);
  r := pg_temp.bad(r, b, 'signed', 'אולי');
  v := pg_temp.read(v_proj, k_youth, r);
  perform pg_temp.ok('invalid values: each a finding of its own, with why', (select array_agg(field || ':' || (details->>'why') order by field || ':' || (details->>'why')) from pg_temp.edits(k_youth) where reason = 'invalid')
    = (select array_agg(z order by z) from unnest(array['monthly_agorot:number', 'pay_months:range', 'season_total_agorot:negative', 'ends_on:date',
                                                          'monthly_agorot:cap', 'ends_on:cleared', 'signed:yesno']) z));
  perform pg_temp.ok('invalid values: never applied', (select monthly_agorot from public.contracts where id = ca) = 160000 and (select pay_months from public.contracts where id = ca) = 10
    and (select signed from public.contracts where id = cb) and (select monthly_agorot from public.contracts where id = cb) = 110000
    and (select raw from pg_temp.edits(k_youth) where field = 'monthly_agorot' and row_id = a::text) = 'אלף שקל');
  select * into e from pg_temp.edits(k_youth) where field = 'ends_on';
  perform pg_temp.ok('an invalid value cannot be accepted', pg_temp.err(format('select public.review_decide(%L, %L)', (pg_temp.item(e.id)).id, 'accept')) = 'err.no_accept');
  perform pg_temp.ok('an invalid value: the workbook is written again with the system''s values', (select force_write from public.workbooks where key = k_youth));
  perform public.review_decide_many(array(select (pg_temp.item(id)).id from pg_temp.edits(k_youth)), 'dismiss');
  perform pg_temp.round(v_proj);
  -- what the system cannot read: one finding, nothing taken
  r := pg_temp.cell(pg_temp.back(v_proj, k_youth), a, 'monthly_agorot', '170000');
  r := jsonb_set(r, '{rows}', (select jsonb_agg(q) from jsonb_array_elements(r->'rows') q where q->>'id' <> c::text));
  v := pg_temp.read(v_proj, k_youth, r);
  select * into e from pg_temp.edits(k_youth);
  perform pg_temp.ok('a row deleted: one finding "changed in a way the system cannot read", nothing taken, not even a good cell', (v->>'structure')::boolean
    and e.reason = 'structure' and e.details->'problems'->0->>'deleted' = '1' and (select count(*) from pg_temp.edits(k_youth)) = 1
    and (select monthly_agorot from public.contracts where id = ca) = 160000 and (pg_temp.item(e.id)).severity = 'high');
  select * into w from public.workbooks where key = k_youth;
  perform pg_temp.ok('...the workbook is damaged and will be written again from the system', w.state = 'damaged' and w.force_write);
  r := pg_temp.back(v_proj, k_youth);
  r := jsonb_set(r, '{rows}', (r->'rows') || '[{"id":null,"cells":{"name":"שחקן חדש"},"bad":{}}]'::jsonb);
  v := pg_temp.read(v_proj, k_youth, r);
  perform pg_temp.ok('a row added: the same one finding, brought up to date', (select count(*) from pg_temp.edits(k_youth)) = 1
    and (select details->'problems'->0->>'added' from pg_temp.edits(k_youth)) = '1' and (select edited_by from pg_temp.edits(k_youth)) = 'דנה כספים');
  r := pg_temp.back(v_proj, k_youth);
  r := jsonb_set(r, '{rows,0,id}', '"abc"');
  perform pg_temp.read(v_proj, k_youth, r);
  perform pg_temp.ok('an id changed', (select (details->'problems'->1->>'ids')::int from pg_temp.edits(k_youth)) = 1);
  perform pg_temp.read(v_proj, k_youth, pg_temp.cell(pg_temp.back(v_proj, k_youth), a, 'name', 'אלף שם אחר'));
  perform pg_temp.ok('a cell nobody may change: which row and which column', (select details->'problems'->0->'examples'->0 from pg_temp.edits(k_youth)) = jsonb_build_object('row', (select full_name from public.players where id = a), 'column', 'שם השחקן'));
  perform pg_temp.read(v_proj, k_youth, jsonb_set(pg_temp.back(v_proj, k_youth), '{problems}', '["header"]'));
  perform pg_temp.ok('a damaged structure the reader found (a title changed)', (select details->'problems'->0 from pg_temp.edits(k_youth)) = '"header"'::jsonb);
  perform pg_temp.ok('the damaged workbook cannot be accepted, only marked', pg_temp.err(format('select public.review_decide(%L, %L)', (pg_temp.item((select id from pg_temp.edits(k_youth)))).id, 'accept')) = 'err.no_accept');
  n := pg_temp.round(v_proj);
  perform pg_temp.ok('written again: no longer damaged', n = 1 and (select state from public.workbooks where key = k_youth) = 'edited'
    and not (select force_write from public.workbooks where key = k_youth));
  perform public.review_decide((pg_temp.item((select id from pg_temp.edits(k_youth)))).id, 'done');
  perform pg_temp.round(v_proj);
  perform pg_temp.ok('decided: the workbook is written again and back to normal', (select state from public.workbooks where key = k_youth) = 'written');

  -- ───────── F. Payments: area, rights, lower than recorded ─────────
  v := pg_temp.read(v_proj, k_pay, pg_temp.cell(pg_temp.back(v_proj, k_pay), d, 'm:2026-09', '1200000'));
  select * into e from pg_temp.edits(k_pay);
  it := pg_temp.item(e.id);
  perform pg_temp.ok('a month paid changed: kind workbook_pay_edit, area payments, the month', it.kind = 'workbook_pay_edit' and public.review_area(it.kind) = 'payments'
    and it.data->>'field' = 'paid_agorot' and (it.data->>'month')::date = '2026-09-01' and e.system_value is null and e.workbook_value = '1200000');
  perform pg_temp.ok('finance sees both kinds; a coach sees none', pg_temp.try_as('authenticated', v_fin, 'select count(*)::text from public.review_list() where kind in (''workbook_pay_edit'')') = '1'
    and pg_temp.try_as('authenticated', v_coach, 'select count(*)::text from public.review_list() where kind like ''workbook%''') = '0'
    and pg_temp.try_as('authenticated', v_obs, 'select count(*)::text from public.review_list() where kind like ''workbook%''') = '0');
  perform pg_temp.ok('nobody signed out sees the list', pg_temp.try_as('anon', null, 'select count(*)::text from public.review_list()') = 'DENIED');
  s := pg_temp.try_as('authenticated', v_fin, format('select public.review_decide(%L, %L)::text', it.id, 'accept'));
  perform pg_temp.ok('finance as its role gives (the list to read): cannot decide', s = 'ERROR err.not_allowed');
  -- an admin gives this finance person the right to decide on the list
  insert into public.user_access (user_id, area, level) values (v_fin, 'review', 2);
  s := pg_temp.try_as('authenticated', v_fin, format('select public.review_decide(%L, %L)::text', it.id, 'accept'));
  perform pg_temp.ok('finance accepts a payment from the workbook: the month shows the workbook''s sum', s like '%done%'
    and (select (mm->>'paid')::bigint from public.payments_table(v_season) p, jsonb_array_elements(p.months) mm where p.player_id = d and mm->>'month' = '2026-09-01') = 1200000
    and exists (select 1 from public.payments where player_id = d and month = '2026-09-01' and source = 'manual' and amount_agorot = 1200000 and created_by = v_fin and note like 'מחוברת Excel של המערכת%'));
  perform pg_temp.as_user(v_owner);
  perform pg_temp.round(v_proj);
  perform pg_temp.read(v_proj, k_youth, pg_temp.cell(pg_temp.back(v_proj, k_youth), b, 'season_total_agorot', '1234500'));   -- not the computed total (monthly x months)
  select * into e from pg_temp.edits(k_youth);
  s := pg_temp.try_as('authenticated', v_fin, format('select public.review_decide(%L, %L)::text', (pg_temp.item(e.id)).id, 'accept'));
  perform pg_temp.ok('finance cannot decide a contract from the workbook', s = 'ERROR err.not_allowed' and (select season_total_agorot from public.contracts where id = cb) is distinct from 1234500);
  perform pg_temp.as_user(v_owner);
  perform public.review_decide((pg_temp.item(e.id)).id, 'dismiss');
  perform pg_temp.round(v_proj);

  -- ───────── G. Apply at once ─────────
  update public.system_config set value = 'apply' where key = 'workbook_edits';
  n := (select count(*) from public.review_items where status = 'open');
  v := pg_temp.read(v_proj, k_youth, pg_temp.cell(pg_temp.back(v_proj, k_youth), a, 'ends_on', '2028-06-30'));
  select * into e from pg_temp.edits(k_youth, 'applied') where field = 'ends_on';
  perform pg_temp.ok('apply: a changed cell is applied at once as a person''s decision', (v->>'applied')::int = 1 and (select ends_on from public.contracts where id = ca) = '2028-06-30'
    and e.applied_how = 'auto' and exists (select 1 from public.contract_claims where contract_id = ca and field = 'ends_on' and source = 'manual' and value = '2028-06-30'));
  perform pg_temp.ok('apply: the audit line, no finding to decide', exists (select 1 from public.audit_log where action = 'workbook.apply' and detail->>'how' = 'auto' and detail->>'field' = 'ends_on' and actor is null)
    and pg_temp.item(e.id) is null and not exists (select 1 from pg_temp.edits(k_youth)));
  perform pg_temp.round(v_proj);
  v := pg_temp.read(v_proj, k_seniors, pg_temp.cell(pg_temp.back(v_proj, k_seniors), d, 'ends_on', '2028-06-30'));
  select * into e from pg_temp.edits(k_seniors);
  perform pg_temp.ok('apply: a field a signed contract decides is never changed by itself: review', e.reason = 'contradicts_doc' and (select ends_on from public.contracts where id = cd) = '2027-06-30'
    and (pg_temp.item(e.id)).severity = 'high');
  perform public.review_decide((pg_temp.item(e.id)).id, 'dismiss');
  perform pg_temp.round(v_proj);
  perform public.contract_update(ca, '{"pay_months":9}');
  v := pg_temp.read(v_proj, k_youth, pg_temp.cell(pg_temp.back(v_proj, k_youth), a, 'pay_months', '8'));
  select * into e from pg_temp.edits(k_youth);
  perform pg_temp.ok('apply: both sides changed: review, not applied', e.reason = 'both' and (select pay_months from public.contracts where id = ca) = 9);
  perform public.review_decide((pg_temp.item(e.id)).id, 'accept');
  perform pg_temp.ok('...accepted by a person: the workbook''s value', (select pay_months from public.contracts where id = ca) = 8);
  perform pg_temp.round(v_proj);
  v := pg_temp.read(v_proj, k_pay, pg_temp.cell(pg_temp.back(v_proj, k_pay), a, 'm:2026-11', '150055'));
  perform pg_temp.ok('apply: a month paid, applied as a manual payment; the month shows exactly the workbook''s sum', (v->>'applied')::int = 1
    and (select (mm->>'paid')::bigint from public.payments_table(v_season) p, jsonb_array_elements(p.months) mm where p.player_id = a and mm->>'month' = '2026-11-01') = 150055);
  perform pg_temp.round(v_proj);
  v := pg_temp.read(v_proj, k_pay, pg_temp.cell(pg_temp.back(v_proj, k_pay), a, 'm:2026-10', '50000'));
  select * into e from pg_temp.edits(k_pay);
  perform pg_temp.ok('apply: lower than the payments a person recorded: review, nothing deleted', e.reason = 'lower'
    and (select sum(amount_agorot) from public.payments where player_id = a and month = '2026-10-01' and source = 'manual') = 100000);
  perform public.review_decide((pg_temp.item(e.id)).id, 'accept');
  perform pg_temp.ok('...accepted: the month''s recorded payments replaced by one, the audit line keeps what was there', (select array_agg(amount_agorot) from public.payments where player_id = a and month = '2026-10-01' and source = 'manual') = array[50000::bigint]
    and exists (select 1 from public.audit_log where action = 'workbook.apply' and detail->'replaced'->0->>'amount' = '100000'));
  perform pg_temp.round(v_proj);
  v := pg_temp.read(v_proj, k_pay, pg_temp.bad(pg_temp.back(v_proj, k_pay), a, 'm:2026-12', 'שולם'));
  perform pg_temp.ok('apply: an invalid value still goes to review', (select reason from pg_temp.edits(k_pay)) = 'invalid' and (v->>'applied')::int = 0);
  perform public.review_decide((pg_temp.item((select id from pg_temp.edits(k_pay)))).id, 'dismiss');
  update public.system_config set value = 'review' where key = 'workbook_edits';
  perform pg_temp.round(v_proj);

  -- ───────── H. Many at once, withdrawn changes, a file gone, a lock ─────────
  r := pg_temp.cell(pg_temp.back(v_proj, k_youth), a, 'monthly_agorot', '165000');
  r := pg_temp.cell(r, b, 'monthly_agorot', '115000');
  perform pg_temp.read(v_proj, k_youth, r);
  v := pg_temp.read(v_proj, k_pay, pg_temp.bad(pg_temp.back(v_proj, k_pay), d, 'm:2027-01', 'x'));
  s := pg_temp.err(format('select public.review_decide_many(%L, %L)', array(select (pg_temp.item(id)).id from pg_temp.edits(k_youth)) || array(select (pg_temp.item(id)).id from pg_temp.edits(k_pay)), 'accept'));
  perform pg_temp.ok('many at once: an invalid value cannot be accepted with the rest', s = 'err.bulk_accept_kind');
  n := public.review_decide_many(array(select (pg_temp.item(id)).id from pg_temp.edits(k_youth)), 'accept');
  perform pg_temp.ok('many at once: two workbook changes accepted together', n = 2 and (select monthly_agorot from public.contracts where id = ca) = 165000 and (select monthly_agorot from public.contracts where id = cb) = 115000);
  perform public.review_decide((pg_temp.item((select id from pg_temp.edits(k_pay)))).id, 'dismiss');
  perform pg_temp.round(v_proj);
  -- a player in two teams: two workbooks, one contract
  insert into public.team_players (team_id, season_id, player_id, status) values (t_seniors, v_season, a, 'active');
  perform pg_temp.round(v_proj);
  perform pg_temp.read(v_proj, k_youth, pg_temp.cell(pg_temp.back(v_proj, k_youth), a, 'monthly_agorot', '170000'));
  perform pg_temp.read(v_proj, k_seniors, pg_temp.cell(pg_temp.back(v_proj, k_seniors), a, 'monthly_agorot', '175000'));
  perform pg_temp.read(v_proj, k_seniors, pg_temp.cell(pg_temp.cell(pg_temp.back(v_proj, k_seniors), a, 'monthly_agorot', '180000'), a, 'pay_months', '9'));
  perform pg_temp.ok('a change gives way to a newer one of the same cell', (select count(*) from pg_temp.edits(k_seniors)) = 2
    and exists (select 1 from pg_temp.edits(k_seniors, 'gone') where field = 'monthly_agorot' and workbook_value = '175000')
    and (pg_temp.item((select id from pg_temp.edits(k_seniors, 'gone') where workbook_value = '175000'))).status = 'gone');
  s := pg_temp.err(format('select public.review_decide_many(%L, %L)', array(select it2.id from public.review_items it2 where it2.kind = 'workbook_edit' and it2.status = 'open' and it2.data->>'field' = 'monthly_agorot'), 'accept'));
  perform pg_temp.ok('many at once: never two values for one field of one contract (one player in two workbooks)', s = 'err.bulk_conflict' and (select monthly_agorot from public.contracts where id = ca) = 165000);
  perform public.review_decide_many(array(select it2.id from public.review_items it2 where it2.kind = 'workbook_edit' and it2.status = 'open'), 'dismiss');
  perform pg_temp.round(v_proj);
  -- a change the person took back before the system wrote again (the workbook was locked meanwhile)
  v_run := pg_temp.open(v_proj); perform public.workbook_start(v_run);
  perform public.workbook_read(v_run, k_youth, '"w1"', 'דנה כספים', now(), pg_temp.cell(pg_temp.back(v_proj, k_youth), b, 'monthly_agorot', '130000'));
  perform public.workbook_skipped(v_run, k_youth, 'err.workbook_locked');
  perform pg_temp.finish(v_run);
  perform pg_temp.ok('locked: skipped, said so, tried again next run', (select state from public.workbooks where key = k_youth) = 'locked' and (select skips from public.workbooks where key = k_youth) = 1);
  v_run := pg_temp.open(v_proj); perform public.workbook_start(v_run);
  perform public.workbook_read(v_run, k_youth, '"w2"', 'דנה כספים', now(), pg_temp.back(v_proj, k_youth));
  perform pg_temp.ok('the person took the change back: the change is withdrawn, nothing waits', not exists (select 1 from pg_temp.edits(k_youth))
    and (pg_temp.item((select id from pg_temp.edits(k_youth, 'gone') where row_id = b::text and workbook_value = '130000'))).status = 'gone');
  perform pg_temp.ok('...and the workbook already says what the system says: nothing to write', not exists (select 1 from jsonb_array_elements(public.workbook_plan(v_run)) q where q->>'key' = k_youth));
  perform pg_temp.finish(v_run);
  perform public.contract_update(cb, '{"ends_on":"2027-04-30"}');
  v_run := pg_temp.open(v_proj); perform public.workbook_start(v_run);
  perform pg_temp.ok('a locked workbook with a change of the system is written at the next run', exists (select 1 from jsonb_array_elements(public.workbook_plan(v_run)) q where q->>'key' = k_youth and q->>'item_id' is not null));
  perform pg_temp.finish(v_run);
  v_run := pg_temp.open(v_proj); perform public.workbook_start(v_run);
  perform public.workbook_gone(v_run, k_pay);
  v := public.workbook_plan(v_run);
  perform pg_temp.ok('a file gone from the sub-folder: written again as a new file', exists (select 1 from jsonb_array_elements(v) q where q->>'key' = k_pay and q->>'item_id' is null));
  perform pg_temp.finish(v_run);
  delete from public.team_players where team_id = t_seniors and season_id = v_season;
  perform public.workbooks_ensure(v_proj);
  perform pg_temp.ok('a team without players: its workbook is retired, never written', (select state from public.workbooks where key = k_seniors) = 'retired');
  v_run := pg_temp.open(v_proj); perform public.workbook_start(v_run);
  perform pg_temp.ok('...and not planned', not exists (select 1 from jsonb_array_elements(public.workbook_plan(v_run)) q where q->>'key' = k_seniors));
  perform pg_temp.finish(v_run);

  -- ───────── I. The Sync screen and the rest of the list ─────────
  v := (select public.sync_status());
  perform pg_temp.ok('the status lists the workbooks with their state, last write and read, who saved last', jsonb_array_length(v->'workbooks'->'list') = 2
    and (select bool_and(q ? 'written_at' and q ? 'read_at' and q ? 'last_modified_by' and q ? 'pending') from jsonb_array_elements(v->'workbooks'->'list') q)
    and (select q->>'last_modified_by' from jsonb_array_elements(v->'workbooks'->'list') q where q->>'kind' = 'contracts') = 'דנה כספים');
  perform pg_temp.ok('the runs say what the step did', exists (select 1 from public.sync_runs where (workbooks->>'written')::int = 3)
    and exists (select 1 from public.sync_runs where (workbooks->>'read')::int = 1 and (workbooks->>'edits')::int >= 1)
    and exists (select 1 from public.sync_runs where (workbooks->>'skipped')::int = 1));
  perform pg_temp.ok('the old kinds keep their areas', public.review_area('payment_overdue') = 'payments' and public.review_area('doc_differs') = 'contracts' and public.review_area('name_check') = 'players');
  v_run := pg_temp.open(v_proj);
  update public.sync_runs set files_new = 1 where id = v_run;
  perform public.workbook_start(v_run);
  perform pg_temp.ok('the chain of the load runs once in a run that writes workbooks', (select chain_done from public.sync_runs where id = v_run));
  perform pg_temp.finish(v_run);
  update public.system_config set value = 'off' where key = 'sync_write';
  v_run := pg_temp.open(v_proj);
  perform pg_temp.ok('switched off again: the step does nothing; the files stay as they are', (public.workbook_start(v_run)->>'on')::boolean = false
    and pg_temp.err(format('select public.workbook_plan(%L)', v_run)) = 'err.sync_write_off');
  perform pg_temp.finish(v_run);
end $$;
rollback;
