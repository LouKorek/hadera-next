-- Accounts, invites, roles and who reads what. Runs in one transaction and rolls back; prints one line per case.
begin;
create or replace function pg_temp.ok(p_name text, p_cond boolean) returns void language plpgsql as $$
begin raise notice '% %', case when p_cond then 'PASS' else 'FAIL' end, p_name; end $$;
create or replace function pg_temp.as_user(p uuid) returns void language plpgsql as $$
begin perform set_config('request.jwt.claim.sub', coalesce(p::text, ''), true); end $$;
do $$
declare v_token text; v_owner uuid; v_fin jsonb; v_fin_id uuid; v_n int; v_err text;
begin
  v_token := public.setup_owner('loukorek', 'Lou Korek');
  select id into v_owner from public.profiles where username = 'loukorek';
  perform pg_temp.ok('owner account is made active, in the club', (select role = 'owner' and status = 'active' and project_id is not null from public.profiles where id = v_owner));
  perform pg_temp.ok('invite link names the user before sign-in', (public.invite_info(v_token)->>'username') = 'loukorek');
  begin perform public.accept_invite(v_token, 'short'); v_err := 'none'; exception when others then v_err := sqlerrm; end;
  perform pg_temp.ok('a short password is refused', v_err = 'err.password_short');
  perform public.accept_invite(v_token, 'a-long-password');
  perform pg_temp.ok('a used invite link is unknown', (public.invite_info(v_token)->>'state') = 'unknown');
  begin perform public.setup_owner('second', 'Second'); v_err := 'none'; exception when others then v_err := sqlerrm; end;
  perform pg_temp.ok('the first set-up runs once', v_err = 'err.owner_exists');

  perform pg_temp.as_user(v_owner);
  v_fin := public.admin_create_user('finance1', 'Dana Finance', 'finance');
  v_fin_id := (v_fin->>'id')::uuid;
  perform pg_temp.ok('admin_create_user returns an invite link', length(v_fin->>'invite_token') = 48);
  begin perform public.admin_create_user('finance1', 'Again', 'finance'); v_err := 'none'; exception when others then v_err := sqlerrm; end;
  perform pg_temp.ok('a taken username is refused', v_err = 'err.username_taken');
  perform pg_temp.ok('owner can edit contracts', public.can('contracts', 2));
  begin perform public.admin_update_user(v_owner, 'Lou Korek', 'admin', 'active'); v_err := 'none'; exception when others then v_err := sqlerrm; end;
  perform pg_temp.ok('the last owner cannot be demoted', v_err in ('err.own_role', 'err.last_owner'));

  perform pg_temp.as_user(v_fin_id);
  perform pg_temp.ok('finance edits payments', public.can('payments', 2));
  perform pg_temp.ok('finance views contracts, cannot edit them', public.can('contracts', 1) and not public.can('contracts', 2));
  perform pg_temp.ok('finance sees identity numbers and guardians (decision 13.12.2026)', public.can('private', 1));
  perform pg_temp.ok('finance has no users screen', not public.can('users', 1));
  begin perform public.admin_create_user('x.y.z', 'X', 'observer'); v_err := 'none'; exception when others then v_err := sqlerrm; end;
  perform pg_temp.ok('only an admin creates users', v_err = 'err.admin_only');
  set local role authenticated;
  select count(*) into v_n from public.profiles;
  perform pg_temp.ok('a user reads only their own profile', v_n = 1);
  select count(*) into v_n from public.teams;
  perform pg_temp.ok('a member reads the club''s teams', v_n = 8);
  select count(*) into v_n from public.audit_log;
  perform pg_temp.ok('the audit log is closed to non-admins', v_n = 0);
  begin execute 'select invite_token from public.profiles'; v_err := 'none'; exception when others then v_err := 'denied'; end;
  perform pg_temp.ok('the invite token is not readable through the API', v_err = 'denied');
  reset role;

  perform pg_temp.as_user(v_owner);
  perform public.admin_set_access(v_fin_id, 'contracts', 0);
  perform pg_temp.as_user(v_fin_id);
  perform pg_temp.ok('an admin can close an area for one user', not public.can('contracts', 1));
  perform pg_temp.as_user(null);
  set local role authenticated;
  select count(*) into v_n from public.teams;
  perform pg_temp.ok('nobody signed in reads nothing', v_n = 0);
  reset role;
end $$;
rollback;
