-- User types (14.12.2026): every type of the Users screen, AS THAT USER, through the tables (the REST path: row level
-- security) and through the RPCs: what it reads and what it does not, what it writes, its team scope, the dates without
-- sums, the notifications, the reports, the assistant's datasets, the rules of managing users, the matrix the screen
-- shows (role_matrix), and that the types that existed before behave as before. Invented names and numbers only. Rolls back.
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
-- every key anywhere in a JSON document
create or replace function pg_temp.keys(j jsonb) returns setof text language sql as $$
  with recursive w(v) as (select j union all
    select c.v from w cross join lateral (
      select e.value from jsonb_each(case when jsonb_typeof(w.v) = 'object' then w.v else '{}' end) e
      union all select x from jsonb_array_elements(case when jsonb_typeof(w.v) = 'array' then w.v else '[]' end) x) c(v))
  select distinct k from w, jsonb_object_keys(case when jsonb_typeof(w.v) = 'object' then w.v else '{}' end) k $$;
create or replace function net.http_post(url text, body jsonb default '{}', params jsonb default '{}', headers jsonb default '{}', timeout_milliseconds int default 1000)
returns bigint language sql as $$ select 1::bigint $$;
-- the matrix before the user types (20261213000001_foundation.sql), to show the types that existed keep their levels
create or replace function pg_temp.old_level(p_role text, p_area text) returns int language sql as $$
  select case
    when p_role in ('owner','admin') then 2
    when p_role = 'finance' then case when p_area in ('payments','finance') then 2
      when p_area in ('contracts','documents','private','players','squads','transfers','review','assistant','reports') then 1 else 0 end
    when p_role = 'dept_manager' then case when p_area in ('players','squads') then 2 when p_area in ('transfers','review','assistant','reports') then 1 else 0 end
    when p_role in ('coach','observer') then case when p_area in ('players','squads') then 1 else 0 end
    else 0 end $$;

create temp table who (k text primary key, u uuid, role text, ord int);       -- the users of this test, one of each type
create temp table sc (k text, player uuid);                                    -- the players each user's teams hold (any season)
create temp table ids (k text primary key, v uuid);
create or replace function pg_temp.id(p text) returns uuid language sql as $$ select v from ids where k = p $$;
create or replace function pg_temp.u(p text) returns uuid language sql as $$ select u from who where k = p $$;

-- ───────── The club: three teams in two departments, a player in each with everything a player can have ─────────
do $$
declare v_proj uuid; v_season uuid; v_owner uuid; t_sen uuid; t_youth uuid; t_kids uuid; d_sen uuid; d_yup uuid; v_today date;
  s uuid; a uuid; c uuid; fs uuid; fa uuid; fc uuid; v_cs uuid; v_ca uuid; v_cc uuid;
begin
  select id into v_proj from public.projects where slug = 'hadera';
  select id into v_season from public.seasons where project_id = v_proj and is_current;
  select id into t_sen from public.teams where project_id = v_proj and name = 'בוגרים';
  select id into t_youth from public.teams where project_id = v_proj and name = 'נוער';
  select id into t_kids from public.teams where project_id = v_proj and name = 'נערים א על';
  select id into d_sen from public.departments where project_id = v_proj and code = 'seniors';
  select id into d_yup from public.departments where project_id = v_proj and code = 'youth_upper';
  v_today := public.club_today(v_proj);
  perform public.setup_owner('owner1', 'Owner One');
  select id into v_owner from public.profiles where username = 'owner1';
  perform pg_temp.as_user(v_owner);
  insert into who values ('owner', v_owner, 'owner', 1),
    ('admin', (public.admin_create_user('admin1', 'Admin One', 'admin')->>'id')::uuid, 'admin', 2),
    ('fin', (public.admin_create_user('fin1', 'Finance One', 'finance')->>'id')::uuid, 'finance', 3),
    ('board', (public.admin_create_user('board1', 'Board One', 'board')->>'id')::uuid, 'board', 4),
    ('mgr', (public.admin_create_user('mgr1', 'Youth Manager', 'dept_manager', null, array[d_yup])->>'id')::uuid, 'dept_manager', 5),
    ('coachs', (public.admin_create_user('coachs', 'Senior Coach', 'coach', null, '{}', array[t_sen])->>'id')::uuid, 'coach', 6),
    ('coachy', (public.admin_create_user('coachy', 'Youth Coach', 'coach', null, array[d_yup])->>'id')::uuid, 'coach', 7),
    ('scout', (public.admin_create_user('scout1', 'Scout One', 'scout')->>'id')::uuid, 'scout', 8),
    ('sport', (public.admin_create_user('sport1', 'Sporting One', 'sporting')->>'id')::uuid, 'sporting', 9),
    ('tm', (public.admin_create_user('tm1', 'Team Manager', 'team_manager', null, '{}', array[t_kids])->>'id')::uuid, 'team_manager', 10),
    ('med', (public.admin_create_user('med1', 'Medical One', 'medical')->>'id')::uuid, 'medical', 11),
    ('meds', (public.admin_create_user('meds', 'Senior Medical', 'medical', null, '{}', array[t_sen])->>'id')::uuid, 'medical', 12),
    ('obs', (public.admin_create_user('obs1', 'Viewer One', 'observer')->>'id')::uuid, 'observer', 13);

  -- סמך: the senior team; אלף: נוער; גימל: נערים א על (both youth, one department)
  perform public.import_sheet_rows('lists.xls', format('[
    {"sheet":"בוגרים","kind":"roster","key":"1","roster":{"full_name":"סמך בדיקה","team":"בוגרים","id_number":"000000034"},"data":{"monthly":"5000","pay_months":"10","signed":"כן","end":"%s"}},
    {"sheet":"נוער","kind":"roster","key":"2","roster":{"full_name":"אלף בדיקה","team":"נוער","id_number":"000000018"},"data":{"monthly":"1500","pay_months":"10","signed":"כן","end":"31.5.2027"}},
    {"sheet":"נערים","kind":"roster","key":"3","roster":{"full_name":"גימל בדיקה","team":"נערים א על","id_number":"000000026"},"data":{"monthly":"800","pay_months":"10","signed":"כן","end":"%s"}}]',
    to_char(v_today + 35, 'DD.MM.YYYY'), to_char(v_today + 35, 'DD.MM.YYYY'))::jsonb);
  perform public.import_sheet_rows('pay.xls', '[
    {"sheet":"שחקנים","kind":"player_pay","key":"1","roster":{"full_name":"סמך בדיקה","team":"בוגרים"},"data":{"paid":{"2026-08":"500"}}},
    {"sheet":"שחקנים","kind":"player_pay","key":"2","roster":{"full_name":"אלף בדיקה","team":"נוער"},"data":{"paid":{"2026-08":"200"}}},
    {"sheet":"שחקנים","kind":"player_pay","key":"3","roster":{"full_name":"גימל בדיקה","team":"נערים א על"},"data":{"paid":{"2026-08":"100"}}}]');
  perform public.files_register('[{"path":"חוזי בוגרים/סמך בדיקה/חוזה סמך.pdf","size":200,"modified":"2026-12-01T10:00:00.000Z"},
                                  {"path":"חוזי נוער/אלף בדיקה/חוזה אלף.pdf","size":200,"modified":"2026-12-01T10:00:00.000Z"},
                                  {"path":"חוזי נערים/גימל בדיקה/חוזה גימל.pdf","size":200,"modified":"2026-12-01T10:00:00.000Z"},
                                  {"path":"חוזים כלליים/מסמך ללא שחקן.pdf","size":200,"modified":"2026-12-01T10:00:00.000Z"}]');
  perform public.files_link_players();
  perform public.contracts_build(); perform public.payments_build();
  select id into s from public.players where name_key = public.name_key('סמך בדיקה');
  select id into a from public.players where name_key = public.name_key('אלף בדיקה');
  select id into c from public.players where name_key = public.name_key('גימל בדיקה');
  select id into fs from public.files where name = 'חוזה סמך.pdf';
  select id into fa from public.files where name = 'חוזה אלף.pdf';
  select id into fc from public.files where name = 'חוזה גימל.pdf';
  select id into v_cs from public.contracts where player_id = s and season_id = v_season;
  select id into v_ca from public.contracts where player_id = a and season_id = v_season;
  select id into v_cc from public.contracts where player_id = c and season_id = v_season;
  perform public.contract_update(v_cs, '{"monthly_agorot":"520000"}');
  perform public.contract_update(v_ca, '{"monthly_agorot":"160000"}');
  perform public.contract_update(v_cc, '{"monthly_agorot":"85000"}');
  update public.player_private set address = 'רחוב הדוגמה 1' where player_id in (s, a, c);
  insert into public.player_guardians (player_id, project_id, full_name, relation, phone)
  values (a, v_proj, 'הורה אלף', 'parent', '0500000001'), (c, v_proj, 'הורה גימל', 'parent', '0500000002'), (s, v_proj, 'איש קשר סמך', 'other', '0500000003');
  perform public.files_uploaded(fs); perform public.files_uploaded(fa); perform public.files_uploaded(fc);
  perform public.doc_read_finish(fs, 'claude-opus-5-5', 2, 1000, 300, '{"doc_kind":"senior","signatures":{"player":true,"club":true}}');
  perform public.doc_read_finish(fa, 'claude-opus-5-5', 2, 1000, 300, '{"doc_kind":"minor","is_minor":true,"signatures":{"player":true,"club":true,"parents":false}}');
  perform public.doc_read_finish(fc, 'claude-opus-5-5', 2, 1000, 300, '{"doc_kind":"minor","is_minor":true,"signatures":{"player":true,"club":true,"parents":false}}');
  -- an option of each player (its text is a contract term), a release sum (money) and a loan with the other club's name
  insert into public.contract_clauses (project_id, contract_id, player_id, file_id, kind, deadline, "by", "text", source, status)
  values (v_proj, v_cs, s, fs, 'option', v_today + 20, 'club', 'אופציה לעונה נוספת תמורת סכום סודי', 'manual', 'open'),
         (v_proj, v_ca, a, fa, 'option', v_today + 20, 'player', 'אופציה לעונה נוספת תמורת סכום סודי', 'manual', 'open'),
         (v_proj, v_cc, c, fc, 'option', v_today + 20, 'both', 'אופציה לעונה נוספת תמורת סכום סודי', 'manual', 'open');
  insert into public.contract_clauses (project_id, contract_id, player_id, file_id, kind, amount_agorot, "text", source, status)
  values (v_proj, v_cs, s, fs, 'release', 75000000, 'סעיף שחרור בסך 750,000', 'manual', 'open');
  insert into public.contract_clauses (project_id, contract_id, player_id, file_id, kind, starts_on, ends_on, counter_club, direction, amount_agorot, "text", source, status)
  values (v_proj, v_cc, c, fc, 'loan', v_today - 100, v_today + 33, 'מועדון דוגמה', 'out', 1200000, 'השאלה בתשלום', 'manual', 'open');
  perform public.contract_draft_save(null, 'senior', s, v_season, 'טיוטה סמך', '{}');
  perform public.contract_draft_save(null, 'youth-minor', a, v_season, 'טיוטה אלף', '{}');
  perform public.contract_draft_save(null, 'youth-minor', c, v_season, 'טיוטה גימל', '{}');
  perform public.review_build();
  -- the dates' notifications, a week on (each threshold crossed after the users were made)
  perform public.notify_build_inner(v_proj, now() + interval '7 days', null);
  insert into ids values ('proj', v_proj), ('season', v_season), ('sen', t_sen), ('youth', t_youth), ('kids', t_kids), ('d_sen', d_sen), ('d_yup', d_yup),
    ('s', s), ('a', a), ('c', c), ('fs', fs), ('fa', fa), ('fc', fc), ('cs', v_cs), ('ca', v_ca), ('cc', v_cc);
  -- the players of each user's teams, as the superuser sees them (an empty scope = every team)
  insert into sc select w.k, tp.player_id from who w join public.profiles p on p.id = w.u
    join public.team_players tp on (p.team_ids = '{}' and p.department_ids = '{}') or tp.team_id = any (p.team_ids)
      or tp.team_id in (select t.id from public.teams t where t.department_id = any (p.department_ids))
   group by w.k, tp.player_id;
