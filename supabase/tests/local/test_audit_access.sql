-- Audit fixes, access control (findings 1, 2, 3, 4, 5 / brief section A). Invented names and numbers only. Rolls back.
--  1. A department manager cannot delete players or write outside his teams; nobody signed in holds TRUNCATE,
--     REFERENCES or TRIGGER on any table (also on a table created later); the app's own writes still work as each role.
--  2. A department manager who was given contracts, payments, documents, files and private, scoped to one team, sees
--     ONLY that team's rows, through the tables AND through every RPC (and the assistant's datasets); the owner sees
--     everything, the same counts and totals as the tables hold.
--  3. access_read is the admin's own project.  4. audit() is not callable from outside.  5. sheet_rows: admins only;
--     contract drafts need the private area.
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
create or replace function net.http_post(url text, body jsonb default '{}', params jsonb default '{}', headers jsonb default '{}', timeout_milliseconds int default 1000)
returns bigint language sql as $$ select 1::bigint $$;
create temp table ids (k text primary key, v uuid);
create or replace function pg_temp.id(p text) returns uuid language sql as $$ select v from ids where k = p $$;
-- the players of one team (any season), as the superuser sees them
create or replace function pg_temp.team_players(p_team text) returns setof uuid language sql as $$
  select distinct tp.player_id from public.team_players tp join public.teams t on t.id = tp.team_id where t.name = p_team $$;

do $$
declare v_proj uuid; v_season uuid; v_owner uuid; v_admin uuid; v_fin uuid; v_mgr uuid; v_coach uuid; t_youth uuid; t_kids uuid;
  a uuid; b uuid; c uuid; d uuid; fa uuid; fc uuid; v_ca uuid; v_cc uuid; v_n int; v_s text; v_err text; r jsonb; v_kids uuid[]; v_id uuid;
  reports text[] := array['contracts', 'pay_schedule', 'paid_vs_due', 'liabilities', 'deadlines', 'missing', 'review'];
  rep text; o jsonb; m jsonb;
