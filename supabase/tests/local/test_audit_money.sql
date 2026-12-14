-- Audit fixes, numbers and dates (findings 7, 11, 15 / brief D14, D15, E16). Invented names and numbers only. Rolls back.
--  14. contract_months: 8, 9.5 and 10 months exactly as before; 11 and 12 months inside the season; a contract that
--      starts mid-season with more months than remain stops at the season's last month.
--      The totals of payments_table and report_paid_vs_due for 8, 9.5 and 10 months are pinned (the same numbers
--      before and after the fix: run this file on the database before the migration to see them equal).
--  15. club_today() is the club's date whatever the session's time zone; club_date(23:30 UTC on the 13th) is the 14th.
--  16. payments_summary == report totals == sums over payments_table rows, as the owner and as a scoped user;
--      contracts_summary == report_contracts totals.
begin;
create or replace function pg_temp.ok(p_name text, p_cond boolean) returns void language plpgsql as $$
begin raise notice '% %', case when coalesce(p_cond, false) then 'PASS' else 'FAIL' end, p_name; end $$;
create or replace function pg_temp.as_user(p uuid) returns void language plpgsql as $$
begin perform set_config('request.jwt.claim.sub', coalesce(p::text, ''), true); end $$;
create or replace function net.http_post(url text, body jsonb default '{}', params jsonb default '{}', headers jsonb default '{}', timeout_milliseconds int default 1000)
returns bigint language sql as $$ select 1::bigint $$;
-- the months of a contract as text: 'YYYY-MM:agorot,...'
create or replace function pg_temp.months(p_start date, p_starts date, p_monthly bigint, p_n numeric) returns text language sql as $$
  select string_agg(to_char(month, 'YYYY-MM') || ':' || due_agorot, ',' order by month) from public.contract_months(p_start, p_starts, p_monthly, p_n) $$;

