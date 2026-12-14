-- The automatic SharePoint sync switched on and off from the Sync screen (stage 9b): sync_settings_set takes "auto",
-- sync_status shows it, the clock follows it. Rolls back.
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

do $$
declare v_proj uuid; v_owner uuid; v_admin uuid; v_fin uuid; v jsonb; s text; v_audit int;
begin
  select id into v_proj from public.projects where slug = 'hadera';
  perform public.setup_owner('owner1', 'Owner One');
  select id into v_owner from public.profiles where username = 'owner1';
  perform pg_temp.as_user(v_owner);
  v_admin := (public.admin_create_user('admin1', 'Admin One', 'admin')->>'id')::uuid;
  v_fin := (public.admin_create_user('fin1', 'Finance One', 'finance')->>'id')::uuid;
  update public.system_config set value = 'off' where key = 'sync_auto';

  v := public.sync_status();
  perform pg_temp.ok('the screen shows the clock as paused while it is off', (v->'settings'->>'auto')::boolean = false and v->'settings'->>'every_minutes' = '15');
  select count(*) into v_audit from public.audit_log where action = 'sync.settings';
  v := public.sync_settings_set('{"auto": true}');
  perform pg_temp.ok('the owner switches it on: the setting and the answer say so', (v->>'auto')::boolean and (select value from public.system_config where key = 'sync_auto') = 'on');
  perform pg_temp.ok('the screen shows it on', (public.sync_status()->'settings'->>'auto')::boolean);
  perform pg_temp.ok('the clock is no longer held back by the switch', public.sync_tick_inner(v_proj) <> 'off');
  perform pg_temp.ok('the change is in the audit log', (select count(*) from public.audit_log where action = 'sync.settings') = v_audit + 1
    and (select detail->>'auto' from public.audit_log where action = 'sync.settings' order by id desc limit 1) = 'true');
  update public.sync_runs set status = 'ok', finished_at = now() where project_id = v_proj and status = 'running';
  perform pg_temp.as_user(v_admin);
  v := public.sync_settings_set('{"auto": false, "every_minutes": 20}');
  perform pg_temp.ok('an admin pauses it, together with another setting', not (v->>'auto')::boolean and (v->>'every_minutes')::int = 20
    and (select value from public.system_config where key = 'sync_auto') = 'off');
  perform pg_temp.ok('paused: the clock starts nothing', public.sync_tick_inner(v_proj) = 'off');
  s := pg_temp.try_as('authenticated', v_admin, $q$select public.sync_settings_set('{"auto": "yes"}')::text$q$);
  perform pg_temp.ok('only true or false: a word is refused', s = 'ERROR err.sync_auto_invalid' and (select value from public.system_config where key = 'sync_auto') = 'off');
  s := pg_temp.try_as('authenticated', v_admin, $q$select public.sync_settings_set('{"auto": 1}')::text$q$);
  perform pg_temp.ok('... and so is a number', s = 'ERROR err.sync_auto_invalid');
  s := pg_temp.try_as('authenticated', v_fin, $q$select public.sync_settings_set('{"auto": true}')::text$q$);
  perform pg_temp.ok('finance cannot switch it', s = 'ERROR err.admin_only' and (select value from public.system_config where key = 'sync_auto') = 'off');
  s := pg_temp.try_as('authenticated', v_fin, $q$select public.sync_status()::text$q$);
  perform pg_temp.ok('finance does not see the Sync screen at all', s = 'ERROR err.not_allowed');
  perform pg_temp.ok('signed out: neither', pg_temp.try_as('anon', null, $q$select public.sync_settings_set('{"auto": true}')::text$q$) = 'DENIED');
  perform pg_temp.ok('the settings helper stays closed to signed-in users', not has_function_privilege('authenticated', 'public.sync_settings_get()', 'execute'));
end $$;
rollback;
