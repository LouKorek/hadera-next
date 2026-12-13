-- Hadera Next · 0001 foundation
-- The club, its seasons, departments and teams; users, roles and content areas; the audit log.
-- Every row belongs to organization -> project (the club) -> season. Safe to run again.

create extension if not exists pgcrypto with schema extensions;

do $$ begin
  create type public.app_role as enum ('owner','admin','finance','dept_manager','coach','observer');
exception when duplicate_object then null; end $$;
do $$ begin
  create type public.user_status as enum ('pending','active','locked');
exception when duplicate_object then null; end $$;

-- ───────────────────────── The club ─────────────────────────
create table if not exists public.organizations (
  id uuid primary key default gen_random_uuid(),
  name text not null,
  slug text not null unique,
  created_at timestamptz not null default now()
);

create table if not exists public.projects (
  id uuid primary key default gen_random_uuid(),
  org_id uuid not null references public.organizations(id) on delete cascade,
  name text not null,
  slug text not null unique,
  country text,
  timezone text not null default 'Asia/Jerusalem',
  sharepoint_root text,                    -- the folder the sync reads, e.g. "Hadera System"
  settings jsonb not null default '{}',    -- brand, currency, languages
  is_active boolean not null default true,
  created_at timestamptz not null default now()
);

create table if not exists public.seasons (
  id uuid primary key default gen_random_uuid(),
  project_id uuid not null references public.projects(id) on delete cascade,
  label text not null,                     -- 2026/27
  starts_on date not null,
  ends_on date not null,
  is_current boolean not null default false,
  created_at timestamptz not null default now(),
  unique (project_id, label)
);
create unique index if not exists seasons_one_current on public.seasons (project_id) where is_current;

create table if not exists public.departments (
  id uuid primary key default gen_random_uuid(),
  project_id uuid not null references public.projects(id) on delete cascade,
  code text not null,                      -- seniors, youth_upper, youth_lower, academy
  name text not null,
  sort int not null default 0,
  unique (project_id, code)
);

create table if not exists public.teams (
  id uuid primary key default gen_random_uuid(),
  project_id uuid not null references public.projects(id) on delete cascade,
  department_id uuid not null references public.departments(id),
  name text not null,                      -- as the club writes it: נערים א על
  age_group text,                          -- נוער, נערים א …
  league text,                             -- על, מערב …
  ifa_team_no text,                        -- the team's number at the football association
  sort int not null default 0,
  is_active boolean not null default true,
  created_at timestamptz not null default now(),
  unique (project_id, name)
);

-- ───────────────────────── Users ─────────────────────────
create table if not exists public.profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  username text not null unique,
  full_name text,
  phone text,
  role public.app_role not null default 'observer',
  status public.user_status not null default 'pending',
  lang text not null default 'he',
  org_id uuid references public.organizations(id),
  project_id uuid references public.projects(id),
  department_ids uuid[] not null default '{}',   -- empty = every department
  team_ids uuid[] not null default '{}',         -- empty = every team
  tours_seen text[] not null default '{}',
  invite_token text unique,
  invite_expires_at timestamptz,
  invite_accepted_at timestamptz,
  invited_by uuid,
  approved_at timestamptz,
  last_seen_at timestamptz,
  created_at timestamptz not null default now()
);

-- A level per content area that replaces what the role gives: 0 none, 1 view, 2 edit.
create table if not exists public.user_access (
  user_id uuid not null references public.profiles(id) on delete cascade,
  area text not null,
  level smallint not null check (level between 0 and 2),
  primary key (user_id, area)
);

create table if not exists public.audit_log (
  id bigint generated always as identity primary key,
  project_id uuid,
  actor uuid,
  action text not null,                    -- user.create, user.update, invite.issue, view_as, document.open …
  entity text,
  entity_id text,
  detail jsonb,
  at timestamptz not null default now()
);
create index if not exists audit_log_project_at on public.audit_log (project_id, at desc);

-- ───────────────────────── Who is asking ─────────────────────────
create or replace function public.my_project() returns uuid
language sql stable security definer set search_path = public as $$
  select project_id from public.profiles where id = auth.uid() and status = 'active'
$$;

create or replace function public.current_role_name() returns public.app_role
language sql stable security definer set search_path = public as $$
  select role from public.profiles where id = auth.uid() and status = 'active'
$$;