end $$;
grant select on who, sc, ids to authenticated;

-- ───────── 1. Through the tables (row level security), as each user: all, only his teams', or nothing ─────────
-- A: every row; S: exactly the rows of the players of his teams; N: none. Order of the users: owner admin fin board mgr
-- coachs coachy scout sport tm med meds obs. The player of a row reached through a contract or a file is that one's.
create temp table texp (t text, pcol text, e text[]);
insert into texp values
  ('players',          'id',                                                              '{A,A,A,A,S,S,S,A,A,S,A,S,A}'),
  ('team_players',     'player_id',                                                       '{A,A,A,A,S,S,S,A,A,S,A,S,A}'),
  ('contracts',        'player_id',                                                       '{A,A,A,A,S,N,N,N,A,N,N,N,N}'),
  ('contract_claims',  '(select x.player_id from public.contracts x where x.id = contract_id)', '{A,A,A,A,S,N,N,N,A,N,N,N,N}'),
  ('change_log',       '(select x.player_id from public.contracts x where x.id = contract_id)', '{A,A,A,A,S,N,N,N,A,N,N,N,N}'),
  ('contract_clauses', 'player_id',                                                       '{A,A,A,A,S,N,N,N,A,N,N,N,N}'),
  ('payments',         'player_id',                                                       '{A,A,A,A,S,N,N,N,N,N,N,N,N}'),
  ('files',            'player_id',                                                       '{A,A,A,N,N,N,N,N,N,N,N,N,N}'),
  ('doc_reads',        '(select x.player_id from public.files x where x.id = file_id)',   '{A,A,A,N,N,N,N,N,N,N,N,N,N}'),
  ('player_private',   'player_id',                                                       '{A,A,A,N,N,N,N,N,N,S,N,N,N}'),
  ('player_guardians', 'player_id',                                                       '{A,A,A,N,N,N,N,N,N,S,N,N,N}'),
  ('contract_drafts',  'player_id',                                                       '{A,A,A,N,N,N,N,N,N,N,N,N,N}'),
  ('sheet_rows',       'player_id',                                                       '{A,A,N,N,N,N,N,N,N,N,N,N,N}');
do $$
declare x record; w record; v_exp int; v_seen text; v_out text; m text;
begin
  for x in select * from texp loop
    for w in select * from who order by ord loop
      m := x.e[w.ord];
      if m = 'A' then execute format('select count(*) from public.%I', x.t) into v_exp;
      elsif m = 'S' then execute format('select count(*) from public.%I where %s in (select player from sc where k = %L)', x.t, x.pcol, w.k) into v_exp;
      else v_exp := 0; end if;
      v_seen := pg_temp.try_as('authenticated', w.u, format('select count(*) from public.%I', x.t));
      v_out := pg_temp.try_as('authenticated', w.u, format('select count(*) from public.%I where %s is null or %s not in (select player from sc where k = %L)', x.t, x.pcol, x.pcol, w.k));
      perform pg_temp.ok(format('1: %s (%s) reads %s of %s: %s', w.k, w.role, case m when 'A' then 'all' when 'S' then 'his teams'' rows' else 'none' end, x.t, v_seen),
        v_seen = v_exp::text and (m = 'N' or v_exp > 0) and (m <> 'S' or v_out = '0'));
    end loop;
  end loop;
