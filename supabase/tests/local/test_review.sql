-- The review list ("לבדיקה"): every kind of finding appears and goes away, decisions stay, who sees and decides what.
-- Invented names and numbers only. Rolls back.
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
-- the newest finding of a kind (for a player, and a field when given)
create or replace function pg_temp.item(p_kind text, p_player uuid default null, p_field text default null) returns public.review_items language sql as $$
  select * from public.review_items where kind = p_kind and (p_player is null or player_id = p_player) and (p_field is null or data->>'field' = p_field)
   order by last_seen desc, first_seen desc limit 1 $$;
create or replace function pg_temp.st(p_kind text, p_player uuid default null, p_field text default null) returns text language sql as $$
  select (pg_temp.item(p_kind, p_player, p_field)).status $$;
create or replace function net.http_post(url text, body jsonb default '{}', params jsonb default '{}', headers jsonb default '{}', timeout_milliseconds int default 1000)
returns bigint language sql as $$ select 1::bigint $$;

do $$
declare v_proj uuid; v_season uuid; v_owner uuid; v_coach uuid; v_mgr uuid; v_fin uuid; a uuid; b uuid; c uuid; d uuid; e uuid; f uuid;
  fa uuid; fb uuid; v_ca uuid; v_cf uuid; v_it public.review_items; v_res jsonb; v_err text; v_pay uuid; v_bal bigint; v_end text; s text; v_n int;
