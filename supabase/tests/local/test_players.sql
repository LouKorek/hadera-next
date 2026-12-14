-- Players: one row per player across spellings, private data closed, scope by team. Rolls back.
begin;
create or replace function pg_temp.ok(p_name text, p_cond boolean) returns void language plpgsql as $$
begin raise notice '% %', case when p_cond then 'PASS' else 'FAIL' end, p_name; end $$;
create or replace function pg_temp.as_user(p uuid) returns void language plpgsql as $$
begin perform set_config('request.jwt.claim.sub', coalesce(p::text, ''), true); end $$;
do $$
declare v_proj uuid; v_season uuid; v_owner uuid; v_a uuid; v_b uuid; v_c uuid; v_coach uuid; v_fin uuid; v_team uuid; v_n int; v_res jsonb;
begin
  select id into v_proj from public.projects where slug = 'hadera';
  select id into v_season from public.seasons where project_id = v_proj and is_current;
  perform pg_temp.ok('name key ignores word order, dashes and final letters', public.name_key('אבו-רוקן עומרי') = public.name_key('עומרי אבו רוקן') and public.name_key('שלום') = public.name_key('שלומ'));
  v_a := public.import_roster_row(v_proj, v_season, '{"full_name":"דוגמה ראשון","id_number":"000000018","birth_date":"2009-03-01","ifa_player_no":"900001","team":"נוער","minutes_target":"0.55","years_at_club":"3"}');
  v_b := public.import_roster_row(v_proj, v_season, '{"full_name":"ראשון דוגמה","id_number":"000000018","team":"נוער"}');
  perform pg_temp.ok('the same identity number is the same player, whatever the spelling', v_a = v_b);
  v_b := public.import_roster_row(v_proj, v_season, '{"full_name":"דוגמא ראשון","id_number":"000000018","team":"נוער"}');
  perform pg_temp.ok('the same identity number with another spelling is still him, and the spelling is kept', v_b = v_a and exists (select 1 from public.player_aliases where player_id = v_a));
  perform pg_temp.ok('the same name with another identity number is another player', public.import_roster_row(v_proj, v_season, '{"full_name":"דוגמה ראשון","id_number":"000000026","team":"נערים ב על"}') <> v_a);
  delete from public.players where id in (select player_id from public.player_private where id_number = '000000026');
  v_c := public.import_roster_row(v_proj, v_season, '{"full_name":"דוגמה שני","team":"נערים א על","status":"loan_in","loan_club":"מועדון אחר"}');
  perform pg_temp.ok('a row without numbers makes a player by name', v_c is not null and v_c <> v_a);
  perform pg_temp.ok('the same name again does not make a second player', public.import_roster_row(v_proj, v_season, '{"full_name":"שני דוגמה","team":"נערים א על"}') = v_c);
  select count(*) into v_n from public.team_players where season_id = v_season;
  perform pg_temp.ok('two players, two squad rows', v_n = 2);

  perform public.setup_owner('owner1', 'Owner One');
  select id into v_owner from public.profiles where username = 'owner1';
  perform pg_temp.as_user(v_owner);
  select id into v_team from public.teams where name = 'נוער';
  v_coach := (public.admin_create_user('coach1', 'Coach One', 'coach', null, '{}', array[v_team])->>'id')::uuid;
  v_fin := (public.admin_create_user('fin1', 'Fin One', 'finance')->>'id')::uuid;
  select count(*) into v_n from public.squad_list(v_season);
  perform pg_temp.ok('the owner sees the whole squad list', v_n = 2);

  perform pg_temp.as_user(v_coach);
  select count(*) into v_n from public.squad_list(v_season);
  perform pg_temp.ok('a coach sees only the squad of his team', v_n = 1);
  set local role authenticated;
  select count(*) into v_n from public.players;
  perform pg_temp.ok('a coach reads only the players of his team', v_n = 1);
  select count(*) into v_n from public.player_private;
  perform pg_temp.ok('identity numbers are closed to a coach', v_n = 0);
  reset role;
  begin perform public.import_sheet_rows('x.xls', '[]'); perform pg_temp.ok('a coach cannot load a file', false);
  exception when others then perform pg_temp.ok('a coach cannot load a file', sqlerrm = 'err.admin_only'); end;
  perform pg_temp.as_user(v_owner);
  v_res := public.import_sheet_rows('x.xls', '[{"sheet":"s","kind":"roster","key":"000000018","roster":{"full_name":"דוגמה ראשון","id_number":"000000018","team":"נוער"},"data":{"monthly":1}},{"sheet":"s","kind":"staff_pay","key":"a b","roster":null,"data":{"role":"מאמן"}}]');
  perform pg_temp.ok('an admin loads a file: rows kept, players found', (v_res->>'rows')::int = 2
    and (select player_id from public.sheet_rows where row_key = public.sheet_row_key(v_proj, '000000018')) = v_a and (select count(*) from public.players) = 2);
  perform pg_temp.as_user(v_coach);
  set local role authenticated;
  select count(*) into v_n from public.sheet_rows;
  perform pg_temp.ok('what the sheets said about pay is closed to a coach', v_n = 0);
  reset role;

  perform pg_temp.as_user(v_fin);
  set local role authenticated;
  select count(*) into v_n from public.player_private;
  perform pg_temp.ok('finance reads identity numbers (decision 13.12.2026)', v_n = 1);
  select count(*) into v_n from public.players;
  perform pg_temp.ok('finance reads every player', v_n = 2);
  reset role;
end $$;
rollback;