end $$;

-- review findings: through the table, each sees the kinds of the areas he has, of his teams; the board, a scout, a coach,
-- a team manager, the medical staff and a viewer have no review list at all
do $$
declare w record; v_exp int; v_seen text;
begin
  for w in select * from who order by ord loop
    select count(*) into v_exp from public.review_items i
     where public.user_level(w.u, 'review') >= 1 and public.user_level(w.u, public.review_area(i.kind)) >= 1
       and (i.player_id in (select player from sc where k = w.k) or public.role_scope(w.role::public.app_role) = 'all');
    v_seen := pg_temp.try_as('authenticated', w.u, 'select count(*) from public.review_items');
    perform pg_temp.ok(format('1: %s (%s) reads %s review findings (his areas, his teams)', w.k, w.role, v_seen), v_seen = v_exp::text
      and case when w.k in ('board', 'coachs', 'coachy', 'scout', 'tm', 'med', 'meds', 'obs') then v_exp = 0 else v_exp > 0 end);
  end loop;
  perform pg_temp.ok('1: the sporting director reads contract findings and no payment finding',
    pg_temp.try_as('authenticated', pg_temp.u('sport'), $q$select count(*) filter (where public.review_area(kind) = 'payments') || ':' || count(*) filter (where public.review_area(kind) = 'contracts') from public.review_items$q$) ~ '^0:[1-9]');
  perform pg_temp.ok('1: the youth department manager reads his teams'' payment and contract findings, none of the senior team',
    pg_temp.try_as('authenticated', pg_temp.u('mgr'), format($q$select count(*) filter (where public.review_area(kind) = 'payments') > 0 and count(*) filter (where public.review_area(kind) = 'contracts') > 0
       and count(*) filter (where player_id = %L) = 0 from public.review_items$q$, pg_temp.id('s'))) = 'true');
end $$;

-- notifications: each reads only his own
do $$
declare w record;
begin
  for w in select * from who order by ord loop
    perform pg_temp.ok(format('1: %s reads only his own notifications', w.k),
      pg_temp.try_as('authenticated', w.u, 'select count(*) from public.notifications') = (select count(*) from public.notifications where user_id = w.u)::text);
  end loop;
end $$;

-- ───────── 2. Through the RPCs of the screens, as each user ─────────
create temp table rexp (f text, q text, pcol text, e text[]);
insert into rexp values
  ('squad_list',     'public.squad_list(%L)',                 'player_id', '{A,A,A,A,S,S,S,A,A,S,A,S,A}'),
  ('contracts_list', 'public.contracts_list(%L)',             'player_id', '{A,A,A,A,S,N,N,N,A,N,N,N,N}'),
  ('payments_table', 'public.payments_table(%L)',             'player_id', '{A,A,A,A,S,N,N,N,N,N,N,N,N}'),
  ('clauses_list',   'public.clauses_list(null) x, (select %L::uuid) y', 'player_id', '{A,A,A,A,S,N,N,N,A,N,N,N,N}'),
  ('deadlines_list', 'public.deadlines_list() x, (select %L::uuid) y',   'player_id', '{A,A,A,A,S,N,N,A,A,N,N,N,N}'),
  ('doc_queue',      'public.doc_queue() x, (select %L::uuid) y',        'player_id', '{A,A,A,N,N,N,N,N,N,N,N,N,N}'),
  ('review_list',    'public.review_list() x, (select %L::uuid) y',      'player_id', '{A,A,A,N,S,N,N,N,P,N,N,N,N}');
do $$
declare x record; w record; v_all int; v_exp int; v_seen text; v_out text; m text; v_from text;
begin
  for x in select * from rexp loop
    v_from := format(x.q, pg_temp.id('season'));
    perform pg_temp.as_user(pg_temp.u('owner'));
    execute format('select count(*) from %s', v_from) into v_all;
    for w in select * from who order by ord loop
      m := x.e[w.ord];
      perform pg_temp.as_user(pg_temp.u('owner'));
      if m = 'A' then v_exp := v_all;
      elsif m = 'S' then execute format('select count(*) from %s where %s in (select player from sc where k = %L)', v_from, x.pcol, w.k) into v_exp;
      elsif m = 'P' then execute format('select count(*) from %s where public.review_area(kind) <> %L', v_from, 'payments') into v_exp;
      else v_exp := 0; end if;
      v_seen := pg_temp.try_as('authenticated', w.u, format('select count(*) from %s', v_from));
      v_out := pg_temp.try_as('authenticated', w.u, format('select count(*) from %s where %s is null or %s not in (select player from sc where k = %L)', v_from, x.pcol, x.pcol, w.k));
      perform pg_temp.ok(format('2: rpc %s as %s (%s): %s rows (%s)', x.f, w.k, w.role, v_seen, m), v_seen = v_exp::text and (m = 'N' or v_exp > 0) and (m <> 'S' or v_out = '0'));
    end loop;
  end loop;
end $$;

-- the money totals of the screens: only with payments, and only of his teams
do $$
declare w record; v text; v_mine bigint;
begin
  for w in select * from who order by ord loop
    v := pg_temp.try_as('authenticated', w.u, format('select public.payments_summary(%L)->''totals''->>''players''', pg_temp.id('season')));
    if w.k in ('owner', 'admin', 'fin', 'board') then
      perform pg_temp.ok(format('2: payments_summary as %s: every player', w.k), v = '3');
    elsif w.k = 'mgr' then
      perform pg_temp.as_user(pg_temp.u('owner'));
      select sum(season_due_agorot) into v_mine from public.payments_table(pg_temp.id('season')) where player_id in (select player from sc where k = 'mgr');
      perform pg_temp.ok('2: payments_summary as the youth department manager: his two players, his totals', v = '2'
        and pg_temp.try_as('authenticated', w.u, format('select public.payments_summary(%L)->''totals''->>''season_due_agorot''', pg_temp.id('season'))) = v_mine::text);
    else
      perform pg_temp.ok(format('2: payments_summary as %s: refused', w.k), v = 'ERROR err.not_allowed');
    end if;
  end loop;
  perform pg_temp.ok('2: contracts_summary as the sporting director counts every contract; as a scout, none',
    pg_temp.try_as('authenticated', pg_temp.u('sport'), format('select public.contracts_summary(%L)->''totals''->>''contracts''', pg_temp.id('season'))) = '3'
    and pg_temp.try_as('authenticated', pg_temp.u('scout'), format('select public.contracts_summary(%L)->''totals''->>''contracts''', pg_temp.id('season'))) = '0');
end $$;

