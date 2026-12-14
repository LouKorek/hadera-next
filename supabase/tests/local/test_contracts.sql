-- Contracts: one value per field, a person's decision survives a reload, every change is logged. Rolls back.
begin;
create or replace function pg_temp.ok(p_name text, p_cond boolean) returns void language plpgsql as $$
begin raise notice '% %', case when p_cond then 'PASS' else 'FAIL' end, p_name; end $$;
create or replace function pg_temp.as_user(p uuid) returns void language plpgsql as $$
begin perform set_config('request.jwt.claim.sub', coalesce(p::text, ''), true); end $$;
do $$
declare v_proj uuid; v_season uuid; v_owner uuid; v_coach uuid; v_a uuid; v_c uuid; v_res jsonb; v_n int; r record;
begin
  select id into v_proj from public.projects where slug = 'hadera';
  select id into v_season from public.seasons where project_id = v_proj and is_current;
  select d, approx into r from public.loose_date('31.5.2027'); perform pg_temp.ok('a full date is exact', r.d = '2027-05-31' and not r.approx);
  select d, approx into r from public.loose_date('5.28'); perform pg_temp.ok('"5.28" is the end of May 2028, approximate', r.d = '2028-05-31' and r.approx);
  select d, approx into r from public.loose_date('מאי 2027'); perform pg_temp.ok('a month name and a year', r.d = '2027-05-31' and r.approx);
  select d, approx into r from public.loose_date('2027'); perform pg_temp.ok('a bare year is the end of that season', r.d = '2027-06-30' and r.approx);
  select d, approx into r from public.loose_date('עד 15.6.2027'); perform pg_temp.ok('a date inside words', r.d = '2027-06-15' and not r.approx);
  select d, approx into r from public.loose_date('סוף עונה'); perform pg_temp.ok('words without a date give none', r.d is null);
  perform public.setup_owner('owner1', 'Owner One');
  select id into v_owner from public.profiles where username = 'owner1';
  perform pg_temp.as_user(v_owner);
  v_coach := (public.admin_create_user('coach1', 'Coach One', 'coach', null, (select array_agg(id) from public.departments))->>'id')::uuid;
  perform public.import_sheet_rows('lists.xls', '[
    {"sheet":"נוער","kind":"roster","key":"1","roster":{"full_name":"דוגמה ראשון","team":"נוער"},"data":{"monthly":"1500","pay_months":"10","season_cost":15000,"signed":"כן","has_contract":"כן","end":"5.28","terms":"פטור ממיסים"}},
    {"sheet":"נוער","kind":"roster","key":"2","roster":{"full_name":"דוגמה שני","team":"נוער"},"data":{"monthly":"0","season_cost":"0"}},
    {"sheet":"נוער","kind":"roster","key":"3","roster":{"full_name":"דוגמה שלישי","team":"נוער"},"data":{"signed":"עד 15.6.2027","has_contract":"לא","monthly":800}}]');
  perform public.import_sheet_rows('pay.xls', '[{"sheet":"שחקנים","kind":"player_pay","key":"1","roster":{"full_name":"ראשון דוגמה","team":"נוער"},"data":{"monthly":1750,"pay_months":10,"season_cost":17500}}]');
  perform public.files_register('[{"path":"חוזי שחקנים בוגרים/בוגר לדוגמה/טופס.pdf","size":300,"modified":"2026-12-01T10:00:00.000Z"}]');
  perform public.files_link_players();
  v_res := public.contracts_build();
  perform pg_temp.ok('contracts for those with pay, a mark or a file; none for a player with nothing', (v_res->>'contracts')::int = 3 and (select count(*) from public.contracts) = 3);
  select id into v_a from public.contracts c where player_id = (select id from public.players where name_key = public.name_key('דוגמה ראשון'));
  perform pg_temp.ok('money comes from the pay sheet when the sheets disagree', (select monthly_agorot from public.contracts where id = v_a) = 175000 and (select season_total_agorot from public.contracts where id = v_a) = 1750000);
  perform pg_temp.ok('the end date is read and marked approximate, the words are kept', (select ends_on = '2028-05-31' and ends_approx and ends_text = '5.28' and signed from public.contracts where id = v_a));
  perform pg_temp.ok('both sheets'' words are kept and the disagreement is counted', (select disagreements from public.contracts_list(v_season) where id = v_a) = 2 and (select count(*) from public.contract_claims where contract_id = v_a and field = 'monthly_agorot') = 2);
  perform pg_temp.ok('"עד 15.6.2027" means signed until that day', (select signed and ends_on = '2027-06-15' and not ends_approx and sheet_has_contract = false from public.contracts c join public.players p on p.id = c.player_id where p.name_key = public.name_key('דוגמה שלישי')));
  select c.id into v_c from public.contracts c join public.players p on p.id = c.player_id where p.name_key = public.name_key('בוגר לדוגמה');
  perform pg_temp.ok('a senior with files only has a contract that waits for its document to be read', (select origin = 'document' and monthly_agorot is null from public.contracts where id = v_c) and (select documents from public.contracts_list(v_season) where id = v_c) = 1);
  perform public.contract_update(v_a, '{"monthly_agorot":200000,"ends_on":"2028-06-30"}');
  perform pg_temp.ok('a decision is logged with who and what', (select count(*) from public.change_log where contract_id = v_a and source = 'manual' and changed_by = v_owner) = 3);
  v_res := public.contracts_build();
  perform pg_temp.ok('a reload does not undo a person''s decision', (select monthly_agorot = 200000 and ends_on = '2028-06-30' and not ends_approx from public.contracts where id = v_a) and (v_res->>'new')::int = 0);
  perform pg_temp.ok('fields nobody decided still follow the sheets', (select season_total_agorot from public.contracts where id = v_a) = 1750000);
  perform pg_temp.as_user(v_coach);
  select count(*) into v_n from public.contracts_list(v_season);
  perform pg_temp.ok('a coach gets no contracts from the list', v_n = 0);
  begin perform public.contract_update(v_a, '{"signed":false}'); perform pg_temp.ok('a coach cannot change a contract', false);
  exception when others then perform pg_temp.ok('a coach cannot change a contract', sqlerrm = 'err.not_allowed'); end;
  set local role authenticated;
  select count(*) into v_n from public.contracts; perform pg_temp.ok('a coach reads no contract rows', v_n = 0);
  select count(*) into v_n from public.change_log; perform pg_temp.ok('a coach reads no history', v_n = 0);
  reset role;
end $$;
rollback;
