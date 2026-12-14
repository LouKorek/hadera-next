-- Audit fixes, the assistant's query checker (finding 2 of the audit / brief section C). Rolls back.
-- A carriage return ends a "--" comment (as in PostgreSQL), so text hidden "after" it is read; control and invisible
-- characters are refused; and the plan (EXPLAIN VERBOSE) is read for calls of system functions, a second layer that
-- holds even if the first one missed something. Realistic questions still pass.
begin;
create or replace function pg_temp.ok(p_name text, p_cond boolean) returns void language plpgsql as $$
begin raise notice '% %', case when coalesce(p_cond, false) then 'PASS' else 'FAIL' end, p_name; end $$;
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
create or replace function net.http_post(url text, body jsonb default '{}', params jsonb default '{}', headers jsonb default '{}', timeout_milliseconds int default 1000)
returns bigint language sql as $$ select 1::bigint $$;
create temp table ids (k text primary key, id uuid);
grant select on ids to authenticated;

do $$
declare v_proj uuid; v_owner uuid; v_a text; q text; v_n int := 0; v_bad text := ''; c text;
  cr text := chr(13); lf text := chr(10);
begin
  select id into v_proj from public.projects where slug = 'hadera';
  perform public.setup_owner('owner1', 'Owner One');
  select id into v_owner from public.profiles where username = 'owner1';
  insert into ids values ('owner', v_owner);
  perform set_config('request.jwt.claim.sub', v_owner::text, true);
  perform public.import_sheet_rows('lists.xls', '[
    {"sheet":"נוער","kind":"roster","key":"1","roster":{"full_name":"אלף בדיקה","team":"נוער"},"data":{"monthly":"1500","pay_months":"10","signed":"כן","end":"31.5.2027"}},
    {"sheet":"נערים","kind":"roster","key":"3","roster":{"full_name":"גימל בדיקה","team":"נערים א על"},"data":{"monthly":"800","pay_months":"8"}}]');
  perform public.import_sheet_rows('pay.xls', '[
    {"sheet":"שחקנים","kind":"player_pay","key":"1","roster":{"full_name":"אלף בדיקה","team":"נוער"},"data":{"paid":{"2026-08":1500,"2026-09":1500}}}]');
  perform public.contracts_build(); perform public.payments_build(); perform public.review_build();

  -- ───────── the carriage return ─────────
  v_a := pg_temp.ask(v_owner, 'select 1 --' || cr || ', pg_sleep(0)');
  perform pg_temp.ok('CR: "select 1 --\r, pg_sleep(0)" is refused (the comment ends at the CR, pg_sleep is read)', v_a like 'ERR err.ai_forbidden%');
  v_a := pg_temp.ask(v_owner, 'select 1 --x' || cr || lf || ', pg_sleep(0)');
  perform pg_temp.ok('CR LF: the same with CR LF is refused', v_a like 'ERR err.ai_forbidden%');
  v_a := pg_temp.ask(v_owner, 'select 1 --' || cr || ' as n');
  perform pg_temp.ok('CR: a comment that ends at a CR, then more of the query: it runs', v_a like '{"columns" : ["n"]%' or (v_a::json->>'row_count') = '1');
  v_a := pg_temp.ask(v_owner, 'select 1 as n --x' || cr || lf);
  perform pg_temp.ok('CR LF: a comment ended by CR LF at the end: it runs', (v_a::json->>'row_count') = '1');
  v_a := pg_temp.ask(v_owner, 'select ''a' || cr || 'b'' as s');
  perform pg_temp.ok('a lone CR inside a string is data: it runs', (v_a::json->>'row_count') = '1');
  v_a := pg_temp.ask(v_owner, 'select 1 /* a ' || cr || ' /* b ' || cr || ' */ c */ as n');
  perform pg_temp.ok('nested comments with CR: they run', (v_a::json->>'row_count') = '1');
  v_a := pg_temp.ask(v_owner, 'select 1 /* a ' || cr || ' */ --' || cr || ', pg_sleep(0)');
  perform pg_temp.ok('nested comment then a CR-ended comment hiding a call: refused', v_a like 'ERR err.ai_forbidden%');
  v_a := pg_temp.ask(v_owner, 'select 1 --' || cr || ', set_config(''x'',''y'',true)');
  perform pg_temp.ok('CR hiding set_config: refused', v_a like 'ERR err.ai_forbidden%');
  v_a := pg_temp.ask(v_owner, 'select 1 -- note' || lf || 'as n');
  perform pg_temp.ok('a plain LF comment still works', (v_a::json->>'row_count') = '1');

  -- ───────── control and invisible characters ─────────
  foreach c in array array[chr(12), chr(11), chr(1), chr(8), chr(27), chr(127), chr(133)] loop
    v_a := pg_temp.ask(v_owner, 'select 1' || c || 'as n');
    perform pg_temp.ok(format('control character U+%s is refused', lpad(to_hex(ascii(c)), 4, '0')), v_a like 'ERR err.ai_sql%');
  end loop;
  begin perform chr(0); v_a := 'made'; exception when others then v_a := 'impossible'; end;
  perform pg_temp.ok('NUL: PostgreSQL text cannot hold it at all (so it never reaches the checker)', v_a = 'impossible');
  foreach c in array array[chr(160), chr(5760), chr(8192), chr(8195), chr(8200), chr(8203), chr(8204), chr(8205), chr(8206), chr(8207), chr(8232), chr(8233),
                           chr(8234), chr(8238), chr(8239), chr(8287), chr(8288), chr(12288), chr(65279)] loop
    v_a := pg_temp.ask(v_owner, 'select 1' || c || 'as n');
    perform pg_temp.ok(format('invisible / non-ASCII space U+%s is refused', upper(lpad(to_hex(ascii(c)), 4, '0'))), v_a like 'ERR err.ai_sql%');
  end loop;
  v_a := pg_temp.ask(v_owner, 'select full_name, ''שלום'' as w' || chr(9) || 'from players');
  perform pg_temp.ok('tab, and Hebrew letters in strings, are fine', (v_a::json->>'row_count') = '2');

  -- ───────── what was refused before is still refused ─────────
  foreach q in array array['select pg_sleep(0)', 'select 1; select 2', 'insert into players values (1)', 'select * from public.players',
    'select current_setting(''role'')', 'select * from pg_class', 'select ' || chr(36) || 'q' || chr(36) || 'x' || chr(36) || 'q' || chr(36), 'select u&''x''', 'select * from player_private', 'select now()::text from players for update',
    'select lo_import(''/etc/passwd'')', 'select query_to_xml(''select 1'', true, true, '''')', 'select nextval(''x'')', 'select dblink(''x'',''y'')',
    'select set_config(''a'',''b'',true)', 'select "pg_sleep"(0)', 'select pg_catalog.pg_sleep(0)', 'select 1 /* unclosed'] loop
    v_a := pg_temp.ask(v_owner, q);
    if v_a not like 'ERR err.%' then v_bad := v_bad || q || ' => ' || left(v_a, 60) || '; '; end if;
  end loop;
  perform pg_temp.ok('every attack refused before is refused now ' || v_bad, v_bad = '');
end $$;

-- ───────── the second layer, alone: the first one is switched off for this test (rolled back) ─────────
do $$
declare v_owner uuid := (select id from ids where k = 'owner'); v_a text; q text; v_bad text := '';
begin
  create or replace function assistant.check(p_query text) returns text[] language sql stable set search_path = pg_catalog as $f$
    select array(select distinct v from assistant.lex(p_query) where k in ('ident', 'qident')) $f$;
  foreach q in array array['select pg_sleep(0)', 'select pg_catalog.pg_sleep(0) as x', 'select set_config(''a'', ''b'', true)', 'select pg_notify(''x'', ''y'')',
    'select nextval(''some_seq'')', 'select query_to_xml(''select 1'', true, true, '''')', 'select length(pg_read_file(''x''))',
    'select pg_terminate_backend(1)', 'select (select pg_backend_pid())', 'select 1 where pg_sleep(0) is not null', 'select pg_advisory_lock(1)',
    'with x as (select pg_sleep(0) s) select * from x', 'select coalesce(pg_sleep(0)::text, ''a'')', 'select lo_export(1, ''/tmp/x'')'] loop
    v_a := pg_temp.ask(v_owner, q);
    if v_a not like 'ERR err.ai_function%' and v_a not like 'ERR err.ai_forbidden%' and v_a not like 'ERR err.ai_sql%' then v_bad := v_bad || q || ' => ' || left(v_a, 80) || '; '; end if;
  end loop;
  perform pg_temp.ok('second layer alone: every call of a system function in the plan is refused ' || v_bad, v_bad = '');
  v_a := pg_temp.ask(v_owner, 'select pg_sleep(0)');
  perform pg_temp.ok('second layer alone: it says which function', v_a like 'ERR err.ai_function | pg_sleep%');
  v_a := pg_temp.ask(v_owner, 'select ''pg_x'' as name, count(*) as n from players');
  perform pg_temp.ok('second layer alone: a word that only looks like a system function, in a string, is not a call', (v_a::json->>'row_count') = '1');