do $$
declare v_s text;
begin
  -- ───────── 14. contract_months ─────────
  perform pg_temp.ok('14: 10 months: August to May, exactly as before',
    pg_temp.months('2026-07-01', null, 150000, 10) = '2026-08:150000,2026-09:150000,2026-10:150000,2026-11:150000,2026-12:150000,2027-01:150000,2027-02:150000,2027-03:150000,2027-04:150000,2027-05:150000'
    and (select min(due_on) from public.contract_months('2026-07-01', null, 150000, 10)) = '2026-09-09');
  perform pg_temp.ok('14: 9.5 months: August to May, half a payment in May, exactly as before',
    pg_temp.months('2026-07-01', null, 100000, 9.5) = '2026-08:100000,2026-09:100000,2026-10:100000,2026-11:100000,2026-12:100000,2027-01:100000,2027-02:100000,2027-03:100000,2027-04:100000,2027-05:50000');
  perform pg_temp.ok('14: 8 months: August to March, exactly as before',
    pg_temp.months('2026-07-01', null, 80000, 8) = '2026-08:80000,2026-09:80000,2026-10:80000,2026-11:80000,2026-12:80000,2027-01:80000,2027-02:80000,2027-03:80000');
  perform pg_temp.ok('14: 11 months: August to June (fits as before)', pg_temp.months('2026-07-01', null, 100, 11) = '2026-08:100,2026-09:100,2026-10:100,2026-11:100,2026-12:100,2027-01:100,2027-02:100,2027-03:100,2027-04:100,2027-05:100,2027-06:100');
  perform pg_temp.ok('14: 12 months: the 12 months of the season, July to June (no month after the season)',
    pg_temp.months('2026-07-01', null, 100, 12) = '2026-07:100,2026-08:100,2026-09:100,2026-10:100,2026-11:100,2026-12:100,2027-01:100,2027-02:100,2027-03:100,2027-04:100,2027-05:100,2027-06:100');
  perform pg_temp.ok('14: 12 months for a contract that starts on the season''s first day: the same 12 months', pg_temp.months('2026-07-01', '2026-07-01', 100, 12) = pg_temp.months('2026-07-01', null, 100, 12));
  perform pg_temp.ok('14: a contract that starts in November with 10 months stops at June (8 months, nothing after the season)',
    pg_temp.months('2026-07-01', '2026-11-15', 100, 10) = '2026-11:100,2026-12:100,2027-01:100,2027-02:100,2027-03:100,2027-04:100,2027-05:100,2027-06:100');
  perform pg_temp.ok('14: a contract that starts in November with 7 months: November to May, as before', pg_temp.months('2026-07-01', '2026-11-15', 100, 7) = '2026-11:100,2026-12:100,2027-01:100,2027-02:100,2027-03:100,2027-04:100,2027-05:100');
  perform pg_temp.ok('14: never a month after the season''s last, whatever the numbers', not exists (
    select 1 from generate_series(1, 24) n, (values (null::date), ('2026-06-01'), ('2026-07-01'), ('2026-09-20'), ('2027-03-01'), ('2027-06-30')) s(st),
         lateral public.contract_months('2026-07-01', s.st, 100, n) m where m.month > '2027-06-01' or m.month < '2026-07-01'));
  perform pg_temp.ok('14: no monthly sum, no months', (select count(*) from public.contract_months('2026-07-01', null, 0, 12)) = 0);

  -- ───────── 15. the club's date ─────────
  perform pg_temp.ok('15: club_date: 23:30 UTC on the 13th is the 14th in Israel (winter)', public.club_date('2026-12-13 23:30:00+00') = '2026-12-14');
  perform pg_temp.ok('15: club_date: 21:30 UTC on 13 June is already the 14th in Israel (summer, +3)', public.club_date('2026-06-13 21:30:00+00') = '2026-06-14');
  perform pg_temp.ok('15: club_date: 21:30 UTC on 13 December is still the 13th', public.club_date('2026-12-13 21:30:00+00') = '2026-12-13');
  set local timezone = 'UTC'; v_s := public.club_today()::text;
  set local timezone = 'America/Los_Angeles'; v_s := v_s || ',' || public.club_today()::text;
  set local timezone = 'Pacific/Kiritimati'; v_s := v_s || ',' || public.club_today()::text;
  set local timezone = 'Asia/Jerusalem';
  perform pg_temp.ok('15: club_today is the same in every session time zone, and is Israel''s date: ' || v_s,
    v_s = repeat(public.club_today()::text || ',', 2) || public.club_today()::text and public.club_today() = (now() at time zone 'Asia/Jerusalem')::date);
  insert into public.system_config (key, value) values ('timezone', 'Pacific/Kiritimati') on conflict (key) do update set value = excluded.value;
  perform pg_temp.ok('15: the zone can be set in system_config (timezone)', public.club_zone() = 'Pacific/Kiritimati' and public.club_today() = (now() at time zone 'Pacific/Kiritimati')::date);
  delete from public.system_config where key = 'timezone';
  perform pg_temp.ok('15: no function in force uses current_date any more', not exists (
    select 1 from pg_proc p where p.pronamespace in ('public'::regnamespace) and p.prosrc ~* 'current_date' and p.proname <> 'assistant_schema'));
end $$;

