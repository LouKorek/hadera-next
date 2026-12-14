-- Reading the contract files (stage 6): prices, the run driven by the database, tickets, cleaning, claims and the
-- value rule, and who may call what. Invented names and numbers only. Rolls back.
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
-- pg_net stand-in that remembers what it was asked to post
create temp table posts (n serial, url text, ticket uuid);
create or replace function net.http_post(url text, body jsonb default '{}', params jsonb default '{}', headers jsonb default '{}', timeout_milliseconds int default 1000)
returns bigint language plpgsql as $$
begin insert into pg_temp.posts (url, ticket) values (url, (body->>'ticket')::uuid); return 1; end $$;
create or replace function pg_temp.posts() returns int language sql as $$ select count(*)::int from pg_temp.posts $$;
create or replace function pg_temp.ticket(p_file uuid) returns uuid language sql as $$ select ticket from public.doc_reads where file_id = p_file $$;

do $$
declare v_proj uuid; v_season uuid; v_owner uuid; v_coach uuid; v_a uuid; v_b uuid; f1 uuid; f2 uuid; f3 uuid; v_c uuid; v_res jsonb; v_err text;
  v_run uuid; v_t uuid; v_n int; v_facts jsonb; r record; s text;
begin
  select id into v_proj from public.projects where slug = 'hadera';
  select id into v_season from public.seasons where project_id = v_proj and is_current;

  -- prices
  perform pg_temp.ok('cost in millionths of a dollar: 1000 in + 500 out on Opus = 14000', public.ai_cost_micro('claude-opus-5-5', 1000, 500) = 14000);
  perform pg_temp.ok('cost on Sonnet and Haiku follow their prices', public.ai_cost_micro('claude-sonnet-5-5', 1000000, 0) = 2000000 and public.ai_cost_micro('claude-haiku-5-5', 0, 1000) = 500);
  perform pg_temp.ok('an unknown model has no cost', public.ai_cost_micro('no-such-model', 10, 10) is null);
  perform pg_temp.ok('the reading model is set in the database', public.doc_config('doc_model') = 'claude-opus-5-5');

  -- a club: two players, three contract files
  perform public.setup_owner('owner1', 'Owner One');
  select id into v_owner from public.profiles where username = 'owner1';
  perform pg_temp.as_user(v_owner);
  v_coach := (public.admin_create_user('coach1', 'Coach One', 'coach', null, (select array_agg(id) from public.departments))->>'id')::uuid;
  perform public.import_sheet_rows('lists.xls', '[
    {"sheet":"נוער","kind":"roster","key":"1","roster":{"full_name":"דוגמה ראשון","team":"נוער"},"data":{"monthly":"1500","pay_months":"10","season_cost":15000,"signed":"כן","end":"5.28"}},
    {"sheet":"נוער","kind":"roster","key":"2","roster":{"full_name":"דוגמה שני","team":"נוער"},"data":{"monthly":"900"}}]');
  perform public.files_register('[
    {"path":"חוזי נוער/ראשון דוגמה/א.pdf","size":200,"modified":"2026-12-01T10:00:00.000Z"},
    {"path":"חוזי נוער/ראשון דוגמה/ב.pdf","size":200,"modified":"2026-12-01T10:00:00.000Z"},
    {"path":"חוזי נוער/שני דוגמה/ג.pdf","size":200,"modified":"2026-12-01T10:00:00.000Z"}]');
  for f1 in select id from public.files loop perform public.files_uploaded(f1); end loop;
  perform public.files_link_players();
  perform public.contracts_build();
  select id into v_a from public.players where name_key = public.name_key('דוגמה ראשון');
  select id into v_b from public.players where name_key = public.name_key('דוגמה שני');
  select id into f1 from public.files where name = 'א.pdf';
  select id into f2 from public.files where name = 'ב.pdf';
  select id into f3 from public.files where name = 'ג.pdf';
  select id into v_c from public.contracts where player_id = v_a and season_id = v_season;
  perform pg_temp.ok('the queue lists the three unread contract files', (select count(*) from public.doc_queue() where status = 'queued') = 3);

  -- a run
  v_res := public.doc_run_request('read', 2);
  v_run := (v_res->>'run_id')::uuid;
  perform pg_temp.ok('a run takes the three files and posts as many tickets as it may read at once (2)',
    (v_res->>'files_total')::int = 3 and pg_temp.posts() = 2 and (select count(*) from public.doc_reads where run_id = v_run and status = 'reading') = 2);
  perform pg_temp.ok('the post goes to the doc-reader function with the ticket',
    (select bool_and(url like 'https://%/functions/v1/doc-reader' and ticket is not null) from pg_temp.posts));
  perform pg_temp.ok('asking again returns the same run and adds nothing', (public.doc_run_request('read', 2)->>'run_id')::uuid = v_run and pg_temp.posts() = 2);
  perform pg_temp.ok('the run is recorded with its model and who asked', (select model = 'claude-opus-5-5' and requested_by = v_owner from public.doc_runs where id = v_run));

  -- tickets
  v_t := pg_temp.ticket(f1);
  v_res := public.doc_ticket_open(v_t);
  perform pg_temp.ok('a ticket opens once: the file, its place in the store, mode and model',
    (v_res->>'file_id')::uuid = f1 and v_res->>'mode' = 'read' and v_res->>'model' = 'claude-opus-5-5' and v_res->>'storage_path' like v_proj::text || '/%');
  begin perform public.doc_ticket_open(v_t); v_err := null; exception when others then v_err := sqlerrm; end;
  perform pg_temp.ok('the same ticket does not open twice', v_err = 'err.ticket');
  update public.doc_reads set ticket_expires_at = now() - interval '1 second' where file_id = f2;
  begin perform public.doc_ticket_open(pg_temp.ticket(f2)); v_err := null; exception when others then v_err := sqlerrm; end;
  perform pg_temp.ok('an expired ticket does not open', v_err = 'err.ticket');
  begin perform public.doc_ticket_open(gen_random_uuid()); v_err := null; exception when others then v_err := sqlerrm; end;
  perform pg_temp.ok('an unknown ticket does not open', v_err = 'err.ticket');

  -- what the reader found
  v_facts := '{"doc_kind":"minor","player_name":"ראשון דוגמה","signed_on":"2026-07-20","starts_on":"2026-08-01","ends_on":"2027-06-30",
    "pay":[{"season":"2026/27","monthly":2000,"months":10,"total":20000,"kind":"salary"}],
    "id_number":"012345678","parents":{"father":"אב לדוגמה"},"guardians":["אפוטרופוס לדוגמה"],"address":"רחוב לדוגמה 1","phone":"050-1234567",
    "signatures":{"player":true,"parents":false,"club":true,"budget_control":false},"is_minor":true,"handwritten":true,
    "confidence":{"monthly":"high","months":"low","total":"high","ends_on":"low","signed":"high"},
    "notes":"מספר 123456789 בטופס, טלפון 052-123-4567, נוסף: 98765432","option":{"exists":false,"text":"ת.ז 87654321"}}';
  v_res := public.doc_read_finish(f1, 'claude-opus-5-5', 3, 1000, 500, v_facts);
  perform pg_temp.ok('finishing a file posts the next one', pg_temp.posts() = 3 and (select status from public.doc_reads where file_id = f3) = 'reading');
  select facts into v_facts from public.doc_reads where file_id = f1;
  perform pg_temp.ok('cleaning: identity number, parents, guardians, address and phone are gone',
    not (v_facts ? 'id_number' or v_facts ? 'parents' or v_facts ? 'guardians' or v_facts ? 'address' or v_facts ? 'phone'));
  perform pg_temp.ok('cleaning: runs of 8 and 9 digits and phone numbers inside text become •••',
    v_facts::text !~ '\d{8}' and v_facts::text not like '%052-123-4567%' and v_facts->>'notes' like '%•••%' and v_facts->'option'->>'text' like '%•••%');
  perform pg_temp.ok('cleaning keeps everything else', v_facts->>'doc_kind' = 'minor' and (v_facts->'pay'->0->>'monthly')::int = 2000 and v_facts->'signatures'->>'parents' = 'false');
  perform pg_temp.ok('the read is done, with tokens and cost', (select status = 'done' and pages = 3 and input_tokens = 1000 and cost_micro = 14000 from public.doc_reads where file_id = f1));
  perform pg_temp.ok('one usage row, its cost, and the person who asked for the run',
    (select count(*) = 1 and sum(cost_micro) = 14000 and bool_and(kind = 'doc' and ref = f1 and user_id = v_owner) from public.ai_usage));
  perform pg_temp.ok('claims are written from the document with their confidence',
    (select count(*) from public.contract_claims where file_id = f1 and source = 'document') = 6
    and (select confidence from public.contract_claims where file_id = f1 and field = 'monthly_agorot') = 'high'
    and (select confidence from public.contract_claims where file_id = f1 and field = 'pay_months') = 'low'
    and (select confidence from public.contract_claims where file_id = f1 and field = 'starts_on') = 'low'
    and (select value from public.contract_claims where file_id = f1 and field = 'monthly_agorot') = '2000'
    and (select origin from public.contract_claims where file_id = f1 and field = 'signed') = 'חוזי נוער/ראשון דוגמה/א.pdf');
  perform pg_temp.ok('a minor''s contract the parents did not sign decides nothing: the sheet''s 1500 and 15000 stay',
    (select monthly_agorot = 150000 and season_total_agorot = 1500000 from public.contracts where id = v_c) and not public.doc_binding(f1));
  perform pg_temp.ok('what it says waits in the review list, marked as not binding',
    exists (select 1 from public.review_items where kind = 'doc_differs' and contract_id = v_c and file_id = f1
             and data->>'field' = 'monthly_agorot' and data->>'binding' = 'false' and data->>'shown' = '150000'));
  perform pg_temp.ok('a letter, a release and a paper of no known kind are not contracts; an annex is',
    not public.doc_kind_is_contract('letter') and not public.doc_kind_is_contract('release') and not public.doc_kind_is_contract(null) and public.doc_kind_is_contract('annex'));
  -- the same paper once the club did not sign it, and once everybody did
  update public.doc_reads set facts = jsonb_set(jsonb_set(facts, '{signatures,parents}', 'true'), '{signatures,club}', 'false') where file_id = f1;
  perform pg_temp.ok('a contract the club did not sign is not binding', not public.doc_binding(f1));
  update public.doc_reads set facts = jsonb_set(facts, '{signatures,club}', 'true') where file_id = f1;
  perform public.doc_apply_inner(f1);
  perform public.contracts_build();
  perform pg_temp.ok('a sure, signed document beats the sheet: monthly 2000 and total 20000 instead of 1500 and 15000',
    public.doc_binding(f1) and (select monthly_agorot = 200000 and season_total_agorot = 2000000 from public.contracts where id = v_c));
  perform pg_temp.ok('the sheet that says otherwise is put in the review list, pointing at the document that decided',
    exists (select 1 from public.review_items where kind = 'sheet_vs_doc' and contract_id = v_c and file_id = f1
             and data->>'field' = 'monthly_agorot' and data->>'shown' = '200000' and data->'values'->0->>'norm' = '150000')
    and not exists (select 1 from public.review_items ri where ri.kind = 'doc_differs' and ri.contract_id = v_c and ri.data->>'field' = 'monthly_agorot' and ri.status = 'open'));
  perform pg_temp.ok('a document that is not sure changes nothing: the end stays the sheet''s', (select ends_on = '2028-05-31' and ends_approx from public.contracts where id = v_c));
  perform pg_temp.ok('the change is logged as coming from the document', exists (select 1 from public.change_log where contract_id = v_c and field = 'monthly_agorot' and source = 'document' and new_value = '200000'));
  perform public.contracts_build();
  perform pg_temp.ok('loading the sheets again keeps the document''s value', (select monthly_agorot from public.contracts where id = v_c) = 200000);
  perform pg_temp.ok('the queue says which file decides values', (select binding from public.doc_queue() where file_id = f1) and not (select binding from public.doc_queue() where file_id = f2));
  perform public.review_decide((select ri.id from public.review_items ri where ri.kind = 'sheet_vs_doc' and ri.contract_id = v_c and ri.data->>'field' = 'season_total_agorot'), 'accept', null, null);
  perform pg_temp.ok('keeping the signed contract''s value there is a person''s decision too', (select season_total_agorot from public.contracts where id = v_c) = 2000000
    and exists (select 1 from public.contract_claims where contract_id = v_c and field = 'season_total_agorot' and source = 'manual'));
  delete from public.contract_claims where contract_id = v_c and field = 'season_total_agorot' and source = 'manual';
  perform public.review_decide((select ri.id from public.review_items ri where ri.kind = 'sheet_vs_doc' and ri.contract_id = v_c and ri.data->>'field' = 'monthly_agorot'), 'accept', '1500', null);
  perform pg_temp.ok('choosing the sheet''s value in the review list makes it a person''s decision', (select monthly_agorot from public.contracts where id = v_c) = 150000
    and exists (select 1 from public.contract_claims where contract_id = v_c and field = 'monthly_agorot' and source = 'manual'));
  perform public.contract_update(v_c, '{"monthly_agorot":180000}');
  perform public.contracts_build();
  perform pg_temp.ok('a person''s decision beats the document', (select monthly_agorot from public.contracts where id = v_c) = 180000);

  -- busy: wait and try again
  perform public.doc_ticket_open(pg_temp.ticket(f3));
  perform public.doc_read_fail(f3, 'http 429 rate_limit_error', 120);
  perform pg_temp.ok('"try later" puts the file back with a time to try again, and it is not an attempt',
    (select status = 'queued' and next_try_at > now() + interval '100 seconds' and attempts = 0 and waits = 1 from public.doc_reads where file_id = f3));
  perform public.doc_tick();
  perform pg_temp.ok('the tick does not start it before its time', pg_temp.posts() = 3 and (select status from public.doc_reads where file_id = f3) = 'queued');
  update public.doc_reads set next_try_at = now() - interval '1 second' where file_id = f3;
  perform public.doc_tick();
  perform pg_temp.ok('after its time the tick starts it', pg_temp.posts() = 4 and (select status from public.doc_reads where file_id = f3) = 'reading');
  perform public.doc_read_finish(f3, 'claude-opus-5-5', 1, 400, 100, '{"pay":[{"monthly":950,"months":10}],"confidence":{"monthly":"medium"}}');

  -- stuck
  update public.doc_reads set started_at = now() - interval '7 minutes' where file_id = f2;
  perform public.doc_tick();
  perform pg_temp.ok('a file reading for over 6 minutes is taken back and started again', pg_temp.posts() = 5 and (select status = 'reading' and attempts = 2 from public.doc_reads where file_id = f2));
  update public.doc_reads set started_at = now() - interval '7 minutes' where file_id = f2;
  perform public.doc_tick();
  update public.doc_reads set started_at = now() - interval '7 minutes' where file_id = f2;
  perform public.doc_tick();
  perform pg_temp.ok('its 3rd attempt that hangs fails it', (select status = 'failed' and error = 'err.timeout' and attempts = 3 from public.doc_reads where file_id = f2) and pg_temp.posts() = 6);
  perform pg_temp.ok('the run is done when every file is done or failed', (select status = 'done' and finished_at is not null from public.doc_runs where id = v_run));

  -- a second reading of the same file replaces what it said
  perform public.doc_read_finish(f1, 'claude-opus-5-5', 3, 1000, 200, '{"pay":[{"monthly":2100}],"confidence":{"monthly":"high"}}');
  perform pg_temp.ok('a second reading replaces the file''s claims', (select count(*) from public.contract_claims where file_id = f1) = 1
    and (select value from public.contract_claims where file_id = f1) = '2100');
  perform pg_temp.ok('and the person''s decision still stands', (select monthly_agorot from public.contracts where id = v_c) = 180000);
  perform pg_temp.ok('the total goes back to the sheet once no sure document speaks of it', (select season_total_agorot from public.contracts where id = v_c) = 1500000);

  -- a changed file waits to be read again; stop
  update public.files set modified_at = now() where id = f1;
  perform pg_temp.ok('a file changed since it was read is queued again', (select status from public.doc_queue() where file_id = f1) = 'queued');
  -- (audit D11: three hangs of the same file version are three costly failures; such a file waits for an explicit retry.
  --  The cap itself is tested in test_audit_engines.sql; here the retry's reset is done by hand to keep this story.)
  perform pg_temp.ok('audit: after its 3rd costly failure the file is held for an explicit retry', (select status from public.doc_queue() where file_id = f2) = 'held');
  update public.doc_reads set costly_fails = 0 where file_id = f2;
  v_res := public.doc_run_request('read', 1);
  v_run := (v_res->>'run_id')::uuid;
  perform pg_temp.ok('a new run takes the changed file and the failed one, and reads one at a time',
    (v_res->>'files_total')::int = 2 and pg_temp.posts() = 7 and (select count(*) from public.doc_reads where run_id = v_run and status = 'reading') = 1);
  perform public.doc_run_stop(v_run);
  perform pg_temp.ok('stop: the run is stopped and the file still waiting leaves it',
    (select status = 'stopped' and stop_reason = 'manual' from public.doc_runs where id = v_run)
    and (select count(*) from public.doc_reads where run_id = v_run and status = 'queued') = 0
    and (select run_id is null and status = 'queued' from public.doc_reads where file_id = f2));
  perform public.doc_tick();
  perform pg_temp.ok('a stopped run starts nothing more', pg_temp.posts() = 7);

  -- counting
  v_res := public.doc_run_request('count', 1);
  v_run := (v_res->>'run_id')::uuid;
  perform pg_temp.ok('a count run takes the unread file without a count', (v_res->>'files_total')::int = 1 and pg_temp.posts() = 8);
  v_res := public.doc_ticket_open(pg_temp.ticket(f2));
  perform pg_temp.ok('its ticket says count', v_res->>'mode' = 'count');
  perform public.doc_estimate_save(f2, 5000);
  perform pg_temp.ok('the count is kept, the file waits unread, the run is done',
    (select est_input_tokens = 5000 and status = 'queued' and run_id is null from public.doc_reads where file_id = f2)
    and (select status from public.doc_runs where id = v_run) = 'done');
  v_res := public.doc_run_state();
  perform pg_temp.ok('the state for the screen: cost so far, tokens and cost estimated for what waits',
    (v_res->>'cost_micro')::bigint > 0 and (v_res->>'est_input_tokens')::int >= 5000 and (v_res->>'est_cost_micro')::bigint >= 20000 and v_res->'last' is not null);
  perform pg_temp.ok('the queue tells run, attempts and next try', (select attempts from public.doc_queue() where file_id = f2) = 0);

  -- started by the database owner
  v_res := public.doc_run_start_system('read', 1, null);
  perform pg_temp.ok('the owner of the database can start a run with nobody named', (select requested_by is null from public.doc_runs where id = (v_res->>'run_id')::uuid));

  -- who may call what, through the real roles
  perform pg_temp.ok('a coach cannot ask for a run', pg_temp.try_as('authenticated', v_coach, 'select public.doc_run_request(''read'', 1)') = 'ERROR err.admin_only');
  perform pg_temp.ok('a coach sees no queue and no runs', pg_temp.try_as('authenticated', v_coach, 'select count(*) from public.doc_queue()') = '0'
    and pg_temp.try_as('authenticated', v_coach, 'select count(*) from public.doc_runs') = '0');
  perform pg_temp.ok('a signed-in user cannot call the reader''s functions',
    pg_temp.try_as('authenticated', v_owner, format('select public.doc_ticket_open(%L)', gen_random_uuid())) = 'DENIED'
    and pg_temp.try_as('authenticated', v_owner, format('select public.doc_read_finish(%L, ''x'', 1, 1, 1, ''{}'')', f1)) = 'DENIED'
    and pg_temp.try_as('authenticated', v_owner, format('select public.doc_read_fail(%L, ''x'')', f1)) = 'DENIED'
    and pg_temp.try_as('authenticated', v_owner, format('select public.doc_estimate_save(%L, 1)', f1)) = 'DENIED');
  perform pg_temp.ok('a signed-in user cannot run the tick or start a system run',
    pg_temp.try_as('authenticated', v_owner, 'select public.doc_tick()') = 'DENIED'
    and pg_temp.try_as('authenticated', v_owner, 'select public.doc_run_start_system()') = 'DENIED');
  perform pg_temp.ok('the reader''s functions belong to the service role; the tick and the system run to nobody',
    has_function_privilege('service_role', 'public.doc_ticket_open(uuid)', 'execute')
    and has_function_privilege('service_role', 'public.doc_read_fail(uuid,text,int,text,int,int)', 'execute')
    and not has_function_privilege('service_role', 'public.doc_tick()', 'execute')
    and not has_function_privilege('service_role', 'public.doc_run_start_system(text,int,uuid)', 'execute'));
  perform pg_temp.ok('the owner reads the reads but never a ticket',
    pg_temp.try_as('authenticated', v_owner, 'select count(*) from public.doc_reads')::int = 3
    and pg_temp.try_as('authenticated', v_owner, 'select count(ticket) from public.doc_reads') = 'DENIED');
  perform pg_temp.ok('nobody signed in reads the system settings', pg_temp.try_as('authenticated', v_owner, 'select count(*) from public.system_config') = 'DENIED');
  perform pg_temp.ok('the tick is scheduled every minute', (select schedule = '* * * * *' and command like '%doc_tick()%' from cron.job where jobname = 'doc_tick'));
end $$;
rollback;
