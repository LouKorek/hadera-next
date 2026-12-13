-- Hadera Next · 0002 players and squads
-- One row per player whatever the files call him; identity numbers and guardians in tables of their own, open only to
-- owner, admin and finance; squads per team and season; and what each sheet said, row by row. Safe to run again.

do $$ begin
  create type public.squad_status as enum ('active','loan_in','loan_out','released','trial');
exception when duplicate_object then null; end $$;

-- "אבו רוקן עומרי" and "עומרי אבו-רוקן" are the same key: no points, quotes or dashes, final letters folded, words in order.
create or replace function public.name_key(p text) returns text language sql immutable as $$
  select coalesce(string_agg(w, ' ' order by w), '')
    from unnest(string_to_array(
           trim(regexp_replace(
             translate(regexp_replace(lower(coalesce(p, '')), '[֑-ׇ]', '', 'g'), 'ךםןףץ', 'כמנפצ'),
             '[^a-z0-9א-ת]+', ' ', 'g')), ' ')) w
   where w <> ''
$$;

create table if not exists public.players (
  id uuid primary key default gen_random_uuid(),
  project_id uuid not null references public.projects(id) on delete cascade,
  full_name text not null,                 -- as the club writes it
  name_key text not null,
  birth_date date,
  position text,
  is_active boolean not null default true,
  notes text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index if not exists players_project_key on public.players (project_id, name_key);

create or replace function public.players_key() returns trigger language plpgsql set search_path = public as $$
begin new.name_key := public.name_key(new.full_name); new.updated_at := now(); return new; end $$;
drop trigger if exists players_key on public.players;
create trigger players_key before insert or update on public.players for each row execute function public.players_key();

create table if not exists public.player_aliases (
  player_id uuid not null references public.players(id) on delete cascade,
  alias text not null,
  name_key text not null,
  primary key (player_id, name_key)
);

-- Identity number and address: the strongest key between the files, and personal. Area "private".
create table if not exists public.player_private (
  player_id uuid primary key references public.players(id) on delete cascade,
  project_id uuid not null references public.projects(id) on delete cascade,
  id_number text,
  address text,
  updated_at timestamptz not null default now()
);
create unique index if not exists player_private_id on public.player_private (project_id, id_number) where id_number is not null;

create table if not exists public.player_guardians (
  id uuid primary key default gen_random_uuid(),
  player_id uuid not null references public.players(id) on delete cascade,
  project_id uuid not null references public.projects(id) on delete cascade,
  full_name text not null,
  relation text,                           -- parent, guardian
  phone text,
  id_number text
);

create table if not exists public.player_registrations (
  player_id uuid not null references public.players(id) on delete cascade,
  season_id uuid not null references public.seasons(id) on delete cascade,
  ifa_player_no text,                      -- the player's number at the football association
  ifa_team_no text,
  primary key (player_id, season_id)
);
create index if not exists registrations_ifa on public.player_registrations (ifa_player_no);

create table if not exists public.team_players (
  id uuid primary key default gen_random_uuid(),
  team_id uuid not null references public.teams(id) on delete cascade,
  season_id uuid not null references public.seasons(id) on delete cascade,
  player_id uuid not null references public.players(id) on delete cascade,
  status public.squad_status not null default 'active',
  years_at_club int,
  minutes_target numeric(4,3),             -- share of minutes promised or aimed at: 0.55
  loan_club text,                          -- the other club of a loan
  notes text,
  source text not null default 'manual',   -- sheet, document, manual
  created_at timestamptz not null default now(),
  unique (team_id, season_id, player_id)
);
create index if not exists team_players_player on public.team_players (player_id);

-- What a sheet said about a player, row by row and as written. The contracts are built from these claims (and from the
-- documents), so nothing a sheet said is lost when the screens show one decided value.
create table if not exists public.sheet_rows (
  id uuid primary key default gen_random_uuid(),
  project_id uuid not null references public.projects(id) on delete cascade,
  file_path text not null,
  sheet text not null,
  row_key text not null,                   -- identity number if the row has one, else the name key
  player_id uuid references public.players(id) on delete set null,
  kind text not null,                      -- roster, cards, player_pay, staff_pay, staff_changes
  data jsonb not null,
  read_at timestamptz not null default now(),
  unique (project_id, file_path, sheet, row_key)
);
create index if not exists sheet_rows_player on public.sheet_rows (player_id);

create table if not exists public.unmatched_names (
  id uuid primary key default gen_random_uuid(),
  project_id uuid not null references public.projects(id) on delete cascade,
  source text not null,                    -- the file or folder the name came from
  name text not null,
  name_key text not null,
  candidates uuid[] not null default '{}',
  resolved_player uuid references public.players(id) on delete set null,
  created_at timestamptz not null default now(),
  unique (project_id, source, name_key)
);

-- ───────────────────────── Scope: the teams a user may see ─────────────────────────
create or replace function public.all_teams_mine() returns boolean
language sql stable security definer set search_path = public as $$
  select coalesce((select role in ('owner','admin','finance') or (team_ids = '{}' and department_ids = '{}')
                     from public.profiles where id = auth.uid() and status = 'active'), false)
$$;
create or replace function public.my_team_ids() returns uuid[]
language sql stable security definer set search_path = public as $$
  select coalesce(array(select t.id from public.teams t, public.profiles p
                         where p.id = auth.uid() and p.status = 'active' and t.project_id = p.project_id
                           and (t.id = any (p.team_ids) or t.department_id = any (p.department_ids))), '{}')
$$;
create or replace function public.player_in_scope(p_player uuid) returns boolean
language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.team_players tp where tp.player_id = p_player and tp.team_id = any (public.my_team_ids()))
$$;

