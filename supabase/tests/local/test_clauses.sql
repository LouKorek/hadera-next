-- Clauses read from the contract files, the dates that need a decision, and the review kind option_deadline.
-- Invented names, clubs and numbers only. Rolls back.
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
-- the clause of one kind read from the file of this name
create or replace function pg_temp.cl(p_file text, p_kind text) returns public.contract_clauses language sql as $$
  select k.* from public.contract_clauses k join public.files f on f.id = k.file_id where f.name = p_file and k.kind = p_kind limit 1 $$;
create or replace function pg_temp.n(p_file text) returns int language sql as $$
  select count(*)::int from public.contract_clauses k join public.files f on f.id = k.file_id where f.name = p_file $$;
create or replace function net.http_post(url text, body jsonb default '{}', params jsonb default '{}', headers jsonb default '{}', timeout_milliseconds int default 1000)
returns bigint language sql as $$ select 1::bigint $$;

do $$
declare v_proj uuid; v_season uuid; v_owner uuid; v_coach uuid; v_obs uuid; v_fin uuid; a uuid; b uuid; c uuid; v_ca uuid; v_cc uuid;
  fa uuid; fb uuid; fc uuid; fd uuid; fe uuid; ff uuid; k public.contract_clauses; v_at timestamptz; v_res jsonb; v_err text; s text; v_n int; v_it public.review_items;
  d20 text := (current_date + 20)::text; d200 text := (current_date + 200)::text; d45 text := (current_date + 45)::text;