create or replace function public.is_active_user() returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.profiles where id = auth.uid() and status = 'active')
$$;

create or replace function public.is_admin() returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce(public.current_role_name() in ('owner','admin'), false)
$$;

-- The content areas of the system. Contracts, pay and personal papers start closed to everyone but owner, admin and finance.
create or replace function public.areas() returns text[] language sql immutable as $$
  select array['contracts','payments','finance','documents','private','players','squads','transfers','review','assistant',
               'files','sync','users','settings','reports','staff','dues','attendance','training','matches','physical',
               'evaluations','medical','equipment','facilities','parents','registration','scouting','dashboards']
$$;

create or replace function public.role_level(p_role public.app_role, p_area text) returns smallint
language sql immutable as $$
  select (case
    when p_role in ('owner','admin') then 2
    when p_role = 'finance' then case
      when p_area in ('payments','finance') then 2
      when p_area in ('contracts','documents','private','players','squads','transfers','review','assistant','reports') then 1 else 0 end
    when p_role = 'dept_manager' then case
      when p_area in ('players','squads') then 2
      when p_area in ('transfers','review','assistant','reports') then 1 else 0 end
    when p_role in ('coach','observer') then case when p_area in ('players','squads') then 1 else 0 end
    else 0 end)::smallint
$$;

-- My level in one area: what an admin set for me, else what my role gives.
create or replace function public.can(p_area text, p_level int default 1) returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce((
    select coalesce((select a.level from public.user_access a where a.user_id = p.id and a.area = p_area),
                    public.role_level(p.role, p_area)) >= p_level
      from public.profiles p where p.id = auth.uid() and p.status = 'active'), false)
$$;

create or replace function public.my_access() returns jsonb
language sql stable security definer set search_path = public as $$
  select coalesce(jsonb_object_agg(a, coalesce((select ua.level from public.user_access ua where ua.user_id = p.id and ua.area = a),
                                               public.role_level(p.role, a))), '{}'::jsonb)
    from public.profiles p, unnest(public.areas()) a
   where p.id = auth.uid() and p.status = 'active'
$$;

create or replace function public.audit(p_action text, p_entity text default null, p_entity_id text default null, p_detail jsonb default null)
returns void language sql security definer set search_path = public as $$
  insert into public.audit_log (project_id, actor, action, entity, entity_id, detail)
  values (public.my_project(), auth.uid(), p_action, p_entity, p_entity_id, p_detail)
$$;
revoke execute on function public.audit(text,text,text,jsonb) from public, anon;

-- ───────────────────────── Accounts ─────────────────────────
-- Every account gets a profile. Accounts are made by an admin (or by the first set-up); nobody signs up alone,
-- so an account that arrives any other way stays pending and sees nothing.
create or replace function public.handle_new_user() returns trigger
language plpgsql security definer set search_path = public as $$
begin
  insert into public.profiles (id, username, full_name, phone)
  values (new.id,
          coalesce(new.raw_user_meta_data->>'username', split_part(new.email, '@', 1)),
          new.raw_user_meta_data->>'full_name', new.raw_user_meta_data->>'phone')
  on conflict (id) do nothing;
  return new;
end $$;
drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created after insert on auth.users for each row execute function public.handle_new_user();

-- Errors are raised as codes; the screens translate them (src/i18n).
create or replace function public.make_account(p_username text, p_full_name text, p_phone text) returns uuid
language plpgsql security definer set search_path = public, extensions, auth as $$
declare v_id uuid := gen_random_uuid(); v_email text;
begin
  p_username := lower(trim(p_username));
  if p_username !~ '^[a-z0-9._-]{3,32}$' then raise exception 'err.username_format'; end if;
  if exists (select 1 from public.profiles where username = p_username) then raise exception 'err.username_taken'; end if;
  v_email := p_username || '@users.haderanext.app';
  -- the password is random and unknown to anyone: the user sets their own through the invite link
  insert into auth.users (instance_id, id, aud, role, email, encrypted_password, email_confirmed_at,
                          raw_app_meta_data, raw_user_meta_data, created_at, updated_at,
                          confirmation_token, email_change, email_change_token_new, recovery_token)
  values ('00000000-0000-0000-0000-000000000000', v_id, 'authenticated', 'authenticated', v_email,
          crypt(encode(gen_random_bytes(32), 'hex'), gen_salt('bf')), now(),
          '{"provider":"email","providers":["email"]}'::jsonb,
          jsonb_build_object('username', p_username, 'full_name', p_full_name, 'phone', p_phone),
          now(), now(), '', '', '', '');
  insert into auth.identities (id, user_id, provider_id, identity_data, provider, last_sign_in_at, created_at, updated_at)
  values (gen_random_uuid(), v_id, v_id::text,
          jsonb_build_object('sub', v_id::text, 'email', v_email, 'email_verified', true), 'email', now(), now(), now());
  return v_id;
