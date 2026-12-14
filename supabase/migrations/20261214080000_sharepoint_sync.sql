-- Hadera Next · stage 9a · the SharePoint sync
-- The club's folder ("Hadera System" in the Documents library of its SharePoint) is read by the Edge Function
-- sharepoint-sync, driven by the database exactly like the reader and the pushes: pg_cron runs sync_tick every 5 minutes,
-- a run gets a single-use ticket, pg_net posts it to the function, the function opens it with the service role, answers
-- 202 and works in the background, calling the service-role entry points below.
-- The sync only READS from SharePoint. What it finds goes through the same rows and the same chain as the manual load of
-- the Files screen (files keyed by path, the same storage path, import_sheet_rows per workbook, files_link_players,
-- contracts_build, payments_build, the review list), so a folder synced and a folder loaded by hand give the same result.
-- A file that left the folder is marked removed (removed_at), never deleted. Nothing a person decided is overwritten: the
-- build functions already guarantee that, and the sync only goes through them.
-- Contract files that are new or changed are read by the existing reader up to a daily limit (sync_auto_read_per_day);
-- above it they wait for a person, who sees the free estimate in the reading panel. Settings live in system_config (no
-- secrets: the Microsoft keys are environment values of the function only). Safe to run again.

-- ───────────────────────── A. Settings ─────────────────────────
insert into public.system_config (key, value) values
  ('sp_host', 'haderafc.sharepoint.com'), ('sp_site_path', ''), ('sp_library', 'Documents'), ('sp_folder', 'Hadera System'),
  ('sync_every_minutes', '15'), ('sync_auto_read_per_day', '10'), ('sync_budget_seconds', '100')
on conflict (key) do nothing;

-- ───────────────────────── B. State, runs, items ─────────────────────────
alter table public.files add column if not exists sp_hash text;               -- quickXorHash of the content as SharePoint gave it
alter table public.files add column if not exists sp_etag text;
alter table public.files add column if not exists sync_round uuid;            -- the last enumeration round that saw it
alter table public.files add column if not exists sync_run uuid;              -- the last sync run that registered it
alter table public.files add column if not exists sync_read_wanted_at timestamptz;   -- new or changed by the sync: to be read
create index if not exists files_sp_item on public.files (project_id, sp_item_id) where sp_item_id is not null;

alter table public.sync_state add column if not exists site_id text;
alter table public.sync_state add column if not exists drive_id text;
alter table public.sync_state add column if not exists folder_item_id text;
alter table public.sync_state add column if not exists next_link text;         -- a round under way: where it continues
alter table public.sync_state add column if not exists round_id uuid;
alter table public.sync_state add column if not exists round_full boolean not null default false;
alter table public.sync_state add column if not exists round_started_at timestamptz;
alter table public.sync_state add column if not exists last_ok_at timestamptz;
alter table public.sync_state add column if not exists last_error_code text;
alter table public.sync_state add column if not exists last_graph_code text;
alter table public.sync_state add column if not exists not_set_up_at timestamptz;
alter table public.sync_state add column if not exists missing text[];
alter table public.sync_state add column if not exists fail_streak int not null default 0;
alter table public.sync_state add column if not exists error_notified boolean not null default false;
alter table public.sync_state add column if not exists last_check jsonb;
insert into public.sync_state (project_id) select id from public.projects on conflict do nothing;

alter table public.sync_runs add column if not exists mode text not null default 'sync';
alter table public.sync_runs add column if not exists trigger text not null default 'files';   -- files (manual load), clock, person
alter table public.sync_runs add column if not exists status text;            -- running, ok, partial, failed, not_set_up (null: a manual load)
alter table public.sync_runs add column if not exists files_removed int not null default 0;
alter table public.sync_runs add column if not exists files_moved int not null default 0;
alter table public.sync_runs add column if not exists files_failed int not null default 0;
alter table public.sync_runs add column if not exists bytes_downloaded bigint not null default 0;
alter table public.sync_runs add column if not exists contracts_queued int not null default 0;
alter table public.sync_runs add column if not exists contracts_waiting int not null default 0;
alter table public.sync_runs add column if not exists duration_ms int;
alter table public.sync_runs add column if not exists error_code text;
alter table public.sync_runs add column if not exists graph_code text;
alter table public.sync_runs add column if not exists steps jsonb;
alter table public.sync_runs add column if not exists resyncs int not null default 0;
alter table public.sync_runs add column if not exists ticket uuid;
alter table public.sync_runs add column if not exists ticket_expires_at timestamptz;
alter table public.sync_runs add column if not exists opened_at timestamptz;
alter table public.sync_runs add column if not exists last_beat_at timestamptz;
create unique index if not exists sync_runs_ticket on public.sync_runs (ticket) where ticket is not null;
create unique index if not exists sync_runs_one_running on public.sync_runs (project_id) where status = 'running';
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'sync_runs_mode_ok') then
    alter table public.sync_runs add constraint sync_runs_mode_ok check (mode in ('sync', 'check'));
  end if;
  if not exists (select 1 from pg_constraint where conname = 'sync_runs_trigger_ok') then
    alter table public.sync_runs add constraint sync_runs_trigger_ok check (trigger in ('files', 'clock', 'person'));
  end if;
  if not exists (select 1 from pg_constraint where conname = 'sync_runs_status_ok') then
    alter table public.sync_runs add constraint sync_runs_status_ok check (status is null or status in ('running', 'ok', 'partial', 'failed', 'not_set_up'));
  end if;
end $$;

-- Every item of the library the delta feed told about, by its id: the delta feed gives no paths, so a path is found by
-- walking up the parents to the club's folder. Names only, never contents.
create table if not exists public.sync_items (
  project_id uuid not null references public.projects(id) on delete cascade,
  item_id text not null,
  parent_id text,
  name text,
  is_folder boolean not null default false,
  deleted boolean not null default false,
  size bigint,
  modified_at timestamptz,
  hash text,
  etag text,
  seen_round uuid,
  updated_at timestamptz not null default now(),
  primary key (project_id, item_id)
);
create index if not exists sync_items_parent on public.sync_items (project_id, parent_id);

-- What the sync sent to the reader, per day: the daily limit counts these.
create table if not exists public.sync_read_log (
  project_id uuid not null references public.projects(id) on delete cascade,
  file_id uuid not null references public.files(id) on delete cascade,
  day date not null,
  at timestamptz not null default now(),
  primary key (project_id, file_id, day)
);

-- ───────────────────────── C. One place for what a path means ─────────────────────────
-- Name, extension, top folder, player folder and kind of a path inside the club's folder (as files_register has always
-- worked them out).
create or replace function public.files_parts(p_path text, out name text, out ext text, out folder text, out player_folder text, out kind text)
language plpgsql immutable set search_path = public, extensions as $$
declare v_parts text[] := string_to_array(p_path, '/'); v_n int;
begin
  v_n := array_length(v_parts, 1);
  name := v_parts[v_n];
  ext := lower(substring(v_parts[v_n] from '\.([A-Za-z0-9]+)$'));
  kind := case when ext in ('xls','xlsx','xlsm') then 'sheet' when ext = 'pdf' and v_n >= 3 then 'contract' else 'other' end;
  folder := case when v_n >= 2 then v_parts[1] end;
  player_folder := case when v_n >= 3 then v_parts[v_n - 1] end;