end $$;

-- ───────── realistic questions: none is refused by either layer ─────────
do $$
declare v_owner uuid := (select id from ids where k = 'owner'); v_a text; q text; v_bad text := ''; v_n int := 0;
begin
  foreach q in array array[
    'select count(*) as players from players',
    'select team_name, count(*) as n from squad group by team_name order by n desc',
    'select full_name, monthly_agorot / 100.0 as monthly from contracts where current_season order by monthly_agorot desc nulls last',
    'select sum(season_total_agorot) / 100 as total from contracts where current_season',
    'select date_trunc(''month'', month) as m, sum(due_agorot) as due from pay_months where current_season group by 1 order by 1',
    'select to_char(month, ''MM/YYYY'') as m, sum(paid_agorot) from pay_months group by month order by month',
    'select extract(month from month) as mo, sum(due_agorot) from pay_months group by 1 order by 1',
    'select full_name, coalesce(paid_agorot, 0) - coalesce(due_to_date_agorot, 0) as diff from pay_status order by 2',
    'select full_name, balance_agorot, rank() over (order by balance_agorot desc) as r from pay_status',
    'select full_name, month, sum(paid_agorot) over (partition by player_id order by month) as running from pay_months',
    'with t as (select team_name, sum(due_agorot) d from pay_months group by team_name) select * from t order by d desc',
    'select c.full_name, s.team_name from contracts c join squad s on s.player_id = c.player_id and s.season = c.season',
    'select p.full_name, ps.paid_agorot from players p left join pay_status ps on ps.player_id = p.id',
    'select kind, severity, count(*) from review group by kind, severity order by 3 desc',
    'select count(*) filter (where status = ''open'') as open, count(*) as all_items from review',
    'select label, starts_on, ends_on from seasons order by starts_on',
    'select t.name, t.department, count(s.player_id) from teams t left join squad s on s.team_id = t.id group by t.name, t.department',
    'select kind, on_date, days_left from deadlines order by on_date limit 10',
    'select count(*) from clauses where kind = ''option''',
    'select count(*) from documents', 'select count(*) from drafts', 'select field, count(*) from contract_values group by field',
    'select field, count(*) from contract_changes group by field',
    'select full_name, age(current_date, birth_date) from players where birth_date is not null',
    'select full_name, ends_on - current_date as days from contracts where ends_on is not null order by days',
    'select string_agg(full_name, '', '' order by full_name) from players',
    'select round(avg(monthly_agorot) / 100.0, 2) from contracts', 'select max(month), min(month) from pay_months',
    'select full_name, lag(monthly_agorot) over (order by monthly_agorot) from contracts',
    'select percentile_cont(0.5) within group (order by monthly_agorot) from contracts',
    'select make_date(2026, 9, 1) as d, date_part(''year'', now()) as y',
    'select generate_series(1, 3) as n', 'select upper(full_name), length(full_name) from players',
    'select kind, model, sum(cost_micro) from ai_usage group by kind, model',
    'select (select count(*) from contracts) as c, (select count(*) from pay_status) as p',
    'select full_name from players where full_name ilike ''%בדיקה%''',
    'select case when monthly_agorot > 100000 then ''גבוה'' else ''נמוך'' end as level, count(*) from contracts group by 1',
    'select current_date as today'] loop
    v_a := pg_temp.ask(v_owner, q); v_n := v_n + 1;
    if v_a like 'ERR%' or v_a = 'DENIED' then v_bad := v_bad || q || ' => ' || left(v_a, 120) || '; '; end if;
  end loop;
  perform pg_temp.ok(format('%s realistic questions (aggregates, dates, windows, CTEs, joins of every dataset) all run %s', v_n, v_bad), v_bad = '' and v_n >= 20);
  v_a := pg_temp.ask(v_owner, 'select current_date as today');
  perform pg_temp.ok('the assistant''s current_date is the club''s date', (v_a::json->'rows'->0->>0)::date = public.club_today());
end $$;
rollback;
