-- Hadera Next · user types (2 of 2): the types the owner opens by name in the Users screen, what each one sees, and the
-- rules of managing users. Uses the enum values added by 20261214150000_user_types_enum.sql (a new enum value cannot be
-- used in the transaction that adds it, so they are in a file of their own).
-- A. The matrix (the owner's decision of 14.12.2026): role_level() per type and area, the new area "deadlines" (dates
--    without sums), and the scope of each type (role_scope): all teams, teams, departments or teams, or as set.
--    user_level() is the one place a person's level is worked out (the type's level, or what an admin set for him); the
--    deadlines area also opens to whoever sees contracts. can(), my_access() and the notifications read it.
--    role_matrix(): the same matrix for the Users screen, so the screen and the database cannot drift.
-- B. Team scope: the types that see all teams (owner, admin, finance, board, scout, sporting) always do.
-- C. Managing users: a scoped type cannot be saved without its scope, and the scope must be the club's own departments and
--    teams; nobody changes his own type, status or access; only an owner creates, changes or sets access of an owner;
--    the last owner stays.
-- D. Deadlines without sums: someone with "deadlines" but not "contracts" gets only kind, player, team, date, days left
--    and state (no sum, no clause text, no contract terms) from deadlines_list, the deadlines report and the assistant.
-- Safe to run again.

-- ───────────────────────── A. The matrix ─────────────────────────
-- The content areas of the system; "deadlines" is new (contract end dates and option / loan deadlines, without sums).
create or replace function public.areas() returns text[] language sql immutable set search_path = public, extensions as $$
  select array['contracts','deadlines','payments','finance','documents','private','players','squads','transfers','review','assistant',
               'files','sync','users','settings','reports','staff','dues','attendance','training','matches','physical',
               'evaluations','medical','equipment','facilities','parents','registration','scouting','dashboards']
$$;

-- What each type gives in each area: 0 none, 1 view, 2 edit. Per-user overrides (user_access) are applied on top by
-- user_level(). Areas of modules not built yet (training, matches, medical …) are set now, so they open as they are built.
create or replace function public.role_level(p_role public.app_role, p_area text) returns smallint
language sql immutable set search_path = public, extensions as $$
  select (case
    when p_role in ('owner','admin') then 2
    when p_role = 'finance' then case
      when p_area in ('payments','finance') then 2
      when p_area in ('contracts','deadlines','documents','private','players','squads','transfers','review','assistant','reports') then 1 else 0 end
    when p_role = 'board' then case
      when p_area in ('players','squads','contracts','deadlines','payments','finance','transfers','reports','dashboards') then 1 else 0 end
    when p_role = 'dept_manager' then case
      when p_area in ('players','squads') then 2
      when p_area in ('contracts','deadlines','payments','transfers','review','assistant','reports') then 1 else 0 end
    when p_role = 'coach' then case
      when p_area in ('players','squads','training','matches','attendance','evaluations','physical') then 1 else 0 end
    when p_role = 'scout' then case
      when p_area in ('scouting','evaluations','matches') then 2
      when p_area in ('players','squads','transfers','deadlines') then 1 else 0 end
    when p_role = 'sporting' then case
      when p_area in ('players','squads','transfers','scouting','evaluations','matches','training') then 2
      when p_area in ('contracts','deadlines','review','reports','assistant') then 1 else 0 end
    when p_role = 'team_manager' then case
      when p_area in ('players','squads','registration','attendance','equipment') then 2
      when p_area in ('private') then 1 else 0 end
    when p_role = 'medical' then case
      when p_area = 'medical' then 2
      when p_area in ('players','squads') then 1 else 0 end
    when p_role = 'observer' then case when p_area in ('players','squads') then 1 else 0 end
    else 0 end)::smallint
$$;

-- The teams a type sees: all (the scope is never kept), scoped (departments or teams, at least one), teams (at least one
-- team, no department), or optional (as set: empty = all).
create or replace function public.role_scope(p_role public.app_role) returns text
language sql immutable set search_path = public, extensions as $$
  select case
    when p_role in ('owner','admin','finance','board','scout','sporting') then 'all'
    when p_role in ('dept_manager','coach') then 'scoped'
    when p_role = 'team_manager' then 'teams'
    else 'optional' end
