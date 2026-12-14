-- Reports (stage 9b): every report's rows and totals against the screen function it comes from, the filters, who may
-- run which report, that no report carries a forbidden detail, and the audit line of an export.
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
create or replace function pg_temp.rep(p_report text, p_filters jsonb default '{}') returns jsonb language sql as $$ select public.report_run(p_report, p_filters) $$;
-- every key anywhere in a JSON document
create or replace function pg_temp.keys(j jsonb) returns setof text language sql as $$
  with recursive w(v) as (select j union all
    select c.v from w cross join lateral (
      select e.value from jsonb_each(case when jsonb_typeof(w.v) = 'object' then w.v else '{}' end) e
      union all select x from jsonb_array_elements(case when jsonb_typeof(w.v) = 'array' then w.v else '[]' end) x) c(v))
  select distinct k from w, jsonb_object_keys(case when jsonb_typeof(w.v) = 'object' then w.v else '{}' end) k $$;
create or replace function net.http_post(url text, body jsonb default '{}', params jsonb default '{}', headers jsonb default '{}', timeout_milliseconds int default 1000)
returns bigint language sql as $$ select 1::bigint $$;

do $$
declare v_proj uuid; v_season uuid; v_next uuid; v_owner uuid; v_fin uuid; v_mgr uuid; v_coach uuid; v_obs uuid; t_youth uuid; t_kids uuid;
  a uuid; b uuid; c uuid; d uuid; e uuid; w uuid; fa uuid; v_ca uuid; r jsonb; r2 jsonb; v_s text; v_n int; v_ok boolean; v_today text; v_audit int; al record; na text; nb text; nc text; nd text; ne text;
  reports text[] := array['contracts', 'pay_schedule', 'paid_vs_due', 'liabilities', 'deadlines', 'missing', 'review'];
