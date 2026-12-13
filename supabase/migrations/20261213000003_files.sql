-- Hadera Next · 0003 files and sync
-- The index of every file of the club's folder, the private store of the files themselves, the first load through the
-- browser, and the record of every load. The ongoing connection to the folder writes to the same tables. Safe to run again.

create table if not exists public.files (
  id uuid primary key default gen_random_uuid(),
  project_id uuid not null references public.projects(id) on delete cascade,
  path text not null,                      -- as in the folder: "<top folder>/<player folder>/<file>"
  name text not null,
  ext text,
  folder text,                             -- the top folder
  player_folder text,                      -- the folder a contract lies in: the player's name as the club wrote it
  kind text not null default 'other' check (kind in ('sheet','contract','other')),
  size bigint,
  modified_at timestamptz,
  player_id uuid references public.players(id) on delete set null,
  storage_path text,                       -- where the copy lies in the private store (plain letters only)
  source text not null default 'manual',   -- manual, sharepoint
  sp_item_id text,
  uploaded_at timestamptz,
  read_at timestamptz,                     -- a sheet: when its rows were last read
  rows_read int,
  removed_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (project_id, path)
);
create index if not exists files_player on public.files (player_id);

create table if not exists public.sync_state (
  project_id uuid primary key references public.projects(id) on delete cascade,
  connection text not null default 'not_configured',   -- not_configured, ok, error
  checked_at timestamptz, last_sync_at timestamptz, last_manual_at timestamptz, last_error text, delta_link text
);
insert into public.sync_state (project_id) select id from public.projects on conflict do nothing;

create table if not exists public.sync_runs (
  id uuid primary key default gen_random_uuid(),
  project_id uuid not null references public.projects(id) on delete cascade,
  kind text not null default 'manual',     -- manual, auto
  started_at timestamptz not null default now(), finished_at timestamptz, started_by uuid,
  files_seen int not null default 0, files_new int not null default 0, files_changed int not null default 0,
  files_uploaded int not null default 0, sheets_read int not null default 0, rows_read int not null default 0,
  players_linked int not null default 0, folders_unmatched int not null default 0, error text
);
create index if not exists sync_runs_project on public.sync_runs (project_id, started_at desc);

