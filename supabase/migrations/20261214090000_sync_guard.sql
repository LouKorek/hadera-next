-- Hadera Next: the sync never removes many files at once by itself.
-- A file that left the club's folder is marked removed and what was read from it stops counting. If the folder is
-- moved or renamed in SharePoint, or the first sync does not recognise the files that were loaded by hand, a whole
-- round would mark most files removed. From here a round that would remove more than a fifth of the files (and more
-- than five) stops with err.sync_many_removed and removes nothing. Only the owner of the database can allow one such
-- round (system_config sync_allow_mass_removal = 'yes', used once).
-- Safe to run again.

insert into public.system_config (key, value) values ('sync_allow_mass_removal', 'no') on conflict (key) do nothing;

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
    -- many files gone at once is far more likely a folder that was moved or renamed, or a wrong setting, than a real
    -- clean-out: stop without removing anything and let a person look. The owner of the database can allow it once.
    if v_live >= 5 and coalesce(array_length(v_gone, 1), 0) > greatest(5, v_live / 5)
       and coalesce(public.doc_config('sync_allow_mass_removal'), 'no') <> 'yes' then
      raise exception 'err.sync_many_removed';
    end if;
    if coalesce(array_length(v_gone, 1), 0) > 0 then
      update public.system_config set value = 'no' where key = 'sync_allow_mass_removal' and value = 'yes';
    end if;
    v_removed := public.sync_remove_files_inner(r.project_id, v_gone);
    update public.sync_items set deleted = true, updated_at = now()
     where project_id = r.project_id and not deleted and seen_round is distinct from s.round_id;
    update public.sync_runs set files_removed = files_removed + v_removed where id = r.id;
  end if;
  update public.sync_state set delta_link = p_delta, next_link = null, round_id = null, round_full = false where project_id = r.project_id;
  return jsonb_build_object('round', 'done', 'removed', v_removed);
end $$;

-- The clock starts a sync by itself only once that is switched on (system_config sync_auto = 'on'). It is off until
-- the connection was checked and a first sync was watched. Closing runs that died still happens either way, and
-- "sync now" by a person does not depend on it.
insert into public.system_config (key, value) values ('sync_auto', 'off') on conflict (key) do nothing;

create or replace function public.sync_tick_inner(p_project uuid) returns text
language plpgsql security definer set search_path = public, extensions as $$
declare v jsonb;
begin
  perform public.sync_reap_inner(p_project);
  if exists (select 1 from public.sync_runs where project_id = p_project and status = 'running') then return 'running'; end if;
  if coalesce(public.doc_config('sync_auto'), 'off') <> 'on' then return 'off'; end if;
  if public.sync_due_at(p_project) > now() then return 'waiting'; end if;
  v := public.sync_start_inner(p_project, 'sync', 'clock', null);
  return v->>'status';
end $$;
revoke execute on function public.sync_tick_inner(uuid) from public, anon, authenticated, service_role;

select public.lock_api();
