-- Payments (0007): owed from the contract, paid from the sheet and from people. Rolls back.
begin;
create or replace function pg_temp.ok(p_name text, p_cond boolean) returns void language plpgsql as $$
begin raise notice '% %', case when p_cond then 'PASS' else 'FAIL' end, p_name; end $$;
create or replace function pg_temp.as_user(p uuid) returns void language plpgsql as $$
begin perform set_config('request.jwt.claim.sub', coalesce(p::text, ''), true); end $$;
do $$
declare v_proj uuid; v_season uuid; v_owner uuid; v_coach uuid; v_p uuid; v_res jsonb; v_id uuid; v_err text; v_n int; v_cnt int; v_min date; v_max date; v_sum bigint; v_due date; t record;
begin
  select id into v_proj from public.projects where slug = 'hadera';
  select id into v_season from public.seasons where project_id = v_proj and is_current;
  select count(*), min(month), max(month), sum(due_agorot), min(due_on) into v_cnt, v_min, v_max, v_sum, v_due from public.contract_months('2026-07-01', null, 150000, 10);
  perform pg_temp.ok('ten months from August to May, the first due on 9 September', v_cnt = 10 and v_min = '2026-08-01' and v_max = '2027-05-01' and v_sum = 1500000 and v_due = '2026-09-09');
  select count(*), sum(due_agorot) into v_cnt, v_sum from public.contract_months('2026-07-01', null, 100000, 9.5);
  perform pg_temp.ok('half a month at the end is half a payment', v_cnt = 10 and v_sum = 950000);
  select count(*), min(month) into v_cnt, v_min from public.contract_months('2026-07-01', '2026-11-15', 100000, 7);
  perform pg_temp.ok('a contract that starts in November pays from November', v_cnt = 7 and v_min = '2026-11-01');
  perform pg_temp.ok('no monthly sum, no months', (select count(*) from public.contract_months('2026-07-01', null, 0, 10)) = 0);
  perform public.setup_owner('owner1', 'Owner One');
  select id into v_owner from public.profiles where username = 'owner1';
  perform pg_temp.as_user(v_owner);
  v_coach := (public.admin_create_user('coach1', 'Coach One', 'coach', null, (select array_agg(id) from public.departments))->>'id')::uuid;
  perform public.import_sheet_rows('pay.xls', '[{"sheet":"שחקנים","kind":"player_pay","key":"1","roster":{"full_name":"ראשון דוגמה","team":"נוער"},
     "data":{"full_name":"ראשון דוגמה","monthly":1500,"pay_months":10,"season_cost":15000,"paid":{"2026-08":1500,"2026-09":"1,000","2026-10":"כותרת","2030-01":900}}}]');
  perform public.contracts_build();
  v_res := public.payments_build();
  select id into v_p from public.players where name_key = public.name_key('ראשון דוגמה');
  perform pg_temp.ok('the sheet marks become payments: two real months, words and a month outside the season are left out', (v_res->>'payments')::int = 2);
  select * into t from public.payments_table(v_season) where player_id = v_p;
  perform pg_temp.ok('owed for the season and paid so far', t.season_due_agorot = 1500000 and t.paid_agorot = 250000 and jsonb_array_length(t.months) = 10);
  v_id := public.payment_add(v_p, '2026-09-20', 150000, '2026-10-05', 'השלמה');
  select * into t from public.payments_table(v_season) where player_id = v_p;
  perform pg_temp.ok('a recorded payment is the truth of its month; the sheet figure stays beside it', t.paid_agorot = 300000 and (t.months->1->>'sheet')::bigint = 100000 and (t.months->1->>'manual')::bigint = 150000);
  v_res := public.payments_build();
  perform pg_temp.ok('loading the sheets again does not touch what a person recorded', (select count(*) from public.payments where source = 'manual') = 1 and (select count(*) from public.payments where source = 'sheet') = 2);
  perform public.payment_delete(v_id);
  perform pg_temp.ok('a recorded payment can be removed, and the month goes back to the sheet', (select paid_agorot from public.payments_table(v_season) where player_id = v_p) = 250000);
  begin perform public.payment_add(v_p, '2031-01-01', 100, null, null); v_err := null; exception when others then v_err := sqlerrm; end;
  perform pg_temp.ok('a month outside every season is refused', v_err = 'err.month_outside_season');
  perform pg_temp.as_user(v_coach);
  begin perform public.payment_add(v_p, '2026-09-01', 100, null, null); v_err := null; exception when others then v_err := sqlerrm; end;
  perform pg_temp.ok('a coach cannot record a payment', v_err = 'err.not_allowed');
  perform pg_temp.ok('a coach sees no payments', (select count(*) from public.payments_table(v_season)) = 0);
end $$;
rollback;