-- ───────── 3. Dates without sums: a scout (deadlines, no contracts) ─────────
do $$
declare v_scout uuid := pg_temp.u('scout'); j jsonb; v_keys text[]; r jsonb;
begin
  perform pg_temp.as_user(v_scout);
  select coalesce(jsonb_agg(to_jsonb(d)), '[]') into j from public.deadlines_list() d;
  perform pg_temp.ok('3: a scout gets every date of every team: 3 contract ends, 3 options, 1 loan', jsonb_array_length(j) = 7);
  perform pg_temp.ok('3: each row holds only kind, date, days left, state, player and team',
    not exists (select 1 from jsonb_array_elements(j) e where e->>'contract_id' is not null or e->>'file_id' is not null or e->>'file_name' is not null
                or e->>'clause_id' is not null or e->'data' <> '{}'::jsonb));
  perform pg_temp.ok('3: no money key, no clause text, no option holder, no loan club anywhere in what he gets',
    not exists (select 1 from pg_temp.keys(j) k where k ~ '(agorot|amount|monthly|pay|text|by|counter_club|direction|terms|binding)')
    and position('סודי' in j::text) = 0 and position('מועדון דוגמה' in j::text) = 0 and position('750' in j::text) = 0);
  perform pg_temp.as_user(pg_temp.u('owner'));
  select array_agg(d.on_date || d.kind || d.player_name || d.days_left || d.severity order by d.on_date, d.kind, d.player_name) into v_keys from public.deadlines_list() d;
  perform pg_temp.ok('3: the dates themselves are all there: the same dates, days and states the owner sees',
    (select array_agg((e->>'on_date') || (e->>'kind') || (e->>'player_name') || (e->>'days_left') || (e->>'severity') order by e->>'on_date', e->>'kind', e->>'player_name') from jsonb_array_elements(j) e) = v_keys);
  perform pg_temp.as_user(v_scout);
  perform pg_temp.ok('3: the contract, the clauses and the contract page stay closed to him',
    (select count(*) from public.contracts_list(pg_temp.id('season'))) = 0 and (select count(*) from public.clauses_list(null)) = 0
    and pg_temp.try_as('authenticated', v_scout, format('select count(*) from public.contracts where id = %L', pg_temp.id('cs'))) = '0');
  perform pg_temp.ok('3: the deadlines report is not his (no reports area)', pg_temp.try_as('authenticated', v_scout, $q$select public.report_run('deadlines')::text$q$) = 'ERROR err.not_allowed');
  -- opened to the reports and the assistant for one scout (an override): the same cut
  perform public.admin_set_access(v_scout, 'reports', 1) from (select pg_temp.as_user(pg_temp.u('owner'))) z;
  perform public.admin_set_access(v_scout, 'assistant', 1) from (select pg_temp.as_user(pg_temp.u('owner'))) z;
  r := pg_temp.try_as('authenticated', v_scout, $q$select public.report_run('deadlines')::text$q$)::jsonb;
  perform pg_temp.ok('3: his deadlines report says it is limited, and each row has only kind, date, days, state, player, team',
    (r->>'limited')::boolean and jsonb_array_length(r->'rows') = 7
    and not exists (select 1 from jsonb_array_elements(r->'rows') e, jsonb_object_keys(e) k where k not in ('kind', 'on_date', 'days_left', 'severity', 'player', 'team')));
  perform pg_temp.ok('3: the report has no clause text and no club', position('סודי' in (r->'rows')::text) = 0 and position('מועדון דוגמה' in r::text) = 0);
  perform pg_temp.ok('3: his other reports stay closed (contracts, pay, missing)', (select count(*) from unnest(array['contracts', 'pay_schedule', 'paid_vs_due', 'liabilities', 'missing']) q(s)
     where pg_temp.try_as('authenticated', v_scout, format('select public.report_run(%L)::text', s)) = 'ERROR err.not_allowed') = 5);
  r := pg_temp.try_as('authenticated', v_scout, $q$select public.assistant_sql('select * from deadlines')::text$q$)::jsonb;
  perform pg_temp.ok('3: the assistant''s dates for him: the rows, with empty data and no contract', (r->>'row_count')::int = 7
    and position('סודי' in r::text) = 0 and position('מועדון דוגמה' in r::text) = 0 and not (r->'not_available') ? 'deadlines');
  r := pg_temp.try_as('authenticated', v_scout, $q$select public.assistant_sql('select count(*) from contracts')::text$q$)::jsonb;
  perform pg_temp.ok('3: the assistant''s contracts are not his', (r->'not_available') ? 'contracts');
  -- given contracts (an override): everything, as before
  perform public.admin_set_access(v_scout, 'contracts', 1) from (select pg_temp.as_user(pg_temp.u('owner'))) z;
  perform pg_temp.ok('3: with contracts given to him, the dates come whole (the option text, the holder, the club)',
    pg_temp.try_as('authenticated', v_scout, $q$select count(*) filter (where data <> '{}') from public.deadlines_list()$q$) = '7'
    and pg_temp.try_as('authenticated', v_scout, $q$select (public.report_run('deadlines')->>'limited')$q$) = 'false');
  perform public.admin_set_access(v_scout, 'contracts', null) from (select pg_temp.as_user(pg_temp.u('owner'))) z;
  perform public.admin_set_access(v_scout, 'reports', null) from (select pg_temp.as_user(pg_temp.u('owner'))) z;
  perform public.admin_set_access(v_scout, 'assistant', null) from (select pg_temp.as_user(pg_temp.u('owner'))) z;
  perform pg_temp.ok('3: the overrides taken away, he is back to the cut dates', pg_temp.try_as('authenticated', v_scout, $q$select count(*) filter (where data <> '{}') from public.deadlines_list()$q$) = '0');
  -- deadlines closed by an override to someone who sees contracts: whoever sees contracts sees their dates
  perform public.admin_set_access(pg_temp.u('board'), 'deadlines', 0) from (select pg_temp.as_user(pg_temp.u('owner'))) z;
  perform pg_temp.ok('3: a board member whose deadlines area is closed still sees the dates of the contracts he sees',
    pg_temp.try_as('authenticated', pg_temp.u('board'), 'select count(*) from public.deadlines_list()') = '7');
  perform public.admin_set_access(pg_temp.u('board'), 'deadlines', null) from (select pg_temp.as_user(pg_temp.u('owner'))) z;
end $$;

-- ───────── 4. Notifications of dates and pay: only to those who may see them, of their teams ─────────
do $$
declare w record; t text; v_ok boolean; v_exp int; v_got int; m text;
begin
  for w in select * from who order by ord loop
    v_ok := true;
    foreach t in array array['contract.ending', 'option.deadline', 'loan.ending', 'payment.overdue'] loop
      -- the dates go with contracts; payment.overdue is a finding of the review list (review and payments)
      m := case when t = 'payment.overdue' then (case when w.k in ('owner', 'admin', 'fin') then 'A' when w.k = 'mgr' then 'S' else 'N' end)
                else (case when w.k in ('owner', 'admin', 'fin', 'board', 'sport') then 'A' when w.k = 'mgr' then 'S' else 'N' end) end;
      select count(*) into v_exp from public.notifications where user_id = pg_temp.u('owner') and type = t
         and (m = 'A' or (m = 'S' and player_id in (select player from sc where k = w.k)));
      if m = 'N' then v_exp := 0; end if;
      select count(*) into v_got from public.notifications where user_id = w.u and type = t;
      v_ok := v_ok and v_got = v_exp and (m = 'N' or v_exp > 0)
              and not exists (select 1 from public.notifications where user_id = w.u and type = t and m = 'S' and player_id not in (select player from sc where k = w.k));
    end loop;
    perform pg_temp.ok(format('4: notifications of dates and pay to %s (%s): %s', w.k, w.role,
      (select string_agg(type || ' ' || n, ', ' order by type) from (select type, count(*) n from public.notifications where user_id = w.u group by type) q)), v_ok);
  end loop;
  perform pg_temp.ok('4: no notification carries a sum or a clause text', not exists (select 1 from public.notifications n, pg_temp.keys(n.data) k where k ~ '(agorot|amount|text)')
    and not exists (select 1 from public.notifications where position('סודי' in data::text) > 0));
