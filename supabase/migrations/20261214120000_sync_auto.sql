-- Hadera Next · stage 9b · the automatic SharePoint sync can be paused and resumed from the Sync screen
-- Until now the clock (sync_tick, every 5 minutes) was switched on or off only in the database (system_config sync_auto,
-- 'on' / 'off', 090000). The settings now carry it as "auto" (true / false): sync_settings_get gives it, so sync_status
-- shows it to everyone who may see the Sync screen (settings.auto), and sync_settings_set takes it from the owner or an
-- admin (and writes the audit line, as for every setting). Both functions are those of 080000 with only these lines added.
-- Safe to run again. Changes no data.

create or replace function public.sync_settings_get() returns jsonb
language sql stable security definer set search_path = public, extensions as $$
  select jsonb_build_object(
    'host', coalesce(public.doc_config('sp_host'), ''), 'site_path', coalesce(public.doc_config('sp_site_path'), ''),
    'library', coalesce(public.doc_config('sp_library'), ''), 'folder', coalesce(public.doc_config('sp_folder'), ''),
    'every_minutes', coalesce(nullif(public.doc_config('sync_every_minutes'), '')::int, 15),
    'auto_read_per_day', coalesce(nullif(public.doc_config('sync_auto_read_per_day'), '')::int, 10),
    'auto', coalesce(public.doc_config('sync_auto'), 'off') = 'on')
$$;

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
    elsif k = 'auto' then
      -- the clock: on or paused (sync_tick_inner of 090000 starts nothing while it is off)
      if jsonb_typeof(p->k) <> 'boolean' then raise exception 'err.sync_auto_invalid'; end if;
      insert into public.system_config (key, value) values ('sync_auto', case when (p->>k)::boolean then 'on' else 'off' end)
      on conflict (key) do update set value = excluded.value;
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

select public.lock_api();
