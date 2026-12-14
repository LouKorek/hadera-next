-- Audit fixes, private data stored where it should not be (findings 3, 4, 12 / brief section B). Invented values only;
-- the test prints no value, only PASS/FAIL. Rolls back.
--  6. sheet_rows keep no identity number, bank detail or unmapped column, and a key that is an identity number is a
--     hash; the clean-up of existing rows is exact, idempotent, counted in audit_log (counts only), and the next import
--     of the same file updates the same rows (no duplicates; contracts and payments unchanged).
--  7. doc_clean blanks numbers written with spaces or dashes and keeps sums, dates, years, percentages, minutes and
--     section numbers (a table of strings, both directions); existing readings and clauses are cleaned.
begin;
create or replace function pg_temp.ok(p_name text, p_cond boolean) returns void language plpgsql as $$
begin raise notice '% %', case when coalesce(p_cond, false) then 'PASS' else 'FAIL' end, p_name; end $$;
create or replace function net.http_post(url text, body jsonb default '{}', params jsonb default '{}', headers jsonb default '{}', timeout_milliseconds int default 1000)
returns bigint language sql as $$ select 1::bigint $$;
create temp table cases (s text, want text);
insert into cases values
  ('054 712 3456', '•••'),
  ('123-456-789', '•••'),
  ('12 345 678 9', '•••'),
  ('054-7123456', '•••'),
  ('+972 54 712 3456', '•••'),
  ('03-1234567', '•••'),
  ('ת"ז 012345678', 'ת"ז •••'),
  ('חשבון 12-345-678901', 'חשבון •••'),
  ('טלפון ההורה: 052-123-4567 בערב', 'טלפון ההורה: ••• בערב'),
  ('ת.ז. 0 1 2 3 4 5 6 7 8', 'ת.ז. •••'),
  ('1500000', '•••'),
  ('1,500,000 ₪', '1,500,000 ₪'),
  ('₪ 1 500 000', '₪ 1 500 000'),
  ('1 500 000 ש"ח', '1 500 000 ש"ח'),
  ('150,000', '150,000'),
  ('15000 ₪', '15000 ₪'),
  ('2,500 ש״ח לחודש', '2,500 ש״ח לחודש'),
  ('12.05.2026', '12.05.2026'),
  ('2026-09-01', '2026-09-01'),
  ('1.9.2026 054-7123456', '1.9.2026 •••'),
  ('12-05-2026', '12-05-2026'),
  ('עונות 2026-2027', 'עונות 2026-2027'),
  ('ב2026-2027', 'ב2026-2027'),
  ('2026/27', '2026/27'),
  ('50%', '50%'),
  ('12.5% מהתמורה', '12.5% מהתמורה'),
  ('1,800 דקות', '1,800 דקות'),
  ('סעיף 5.3.1', 'סעיף 5.3.1'),
  ('סעיפים 4-7', 'סעיפים 4-7'),
  ('שנת 2026 12 חודשים', 'שנת 2026 12 חודשים'),
  ('מספר רישום 900001', 'מספר רישום 900001'),
  ('8f1e2c3d-1234-5678-9abc-def012345678', '8f1e2c3d-1234-5678-9abc-def012345678');
-- what the contracts and payments say, as one fingerprint (no private value in it)
create or replace function pg_temp.money() returns text language sql as $$
  select md5(coalesce((select string_agg(format('%s|%s|%s|%s|%s|%s|%s', player_id, season_id, monthly_agorot, pay_months, season_total_agorot, signed, ends_on), ',' order by player_id, season_id) from public.contracts), '')
          || coalesce((select string_agg(format('%s|%s|%s|%s', player_id, month, amount_agorot, source), ',' order by player_id, month, source, amount_agorot) from public.payments), '')) $$;