$$;

-- A user's level in one area: what an admin set for him, else what his type gives; 0 for a user who is not active.
-- Whoever sees contracts sees their dates too: "deadlines" is at least the level of "contracts".
create or replace function public.user_level(p_user uuid, p_area text) returns smallint
language sql stable security definer set search_path = public, extensions as $$
  with p as (select p.id, p.role from public.profiles p where p.id = p_user and p.status = 'active'),
  l as (select a, coalesce((select ua.level from public.user_access ua where ua.user_id = p.id and ua.area = a), public.role_level(p.role, a)) lv
          from p, unnest(case when p_area = 'deadlines' then array['deadlines', 'contracts'] else array[p_area] end) a)
  select coalesce((select max(lv) from l), 0)::smallint
$$;

-- My level in one area (the person signed in).
create or replace function public.can(p_area text, p_level int default 1) returns boolean
language sql stable security definer set search_path = public, extensions as $$
  select public.user_level(auth.uid(), p_area) >= p_level
$$;

create or replace function public.my_access() returns jsonb
language sql stable security definer set search_path = public, extensions as $$
  select coalesce(jsonb_object_agg(a, public.user_level(p.id, a)), '{}'::jsonb)
    from public.profiles p, unnest(public.areas()) a
   where p.id = auth.uid() and p.status = 'active'
$$;

-- The order the types are offered in.
create or replace function public.role_order() returns public.app_role[] language sql immutable set search_path = public, extensions as $$
  select array['owner','admin','finance','board','dept_manager','coach','scout','sporting','team_manager','medical','observer']::public.app_role[]
$$;

-- The matrix for the Users screen: every type, its scope and its level in every area (from role_level itself).
create or replace function public.role_matrix() returns jsonb
language plpgsql stable security definer set search_path = public, extensions as $$
begin
  if not public.is_admin() then raise exception 'err.admin_only'; end if;
  return jsonb_build_object(
    'areas', to_jsonb(public.areas()),
    'roles', (select jsonb_agg(jsonb_build_object('role', r, 'scope', public.role_scope(r),
                                                  'levels', (select jsonb_object_agg(a, public.role_level(r, a)) from unnest(public.areas()) a))
                               order by o)
                from unnest(public.role_order()) with ordinality x(r, o)));
end $$;
revoke execute on function public.role_matrix() from public, anon;
grant execute on function public.role_matrix() to authenticated;

-- ───────────────────────── B. Team scope: the types that see every team ─────────────────────────
create or replace function public.all_teams_mine() returns boolean
language sql stable security definer set search_path = public, extensions as $$
  select coalesce((select public.role_scope(role) = 'all' or (team_ids = '{}' and department_ids = '{}')
                     from public.profiles where id = auth.uid() and status = 'active'), false)
$$;

-- notifications: the same rule as all_teams_mine(), for every user (re-created from the definition in force, one line changed)
create or replace function public.notify_users(p_project uuid)
returns table (user_id uuid, role public.app_role, cutoff timestamptz, lv jsonb, all_teams boolean, teams uuid[])
language sql stable security definer set search_path = public, extensions as $$
  select p.id, p.role,
         greatest(coalesce(nullif(public.doc_config('notify_since'), '')::timestamptz, '-infinity'::timestamptz), coalesce(p.approved_at, p.created_at)),
         (select jsonb_object_agg(a, public.user_level(p.id, a)) from unnest(array['review', 'contracts', 'payments', 'documents', 'settings', 'players']) a),
         public.role_scope(p.role) = 'all' or (p.team_ids = '{}' and p.department_ids = '{}'),
         coalesce(array(select t.id from public.teams t where t.project_id = p.project_id
                         and (t.id = any (p.team_ids) or t.department_id = any (p.department_ids))), '{}')
    from public.profiles p where p.project_id = p_project and p.status = 'active'
$$;

-- ───────────────────────── C. Managing users ─────────────────────────
-- The scope a type is saved with: the club's own departments and teams only (else err.scope_invalid); a type that sees
-- all teams keeps none; a scoped type without one is refused (err.scope_required); a team manager is given teams, not
-- departments (err.scope_teams_only).
create or replace function public.user_scope(p_role public.app_role, p_department_ids uuid[], p_team_ids uuid[],
                                             out department_ids uuid[], out team_ids uuid[])