end $$;

-- What the manual load leaves out (src/lib/load.ts): hidden files, Office lock files, desktop.ini and Thumbs.db.
create or replace function public.sync_path_ok(p_path text) returns boolean
language sql immutable set search_path = public, extensions as $$
  select coalesce(p_path, '') <> '' and not exists (select 1 from unnest(string_to_array(p_path, '/')) s
                                                     where s = '' or s like '.%' or s like '~$%' or s in ('desktop.ini', 'Thumbs.db'))
$$;

-- files_register of 0003, the same rules through files_parts. One addition: a file sent again by hand forgets the
-- content hash the sync knew, so the sync compares it afresh.
create or replace function public.files_register(p_files jsonb) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare v_proj uuid := public.my_project(); v_run uuid; f jsonb; v_path text; v_p record;
  v_id uuid; v_old public.files; v_upload boolean; v_new int := 0; v_changed int := 0; v_out jsonb := '[]'::jsonb;
begin
  if not public.is_admin() then raise exception 'err.admin_only'; end if;
  insert into public.sync_runs (project_id, kind, started_by) values (v_proj, 'manual', auth.uid()) returning id into v_run;
  for f in select * from jsonb_array_elements(p_files) loop
    v_path := trim(both '/' from coalesce(f->>'path', ''));
    if v_path = '' then continue; end if;
    select * into v_p from public.files_parts(v_path);
    select * into v_old from public.files where project_id = v_proj and path = v_path;
    if v_old.id is null then
      insert into public.files (project_id, path, name, ext, folder, player_folder, kind, size, modified_at)
      values (v_proj, v_path, v_p.name, v_p.ext, v_p.folder, v_p.player_folder, v_p.kind, (f->>'size')::bigint, (f->>'modified')::timestamptz)
      returning id into v_id;
      update public.files set storage_path = v_proj::text || '/' || v_id::text || '.' || coalesce(v_p.ext, 'bin') where id = v_id;
      v_new := v_new + 1; v_upload := true;
    else
      v_id := v_old.id;
      v_upload := v_old.uploaded_at is null or v_old.size is distinct from (f->>'size')::bigint or v_old.modified_at is distinct from (f->>'modified')::timestamptz;
      if v_upload and v_old.uploaded_at is not null then v_changed := v_changed + 1; end if;
      update public.files set size = (f->>'size')::bigint, modified_at = (f->>'modified')::timestamptz, kind = v_p.kind, removed_at = null,
             sp_hash = case when v_upload then null else sp_hash end, updated_at = now() where id = v_id;
    end if;
    v_out := v_out || jsonb_build_object('id', v_id, 'path', v_path, 'kind', v_p.kind, 'upload', v_upload,
      'storage_path', v_proj::text || '/' || v_id::text || '.' || coalesce(v_p.ext, 'bin'));
  end loop;
  update public.sync_runs set files_seen = jsonb_array_length(v_out), files_new = v_new, files_changed = v_changed where id = v_run;
  return jsonb_build_object('run_id', v_run, 'files', v_out);
end $$;

-- files_link_players of stage 6 for any project (the sync has no signed-in person); the screen's function is the same
-- check as before around it.
create or replace function public.files_link_players_inner(p_project uuid) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare v_proj uuid := p_project; v_season uuid; v_seniors uuid; r record; v_name text; v_player uuid; v_left boolean; v_words text[]; v_n int; v_c uuid;
  v_linked int := 0; v_made int := 0; v_unknown int := 0; v_file uuid;
begin
  if v_proj is null then raise exception 'err.project_required'; end if;
  select id into v_season from public.seasons where project_id = v_proj and is_current;
  select t.id into v_seniors from public.teams t join public.departments d on d.id = t.department_id where t.project_id = v_proj and d.code = 'seniors' order by t.sort limit 1;
  for r in select distinct folder, player_folder from public.files
            where project_id = v_proj and kind = 'contract' and player_id is null and removed_at is null and player_folder is not null loop
    v_left := r.player_folder like '%נגרע%';
    v_name := public.person_from_folder(r.player_folder);
    if public.name_key(v_name) = '' then continue; end if;
    v_player := public.match_player(v_proj, v_name);
    if v_player is null then
      v_words := string_to_array(public.name_key(v_name), ' ');
      select count(distinct x.id), min(x.id::text)::uuid into v_n, v_c from (
        select p.id, p.name_key k from public.players p where p.project_id = v_proj
        union all select a.player_id, a.name_key from public.player_aliases a join public.players p on p.id = a.player_id where p.project_id = v_proj) x
       where array_length(v_words, 1) >= 2 and array_length(string_to_array(x.k, ' '), 1) >= 2
         and (string_to_array(x.k, ' ') <@ v_words or v_words <@ string_to_array(x.k, ' '));
      if v_n = 1 then
        v_player := v_c;
        insert into public.player_aliases (player_id, alias, name_key) values (v_player, v_name, public.name_key(v_name)) on conflict do nothing;
      end if;
    end if;
    if v_player is null and r.folder like '%בוגרים%' and v_seniors is not null then
      insert into public.players (project_id, full_name) values (v_proj, v_name) returning id into v_player;
      insert into public.team_players (team_id, season_id, player_id, status, source)
      values (v_seniors, v_season, v_player, case when v_left then 'released' else 'active' end::public.squad_status, 'document') on conflict do nothing;
      v_made := v_made + 1;
    end if;
    if v_player is null then
      insert into public.unmatched_names (project_id, source, name, name_key, candidates)
      values (v_proj, r.folder, r.player_folder, public.name_key(v_name), coalesce(array(
        select p.id from public.players p where p.project_id = v_proj
           and (select count(*) from unnest(v_words) w where w = any (string_to_array(p.name_key, ' '))) >= 2 limit 5), '{}'))
      on conflict do nothing;
      v_unknown := v_unknown + 1;
    else
      update public.files set player_id = v_player where project_id = v_proj and kind = 'contract' and folder is not distinct from r.folder and player_folder = r.player_folder;
      delete from public.unmatched_names where project_id = v_proj and source = r.folder and name = r.player_folder;
      v_linked := v_linked + 1;
    end if;
  end loop;
  perform public.players_fix_names_inner(v_proj);
  for v_file in select r2.file_id from public.doc_reads r2 join public.files f on f.id = r2.file_id
                 where r2.project_id = v_proj and r2.status = 'done' and f.player_id is not null and f.removed_at is null
                   and not exists (select 1 from public.contract_claims cl where cl.file_id = r2.file_id) loop
    perform public.doc_apply_inner(v_file);
  end loop;
  perform public.review_after(v_proj);
  return jsonb_build_object('linked', v_linked, 'made', v_made, 'unknown', v_unknown);
end $$;

create or replace function public.files_link_players() returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
begin
  if not public.is_admin() then raise exception 'err.admin_only'; end if;
  return public.files_link_players_inner(public.my_project());
end $$;

-- ───────────────────────── D. Notifications ─────────────────────────
insert into public.notification_types (code, area, grp, admin_only, in_app_default, push_default, severity, sort) values
  ('sync.error',   'settings', 'system', true, true, true,  'high', 130),
  ('sync.changes', 'settings', 'system', true, true, false, 'low',  140)