end $$;

-- ───────── 5. Reports: each opens only to whoever may see its area, scoped like the screens ─────────
create temp table repexp (k text, allowed text[]);
insert into repexp values
  ('owner', '{contracts,pay_schedule,paid_vs_due,liabilities,deadlines,missing,review}'), ('admin', '{contracts,pay_schedule,paid_vs_due,liabilities,deadlines,missing,review}'),
  ('fin', '{contracts,pay_schedule,paid_vs_due,liabilities,deadlines,missing,review}'), ('board', '{contracts,pay_schedule,paid_vs_due,liabilities,deadlines,missing}'),
  ('mgr', '{contracts,pay_schedule,paid_vs_due,liabilities,deadlines,missing,review}'), ('coachs', '{}'), ('coachy', '{}'), ('scout', '{}'),
  ('sport', '{contracts,deadlines,missing,review}'), ('tm', '{}'), ('med', '{}'), ('meds', '{}'), ('obs', '{}');
do $$
declare w record; v_got text[]; rep text; v text;
begin
  for w in select * from who join repexp using (k) order by ord loop
    v_got := '{}';
    foreach rep in array array['contracts', 'pay_schedule', 'paid_vs_due', 'liabilities', 'deadlines', 'missing', 'review'] loop
      v := pg_temp.try_as('authenticated', w.u, format('select left(public.report_run(%L)::text, 1)', rep));
      if v = '{' then v_got := v_got || rep; elsif v <> 'ERROR err.not_allowed' then v_got := v_got || ('?' || rep || ':' || v); end if;
    end loop;
    perform pg_temp.ok(format('5: reports of %s (%s): %s', w.k, w.role, array_to_string(v_got, ', ')), v_got = w.allowed);
  end loop;
end $$;
do $$
declare rep text; r text;
begin
  foreach rep in array array['contracts', 'pay_schedule', 'paid_vs_due', 'liabilities', 'deadlines', 'missing', 'review'] loop
    r := pg_temp.try_as('authenticated', pg_temp.u('mgr'), format('select public.report_run(%L)::text', rep));
    perform pg_temp.ok(format('5: report %s of the youth department manager: his players, never the senior team''s', rep),
      r like '{%' and position('סמך' in r) = 0 and position('"team": "בוגרים"' in r) = 0
      and (position('אלף' in r) > 0 or position('גימל' in r) > 0 or (rep = 'liabilities' and position('"team": "נוער"' in r) > 0) or rep = 'review'));
  end loop;
  r := pg_temp.try_as('authenticated', pg_temp.u('sport'), $q$select public.report_run('contracts')::text$q$);
  perform pg_temp.ok('5: the sporting director''s contracts report: every team', position('סמך' in r) > 0 and position('אלף' in r) > 0 and position('גימל' in r) > 0);
  r := pg_temp.try_as('authenticated', pg_temp.u('sport'), $q$select public.report_run('review')::text$q$);
  perform pg_temp.ok('5: the sporting director''s review report has no payment finding', position('payment_overdue' in r) = 0 and position('option_deadline' in r) > 0);
end $$;

-- ───────── 6. The assistant: the same rights ─────────
do $$
declare w record; v text; r jsonb;
begin
  for w in select * from who order by ord loop
    v := pg_temp.try_as('authenticated', w.u, $q$select public.assistant_sql('select count(*) from players')::jsonb->'rows'->0->>0$q$);
    if w.k in ('owner', 'admin', 'fin', 'mgr', 'sport') then
      perform pg_temp.ok(format('6: the assistant of %s answers (%s players)', w.k, v), v = (select count(*) from sc where k = w.k)::text);
    else
      perform pg_temp.ok(format('6: %s (%s) has no assistant', w.k, w.role), v = 'ERROR err.not_allowed');
    end if;
  end loop;
  r := pg_temp.try_as('authenticated', pg_temp.u('mgr'), $q$select public.assistant_sql('select count(*) as n, count(*) filter (where full_name like ''%סמך%'') as sen from contracts')::text$q$)::jsonb;
  perform pg_temp.ok('6: the department manager''s assistant: his teams'' contracts only', r->'rows'->0 = '[2, 0]'::jsonb);
  r := pg_temp.try_as('authenticated', pg_temp.u('mgr'), $q$select public.assistant_sql('select count(*) as n, count(*) filter (where full_name like ''%סמך%'') as sen from pay_status where current_season')::text$q$)::jsonb;
  perform pg_temp.ok('6: the department manager''s assistant: his teams'' pay only', r->'rows'->0 = '[2, 0]'::jsonb);
  r := pg_temp.try_as('authenticated', pg_temp.u('mgr'), $q$select public.assistant_sql('select count(*) as n, count(*) filter (where player_name like ''%סמך%'') as sen from deadlines')::text$q$)::jsonb;
  perform pg_temp.ok('6: the department manager''s assistant: his teams'' dates only', (r->'rows'->0->>1)::int = 0 and (r->'rows'->0->>0)::int > 0);
  r := pg_temp.try_as('authenticated', pg_temp.u('mgr'), $q$select public.assistant_sql('select count(*) from documents')::text$q$)::jsonb;
  perform pg_temp.ok('6: the department manager''s assistant: no documents', (r->'not_available') ? 'documents');
  r := pg_temp.try_as('authenticated', pg_temp.u('sport'), $q$select public.assistant_sql('select count(*) from contracts')::text$q$)::jsonb;
  perform pg_temp.ok('6: the sporting director''s assistant sees the contracts', r->'rows'->0->>0 = '3' and not (r->'not_available') ? 'contracts');
  r := pg_temp.try_as('authenticated', pg_temp.u('sport'), $q$select public.assistant_sql('select count(*) from pay_status')::text$q$)::jsonb;
  perform pg_temp.ok('6: the sporting director''s assistant: no payments (said so)', (r->'not_available') ? 'pay_status' and r->'rows'->0->>0 = '0');
  r := pg_temp.try_as('authenticated', pg_temp.u('sport'), $q$select public.assistant_sql('select count(*) from pay_months')::text$q$)::jsonb;
  perform pg_temp.ok('6: the sporting director''s assistant: no pay months either', (r->'not_available') ? 'pay_months');
  perform pg_temp.ok('6: the schema the assistant is told about follows the person: sporting director contracts yes, pay no',
    pg_temp.try_as('authenticated', pg_temp.u('sport'), $q$select string_agg(d->>'name', ',' order by d->>'name') from jsonb_array_elements(public.assistant_schema()->'datasets') d where (d->>'available')::boolean$q$)
      ~ 'contracts' and pg_temp.try_as('authenticated', pg_temp.u('sport'), $q$select count(*) from jsonb_array_elements(public.assistant_schema()->'datasets') d where (d->>'available')::boolean and d->>'name' like 'pay%'$q$) = '0');
end $$;

-- ───────── 7. Writes, as each user ─────────
do $$
declare w record; v_sen text; v_kid text; v_sq text; v_pay text; v_con text; v_priv text; v_rows text;
  edit_players text[] := array['owner', 'admin', 'mgr', 'sport', 'tm'];    -- players 2 (the scoped ones in their teams)
