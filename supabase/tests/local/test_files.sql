-- Files: the index, what needs sending, whose contract it is, who may see. Rolls back.
begin;
create or replace function pg_temp.ok(p_name text, p_cond boolean) returns void language plpgsql as $$
begin raise notice '% %', case when p_cond then 'PASS' else 'FAIL' end, p_name; end $$;
create or replace function pg_temp.as_user(p uuid) returns void language plpgsql as $$
begin perform set_config('request.jwt.claim.sub', coalesce(p::text, ''), true); end $$;
do $$
declare v_proj uuid; v_season uuid; v_owner uuid; v_coach uuid; v_fin uuid; v_res jsonb; v_id uuid; v_n int; v_p uuid; v_list jsonb;
begin
  select id into v_proj from public.projects where slug = 'hadera';
  select id into v_season from public.seasons where project_id = v_proj and is_current;
  perform public.setup_owner('owner1', 'Owner One');
  select id into v_owner from public.profiles where username = 'owner1';
  perform pg_temp.as_user(v_owner);
  v_coach := (public.admin_create_user('coach1', 'Coach One', 'coach')->>'id')::uuid;
  v_fin := (public.admin_create_user('fin1', 'Fin One', 'finance')->>'id')::uuid;
  v_p := public.import_roster_row(v_proj, v_season, '{"full_name":"דוגמה ראשון","team":"נוער"}');
  v_list := '[{"path":"רשימות.xls","size":100,"modified":"2026-12-01T10:00:00.000Z"},
    {"path":"חוזי נוער/ראשון דוגמה/הסכם.pdf","size":200,"modified":"2026-12-01T10:00:00.000Z"},
    {"path":"חוזי נוער/הסכם ראשון דוגמה קטין/הסכם.pdf","size":210,"modified":"2026-12-01T10:00:00.000Z"},
    {"path":"חוזי נוער/לא ידוע/הסכם.pdf","size":200,"modified":"2026-12-01T10:00:00.000Z"},
    {"path":"חוזי שחקנים בוגרים/בוגר לדוגמה/טופס.pdf","size":300,"modified":"2026-12-01T10:00:00.000Z"},
    {"path":"חוזי שחקנים בוגרים/עזב לדוגמה - נגרע/טופס.pdf","size":300,"modified":"2026-12-01T10:00:00.000Z"}]';
  v_res := public.files_register(v_list);
  perform pg_temp.ok('a first list: six files, all to send', jsonb_array_length(v_res->'files') = 6 and (select bool_and((x->>'upload')::boolean) from jsonb_array_elements(v_res->'files') x));
  perform pg_temp.ok('kinds: a sheet and five contracts', (select count(*) from public.files where kind = 'sheet') = 1 and (select count(*) from public.files where kind = 'contract') = 5);
  perform pg_temp.ok('the store path has plain letters only', (select bool_and(storage_path ~ '^[a-f0-9-]+/[a-f0-9-]+\.[a-z]+$') from public.files));
  for v_id in select id from public.files loop perform public.files_uploaded(v_id); end loop;
  v_res := public.files_register(v_list);
  perform pg_temp.ok('the same list again: nothing to send, no new rows', (select bool_and(not (x->>'upload')::boolean) from jsonb_array_elements(v_res->'files') x) and (select count(*) from public.files) = 6);
  v_res := public.files_register('[{"path":"רשימות.xls","size":150,"modified":"2026-12-05T10:00:00.000Z"}]');
  perform pg_temp.ok('a changed file is sent again', (v_res->'files'->0->>'upload')::boolean and (select files_changed from public.sync_runs where id = (v_res->>'run_id')::uuid) = 1);
  v_res := public.files_link_players();
  perform pg_temp.ok('contracts find their players: two folders of a known player, two seniors made, one unknown', (v_res->>'linked')::int = 4 and (v_res->>'made')::int = 2 and (v_res->>'unknown')::int = 1);
  perform pg_temp.ok('the known player got his contract', (select player_id from public.files where path like '%/ראשון דוגמה/%') = v_p);
  perform pg_temp.ok('a folder with extra words around the name is still his, and its spelling is kept', (select player_id from public.files where path like '%קטין/%') = v_p and exists (select 1 from public.player_aliases where player_id = v_p));
  perform pg_temp.ok('a senior made from a folder is in the senior squad', (select count(*) from public.team_players tp join public.teams t on t.id = tp.team_id where t.name = 'בוגרים') = 2);
  perform pg_temp.ok('"נגרע" is not part of the name and marks him as released', exists (select 1 from public.players p join public.team_players tp on tp.player_id = p.id where p.full_name = 'עזב לדוגמה' and tp.status = 'released'));
  perform pg_temp.ok('the unknown folder waits for a person', (select count(*) from public.unmatched_names) = 1);
  v_res := public.files_link_players();
  perform pg_temp.ok('linking again changes nothing', (v_res->>'linked')::int = 0 and (v_res->>'made')::int = 0 and (select count(*) from public.players) = 3);
  perform public.sync_run_finish((select id from public.sync_runs order by started_at limit 1), '{"files_uploaded":5,"rows_read":10}');
  perform pg_temp.ok('the load is recorded', (select last_manual_at from public.sync_state where project_id = v_proj) is not null and (select count(*) from public.sync_runs where finished_at is not null) = 1);

  perform pg_temp.as_user(v_coach);
  begin perform public.files_register('[]'); perform pg_temp.ok('a coach cannot load files', false);
  exception when others then perform pg_temp.ok('a coach cannot load files', sqlerrm = 'err.admin_only'); end;
  set local role authenticated;
  select count(*) into v_n from public.files;
  perform pg_temp.ok('a coach sees no files', v_n = 0);
  select count(*) into v_n from public.sync_runs;
  perform pg_temp.ok('a coach sees no loads', v_n = 0);
  reset role;
  perform pg_temp.as_user(v_fin);
  set local role authenticated;
  select count(*) into v_n from public.files;
  perform pg_temp.ok('finance sees the documents', v_n = 6);
  reset role;
end $$;
rollback;