begin
  select id into v_proj from public.projects where slug = 'hadera';
  select id into v_season from public.seasons where project_id = v_proj and is_current;
  insert into public.seasons (project_id, label, starts_on, ends_on, is_current) values (v_proj, '2027/28', '2027-07-01', '2028-06-30', false) on conflict do nothing;
  select id into v_next from public.seasons where project_id = v_proj and label = '2027/28';
  select id into t_youth from public.teams where project_id = v_proj and name = 'נוער';
  select id into t_kids from public.teams where project_id = v_proj and name = 'נערים א על';
  v_today := to_char((now() at time zone 'Asia/Jerusalem')::date, 'YYYY-MM-DD');
  perform public.setup_owner('owner1', 'Owner One');
  select id into v_owner from public.profiles where username = 'owner1';
  perform pg_temp.as_user(v_owner);
  v_fin := (public.admin_create_user('fin1', 'Finance One', 'finance')->>'id')::uuid;
  v_mgr := (public.admin_create_user('mgr1', 'Manager One', 'dept_manager', null, '{}', array[t_kids])->>'id')::uuid;
  -- this test's department manager keeps the levels he had before the user types (no contracts, dates or payments; the
  -- matrix of 14.12.2026 opens them to his teams, tested in test_user_types.sql)
  perform public.admin_set_access(v_mgr, 'contracts', 0); perform public.admin_set_access(v_mgr, 'deadlines', 0); perform public.admin_set_access(v_mgr, 'payments', 0);
  v_coach := (public.admin_create_user('coach1', 'Coach One', 'coach', null, (select array_agg(id) from public.departments))->>'id')::uuid;
  v_obs := (public.admin_create_user('obs1', 'Viewer One', 'observer')->>'id')::uuid;

  perform public.import_sheet_rows('lists.xls', '[
    {"sheet":"נוער","kind":"roster","key":"1","roster":{"full_name":"אלף בדיקה","team":"נוער","id_number":"000000018"},"data":{"monthly":"1500","pay_months":"10","season_cost":"15000","signed":"כן","end":"31.5.2027"}},
    {"sheet":"נוער","kind":"roster","key":"2","roster":{"full_name":"בית בדיקה","team":"נוער"},"data":{"monthly":"1000","pay_months":"10","signed":"כן"}},
    {"sheet":"נערים","kind":"roster","key":"3","roster":{"full_name":"גימל בדיקה","team":"נערים א על"},"data":{"monthly":"800","pay_months":"10"}},
    {"sheet":"נערים","kind":"roster","key":"4","roster":{"full_name":"דלת בדיקה","team":"נערים א על","id_number":"000000026"},"data":{}},
    {"sheet":"נוער","kind":"roster","key":"6","roster":{"full_name":"וו בדיקה","team":"נוער","status":"released"},"data":{}}]');
  perform public.import_sheet_rows('pay.xls', '[
    {"sheet":"שחקנים","kind":"player_pay","key":"1","roster":{"full_name":"אלף בדיקה","team":"נוער"},"data":{"paid":{"2026-08":1500,"2026-09":1500}}},
    {"sheet":"שחקנים","kind":"player_pay","key":"3","roster":{"full_name":"גימל בדיקה","team":"נערים א על"},"data":{"paid":{"2026-08":800,"2026-09":800,"2026-10":800,"2026-11":800,"2026-12":800}}},
    {"sheet":"שחקנים","kind":"player_pay","key":"5","roster":{"full_name":"הא בדיקה","team":"נוער"},"data":{"paid":{"2026-08":600}}}]');
  perform public.files_register('[{"path":"חוזי נוער/אלף בדיקה/חוזה אלף.pdf","size":200,"modified":"2026-12-01T10:00:00.000Z"}]');
  perform public.files_link_players();
  perform public.contracts_build();
  perform public.payments_build();
  select id into a from public.players where name_key = public.name_key('אלף בדיקה');
  select id into b from public.players where name_key = public.name_key('בית בדיקה');
  select id into c from public.players where name_key = public.name_key('גימל בדיקה');
  select id into d from public.players where name_key = public.name_key('דלת בדיקה');
  select id into e from public.players where name_key = public.name_key('הא בדיקה');
  select id into w from public.players where name_key = public.name_key('וו בדיקה');
  select id into fa from public.files where name = 'חוזה אלף.pdf';
  select full_name into na from public.players where id = a; select full_name into nb from public.players where id = b; select full_name into nc from public.players where id = c;
  select full_name into nd from public.players where id = d; select full_name into ne from public.players where id = e;
  select id into v_ca from public.contracts where player_id = a and season_id = v_season;
  perform public.payment_add(a, '2026-10-01', 100000, '2026-11-05', 'העברה');
  -- what must never reach a report: identity numbers, a parent, an address, a phone
  update public.player_private set address = 'רחוב בדיקה 7, חדרה' where player_id = d;
  insert into public.player_guardians (player_id, project_id, full_name, relation, phone, id_number) values (d, v_proj, 'הורה בדיקה', 'parent', '050-1234567', '000000034');
  -- a minor's contract read without the parents' signature; an option whose last day is near; next season's contract
  perform public.files_uploaded(fa);
  perform public.doc_read_finish(fa, 'claude-opus-5-5', 2, 1000, 300, '{"doc_kind":"minor","is_minor":true,"signatures":{"player":true,"club":true,"parents":false}}');
  insert into public.contract_clauses (project_id, contract_id, player_id, kind, deadline, "by", "text", source, status)
  values (v_proj, v_ca, a, 'option', current_date + 20, 'club', 'עונה נוספת', 'manual', 'open');
  insert into public.contracts (project_id, player_id, season_id, origin, monthly_agorot, pay_months) values (v_proj, a, v_next, 'manual', 175000, 10);
  perform public.review_build();

  -- ───────── 1. contracts ─────────
  r := pg_temp.rep('contracts');
  perform pg_temp.ok('contracts: one row per contract of the contracts screen', jsonb_array_length(r->'rows') = (select count(*) from public.contracts_list(v_season)) and jsonb_array_length(r->'rows') = 3);
  perform pg_temp.ok('contracts: the monthly total is the sum of the screen''s monthly sums', (r->'totals'->>'monthly_agorot')::bigint = (select sum(monthly_agorot) from public.contracts_list(v_season)) and (r->'totals'->>'monthly_agorot')::bigint = 330000);
  perform pg_temp.ok('contracts: the season total is the sum of the screen''s season totals', (r->'totals'->>'season_total_agorot')::bigint = (select coalesce(sum(season_total_agorot), 0) from public.contracts_list(v_season)));
  perform pg_temp.ok('contracts: signed and with-a-file counts as on the screen', (r->'totals'->>'signed')::int = (select count(*) from public.contracts_list(v_season) where signed)
    and (r->'totals'->>'with_file')::int = (select count(*) from public.contracts_list(v_season) where documents > 0) and (r->'totals'->>'with_file')::int = 1);
  perform pg_temp.ok('contracts: the team totals add up to the overall totals', (select sum((x->>'monthly_agorot')::bigint) from jsonb_array_elements(r->'teams') x) = (r->'totals'->>'monthly_agorot')::bigint
    and (select sum((x->>'contracts')::int) from jsonb_array_elements(r->'teams') x) = (r->'totals'->>'contracts')::int);
  perform pg_temp.ok('contracts: a row carries dates as dates and money in agorot', exists (select 1 from jsonb_array_elements(r->'rows') x
    where x->>'player' = na and x->>'ends_on' = '2027-05-31' and (x->>'monthly_agorot')::bigint = 150000 and (x->>'pay_months')::numeric = 10 and (x->>'has_file')::boolean));
  perform pg_temp.ok('contracts: the head names the club, the report, the season and who asked', r->'head'->>'club' = 'הפועל חדרה' and r->'head'->>'title' = 'חוזים לפי קבוצה'
    and r->'head'->>'season' = '2026/27' and r->'head'->>'by' = 'Owner One' and r->'head'->>'team' is null);
  perform pg_temp.ok('contracts: the file name follows the rule, all teams', r->'head'->>'file_name' = 'הפועל חדרה - חוזים לפי קבוצה - כל הקבוצות - ' || v_today);
  r := pg_temp.rep('contracts', jsonb_build_object('team', t_kids));
  perform pg_temp.ok('contracts: a team filter keeps that team''s contracts only, and names it in the file', jsonb_array_length(r->'rows') = (select count(*) from public.contracts_list(v_season) where team_id = t_kids)
    and jsonb_array_length(r->'rows') = 1 and r->'head'->>'file_name' = 'הפועל חדרה - חוזים לפי קבוצה - נערים א על - ' || v_today);

  -- ───────── 2. monthly pay schedule ─────────
  r := pg_temp.rep('pay_schedule');
  perform pg_temp.ok('pay schedule: the total is everything the contracts make due in the season', (r->'totals'->>'total')::bigint = (select sum(season_due_agorot) from public.payments_table(v_season))
    and (r->'totals'->>'total')::bigint = (1500 + 1000 + 800) * 10 * 100);
  perform pg_temp.ok('pay schedule: each month''s total is that month''s due on the payments screen', not exists (
    select 1 from (select (m->>'month') mo, sum((m->>'due')::bigint) due from public.payments_table(v_season) x, jsonb_array_elements(x.months) m where (m->>'due')::bigint > 0 group by 1) q
     where (r->'totals'->'cells'->>q.mo)::bigint is distinct from q.due) and jsonb_array_length(r->'months') = 10);
  perform pg_temp.ok('pay schedule: the teams add up to each month''s total', not exists (select 1 from jsonb_array_elements_text(r->'months') mo
     where (select sum(coalesce((tm->'cells'->>mo)::bigint, 0)) from jsonb_array_elements(r->'teams') tm) <> (r->'totals'->'cells'->>mo)::bigint));
  perform pg_temp.ok('pay schedule: a player''s row is his months and their total', exists (select 1 from jsonb_array_elements(r->'rows') x where x->>'player' = nc
    and (x->>'total')::bigint = 800000 and (x->'cells'->>'2026-08-01')::bigint = 80000 and x->>'team' = 'נערים א על'));
  r := pg_temp.rep('pay_schedule', '{"from":"2026-09-01","to":"2026-11-01"}');
  perform pg_temp.ok('pay schedule: a range of months keeps only those months, and the total follows', jsonb_array_length(r->'months') = 3 and (r->'totals'->>'total')::bigint = 3300 * 3 * 100
    and r->'head'->'filters'->>'from' = '2026-09-01' and r->'head'->'filters'->>'to' = '2026-11-01');
  perform pg_temp.ok('pay schedule: a range that ends before it starts is refused', pg_temp.try_as('authenticated', v_owner, $q$select public.report_run('pay_schedule', '{"from":"2026-12-01","to":"2026-09-01"}')::text$q$) = 'ERROR err.value_invalid');

  -- ───────── 3. paid against due ─────────
  r := pg_temp.rep('paid_vs_due');
  perform pg_temp.ok('paid vs due: due to this day equals the payments screen', (r->'totals'->>'due_to_date_agorot')::bigint = (select sum(due_to_date_agorot) from public.payments_table(v_season)));
  perform pg_temp.ok('paid vs due: paid equals the payments screen', (r->'totals'->>'paid_agorot')::bigint = (select sum(paid_agorot) from public.payments_table(v_season))
    and (r->'totals'->>'paid_agorot')::bigint = (1500 + 1500 + 1000 + 800 * 5 + 600) * 100);
  perform pg_temp.ok('paid vs due: what is still owed and to how many, as on the payments screen', (r->'totals'->>'open_agorot')::bigint =
      (select coalesce(sum(due_to_date_agorot - paid_agorot) filter (where due_to_date_agorot > paid_agorot), 0) from public.payments_table(v_season))
    and (r->'totals'->>'owing')::int = (select count(*) from public.payments_table(v_season) where due_to_date_agorot > paid_agorot));
  perform pg_temp.ok('paid vs due: every row''s balance is due to date minus paid, as on the screen', not exists (
    select 1 from jsonb_array_elements(r->'rows') x join public.payments_table(v_season) p on p.full_name = x->>'player'
     where (x->>'balance_agorot')::bigint <> p.due_to_date_agorot - p.paid_agorot or (x->>'due_to_date_agorot')::bigint <> p.due_to_date_agorot or (x->>'paid_agorot')::bigint <> p.paid_agorot)
    and jsonb_array_length(r->'rows') = (select count(*) from public.payments_table(v_season)));
  perform pg_temp.ok('paid vs due: months behind is the balance over the monthly sum, rounded up', exists (select 1 from jsonb_array_elements(r->'rows') x
     where x->>'player' = nb and (x->>'months_behind')::int = ceil((x->>'balance_agorot')::numeric / 100000) and (x->>'months_behind')::int > 0));
  perform pg_temp.ok('paid vs due: paid with no contract sum is money ahead, not months behind', exists (select 1 from jsonb_array_elements(r->'rows') x
     where x->>'player' = ne and (x->>'balance_agorot')::bigint = -60000 and (x->>'months_behind')::int = 0));
  perform pg_temp.ok('paid vs due: the teams add up to the totals', (select sum((x->>'paid_agorot')::bigint) from jsonb_array_elements(r->'teams') x) = (r->'totals'->>'paid_agorot')::bigint
    and (select sum((x->>'open_agorot')::bigint) from jsonb_array_elements(r->'teams') x) = (r->'totals'->>'open_agorot')::bigint);
  r := pg_temp.rep('paid_vs_due', '{"from":"2026-08-01","to":"2026-09-01"}');
  perform pg_temp.ok('paid vs due: a range of months counts only those months', (r->'totals'->>'paid_agorot')::bigint =
      (select sum((m->>'paid')::bigint) from public.payments_table(v_season) x, jsonb_array_elements(x.months) m where (m->>'month')::date between '2026-08-01' and '2026-09-01')
    and (r->'totals'->>'due_to_date_agorot')::bigint = 3300 * 2 * 100);

  -- ───────── 4. liabilities and forecast ─────────
  r := pg_temp.rep('liabilities');
  perform pg_temp.ok('liabilities: the commitment is the season''s due on the payments screen', (r->'totals'->>'due')::bigint = (select sum(season_due_agorot) from public.payments_table(v_season)));
  perform pg_temp.ok('liabilities: paid equals the payments screen', (r->'totals'->>'paid')::bigint = (select sum(paid_agorot) from public.payments_table(v_season)));
  perform pg_temp.ok('liabilities: open adds up to each player''s remaining (due for the season − paid, never below 0)', (r->'totals'->>'open')::bigint =
    (select sum(greatest(0, season_due_agorot - paid_agorot)) from public.payments_table(v_season)));
  perform pg_temp.ok('liabilities: the teams add up to every month''s commitment, paid and open', not exists (select 1 from jsonb_array_elements(r->'months') mo, lateral (select mo->>'month' k) z
     where (select sum(coalesce((tm->'cells'->z.k->>'due')::bigint, 0)) from jsonb_array_elements(r->'teams') tm) <> (r->'totals'->'cells'->z.k->>'due')::bigint
        or (select sum(coalesce((tm->'cells'->z.k->>'open')::bigint, 0)) from jsonb_array_elements(r->'teams') tm) <> (r->'totals'->'cells'->z.k->>'open')::bigint));
  perform pg_temp.ok('liabilities: a payment ahead settles the player''s oldest months first', (select (tm->'cells'->'2026-12-01'->>'open')::bigint from jsonb_array_elements(r->'teams') tm where tm->>'team' = 'נערים א על') = 0
    and (select (tm->'cells'->'2027-01-01'->>'open')::bigint from jsonb_array_elements(r->'teams') tm where tm->>'team' = 'נערים א על') = 80000);
  perform pg_temp.ok('liabilities: months already due are marked as past', (select bool_and((mo->>'past')::boolean = ((mo->>'due_on')::date < (r->'head'->>'today')::date)) from jsonb_array_elements(r->'months') mo));
  perform pg_temp.ok('liabilities: the next season from a contract that runs on', jsonb_array_length(r->'forecast') = 1 and r->'forecast'->0->>'season' = '2027/28'
    and (r->'forecast'->0->>'due')::bigint = 1750000 and r->'forecast'->0->'teams'->0->>'team' = 'נוער');

  -- ───────── 5. deadlines ─────────
  r := pg_temp.rep('deadlines');
  perform pg_temp.ok('deadlines: one row per date of the deadlines screen', jsonb_array_length(r->'rows') = (select count(*) from public.deadlines_list()) and jsonb_array_length(r->'rows') >= 2);
  perform pg_temp.ok('deadlines: counts by urgency equal the screen''s', (r->'totals'->'by_severity'->>'high')::int = (select count(*) from public.deadlines_list() where severity = 'high')
    and (r->'totals'->'by_severity'->>'low')::int = (select count(*) from public.deadlines_list() where severity = 'low')
    and (select sum(v::int) from jsonb_each_text(r->'totals'->'by_severity') q(k, v)) = (r->'totals'->>'count')::int);
  perform pg_temp.ok('deadlines: the option, its date, days left and who holds it', exists (select 1 from jsonb_array_elements(r->'rows') x
     where x->>'kind' = 'option' and (x->>'on_date')::date = current_date + 20 and (x->>'days_left')::int = 20 and x->>'by' = 'club' and x->>'severity' = 'high'));
  r := pg_temp.rep('deadlines', jsonb_build_object('team', t_kids));
  perform pg_temp.ok('deadlines: a team filter keeps that team''s dates only', jsonb_array_length(r->'rows') = (select count(*) from public.deadlines_list() where team_name = 'נערים א על'));

  -- ───────── 6. no contract, missing documents ─────────
  r := pg_temp.rep('missing');
  perform pg_temp.ok('missing: players in a squad with no contract (a released player is not)', (select array_agg(x->>'player' order by x->>'player') from jsonb_array_elements(r->'no_contract') x) = array[nd, ne]);
  perform pg_temp.ok('missing: a contract marked signed with no file, as the review list finds it', jsonb_array_length(r->'signed_no_file') = 1 and r->'signed_no_file'->0->>'player' = nb
    and (r->'totals'->>'signed_no_file')::int = (select count(*) from public.review_list() where kind = 'signed_no_file' and status = 'open'));
  perform pg_temp.ok('missing: a minor''s contract without the parents'' signature, as the review list finds it', jsonb_array_length(r->'minor_unsigned') = 1 and r->'minor_unsigned'->0->>'file_name' = 'חוזה אלף.pdf'
    and (r->'totals'->>'minor_unsigned')::int = (select count(*) from public.review_list() where kind = 'doc_minor_unsigned' and status = 'open'));
  perform public.review_decide((select id from public.review_items where kind = 'signed_no_file' and player_id = b), 'dismiss', null, 'החוזה אצל הסוכן');
  r := pg_temp.rep('missing', jsonb_build_object('team', t_youth));
  perform pg_temp.ok('missing: a finding decided on the review list is not listed again; a team filter keeps its team', jsonb_array_length(r->'signed_no_file') = 0
    and (select array_agg(x->>'player') from jsonb_array_elements(r->'no_contract') x) = array[ne] and jsonb_array_length(r->'minor_unsigned') = 1);

  -- ───────── 7. open review items ─────────
  r := pg_temp.rep('review');
  perform pg_temp.ok('review: the total is the review list''s open count', (r->'totals'->>'total')::int = (public.review_counts()->>'total')::int and jsonb_array_length(r->'rows') = (r->'totals'->>'total')::int);
  perform pg_temp.ok('review: by kind as on the review list', r->'totals'->'by_kind' = public.review_counts()->'by_kind');
  perform pg_temp.ok('review: by severity as on the review list', r->'totals'->'by_severity' = public.review_counts()->'by_severity');
  perform pg_temp.ok('review: the most urgent come first', (r->'rows'->0->>'severity') = 'high');
  r := pg_temp.rep('review', jsonb_build_object('team', t_youth));
  perform pg_temp.ok('review: a team filter keeps that team''s findings only', (r->'totals'->>'total')::int = (select count(*) from public.review_list() where status = 'open' and team_name = 'נוער')
    and not exists (select 1 from jsonb_array_elements(r->'rows') x where x->>'team' is distinct from 'נוער'));

  -- ───────── what no report may carry ─────────
  v_ok := true;
  foreach v_s in array reports loop
    r := pg_temp.rep(v_s);
    if r::text ~ '000000018|000000026|000000034|הורה בדיקה|050-1234567|רחוב בדיקה' then v_ok := false; raise notice 'leak in %', v_s; end if;
  end loop;
  perform pg_temp.ok('no report carries an identity number, a parent, a phone or an address', v_ok);
  select count(*) into v_n from unnest(reports) q(n), lateral pg_temp.keys(pg_temp.rep(q.n)) k
   where k ~ '(id_number|address|phone|guardian|parent|birth)';
  perform pg_temp.ok('no report has a column for them either', v_n = 0);
  select count(*) into v_n from unnest(reports) q(n), lateral pg_temp.keys(pg_temp.rep(q.n)) k where k ~ '(_id|^id)$' and k not in ('season_id', 'team_id');
  perform pg_temp.ok('no report carries row ids, only names, dates and sums', v_n = 0);

  -- ───────── rights ─────────
  perform pg_temp.ok('owner: all seven reports', (select count(*) from unnest(reports) q(s) where pg_temp.try_as('authenticated', v_owner, format('select (public.report_run(%L)->''head''->>''report'')', s)) = s) = 7);
  perform pg_temp.ok('finance: all seven reports', (select count(*) from unnest(reports) q(s) where pg_temp.try_as('authenticated', v_fin, format('select (public.report_run(%L)->''head''->>''report'')', s)) = s) = 7);
  perform pg_temp.ok('finance: the same pay totals as the owner', pg_temp.try_as('authenticated', v_fin, $q$select public.report_run('paid_vs_due')->'totals'->>'paid_agorot'$q$)
    = pg_temp.try_as('authenticated', v_owner, $q$select public.report_run('paid_vs_due')->'totals'->>'paid_agorot'$q$));
  perform pg_temp.ok('coach: no report at all', (select count(*) from unnest(reports) q(s) where pg_temp.try_as('authenticated', v_coach, format('select public.report_run(%L)::text', s)) = 'ERROR err.not_allowed') = 7);
  perform pg_temp.ok('viewer: no report at all', (select count(*) from unnest(reports) q(s) where pg_temp.try_as('authenticated', v_obs, format('select public.report_run(%L)::text', s)) = 'ERROR err.not_allowed') = 7);
  perform pg_temp.ok('signed out: the reports cannot be called', pg_temp.try_as('anon', null, $q$select public.report_run('contracts')::text$q$) = 'DENIED'
    and pg_temp.try_as('anon', null, $q$select public.report_export('contracts', 'xlsx')::text$q$) = 'DENIED'
    and pg_temp.try_as('anon', null, $q$select public.report_contracts()::text$q$) = 'DENIED');
  perform pg_temp.ok('the inner helpers are closed to signed-in users', not has_function_privilege('authenticated', 'public.report_head(text,uuid,uuid,jsonb)', 'execute')
    and not has_function_privilege('authenticated', 'public.report_pay_cells(uuid,text,date,date)', 'execute'));
  perform pg_temp.ok('department manager: no contracts, no pay reports, no missing list', (select count(*) from unnest(array['contracts', 'pay_schedule', 'paid_vs_due', 'liabilities', 'deadlines', 'missing']) q(s)
     where pg_temp.try_as('authenticated', v_mgr, format('select public.report_run(%L)::text', s)) = 'ERROR err.not_allowed') = 6);
  perform pg_temp.ok('department manager: the review report has only what his review list shows (his team, the players'' kinds)',
    pg_temp.try_as('authenticated', v_mgr, $q$select (select count(*) from jsonb_array_elements(public.report_run('review')->'rows') x where x->>'kind' not in ('name_check') or x->>'team' is distinct from 'נערים א על')$q$) = '0'
    and pg_temp.try_as('authenticated', v_mgr, $q$select public.report_run('review')->'totals'->>'total'$q$) = pg_temp.try_as('authenticated', v_mgr, $q$select public.review_counts()->>'total'$q$));
  perform pg_temp.as_user(v_owner);
  perform public.admin_set_access(v_mgr, 'payments', 1);
  perform pg_temp.ok('department manager given pay: only his team''s players, the same totals as his payments screen',
    pg_temp.try_as('authenticated', v_mgr, $q$select string_agg(x->>'player', ',') from jsonb_array_elements(public.report_run('paid_vs_due')->'rows') x$q$) = nc
    and pg_temp.try_as('authenticated', v_mgr, $q$select public.report_run('paid_vs_due')->'totals'->>'paid_agorot'$q$)
      = pg_temp.try_as('authenticated', v_mgr, $q$select sum(paid_agorot)::text from public.payments_table((select id from public.seasons where is_current))$q$));
  perform pg_temp.ok('a report that does not exist is refused', pg_temp.try_as('authenticated', v_owner, $q$select public.report_run('salaries')::text$q$) = 'ERROR err.report_unknown');
  perform pg_temp.ok('a season or team of no club of mine, or a filter that is not an id, is refused',
    pg_temp.try_as('authenticated', v_owner, format('select public.report_run(''contracts'', %L)::text', jsonb_build_object('season', gen_random_uuid()))) = 'ERROR err.not_found'
    and pg_temp.try_as('authenticated', v_owner, format('select public.report_run(''contracts'', %L)::text', jsonb_build_object('team', gen_random_uuid()))) = 'ERROR err.not_found'
    and pg_temp.try_as('authenticated', v_owner, $q$select public.report_run('contracts', '{"team":"נוער"}')::text$q$) = 'ERROR err.value_invalid');

  -- ───────── the audit line of an export ─────────
  perform pg_temp.as_user(v_owner);
  select count(*) into v_audit from public.audit_log where action = 'report.export';
  r := pg_temp.rep('paid_vs_due', jsonb_build_object('team', t_kids));
  perform pg_temp.ok('looking at a report writes nothing to the audit log', (select count(*) from public.audit_log where action = 'report.export') = v_audit);
  r2 := public.report_export('paid_vs_due', 'xlsx', jsonb_build_object('team', t_kids));
  perform pg_temp.ok('an export gives the same report as the screen', r2->'totals' = r->'totals' and r2->'rows' = r->'rows');
  select * into al from public.audit_log where action = 'report.export' order by id desc limit 1;
  perform pg_temp.ok('an export writes one audit line: who, which report, format and filters', (select count(*) from public.audit_log where action = 'report.export') = v_audit + 1
    and al.actor = v_owner and al.entity = 'report' and al.entity_id = 'paid_vs_due' and al.detail->>'format' = 'xlsx' and al.detail->'filters'->>'team' = t_kids::text);
  perform pg_temp.ok('the audit line holds no data: no name, no sum', al.detail::text !~ 'בדיקה' and not (al.detail ? 'rows') and not (al.detail ? 'totals') and al.detail::text !~ '80000');
  perform pg_temp.ok('an export in an unknown format is refused and writes nothing', pg_temp.try_as('authenticated', v_owner, $q$select public.report_export('contracts', 'csv')::text$q$) = 'ERROR err.value_invalid'
    and (select count(*) from public.audit_log where action = 'report.export') = v_audit + 1);
  perform pg_temp.ok('an export someone may not run writes nothing', pg_temp.try_as('authenticated', v_coach, $q$select public.report_export('contracts', 'pdf')::text$q$) = 'ERROR err.not_allowed'
    and (select count(*) from public.audit_log where action = 'report.export') = v_audit + 1);
end $$;
rollback;