on conflict (code) do update set area = excluded.area, grp = excluded.grp, admin_only = excluded.admin_only,
  in_app_default = excluded.in_app_default, push_default = excluded.push_default, severity = excluded.severity, sort = excluded.sort;

-- ───────────────────────── E. Starting runs ─────────────────────────
-- A run that stopped reporting for 10 minutes is closed as failed (the function is gone: crashed, or past the platform's
-- limit). Three failures in a row tell the owners and admins once, until a run succeeds again.
create or replace function public.sync_failed_inner(p_project uuid, p_run uuid, p_code text, p_graph text) returns void
language plpgsql security definer set search_path = public, extensions as $$
declare s public.sync_state;
begin
  update public.sync_state set connection = 'error', last_error = p_code, last_error_code = p_code, last_graph_code = p_graph,
         fail_streak = fail_streak + 1 where project_id = p_project returning * into s;
  if s.fail_streak >= 3 and not s.error_notified then
    perform public.ai_notify(p_project, 'sync.error', 'sync.error:' || p_run::text,
                             jsonb_strip_nulls(jsonb_build_object('code', p_code, 'graph', p_graph, 'times', s.fail_streak)), '/sync');
    update public.sync_state set error_notified = true where project_id = p_project;
  end if;
end $$;

create or replace function public.sync_reap_inner(p_project uuid) returns int
language plpgsql security definer set search_path = public, extensions as $$
declare r public.sync_runs; v_n int := 0;
begin
  for r in select * from public.sync_runs where project_id = p_project and status = 'running'
              and coalesce(last_beat_at, started_at) < now() - interval '10 minutes' for update loop
    update public.sync_runs set status = 'failed', error_code = 'err.sync_timeout', error = 'err.sync_timeout', finished_at = now(),
           ticket = null, ticket_expires_at = null, duration_ms = (extract(epoch from now() - started_at) * 1000)::int where id = r.id;
    perform public.sync_failed_inner(p_project, r.id, 'err.sync_timeout', null);
    v_n := v_n + 1;
  end loop;
  return v_n;
end $$;

-- A run of one project: a ticket, and a post to the function. One run at a time per project.
create or replace function public.sync_start_inner(p_project uuid, p_mode text, p_trigger text, p_user uuid) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare v_url text := public.doc_config('functions_url'); v_run public.sync_runs;
begin
  if p_project is null then raise exception 'err.project_required'; end if;
  if p_mode not in ('sync', 'check') then raise exception 'err.mode_unknown'; end if;
  perform pg_advisory_xact_lock(hashtext('sync:' || p_project::text));
  perform public.sync_reap_inner(p_project);
  select * into v_run from public.sync_runs where project_id = p_project and status = 'running';
  if v_run.id is not null then return jsonb_build_object('status', 'busy', 'run_id', v_run.id); end if;
  if v_url is null then return jsonb_build_object('status', 'no_url'); end if;
  insert into public.sync_runs (project_id, kind, mode, trigger, status, started_by, ticket, ticket_expires_at, last_beat_at)
  values (p_project, 'auto', p_mode, p_trigger, 'running', p_user, gen_random_uuid(), now() + interval '10 minutes', now())
  returning * into v_run;
  perform net.http_post(url := v_url || '/sharepoint-sync', body := jsonb_build_object('ticket', v_run.ticket),
                        headers := '{"Content-Type":"application/json"}'::jsonb, timeout_milliseconds := 5000);
  return jsonb_build_object('status', 'started', 'run_id', v_run.id);
end $$;

-- When the clock starts the next sync: none running; the connection was not reported "not set up" in the last hour;
-- and either a round is half done (it continues at once) or sync_every_minutes passed since the last sync started.
create or replace function public.sync_due_at(p_project uuid) returns timestamptz
language plpgsql stable security definer set search_path = public, extensions as $$
declare s public.sync_state; v_last public.sync_runs; v_every int;
begin
  select * into s from public.sync_state where project_id = p_project;
  v_every := greatest(coalesce(nullif(public.doc_config('sync_every_minutes'), '')::int, 15), 5);
  select * into v_last from public.sync_runs where project_id = p_project and mode = 'sync' and trigger <> 'files' order by started_at desc limit 1;
  if s.not_set_up_at is not null and s.not_set_up_at > now() - interval '1 hour' then return s.not_set_up_at + interval '1 hour'; end if;
  if s.next_link is not null or v_last.status = 'partial' then return now(); end if;
  if v_last.id is null then return now(); end if;
  return v_last.started_at + make_interval(mins => v_every);
end $$;

create or replace function public.sync_tick_inner(p_project uuid) returns text
language plpgsql security definer set search_path = public, extensions as $$
declare v jsonb;
begin
  perform public.sync_reap_inner(p_project);
  if exists (select 1 from public.sync_runs where project_id = p_project and status = 'running') then return 'running'; end if;
  if public.sync_due_at(p_project) > now() then return 'waiting'; end if;
  v := public.sync_start_inner(p_project, 'sync', 'clock', null);
  return v->>'status';
end $$;

-- for pg_cron, every 5 minutes
create or replace function public.sync_tick() returns void
language plpgsql security definer set search_path = public, extensions as $$
declare v uuid;
begin
  for v in select id from public.projects where is_active loop
    begin
      perform public.sync_tick_inner(v);
    exception when others then raise warning 'sync_tick %: %', v, sqlerrm;
    end;
  end loop;
end $$;

-- "סנכרן עכשיו" and "בדוק חיבור": owner and admin
create or replace function public.sync_request() returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare v jsonb;
begin
  if not public.is_admin() then raise exception 'err.admin_only'; end if;
  v := public.sync_start_inner(public.my_project(), 'sync', 'person', auth.uid());
  if v->>'status' = 'busy' then raise exception 'err.sync_busy'; end if;
  if v->>'status' = 'no_url' then raise exception 'err.no_functions_url'; end if;
  perform public.audit('sync.request', 'sync_run', v->>'run_id');
  return v;
end $$;

create or replace function public.sync_check() returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare v jsonb;
begin
  if not public.is_admin() then raise exception 'err.admin_only'; end if;
  v := public.sync_start_inner(public.my_project(), 'check', 'person', auth.uid());
  if v->>'status' = 'busy' then raise exception 'err.sync_busy'; end if;
  if v->>'status' = 'no_url' then raise exception 'err.no_functions_url'; end if;
  perform public.audit('sync.check', 'sync_run', v->>'run_id');
  return v;
end $$;

-- ───────────────────────── F. What the screen shows, and the settings ─────────────────────────
create or replace function public.sync_settings_get() returns jsonb
language sql stable security definer set search_path = public, extensions as $$
  select jsonb_build_object(
    'host', coalesce(public.doc_config('sp_host'), ''), 'site_path', coalesce(public.doc_config('sp_site_path'), ''),
    'library', coalesce(public.doc_config('sp_library'), ''), 'folder', coalesce(public.doc_config('sp_folder'), ''),
    'every_minutes', coalesce(nullif(public.doc_config('sync_every_minutes'), '')::int, 15),
    'auto_read_per_day', coalesce(nullif(public.doc_config('sync_auto_read_per_day'), '')::int, 10))
