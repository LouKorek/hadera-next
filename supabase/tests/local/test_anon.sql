-- Who can reach what: a signed-out caller reaches nothing but the invitation; a signed-in one keeps what his role gives. Rolls back.
begin;
create or replace function pg_temp.ok(p_name text, p_cond boolean) returns void language plpgsql as $$
begin raise notice '% %', case when p_cond then 'PASS' else 'FAIL' end, p_name; end $$;
-- runs one query as a database role (and, for a signed-in role, as a user) and says what came back, or that it was refused
create or replace function pg_temp.try_as(p_role text, p_user uuid, p_sql text) returns text language plpgsql as $$
declare v text;
begin
  perform set_config('request.jwt.claim.sub', coalesce(p_user::text, ''), true);
  execute format('set local role %I', p_role);
  begin
    execute p_sql into v;
  exception when insufficient_privilege then
    reset role; return 'DENIED';
  when others then
    reset role; return 'ERROR ' || sqlerrm;
  end;
  reset role; return coalesce(v, 'null');
end $$;
do $$
declare v_season uuid; v_owner uuid; v_coach uuid; v_txt text; v_n int; s text;
begin
  select id into v_season from public.seasons where is_current limit 1;
  perform public.setup_owner('owner1', 'Owner One');
  select id into v_owner from public.profiles where username = 'owner1';
  perform set_config('request.jwt.claim.sub', v_owner::text, true);
  v_coach := (public.admin_create_user('coach1', 'Coach One', 'coach', null, (select array_agg(id) from public.departments))->>'id')::uuid;
  perform public.import_sheet_rows('pay.xls', '[{"sheet":"שחקנים","kind":"player_pay","key":"1","roster":{"full_name":"ראשון דוגמה","team":"נוער"},
     "data":{"full_name":"ראשון דוגמה","monthly":1500,"pay_months":10,"season_cost":15000,"paid":{"2026-08":1500,"2026-09":"1,000"}}}]');
  perform public.contracts_build();
  perform public.payments_build();
  perform pg_temp.ok('there is real data to protect: a player, a contract, payments',
    (select count(*) from public.players) >= 1 and (select count(*) from public.contracts) >= 1 and (select count(*) from public.payments) = 2);

  -- the rights themselves
  select string_agg(p.proname, ',' order by p.proname) into v_txt from pg_proc p
   where p.pronamespace = 'public'::regnamespace and p.prokind = 'f' and has_function_privilege('anon', p.oid, 'execute');
  perform pg_temp.ok('a signed-out caller may call only the two invitation functions', v_txt = 'accept_invite,invite_info');
  select count(*) into v_n from pg_class c where c.relnamespace = 'public'::regnamespace and c.relkind in ('r', 'p', 'v', 'S')
     and (has_table_privilege('anon', c.oid, 'select') or (c.relkind <> 'S' and (has_table_privilege('anon', c.oid, 'insert') or has_table_privilege('anon', c.oid, 'update') or has_table_privilege('anon', c.oid, 'delete'))));
  perform pg_temp.ok('a signed-out caller has no right on any table or counter', v_n = 0);
  select count(*) into v_n from pg_proc p where p.pronamespace = 'public'::regnamespace and p.prokind = 'f'
     and not exists (select 1 from unnest(coalesce(p.proconfig, '{}')) c where c like 'search_path=%');
  perform pg_temp.ok('every function has a fixed search path', v_n = 0);
  select count(*) into v_n from pg_proc p where p.pronamespace = 'public'::regnamespace and p.prorettype = 'trigger'::regtype
     and has_function_privilege('authenticated', p.oid, 'execute');
  perform pg_temp.ok('trigger functions cannot be called by anyone', v_n = 0);
  perform pg_temp.ok('the lock itself and the inner helpers are closed to signed-in users',
    not has_function_privilege('authenticated', 'public.lock_api()', 'execute')
    and not has_function_privilege('authenticated', 'public.setup_owner(text,text)', 'execute')
    and not has_function_privilege('authenticated', 'public.payments_from_sheets_inner(uuid)', 'execute'));

  -- signed out
  perform pg_temp.ok('signed out: reading players is refused', pg_temp.try_as('anon', null, 'select count(*) from public.players') = 'DENIED');
  perform pg_temp.ok('signed out: reading contracts, payments and private details is refused',
    pg_temp.try_as('anon', null, 'select count(*) from public.contracts') = 'DENIED'
    and pg_temp.try_as('anon', null, 'select count(*) from public.payments') = 'DENIED'
    and pg_temp.try_as('anon', null, 'select count(*) from public.player_private') = 'DENIED'
    and pg_temp.try_as('anon', null, 'select count(*) from public.player_guardians') = 'DENIED');
  perform pg_temp.ok('signed out: the lists behind the screens are refused',
    pg_temp.try_as('anon', null, format('select count(*) from public.contracts_list(%L)', v_season)) = 'DENIED'
    and pg_temp.try_as('anon', null, format('select count(*) from public.payments_table(%L)', v_season)) = 'DENIED'
    and pg_temp.try_as('anon', null, format('select count(*) from public.squad_list(%L, null)', v_season)) = 'DENIED');
  perform pg_temp.ok('signed out: writing is refused',
    pg_temp.try_as('anon', null, 'select public.payments_build()') = 'DENIED'
    and pg_temp.try_as('anon', null, 'select public.player_set_name((select id from public.players limit 1), ''x'', ''y'')') = 'DENIED'
    and pg_temp.try_as('anon', null, 'insert into public.players (project_id, full_name) select id, ''x'' from public.projects limit 1 returning 1') = 'DENIED');
  perform pg_temp.ok('signed out: the invitation screen still works',
    pg_temp.try_as('anon', null, 'select public.invite_info(''no-such-token'')->>''state''') = 'unknown');

  -- signed in, through the real database role (row level security applies)
  perform pg_temp.ok('owner, signed in: sees players, contracts and payments',
    pg_temp.try_as('authenticated', v_owner, 'select count(*) from public.players')::int >= 1
    and pg_temp.try_as('authenticated', v_owner, 'select count(*) from public.contracts')::int >= 1
    and pg_temp.try_as('authenticated', v_owner, 'select count(*) from public.payments')::int = 2);
  perform pg_temp.ok('owner, signed in: the lists behind the screens answer',
    pg_temp.try_as('authenticated', v_owner, format('select count(*) from public.contracts_list(%L)', v_season))::int >= 1
    and pg_temp.try_as('authenticated', v_owner, format('select count(*) from public.payments_table(%L)', v_season))::int >= 1
    and pg_temp.try_as('authenticated', v_owner, format('select count(*) from public.squad_list(%L, null)', v_season))::int >= 1);
  perform pg_temp.ok('owner, signed in: his own access and profile load',
    pg_temp.try_as('authenticated', v_owner, 'select public.is_admin()') = 'true'
    and pg_temp.try_as('authenticated', v_owner, 'select count(*) from (select id, username, role from public.profiles) x')::int >= 1);
  s := pg_temp.try_as('authenticated', v_coach, 'select count(*) from public.contracts');
  perform pg_temp.ok('coach, signed in: no contracts, no payments, no private details',
    s = '0'
    and pg_temp.try_as('authenticated', v_coach, 'select count(*) from public.payments') = '0'
    and pg_temp.try_as('authenticated', v_coach, 'select count(*) from public.player_private') = '0'
    and pg_temp.try_as('authenticated', v_coach, 'select count(*) from public.player_guardians') = '0');
  s := pg_temp.try_as('authenticated', v_coach, format('select count(*) from public.payments_table(%L)', v_season));
  perform pg_temp.ok('coach, signed in: the payments list gives him nothing', s = '0' or s like 'ERROR err.%');
  s := pg_temp.try_as('authenticated', v_coach, 'select public.payments_build()');
  perform pg_temp.ok('coach, signed in: cannot rebuild payments', s like 'ERROR err.%');
end $$;
rollback;