end $$;
revoke execute on function public.make_account(text,text,text) from public, anon, authenticated;

create or replace function public.issue_invite(p_user uuid) returns text
language plpgsql security definer set search_path = public, extensions as $$
declare v_token text := encode(gen_random_bytes(24), 'hex');
begin
  update public.profiles set invite_token = v_token, invite_expires_at = now() + interval '7 days',
         invite_accepted_at = null, invited_by = auth.uid() where id = p_user;
  if not found then raise exception 'err.user_not_found'; end if;
  return v_token;
end $$;
revoke execute on function public.issue_invite(uuid) from public, anon, authenticated;

create or replace function public.admin_create_user(
  p_username text, p_full_name text, p_role public.app_role, p_phone text default null,
  p_department_ids uuid[] default '{}', p_team_ids uuid[] default '{}')
returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_id uuid;
begin
  if not public.is_admin() then raise exception 'err.admin_only'; end if;
  if p_role = 'owner' and public.current_role_name() <> 'owner' then raise exception 'err.owner_only'; end if;
  if coalesce(trim(p_full_name), '') = '' then raise exception 'err.name_required'; end if;
  v_id := public.make_account(p_username, trim(p_full_name), p_phone);
  update public.profiles
     set role = p_role, status = 'active', org_id = (select org_id from public.projects where id = public.my_project()),
         project_id = public.my_project(), department_ids = coalesce(p_department_ids, '{}'),
         team_ids = coalesce(p_team_ids, '{}'), approved_at = now()
   where id = v_id;
  perform public.audit('user.create', 'profile', v_id::text, jsonb_build_object('role', p_role));
  return jsonb_build_object('id', v_id, 'invite_token', public.issue_invite(v_id));
end $$;
revoke execute on function public.admin_create_user(text,text,public.app_role,text,uuid[],uuid[]) from public, anon;

create or replace function public.admin_issue_invite(p_user uuid) returns text
language plpgsql security definer set search_path = public as $$
declare v_role public.app_role;
begin
  if not public.is_admin() then raise exception 'err.admin_only'; end if;
  select role into v_role from public.profiles where id = p_user and project_id = public.my_project();
  if v_role is null then raise exception 'err.user_not_found'; end if;
  if v_role = 'owner' and public.current_role_name() <> 'owner' then raise exception 'err.owner_only'; end if;
  perform public.audit('invite.issue', 'profile', p_user::text);
  return public.issue_invite(p_user);
end $$;
revoke execute on function public.admin_issue_invite(uuid) from public, anon;

create or replace function public.admin_update_user(
  p_user uuid, p_full_name text, p_role public.app_role, p_status public.user_status,
  p_phone text default null, p_department_ids uuid[] default '{}', p_team_ids uuid[] default '{}')
returns void
language plpgsql security definer set search_path = public as $$
declare v_old public.profiles;
begin
  if not public.is_admin() then raise exception 'err.admin_only'; end if;
  select * into v_old from public.profiles where id = p_user and project_id = public.my_project();
  if v_old.id is null then raise exception 'err.user_not_found'; end if;
  if (v_old.role = 'owner' or p_role = 'owner') and public.current_role_name() <> 'owner' then raise exception 'err.owner_only'; end if;
  if v_old.role = 'owner' and (p_role <> 'owner' or p_status <> 'active')
     and (select count(*) from public.profiles where role = 'owner' and status = 'active' and project_id = v_old.project_id) <= 1
  then raise exception 'err.last_owner'; end if;
  update public.profiles set full_name = trim(p_full_name), role = p_role, status = p_status, phone = p_phone,
         department_ids = coalesce(p_department_ids, '{}'), team_ids = coalesce(p_team_ids, '{}') where id = p_user;
  perform public.audit('user.update', 'profile', p_user::text, jsonb_build_object('role', p_role, 'status', p_status));