$$;

create or replace function public.sync_status() returns jsonb
language plpgsql stable security definer set search_path = public, extensions as $$
declare v_proj uuid := public.my_project(); s public.sync_state; v_tz text; v_due timestamptz; v_running jsonb; v_today date;
begin
  if not public.can('sync') then raise exception 'err.not_allowed'; end if;
  select * into s from public.sync_state where project_id = v_proj;
  select coalesce(timezone, 'Asia/Jerusalem') into v_tz from public.projects where id = v_proj;
  v_today := (now() at time zone v_tz)::date;
  select jsonb_build_object('id', r.id, 'mode', r.mode, 'trigger', r.trigger, 'started_at', r.started_at, 'files_seen', r.files_seen,
                            'files_uploaded', r.files_uploaded, 'bytes_downloaded', r.bytes_downloaded, 'steps', r.steps)
    into v_running from public.sync_runs r where r.project_id = v_proj and r.status = 'running';
  v_due := public.sync_due_at(v_proj);
  -- the clock looks every 5 minutes: the next run is at the first look after it is due
  if v_due is not null then
    v_due := to_timestamp(ceil(extract(epoch from greatest(v_due, now())) / 300) * 300);
  end if;
  return jsonb_build_object(
    'connection', coalesce(s.connection, 'not_configured'),
    'set_up', s.not_set_up_at is null and s.last_ok_at is not null,
    'missing', coalesce(to_jsonb(s.missing), '[]'::jsonb),
    'not_set_up_at', s.not_set_up_at, 'last_ok_at', s.last_ok_at, 'last_sync_at', s.last_sync_at, 'last_manual_at', s.last_manual_at,
    'last_error_code', s.last_error_code, 'last_graph_code', s.last_graph_code, 'fail_streak', coalesce(s.fail_streak, 0),
    'round_open', s.next_link is not null, 'last_check', s.last_check, 'checked_at', s.checked_at,
    'running', v_running, 'next_run_at', case when v_running is null then v_due end,
    'can_edit', public.is_admin(), 'settings', public.sync_settings_get(),
    'read_today', (select count(*) from public.sync_read_log l where l.project_id = v_proj and l.day = v_today),
    'read_waiting', (select count(*) from public.files f where f.project_id = v_proj and f.sync_read_wanted_at is not null and f.removed_at is null),
    'runs', coalesce((select jsonb_agg(x order by x.started_at desc) from (
        select r.id, r.kind, r.mode, r.trigger, r.status, r.started_at, r.finished_at, r.files_seen, r.files_new, r.files_changed, r.files_removed,
               r.files_moved, r.files_uploaded, r.files_failed, r.bytes_downloaded, r.sheets_read, r.rows_read, r.contracts_queued, r.contracts_waiting,
               r.duration_ms, r.error, r.error_code, r.graph_code
          from public.sync_runs r where r.project_id = v_proj order by r.started_at desc limit 20) x), '[]'::jsonb));
end $$;

-- The owner or an admin changes where the folder is, how often, and how many contracts a day are read by themselves.
-- A new place starts a full enumeration; the manual load follows the same folder name.
create or replace function public.sync_settings_set(p jsonb) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare v_proj uuid := public.my_project(); k text; v text; v_moved boolean := false; v_n int;
begin
  if not public.is_admin() then raise exception 'err.admin_only'; end if;
  if p is null or jsonb_typeof(p) <> 'object' then raise exception 'err.value_invalid'; end if;
  for k in select jsonb_object_keys(p) loop
    v := trim(coalesce(p->>k, ''));
    if k = 'every_minutes' then
      begin v_n := v::int; exception when others then raise exception 'err.sync_every_invalid'; end;
      if v_n is null or v_n < 5 or v_n > 1440 then raise exception 'err.sync_every_invalid'; end if;
      insert into public.system_config (key, value) values ('sync_every_minutes', v_n::text) on conflict (key) do update set value = excluded.value;
    elsif k = 'auto_read_per_day' then
      begin v_n := v::int; exception when others then raise exception 'err.sync_reads_invalid'; end;
      if v_n is null or v_n < 0 or v_n > 200 then raise exception 'err.sync_reads_invalid'; end if;
      insert into public.system_config (key, value) values ('sync_auto_read_per_day', v_n::text) on conflict (key) do update set value = excluded.value;
    elsif k in ('host', 'site_path', 'library', 'folder') then
      v := trim(both '/' from v);
      if k = 'host' and v !~ '^[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+$' then raise exception 'err.sync_host_invalid'; end if;
      if k in ('library', 'folder') and v = '' then raise exception 'err.sync_folder_invalid'; end if;
      if length(v) > 300 or v ~ '[\\:*?"<>|#%]' then raise exception 'err.sync_folder_invalid'; end if;
      if v is distinct from public.doc_config('sp_' || k) then
        insert into public.system_config (key, value) values ('sp_' || k, v) on conflict (key) do update set value = excluded.value;
        v_moved := true;
        if k = 'folder' then update public.projects set sharepoint_root = split_part(v, '/', array_length(string_to_array(v, '/'), 1)) where id = v_proj; end if;
      end if;
    else
      raise exception 'err.value_invalid';
    end if;
  end loop;
  if v_moved then
    update public.sync_state set site_id = null, drive_id = null, folder_item_id = null, delta_link = null, next_link = null,
           round_id = null, round_full = false where project_id = v_proj;
  end if;
  perform public.audit('sync.settings', 'project', v_proj::text, p);
  return public.sync_settings_get();
end $$;

-- ───────────────────────── G. The function's way in ─────────────────────────
-- A run the function holds: opened by its ticket, still running. Every call says the function is alive.
create or replace function public.sync_run_live(p_run uuid) returns public.sync_runs
language plpgsql security definer set search_path = public, extensions as $$
declare r public.sync_runs;
begin
  update public.sync_runs set last_beat_at = now() where id = p_run and status = 'running' and opened_at is not null returning * into r;
  if r.id is null then raise exception 'err.ticket'; end if;
  return r;
end $$;

