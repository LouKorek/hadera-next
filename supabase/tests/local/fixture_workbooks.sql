-- The contents of the system's workbooks on invented data, as the database gives them to the function (workbook_content),
-- for the Deno round-trip test (supabase/functions/_shared/workbooks_test.ts). Rolls back. Regenerate with:
--   psql -h /tmp/pg -p 5544 -U postgres -d t -q -At -f supabase/tests/local/fixture_workbooks.sql > supabase/functions/_shared/testdata/workbooks.json
\set QUIET on
begin;
create or replace function net.http_post(url text, body jsonb default '{}', params jsonb default '{}', headers jsonb default '{}', timeout_milliseconds int default 1000)
returns bigint language sql as $$ select 1::bigint $$;
do $$
declare v_proj uuid; v_owner uuid; a uuid;
begin
  select id into v_proj from public.projects where slug = 'hadera';
  perform public.setup_owner('owner1', 'Owner One');
  select id into v_owner from public.profiles where username = 'owner1';
  perform set_config('request.jwt.claim.sub', v_owner::text, true);
  perform public.import_sheet_rows('lists.xls', '[
    {"sheet":"נוער","kind":"roster","key":"1","roster":{"full_name":"אלף בדיקה","team":"נוער","id_number":"000000018","birth_date":"2009-03-03"},"data":{"monthly":"1500.55","pay_months":"10.5","season_cost":"15755.78","signed":"כן","end":"29.2.2028","start":"1.7.2026"}},
    {"sheet":"נוער","kind":"roster","key":"2","roster":{"full_name":"בית אבו-בדיקה","team":"נוער","birth_date":"2008-12-31"},"data":{"monthly":"999999.99","pay_months":"12","signed":"לא","end":"30.6.2027"}},
    {"sheet":"נוער","kind":"roster","key":"3","roster":{"full_name":"גימל \"הקטן\" בדיקה","team":"נוער"},"data":{}},
    {"sheet":"בוגרים","kind":"roster","key":"4","roster":{"full_name":"דלת בוגר","team":"בוגרים","birth_date":"1999-01-01"},"data":{"monthly":"12000","pay_months":"12","season_cost":"144000","signed":"כן","end":"31.5.2027"}}]');
  perform public.import_sheet_rows('pay.xls', '[
    {"sheet":"שחקנים","kind":"player_pay","key":"1","roster":{"full_name":"אלף בדיקה","team":"נוער"},"data":{"paid":{"2026-08":1500.55,"2026-09":1500.55,"2026-10":0.01}}},
    {"sheet":"שחקנים","kind":"player_pay","key":"4","roster":{"full_name":"דלת בוגר","team":"בוגרים"},"data":{"paid":{"2026-07":12000,"2026-08":12000}}}]');
  perform public.contracts_build(); perform public.payments_build();
  select id into a from public.players where name_key = public.name_key('אלף בדיקה');
  perform public.payment_add(a, '2026-11-01', 123456, '2026-11-05', 'העברה');
  perform public.workbooks_ensure(v_proj);
end $$;
select jsonb_pretty(jsonb_agg(public.workbook_content(w) order by w.kind, w.name)) from public.workbooks w where w.project_id = (select id from public.projects where slug = 'hadera');
rollback;