end $$;
revoke execute on function public.admin_update_user(uuid,text,public.app_role,public.user_status,text,uuid[],uuid[]) from public, anon;

create or replace function public.admin_set_access(p_user uuid, p_area text, p_level int) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'err.admin_only'; end if;
  if not exists (select 1 from public.profiles where id = p_user and project_id = public.my_project()) then raise exception 'err.user_not_found'; end if;
  if not (p_area = any (public.areas())) then raise exception 'err.unknown_area'; end if;
  if p_level is null then delete from public.user_access where user_id = p_user and area = p_area;
  else insert into public.user_access (user_id, area, level) values (p_user, p_area, p_level)
       on conflict (user_id, area) do update set level = excluded.level; end if;
  perform public.audit('user.access', 'profile', p_user::text, jsonb_build_object('area', p_area, 'level', p_level));
end $$;
revoke execute on function public.admin_set_access(uuid,text,int) from public, anon;

-- The invite link: who it is for (before sign-in), and setting the password with it.
create or replace function public.invite_info(p_token text) returns jsonb
language sql stable security definer set search_path = public as $$
  select case when p.id is null then jsonb_build_object('state', 'unknown')
              when p.invite_expires_at < now() then jsonb_build_object('state', 'expired')
              else jsonb_build_object('state', 'ok', 'username', p.username, 'full_name', p.full_name,
                                      'club', (select name from public.projects where id = p.project_id)) end
    from (select 1) x left join public.profiles p on p.invite_token = p_token and p.invite_accepted_at is null
$$;
grant execute on function public.invite_info(text) to anon, authenticated;

create or replace function public.accept_invite(p_token text, p_password text) returns jsonb
language plpgsql security definer set search_path = public, extensions, auth as $$
declare v public.profiles;
begin
  select * into v from public.profiles where invite_token = p_token and invite_accepted_at is null;
  if v.id is null then raise exception 'err.invite_unknown'; end if;
  if v.invite_expires_at < now() then raise exception 'err.invite_expired'; end if;
  if p_password is null or length(p_password) < 8 then raise exception 'err.password_short'; end if;
  update auth.users set encrypted_password = crypt(p_password, gen_salt('bf')), updated_at = now() where id = v.id;
  update public.profiles set invite_accepted_at = now(), invite_token = null where id = v.id;
  return jsonb_build_object('username', v.username);
end $$;
grant execute on function public.accept_invite(text,text) to anon, authenticated;

create or replace function public.touch_last_seen() returns void
language sql security definer set search_path = public as $$
  update public.profiles set last_seen_at = now() where id = auth.uid()
$$;

create or replace function public.tour_seen(p_key text) returns void
language sql security definer set search_path = public as $$
  update public.profiles set tours_seen = array(select distinct unnest(tours_seen || p_key)) where id = auth.uid()
$$;

-- The first set-up, run once from the database (never from a screen): the owner's account and their invite link.
create or replace function public.setup_owner(p_username text, p_full_name text) returns text
language plpgsql security definer set search_path = public as $$
declare v_id uuid; v_project public.projects;
begin
  if exists (select 1 from public.profiles where role = 'owner') then raise exception 'err.owner_exists'; end if;
  select * into v_project from public.projects order by created_at limit 1;
  v_id := public.make_account(p_username, p_full_name, null);
  update public.profiles set role = 'owner', status = 'active', org_id = v_project.org_id, project_id = v_project.id, approved_at = now() where id = v_id;
  return public.issue_invite(v_id);
end $$;
revoke execute on function public.setup_owner(text,text) from public, anon, authenticated;

-- ───────────────────────── Row level security ─────────────────────────
alter table public.organizations enable row level security;
alter table public.projects enable row level security;
alter table public.seasons enable row level security;
alter table public.departments enable row level security;
alter table public.teams enable row level security;
alter table public.profiles enable row level security;
alter table public.user_access enable row level security;
alter table public.audit_log enable row level security;

-- Each policy asks "who is reading" once per query (the sub-select), not once per row.
drop policy if exists org_read on public.organizations;
create policy org_read on public.organizations for select to authenticated
  using (id = (select org_id from public.projects where id = (select public.my_project())));

drop policy if exists project_read on public.projects;
create policy project_read on public.projects for select to authenticated using (id = (select public.my_project()));
drop policy if exists project_write on public.projects;
create policy project_write on public.projects for update to authenticated
  using (id = (select public.my_project()) and (select public.is_admin())) with check (id = (select public.my_project()));