-- The ticket, good once, for 10 minutes. Gives the place to read (no secret: the keys are the function's own) and what
-- the sheet reader needs (the club's teams and the season's first year), as the manual load gives it in the browser.
create or replace function public.sync_ticket_open(p_ticket uuid) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare r public.sync_runs; s public.sync_state; v_season date;
begin
  select * into r from public.sync_runs where ticket = p_ticket and status = 'running' and opened_at is null and ticket_expires_at > now() for update;
  if r.id is null or p_ticket is null then raise exception 'err.ticket'; end if;
  update public.sync_runs set ticket = null, ticket_expires_at = null, opened_at = now(), last_beat_at = now() where id = r.id;
  select * into s from public.sync_state where project_id = r.project_id;
  select starts_on into v_season from public.seasons where project_id = r.project_id and is_current;
  return jsonb_build_object('run_id', r.id, 'mode', r.mode,
    'config', public.sync_settings_get(),
    'budget_ms', greatest(coalesce(nullif(public.doc_config('sync_budget_seconds'), '')::int, 100), 20) * 1000,
    'state', jsonb_build_object('site_id', s.site_id, 'drive_id', s.drive_id, 'folder_item_id', s.folder_item_id,
                                'delta_link', s.delta_link, 'next_link', s.next_link),
    'teams', coalesce((select jsonb_agg(t.name order by t.sort) from public.teams t where t.project_id = r.project_id), '[]'::jsonb),
    'season_start_year', extract(year from v_season)::int);
end $$;

-- Where the folder is now. Another library or another folder than before: the next round reads everything again.
create or replace function public.sync_resolved(p_run uuid, p_site text, p_drive text, p_folder text) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare r public.sync_runs := public.sync_run_live(p_run); s public.sync_state; v_reset boolean;
begin
  if coalesce(p_drive, '') = '' or coalesce(p_folder, '') = '' then raise exception 'err.value_invalid'; end if;
  select * into s from public.sync_state where project_id = r.project_id for update;
  v_reset := s.drive_id is distinct from p_drive or s.folder_item_id is distinct from p_folder;
  update public.sync_state set site_id = p_site, drive_id = p_drive, folder_item_id = p_folder,
         delta_link = case when v_reset then null else delta_link end, next_link = case when v_reset then null else next_link end,
         round_id = case when v_reset then null else round_id end, round_full = case when v_reset then false else round_full end
   where project_id = r.project_id;
  return jsonb_build_object('reset', v_reset, 'delta_link', case when v_reset then null else s.delta_link end,
                            'next_link', case when v_reset then null else s.next_link end);
end $$;

-- 410 from the delta feed: the saved link is no good any more. The next round enumerates everything from scratch.
create or replace function public.sync_resync(p_run uuid) returns void
language plpgsql security definer set search_path = public, extensions as $$
declare r public.sync_runs := public.sync_run_live(p_run);
begin
  update public.sync_state set delta_link = null, next_link = null, round_id = null, round_full = false where project_id = r.project_id;
  update public.sync_runs set resyncs = resyncs + 1 where id = r.id;
end $$;

-- A file out of the folder: removed, never deleted. What a reading of it said no longer speaks for a contract.
create or replace function public.sync_remove_files_inner(p_project uuid, p_ids uuid[]) returns int
language plpgsql security definer set search_path = public, extensions as $$
declare v_id uuid; v_n int := 0;
begin
  for v_id in update public.files set removed_at = now(), sync_read_wanted_at = null, updated_at = now()
               where project_id = p_project and id = any (p_ids) and removed_at is null returning id loop
    if exists (select 1 from public.contract_claims where file_id = v_id) then perform public.doc_apply_inner(v_id); end if;
    -- a reading waiting in a run for a file that is gone does not start
    update public.doc_reads set run_id = null where file_id = v_id and status = 'queued';
    v_n := v_n + 1;
  end loop;
  return v_n;
end $$;

-- One file of the folder, at a path: the same row as the manual load (keyed by path, the same storage path). Says whether
-- its content must be fetched (new, changed, or never stored) and whether a workbook must be read.
create or replace function public.sync_file_register_inner(p_project uuid, p_run uuid, p_round uuid, p_item public.sync_items, p_path text) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare v_p record; v_old public.files; v_at public.files; f public.files; v_new boolean := false; v_changed boolean := false; v_moved boolean := false;
  v_upload boolean; v_parse boolean; v_first boolean;
begin
  select * into v_p from public.files_parts(p_path);
  select * into v_old from public.files where project_id = p_project and sp_item_id = p_item.item_id order by removed_at nulls first, updated_at desc limit 1;
  select * into v_at from public.files where project_id = p_project and path = p_path;
  if v_old.id is not null and v_old.path <> p_path then
    if v_at.id is null then
      -- renamed or moved: the same row goes along (its stored copy and its reading stay); another folder is another player
      update public.files set path = p_path, name = v_p.name, ext = v_p.ext, folder = v_p.folder, player_folder = v_p.player_folder, kind = v_p.kind,
             player_id = case when folder is not distinct from v_p.folder and player_folder is not distinct from v_p.player_folder then player_id end,
             updated_at = now()
       where id = v_old.id returning * into v_at;
      if v_old.folder is distinct from v_p.folder or v_old.player_folder is distinct from v_p.player_folder then
        delete from public.contract_claims where file_id = v_old.id and source = 'document';
      end if;
      v_moved := true;
    else
      -- the new path already has its row: that row is the file now, the old one is gone
      perform public.sync_remove_files_inner(p_project, array[v_old.id]);
    end if;
  end if;
  f := v_at;
  if f.id is null then
    insert into public.files (project_id, path, name, ext, folder, player_folder, kind, size, modified_at, source, sp_item_id, sp_hash, sp_etag)
    values (p_project, p_path, v_p.name, v_p.ext, v_p.folder, v_p.player_folder, v_p.kind, p_item.size, p_item.modified_at, 'sharepoint',
            p_item.item_id, p_item.hash, p_item.etag)
    returning * into f;
    update public.files set storage_path = p_project::text || '/' || f.id::text || '.' || coalesce(v_p.ext, 'bin') where id = f.id returning * into f;
    v_new := true;
  else
    -- first meeting with a row loaded by hand (no hash yet): the size decides, since a copy picked from a computer
    -- carries that computer's dates; after that the content hash decides
    v_first := f.sp_hash is null;
    v_changed := f.uploaded_at is not null and case
      when not v_first and p_item.hash is not null then f.sp_hash is distinct from p_item.hash
      when v_first and f.sp_item_id is null then f.size is distinct from p_item.size
      else f.size is distinct from p_item.size or date_trunc('second', f.modified_at) is distinct from date_trunc('second', p_item.modified_at) end;
    update public.files set kind = v_p.kind, removed_at = null, source = 'sharepoint', sp_item_id = p_item.item_id, sp_hash = p_item.hash, sp_etag = p_item.etag,
           size = case when v_changed or uploaded_at is null then p_item.size else size end,
           modified_at = case when v_changed or uploaded_at is null then p_item.modified_at else modified_at end,
           uploaded_at = case when v_changed then null else uploaded_at end,
           updated_at = now()
     where id = f.id returning * into f;
  end if;
  v_upload := f.uploaded_at is null;
  v_parse := f.kind = 'sheet' and (v_upload or f.read_at is null or f.read_at < f.uploaded_at);
  if f.kind = 'contract' and (v_new or v_changed) then update public.files set sync_read_wanted_at = clock_timestamp() where id = f.id; end if;
  if f.sync_run is distinct from p_run then
    update public.sync_runs set files_seen = files_seen + 1, files_new = files_new + v_new::int, files_changed = files_changed + v_changed::int,
           files_moved = files_moved + v_moved::int where id = p_run;
  end if;
  update public.files set sync_run = p_run, sync_round = coalesce(p_round, sync_round) where id = f.id;
  if not (v_upload or v_parse) then return null; end if;
  return jsonb_build_object('file_id', f.id, 'item_id', p_item.item_id, 'path', p_path, 'kind', f.kind, 'storage_path', f.storage_path,
                            'size', p_item.size, 'upload', v_upload, 'parse', v_parse);
end $$;

-- One page of the delta feed. Every item is kept by id; the files under the club's folder (by walking up the parents)
-- are registered; a file deleted, or no longer under the folder, is removed. Returns the files to fetch or to read.
-- p_items: [{id, name, parent_id, folder, deleted, size, modified, hash, etag}]
create or replace function public.sync_page(p_run uuid, p_items jsonb) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare r public.sync_runs := public.sync_run_live(p_run); s public.sync_state; e jsonb; v_old public.sync_items; v_it public.sync_items;
  v_files text[] := '{}'; v_folders text[] := '{}'; v_aff text[]; x record; v_w jsonb; v_out jsonb := '[]'::jsonb; v_gone uuid[] := '{}';
begin
  if p_items is null or jsonb_typeof(p_items) <> 'array' then raise exception 'err.value_invalid'; end if;
  perform pg_advisory_xact_lock(hashtext('sync_page:' || r.project_id::text));
  select * into s from public.sync_state where project_id = r.project_id for update;
  if s.folder_item_id is null then raise exception 'err.sync_not_resolved'; end if;
  if s.round_id is null then
    update public.sync_state set round_id = gen_random_uuid(), round_full = (delta_link is null), round_started_at = now()
     where project_id = r.project_id returning * into s;
  end if;
  for e in select * from jsonb_array_elements(p_items) loop
    continue when coalesce(e->>'id', '') = '';
    select * into v_old from public.sync_items where project_id = r.project_id and item_id = e->>'id';
    insert into public.sync_items as i (project_id, item_id, parent_id, name, is_folder, deleted, size, modified_at, hash, etag, seen_round, updated_at)
    values (r.project_id, e->>'id', e->>'parent_id', e->>'name', coalesce((e->>'folder')::boolean, false), coalesce((e->>'deleted')::boolean, false),
            (e->>'size')::bigint, (e->>'modified')::timestamptz, e->>'hash', e->>'etag', case when coalesce((e->>'deleted')::boolean, false) then null else s.round_id end, now())
    on conflict (project_id, item_id) do update set
      parent_id = coalesce(excluded.parent_id, i.parent_id), name = coalesce(excluded.name, i.name),
      is_folder = case when excluded.deleted then i.is_folder else excluded.is_folder end, deleted = excluded.deleted,
      size = coalesce(excluded.size, i.size), modified_at = coalesce(excluded.modified_at, i.modified_at),
      hash = case when excluded.deleted then i.hash else excluded.hash end, etag = coalesce(excluded.etag, i.etag),
      seen_round = coalesce(excluded.seen_round, i.seen_round), updated_at = now()
    returning * into v_it;
    if v_it.is_folder then
      -- a folder new, renamed, moved or deleted: the paths below it follow
      if v_old.item_id is null or v_old.name is distinct from v_it.name or v_old.parent_id is distinct from v_it.parent_id or v_old.deleted <> v_it.deleted then
        v_folders := v_folders || v_it.item_id;
      end if;
    else
      v_files := v_files || v_it.item_id;
    end if;
  end loop;
  -- the files touched, and the files below the folders that changed
  with recursive down as (
    select i.item_id, i.is_folder from public.sync_items i where i.project_id = r.project_id and i.item_id = any (v_folders)
    union
    select c.item_id, c.is_folder from public.sync_items c join down d on c.parent_id = d.item_id where c.project_id = r.project_id and d.is_folder)
  select array(select distinct u from unnest(v_files || array(select item_id from down where not is_folder)) u) into v_aff;
  -- the path of each, walking up to the club's folder (null: not under it, or under a deleted folder)
  for x in
    with recursive up as (
      select i.item_id as file_id, i.parent_id as cur, i.name::text as path, 0 as depth
        from public.sync_items i where i.project_id = r.project_id and i.item_id = any (v_aff) and not i.deleted and not i.is_folder and i.name is not null
      union all
      select u.file_id, p.parent_id, p.name || '/' || u.path, u.depth + 1
        from up u join public.sync_items p on p.project_id = r.project_id and p.item_id = u.cur
       where u.cur is distinct from s.folder_item_id and u.depth < 60 and not p.deleted and p.is_folder and p.name is not null)
    select a.item_id, (select up.path from up where up.file_id = a.item_id and up.cur = s.folder_item_id limit 1) as path
      from unnest(v_aff) a(item_id)
  loop
    if x.path is null or not public.sync_path_ok(x.path) then
      v_gone := v_gone || array(select id from public.files where project_id = r.project_id and sp_item_id = x.item_id and removed_at is null);
    else
      select * into v_it from public.sync_items where project_id = r.project_id and item_id = x.item_id;
      v_w := public.sync_file_register_inner(r.project_id, r.id, s.round_id, v_it, x.path);
      if v_w is not null then v_out := v_out || v_w; end if;
    end if;
  end loop;
  if array_length(v_gone, 1) > 0 then
    update public.sync_runs set files_removed = files_removed + public.sync_remove_files_inner(r.project_id, v_gone) where id = r.id;
  end if;
  return jsonb_build_object('work', v_out, 'round_full', s.round_full);
end $$;

-- A page done (its files fetched): the run continues from p_next next time if it must stop. The last page brings the
-- delta link: the round is over. After a round that enumerated everything, what was not seen has left the folder.
create or replace function public.sync_page_done(p_run uuid, p_next text, p_delta text) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare r public.sync_runs := public.sync_run_live(p_run); s public.sync_state; v_gone uuid[]; v_seen int; v_live int; v_removed int := 0;
begin
  select * into s from public.sync_state where project_id = r.project_id for update;
  if coalesce(p_delta, '') = '' then
    update public.sync_state set next_link = nullif(p_next, '') where project_id = r.project_id;
    return jsonb_build_object('round', 'open');
  end if;
  if s.round_full and s.round_id is not null then
    select count(*) into v_seen from public.files where project_id = r.project_id and sync_round = s.round_id;
    select count(*) into v_live from public.files where project_id = r.project_id and removed_at is null;
    -- an empty folder where there were files is far more likely a wrong setting than a club that deleted everything
    if v_seen = 0 and v_live > 0 then raise exception 'err.sync_folder_empty'; end if;
    v_gone := array(select id from public.files where project_id = r.project_id and removed_at is null and sync_round is distinct from s.round_id);
    v_removed := public.sync_remove_files_inner(r.project_id, v_gone);
    update public.sync_items set deleted = true, updated_at = now()
     where project_id = r.project_id and not deleted and seen_round is distinct from s.round_id;
    update public.sync_runs set files_removed = files_removed + v_removed where id = r.id;
  end if;
  update public.sync_state set delta_link = p_delta, next_link = null, round_id = null, round_full = false where project_id = r.project_id;
  return jsonb_build_object('round', 'done', 'removed', v_removed);
end $$;

-- Files the sync registered but could not finish (a download that failed, a run that stopped at its time budget, a
-- workbook not read yet): the delta feed will not send them again, so each run takes them first.
create or replace function public.sync_pending(p_run uuid) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare r public.sync_runs := public.sync_run_live(p_run);
begin
  return coalesce((select jsonb_agg(jsonb_build_object('file_id', f.id, 'item_id', f.sp_item_id, 'path', f.path, 'kind', f.kind, 'storage_path', f.storage_path,
                                                       'size', f.size, 'upload', f.uploaded_at is null,
                                                       'parse', f.kind = 'sheet' and (f.uploaded_at is null or f.read_at is null or f.read_at < f.uploaded_at)) order by f.path)
                     from (select * from public.files f where f.project_id = r.project_id and f.removed_at is null and f.sp_item_id is not null and f.source = 'sharepoint'
                              and (f.uploaded_at is null or (f.kind = 'sheet' and (f.read_at is null or f.read_at < f.uploaded_at)))
                            order by f.path limit 200) f), '[]'::jsonb);
end $$;

-- How far a run is, for the screen while it works: the steps of a check as they pass.
create or replace function public.sync_progress(p_run uuid, p_steps jsonb) returns void
language plpgsql security definer set search_path = public, extensions as $$
declare r public.sync_runs := public.sync_run_live(p_run);
begin
  if jsonb_typeof(p_steps) = 'array' then update public.sync_runs set steps = p_steps where id = r.id; end if;
end $$;

-- A file's content is in the store (the function sent it there with the service role, at the conventional path).
create or replace function public.sync_file_stored(p_run uuid, p_file uuid, p_bytes bigint) returns void
language plpgsql security definer set search_path = public, extensions as $$
declare r public.sync_runs := public.sync_run_live(p_run);
begin
  update public.files set uploaded_at = now(), updated_at = now() where id = p_file and project_id = r.project_id;
  if not found then raise exception 'err.not_found'; end if;
  update public.sync_runs set files_uploaded = files_uploaded + 1, bytes_downloaded = bytes_downloaded + greatest(coalesce(p_bytes, 0), 0) where id = r.id;
end $$;

-- A workbook's rows, read by the same reader as the manual load (sheets.ts), go in through import_sheet_rows.
create or replace function public.sync_sheet(p_run uuid, p_file uuid, p_rows jsonb) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare r public.sync_runs := public.sync_run_live(p_run); f public.files; v jsonb; v_n int;
begin
  select * into f from public.files where id = p_file and project_id = r.project_id and kind = 'sheet' and removed_at is null;
  if f.id is null then raise exception 'err.not_found'; end if;
  if p_rows is null or jsonb_typeof(p_rows) <> 'array' then raise exception 'err.value_invalid'; end if;
  v_n := jsonb_array_length(p_rows);
  v := public.import_sheet_rows(f.path, p_rows, r.project_id);
  update public.files set read_at = now(), rows_read = v_n where id = f.id;
  update public.sync_runs set sheets_read = sheets_read + 1, rows_read = rows_read + v_n where id = r.id;
  return v;
end $$;

-- ───────────────────────── H. Reading the new contracts, within the daily limit ─────────────────────────
-- The contracts the sync found new or changed go to the reader (doc_runs / doc_reads / doc_tick_inner / doc-reader: the
-- existing run), oldest first, as many as today's limit leaves. The rest wait for a person, who sees the free estimate in
-- the reading panel before anything is paid. A file that no longer needs reading leaves the waiting list.
create or replace function public.sync_reads_queue_inner(p_project uuid) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare v_limit int := greatest(coalesce(nullif(public.doc_config('sync_auto_read_per_day'), '')::int, 10), 0); v_tz text; v_today date;
  v_used int; v_pick uuid[]; v_run public.doc_runs; v_n int := 0; v_wait int;
begin
  select coalesce(timezone, 'Asia/Jerusalem') into v_tz from public.projects where id = p_project;
  v_today := (now() at time zone v_tz)::date;
  -- read already, and not changed since: nothing to do
  update public.files f set sync_read_wanted_at = null
   where f.project_id = p_project and f.sync_read_wanted_at is not null
     and (f.removed_at is not null or exists (select 1 from public.doc_reads d where d.file_id = f.id and (d.status = 'reading' or (d.status = 'queued' and d.run_id is not null)
                                                   or (d.status = 'done' and f.modified_at <= coalesce(d.file_modified_at, '-infinity'::timestamptz)))));
  select count(*) into v_used from public.sync_read_log where project_id = p_project and day = v_today;
  v_pick := array(select f.id from public.files f
                   where f.project_id = p_project and f.kind = 'contract' and f.removed_at is null and f.uploaded_at is not null and f.storage_path is not null
                     and f.sync_read_wanted_at is not null
                   order by f.sync_read_wanted_at, f.path limit greatest(v_limit - v_used, 0));
  if coalesce(array_length(v_pick, 1), 0) > 0 then
    perform pg_advisory_xact_lock(hashtext('doc_tick:' || p_project::text));
    select * into v_run from public.doc_runs where project_id = p_project and mode = 'read' and status = 'active';
    if v_run.id is null then
      insert into public.doc_runs (project_id, mode, model, parallel, requested_by, files_total)
      values (p_project, 'read', coalesce(public.doc_config('doc_model'), 'claude-opus-5-5'), 1, null, 0) returning * into v_run;
    end if;
    insert into public.doc_reads (project_id, file_id, status) select p_project, x, 'queued' from unnest(v_pick) x on conflict (file_id) do nothing;
    update public.doc_reads set run_id = v_run.id, status = 'queued', attempts = 0, waits = 0, next_try_at = null, ticket = null, ticket_expires_at = null, updated_at = now()
     where file_id = any (v_pick) and status <> 'reading';
    get diagnostics v_n = row_count;
    update public.doc_runs set files_total = files_total + v_n where id = v_run.id;
    update public.files set sync_read_wanted_at = null where id = any (v_pick);
    insert into public.sync_read_log (project_id, file_id, day) select p_project, x, v_today from unnest(v_pick) x on conflict do nothing;
    perform public.doc_tick_inner(p_project);
  end if;
  select count(*) into v_wait from public.files where project_id = p_project and sync_read_wanted_at is not null and removed_at is null;
  return jsonb_build_object('queued', v_n, 'waiting', v_wait, 'limit', v_limit, 'used_today', v_used + v_n);
end $$;

-- ───────────────────────── I. The end of a run ─────────────────────────
-- p_stats: {status: ok | partial | failed, error_code, graph_code, steps (a check), missing (not set up), files_failed, duration_ms}
-- When the run changed anything, the chain of the manual load runs once (files_link_players, contracts_build, payments_build,
-- then the review list), the new contracts go to the reader within the daily limit, and owners and admins hear about it.
create or replace function public.sync_finish(p_run uuid, p_stats jsonb) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare r public.sync_runs := public.sync_run_live(p_run); v_status text := coalesce(p_stats->>'status', 'ok'); v_code text := nullif(p_stats->>'error_code', '');
  v_graph text := left(nullif(p_stats->>'graph_code', ''), 80); v_link jsonb; v_q jsonb := '{}'::jsonb; v_changes int; v_worked boolean;
begin
  if v_code = 'err.sync_not_set_up' then v_status := 'not_set_up'; end if;
  if v_status not in ('ok', 'partial', 'failed', 'not_set_up') then raise exception 'err.value_invalid'; end if;
  if v_code is not null and v_code !~ '^err\.[a-z_]+$' then v_code := 'err.sync_unknown'; end if;
  if v_graph is not null and v_graph !~ '^[A-Za-z0-9_.-]+$' then v_graph := null; end if;
  v_worked := r.mode = 'sync' and (r.files_new + r.files_changed + r.files_removed + r.files_moved + r.files_uploaded + r.sheets_read > 0);
  if v_worked then
    -- the chain of the manual load (src/lib/load.ts), once; the review list is rebuilt once at the end
    perform set_config('app.review_hold', 'on', true);
    v_link := public.files_link_players_inner(r.project_id);
    perform public.contracts_build_inner(r.project_id);
    perform public.payments_from_sheets_inner(r.project_id);
    perform set_config('app.review_hold', 'off', true);
    perform public.review_build_inner(r.project_id);
  end if;
  if r.mode = 'sync' and v_status in ('ok', 'partial') then v_q := public.sync_reads_queue_inner(r.project_id); end if;
  update public.sync_runs set status = v_status, finished_at = now(), error_code = v_code, graph_code = v_graph, error = v_code,
         steps = case when jsonb_typeof(p_stats->'steps') = 'array' then p_stats->'steps' end,
         files_failed = greatest(coalesce((p_stats->>'files_failed')::int, 0), 0),
         duration_ms = coalesce((p_stats->>'duration_ms')::int, (extract(epoch from now() - started_at) * 1000)::int),
         players_linked = coalesce((v_link->>'linked')::int, 0), folders_unmatched = coalesce((v_link->>'unknown')::int, 0),
         contracts_queued = coalesce((v_q->>'queued')::int, 0), contracts_waiting = coalesce((v_q->>'waiting')::int, 0)
   where id = r.id returning * into r;
  if v_status = 'not_set_up' then
    update public.sync_state set connection = 'not_configured', not_set_up_at = now(), last_error_code = v_code,
           missing = array(select m from unnest(array['tenant', 'client', 'secret']) m
                            where m in (select jsonb_array_elements_text(case when jsonb_typeof(p_stats->'missing') = 'array' then p_stats->'missing' else '[]'::jsonb end))),
           last_check = case when r.mode = 'check' then r.steps else last_check end, checked_at = case when r.mode = 'check' then now() else checked_at end
     where project_id = r.project_id;
  elsif v_status = 'failed' then
    update public.sync_state set last_check = case when r.mode = 'check' then r.steps else last_check end,
           checked_at = case when r.mode = 'check' then now() else checked_at end, not_set_up_at = null, missing = null where project_id = r.project_id;
    perform public.sync_failed_inner(r.project_id, r.id, coalesce(v_code, 'err.sync_unknown'), v_graph);
  else
    update public.sync_state set connection = 'ok', last_ok_at = now(), last_sync_at = case when r.mode = 'sync' then now() else last_sync_at end,
           last_error = null, last_error_code = null, last_graph_code = null, fail_streak = 0, error_notified = false, not_set_up_at = null, missing = null,
           last_check = case when r.mode = 'check' then r.steps else last_check end, checked_at = case when r.mode = 'check' then now() else checked_at end
     where project_id = r.project_id;
  end if;
  v_changes := r.files_new + r.files_changed;
  if r.mode = 'sync' and v_changes > 0 then
    perform public.ai_notify(r.project_id, 'sync.changes', 'sync.changes:' || r.id::text,
                             jsonb_build_object('n', v_changes, 'queued', r.contracts_queued, 'waiting', r.contracts_waiting), '/sync');
  end if;
  return jsonb_build_object('status', r.status, 'queued', r.contracts_queued, 'waiting', r.contracts_waiting);
end $$;

-- ───────────────────────── Rights ─────────────────────────
-- the Edge Function's calls: service role only
revoke execute on function public.sync_ticket_open(uuid), public.sync_resolved(uuid,text,text,text), public.sync_resync(uuid), public.sync_pending(uuid), public.sync_progress(uuid,jsonb),
  public.sync_page(uuid,jsonb), public.sync_page_done(uuid,text,text), public.sync_file_stored(uuid,uuid,bigint),
  public.sync_sheet(uuid,uuid,jsonb), public.sync_finish(uuid,jsonb) from public, anon, authenticated;
grant execute on function public.sync_ticket_open(uuid), public.sync_resolved(uuid,text,text,text), public.sync_resync(uuid), public.sync_pending(uuid), public.sync_progress(uuid,jsonb),
  public.sync_page(uuid,jsonb), public.sync_page_done(uuid,text,text), public.sync_file_stored(uuid,uuid,bigint),
  public.sync_sheet(uuid,uuid,jsonb), public.sync_finish(uuid,jsonb) to service_role;
-- the database's own: the clock and the helpers. Nobody calls them from outside, not even the service role.
revoke execute on function public.sync_tick(), public.sync_tick_inner(uuid), public.sync_start_inner(uuid,text,text,uuid), public.sync_reap_inner(uuid),
  public.sync_failed_inner(uuid,uuid,text,text), public.sync_due_at(uuid), public.sync_reads_queue_inner(uuid), public.sync_run_live(uuid),
  public.sync_remove_files_inner(uuid,uuid[]), public.sync_file_register_inner(uuid,uuid,uuid,public.sync_items,text),
  public.files_link_players_inner(uuid), public.files_parts(text), public.sync_path_ok(text), public.sync_settings_get()
  from public, anon, authenticated, service_role;
-- the screens
revoke execute on function public.sync_status(), public.sync_request(), public.sync_check(), public.sync_settings_set(jsonb),
  public.files_register(jsonb), public.files_link_players() from public, anon;
grant execute on function public.sync_status(), public.sync_request(), public.sync_check(), public.sync_settings_set(jsonb),
  public.files_register(jsonb), public.files_link_players() to authenticated;

-- ───────────────────────── Row level security ─────────────────────────
alter table public.sync_items enable row level security;
alter table public.sync_read_log enable row level security;
-- sync_items and sync_read_log: no policy. Only the functions above.
revoke all on public.sync_items, public.sync_read_log from anon, authenticated;
-- the run's ticket is never readable through the API: whoever holds it could start a run's work
revoke select on public.sync_runs from authenticated;
grant select (id, project_id, kind, started_at, finished_at, started_by, files_seen, files_new, files_changed, files_uploaded, sheets_read, rows_read,
              players_linked, folders_unmatched, error, mode, trigger, status, files_removed, files_moved, files_failed, bytes_downloaded,
              contracts_queued, contracts_waiting, duration_ms, error_code, graph_code, steps, resyncs) on public.sync_runs to authenticated;
-- the place in the delta feed is the sync's business only
revoke select on public.sync_state from authenticated;
grant select (project_id, connection, checked_at, last_sync_at, last_manual_at, last_error, last_ok_at, last_error_code, last_graph_code,
              not_set_up_at, missing, fail_streak, last_check) on public.sync_state to authenticated;
revoke insert, update, delete on public.sync_state, public.sync_runs from authenticated;

-- ───────────────────────── Every 5 minutes ─────────────────────────
do $$ begin
  if exists (select 1 from pg_proc where proname = 'schedule' and pronamespace = to_regnamespace('cron')) then
    perform cron.schedule('sync_tick', '*/5 * * * *', 'select public.sync_tick()');
  end if;
end $$;

comment on table public.sync_items is 'Every item of the SharePoint library the delta feed told about, by id: parent, name, size, hash. Never contents';
comment on table public.sync_read_log is 'Contract files the sync sent to the reader, per day (the daily limit counts these)';

select public.lock_api();