begin
  select id into v_proj from public.projects where slug = 'hadera';
  select id into v_season from public.seasons where project_id = v_proj and is_current;
  perform public.setup_owner('owner1', 'Owner One');
  select id into v_owner from public.profiles where username = 'owner1';
  perform pg_temp.as_user(v_owner);
  v_coach := (public.admin_create_user('coach1', 'Coach One', 'coach', null, (select array_agg(id) from public.departments))->>'id')::uuid;
  v_mgr := (public.admin_create_user('mgr1', 'Manager One', 'dept_manager', null, (select array_agg(id) from public.departments))->>'id')::uuid;
  -- this test's department manager keeps the levels he had before the user types (no contracts, dates or payments; the
  -- matrix of 14.12.2026 opens them to his teams, tested in test_user_types.sql)
  perform public.admin_set_access(v_mgr, 'contracts', 0); perform public.admin_set_access(v_mgr, 'deadlines', 0); perform public.admin_set_access(v_mgr, 'payments', 0);
  v_fin := (public.admin_create_user('fin1', 'Finance One', 'finance')->>'id')::uuid;
  v_end := to_char(current_date + 30, 'DD.MM.YYYY');
  perform public.import_sheet_rows('lists.xls', format('[
    {"sheet":"נוער","kind":"roster","key":"1","roster":{"full_name":"דוגמה ראשון","team":"נוער"},"data":{"monthly":"1500","pay_months":"10","season_cost":15000,"signed":"כן","end":"5.28"}},
    {"sheet":"נוער","kind":"roster","key":"2","roster":{"full_name":"דוגמה שני","team":"נוער"},"data":{"monthly":"800","signed":"כן"}},
    {"sheet":"נוער","kind":"roster","key":"3","roster":{"full_name":"דוגמה שלישי","team":"נוער"},"data":{}},
    {"sheet":"נוער","kind":"roster","key":"4","roster":{"full_name":"דוגמה רביעי","team":"נוער"},"data":{"monthly":"700","needs_new":"כן"}},
    {"sheet":"נוער","kind":"roster","key":"6","roster":{"full_name":"דוגמה שישי","team":"נוער"},"data":{"monthly":"600","end":"%s"}}]', v_end)::jsonb);
  perform public.import_sheet_rows('pay.xls', '[
    {"sheet":"שחקנים","kind":"player_pay","key":"1","roster":{"full_name":"ראשון דוגמה","team":"נוער"},"data":{"monthly":1750,"pay_months":10,"season_cost":17500,"paid":{"2026-08":1500,"2026-09":1000}}},
    {"sheet":"שחקנים","kind":"player_pay","key":"5","roster":{"full_name":"דוגמה חמישי","team":"נוער"},"data":{"paid":{"2026-08":500}}}]');
  perform public.files_register('[
    {"path":"חוזי נוער/ראשון דוגמה/א.pdf","size":200,"modified":"2026-12-01T10:00:00.000Z"},
    {"path":"חוזי נוער/ראשון דוגמה/ב.pdf","size":200,"modified":"2026-12-01T10:00:00.000Z"},
    {"path":"חוזי נוער/משהו אחר לגמרי/ג.pdf","size":200,"modified":"2026-12-01T10:00:00.000Z"}]');
  perform public.files_link_players();
  perform public.contracts_build();
  perform public.payments_build();
  select id into a from public.players where name_key = public.name_key('דוגמה ראשון');
  select id into b from public.players where name_key = public.name_key('דוגמה שני');
  select id into c from public.players where name_key = public.name_key('דוגמה שלישי');
  select id into d from public.players where name_key = public.name_key('דוגמה רביעי');
  select id into e from public.players where name_key = public.name_key('דוגמה חמישי');
  select id into f from public.players where name_key = public.name_key('דוגמה שישי');
  select id into fa from public.files where name = 'א.pdf';
  select id into fb from public.files where name = 'ב.pdf';
  select id into v_ca from public.contracts where player_id = a and season_id = v_season;
  select id into v_cf from public.contracts where player_id = f and season_id = v_season;

  -- what the loads found by themselves
  v_it := pg_temp.item('folder_unmatched');
  perform pg_temp.ok('folder_unmatched: a contract folder nobody belongs to, with its file count', v_it.status = 'open' and v_it.severity = 'medium'
    and v_it.data->>'player_folder' = 'משהו אחר לגמרי' and (v_it.data->>'files')::int = 1);
  v_it := pg_temp.item('sheets_differ', a, 'monthly_agorot');
  perform pg_temp.ok('sheets_differ: two sheets name two monthly sums, both with their origin', v_it.status = 'open'
    and jsonb_array_length(v_it.data->'values') = 2 and (select bool_and(x ? 'origin') from jsonb_array_elements(v_it.data->'values') x));
  perform pg_temp.ok('sheets_differ: the season totals too', pg_temp.st('sheets_differ', a, 'season_total_agorot') = 'open');
  perform pg_temp.ok('signed_no_file: signed in the sheet, no contract file', pg_temp.st('signed_no_file', b) = 'open' and pg_temp.st('signed_no_file', a) is null);
  perform pg_temp.ok('needs_contract: the sheet asks for a new contract', pg_temp.st('needs_contract', d) = 'open');
  v_it := pg_temp.item('paid_no_contract', e);
  perform pg_temp.ok('paid_no_contract: paid, and no monthly sum in a contract', v_it.status = 'open' and v_it.severity = 'high' and (v_it.data->>'paid_agorot')::bigint = 50000);
  v_it := pg_temp.item('payment_overdue', a);
  perform pg_temp.ok('payment_overdue: owed to this day minus paid, and months behind', v_it.status = 'open' and v_it.severity = 'high'
    and (v_it.data->>'balance_agorot')::bigint = (select due_to_date_agorot - paid_agorot from public.payments_table(v_season) where player_id = a)
    and (v_it.data->>'months_behind')::int >= 1);
  v_it := pg_temp.item('contract_ending', f);
  perform pg_temp.ok('contract_ending: ends within 90 days', v_it.status = 'open' and (v_it.data->>'ends_on')::date = current_date + 30);

  -- documents
  perform public.files_uploaded(fa); perform public.files_uploaded(fb);
  perform public.doc_read_finish(fa, 'claude-opus-5-5', 2, 1000, 300, '{"starts_on":"2026-08-01","ends_on":"2027-06-30","is_minor":true,
     "signatures":{"player":true,"club":true,"parents":false},"confidence":{"starts_on":"low","ends_on":"medium","signed":"high"}}');
  v_it := pg_temp.item('doc_differs', a, 'ends_on');
  perform pg_temp.ok('doc_differs: the document''s end, its confidence, the end shown, and who decides it now', v_it.status = 'open' and v_it.severity = 'high'
    and v_it.data->>'norm' = '2027-06-30' and v_it.data->>'confidence' = 'medium' and v_it.data->>'shown' = '2028-05-31' and v_it.data->>'decided_by' = 'sheet' and v_it.file_id = fa);
  v_it := pg_temp.item('doc_fill', a, 'starts_on');
  perform pg_temp.ok('doc_fill: a document not sure of a start that is empty', v_it.status = 'open' and v_it.data->>'confidence' = 'low' and v_it.data->>'norm' = '2026-08-01');
  perform pg_temp.ok('doc_minor_unsigned: a minor''s contract without his parents'' signature', pg_temp.st('doc_minor_unsigned', a) = 'open'
    and (pg_temp.item('doc_minor_unsigned', a)).severity = 'high');
  perform pg_temp.ok('signed by player and club, as the sheet says: no finding on signed', pg_temp.st('doc_differs', a, 'signed') is null);
  perform public.doc_read_fail(fb, 'http 500 api_error: overloaded');
  perform pg_temp.ok('doc_failed: a reading that failed, with its error', pg_temp.st('doc_failed') = 'open' and (pg_temp.item('doc_failed')).data->>'error' like 'http 500%');
  perform public.doc_read_finish(fb, 'claude-opus-5-5', 1, 100, 50, '{}');
  perform pg_temp.ok('doc_failed goes away when the file is read', pg_temp.st('doc_failed') = 'gone');

  -- names
  update public.players set name_check = true where id = c;
  perform public.review_build();
  perform pg_temp.ok('name_check: a name the rules are not sure of', pg_temp.st('name_check', c) = 'open' and (pg_temp.item('name_check', c)).severity = 'low');

  -- counts
  v_res := public.review_counts();
  perform pg_temp.ok('counts: open findings by kind and by severity', (v_res->>'total')::int = (select count(*) from public.review_list() where status = 'open')
    and (v_res->'by_kind'->>'doc_differs')::int = 1 and (v_res->'by_severity'->>'high')::int = (select count(*) from public.review_items where status = 'open' and severity = 'high'));
  perform pg_temp.ok('the list carries player, team and file names', (select player_name = 'דוגמה ראשון' and team_name = 'נוער' and file_name = 'א.pdf' from public.review_list() where kind = 'doc_differs'));

  -- who sees what, who decides
  perform pg_temp.as_user(v_coach);
  perform pg_temp.ok('a coach sees nothing of the list', (select count(*) from public.review_list()) = 0);
  begin perform public.review_decide((pg_temp.item('name_check', c)).id, 'dismiss'); v_err := null; exception when others then v_err := sqlerrm; end;
  perform pg_temp.ok('a coach cannot decide', v_err = 'err.not_allowed');
  perform pg_temp.as_user(v_mgr);
  perform pg_temp.ok('a department manager sees the names, and no contract or payment finding',
    (select count(*) from public.review_list()) = 1 and (select kind from public.review_list() limit 1) = 'name_check');
  begin perform public.review_decide((pg_temp.item('name_check', c)).id, 'dismiss'); v_err := null; exception when others then v_err := sqlerrm; end;
  perform pg_temp.ok('a department manager cannot decide', v_err = 'err.not_allowed');
  perform pg_temp.ok('through the real role, a department manager reads only the name findings',
    pg_temp.try_as('authenticated', v_mgr, 'select count(*) from public.review_items where status = ''open''') = '1'
    and pg_temp.try_as('authenticated', v_coach, 'select count(*) from public.review_items') = '0');
  perform pg_temp.as_user(v_fin);
  perform pg_temp.ok('finance sees contract and payment findings', exists (select 1 from public.review_list() where kind = 'payment_overdue') and exists (select 1 from public.review_list() where kind = 'doc_differs'));
  begin perform public.review_decide((pg_temp.item('needs_contract', d)).id, 'done'); v_err := null; exception when others then v_err := sqlerrm; end;
  perform pg_temp.ok('finance cannot decide', v_err = 'err.not_allowed');
  perform pg_temp.ok('a signed-in user cannot write findings directly',
    pg_temp.try_as('authenticated', v_owner, 'update public.review_items set status = ''done'' returning 1') = 'DENIED');
  perform pg_temp.as_user(v_owner);

  -- accept
  v_res := public.review_decide((pg_temp.item('doc_differs', a, 'ends_on')).id, 'accept', null, 'נבדק מול המקור');
  perform pg_temp.ok('accept doc_differs: the document''s end becomes a person''s decision', v_res->>'status' = 'done'
    and (select ends_on = '2027-06-30' and not ends_approx from public.contracts where id = v_ca)
    and exists (select 1 from public.contract_claims where contract_id = v_ca and source = 'manual' and field = 'ends_on' and value = '2027-06-30'));
  perform pg_temp.ok('the decision is kept with the note and who decided', (select decision = 'accept' and note = 'נבדק מול המקור' and decided_by = v_owner from public.review_items where id = (v_res->>'id')::uuid));
  perform pg_temp.ok('every decision is in the audit log', exists (select 1 from public.audit_log where action = 'review.accept' and entity_id = v_res->>'id'));
  perform public.review_decide((pg_temp.item('doc_fill', a, 'starts_on')).id, 'accept');
  perform pg_temp.ok('accept doc_fill: the start is filled', (select starts_on from public.contracts where id = v_ca) = '2026-08-01' and pg_temp.st('doc_fill', a, 'starts_on') = 'done');
  v_it := pg_temp.item('sheets_differ', a, 'monthly_agorot');
  begin perform public.review_decide(v_it.id, 'accept', 'שקל'); v_err := null; exception when others then v_err := sqlerrm; end;
  perform pg_temp.ok('accept sheets_differ needs a value that can be read', v_err = 'err.value_invalid');
  perform public.review_decide(v_it.id, 'accept', '1500');
  perform pg_temp.ok('accept sheets_differ: the chosen sheet''s sum is decided', (select monthly_agorot from public.contracts where id = v_ca) = 150000
    and pg_temp.st('sheets_differ', a, 'monthly_agorot') = 'done');
  perform public.review_decide((pg_temp.item('folder_unmatched')).id, 'accept', c::text);
  perform pg_temp.ok('accept folder_unmatched: the folder''s files are his, the name is resolved, the folder is kept as another name',
    (select player_id from public.files where name = 'ג.pdf') = c and pg_temp.st('folder_unmatched') = 'done'
    and exists (select 1 from public.player_aliases where player_id = c and name_key = public.name_key('משהו אחר לגמרי')));
  perform public.review_decide((pg_temp.item('name_check', c)).id, 'accept');
  perform pg_temp.ok('accept name_check: the name is marked as decided by a person', (select not name_check and name_source = 'manual' from public.players where id = c)
    and pg_temp.st('name_check', c) = 'done');
  begin perform public.review_decide((pg_temp.item('needs_contract', d)).id, 'accept'); v_err := null; exception when others then v_err := sqlerrm; end;
  perform pg_temp.ok('a kind with nothing to accept says so', v_err = 'err.no_accept');

  -- dismiss stays dismissed
  perform public.review_decide((pg_temp.item('sheets_differ', a, 'season_total_agorot')).id, 'dismiss');
  perform public.contracts_build();
  perform public.review_build();
  perform pg_temp.ok('a dismissed finding stays dismissed when it is found again', pg_temp.st('sheets_differ', a, 'season_total_agorot') = 'dismissed');
  perform public.review_decide((pg_temp.item('sheets_differ', a, 'season_total_agorot')).id, 'reopen');
  perform pg_temp.ok('reopen opens it', pg_temp.st('sheets_differ', a, 'season_total_agorot') = 'open');
  perform pg_temp.ok('a dismissed or done finding is not counted as open', (public.review_counts()->'by_kind'->>'sheets_differ')::int = 1);

  -- findings that go away, and come back
  perform public.doc_read_finish(fa, 'claude-opus-5-5', 2, 1000, 300, '{"ends_on":"2028-01-31","is_minor":true,
     "signatures":{"player":true,"club":true,"parents":true},"confidence":{"ends_on":"low"}}');
  perform pg_temp.ok('doc_minor_unsigned goes away when the reading finds the parents'' signature', pg_temp.st('doc_minor_unsigned', a) = 'gone');
  perform pg_temp.ok('a new document value is a new finding', pg_temp.st('doc_differs', a, 'ends_on') = 'open' and (pg_temp.item('doc_differs', a, 'ends_on')).data->>'decided_by' = 'manual');
  perform public.doc_read_finish(fa, 'claude-opus-5-5', 2, 1000, 300, '{"is_minor":false}');
  perform pg_temp.ok('doc_differs goes away when the document no longer says it', pg_temp.st('doc_differs', a, 'ends_on') = 'gone');
  perform pg_temp.ok('a finding a person handled stays handled', (select status from public.review_items where kind = 'doc_differs' and data->>'norm' = '2027-06-30') = 'done');
  perform public.files_register('[{"path":"חוזי נוער/שני דוגמה/ד.pdf","size":100,"modified":"2026-12-01T10:00:00.000Z"}]');
  perform public.files_link_players();
  perform pg_temp.ok('signed_no_file goes away when the file comes', pg_temp.st('signed_no_file', b) = 'gone');
  perform public.import_sheet_rows('lists.xls', '[{"sheet":"נוער","kind":"roster","key":"4","roster":{"full_name":"דוגמה רביעי","team":"נוער"},"data":{"monthly":"700","needs_new":"לא"}}]');
  perform public.contracts_build();
  perform pg_temp.ok('needs_contract goes away when the sheet no longer asks', pg_temp.st('needs_contract', d) = 'gone');
  perform public.import_sheet_rows('pay.xls', '[{"sheet":"שחקנים","kind":"player_pay","key":"5","roster":{"full_name":"דוגמה חמישי","team":"נוער"},"data":{"monthly":500,"paid":{"2026-08":500}}}]');
  perform public.contracts_build();
  perform pg_temp.ok('paid_no_contract goes away when the contract has its monthly sum', pg_temp.st('paid_no_contract', e) = 'gone');
  v_pay := public.payment_add(a, '2026-09-01', 150000, null, null);
  perform pg_temp.ok('payment_differs: the sheet and the recorded payment disagree on a month', pg_temp.st('payment_differs', a) = 'open'
    and ((pg_temp.item('payment_differs', a)).data->>'sheet_agorot')::bigint = 100000 and ((pg_temp.item('payment_differs', a)).data->>'manual_agorot')::bigint = 150000);
  perform public.payment_delete(v_pay);
  perform pg_temp.ok('payment_differs goes away with the payment', pg_temp.st('payment_differs', a) = 'gone');
  select due_to_date_agorot - paid_agorot into v_bal from public.payments_table(v_season) where player_id = a;
  perform public.payment_add(a, '2026-10-01', v_bal, null, null);
  perform pg_temp.ok('payment_overdue goes away when what is owed is paid', pg_temp.st('payment_overdue', a) = 'gone');
  perform public.contract_update(v_cf, '{"ends_on":"2028-06-30"}');
  perform pg_temp.ok('contract_ending goes away when the contract is extended', pg_temp.st('contract_ending', f) = 'gone');
  perform public.contract_update(v_cf, format('{"ends_on":"%s"}', current_date + 30)::jsonb);
  perform pg_temp.ok('a finding that was gone opens again when it comes back', pg_temp.st('contract_ending', f) = 'open'
    and (select count(*) from public.review_items where kind = 'contract_ending' and player_id = f) = 1);
  perform public.contract_update(v_ca, '{"season_total_agorot":1600000}');
  perform pg_temp.ok('sheets_differ goes away when a person decides the field', pg_temp.st('sheets_differ', a, 'season_total_agorot') = 'gone');
  perform public.doc_read_finish((select id from public.files where name = 'ג.pdf'), 'claude-opus-5-5', 1, 100, 50, '{"starts_on":"2026-09-01","confidence":{"starts_on":"medium"}}');
  perform pg_temp.ok('doc_fill for the newly linked folder''s file', pg_temp.st('doc_fill', c, 'starts_on') = 'open');
  perform public.doc_read_finish((select id from public.files where name = 'ג.pdf'), 'claude-opus-5-5', 1, 100, 50, '{}');
  perform pg_temp.ok('doc_fill goes away when the document no longer says it', pg_temp.st('doc_fill', c, 'starts_on') = 'gone');
  perform public.files_register('[{"path":"חוזי נוער/פלוני מדומה/ה.pdf","size":100,"modified":"2026-12-01T10:00:00.000Z"}]');
  perform public.files_link_players();
  perform pg_temp.ok('a second unknown folder waits', (pg_temp.item('folder_unmatched')).data->>'player_folder' = 'פלוני מדומה' and pg_temp.st('folder_unmatched') = 'open');
  perform public.import_sheet_rows('lists.xls', '[{"sheet":"נוער","kind":"roster","key":"7","roster":{"full_name":"מדומה פלוני","team":"נוער"},"data":{}}]');
  perform public.files_link_players();
  perform pg_temp.ok('folder_unmatched goes away when the player arrives and the folder is linked', (select status from public.review_items where data->>'player_folder' = 'פלוני מדומה') = 'gone');
  update public.players set name_check = true where id = b;
  perform public.review_build();
  perform pg_temp.ok('name_check appears for another player', pg_temp.st('name_check', b) = 'open');
  perform public.player_set_name(b, 'שני', 'דוגמה');
  perform pg_temp.ok('a name set by a person leaves the list at once', pg_temp.st('name_check', b) = 'gone');
end $$;

-- many findings at once (review_decide_many): all or nothing, the same rights, the list rebuilt once
create or replace function public.zz_count_builds() returns trigger language plpgsql as $$
begin perform set_config('test.builds', (coalesce(nullif(current_setting('test.builds', true), ''), '0')::int + 1)::text, true); return null; end $$;
create trigger zz_count_builds after insert on public.review_items for each statement execute function public.zz_count_builds();
do $$
declare v_proj uuid; v_season uuid; v_owner uuid; v_coach uuid; v_mgr uuid; v_fin uuid; f uuid; v_cf uuid; f1 uuid; f2 uuid; v_ids uuid[]; v_n int; v_err text; v_nc uuid; v_end uuid;
begin
  select id into v_proj from public.projects where slug = 'hadera';
  select id into v_season from public.seasons where project_id = v_proj and is_current;
  select id into v_owner from public.profiles where username = 'owner1';
  select id into v_coach from public.profiles where username = 'coach1';
  select id into v_mgr from public.profiles where username = 'mgr1';
  select id into v_fin from public.profiles where username = 'fin1';
  perform pg_temp.as_user(v_owner);
  select id into f from public.players where name_key = public.name_key('דוגמה שישי');
  select id into v_cf from public.contracts where player_id = f and season_id = v_season;
  perform public.files_register('[{"path":"חוזי נוער/שישי דוגמה/ז.pdf","size":100,"modified":"2026-12-01T10:00:00.000Z"},
                                  {"path":"חוזי נוער/שישי דוגמה/ח.pdf","size":100,"modified":"2026-12-01T10:00:00.000Z"}]');
  perform public.files_link_players();
  select id into f1 from public.files where name = 'ז.pdf'; select id into f2 from public.files where name = 'ח.pdf';
  perform public.doc_read_finish(f1, 'claude-opus-5-5', 1, 100, 50, '{"doc_kind":"annex","starts_on":"2026-08-15","ends_on":"2027-06-30","pay":[{"season":"","months":10,"total":6000}],
     "confidence":{"starts_on":"low","ends_on":"medium","months":"medium","total":"medium"}}');
  perform public.doc_read_finish(f2, 'claude-opus-5-5', 1, 100, 50, '{"doc_kind":"annex","starts_on":"2026-09-01","confidence":{"starts_on":"low"}}');
  v_ids := array(select id from public.review_items where file_id = f1 and status = 'open' and kind in ('doc_fill', 'doc_differs') order by id);
  perform pg_temp.ok('many: one file gives four findings to take (three empty fields, one that differs)', cardinality(v_ids) = 4
    and (select count(*) from public.review_items where id = any (v_ids) and kind = 'doc_differs') = 1);
  v_nc := (select id from public.review_items where file_id = f2 and kind = 'doc_fill' and status = 'open');
  begin perform public.review_decide_many(v_ids || v_nc, 'accept', null); v_err := null; exception when others then v_err := sqlerrm; end;
  perform pg_temp.ok('many: two different values for one field are refused, and nothing is taken', v_err = 'err.bulk_conflict'
    and (select starts_on from public.contracts where id = v_cf) is null and (select bool_and(status = 'open') from public.review_items where id = any (v_ids)));
  v_end := (select id from public.review_items where kind = 'contract_ending' and player_id = f and status = 'open');
  begin perform public.review_decide_many(v_ids || v_end, 'accept', null); v_err := null; exception when others then v_err := sqlerrm; end;
  perform pg_temp.ok('many: accept with a kind that needs a chosen value (or has none) is refused, and nothing is taken', v_end is not null and v_err = 'err.bulk_accept_kind'
    and (select pay_months from public.contracts where id = v_cf) is null and (select bool_and(status = 'open') from public.review_items where id = any (v_ids)));
  begin perform public.review_decide_many(v_ids, 'reopen', null); v_err := null; exception when others then v_err := sqlerrm; end;
  perform pg_temp.ok('many: only accept, done and dismiss', v_err = 'err.action_unknown');
  begin perform public.review_decide_many(v_ids || gen_random_uuid(), 'done', null); v_err := null; exception when others then v_err := sqlerrm; end;
  perform pg_temp.ok('many: an unknown finding stops them all', v_err = 'err.not_found' and (select bool_and(status = 'open') from public.review_items where id = any (v_ids)));
  perform pg_temp.ok('many: nothing chosen, nothing done', public.review_decide_many('{}', 'done', null) = 0);
  -- rights
  perform pg_temp.as_user(v_coach);
  begin perform public.review_decide_many(v_ids, 'done', null); v_err := null; exception when others then v_err := sqlerrm; end;
  perform pg_temp.ok('many: a coach cannot decide', v_err = 'err.not_allowed');
  perform pg_temp.as_user(v_fin);
  begin perform public.review_decide_many(v_ids, 'dismiss', null); v_err := null; exception when others then v_err := sqlerrm; end;
  perform pg_temp.ok('many: finance cannot decide', v_err = 'err.not_allowed');
  perform pg_temp.as_user(v_owner);
  perform public.admin_set_access(v_mgr, 'review', 2);
  update public.players set name_check = true where id = f;
  perform public.review_build();
  v_nc := (select id from public.review_items where kind = 'name_check' and player_id = f and status = 'open');
  perform pg_temp.as_user(v_mgr);
  begin perform public.review_decide_many(array[v_nc, v_ids[1]], 'done', null); v_err := null; exception when others then v_err := sqlerrm; end;
  perform pg_temp.ok('many: a manager who may decide names but not contracts decides none of a mixed choice',
    v_err = 'err.not_allowed' and (select status from public.review_items where id = v_nc) = 'open');
  v_n := public.review_decide_many(array[v_nc], 'done', 'נבדק');
  perform pg_temp.ok('many: he decides the names alone', v_n = 1 and (select status from public.review_items where id = v_nc) = 'done');
  -- accept all a file says, once
  perform pg_temp.as_user(v_owner);
  perform set_config('test.builds', '0', true);
  v_n := public.review_decide_many(v_ids, 'accept', 'מהמסמך');
  perform pg_temp.ok('many: the file''s four values are taken, as four decisions of a person', v_n = 4
    and (select starts_on = '2026-08-15' and ends_on = '2027-06-30' and pay_months = 10 and season_total_agorot = 600000 from public.contracts where id = v_cf)
    and (select count(*) from public.contract_claims where contract_id = v_cf and source = 'manual' and field in ('starts_on', 'ends_on', 'pay_months', 'season_total_agorot')) = 4);
  perform pg_temp.ok('many: each finding is done with the note and who decided, each in the audit log',
    (select bool_and(status = 'done' and decision = 'accept' and note = 'מהמסמך' and decided_by = v_owner) from public.review_items where id = any (v_ids))
    and (select count(*) from public.audit_log where action = 'review.accept' and entity_id = any (select x::text from unnest(v_ids) x)) = 4);
  perform pg_temp.ok('many: the list is rebuilt once, not once per finding', current_setting('test.builds', true) = '1');
  perform pg_temp.ok('many: the other file''s start now differs from the decided one', pg_temp.st('doc_differs', f, 'starts_on') = 'open');
  v_ids := array(select id from public.review_items where file_id = f2 and status = 'open');
  perform set_config('test.builds', '0', true);
  v_n := public.review_decide_many(v_ids, 'dismiss', 'לא רלוונטי');
  perform pg_temp.ok('many: dismiss with a note', v_n = cardinality(v_ids) and cardinality(v_ids) >= 1
    and (select bool_and(status = 'dismissed' and note = 'לא רלוונטי') from public.review_items where id = any (v_ids)) and current_setting('test.builds', true) = '1');
  perform pg_temp.ok('a single decision still works as before', (public.review_decide(v_ids[1], 'reopen'))->>'status' = 'open');
end $$;
rollback;