begin
  select id into v_proj from public.projects where slug = 'hadera';
  select id into v_season from public.seasons where project_id = v_proj and is_current;
  select id into t_youth from public.teams where project_id = v_proj and name = 'נוער';
  select id into t_kids from public.teams where project_id = v_proj and name = 'נערים א על';
  perform public.setup_owner('owner1', 'Owner One');
  select id into v_owner from public.profiles where username = 'owner1';
  perform pg_temp.as_user(v_owner);
  v_admin := (public.admin_create_user('admin1', 'Admin One', 'admin')->>'id')::uuid;
  v_fin := (public.admin_create_user('fin1', 'Finance One', 'finance')->>'id')::uuid;
  v_mgr := (public.admin_create_user('mgr1', 'Manager One', 'dept_manager', null, '{}', array[t_kids])->>'id')::uuid;
  v_coach := (public.admin_create_user('coach1', 'Coach One', 'coach', null, '{}', array[t_kids])->>'id')::uuid;
  -- the manager is given what a later stage gives a department manager: contracts and payments (and more), of his teams
  perform public.admin_set_access(v_mgr, 'contracts', 1); perform public.admin_set_access(v_mgr, 'payments', 1);
  perform public.admin_set_access(v_mgr, 'documents', 1); perform public.admin_set_access(v_mgr, 'files', 1);
  perform public.admin_set_access(v_mgr, 'private', 1); perform public.admin_set_access(v_mgr, 'review', 1);

  -- two teams: נוער (אלף, בית) and נערים א על (גימל, דלת)
  perform public.import_sheet_rows('lists.xls', '[
    {"sheet":"נוער","kind":"roster","key":"1","roster":{"full_name":"אלף בדיקה","team":"נוער","id_number":"000000018"},"data":{"monthly":"1500","pay_months":"10","season_cost":"15000","signed":"כן","end":"31.5.2027"}},
    {"sheet":"נוער","kind":"roster","key":"2","roster":{"full_name":"בית בדיקה","team":"נוער"},"data":{"monthly":"1000","pay_months":"9.5","signed":"כן","end":"31.1.2027"}},
    {"sheet":"נערים","kind":"roster","key":"3","roster":{"full_name":"גימל בדיקה","team":"נערים א על","id_number":"000000026"},"data":{"monthly":"800","pay_months":"8","signed":"כן","end":"31.3.2027"}},
    {"sheet":"נערים","kind":"roster","key":"4","roster":{"full_name":"דלת בדיקה","team":"נערים א על"},"data":{"monthly":"600","pay_months":"10"}}]');
  perform public.import_sheet_rows('pay.xls', '[
    {"sheet":"שחקנים","kind":"player_pay","key":"1","roster":{"full_name":"אלף בדיקה","team":"נוער"},"data":{"paid":{"2026-08":1500,"2026-09":1500}}},
    {"sheet":"שחקנים","kind":"player_pay","key":"3","roster":{"full_name":"גימל בדיקה","team":"נערים א על"},"data":{"paid":{"2026-08":800,"2026-09":800,"2026-10":800}}},
    {"sheet":"שחקנים","kind":"player_pay","key":"4","roster":{"full_name":"דלת בדיקה","team":"נערים א על"},"data":{"paid":{"2026-08":"700"}}}]');
  perform public.files_register('[{"path":"חוזי נוער/אלף בדיקה/חוזה אלף.pdf","size":200,"modified":"2026-12-01T10:00:00.000Z"},
                                  {"path":"חוזי נערים/גימל בדיקה/חוזה גימל.pdf","size":200,"modified":"2026-12-01T10:00:00.000Z"},
                                  {"path":"חוזים כלליים/מסמך ללא שחקן.pdf","size":200,"modified":"2026-12-01T10:00:00.000Z"}]');
  perform public.files_link_players();
  perform public.contracts_build(); perform public.payments_build();
  select id into a from public.players where name_key = public.name_key('אלף בדיקה');
  select id into b from public.players where name_key = public.name_key('בית בדיקה');
  select id into c from public.players where name_key = public.name_key('גימל בדיקה');
  select id into d from public.players where name_key = public.name_key('דלת בדיקה');
  select id into fa from public.files where name = 'חוזה אלף.pdf';
  select id into fc from public.files where name = 'חוזה גימל.pdf';
  select id into v_ca from public.contracts where player_id = a and season_id = v_season;
  select id into v_cc from public.contracts where player_id = c and season_id = v_season;
  v_kids := array[c, d];
  perform public.payment_add(a, '2026-10-01', 100000, '2026-11-05', 'העברה');
  perform public.payment_add(c, '2026-11-01', 80000, '2026-11-05', 'העברה');
  perform public.contract_update(v_ca, '{"monthly_agorot":"160000"}');
  perform public.contract_update(v_cc, '{"monthly_agorot":"85000"}');
  insert into public.player_guardians (player_id, project_id, full_name, relation) values (a, v_proj, 'הורה אלף', 'parent'), (c, v_proj, 'הורה גימל', 'parent');
  perform public.files_uploaded(fa); perform public.files_uploaded(fc);
  perform public.doc_read_finish(fa, 'claude-opus-5-5', 2, 1000, 300, '{"doc_kind":"minor","is_minor":true,"signatures":{"player":true,"club":true,"parents":false}}');
  perform public.doc_read_finish(fc, 'claude-opus-5-5', 2, 1000, 300, '{"doc_kind":"minor","is_minor":true,"signatures":{"player":true,"club":true,"parents":false}}');
  insert into public.contract_clauses (project_id, contract_id, player_id, kind, deadline, "by", "text", source, status)
  values (v_proj, v_ca, a, 'option', current_date + 20, 'club', 'עונה נוספת', 'manual', 'open'),
         (v_proj, v_cc, c, 'option', current_date + 25, 'club', 'עונה נוספת', 'manual', 'open');
  perform public.contract_draft_save(null, 'youth-minor', a, v_season, 'טיוטה אלף', '{}');
  perform public.contract_draft_save(null, 'youth-minor', c, v_season, 'טיוטה גימל', '{}');
  perform public.review_build();
  perform pg_temp.ok('fixture: both teams have players, contracts, payments, clauses, files, readings, drafts and open review items',
    (select count(*) from public.contracts where player_id = any (v_kids)) = 2 and (select count(*) from public.contracts where not player_id = any (v_kids)) = 2
    and (select count(*) from public.contract_clauses) = 2 and (select count(*) from public.doc_reads) = 2
    and (select count(*) from public.review_items where status = 'open' and player_id = any (v_kids)) > 0
    and (select count(*) from public.review_items where status = 'open' and player_id is not null and not player_id = any (v_kids)) > 0
    and (select count(*) from public.files where player_id is null) = 1 and (select count(*) from public.change_log) >= 2);

  -- ───────── 1. Writes: no deleting players, nothing outside the teams; no TRUNCATE for anyone ─────────
  perform pg_temp.ok('1: a department manager cannot delete a player of his own team (DELETE is an admin''s)',
    pg_temp.try_as('authenticated', v_mgr, format('with x as (delete from public.players where id = %L returning 1) select count(*) from x', c)) = '0'
    and exists (select 1 from public.players where id = c));
  perform pg_temp.ok('1: nor a player of another team', pg_temp.try_as('authenticated', v_mgr, format('with x as (delete from public.players where id = %L returning 1) select count(*) from x', a)) = '0');
  perform pg_temp.ok('1: TRUNCATE is refused to a signed-in user, whatever his role',
    pg_temp.try_as('authenticated', v_mgr, 'truncate public.players cascade') = 'DENIED'
    and pg_temp.try_as('authenticated', v_owner, 'truncate public.payments') = 'DENIED'
    and (select count(*) from public.players) = 4);
  select count(*) into v_n from pg_class k where k.relnamespace = 'public'::regnamespace and k.relkind in ('r', 'p')
     and (has_table_privilege('authenticated', k.oid, 'truncate') or has_table_privilege('authenticated', k.oid, 'references') or has_table_privilege('authenticated', k.oid, 'trigger'));
  perform pg_temp.ok('1: no table gives TRUNCATE, REFERENCES or TRIGGER to the signed-in role', v_n = 0);
  create table public.audit_test_later (id int);
  perform pg_temp.ok('1: nor does a table created later (default privileges)', not has_table_privilege('authenticated', 'public.audit_test_later', 'truncate')
    and not has_table_privilege('authenticated', 'public.audit_test_later', 'references') and not has_table_privilege('authenticated', 'public.audit_test_later', 'trigger')
    and not has_table_privilege('anon', 'public.audit_test_later', 'select'));
  drop table public.audit_test_later;
  perform pg_temp.ok('1: the manager updates a player of his team, but not one of another team',
    pg_temp.try_as('authenticated', v_mgr, format('with x as (update public.players set position = %L where id = %L returning 1) select count(*) from x', 'שוער', c)) = '1'
    and pg_temp.try_as('authenticated', v_mgr, format('with x as (update public.players set position = %L where id = %L returning 1) select count(*) from x', 'שוער', a)) = '0');
  perform pg_temp.ok('1: the manager cannot move his squad row into another team (WITH CHECK has the team scope)',
    pg_temp.try_as('authenticated', v_mgr, format('update public.team_players set team_id = %L where player_id = %L', t_youth, c)) = 'DENIED');
  perform pg_temp.ok('1: nor add a squad row to another team',
    pg_temp.try_as('authenticated', v_mgr, format('insert into public.team_players (team_id, season_id, player_id) values (%L, %L, %L)', t_youth, v_season, c)) = 'DENIED');
  insert into ids values ('proj', v_proj), ('season', v_season), ('owner', v_owner), ('admin', v_admin), ('fin', v_fin), ('mgr', v_mgr), ('coach', v_coach),
    ('youth', t_youth), ('kids', t_kids), ('a', a), ('b', b), ('c', c), ('d', d), ('fa', fa), ('fc', fc), ('ca', v_ca), ('cc', v_cc);