begin
  select id into v_proj from public.projects where slug = 'hadera';
  select id into v_season from public.seasons where project_id = v_proj and is_current;
  insert into public.seasons (project_id, label, starts_on, ends_on, is_current) values (v_proj, '2027/28', '2027-07-01', '2028-06-30', false) on conflict do nothing;
  perform public.setup_owner('owner1', 'Owner One');
  select id into v_owner from public.profiles where username = 'owner1';
  perform pg_temp.as_user(v_owner);
  v_coach := (public.admin_create_user('coach1', 'Coach One', 'coach', null, (select array_agg(id) from public.departments))->>'id')::uuid;
  v_obs := (public.admin_create_user('obs1', 'Observer One', 'observer')->>'id')::uuid;
  v_fin := (public.admin_create_user('fin1', 'Finance One', 'finance')->>'id')::uuid;
  perform public.import_sheet_rows('lists.xls', '[
    {"sheet":"נוער","kind":"roster","key":"1","roster":{"full_name":"דוגמה ראשון","team":"נוער"},"data":{"monthly":"1500","signed":"כן","end":"5.28"}},
    {"sheet":"נוער","kind":"roster","key":"2","roster":{"full_name":"דוגמה שני","team":"נוער"},"data":{}},
    {"sheet":"נוער","kind":"roster","key":"3","roster":{"full_name":"דוגמה שלישי","team":"נוער"},"data":{"monthly":"900"}}]');
  perform public.files_register('[
    {"path":"חוזי נוער/ראשון דוגמה/א.pdf","size":200,"modified":"2026-12-01T10:00:00.000Z"},
    {"path":"חוזי נוער/ראשון דוגמה/ב.pdf","size":200,"modified":"2026-12-01T10:00:00.000Z"},
    {"path":"חוזי נוער/ראשון דוגמה/ג.pdf","size":200,"modified":"2026-12-01T10:00:00.000Z"},
    {"path":"חוזי נוער/ראשון דוגמה/ד.pdf","size":200,"modified":"2026-12-01T10:00:00.000Z"},
    {"path":"חוזי נוער/שלישי דוגמה/ה.pdf","size":200,"modified":"2026-12-01T10:00:00.000Z"},
    {"path":"חוזי נוער/שלישי דוגמה/ו.pdf","size":200,"modified":"2026-12-01T10:00:00.000Z"}]');
  perform public.files_link_players();
  perform public.contracts_build();
  select id into a from public.players where name_key = public.name_key('דוגמה ראשון');
  select id into b from public.players where name_key = public.name_key('דוגמה שני');
  select id into c from public.players where name_key = public.name_key('דוגמה שלישי');
  select id into v_ca from public.contracts where player_id = a and season_id = v_season;
  select id into v_cc from public.contracts where player_id = c and season_id = v_season;
  select id into fa from public.files where name = 'א.pdf'; select id into fb from public.files where name = 'ב.pdf';
  select id into fc from public.files where name = 'ג.pdf'; select id into fd from public.files where name = 'ד.pdf';
  select id into fe from public.files where name = 'ה.pdf'; select id into ff from public.files where name = 'ו.pdf';

  -- a signed contract that names every kind of clause
  perform public.doc_read_finish(fa, 'claude-opus-5-5', 3, 1000, 300, format('{"doc_kind":"club_youth","is_minor":false,
     "signatures":{"player":true,"club":true},"pay":[{"season":"","monthly":1500,"months":10,"total":null}],
     "grant":5000,"bonuses":"500 ₪ על כל שער","benefits":"ערכת אימון","agent":"סוכן לדוגמה",
     "option":{"exists":true,"by":"club","until":"%s","text":"עונה נוספת"},"minutes":{"pct":40,"text":null},"sell_on":{"pct":15,"text":"מכירה עתידית"},
     "release":{"amount":100000,"text":null},
     "loan":{"from_club":"מכבי לדוגמה","to_club":"הפועל חדרה","from":"2026-08-01","to":"%s","fee":2500,"recall":"בינואר","buy_option":null},
     "confidence":{"monthly":"high"}}', d20, d45)::jsonb);
  perform pg_temp.ok('a signed contract gives one row for each of the nine kinds it names', pg_temp.n('א.pdf') = 9);
  k := pg_temp.cl('א.pdf', 'option');
  perform pg_temp.ok('the option: its last day, who holds it, its words, the contract it belongs to, signed',
    k.deadline = current_date + 20 and k."by" = 'club' and k.text = 'עונה נוספת' and k.contract_id = v_ca and k.player_id = a and k.binding and k.status = 'open' and k.source = 'document');
  perform pg_temp.ok('money from whole shekels to agorot: release, grant, loan fee',
    (pg_temp.cl('א.pdf', 'release')).amount_agorot = 10000000 and (pg_temp.cl('א.pdf', 'grant')).amount_agorot = 500000 and (pg_temp.cl('א.pdf', 'loan')).amount_agorot = 250000);
  perform pg_temp.ok('percents of minutes and of a sale', (pg_temp.cl('א.pdf', 'minutes')).pct = 40 and (pg_temp.cl('א.pdf', 'sell_on')).pct = 15);
  k := pg_temp.cl('א.pdf', 'loan');
  perform pg_temp.ok('a loan to us: direction in, the other club, its period, recall', k.direction = 'in' and k.counter_club = 'מכבי לדוגמה'
    and k.starts_on = '2026-08-01' and k.ends_on = current_date + 45 and k.data->>'recall' = 'בינואר' and k.data->>'to_club' = 'הפועל חדרה');
  perform pg_temp.ok('bonuses, benefits and agent keep their words', (pg_temp.cl('א.pdf', 'bonus')).text = '500 ₪ על כל שער'
    and (pg_temp.cl('א.pdf', 'benefit')).text = 'ערכת אימון' and (pg_temp.cl('א.pdf', 'agent')).text = 'סוכן לדוגמה');

  -- an unsigned contract, a letter, a letter about a season with no contract
  perform public.doc_read_finish(fb, 'claude-opus-5-5', 1, 100, 50, format('{"doc_kind":"annex","signatures":{"player":false,"club":true},
     "option":{"exists":true,"by":"player","until":"%s","text":null},"minutes":{"pct":null,"text":null},"grant":0,"bonuses":""}', d200)::jsonb);
  k := pg_temp.cl('ב.pdf', 'option');
  perform pg_temp.ok('an unsigned contract''s option is kept, marked as not binding', k.id is not null and not k.binding and k.deadline = current_date + 200);
  perform pg_temp.ok('facts with no content give no row (empty minutes, grant 0, empty bonuses)', pg_temp.n('ב.pdf') = 1);
  perform public.doc_read_finish(fc, 'claude-opus-5-5', 1, 100, 50, '{"doc_kind":"letter","sell_on":{"pct":20,"text":null}}');
  k := pg_temp.cl('ג.pdf', 'sell_on');
  perform pg_temp.ok('a letter''s clause goes on the player''s existing contract, not binding', k.contract_id = v_ca and k.pct = 20 and not k.binding);
  perform public.doc_read_finish(fd, 'claude-opus-5-5', 1, 100, 50, '{"doc_kind":"letter","pay":[{"season":"2027/28","monthly":1800}],"option":{"exists":true,"until":"2028-05-01"}}');
  perform pg_temp.ok('a letter about a season the player has no contract for gives nothing', pg_temp.n('ד.pdf') = 0
    and not exists (select 1 from public.contracts c2 join public.seasons s on s.id = c2.season_id where c2.player_id = a and s.label = '2027/28'));

  -- loans from us, and loans that cannot be told
  perform public.doc_read_finish(fe, 'claude-opus-5-5', 1, 100, 50, format('{"doc_kind":"loan","loan":{"from_club":"מ.ס. הפועל חדרה","to_club":"מכבי דוגמה","from":"2026-07-15","to":"%s","fee":null}}', (current_date - 10)::text)::jsonb);
  k := pg_temp.cl('ה.pdf', 'loan');
  perform pg_temp.ok('a loan from us (the club''s name inside a longer name): direction out, the other club', k.direction = 'out' and k.counter_club = 'מכבי דוגמה' and k.contract_id = v_cc);
  perform public.doc_read_finish(ff, 'claude-opus-5-5', 1, 100, 50, format('{"doc_kind":"loan","loan":{"from_club":"מכבי חדרה","to_club":"חדרה","to":"%s"}}', (current_date - 90)::text)::jsonb);
  k := pg_temp.cl('ו.pdf', 'loan');
  perform pg_temp.ok('a loan whose sides cannot be told is not guessed ("מכבי חדרה", "חדרה" alone)', k.id is not null and k.direction is null and k.counter_club is null);

  -- idempotent; a person's word stays
  select max(updated_at), count(*) into v_at, v_n from public.contract_clauses;
  v_res := public.clauses_build_inner(v_proj);
  perform pg_temp.ok('a rebuild with nothing new changes nothing', (v_res->>'set')::int = 0 and (v_res->>'gone')::int = 0
    and (select count(*) from public.contract_clauses) = v_n and (select max(updated_at) from public.contract_clauses) = v_at);
  perform public.review_build();
  perform pg_temp.ok('the clauses have one row per contract, file and kind after many rebuilds',
    (select count(*) from (select 1 from public.contract_clauses group by contract_id, file_id, kind having count(*) > 1) x) = 0);
  v_res := public.clause_set_status((pg_temp.cl('ב.pdf', 'option')).id, 'used', 'הודענו לשחקן');
  perform pg_temp.ok('a person marks an option used, with a note', v_res->>'status' = 'used'
    and (pg_temp.cl('ב.pdf', 'option')).note = 'הודענו לשחקן' and (pg_temp.cl('ב.pdf', 'option')).status_by = v_owner);
  perform pg_temp.ok('the status is in the audit log', exists (select 1 from public.audit_log where action = 'clause.status' and entity_id = v_res->>'id'));
  perform public.doc_read_finish(fb, 'claude-opus-5-5', 1, 100, 50, format('{"doc_kind":"annex","signatures":{"player":false,"club":true},
     "option":{"exists":true,"by":"player","until":"%s"}}', (current_date + 210)::text)::jsonb);
  k := pg_temp.cl('ב.pdf', 'option');
  perform pg_temp.ok('a new reading changes the value and keeps the person''s status and note', k.deadline = current_date + 210 and k.status = 'used' and k.note = 'הודענו לשחקן');
  begin perform public.clause_set_status(k.id, 'gone', null); v_err := null; exception when others then v_err := sqlerrm; end;
  perform pg_temp.ok('an unknown status is refused', v_err = 'err.status_unknown');

  -- the list and the dates
  perform pg_temp.ok('the list carries player, team, file, binding and season; one contract''s only with its id',
    (select player_name = 'דוגמה ראשון' and team_name = 'נוער' and file_name = 'א.pdf' and binding and season_label = '2026/27' from public.clauses_list() where kind = 'option' and file_id = fa)
    and (select count(*) from public.clauses_list(v_cc)) = 2 and (select bool_and(contract_id = v_cc) from public.clauses_list(v_cc)));
  perform pg_temp.ok('deadlines: the signed option, 20 days left, high', exists (select 1 from public.deadlines_list() where kind = 'option' and file_id = fa
    and on_date = current_date + 20 and days_left = 20 and severity = 'high' and player_name = 'דוגמה ראשון' and contract_id = v_ca));
  perform pg_temp.ok('deadlines: a loan ending in 45 days is medium, a contract ending in 2028 is low',
    exists (select 1 from public.deadlines_list() where kind = 'loan_end' and file_id = fa and days_left = 45 and severity = 'medium' and data->>'direction' = 'in')
    and exists (select 1 from public.deadlines_list() where kind = 'contract_end' and contract_id = v_ca and on_date = '2028-05-31' and severity = 'low' and (data->>'ends_approx')::boolean));
  perform pg_temp.ok('deadlines: a date 10 days past is overdue and comes first; one 90 days past is not listed',
    (select kind = 'loan_end' and file_id = fe and severity = 'overdue' and days_left = -10 from public.deadlines_list() limit 1)
    and not exists (select 1 from public.deadlines_list() where file_id = ff));
  perform pg_temp.ok('deadlines: an option a person marked used needs no decision', not exists (select 1 from public.deadlines_list() where file_id = fb));

  -- the review list
  v_it := (select i from public.review_items i where i.kind = 'option_deadline' and i.file_id = fa);
  perform pg_temp.ok('option_deadline: an open option ending within 30 days is on the list, in the contracts area', v_it.status = 'open' and v_it.severity = 'medium'
    and v_it.contract_id = v_ca and (v_it.data->>'deadline')::date = current_date + 20 and public.review_area('option_deadline') = 'contracts');
  perform pg_temp.ok('option_deadline: an option 210 days away is not', not exists (select 1 from public.review_items where kind = 'option_deadline' and file_id = fb));
  perform public.doc_read_finish(fa, 'claude-opus-5-5', 3, 1000, 300, format('{"doc_kind":"club_youth","is_minor":false,"signatures":{"player":true,"club":true},
     "option":{"exists":true,"by":"club","until":"%s"},"loan":{"from_club":"מכבי לדוגמה","to_club":"הפועל חדרה","to":"%s"}}', (current_date - 3)::text, d45)::jsonb);
  v_it := (select i from public.review_items i where i.kind = 'option_deadline' and i.file_id = fa and i.status = 'open');
  perform pg_temp.ok('option_deadline: a passed option is high', v_it.severity = 'high' and (v_it.data->>'deadline')::date = current_date - 3);
  perform pg_temp.ok('a fact the new reading no longer says goes away (grant, bonuses, release ...), the rest stays', pg_temp.n('א.pdf') = 2
    and (pg_temp.cl('א.pdf', 'grant')).id is null and (pg_temp.cl('א.pdf', 'loan')).id is not null);
  perform public.clause_set_status((pg_temp.cl('א.pdf', 'option')).id, 'dismissed', null);
  perform pg_temp.ok('option_deadline goes away when a person marks the option not relevant', (select status from public.review_items where id = v_it.id) = 'gone');
  update public.files set removed_at = now() where id = fa;
  perform public.review_build();
  perform pg_temp.ok('a removed file''s clauses go away', pg_temp.n('א.pdf') = 0);

  -- who sees and who decides
  perform pg_temp.as_user(v_fin);
  perform pg_temp.ok('finance (contracts: view) sees the clauses and the dates', (select count(*) from public.clauses_list()) > 0 and (select count(*) from public.deadlines_list()) > 0);
  begin perform public.clause_set_status((pg_temp.cl('ב.pdf', 'option')).id, 'open', null); v_err := null; exception when others then v_err := sqlerrm; end;
  perform pg_temp.ok('finance cannot set a status', v_err = 'err.not_allowed');
  perform pg_temp.as_user(v_coach);
  begin perform public.clause_set_status((pg_temp.cl('ב.pdf', 'option')).id, 'open', null); v_err := null; exception when others then v_err := sqlerrm; end;
  perform pg_temp.ok('a coach cannot set a status', v_err = 'err.not_allowed');
  perform pg_temp.as_user(v_owner);
  perform pg_temp.ok('coach and observer, signed in: no clauses, no dates, nothing in the table',
    pg_temp.try_as('authenticated', v_coach, 'select count(*) from public.clauses_list()') = '0'
    and pg_temp.try_as('authenticated', v_coach, 'select count(*) from public.deadlines_list()') = '0'
    and pg_temp.try_as('authenticated', v_obs, 'select count(*) from public.deadlines_list()') = '0'
    and pg_temp.try_as('authenticated', v_obs, 'select count(*) from public.contract_clauses') = '0'
    and pg_temp.try_as('authenticated', v_coach, 'select count(*) from public.contract_clauses') = '0');
  perform pg_temp.ok('the owner, signed in, reads the table; nobody writes it directly',
    pg_temp.try_as('authenticated', v_owner, 'select count(*) from public.contract_clauses')::int > 0
    and pg_temp.try_as('authenticated', v_owner, 'update public.contract_clauses set status = ''used'' returning 1') = 'DENIED');
  perform pg_temp.ok('signed out: the clauses, the dates and the table are refused',
    pg_temp.try_as('anon', null, 'select count(*) from public.clauses_list()') = 'DENIED'
    and pg_temp.try_as('anon', null, 'select count(*) from public.deadlines_list()') = 'DENIED'
    and pg_temp.try_as('anon', null, 'select count(*) from public.contract_clauses') = 'DENIED'
    and pg_temp.try_as('anon', null, 'select public.clause_set_status(gen_random_uuid(), ''used'', null)') = 'DENIED');
  perform pg_temp.ok('the inner helpers are closed to signed-in users',
    not has_function_privilege('authenticated', 'public.clauses_build_inner(uuid)', 'execute')
    and not has_function_privilege('authenticated', 'public.clauses_found(uuid)', 'execute')
    and not has_function_privilege('authenticated', 'public.review_decide_one(uuid,text,text,text)', 'execute'));
end $$;
rollback;