do $$
declare v_proj uuid; v_owner uuid; v_bad text; v_n int; v_before text; v_rows int; v_res jsonb; v_audit int; v_keys text; a uuid; v_fa uuid; v_data text; v_money text;
  v_file jsonb := '[
    {"sheet":"נוער","kind":"roster","key":"000000018","roster":{"full_name":"אלף בדיקה","team":"נוער","id_number":"000000018"},"data":{"full_name":"אלף בדיקה","monthly":"1500","pay_months":"10","signed":"כן","end":"31.5.2027","id_number":"000000018","bank":"10","branch":"123","account":"456789","account_holder":"הורה בדיקה","other":{"הערה":"טלפון"}}},
    {"sheet":"נוער","kind":"roster","key":"000000018#2","roster":{"full_name":"אלף בדיקה","team":"נוער","id_number":"000000018"},"data":{"full_name":"אלף בדיקה","monthly":"1500","pay_months":"10"}},
    {"sheet":"נוער","kind":"roster","key":"בדיקה בית","roster":{"full_name":"בית בדיקה","team":"נוער"},"data":{"full_name":"בית בדיקה","monthly":"1000","pay_months":"9.5"}},
    {"sheet":"שחקנים","kind":"player_pay","key":"000000026","roster":{"full_name":"גימל בדיקה","team":"נערים א על","id_number":"000000026"},"data":{"full_name":"גימל בדיקה","monthly":"800","pay_months":"8","id_number":"000000026","paid":{"2026-08":800,"2026-09":800}}}]';