end $$;

-- ───────── 1b. The app's own writes still work, as each role ─────────
do $$
declare v_id uuid; v_s text; v_item uuid;
begin
  perform pg_temp.ok('1b: an admin edits a team through the table, as the settings screen does',
    pg_temp.try_as('authenticated', pg_temp.id('admin'), format('with x as (update public.teams set league = %L where id = %L returning 1) select count(*) from x', 'ליגה', pg_temp.id('kids'))) = '1');
  perform pg_temp.ok('1b: a department manager edits a squad row of his team',
    pg_temp.try_as('authenticated', pg_temp.id('mgr'), format('with x as (update public.team_players set notes = %L where player_id = %L returning 1) select count(*) from x', 'הערה', pg_temp.id('c'))) = '1');
  perform pg_temp.ok('1b: finance records a payment and removes it',
    pg_temp.try_as('authenticated', pg_temp.id('fin'), format('select public.payment_delete(public.payment_add(%L, %L, 5000, null, null))', pg_temp.id('d'), '2026-12-01')) = '');
  perform pg_temp.ok('1b: the owner changes a contract, sets a clause and saves a draft',
    pg_temp.try_as('authenticated', pg_temp.id('owner'), format('select public.contract_update(%L, %L)', pg_temp.id('ca'), '{"pay_months":"10"}')) = ''
    and pg_temp.try_as('authenticated', pg_temp.id('owner'), format('select public.clause_set_status((select id from public.contract_clauses where player_id = %L), %L, null)->>%L', pg_temp.id('a'), 'used', 'status')) = 'used'
    and pg_temp.try_as('authenticated', pg_temp.id('owner'), format('select public.contract_draft_save(null, %L, %L, %L, %L, %L)->>%L', 'senior', pg_temp.id('b'), pg_temp.id('season'), 'טיוטה בית', '{}', 'title')) = 'טיוטה בית');
  perform pg_temp.ok('1b: an admin loads sheets and renames a player',
    pg_temp.try_as('authenticated', pg_temp.id('admin'), $q$select public.import_sheet_rows('extra.xls', '[{"sheet":"נוער","kind":"roster","key":"9","roster":{"full_name":"בית בדיקה","team":"נוער"},"data":{}}]')->>'rows'$q$) = '1'
    and pg_temp.try_as('authenticated', pg_temp.id('admin'), format('select public.player_set_name(%L, %L, %L)', pg_temp.id('d'), 'דלת', 'בדיקה')) = '');
  v_item := (select id from public.review_items where status = 'open' and player_id = pg_temp.id('a') order by kind limit 1);
  perform pg_temp.ok('1b: the owner decides a review item', pg_temp.try_as('authenticated', pg_temp.id('owner'), format('select public.review_decide(%L, %L, null, null)->>%L', v_item, 'dismiss', 'status')) = 'dismissed');
  perform public.review_decide(v_item, 'reopen', null, null) from (select pg_temp.as_user(pg_temp.id('owner'))) x;
  perform pg_temp.ok('1b: a coach reads his squad', pg_temp.try_as('authenticated', pg_temp.id('coach'), format('select count(*) from public.squad_list(%L)', pg_temp.id('season'))) = '2');