-- ───────────────────────── Finding the player a file means ─────────────────────────
-- By identity number, then by the association's player number, then by name (and aliases) when exactly one fits.
create or replace function public.match_player(p_project uuid, p_name text, p_id_number text default null, p_ifa_no text default null)
returns uuid language plpgsql stable security definer set search_path = public as $$
declare v uuid; v_key text := public.name_key(p_name); v_n int;
begin
  if nullif(trim(p_id_number), '') is not null then
    select player_id into v from public.player_private where project_id = p_project and id_number = trim(p_id_number);
    if v is not null then return v; end if;
  end if;
  if nullif(trim(p_ifa_no), '') is not null then
    select r.player_id into v from public.player_registrations r join public.players p on p.id = r.player_id
     where p.project_id = p_project and r.ifa_player_no = trim(p_ifa_no) limit 1;
    if v is not null then return v; end if;
  end if;
  if v_key = '' then return null; end if;
  select count(*), min(id::text)::uuid into v_n, v from (
    select id from public.players where project_id = p_project and name_key = v_key
    union select a.player_id from public.player_aliases a join public.players p on p.id = a.player_id
           where p.project_id = p_project and a.name_key = v_key) x;
  if v_n <> 1 then return null; end if;
  -- two players can share a name: a row that carries another identity number is not this player
  if nullif(trim(p_id_number), '') is not null and exists (select 1 from public.player_private where player_id = v and id_number is not null and id_number <> trim(p_id_number)) then
    return null;
  end if;
  return v;
end $$;
revoke execute on function public.match_player(uuid,text,text,text) from public, anon, authenticated;