language plpgsql stable security definer set search_path = public, extensions as $$
declare v_kind text := public.role_scope(p_role); v_proj uuid := public.my_project();
begin
  department_ids := coalesce(array(select distinct x from unnest(coalesce(p_department_ids, '{}')) x where x is not null order by x), '{}');
  team_ids := coalesce(array(select distinct x from unnest(coalesce(p_team_ids, '{}')) x where x is not null order by x), '{}');
  if exists (select 1 from unnest(department_ids) x where not exists (select 1 from public.departments d where d.id = x and d.project_id = v_proj))
     or exists (select 1 from unnest(team_ids) x where not exists (select 1 from public.teams t where t.id = x and t.project_id = v_proj)) then
    raise exception 'err.scope_invalid';
  end if;
  if v_kind = 'all' then
    department_ids := '{}'; team_ids := '{}';
  elsif v_kind = 'teams' then
    if cardinality(department_ids) > 0 then raise exception 'err.scope_teams_only'; end if;
    if cardinality(team_ids) = 0 then raise exception 'err.scope_required'; end if;
  elsif v_kind = 'scoped' then
    if cardinality(department_ids) + cardinality(team_ids) = 0 then raise exception 'err.scope_required'; end if;
  end if;
end $$;
revoke execute on function public.user_scope(public.app_role, uuid[], uuid[]) from public, anon, authenticated;

create or replace function public.admin_create_user(
  p_username text, p_full_name text, p_role public.app_role, p_phone text default null,
  p_department_ids uuid[] default '{}', p_team_ids uuid[] default '{}')
returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare v_id uuid; s record;
begin
  if not public.is_admin() then raise exception 'err.admin_only'; end if;
  if p_role is null then raise exception 'err.role_required'; end if;
  if p_role = 'owner' and public.current_role_name() <> 'owner' then raise exception 'err.owner_only'; end if;
  if coalesce(trim(p_full_name), '') = '' then raise exception 'err.name_required'; end if;
  s := public.user_scope(p_role, p_department_ids, p_team_ids);
  v_id := public.make_account(p_username, trim(p_full_name), p_phone);
  update public.profiles
     set role = p_role, status = 'active', org_id = (select org_id from public.projects where id = public.my_project()),
         project_id = public.my_project(), department_ids = s.department_ids, team_ids = s.team_ids, approved_at = now()
   where id = v_id;
  perform public.audit('user.create', 'profile', v_id::text,
    jsonb_build_object('role', p_role, 'department_ids', to_jsonb(s.department_ids), 'team_ids', to_jsonb(s.team_ids)));
  return jsonb_build_object('id', v_id, 'invite_token', public.issue_invite(v_id));
end $$;
revoke execute on function public.admin_create_user(text,text,public.app_role,text,uuid[],uuid[]) from public, anon;
grant execute on function public.admin_create_user(text,text,public.app_role,text,uuid[],uuid[]) to authenticated;

create or replace function public.admin_update_user(
  p_user uuid, p_full_name text, p_role public.app_role, p_status public.user_status,
  p_phone text default null, p_department_ids uuid[] default '{}', p_team_ids uuid[] default '{}')
returns void
language plpgsql security definer set search_path = public, extensions as $$
declare v_old public.profiles; s record;
begin
  if not public.is_admin() then raise exception 'err.admin_only'; end if;
  select * into v_old from public.profiles where id = p_user and project_id = public.my_project();
  if v_old.id is null then raise exception 'err.user_not_found'; end if;
  if p_role is null or p_status is null then raise exception 'err.role_required'; end if;
  if (v_old.role = 'owner' or p_role = 'owner') and public.current_role_name() <> 'owner' then raise exception 'err.owner_only'; end if;
  -- nobody changes his own type or locks himself out (another owner or admin does it)
  if p_user = auth.uid() and p_role <> v_old.role then raise exception 'err.own_role'; end if;
  if p_user = auth.uid() and p_status <> 'active' then raise exception 'err.own_status'; end if;
  if v_old.role = 'owner' and (p_role <> 'owner' or p_status <> 'active')
     and (select count(*) from public.profiles where role = 'owner' and status = 'active' and project_id = v_old.project_id) <= 1
  then raise exception 'err.last_owner'; end if;
  s := public.user_scope(p_role, p_department_ids, p_team_ids);
  if coalesce(trim(p_full_name), '') = '' then raise exception 'err.name_required'; end if;
  update public.profiles set full_name = trim(p_full_name), role = p_role, status = p_status, phone = p_phone,
         department_ids = s.department_ids, team_ids = s.team_ids where id = p_user;
  perform public.audit('user.update', 'profile', p_user::text,
    jsonb_build_object('role', p_role, 'status', p_status, 'department_ids', to_jsonb(s.department_ids), 'team_ids', to_jsonb(s.team_ids)));