end $$;

-- ───────── 2. The team scope: tables and RPCs ─────────
create temp table kids as select v from ids where k in ('c', 'd');
grant select on kids, ids to authenticated;
do $$
declare v_mgr uuid := pg_temp.id('mgr'); v_owner uuid := pg_temp.id('owner'); v_season uuid := pg_temp.id('season'); t text; v_all int; v_kids int; v_seen text; r jsonb; rep text;
  reports text[] := array['contracts', 'pay_schedule', 'paid_vs_due', 'liabilities', 'deadlines', 'missing', 'review'];
  q text; v_bad int; ds text; v_txt text;
begin
  -- tables with a player column: the manager reads only his team's rows, and he reads them all
  foreach t in array array['players:id', 'contracts:player_id', 'payments:player_id', 'contract_clauses:player_id', 'review_items:player_id', 'files:player_id',
                           'player_private:player_id', 'player_guardians:player_id', 'contract_drafts:player_id', 'team_players:player_id'] loop
    q := format('select count(*) || %L || count(*) filter (where %I is null or %I not in (select v from kids)) from public.%I', ':', split_part(t, ':', 2), split_part(t, ':', 2), split_part(t, ':', 1));
    v_seen := pg_temp.try_as('authenticated', v_mgr, q);
    execute format('select count(*) from public.%I where %I in (select v from kids)', split_part(t, ':', 1), split_part(t, ':', 2)) into v_kids;
    perform pg_temp.ok(format('2: tables: the manager reads only (and all of) his team''s %s (%s of %s)', split_part(t, ':', 1), v_seen, v_kids),
      split_part(v_seen, ':', 1)::int = v_kids and split_part(v_seen, ':', 2) = '0' and v_kids > 0);
  end loop;
  -- tables reached through a contract or a file
  perform pg_temp.ok('2: tables: contract_claims only of his team''s contracts',
    pg_temp.try_as('authenticated', v_mgr, 'select count(*) from public.contract_claims') = (select count(*) from public.contract_claims cl join public.contracts c on c.id = cl.contract_id where c.player_id in (select v from kids))::text
    and pg_temp.try_as('authenticated', v_mgr, 'select count(*) from public.contract_claims cl where not exists (select 1 from public.contracts c where c.id = cl.contract_id and c.player_id in (select v from kids))') = '0');
  perform pg_temp.ok('2: tables: change_log only of his team''s contracts',
    pg_temp.try_as('authenticated', v_mgr, 'select count(*) from public.change_log') = (select count(*) from public.change_log g join public.contracts c on c.id = g.contract_id where c.player_id in (select v from kids))::text
    and (select count(*) from public.change_log g join public.contracts c on c.id = g.contract_id where c.player_id in (select v from kids)) > 0);
  perform pg_temp.ok('2: tables: doc_reads only of his team''s files (a file with no player: nobody scoped)',
    pg_temp.try_as('authenticated', v_mgr, 'select count(*) from public.doc_reads') = '1'
    and pg_temp.try_as('authenticated', v_mgr, format('select count(*) from public.doc_reads where file_id = %L', pg_temp.id('fc'))) = '1');
  perform pg_temp.ok('2: tables: player_aliases and registrations follow the players', pg_temp.try_as('authenticated', v_mgr,
    'select count(*) from public.player_aliases a where a.player_id not in (select v from kids)') = '0');
  -- the owner reads every row of the same tables
  foreach t in array array['players', 'contracts', 'payments', 'contract_clauses', 'review_items', 'files', 'player_private', 'player_guardians', 'contract_drafts', 'contract_claims', 'change_log', 'doc_reads'] loop
    execute format('select count(*) from public.%I', t) into v_all;
    perform pg_temp.ok(format('2: tables: the owner reads all %s of %s', v_all, t), pg_temp.try_as('authenticated', v_owner, format('select count(*) from public.%I', t)) = v_all::text);
  end loop;

  -- the RPCs, as the manager
  perform pg_temp.as_user(v_mgr);
  perform pg_temp.ok('2: rpc contracts_list: only his team', (select count(*) from public.contracts_list(v_season)) = 2 and not exists (select 1 from public.contracts_list(v_season) where player_id not in (select v from kids)));
  perform pg_temp.ok('2: rpc payments_table: only his team', (select count(*) from public.payments_table(v_season)) = 2 and not exists (select 1 from public.payments_table(v_season) where player_id not in (select v from kids)));
  perform pg_temp.ok('2: rpc clauses_list: only his team', (select count(*) from public.clauses_list(null)) = 1 and not exists (select 1 from public.clauses_list(null) where player_id not in (select v from kids)));
  perform pg_temp.ok('2: rpc deadlines_list: only his team', (select count(*) from public.deadlines_list()) > 0 and not exists (select 1 from public.deadlines_list() where player_id not in (select v from kids)));
  perform pg_temp.ok('2: rpc doc_queue: only his team''s files (not the file with no player)', (select count(*) from public.doc_queue()) = 1 and not exists (select 1 from public.doc_queue() where player_id is null or player_id not in (select v from kids)));
  perform pg_temp.ok('2: rpc review_list / review_counts: only his team', (select count(*) from public.review_list()) > 0
    and not exists (select 1 from public.review_list() where player_id is null or player_id not in (select v from kids))
    and (public.review_counts()->>'total')::int = (select count(*) from public.review_list() where status = 'open'));
  perform pg_temp.ok('2: rpc squad_list: only his team', not exists (select 1 from public.squad_list(v_season, null) where player_id not in (select v from kids)));
  foreach rep in array reports loop
    r := public.report_run(rep, '{}');
    perform pg_temp.ok(format('2: report %s: no player of another team, no file without a player', rep),
      position('אלף בדיקה' in r::text) = 0 and position('בית בדיקה' in r::text) = 0 and position('מסמך ללא שחקן' in r::text) = 0);
  end loop;
  r := public.report_run('missing', '{}');
  perform pg_temp.ok('2: report missing: his team''s minor contract without the parents'' signature is there', (r->'totals'->>'minor_unsigned')::int = 1);
  r := public.report_run('paid_vs_due', '{}');
  perform pg_temp.ok('2: report paid_vs_due: the totals are his team''s rows of payments_table',
    (r->'totals'->>'season_due_agorot')::bigint = (select sum(season_due_agorot) from public.payments_table(v_season))
    and (r->'totals'->>'paid_agorot')::bigint = (select sum(paid_agorot) from public.payments_table(v_season)) and (r->'totals'->>'players')::int = 2);
  -- the assistant's datasets: copied as the manager, through the same rules
  foreach ds in array array['players:id', 'squad:player_id', 'contracts:player_id', 'clauses:player_id', 'deadlines:player_id', 'drafts:player_id', 'pay_status:player_id',
                            'pay_months:player_id', 'review:player_id', 'documents:player_id'] loop
    v_txt := pg_temp.try_as('authenticated', v_mgr, format('select public.assistant_sql(%L)::jsonb->''rows''->>0',
      format('select count(*) as n, count(*) filter (where %s is null or %s::text not in (%s)) as bad from %s',
             split_part(ds, ':', 2), split_part(ds, ':', 2), (select string_agg(quote_literal(v::text), ',') from kids), split_part(ds, ':', 1))));
    perform pg_temp.ok(format('2: assistant dataset %s: only his team (%s)', split_part(ds, ':', 1), v_txt), v_txt like '[%, 0]' and v_txt <> '[0, 0]');
  end loop;
  v_txt := pg_temp.try_as('authenticated', v_mgr, $q$select public.assistant_sql('select count(*) from contract_values')::jsonb->'rows'->0->>0$q$);
  perform pg_temp.ok('2: assistant dataset contract_values: only his team''s contracts', v_txt = (select count(*) from public.contract_claims cl join public.contracts c on c.id = cl.contract_id
     where c.player_id in (select v from kids) and cl.field in ('monthly_agorot', 'pay_months', 'season_total_agorot', 'starts_on', 'ends_on', 'ends_text', 'signed', 'sheet_has_contract', 'needs_new', 'terms_text'))::text);
  v_txt := pg_temp.try_as('authenticated', v_mgr, $q$select public.assistant_sql('select count(*) from contract_changes')::jsonb->'rows'->0->>0$q$);
  perform pg_temp.ok('2: assistant dataset contract_changes: only his team''s contracts', v_txt = (select count(*) from public.change_log g join public.contracts c on c.id = g.contract_id
     where c.player_id in (select v from kids) and g.field in ('monthly_agorot', 'pay_months', 'season_total_agorot', 'starts_on', 'ends_on', 'ends_text', 'signed', 'sheet_has_contract', 'needs_new', 'terms_text'))::text);
  -- his writes stop at his teams
  begin perform public.payment_add(pg_temp.id('a'), '2026-12-01', 100, null, null); v_txt := null; exception when others then v_txt := sqlerrm; end;
  perform pg_temp.ok('2: writes: a payment for another team''s player is refused (even with payments level 2)', v_txt in ('err.not_allowed', 'err.not_found'));
  perform public.admin_set_access(v_mgr, 'payments', 2) from (select pg_temp.as_user(v_owner)) x;
  perform pg_temp.as_user(v_mgr);
  begin perform public.payment_add(pg_temp.id('a'), '2026-12-01', 100, null, null); v_txt := null; exception when others then v_txt := sqlerrm; end;
  perform pg_temp.ok('2: writes: with payments level 2, still not for another team''s player', v_txt = 'err.not_found');
  begin perform public.payment_delete(public.payment_add(pg_temp.id('c'), '2026-12-01', 100, null, null)); v_txt := null; exception when others then v_txt := sqlerrm; end;
  perform pg_temp.ok('2: writes: but for his own team''s player, yes', v_txt is null);

  -- the owner: everything, the same as the tables
  perform pg_temp.as_user(v_owner);
  perform pg_temp.ok('2: owner: contracts_list has every contract of the season', (select count(*) from public.contracts_list(v_season)) = (select count(*) from public.contracts where season_id = v_season));
  perform pg_temp.ok('2: owner: clauses, deadlines, documents and review lists are whole',
    (select count(*) from public.clauses_list(null)) = (select count(*) from public.contract_clauses)
    and (select count(*) from public.doc_queue()) = (select count(*) from public.files where kind = 'contract' and removed_at is null)
    and (select count(*) from public.review_list() where status = 'open') = (select count(*) from public.review_items where status = 'open'));
  perform pg_temp.ok('2: owner: payments_table has every player with a contract or a payment', (select count(*) from public.payments_table(v_season)) =
    (select count(distinct x) from (select player_id x from public.contracts where season_id = v_season union select player_id from public.payments where season_id = v_season) q));