-- error codes like the rest of the system
create or replace function public.import_sheet_rows(p_file text, p_rows jsonb, p_project uuid default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_proj uuid := p_project; v_season uuid; r jsonb; v_player uuid; v_rows int := 0;
begin
  if auth.uid() is not null then
    if not public.is_admin() then raise exception 'err.admin_only'; end if;
    v_proj := public.my_project();
  end if;
  if v_proj is null then raise exception 'err.project_required'; end if;
  select id into v_season from public.seasons where project_id = v_proj and is_current;
  for r in select * from jsonb_array_elements(p_rows) loop
    v_player := null;
    if jsonb_typeof(r->'roster') = 'object' then v_player := public.import_roster_row(v_proj, v_season, r->'roster'); end if;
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

-- The list of a folder, before its files are sent: says which files are new or changed and where each one goes.
create or replace function public.files_register(p_files jsonb) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_proj uuid := public.my_project(); v_run uuid; f jsonb; v_path text; v_parts text[]; v_n int; v_ext text; v_kind text;
  v_id uuid; v_old public.files; v_upload boolean; v_new int := 0; v_changed int := 0; v_out jsonb := '[]'::jsonb;
begin
  if not public.is_admin() then raise exception 'err.admin_only'; end if;
  insert into public.sync_runs (project_id, kind, started_by) values (v_proj, 'manual', auth.uid()) returning id into v_run;
  for f in select * from jsonb_array_elements(p_files) loop
    v_path := trim(both '/' from coalesce(f->>'path', ''));
    if v_path = '' then continue; end if;
    v_parts := string_to_array(v_path, '/'); v_n := array_length(v_parts, 1);
    v_ext := lower(substring(v_parts[v_n] from '\.([A-Za-z0-9]+)$'));
    v_kind := case when v_ext in ('xls','xlsx','xlsm') then 'sheet' when v_ext = 'pdf' and v_n >= 3 then 'contract' else 'other' end;
    select * into v_old from public.files where project_id = v_proj and path = v_path;
    if v_old.id is null then
      insert into public.files (project_id, path, name, ext, folder, player_folder, kind, size, modified_at)
      values (v_proj, v_path, v_parts[v_n], v_ext, case when v_n >= 2 then v_parts[1] end, case when v_n >= 3 then v_parts[v_n - 1] end, v_kind, (f->>'size')::bigint, (f->>'modified')::timestamptz)
      returning id into v_id;
      update public.files set storage_path = v_proj::text || '/' || v_id::text || '.' || coalesce(v_ext, 'bin') where id = v_id;
      v_new := v_new + 1; v_upload := true;
    else
      v_id := v_old.id;
      v_upload := v_old.uploaded_at is null or v_old.size is distinct from (f->>'size')::bigint or v_old.modified_at is distinct from (f->>'modified')::timestamptz;
      if v_upload and v_old.uploaded_at is not null then v_changed := v_changed + 1; end if;
      update public.files set size = (f->>'size')::bigint, modified_at = (f->>'modified')::timestamptz, kind = v_kind, removed_at = null, updated_at = now() where id = v_id;
    end if;
    v_out := v_out || jsonb_build_object('id', v_id, 'path', v_path, 'kind', v_kind, 'upload', v_upload,
      'storage_path', v_proj::text || '/' || v_id::text || '.' || coalesce(v_ext, 'bin'));
  end loop;
  update public.sync_runs set files_seen = jsonb_array_length(v_out), files_new = v_new, files_changed = v_changed where id = v_run;
  return jsonb_build_object('run_id', v_run, 'files', v_out);
end $$;

create or replace function public.files_uploaded(p_id uuid) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'err.admin_only'; end if;
  update public.files set uploaded_at = now(), updated_at = now() where id = p_id and project_id = public.my_project();
end $$;

create or replace function public.files_sheet_read(p_id uuid, p_rows int) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'err.admin_only'; end if;
  update public.files set read_at = now(), rows_read = p_rows where id = p_id and project_id = public.my_project();
end $$;

-- Whose contract is it? The folder a contract lies in carries the player's name. A known player is linked; a folder of the
-- senior team makes the player (the club keeps no list of seniors: the contracts are the list); any other unknown name waits
-- for a person to decide. "נגרע" on a folder means the player left the squad.
create or replace function public.files_link_players() returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_proj uuid := public.my_project(); v_season uuid; v_seniors uuid; r record; v_name text; v_player uuid; v_left boolean; v_words text[]; v_n int; v_c uuid;
  v_linked int := 0; v_made int := 0; v_unknown int := 0;
begin
  if not public.is_admin() then raise exception 'err.admin_only'; end if;
  select id into v_season from public.seasons where project_id = v_proj and is_current;
  select t.id into v_seniors from public.teams t join public.departments d on d.id = t.department_id where t.project_id = v_proj and d.code = 'seniors' order by t.sort limit 1;
  for r in select distinct folder, player_folder from public.files
            where project_id = v_proj and kind = 'contract' and player_id is null and removed_at is null and player_folder is not null loop
    v_left := r.player_folder like '%נגרע%';
    v_name := trim(regexp_replace(regexp_replace(r.player_folder, 'נגרע', ' ', 'g'), '[-–()_]+', ' ', 'g'));
    v_player := public.match_player(v_proj, v_name);
    if v_player is null then
      -- the folder often adds a word to the name, or drops a middle name: when all the words of one are in the other
      -- (two words at least) and only one player fits, it is him, and the folder's spelling is kept as another name of his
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
    if v_player is null and r.folder like '%בוגרים%' and v_seniors is not null and public.name_key(v_name) <> '' then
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
  return jsonb_build_object('linked', v_linked, 'made', v_made, 'unknown', v_unknown);
end $$;

create or replace function public.sync_run_finish(p_run uuid, p_stats jsonb) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'err.admin_only'; end if;
  update public.sync_runs set finished_at = now(), files_uploaded = coalesce((p_stats->>'files_uploaded')::int, 0), sheets_read = coalesce((p_stats->>'sheets_read')::int, 0),
    rows_read = coalesce((p_stats->>'rows_read')::int, 0), players_linked = coalesce((p_stats->>'players_linked')::int, 0),
    folders_unmatched = coalesce((p_stats->>'folders_unmatched')::int, 0), error = nullif(p_stats->>'error', '')
   where id = p_run and project_id = public.my_project();
  update public.sync_state set last_manual_at = now() where project_id = public.my_project();
end $$;

revoke execute on function public.files_register(jsonb), public.files_uploaded(uuid), public.files_sheet_read(uuid,int), public.files_link_players(), public.sync_run_finish(uuid,jsonb) from public, anon;
grant execute on function public.files_register(jsonb), public.files_uploaded(uuid), public.files_sheet_read(uuid,int), public.files_link_players(), public.sync_run_finish(uuid,jsonb) to authenticated;

alter table public.files enable row level security;
alter table public.sync_state enable row level security;
alter table public.sync_runs enable row level security;
drop policy if exists files_read on public.files;
create policy files_read on public.files for select to authenticated
  using (project_id = (select public.my_project()) and ((select public.can('files')) or (select public.can('documents'))));
drop policy if exists sync_state_read on public.sync_state;
create policy sync_state_read on public.sync_state for select to authenticated using (project_id = (select public.my_project()) and (select public.is_admin()));
drop policy if exists sync_runs_read on public.sync_runs;
create policy sync_runs_read on public.sync_runs for select to authenticated using (project_id = (select public.my_project()) and (select public.is_admin()));

-- The files themselves: a private store. Read by those who may see documents; written by admins; each club in its own folder.
insert into storage.buckets (id, name, public, file_size_limit) values ('documents', 'documents', false, 52428800) on conflict (id) do nothing;
drop policy if exists documents_read on storage.objects;
create policy documents_read on storage.objects for select to authenticated
  using (bucket_id = 'documents' and (select public.can('documents')) and (storage.foldername(name))[1] = (select public.my_project())::text);
drop policy if exists documents_insert on storage.objects;
create policy documents_insert on storage.objects for insert to authenticated
  with check (bucket_id = 'documents' and (select public.is_admin()) and (storage.foldername(name))[1] = (select public.my_project())::text);
drop policy if exists documents_update on storage.objects;
create policy documents_update on storage.objects for update to authenticated
  using (bucket_id = 'documents' and (select public.is_admin()) and (storage.foldername(name))[1] = (select public.my_project())::text)
  with check (bucket_id = 'documents' and (select public.is_admin()) and (storage.foldername(name))[1] = (select public.my_project())::text);