-- One row of a squad sheet: finds or makes the player, keeps his numbers, puts him in the team for the season.
create or replace function public.import_roster_row(p_project uuid, p_season uuid, p jsonb) returns uuid
language plpgsql security definer set search_path = public as $$
declare v uuid; v_team uuid; v_name text := trim(p->>'full_name'); v_idn text := nullif(trim(p->>'id_number'), '');
begin
  if coalesce(v_name, '') = '' then return null; end if;
  v := public.match_player(p_project, v_name, v_idn, p->>'ifa_player_no');
  if v is null then
    insert into public.players (project_id, full_name, birth_date) values (p_project, v_name, (p->>'birth_date')::date) returning id into v;
  else
    update public.players set birth_date = coalesce(birth_date, (p->>'birth_date')::date) where id = v;
    if public.name_key(v_name) <> (select name_key from public.players where id = v) then
      insert into public.player_aliases (player_id, alias, name_key) values (v, v_name, public.name_key(v_name)) on conflict do nothing;
    end if;
  end if;
  if v_idn is not null then
    insert into public.player_private (player_id, project_id, id_number) values (v, p_project, v_idn)
    on conflict (player_id) do update set id_number = coalesce(public.player_private.id_number, excluded.id_number), updated_at = now();
  end if;
  if nullif(p->>'ifa_player_no', '') is not null then
    insert into public.player_registrations (player_id, season_id, ifa_player_no, ifa_team_no) values (v, p_season, p->>'ifa_player_no', nullif(p->>'ifa_team_no', ''))
    on conflict (player_id, season_id) do update set ifa_player_no = excluded.ifa_player_no, ifa_team_no = coalesce(excluded.ifa_team_no, public.player_registrations.ifa_team_no);
  end if;
  select id into v_team from public.teams where project_id = p_project and name = trim(p->>'team');
  if v_team is not null then
    insert into public.team_players (team_id, season_id, player_id, status, years_at_club, minutes_target, loan_club, notes, source)
    values (v_team, p_season, v, coalesce((p->>'status')::public.squad_status, 'active'), (p->>'years_at_club')::int,
            (p->>'minutes_target')::numeric, nullif(p->>'loan_club', ''), nullif(p->>'notes', ''), 'sheet')
    on conflict (team_id, season_id, player_id) do update
      set status = excluded.status, years_at_club = coalesce(excluded.years_at_club, public.team_players.years_at_club),
          minutes_target = coalesce(excluded.minutes_target, public.team_players.minutes_target),
          loan_club = coalesce(excluded.loan_club, public.team_players.loan_club);
  end if;
  return v;
end $$;
revoke execute on function public.import_roster_row(uuid,uuid,jsonb) from public, anon, authenticated;

