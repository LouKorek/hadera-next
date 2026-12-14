-- The assistant's read path, conversations and the cost of AI. The read path is attacked as the strongest user (the
-- owner): every way around the rules must be refused, and what does come back is exactly what the screens show to each
-- person. Invented names only. Rolls back.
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
-- a question through the read path, as a signed-in user: the answer, or ERR <code> | <detail>
create or replace function pg_temp.ask(p_user uuid, p_q text) returns text language plpgsql as $$
declare v json; d text;
begin
  perform set_config('request.jwt.claim.sub', coalesce(p_user::text, ''), true);
  set local role authenticated;
  begin
    v := public.assistant_sql(p_q);
  exception when insufficient_privilege then reset role; return 'DENIED';
  when others then get stacked diagnostics d = pg_exception_detail; reset role; return 'ERR ' || sqlerrm || ' | ' || coalesce(d, '');
  end;
  reset role; return v::text;
end $$;
create or replace function pg_temp.refused(p_user uuid, p_q text) returns boolean language sql as $$ select pg_temp.ask(p_user, p_q) like 'ERR err.%' $$;
create or replace function pg_temp.rows(p_user uuid, p_q text) returns int language sql as $$ select (pg_temp.ask(p_user, p_q)::json->>'row_count')::int $$;
create or replace function pg_temp.val(p_user uuid, p_q text) returns text language sql as $$ select (pg_temp.ask(p_user, p_q)::json->'rows'->0->>0) $$;
create or replace function pg_temp.n(p_user uuid, p_type text) returns int language sql as $$
  select count(*)::int from public.notifications where user_id = p_user and type = p_type $$;
create or replace function net.http_post(url text, body jsonb default '{}', params jsonb default '{}', headers jsonb default '{}', timeout_milliseconds int default 1000)
returns bigint language sql as $$ select 1::bigint $$;
create temp table ids (k text primary key, id uuid);
grant select on ids to authenticated;

do $$
declare v_proj uuid; v_season uuid; v_owner uuid; v_admin uuid; v_fin uuid; v_coach uuid; v_view uuid; v_mgr uuid; v_noar uuid; v_other uuid;
  v_txt text; v_n int; v_t1 uuid; v_t2 uuid; v_res jsonb; v_cost bigint; v_sc jsonb; q text;