begin
  for w in select * from who order by ord loop
    -- a no-op update of a player of each team: who may edit players changes his own teams' (or every team's) rows
    v_sen := pg_temp.try_as('authenticated', w.u, format('with x as (update public.players set position = position where id = %L returning 1) select count(*) from x', pg_temp.id('s')));
    v_kid := pg_temp.try_as('authenticated', w.u, format('with x as (update public.players set position = position where id = %L returning 1) select count(*) from x', pg_temp.id('c')));
    perform pg_temp.ok(format('7: %s (%s) edits players: senior %s, נערים %s', w.k, w.role, v_sen, v_kid),
      v_sen = case when w.k in ('owner', 'admin', 'sport') then '1' else '0' end
      and v_kid = case when w.k in ('owner', 'admin', 'sport', 'mgr', 'tm') then '1' else '0' end);
    v_sq := pg_temp.try_as('authenticated', w.u, format('with x as (update public.team_players set notes = notes where player_id = %L returning 1) select count(*) from x', pg_temp.id('c')));
    perform pg_temp.ok(format('7: %s edits the squad row of a נערים player: %s', w.k, v_sq),
      v_sq = case when w.k in ('owner', 'admin', 'sport', 'mgr', 'tm') then '1' else '0' end or (v_sq = 'DENIED' and not (w.k = any (edit_players))));
    v_pay := pg_temp.try_as('authenticated', w.u, format('select public.payment_delete(public.payment_add(%L, %L, 100, null, null))', pg_temp.id('c'), '2026-12-01'));
    perform pg_temp.ok(format('7: %s records a payment: %s', w.k, v_pay), v_pay = case when w.k in ('owner', 'admin', 'fin') then '' else 'ERROR err.not_allowed' end);
    v_con := pg_temp.try_as('authenticated', w.u, format('select public.clause_set_status((select id from public.contract_clauses where player_id = %L and kind = %L), %L, null)->>%L', pg_temp.id('c'), 'option', 'open', 'status'));
    perform pg_temp.ok(format('7: %s sets a clause''s status: %s', w.k, v_con), v_con = case when w.k in ('owner', 'admin') then 'open' else 'ERROR err.not_allowed' end);
    v_priv := pg_temp.try_as('authenticated', w.u, format('with x as (update public.player_private set address = address where player_id = %L returning 1) select count(*) from x', pg_temp.id('c')));
    perform pg_temp.ok(format('7: %s changes private details: %s', w.k, v_priv), v_priv = case when w.k in ('owner', 'admin') then '1' else '0' end or v_priv = 'DENIED');
  end loop;
  perform pg_temp.ok('7: nobody but the RPCs writes contracts or payments directly (the board neither)',
    pg_temp.try_as('authenticated', pg_temp.u('board'), format('update public.payments set note = note where player_id = %L', pg_temp.id('s'))) = 'DENIED'
    and pg_temp.try_as('authenticated', pg_temp.u('sport'), format('update public.contracts set terms_text = terms_text where id = %L', pg_temp.id('cs'))) = 'DENIED');
  perform pg_temp.ok('7: a team manager cannot add a squad row to another team',
    pg_temp.try_as('authenticated', pg_temp.u('tm'), format('insert into public.team_players (team_id, season_id, player_id) values (%L, %L, %L)', pg_temp.id('sen'), pg_temp.id('season'), pg_temp.id('c'))) = 'DENIED');
  perform pg_temp.ok('7: a team manager cannot add a guardian (private is view only for him)',
    pg_temp.try_as('authenticated', pg_temp.u('tm'), format('insert into public.player_guardians (player_id, project_id, full_name) values (%L, %L, %L)', pg_temp.id('c'), pg_temp.id('proj'), 'x')) = 'DENIED');
  perform pg_temp.ok('7: the sporting director cannot change a contract (view only)',
    pg_temp.try_as('authenticated', pg_temp.u('sport'), format('select public.contract_update(%L, %L)', pg_temp.id('cs'), '{"pay_months":"10"}')) = 'ERROR err.not_allowed');
  perform pg_temp.ok('7: nor can the board', pg_temp.try_as('authenticated', pg_temp.u('board'), format('select public.contract_update(%L, %L)', pg_temp.id('cs'), '{"pay_months":"10"}')) = 'ERROR err.not_allowed');
  perform pg_temp.ok('7: a team manager does not make contract drafts (no contracts)',
    pg_temp.try_as('authenticated', pg_temp.u('tm'), format('select public.contract_draft_save(null, %L, %L, null, %L, %L)', 'senior', pg_temp.id('c'), 'x', '{}')) = 'ERROR err.not_allowed');
  perform pg_temp.ok('7: nobody but an admin deletes a player (a sporting director neither)',
    pg_temp.try_as('authenticated', pg_temp.u('sport'), format('with x as (delete from public.players where id = %L returning 1) select count(*) from x', pg_temp.id('c'))) = '0');
end $$;