-- A whole file at once: every row is kept as the sheet wrote it, and the rows that describe a player also find or make him.
-- Called by an admin from the first-load screen, or by the sync function (service role) with the project named.
create or replace function public.import_sheet_rows(p_file text, p_rows jsonb, p_project uuid default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_proj uuid := p_project; v_season uuid; r jsonb; v_player uuid; v_rows int := 0;
begin
  if auth.uid() is not null then
    if not public.is_admin() then raise exception 'not_allowed'; end if;
    v_proj := public.my_project();
  end if;
  if v_proj is null then raise exception 'project_required'; end if;
  select id into v_season from public.seasons where project_id = v_proj and is_current;
  for r in select * from jsonb_array_elements(p_rows) loop
    v_player := null;
    if jsonb_typeof(r->'roster') = 'object' then
      v_player := public.import_roster_row(v_proj, v_season, r->'roster');
    end if;
    insert into public.sheet_rows (project_id, file_path, sheet, row_key, player_id, kind, data)
    values (v_proj, p_file, r->>'sheet', r->>'key', v_player, r->>'kind', coalesce(r->'data', '{}'::jsonb))
    on conflict (project_id, file_path, sheet, row_key) do update
      set player_id = excluded.player_id, kind = excluded.kind, data = excluded.data, read_at = now();
    v_rows := v_rows + 1;
  end loop;
  return jsonb_build_object('rows', v_rows,
    'players', (select count(*) from public.players where project_id = v_proj),
    'squad', (select count(*) from public.team_players where season_id = v_season));
end $$;
revoke execute on function public.import_sheet_rows(text,jsonb,uuid) from public, anon;
grant execute on function public.import_sheet_rows(text,jsonb,uuid) to authenticated, service_role;

-- The squad of a team in a season, one row per player, for the Squads and Players screens.
drop function if exists public.squad_list(uuid, uuid);   -- 0005 widens what it returns, so it cannot be replaced in place
create or replace function public.squad_list(p_season uuid, p_team uuid default null)
returns table (player_id uuid, full_name text, birth_date date, team_id uuid, team_name text, status public.squad_status,
               years_at_club int, minutes_target numeric, loan_club text, ifa_player_no text)
language sql stable security definer set search_path = public as $$
  select p.id, p.full_name, p.birth_date, t.id, t.name, tp.status, tp.years_at_club, tp.minutes_target, tp.loan_club, r.ifa_player_no
    from public.team_players tp
    join public.players p on p.id = tp.player_id
    join public.teams t on t.id = tp.team_id
    left join public.player_registrations r on r.player_id = p.id and r.season_id = tp.season_id
   where tp.season_id = p_season and t.project_id = public.my_project() and public.can('players')
     and (p_team is null or tp.team_id = p_team)
     and (public.all_teams_mine() or tp.team_id = any (public.my_team_ids()))
   order by t.sort, p.full_name
$$;

-- ───────────────────────── Row level security ─────────────────────────
alter table public.players enable row level security;
alter table public.player_aliases enable row level security;
alter table public.player_private enable row level security;
alter table public.player_guardians enable row level security;
alter table public.player_registrations enable row level security;
alter table public.team_players enable row level security;
alter table public.sheet_rows enable row level security;
alter table public.unmatched_names enable row level security;

drop policy if exists players_read on public.players;
create policy players_read on public.players for select to authenticated
  using (project_id = (select public.my_project()) and (select public.can('players'))
         and ((select public.all_teams_mine()) or public.player_in_scope(id)));
drop policy if exists players_write on public.players;
create policy players_write on public.players for all to authenticated
  using (project_id = (select public.my_project()) and (select public.can('players', 2)) and ((select public.all_teams_mine()) or public.player_in_scope(id)))
  with check (project_id = (select public.my_project()) and (select public.can('players', 2)));

drop policy if exists aliases_read on public.player_aliases;
create policy aliases_read on public.player_aliases for select to authenticated
  using (exists (select 1 from public.players p where p.id = player_id));

drop policy if exists private_read on public.player_private;
create policy private_read on public.player_private for select to authenticated
  using (project_id = (select public.my_project()) and (select public.can('private')));
drop policy if exists private_write on public.player_private;
create policy private_write on public.player_private for all to authenticated
  using (project_id = (select public.my_project()) and (select public.can('private', 2)))
  with check (project_id = (select public.my_project()) and (select public.can('private', 2)));

drop policy if exists guardians_read on public.player_guardians;
create policy guardians_read on public.player_guardians for select to authenticated
  using (project_id = (select public.my_project()) and (select public.can('private')));
drop policy if exists guardians_write on public.player_guardians;
create policy guardians_write on public.player_guardians for all to authenticated
  using (project_id = (select public.my_project()) and (select public.can('private', 2)))
  with check (project_id = (select public.my_project()) and (select public.can('private', 2)));

drop policy if exists registrations_read on public.player_registrations;
create policy registrations_read on public.player_registrations for select to authenticated
  using (exists (select 1 from public.players p where p.id = player_id));

drop policy if exists team_players_read on public.team_players;
create policy team_players_read on public.team_players for select to authenticated
  using ((select public.can('squads')) and exists (select 1 from public.teams t where t.id = team_id and t.project_id = (select public.my_project()))
         and ((select public.all_teams_mine()) or team_id = any ((select public.my_team_ids())::uuid[])));
drop policy if exists team_players_write on public.team_players;
create policy team_players_write on public.team_players for all to authenticated
  using ((select public.can('squads', 2)) and exists (select 1 from public.teams t where t.id = team_id and t.project_id = (select public.my_project()))
         and ((select public.all_teams_mine()) or team_id = any ((select public.my_team_ids())::uuid[])))
  with check ((select public.can('squads', 2)) and exists (select 1 from public.teams t where t.id = team_id and t.project_id = (select public.my_project())));

-- what the sheets said holds pay and contract terms: the contracts area
drop policy if exists sheet_rows_read on public.sheet_rows;
create policy sheet_rows_read on public.sheet_rows for select to authenticated
  using (project_id = (select public.my_project()) and (select public.can('contracts')));
drop policy if exists unmatched_read on public.unmatched_names;
create policy unmatched_read on public.unmatched_names for select to authenticated
  using (project_id = (select public.my_project()) and (select public.is_admin()));