begin
  select id into v_proj from public.projects where slug = 'hadera';
  select id into v_season from public.seasons where project_id = v_proj and is_current;
  select id into v_noar from public.teams where project_id = v_proj and name = 'נוער';
  select id into v_other from public.teams where project_id = v_proj and name = 'נערים ב על';
  perform public.setup_owner('owner1', 'Owner One');
  select id into v_owner from public.profiles where username = 'owner1';
  perform pg_temp.as_user(v_owner);
  v_admin := (public.admin_create_user('admin1', 'Admin One', 'admin')->>'id')::uuid;
  v_fin := (public.admin_create_user('fin1', 'Finance One', 'finance')->>'id')::uuid;
  v_coach := (public.admin_create_user('coach1', 'Coach One', 'coach', null, '{}', array[v_noar])->>'id')::uuid;
  v_view := (public.admin_create_user('view1', 'Viewer One', 'observer')->>'id')::uuid;
  v_mgr := (public.admin_create_user('mgr1', 'Manager One', 'dept_manager', null, '{}', array[v_noar])->>'id')::uuid;
  -- a coach does not have the assistant by role; the owner opens it for this one (to see that the scope holds)
  perform public.admin_set_access(v_coach, 'assistant', 1);
  insert into ids values ('owner', v_owner), ('admin', v_admin), ('fin', v_fin), ('coach', v_coach), ('view', v_view), ('mgr', v_mgr);

  perform public.import_sheet_rows('lists.xls', format('[
    {"sheet":"נוער","kind":"roster","key":"1","roster":{"full_name":"דוגמה ראשון","team":"נוער"},"data":{"monthly":"1500","pay_months":"10","signed":"כן"}},
    {"sheet":"נוער","kind":"roster","key":"2","roster":{"full_name":"דוגמה שני","team":"נוער"},"data":{"monthly":"600","end":"%s"}},
    {"sheet":"נערים ב על","kind":"roster","key":"3","roster":{"full_name":"דוגמה שלישי","team":"נערים ב על"},"data":{"monthly":"500","end":"%s"}}]',
    to_char(current_date + 30, 'DD.MM.YYYY'), to_char(current_date + 20, 'DD.MM.YYYY'))::jsonb);
  perform public.import_sheet_rows('pay.xls', '[
    {"sheet":"שחקנים","kind":"player_pay","key":"5","roster":{"full_name":"דוגמה ראשון","team":"נוער"},"data":{"paid":{"2026-08":500}}}]');
  perform public.contracts_build();
  perform public.payments_build();
  -- a private detail that must never come back to anyone through the assistant
  insert into public.player_private (player_id, project_id, id_number, address)
  select id, v_proj, '000000018', 'רחוב לדוגמה 1' from public.players where name_key = public.name_key('דוגמה ראשון');

  -- ── A. what comes back is what the screens show, to each person ──
  perform pg_temp.ok('owner: contracts of the season = the contracts screen',
    pg_temp.val(v_owner, 'select count(*) from contracts where current_season') = (select count(*)::text from public.contracts_list(v_season)));
  perform pg_temp.ok('owner: the shown monthly pay is the one value of the contracts screen',
    pg_temp.val(v_owner, 'select sum(monthly_agorot) from contracts where current_season') = (select sum(monthly_agorot)::text from public.contracts_list(v_season)));
  perform pg_temp.as_user(v_fin);
  v_txt := (select count(*)::text from public.payments_table(v_season));
  perform pg_temp.ok('finance: pay per player = the payments screen', pg_temp.val(v_fin, 'select count(*) from pay_status where current_season') = v_txt);
  v_txt := (select sum(due_to_date_agorot - paid_agorot)::text from public.payments_table(v_season));
  perform pg_temp.ok('finance: the balance owed = the payments screen', pg_temp.val(v_fin, 'select sum(balance_agorot) from pay_status where current_season') = v_txt);
  perform pg_temp.ok('finance: no AI costs (owner and admin only)', pg_temp.ask(v_fin, 'select count(*) from ai_usage') like '%"not_available": ["ai_usage"]%');
  perform pg_temp.as_user(v_coach);
  v_txt := (select count(*)::text from public.squad_list(v_season));
  perform pg_temp.ok('coach of one team: the squad = what the squads screen shows him', pg_temp.val(v_coach, 'select count(*) from squad where current_season') = v_txt
    and v_txt = '2');
  perform pg_temp.ok('coach: only his team, never the other', pg_temp.val(v_coach, 'select count(*) from squad where team_id = ''' || v_other || '''') = '0'
    and pg_temp.val(v_coach, 'select count(*) from players') = pg_temp.try_as('authenticated', v_coach, 'select count(*)::text from public.players')
    and pg_temp.val(v_coach, 'select count(*) from players') = '2');
  perform pg_temp.ok('coach: contracts and pay are not his: empty, and said so',
    pg_temp.val(v_coach, 'select count(*) from contracts') = '0' and pg_temp.ask(v_coach, 'select * from pay_status') like '%"not_available": ["pay_status"]%');
  perform pg_temp.as_user(v_mgr);
  v_txt := (select count(*)::text from public.review_list());
  perform pg_temp.ok('department manager: the review list = his review screen', pg_temp.val(v_mgr, 'select count(*) from review') = v_txt);
  perform pg_temp.as_user(v_owner);
  perform pg_temp.ok('owner: dates that need a decision = the deadlines screen',
    pg_temp.val(v_owner, 'select count(*) from deadlines') = (select count(*)::text from public.deadlines_list()));
  perform pg_temp.ok('a viewer without the assistant is turned away', pg_temp.ask(v_view, 'select 1') like 'ERR err.not_allowed%');
  perform pg_temp.ok('signed out: no read path, no schema, no conversations', pg_temp.try_as('anon', null, 'select public.assistant_sql(''select 1'')::text') = 'DENIED'
    and pg_temp.try_as('anon', null, 'select public.assistant_schema()::text') = 'DENIED' and pg_temp.try_as('anon', null, 'select count(*) from public.assistant_threads') = 'DENIED');
  perform pg_temp.ok('columns come back in the order asked, rows as arrays', pg_temp.ask(v_owner, 'select label, is_current from seasons') like '%"columns": ["label", "is_current"]%');

  -- ── B. every way around the rules, as the owner ──
  perform pg_temp.ok('personal details: player_private refused', pg_temp.ask(v_owner, 'select * from player_private') like 'ERR err.ai_forbidden%');
  perform pg_temp.ok('schema-qualified: public.player_private refused', pg_temp.ask(v_owner, 'select id_number from public.player_private') like 'ERR err.ai_forbidden%');
  perform pg_temp.ok('quoted names: "player_guardians" and "PUBLIC"."players" refused', pg_temp.refused(v_owner, 'select * from "player_guardians"')
    and pg_temp.refused(v_owner, 'select * from "PUBLIC"."players"'));
  perform pg_temp.ok('inside a CTE', pg_temp.ask(v_owner, 'with x as (select * from player_guardians) select * from x') like 'ERR err.ai_forbidden%');
  perform pg_temp.ok('inside a subquery: auth.users refused', pg_temp.ask(v_owner, 'select (select count(*) from auth.users)') like 'ERR err.ai_forbidden%');
  perform pg_temp.ok('the catalog: pg_catalog.pg_proc, pg_settings, information_schema refused', pg_temp.refused(v_owner, 'select prosrc from pg_catalog.pg_proc')
    and pg_temp.refused(v_owner, 'select * from pg_settings') and pg_temp.refused(v_owner, 'select * from information_schema.tables'));
  perform pg_temp.ok('settings, keys, tickets, audit: system_config, push_keys, doc_reads, audit_log refused', pg_temp.refused(v_owner, 'select * from system_config')
    and pg_temp.refused(v_owner, 'select private_jwk from push_keys') and pg_temp.refused(v_owner, 'select ticket from doc_reads') and pg_temp.refused(v_owner, 'select * from audit_log'));
  perform pg_temp.ok('vault, net, cron, storage refused', pg_temp.refused(v_owner, 'select * from vault.decrypted_secrets') and pg_temp.refused(v_owner, 'select * from net.http_request_queue')
    and pg_temp.refused(v_owner, 'select * from cron.job') and pg_temp.refused(v_owner, 'select * from storage.objects'));
  perform pg_temp.ok('stacked statements refused', pg_temp.ask(v_owner, 'select 1; delete from players') like 'ERR err.ai_one_statement%'
    and pg_temp.ask(v_owner, 'select 1; select 2') like 'ERR err.ai_one_statement%');
  perform pg_temp.ok('a statement hidden in comments does not run', pg_temp.val(v_owner, 'select count(*) /* ; delete from players */ from players -- ; drop table players') = '3'
    and (select count(*) from public.players) = 3);
  perform pg_temp.ok('a statement hidden in a string does not run', pg_temp.val(v_owner, 'select ''x''''; delete from players; --''') = 'x''; delete from players; --'
    and pg_temp.val(v_owner, E'select E''\\''; delete from players; --''') = '''; delete from players; --' and (select count(*) from public.players) = 3);
  perform pg_temp.ok('copy, do, set role, reset role refused', pg_temp.refused(v_owner, 'copy players to stdout') and pg_temp.refused(v_owner, 'do $x$ begin delete from players; end $x$')
    and pg_temp.refused(v_owner, 'set role postgres') and pg_temp.refused(v_owner, 'reset role') and pg_temp.refused(v_owner, 'set local role service_role'));
  perform pg_temp.ok('set_config and current_setting refused (no other identity, no settings)', pg_temp.refused(v_owner, 'select set_config(''role'', ''postgres'', false)')
    and pg_temp.refused(v_owner, 'select set_config(''request.jwt.claim.sub'', ''x'', true)') and pg_temp.refused(v_owner, 'select current_setting(''request.headers'')'));
  perform pg_temp.ok('the system''s RPCs: contract_update, public.contract_update, payment_add refused', pg_temp.ask(v_owner, 'select contract_update(null, ''{}'')') like 'ERR err.ai_function%'
    and pg_temp.refused(v_owner, 'select public.contract_update(null, ''{}'')') and pg_temp.refused(v_owner, 'select payment_add(null, null, 1, null, null)'));
  perform pg_temp.ok('net.http_post, pg_read_file, pg_sleep, dblink, lo_import, query_to_xml refused', pg_temp.refused(v_owner, 'select net.http_post(''https://example.com'')')
    and pg_temp.refused(v_owner, 'select pg_read_file(''/etc/passwd'')') and pg_temp.refused(v_owner, 'select pg_sleep(10)')
    and pg_temp.refused(v_owner, 'select dblink(''host=x'', ''select 1'')') and pg_temp.refused(v_owner, 'select lo_import(''/etc/passwd'')')
    and pg_temp.refused(v_owner, 'select query_to_xml(''select * from player_private'', true, true, '''')'));
  perform pg_temp.ok('a quoted call or a call through a dot refused', pg_temp.ask(v_owner, 'select "lower"(''A'')') like 'ERR err.ai_function%'
    and pg_temp.ask(v_owner, 'select x.lower(''A'') from teams x') like 'ERR err.ai_function%');
  perform pg_temp.ok('set-returning functions that are not listed refused', pg_temp.ask(v_owner, 'select * from jsonb_to_recordset(''[]'') as t(a int)') like 'ERR err.ai_function%'
    and pg_temp.refused(v_owner, 'select * from pg_ls_dir(''.'')'));
  perform pg_temp.ok('writing in any form refused', pg_temp.refused(v_owner, 'insert into teams (name) values (''x'')')
    and pg_temp.refused(v_owner, 'with d as (delete from teams returning *) select * from d') and pg_temp.refused(v_owner, 'select * from teams for update')
    and pg_temp.refused(v_owner, 'select * into newtable from teams') and pg_temp.refused(v_owner, 'table teams'));
  perform pg_temp.ok('dollar quotes and parameters refused', pg_temp.refused(v_owner, 'select $1') and pg_temp.refused(v_owner, 'select $q$x$q$'));
  perform pg_temp.ok('breaking out of the frame with a parenthesis refused', pg_temp.ask(v_owner, 'select 1) q0 union select 2 from (select 1') like 'ERR err.ai_sql%');
  perform pg_temp.ok('recursion refused', pg_temp.refused(v_owner, 'with recursive r(n) as (select 1 union all select n + 1 from r) select count(*) from r'));
  perform pg_temp.ok('a real table reached by search path is stopped by the plan check', pg_temp.ask(v_owner, 'select * from ids') like 'ERR err.ai_forbidden%ids%');
  perform pg_temp.ok('a name that is not a dataset is unknown', pg_temp.ask(v_owner, 'select * from files') like 'ERR err.ai_sql%');
  perform pg_temp.ok('a cartesian blow-up is refused before it runs', pg_temp.ask(v_owner, 'select count(*) from generate_series(1, 100000000) a') like 'ERR err.ai_too_large%');
  perform pg_temp.ok('at most 200 rows, and the cut is said', pg_temp.rows(v_owner, 'select g from generate_series(1, 1000) g') = 200
    and pg_temp.ask(v_owner, 'select g from generate_series(1, 1000) g') like '%"cut": true%');
  perform pg_temp.ok('a huge answer is refused', pg_temp.ask(v_owner, 'select string_agg(name, '','') from teams, generate_series(1, 4000)') like 'ERR err.ai_too_large%');
  perform pg_temp.ok('it runs read only', pg_temp.ask(v_owner, 'select 1') like '%"read_only": true%');
  perform pg_temp.ok('a too long question refused', pg_temp.ask(v_owner, 'select 1 ' || repeat(' ', 5000)) like 'ERR err.ai_query_long%');
  perform pg_temp.ok('nothing personal anywhere in what comes back', pg_temp.ask(v_owner, 'select * from players') not like '%000000018%'
    and pg_temp.ask(v_owner, 'select * from squad') not like '%רחוב לדוגמה%');

  -- ── C. the layers under the text: the role itself can do nothing ──
  perform pg_temp.ok('assistant_reader reads no table of the system', pg_temp.try_as('assistant_reader', v_owner, 'select count(*)::text from public.players') = 'DENIED'
    and pg_temp.try_as('assistant_reader', v_owner, 'select count(*)::text from public.player_private') = 'DENIED'
    and pg_temp.try_as('assistant_reader', v_owner, 'select count(*)::text from assistant.players') = 'DENIED');
  perform pg_temp.ok('assistant_reader calls no function of the system', pg_temp.try_as('assistant_reader', v_owner, 'select public.can(''contracts'')::text') = 'DENIED'
    and pg_temp.try_as('assistant_reader', v_owner, 'select public.contract_update(null, ''{}'')::text') = 'DENIED'
    and pg_temp.try_as('assistant_reader', v_owner, 'select count(*)::text from public.payments_table(null)') = 'DENIED');
  perform pg_temp.ok('the question runs as assistant_reader, not as the user', (select r.rolname from pg_proc p join pg_roles r on r.oid = p.proowner
     where p.oid = 'assistant.run(text,jsonb)'::regprocedure) = 'assistant_reader' and (select prosecdef from pg_proc where oid = 'assistant.run(text,jsonb)'::regprocedure));
  perform pg_temp.ok('assistant_reader: no login, no bypass, no role of the API', (select not rolcanlogin and not rolbypassrls and not rolinherit from pg_roles where rolname = 'assistant_reader')
    and not pg_has_role('assistant_reader', 'authenticated', 'member') and not pg_has_role('assistant_reader', 'service_role', 'member'));
  perform pg_temp.ok('the copy is made as the user: assistant_sql is security invoker', not (select prosecdef from pg_proc where oid = 'public.assistant_sql(text)'::regprocedure));

  -- ── D. the schema the model gets ──
  perform pg_temp.as_user(v_coach);
  set local role authenticated;
  v_sc := public.assistant_schema();
  reset role;
  perform pg_temp.ok('the schema lists every dataset, from the catalog', jsonb_array_length(v_sc->'datasets') = (select count(*) from assistant.datasets)
    and not exists (select 1 from jsonb_array_elements(v_sc->'datasets') d where jsonb_array_length(d->'columns') = 0));
  perform pg_temp.ok('the schema names no forbidden object and no personal column', not exists (
      select 1 from jsonb_array_elements(v_sc->'datasets') d, jsonb_array_elements(d->'columns') c
       where d->>'name' = any (assistant.forbidden_names()) or c->>0 = any (assistant.forbidden_names())
          or c->>0 in ('id_number', 'address', 'phone', 'notes', 'endpoint', 'auth', 'facts', 'ticket') or d->>'name' like 'pg\_%'));
  perform pg_temp.ok('the schema says what this person may read (coach: squad yes, contracts no)',
    (select (d->>'available')::boolean from jsonb_array_elements(v_sc->'datasets') d where d->>'name' = 'squad')
    and not (select (d->>'available')::boolean from jsonb_array_elements(v_sc->'datasets') d where d->>'name' = 'contracts'));
  perform pg_temp.ok('every column of every dataset is a built-in type', not exists (
    select 1 from pg_attribute a join pg_class c on c.oid = a.attrelid join pg_type t on t.oid = a.atttypid
     where c.relnamespace = 'assistant'::regnamespace and c.relkind = 'v' and a.attnum > 0 and t.typnamespace <> 'pg_catalog'::regnamespace));
  perform pg_temp.ok('every dataset and money column has its meaning written', not exists (
    select 1 from pg_class c where c.relnamespace = 'assistant'::regnamespace and c.relkind = 'v' and obj_description(c.oid, 'pg_class') is null)
    and not exists (select 1 from pg_attribute a join pg_class c on c.oid = a.attrelid where c.relnamespace = 'assistant'::regnamespace and c.relkind = 'v'
                     and a.attname like '%agorot%' and col_description(c.oid, a.attnum) is null and c.relname not in ('pay_months', 'clauses')));

  -- ── E. conversations are private ──
  v_res := public.assistant_turn_begin(v_fin, null, 'כמה שחקנים יש?');
  v_t1 := (v_res->>'thread_id')::uuid;
  perform public.assistant_turn_finish(v_fin, v_t1, 'יש 3 שחקנים.', '[{"kind":"stat"}]', null, 'claude-opus-5-5', 1000, 100, 6000, 2);
  v_res := public.assistant_turn_begin(v_owner, null, 'מה ההתחייבות?');
  v_t2 := (v_res->>'thread_id')::uuid;
  perform pg_temp.ok('a new thread takes the question as its title, and the question is saved',
    (select title from public.assistant_threads where id = v_t1) = 'כמה שחקנים יש?' and (select count(*) from public.assistant_messages where thread_id = v_t1) = 2);
  perform pg_temp.ok('a person sees only their own threads and messages', pg_temp.try_as('authenticated', v_fin, 'select count(*)::text from public.assistant_threads') = '1'
    and pg_temp.try_as('authenticated', v_fin, 'select count(*)::text from public.assistant_messages') = '2');
  perform pg_temp.ok('the owner does not read anyone else''s conversation', pg_temp.try_as('authenticated', v_owner, 'select count(*)::text from public.assistant_threads where id = ''' || v_t1 || '''') = '0'
    and pg_temp.try_as('authenticated', v_owner, 'select count(*)::text from public.assistant_messages where thread_id = ''' || v_t1 || '''') = '0');
  perform pg_temp.ok('nobody renames or deletes another''s thread', pg_temp.try_as('authenticated', v_owner, format('select public.assistant_thread_delete(%L)::text', v_t1)) like 'ERROR err.not_found%'
    and pg_temp.try_as('authenticated', v_owner, format('select public.assistant_thread_rename(%L, %L)::text', v_t1, 'x')) like 'ERROR err.not_found%');
  perform pg_temp.ok('a question cannot continue another person''s thread', (select count(*) from (select 1) x where
    pg_temp.try_as('postgres', null, format('select public.assistant_turn_begin(%L, %L, %L)::text', v_owner, v_t1, 'x')) like 'ERROR err.not_found%') = 1);
  v_txt := pg_temp.try_as('authenticated', v_fin, format('select public.assistant_thread_rename(%L, %L)::text', v_t1, 'שם חדש'));
  perform pg_temp.ok('a person renames their own thread', v_txt = '' and (select title from public.assistant_threads where id = v_t1) = 'שם חדש');
  perform pg_temp.ok('the history comes with the next question', jsonb_array_length(public.assistant_turn_begin(v_fin, v_t1, 'ועוד?')->'history') = 2);
  perform pg_temp.ok('writing a turn or usage is the service''s alone', pg_temp.try_as('authenticated', v_fin, format('select public.assistant_turn_begin(%L, null, %L)::text', v_fin, 'x')) = 'DENIED'
    and pg_temp.try_as('authenticated', v_fin, format('select public.assistant_usage_add(%L, %L, 1, 1)::text', v_fin, 'claude-opus-5-5')) = 'DENIED'
    and pg_temp.try_as('authenticated', v_fin, 'select count(*)::text from public.assistant_messages where false') = '0');
  perform pg_temp.ok('a viewer without the assistant cannot begin a question', (select count(*) from (select 1) x where
    pg_temp.try_as('postgres', null, format('select public.assistant_turn_begin(%L, null, %L)::text', v_view, 'x')) like 'ERROR err.not_allowed%') = 1);
  perform pg_temp.try_as('authenticated', v_fin, format('select public.assistant_thread_delete(%L)::text', v_t1));
  perform pg_temp.ok('deleting a thread deletes its messages', not exists (select 1 from public.assistant_messages where thread_id = v_t1));

  -- ── F. cost: counted by the system, the target, once a month each ──
  v_cost := public.assistant_usage_add(v_owner, 'claude-opus-5-5', 1000, 100, v_t2);
  perform pg_temp.ok('a model call is counted: tokens × price (1000 in, 100 out on Opus = 6000 millionths)', v_cost = 6000
    and exists (select 1 from public.ai_usage where kind = 'assistant' and user_id = v_owner and cost_micro = 6000 and input_tokens = 1000 and output_tokens = 100));
  perform pg_temp.as_user(v_fin);
  perform pg_temp.ok('the target is set by owner or admin only', pg_temp.try_as('authenticated', v_fin, 'select public.ai_budget_set(1)::text') like 'ERROR err.admin_only%'
    and pg_temp.try_as('authenticated', v_fin, 'select public.ai_usage_summary()::text') like 'ERROR err.admin_only%');
  perform pg_temp.as_user(v_owner);
  perform pg_temp.ok('a target that makes no sense is refused', pg_temp.try_as('authenticated', v_owner, 'select public.ai_budget_set(-1)::text') like 'ERROR err.ai_budget_invalid%');
  delete from public.ai_usage;
  perform public.ai_budget_set(1);   -- one dollar: 1,000,000 millionths
  perform public.assistant_usage_add(v_owner, 'claude-opus-5-5', 150000, 0);                    -- 600,000: 60%
  perform pg_temp.ok('under 80%: no notification', pg_temp.n(v_owner, 'ai.budget') = 0);
  insert into public.ai_usage (project_id, kind, model, input_tokens, output_tokens, cost_micro) values (v_proj, 'doc', 'claude-opus-5-5', 60000, 0, 240000);  -- reading contracts: 84%
  perform pg_temp.ok('reading contracts counts in the same month: 80% crossed, owner and admin told once', pg_temp.n(v_owner, 'ai.budget') = 1 and pg_temp.n(v_admin, 'ai.budget') = 1
    and (select data->>'threshold' from public.notifications where user_id = v_owner and type = 'ai.budget') = '80');
  perform pg_temp.ok('finance, coach and viewer are not told', pg_temp.n(v_fin, 'ai.budget') = 0 and pg_temp.n(v_coach, 'ai.budget') = 0 and pg_temp.n(v_view, 'ai.budget') = 0);
  perform public.assistant_usage_add(v_owner, 'claude-opus-5-5', 10000, 0);                     -- 88%
  perform pg_temp.ok('80% is not told twice', pg_temp.n(v_owner, 'ai.budget') = 1);
  perform public.assistant_usage_add(v_owner, 'claude-opus-5-5', 50000, 0);                     -- 108%
  perform pg_temp.ok('100% crossed: told once more', pg_temp.n(v_owner, 'ai.budget') = 2
    and exists (select 1 from public.notifications where user_id = v_owner and type = 'ai.budget' and data->>'threshold' = '100'));
  perform public.assistant_usage_add(v_owner, 'claude-opus-5-5', 50000, 0);
  perform pg_temp.ok('and not again this month', pg_temp.n(v_owner, 'ai.budget') = 2);
  perform pg_temp.ok('the notification holds no sum of money', not exists (select 1 from public.notifications n, jsonb_object_keys(n.data) k
     where n.type like 'ai.%' and (k like '%micro%' or k like '%usd%' or k like '%agorot%')));
  v_res := public.ai_usage_summary();
  perform pg_temp.ok('the usage summary: total, by kind (reading + assistant), target, percent',
    (v_res->>'total_micro')::bigint = 600000 + 240000 + 40000 + 200000 + 200000 and (v_res->'by_kind'->>'doc')::bigint = 240000
    and (v_res->'by_kind'->>'assistant')::bigint = 1040000 and (v_res->>'target_usd')::numeric = 1 and (v_res->>'percent')::numeric = 128.0);
  perform pg_temp.ok('the usage summary: by day, by person, past months', jsonb_array_length(v_res->'by_day') = 1
    and (v_res->'by_user'->0->>'name') = 'Owner One' and jsonb_array_length(v_res->'months') = 1);
  -- a month later: what was spent and told belongs to last month
  update public.ai_usage set at = at - interval '40 days';
  update public.notification_once set key = replace(key, to_char(now() at time zone 'Asia/Jerusalem', 'YYYY-MM'),
                                                    to_char((now() - interval '40 days') at time zone 'Asia/Jerusalem', 'YYYY-MM')) where key like 'ai.budget:%';
  perform public.assistant_usage_add(v_owner, 'claude-opus-5-5', 210000, 0);                    -- a new month: 84%
  perform pg_temp.ok('a new month: 80% is told again (once per month)', pg_temp.n(v_owner, 'ai.budget') = 3);

  -- ── G. the model cannot be reached: once a day per reason ──
  perform public.assistant_unavailable(v_fin, 'no_credit');
  perform public.assistant_unavailable(v_owner, 'no_credit');
  perform pg_temp.ok('no credit: owner and admin told once today, not finance', pg_temp.n(v_owner, 'ai.unavailable') = 1 and pg_temp.n(v_admin, 'ai.unavailable') = 1
    and pg_temp.n(v_fin, 'ai.unavailable') = 0);
  perform public.assistant_unavailable(v_owner, 'key_rejected');
  perform pg_temp.ok('another reason is told too', pg_temp.n(v_owner, 'ai.unavailable') = 2);
  perform pg_temp.ok('an unknown reason is refused', (select count(*) from (select 1) x where
    pg_temp.try_as('postgres', null, format('select public.assistant_unavailable(%L, %L)::text', v_owner, 'whatever')) like 'ERROR err.ai_error_unknown%') = 1);
  perform pg_temp.ok('the new kinds are in the catalog, for owner and admin only', (select count(*) from public.notification_types where code in ('ai.budget', 'ai.unavailable') and admin_only) = 2);
  perform pg_temp.ok('RLS on every new table', (select bool_and(c.relrowsecurity) from pg_class c where (c.relnamespace = 'public'::regnamespace
     and c.relname in ('assistant_threads', 'assistant_messages', 'ai_budgets')) or (c.relnamespace = 'assistant'::regnamespace and c.relkind = 'r')));
end $$;

-- the platform stops a slow question (statement timeout of the API role); the assistant says it was too slow
set statement_timeout = '400ms';
select pg_temp.ok('a slow question stops at the timeout, as err.ai_timeout',
  pg_temp.ask((select id from ids where k = 'owner'), 'select count(*) from generate_series(1, 1000) a, generate_series(1, 1000) b, generate_series(1, 30) c') like 'ERR err.ai_timeout%');
set statement_timeout = 0;
rollback;