end $$;
revoke execute on function public.admin_update_user(uuid,text,public.app_role,public.user_status,text,uuid[],uuid[]) from public, anon;
grant execute on function public.admin_update_user(uuid,text,public.app_role,public.user_status,text,uuid[],uuid[]) to authenticated;

create or replace function public.admin_set_access(p_user uuid, p_area text, p_level int) returns void
language plpgsql security definer set search_path = public, extensions as $$
declare v_role public.app_role;
begin
  if not public.is_admin() then raise exception 'err.admin_only'; end if;
  select role into v_role from public.profiles where id = p_user and project_id = public.my_project();
  if v_role is null then raise exception 'err.user_not_found'; end if;
  if v_role = 'owner' and public.current_role_name() <> 'owner' then raise exception 'err.owner_only'; end if;
  if p_user = auth.uid() then raise exception 'err.own_role'; end if;
  if not (p_area = any (public.areas())) then raise exception 'err.unknown_area'; end if;
  if p_level is not null and p_level not between 0 and 2 then raise exception 'err.value_invalid'; end if;
  if p_level is null then delete from public.user_access where user_id = p_user and area = p_area;
  else insert into public.user_access (user_id, area, level) values (p_user, p_area, p_level)
       on conflict (user_id, area) do update set level = excluded.level; end if;
  perform public.audit('user.access', 'profile', p_user::text, jsonb_build_object('area', p_area, 'level', p_level));
end $$;
revoke execute on function public.admin_set_access(uuid,text,int) from public, anon;
grant execute on function public.admin_set_access(uuid,text,int) to authenticated;

-- ───────────────────────── D. Deadlines without sums ─────────────────────────
-- deadlines_list (re-created from the definition in force): open to "deadlines" (which whoever sees contracts has too);
-- without "contracts" a row keeps only kind, date, days left, state, player and team: no contract, file or clause, and
-- its data is empty (no sum, no clause text, no option holder, no loan club).
CREATE OR REPLACE FUNCTION public.deadlines_list()
 RETURNS TABLE(kind text, on_date date, days_left integer, severity text, player_id uuid, player_name text, team_name text, contract_id uuid, file_id uuid, file_name text, clause_id uuid, data jsonb)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
  with v as (select public.my_project() proj, public.club_today() today, public.can('contracts') full_view, (select s.id from public.seasons s where s.project_id = public.my_project() and s.is_current) season),
  d as (
    select 'contract_end'::text kind, c.ends_on on_date, c.player_id, c.id contract_id, null::uuid file_id, null::uuid clause_id,
           jsonb_build_object('ends_approx', c.ends_approx) data
      from public.contracts c join public.players p on p.id = c.player_id cross join v
     where c.project_id = v.proj and c.season_id = v.season and c.ends_on is not null and p.is_active
       and not exists (select 1 from public.team_players tp where tp.player_id = c.player_id and tp.season_id = v.season and tp.status = 'released')
    union all
    select 'option', k.deadline, k.player_id, k.contract_id, k.file_id, k.id,
           jsonb_build_object('by', k."by", 'text', k."text", 'binding', k.binding)
      from public.contract_clauses k cross join v
     where k.project_id = v.proj and k.kind = 'option' and k.deadline is not null and k.status = 'open'
    union all
    select 'loan_end', k.ends_on, k.player_id, k.contract_id, k.file_id, k.id,
           jsonb_build_object('direction', k.direction, 'counter_club', k.counter_club, 'from_club', k.data->>'from_club', 'to_club', k.data->>'to_club',
                              'starts_on', k.starts_on, 'binding', k.binding)
      from public.contract_clauses k cross join v
     where k.project_id = v.proj and k.kind = 'loan' and k.ends_on is not null and k.status = 'open')
  select d.kind, d.on_date, (d.on_date - (select v.today from v))::int,
         case when d.on_date < (select v.today from v) then 'overdue' when d.on_date - (select v.today from v) <= 30 then 'high'
              when d.on_date - (select v.today from v) <= 90 then 'medium' else 'low' end,
         d.player_id, p.full_name,
         (select t.name from public.team_players tp join public.teams t on t.id = tp.team_id join public.seasons s on s.id = tp.season_id
           where tp.player_id = d.player_id and s.is_current order by t.sort limit 1),
         case when (select v.full_view from v) then d.contract_id end, case when (select v.full_view from v) then d.file_id end,
         case when (select v.full_view from v) then f.name end, case when (select v.full_view from v) then d.clause_id end,
         case when (select v.full_view from v) then d.data else '{}'::jsonb end
    from d join public.players p on p.id = d.player_id left join public.files f on f.id = d.file_id
   where public.can('deadlines') and public.sees_player(d.player_id) and d.on_date >= (select v.today from v) - 60
   order by (d.on_date < (select v.today from v)) desc, d.on_date, p.full_name, d.kind