-- ───────── 8. The matrix (role_matrix, from role_level itself) ─────────
do $$
declare m jsonb; r jsonb;
begin
  perform pg_temp.as_user(pg_temp.u('admin'));
  m := public.role_matrix();
  perform pg_temp.ok('8: role_matrix lists the 11 types in the screen''s order', (select array_agg(x->>'role' order by o) from jsonb_array_elements(m->'roles') with ordinality q(x, o))
    = array['owner','admin','finance','board','dept_manager','coach','scout','sporting','team_manager','medical','observer']);
  perform pg_temp.ok('8: its levels are role_level''s, area by area', not exists (select 1 from jsonb_array_elements(m->'roles') x, unnest(public.areas()) a
    where (x->'levels'->>a)::int <> public.role_level((x->>'role')::public.app_role, a)));
  perform pg_temp.ok('8: it holds every area, with deadlines', (select count(*) from jsonb_array_elements_text(m->'areas')) = cardinality(public.areas()) and m->'areas' ? 'deadlines');
  perform pg_temp.ok('8: the scope of each type', (select jsonb_object_agg(x->>'role', x->>'scope') from jsonb_array_elements(m->'roles') x) = '{"owner":"all","admin":"all","finance":"all","board":"all",
    "dept_manager":"scoped","coach":"scoped","scout":"all","sporting":"all","team_manager":"teams","medical":"optional","observer":"optional"}'::jsonb);
  r := (select x->'levels' from jsonb_array_elements(m->'roles') x where x->>'role' = 'board');
  perform pg_temp.ok('8: board: view only — players, squads, contracts, deadlines, payments, finance, transfers, reports, dashboards; nothing else',
    (select jsonb_object_agg(k, v) from jsonb_each_text(r) e(k, v) where v <> '0') = '{"players":"1","squads":"1","contracts":"1","deadlines":"1","payments":"1","finance":"1","transfers":"1","reports":"1","dashboards":"1"}'::jsonb);
  r := (select x->'levels' from jsonb_array_elements(m->'roles') x where x->>'role' = 'dept_manager');
  perform pg_temp.ok('8: department manager: players, squads edit; contracts, deadlines, payments, transfers, review, assistant, reports view',
    (select jsonb_object_agg(k, v) from jsonb_each_text(r) e(k, v) where v <> '0') = '{"players":"2","squads":"2","contracts":"1","deadlines":"1","payments":"1","transfers":"1","review":"1","assistant":"1","reports":"1"}'::jsonb);
  r := (select x->'levels' from jsonb_array_elements(m->'roles') x where x->>'role' = 'coach');
  perform pg_temp.ok('8: coaching staff: players, squads, training, matches, attendance, evaluations, physical view',
    (select jsonb_object_agg(k, v) from jsonb_each_text(r) e(k, v) where v <> '0') = '{"players":"1","squads":"1","training":"1","matches":"1","attendance":"1","evaluations":"1","physical":"1"}'::jsonb);
  r := (select x->'levels' from jsonb_array_elements(m->'roles') x where x->>'role' = 'scout');
  perform pg_temp.ok('8: scouting: players, squads, transfers, deadlines view; scouting, evaluations, matches edit',
    (select jsonb_object_agg(k, v) from jsonb_each_text(r) e(k, v) where v <> '0') = '{"players":"1","squads":"1","transfers":"1","deadlines":"1","scouting":"2","evaluations":"2","matches":"2"}'::jsonb);
  r := (select x->'levels' from jsonb_array_elements(m->'roles') x where x->>'role' = 'sporting');
  perform pg_temp.ok('8: sporting director: players, squads, transfers, scouting, evaluations, matches, training edit; contracts, deadlines, review, reports, assistant view',
    (select jsonb_object_agg(k, v) from jsonb_each_text(r) e(k, v) where v <> '0') = '{"players":"2","squads":"2","transfers":"2","scouting":"2","evaluations":"2","matches":"2","training":"2","contracts":"1","deadlines":"1","review":"1","reports":"1","assistant":"1"}'::jsonb);
  r := (select x->'levels' from jsonb_array_elements(m->'roles') x where x->>'role' = 'team_manager');
  perform pg_temp.ok('8: team manager: players, squads, registration, attendance, equipment edit; private view; no contracts, payments, documents',
    (select jsonb_object_agg(k, v) from jsonb_each_text(r) e(k, v) where v <> '0') = '{"players":"2","squads":"2","registration":"2","attendance":"2","equipment":"2","private":"1"}'::jsonb);
  r := (select x->'levels' from jsonb_array_elements(m->'roles') x where x->>'role' = 'medical');
  perform pg_temp.ok('8: medical staff: medical edit; players, squads view', (select jsonb_object_agg(k, v) from jsonb_each_text(r) e(k, v) where v <> '0') = '{"medical":"2","players":"1","squads":"1"}'::jsonb);
  perform pg_temp.ok('8: owner and admin (מנכ"ל): everything 2, users and settings included', not exists (select 1 from jsonb_array_elements(m->'roles') x, jsonb_each_text(x->'levels') e(k, v)
    where x->>'role' in ('owner', 'admin') and v <> '2'));
  -- the types that existed keep their levels (the department manager and the coach only gain what the matrix adds)
  perform pg_temp.ok('8: owner, admin, finance and viewer: the same level as before in every area they had (finance gains the dates of the contracts he saw)',
    not exists (select 1 from unnest(array['owner', 'admin', 'finance', 'observer']) rr(r), unnest(public.areas()) a
                where a <> 'deadlines' and public.role_level(rr.r::public.app_role, a) <> pg_temp.old_level(rr.r, a))
    and public.role_level('finance', 'deadlines') = 1);
  perform pg_temp.ok('8: department manager and coach: nothing they had is taken away',
    not exists (select 1 from unnest(array['dept_manager', 'coach']) rr(r), unnest(public.areas()) a where public.role_level(rr.r::public.app_role, a) < pg_temp.old_level(rr.r, a)));
  perform pg_temp.ok('8: my_access of each user is user_level of every area (what the screens read)',
    not exists (select 1 from who w, unnest(public.areas()) a where pg_temp.try_as('authenticated', w.u, format('select public.my_access()->>%L', a)) <> public.user_level(w.u, a)::text));
  perform pg_temp.ok('8: role_matrix is for owner and admin only', pg_temp.try_as('authenticated', pg_temp.u('board'), 'select public.role_matrix()::text') = 'ERROR err.admin_only'
    and pg_temp.try_as('authenticated', pg_temp.u('fin'), 'select public.role_matrix()::text') = 'ERROR err.admin_only'
    and pg_temp.try_as('authenticated', pg_temp.u('owner'), 'select jsonb_array_length(public.role_matrix()->''roles'')') = '11');
  perform pg_temp.ok('8: is_admin() is still owner and admin only', (select array_agg(w.k order by w.ord) from who w where pg_temp.try_as('authenticated', w.u, 'select public.is_admin()') = 'true') = array['owner', 'admin']);
  perform pg_temp.ok('8: the types that see every team do, whatever was sent as their scope',
    (select array_agg(w.k order by w.ord) from who w where pg_temp.try_as('authenticated', w.u, 'select public.all_teams_mine()') = 'true')
    = array['owner', 'admin', 'fin', 'board', 'scout', 'sport', 'med', 'obs']);
end $$;