begin
  -- ───────── 7. the table of strings ─────────
  select string_agg(format('[%s] -> [%s]', c.s, public.doc_clean_text(c.s)), '; ') into v_bad from cases c where public.doc_clean_text(c.s) is distinct from c.want;
  perform pg_temp.ok(format('7: doc_clean_text gives the expected text for all %s strings (numbers blanked, sums/dates/years/percents/minutes/sections kept) %s',
    (select count(*) from cases), coalesce(v_bad, '')), v_bad is null and (select count(*) from cases) >= 25);
  perform pg_temp.ok('7: doc_clean cleans the strings inside an object and drops the personal keys, numbers stay numbers',
    public.doc_clean('{"notes":"אבא 054 712 3456","sum":1500000,"inner":[{"t":"ת.ז 12-345-678-9"}],"phone":"x","signatures":{"parents":false}}'::jsonb)
      = '{"notes":"אבא •••","sum":1500000,"inner":[{"t":"ת.ז •••"}],"signatures":{"parents":false}}'::jsonb);
  perform pg_temp.ok('7: cleaning is stable (a cleaned text cleaned again is the same)', not exists (select 1 from cases where public.doc_clean_text(public.doc_clean_text(s)) <> public.doc_clean_text(s)));

  -- ───────── 6. a new import keeps nothing private in sheet_rows ─────────
  select id into v_proj from public.projects where slug = 'hadera';
  perform public.setup_owner('owner1', 'Owner One');
  select id into v_owner from public.profiles where username = 'owner1';
  perform set_config('request.jwt.claim.sub', v_owner::text, true);
  perform public.import_sheet_rows('lists.xls', v_file);
  perform pg_temp.ok('6: import: no identity number, bank detail or unmapped column in any row''s data',
    not exists (select 1 from public.sheet_rows where data ?| array['id_number', 'bank', 'branch', 'account', 'account_holder', 'other'])
    and not exists (select 1 from public.sheet_rows where data::text like '%456789%' or data::text like '%000000018%'));
  perform pg_temp.ok('6: import: an identity-number key is kept as a hash (the repeated row keeps its #2), a name key as it is',
    (select count(*) from public.sheet_rows where row_key like 'h:%') = 3 and exists (select 1 from public.sheet_rows where row_key like 'h:%#2')
    and exists (select 1 from public.sheet_rows where row_key = 'בדיקה בית') and not exists (select 1 from public.sheet_rows where row_key ~ '[0-9]{9}' and row_key not like 'h:%'));
  perform pg_temp.ok('6: import: the identity number still reaches player_private (through the roster part)',
    (select count(*) from public.player_private where id_number in ('000000018', '000000026')) = 2);
  perform public.contracts_build(); perform public.payments_build();
  v_money := pg_temp.money();
  perform pg_temp.ok('6: contracts and payments are built from the rows as before', (select count(*) from public.contracts) = 3 and (select count(*) from public.payments) = 2);

  -- ───────── 6. existing rows, as the old import left them: plain number keys and private keys in data ─────────
  delete from public.sheet_rows;
  insert into public.sheet_rows (project_id, file_path, sheet, row_key, player_id, kind, data)
  select v_proj, 'lists.xls', r->>'sheet', r->>'key', (select id from public.players where name_key = public.name_key(r->'roster'->>'full_name')), r->>'kind', r->'data'
    from jsonb_array_elements(v_file) r;
  -- and one row already imported again by the new code (its hashed twin)
  insert into public.sheet_rows (project_id, file_path, sheet, row_key, player_id, kind, data)
  select v_proj, 'other.xls', 'גיליון', '000000018', null::uuid, 'roster', '{"id_number":"000000018"}'::jsonb
  union all select v_proj, 'other.xls', 'גיליון', public.sheet_row_key(v_proj, '000000018'), null, 'roster', '{"monthly":"1"}'::jsonb;
  select md5(string_agg(format('%s|%s|%s|%s|%s', file_path, sheet, player_id, kind, public.sheet_row_data(data)), ',' order by file_path, sheet, kind, player_id, public.sheet_row_data(data)::text))
    into v_before from public.sheet_rows where not (file_path = 'other.xls');
  select count(*) into v_audit from public.audit_log where action = 'audit_fix.private_data';
  v_res := public.audit_fix_private_data();
  perform pg_temp.ok('6: clean-up: the counts are right (3 rows cleaned or re-keyed, 1 old row whose hashed twin exists removed)',
    (v_res->v_proj::text->>'sheet_rows_cleaned')::int = 3 and (v_res->v_proj::text->>'sheet_rows_twins_removed')::int = 1);
  perform pg_temp.ok('6: clean-up: no private key and no plain identity-number key is left',
    not exists (select 1 from public.sheet_rows where data ?| array['id_number', 'bank', 'branch', 'account', 'account_holder', 'other'])
    and not exists (select 1 from public.sheet_rows where row_key ~ '^[0-9]+(#[0-9]+)?$'));
  perform pg_temp.ok('6: clean-up: nothing else in the rows changed (file, sheet, player, kind and the rest of the data)',
    v_before = (select md5(string_agg(format('%s|%s|%s|%s|%s', file_path, sheet, player_id, kind, data), ',' order by file_path, sheet, kind, player_id, data::text))
                  from public.sheet_rows where not (file_path = 'other.xls')));
  perform pg_temp.ok('6: clean-up: the hashed twin is the one kept', (select data from public.sheet_rows where file_path = 'other.xls') = '{"monthly":"1"}'::jsonb
    and (select count(*) from public.sheet_rows where file_path = 'other.xls') = 1);
  perform pg_temp.ok('6: clean-up: one audit line, counts only (no value)', (select count(*) from public.audit_log where action = 'audit_fix.private_data') = v_audit + 1
    and not exists (select 1 from public.audit_log l, jsonb_each(l.detail) e where l.action = 'audit_fix.private_data' and jsonb_typeof(e.value) <> 'number'));
  v_res := public.audit_fix_private_data();
  perform pg_temp.ok('6: clean-up again: nothing to do, no new audit line', (v_res->v_proj::text->>'sheet_rows_cleaned')::int = 0
    and (v_res->v_proj::text->>'sheet_rows_twins_removed')::int = 0 and (select count(*) from public.audit_log where action = 'audit_fix.private_data') = v_audit + 1);
  select count(*) into v_rows from public.sheet_rows where file_path = 'lists.xls';
  perform public.import_sheet_rows('lists.xls', v_file);
  perform pg_temp.ok('6: the same file imported again updates the same rows: same count, no duplicates',
    (select count(*) from public.sheet_rows where file_path = 'lists.xls') = v_rows and v_rows = 4
    and not exists (select 1 from public.sheet_rows group by project_id, file_path, sheet, row_key having count(*) > 1));
  perform public.contracts_build(); perform public.payments_build();
  perform pg_temp.ok('6: contracts and payments are unchanged by the clean-up and the new import', pg_temp.money() = v_money);

  -- ───────── 7. existing readings and clauses ─────────
  select id into a from public.players where name_key = public.name_key('אלף בדיקה');
  perform public.files_register('[{"path":"חוזי נוער/אלף בדיקה/חוזה אלף.pdf","size":200,"modified":"2026-12-01T10:00:00.000Z"}]');
  perform public.files_link_players();
  select id into v_fa from public.files where name = 'חוזה אלף.pdf';
  insert into public.doc_reads (project_id, file_id, status, facts)
  values (v_proj, v_fa, 'done', '{"doc_kind":"minor","notes":"אבא 054 712 3456, ת.ז 12-345-678-9, נחתם 12.05.2026, 1,500 ₪ לחודש","pay":{"monthly":1500,"months":10},"until":"2027-05-31"}');
  insert into public.contract_clauses (project_id, contract_id, player_id, kind, "text", source, status, amount_agorot)
  select v_proj, c.id, a, 'release', 'שחרור תמורת 250,000 ₪; טלפון 052-123-4567', 'manual', 'open', 25000000 from public.contracts c where c.player_id = a limit 1;
  insert into public.contract_clauses (project_id, contract_id, player_id, kind, "text", source, status)
  select v_proj, c.id, a, 'bonus', 'בונוס של 5,000 ₪ על 1,800 דקות לפי סעיף 5.3.1 בעונת 2026-2027', 'manual', 'open' from public.contracts c where c.player_id = a limit 1;
  select count(*) into v_audit from public.audit_log where action = 'audit_fix.private_data';
  v_res := public.audit_fix_private_data();
  perform pg_temp.ok('7: clean-up: one reading and one clause cleaned (the other clause has nothing to blank)',
    (v_res->v_proj::text->>'doc_reads_cleaned')::int = 1 and (v_res->v_proj::text->>'clauses_cleaned')::int = 1);
  perform pg_temp.ok('7: clean-up: the reading''s numbers, dates and sums stay, the phone and identity number are blanked',
    (select facts from public.doc_reads where file_id = v_fa) = '{"doc_kind":"minor","notes":"אבא •••, ת.ז •••, נחתם 12.05.2026, 1,500 ₪ לחודש","pay":{"monthly":1500,"months":10},"until":"2027-05-31"}'::jsonb);
  perform pg_temp.ok('7: clean-up: the clause''s phone is blanked, its sum (text and agorot) kept; the other clause untouched',
    (select "text" from public.contract_clauses where kind = 'release') = 'שחרור תמורת 250,000 ₪; טלפון •••'
    and (select amount_agorot from public.contract_clauses where kind = 'release') = 25000000
    and (select "text" from public.contract_clauses where kind = 'bonus') = 'בונוס של 5,000 ₪ על 1,800 דקות לפי סעיף 5.3.1 בעונת 2026-2027');
  perform pg_temp.ok('7: clean-up: one audit line, counts only', (select count(*) from public.audit_log where action = 'audit_fix.private_data') = v_audit + 1);
  v_res := public.audit_fix_private_data();
  perform pg_temp.ok('7: clean-up again: nothing to do', (v_res->v_proj::text->>'doc_reads_cleaned')::int = 0 and (v_res->v_proj::text->>'clauses_cleaned')::int = 0);
  perform pg_temp.ok('7: contracts and payments unchanged by all of it', pg_temp.money() = v_money);
end $$;
rollback;