$function$;

-- the deadlines report: the same rule; "limited" says the rows hold no contract terms.
CREATE OR REPLACE FUNCTION public.report_deadlines(p_team uuid DEFAULT NULL::uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
declare v_head jsonb; v jsonb; v_team text; v_docs boolean := public.can('documents'); v_full boolean := public.can('contracts');
begin
  perform public.report_check('deadlines');
  v_team := public.report_team(p_team);
  v_head := public.report_head('deadlines', null, p_team, jsonb_build_object('team', p_team));
  with d as (select x.* from public.deadlines_list() with ordinality x where v_team is null or x.team_name = v_team)
  select jsonb_build_object(
    'rows', coalesce((select jsonb_agg(jsonb_build_object('kind', d.kind, 'on_date', d.on_date, 'days_left', d.days_left, 'severity', d.severity,
              'player', d.player_name, 'team', d.team_name)
              || case when v_full then jsonb_build_object('by', d.data->>'by', 'text', d.data->>'text', 'direction', d.data->>'direction',
              'counter_club', d.data->>'counter_club', 'ends_approx', (d.data->>'ends_approx')::boolean, 'binding', (d.data->>'binding')::boolean,
              'file_name', case when v_docs then d.file_name end) else '{}'::jsonb end order by d.ordinality) from d), '[]'::jsonb),
    'limited', not v_full,
    'totals', jsonb_build_object('count', (select count(*) from d),
      'by_severity', jsonb_build_object('overdue', (select count(*) from d where severity = 'overdue'), 'high', (select count(*) from d where severity = 'high'),
                                        'medium', (select count(*) from d where severity = 'medium'), 'low', (select count(*) from d where severity = 'low')),
      'by_kind', jsonb_build_object('contract_end', (select count(*) from d where kind = 'contract_end'), 'option', (select count(*) from d where kind = 'option'),
                                    'loan_end', (select count(*) from d where kind = 'loan_end'))))
    into v;
  return jsonb_build_object('head', v_head) || v;
end $function$;

-- report rights: the deadlines report needs "deadlines" (contracts or deadlines), every other report as before
create or replace function public.report_allowed(p_report text) returns boolean
language sql stable security definer set search_path = public, extensions as $$
  select public.can('reports') and case
    when p_report = 'contracts' then public.can('contracts')
    when p_report in ('pay_schedule', 'paid_vs_due', 'liabilities') then public.can('payments')
    when p_report = 'deadlines' then public.can('deadlines')
    when p_report = 'missing' then public.can('contracts') and public.can('players')
    when p_report = 'review' then public.can('review')
    else false end
$$;

-- the assistant's dataset of dates follows the same area (its rows come from deadlines_list, so they are cut the same way)
update assistant.datasets set area = 'deadlines' where name = 'deadlines' and area is distinct from 'deadlines';

select public.lock_api();