-- ───────── the pinned totals: 8, 9.5 and 10 months, and the summary against the reports ─────────
do $$
declare v_proj uuid; v_season uuid; v_owner uuid; v_mgr uuid; t_kids uuid; s jsonb; r jsonb; l jsonb; u uuid; v_ok boolean := true; v_ids uuid[];
begin
  select id into v_proj from public.projects where slug = 'hadera';
  select id into v_season from public.seasons where project_id = v_proj and is_current;
  select id into t_kids from public.teams where project_id = v_proj and name = 'נערים א על';
  perform public.setup_owner('owner1', 'Owner One');
  select id into v_owner from public.profiles where username = 'owner1';
  perform pg_temp.as_user(v_owner);
  v_mgr := (public.admin_create_user('mgr1', 'Manager One', 'dept_manager', null, '{}', array[t_kids])->>'id')::uuid;
  perform public.admin_set_access(v_mgr, 'payments', 1); perform public.admin_set_access(v_mgr, 'contracts', 1);
  perform public.import_sheet_rows('lists.xls', '[
    {"sheet":"נוער","kind":"roster","key":"1","roster":{"full_name":"אלף בדיקה","team":"נוער"},"data":{"monthly":"1500","pay_months":"10","season_cost":"15000","signed":"כן","end":"31.5.2027"}},
    {"sheet":"נוער","kind":"roster","key":"2","roster":{"full_name":"בית בדיקה","team":"נוער"},"data":{"monthly":"1000","pay_months":"9.5","signed":"כן"}},
    {"sheet":"נערים","kind":"roster","key":"3","roster":{"full_name":"גימל בדיקה","team":"נערים א על"},"data":{"monthly":"800","pay_months":"8"}},
    {"sheet":"נערים","kind":"roster","key":"4","roster":{"full_name":"דלת בדיקה","team":"נערים א על"},"data":{"monthly":"650.50","pay_months":"10"}}]');
  perform public.import_sheet_rows('pay.xls', '[
    {"sheet":"שחקנים","kind":"player_pay","key":"1","roster":{"full_name":"אלף בדיקה","team":"נוער"},"data":{"paid":{"2026-08":1500,"2026-09":1500,"2026-10":1500}}},
    {"sheet":"שחקנים","kind":"player_pay","key":"2","roster":{"full_name":"בית בדיקה","team":"נוער"},"data":{"paid":{"2026-08":2500}}},
    {"sheet":"שחקנים","kind":"player_pay","key":"3","roster":{"full_name":"גימל בדיקה","team":"נערים א על"},"data":{"paid":{"2026-08":800,"2026-09":800,"2026-10":800,"2026-11":800,"2026-12":800}}}]');
  perform public.contracts_build(); perform public.payments_build();
  -- pinned: season due = 1500×10 + 1000×9.5 + 800×8 + 650.50×10 = 15000 + 9500 + 6400 + 6505 = 37,405 ₪; paid = 4500 + 2500 + 4000 = 11,000 ₪
  perform pg_temp.ok('pinned: payments_table: the season''s due and paid (8, 9.5 and 10 months) are exactly the same as before the fix',
    (select sum(season_due_agorot) from public.payments_table(v_season)) = 3740500 and (select sum(paid_agorot) from public.payments_table(v_season)) = 1100000
    and (select count(*) from public.payments_table(v_season)) = 4);
  r := public.report_run('paid_vs_due', '{}');
  perform pg_temp.ok('pinned: report_paid_vs_due totals: the same numbers', (r->'totals'->>'season_due_agorot')::bigint = 3740500 and (r->'totals'->>'paid_agorot')::bigint = 1100000
    and (r->'totals'->>'due_to_date_agorot')::bigint = (select sum(due_to_date_agorot) from public.payments_table(v_season)));
  perform pg_temp.ok('pinned: each player''s months: 10, 10 (half in May), 8 and 10 cells, from August', (select string_agg(jsonb_array_length(months)::text || ':' || (months->0->>'month'), ',' order by full_name) from public.payments_table(v_season))
    = '10:2026-08-01,10:2026-08-01,8:2026-08-01,10:2026-08-01');

  -- 16. the summary, as the owner and as a scoped manager
  foreach u in array array[v_owner, v_mgr] loop
    perform pg_temp.as_user(u);
    s := public.payments_summary(v_season);
    r := public.report_run('paid_vs_due', '{}');
    l := public.report_run('liabilities', '{}');
    v_ok := (s->'totals'->>'season_due_agorot')::bigint = (select coalesce(sum(season_due_agorot), 0) from public.payments_table(v_season))
      and (s->'totals'->>'due_to_date_agorot')::bigint = (select coalesce(sum(due_to_date_agorot), 0) from public.payments_table(v_season))
      and (s->'totals'->>'paid_agorot')::bigint = (select coalesce(sum(paid_agorot), 0) from public.payments_table(v_season))
      and (s->'totals'->>'balance_agorot')::bigint = (select coalesce(sum(due_to_date_agorot - paid_agorot), 0) from public.payments_table(v_season))
      and (s->'totals'->>'open_agorot')::bigint = (select coalesce(sum(due_to_date_agorot - paid_agorot) filter (where due_to_date_agorot > paid_agorot), 0) from public.payments_table(v_season))
      and (s->'totals'->>'owing')::int = (select count(*) filter (where due_to_date_agorot > paid_agorot) from public.payments_table(v_season))
      and (s->'totals'->>'remaining_agorot')::bigint = (select coalesce(sum(greatest(0, season_due_agorot - paid_agorot)), 0) from public.payments_table(v_season))
      and (s->'totals'->>'monthly_agorot')::bigint = (select coalesce(sum(monthly_agorot), 0) from public.payments_table(v_season));
    perform pg_temp.ok(format('16 (%s): payments_summary totals = sums over the rows of payments_table', case when u = v_owner then 'owner' else 'scoped manager' end), v_ok);
    perform pg_temp.ok(format('16 (%s): payments_summary = report_paid_vs_due totals', case when u = v_owner then 'owner' else 'scoped manager' end),
      (s->'totals'->>'season_due_agorot') = (r->'totals'->>'season_due_agorot') and (s->'totals'->>'due_to_date_agorot') = (r->'totals'->>'due_to_date_agorot')
      and (s->'totals'->>'paid_agorot') = (r->'totals'->>'paid_agorot') and (s->'totals'->>'open_agorot') = (r->'totals'->>'open_agorot')
      and (s->'totals'->>'owing') = (r->'totals'->>'owing') and (s->'totals'->>'balance_agorot') = (r->'totals'->>'balance_agorot'));
    perform pg_temp.ok(format('16 (%s): payments_summary = report_liabilities (months and totals)', case when u = v_owner then 'owner' else 'scoped manager' end),
      (s->'totals'->>'due') = (l->'totals'->>'due') and (s->'totals'->>'paid') = (l->'totals'->>'paid') and (s->'totals'->>'open') = (l->'totals'->>'open')
      and (s->'totals'->>'open_past') = (l->'totals'->>'open_past') and jsonb_array_length(s->'months') = jsonb_array_length(l->'months')
      and not exists (select 1 from jsonb_array_elements(s->'months') m where (l->'totals'->'cells'->(m->>'month')->>'open') is distinct from (m->>'open')
                                                                          or (l->'totals'->'cells'->(m->>'month')->>'due') is distinct from (m->>'due')));
    perform pg_temp.ok(format('16 (%s): the month cells add up to the totals; today is the club''s', case when u = v_owner then 'owner' else 'scoped manager' end),
      (select sum((m->>'due')::bigint) from jsonb_array_elements(s->'months') m) = (s->'totals'->>'season_due_agorot')::bigint and (s->>'today')::date = public.club_today());
  end loop;
  perform pg_temp.as_user(v_mgr);
  perform pg_temp.ok('16: the scoped manager''s summary is his team''s only', (public.payments_summary(v_season)->'totals'->>'season_due_agorot')::bigint = 640000 + 650500);
  perform pg_temp.as_user(v_owner);
  v_ids := array(select id from public.players where full_name in ('אלף בדיקה', 'גימל בדיקה'));
  s := public.payments_summary(v_season, null, v_ids);
  perform pg_temp.ok('16: a filtered summary (the screen''s own filter) sums those players only', (s->'totals'->>'season_due_agorot')::bigint = 1500000 + 640000
    and (s->'totals'->>'paid_agorot')::bigint = 450000 + 400000);
  s := public.payments_summary(v_season, t_kids);
  perform pg_temp.ok('16: a team summary is that team''s', (s->'totals'->>'season_due_agorot')::bigint = 640000 + 650500 and jsonb_array_length(s->'teams') = 1);
  perform pg_temp.ok('16: contracts_summary = report_contracts totals', public.contracts_summary(v_season)->'totals' = public.report_run('contracts', '{}')->'totals'
    and (public.contracts_summary(v_season)->'totals'->>'contracts')::int = 4);
  perform pg_temp.as_user(null);
  begin perform public.payments_summary(v_season); v_ok := false; exception when others then v_ok := sqlerrm = 'err.not_allowed'; end;
  perform pg_temp.ok('16: nobody signed in: refused', v_ok);
end $$;
rollback;