end $$;

-- ───────── 3, 4, 5 ─────────
do $$
declare v_other_proj uuid; v_u uuid; v_txt text;
begin
  -- 3. an admin of another project does not read this project's access rows
  insert into public.projects (org_id, name, slug) select org_id, 'אחר', 'other-audit' from public.projects where slug = 'hadera' returning id into v_other_proj;
  insert into auth.users (id, email) values (gen_random_uuid(), 'x@example.invalid') returning id into v_u;
  update public.profiles set project_id = v_other_proj, role = 'admin', status = 'active', username = 'otheradmin' where id = v_u;
  if not found then insert into public.profiles (id, project_id, username, role, status) values (v_u, v_other_proj, 'otheradmin', 'admin', 'active'); end if;
  perform pg_temp.ok('3: setup: this project has access rows', (select count(*) from public.user_access) > 0);
  perform pg_temp.ok('3: an admin of another project reads none of this project''s access rows', pg_temp.try_as('authenticated', v_u, 'select count(*) from public.user_access') = '0');
  perform pg_temp.ok('3: an admin of this project reads them', pg_temp.try_as('authenticated', pg_temp.id('admin'), 'select count(*) from public.user_access') = (select count(*) from public.user_access)::text);
  perform pg_temp.ok('3: a user reads his own', pg_temp.try_as('authenticated', pg_temp.id('mgr'), 'select count(*) from public.user_access') = (select count(*) from public.user_access where user_id = pg_temp.id('mgr'))::text);
  -- 4. audit()
  perform pg_temp.ok('4: audit() cannot be called by a signed-in user', not has_function_privilege('authenticated', 'public.audit(text,text,text,jsonb)', 'execute')
    and pg_temp.try_as('authenticated', pg_temp.id('owner'), $q$select public.audit('fake.action', null, null, null)$q$) = 'DENIED');
  perform pg_temp.ok('4: the functions that write the audit log still do', exists (select 1 from public.audit_log where action = 'clause.status'));
  -- 5. sheet_rows and drafts
  perform pg_temp.ok('5: sheet_rows: an admin reads them, finance (contracts area) does not',
    pg_temp.try_as('authenticated', pg_temp.id('admin'), 'select count(*) > 0 from public.sheet_rows') = 'true'
    and pg_temp.try_as('authenticated', pg_temp.id('fin'), 'select count(*) from public.sheet_rows') = '0');
  perform public.admin_set_access(pg_temp.id('fin'), 'contracts', 2) from (select pg_temp.as_user(pg_temp.id('owner'))) x;
  perform public.admin_set_access(pg_temp.id('fin'), 'private', 0);
  perform pg_temp.ok('5: drafts: without the private area, no draft is read', pg_temp.try_as('authenticated', pg_temp.id('fin'), 'select count(*) from public.contract_drafts') = '0');
  perform pg_temp.ok('5: drafts: nor saved', pg_temp.try_as('authenticated', pg_temp.id('fin'), format('select public.contract_draft_save(null, %L, null, null, %L, %L)', 'senior', 'x', '{}')) = 'ERROR err.not_allowed');
end $$;
rollback;