drop policy if exists seasons_read on public.seasons;
create policy seasons_read on public.seasons for select to authenticated using (project_id = (select public.my_project()));
drop policy if exists seasons_write on public.seasons;
create policy seasons_write on public.seasons for all to authenticated
  using (project_id = (select public.my_project()) and (select public.is_admin()))
  with check (project_id = (select public.my_project()) and (select public.is_admin()));

drop policy if exists departments_read on public.departments;
create policy departments_read on public.departments for select to authenticated using (project_id = (select public.my_project()));
drop policy if exists departments_write on public.departments;
create policy departments_write on public.departments for all to authenticated
  using (project_id = (select public.my_project()) and (select public.is_admin()))
  with check (project_id = (select public.my_project()) and (select public.is_admin()));

drop policy if exists teams_read on public.teams;
create policy teams_read on public.teams for select to authenticated using (project_id = (select public.my_project()));
drop policy if exists teams_write on public.teams;
create policy teams_write on public.teams for all to authenticated
  using (project_id = (select public.my_project()) and (select public.is_admin()))
  with check (project_id = (select public.my_project()) and (select public.is_admin()));

-- A user reads their own profile; an admin reads the club's. Changes go through the functions above.
drop policy if exists profiles_read on public.profiles;
create policy profiles_read on public.profiles for select to authenticated
  using (id = (select auth.uid()) or (project_id = (select public.my_project()) and (select public.is_admin())));

drop policy if exists access_read on public.user_access;
create policy access_read on public.user_access for select to authenticated
  using (user_id = (select auth.uid()) or (select public.is_admin()));

drop policy if exists audit_read on public.audit_log;
create policy audit_read on public.audit_log for select to authenticated
  using (project_id = (select public.my_project()) and (select public.is_admin()));

-- The invite token is never readable through the API, even by the user it belongs to.
revoke select on public.profiles from anon, authenticated;
grant select (id, username, full_name, phone, role, status, lang, org_id, project_id, department_ids, team_ids, tours_seen,
              invite_expires_at, invite_accepted_at, approved_at, last_seen_at, created_at) on public.profiles to authenticated;

-- ───────────────────────── The club itself ─────────────────────────
insert into public.organizations (name, slug) values ('Hapoel Hadera', 'hapoel-hadera') on conflict (slug) do nothing;
insert into public.projects (org_id, name, slug, country, sharepoint_root, settings)
select o.id, 'הפועל חדרה', 'hadera', 'IL', 'Hadera System', '{"currency":"ILS","languages":["he"]}'::jsonb
  from public.organizations o where o.slug = 'hapoel-hadera' on conflict (slug) do nothing;
insert into public.seasons (project_id, label, starts_on, ends_on, is_current)
select p.id, '2026/27', date '2026-07-01', date '2027-06-30', true from public.projects p where p.slug = 'hadera'
on conflict (project_id, label) do nothing;
insert into public.departments (project_id, code, name, sort)
select p.id, d.code, d.name, d.sort from public.projects p,
  (values ('seniors','בוגרים',1), ('youth_upper','מחלקת נוער · חטיבה עליונה',2), ('youth_lower','מחלקת נוער · חטיבה תחתונה',3), ('academy','אקדמיה',4)) d(code,name,sort)
 where p.slug = 'hadera' on conflict (project_id, code) do nothing;
insert into public.teams (project_id, department_id, name, age_group, league, ifa_team_no, sort)
select p.id, d.id, t.name, t.age_group, t.league, t.no, t.sort
  from public.projects p
  join (values ('seniors','בוגרים','בוגרים',null,null,1),
               ('youth_upper','נוער','נוער','על','2429',10),
               ('youth_upper','נערים א על','נערים א','על','2316',20), ('youth_upper','נערים א מערב','נערים א','מערב','7331',21),
               ('youth_upper','נערים ב על','נערים ב','על','2724',30), ('youth_upper','נערים ב מערב','נערים ב','מערב','2552',31),
               ('youth_upper','נערים ג על','נערים ג','על','2905',40), ('youth_upper','נערים ג מערב','נערים ג','מערב','5610',41))
       t(dept,name,age_group,league,no,sort) on true
  join public.departments d on d.project_id = p.id and d.code = t.dept
 where p.slug = 'hadera' on conflict (project_id, name) do nothing;