-- ───────── 9. Managing users ─────────
do $$
declare v_owner uuid := pg_temp.u('owner'); v_admin uuid := pg_temp.u('admin'); v_err text; v_id uuid; v_owner2 uuid; p public.profiles; v_other_team uuid;
begin
  -- the scope a type is saved with
  select * into p from public.profiles where id = pg_temp.u('mgr');
  perform pg_temp.ok('9: the youth department manager is kept with his department', p.department_ids = array[pg_temp.id('d_yup')] and p.team_ids = '{}');
  select * into p from public.profiles where id = pg_temp.u('tm');
  perform pg_temp.ok('9: the team manager is kept with his team', p.team_ids = array[pg_temp.id('kids')] and p.department_ids = '{}');
  perform pg_temp.as_user(v_admin);
  v_id := (public.admin_create_user('board2', 'Board Two', 'board', null, array[pg_temp.id('d_sen')], array[pg_temp.id('sen')])->>'id')::uuid;
  select * into p from public.profiles where id = v_id;
  perform pg_temp.ok('9: a type that sees every team keeps no scope, even when one is sent', p.department_ids = '{}' and p.team_ids = '{}' and p.role = 'board');
  begin perform public.admin_create_user('mgr2', 'Manager Two', 'dept_manager'); v_err := null; exception when others then v_err := sqlerrm; end;
  perform pg_temp.ok('9: a department manager without a department is refused', v_err = 'err.scope_required');
  begin perform public.admin_create_user('coach9', 'Coach Nine', 'coach', null, '{}', '{}'); v_err := null; exception when others then v_err := sqlerrm; end;
  perform pg_temp.ok('9: coaching staff without a team or a department is refused', v_err = 'err.scope_required');
  begin perform public.admin_create_user('tm2', 'Team Manager Two', 'team_manager'); v_err := null; exception when others then v_err := sqlerrm; end;
  perform pg_temp.ok('9: a team manager without a team is refused', v_err = 'err.scope_required');
  begin perform public.admin_create_user('tm3', 'Team Manager Three', 'team_manager', null, array[pg_temp.id('d_yup')]); v_err := null; exception when others then v_err := sqlerrm; end;
  perform pg_temp.ok('9: a team manager is given teams, not a department', v_err = 'err.scope_teams_only');
  begin perform public.admin_create_user('coach8', 'Coach Eight', 'coach', null, '{}', array[gen_random_uuid()]); v_err := null; exception when others then v_err := sqlerrm; end;
  perform pg_temp.ok('9: a scope that is not one of the club''s teams is refused', v_err = 'err.scope_invalid');
  begin perform public.admin_update_user(pg_temp.u('coachs'), 'Senior Coach', 'coach', 'active', null, '{}', '{}'); v_err := null; exception when others then v_err := sqlerrm; end;
  perform pg_temp.ok('9: nor can a scoped user''s scope be emptied', v_err = 'err.scope_required'
    and (select team_ids from public.profiles where id = pg_temp.u('coachs')) = array[pg_temp.id('sen')]);
  perform public.admin_update_user(pg_temp.u('coachy'), 'Youth Coach', 'coach', 'active', null, '{}', array[pg_temp.id('youth')]);
  perform pg_temp.ok('9: a coach moved from a department to one team sees that team only',
    pg_temp.try_as('authenticated', pg_temp.u('coachy'), 'select count(*) from public.players') = '1'
    and (select department_ids from public.profiles where id = pg_temp.u('coachy')) = '{}');
  perform pg_temp.as_user(v_admin);
  v_id := (public.admin_create_user('med2', 'Medical Two', 'medical')->>'id')::uuid;
  perform pg_temp.ok('9: the medical staff may be saved without a scope (all teams)', (select team_ids = '{}' and department_ids = '{}' from public.profiles where id = v_id));
  -- who manages whom
  begin perform public.admin_create_user('own2', 'Owner Two', 'owner'); v_err := null; exception when others then v_err := sqlerrm; end;
  perform pg_temp.ok('9: an admin cannot create an owner', v_err = 'err.owner_only');
  begin perform public.admin_update_user(v_owner, 'Owner One', 'owner', 'locked'); v_err := null; exception when others then v_err := sqlerrm; end;
  perform pg_temp.ok('9: an admin cannot change an owner', v_err = 'err.owner_only');
  begin perform public.admin_update_user(pg_temp.u('board'), 'Board One', 'owner', 'active'); v_err := null; exception when others then v_err := sqlerrm; end;
  perform pg_temp.ok('9: nor make someone an owner', v_err = 'err.owner_only' and (select role from public.profiles where id = pg_temp.u('board')) = 'board');
  begin perform public.admin_set_access(v_owner, 'contracts', 0); v_err := null; exception when others then v_err := sqlerrm; end;
  perform pg_temp.ok('9: nor set an owner''s access', v_err = 'err.owner_only' and not exists (select 1 from public.user_access where user_id = v_owner));
  begin perform public.admin_update_user(v_admin, 'Admin One', 'finance', 'active'); v_err := null; exception when others then v_err := sqlerrm; end;
  perform pg_temp.ok('9: an admin cannot change his own type', v_err = 'err.own_role' and (select role from public.profiles where id = v_admin) = 'admin');
  begin perform public.admin_update_user(v_admin, 'Admin One', 'admin', 'locked'); v_err := null; exception when others then v_err := sqlerrm; end;
  perform pg_temp.ok('9: nor lock himself out', v_err = 'err.own_status');
  begin perform public.admin_set_access(v_admin, 'users', 0); v_err := null; exception when others then v_err := sqlerrm; end;
  perform pg_temp.ok('9: nor set his own access', v_err = 'err.own_role');
  perform public.admin_update_user(v_admin, 'Admin First', 'admin', 'active', '0500000009');
  perform pg_temp.ok('9: but he changes his own name and phone', (select full_name from public.profiles where id = v_admin) = 'Admin First');
  perform public.admin_update_user(pg_temp.u('scout'), 'Scout One', 'sporting', 'active');
  perform pg_temp.ok('9: an admin changes another user''s type (scout to sporting director) and it takes effect',
    pg_temp.try_as('authenticated', pg_temp.u('scout'), 'select count(*) from public.contracts') = '3');
  perform pg_temp.as_user(v_admin);
  perform public.admin_update_user(pg_temp.u('scout'), 'Scout One', 'scout', 'active');
  perform pg_temp.ok('9: and back', pg_temp.try_as('authenticated', pg_temp.u('scout'), 'select count(*) from public.contracts') = '0');
  -- the owner
  perform pg_temp.as_user(v_owner);
  begin perform public.admin_update_user(v_owner, 'Owner One', 'admin', 'active'); v_err := null; exception when others then v_err := sqlerrm; end;
  perform pg_temp.ok('9: an owner cannot change his own type', v_err = 'err.own_role' and (select role from public.profiles where id = v_owner) = 'owner');
  begin perform public.admin_update_user(v_owner, 'Owner One', 'owner', 'locked'); v_err := null; exception when others then v_err := sqlerrm; end;
  perform pg_temp.ok('9: nor lock himself (the last owner stays)', v_err in ('err.own_status', 'err.last_owner')
    and (select count(*) from public.profiles where role = 'owner' and status = 'active') = 1);
  v_owner2 := (public.admin_create_user('own2', 'Owner Two', 'owner')->>'id')::uuid;
  perform pg_temp.ok('9: an owner creates another owner', (select role from public.profiles where id = v_owner2) = 'owner');
  perform public.admin_update_user(v_owner2, 'Owner Two', 'admin', 'active');
  perform pg_temp.ok('9: and changes him (owner to מנכ"ל)', (select role from public.profiles where id = v_owner2) = 'admin');
  perform public.admin_set_access(pg_temp.u('board'), 'contracts', 0);
  perform pg_temp.ok('9: an override on top of the type works (a board member without contracts)',
    pg_temp.try_as('authenticated', pg_temp.u('board'), 'select count(*) from public.contracts') = '0'
    and pg_temp.try_as('authenticated', pg_temp.u('board'), 'select count(*) from public.payments') = '3');
  perform pg_temp.as_user(v_owner);
  perform public.admin_set_access(pg_temp.u('board'), 'contracts', null);
  perform pg_temp.ok('9: and taken away, the type''s level is back', pg_temp.try_as('authenticated', pg_temp.u('board'), 'select count(*) from public.contracts') = '3');
  -- nobody else manages users
  perform pg_temp.ok('9: no other type creates users', (select count(*) from who w where w.k not in ('owner', 'admin')
    and pg_temp.try_as('authenticated', w.u, format('select public.admin_create_user(%L, %L, %L)::text', 'x' || w.k, 'X', 'observer')) = 'ERROR err.admin_only') = 11);
  perform pg_temp.ok('9: nor changes one', (select count(*) from who w where w.k not in ('owner', 'admin')
    and pg_temp.try_as('authenticated', w.u, format('select public.admin_update_user(%L, %L, %L, %L)', w.u, 'X', 'admin', 'active')) = 'ERROR err.admin_only') = 11);
  perform pg_temp.ok('9: nor reads other users'' profiles', (select count(*) from who w where w.k not in ('owner', 'admin')
    and pg_temp.try_as('authenticated', w.u, 'select count(*) from public.profiles') = '1') = 11);
end $$;

-- ───────── 10. Signed out: nothing ─────────
do $$
begin
  perform pg_temp.ok('10: anon: no players, contracts, payments, private details', pg_temp.try_as('anon', null, 'select count(*) from public.players') = 'DENIED'
    and pg_temp.try_as('anon', null, 'select count(*) from public.contracts') = 'DENIED' and pg_temp.try_as('anon', null, 'select count(*) from public.payments') = 'DENIED'
    and pg_temp.try_as('anon', null, 'select count(*) from public.player_private') = 'DENIED');
  perform pg_temp.ok('10: anon: not the new functions', pg_temp.try_as('anon', null, 'select public.role_matrix()::text') = 'DENIED'
    and pg_temp.try_as('anon', null, 'select count(*) from public.deadlines_list()') = 'DENIED'
    and not has_function_privilege('anon', 'public.user_level(uuid,text)', 'execute') and not has_function_privilege('anon', 'public.role_scope(public.app_role)', 'execute'));
  perform pg_temp.ok('10: the scope check is not callable from outside', not has_function_privilege('authenticated', 'public.user_scope(public.app_role,uuid[],uuid[])', 'execute'));
  perform pg_temp.ok('10: someone signed in without an active profile sees nothing', (select count(*) from who) = 13
    and pg_temp.try_as('authenticated', gen_random_uuid(), 'select count(*) from public.players') = '0'
    and pg_temp.try_as('authenticated', gen_random_uuid(), 'select public.my_access()::text') = '{}');
end $$;
rollback;
