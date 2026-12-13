-- Hadera Next: three small things the review and reading screens need.
-- 1. doc_queue says for each file whether what was read may decide a contract's values (the rule lives in one place:
--    doc_binding), so the screen does not repeat the rule.
-- 2. On a "sheet against signed contract" item a person can keep the contract's value as their own decision.
-- 3. The estimate for "read what waits" counts failed files too, since a read run takes them again.
-- Safe to run again.

drop function if exists public.doc_queue();
create function public.doc_queue()
returns table (file_id uuid, file_name text, path text, player_id uuid, player_name text, team_name text, size bigint, status text,
               model text, pages int, est_input_tokens int, input_tokens int, output_tokens int, cost_micro bigint,
               finished_at timestamptz, error text, facts jsonb, run_id uuid, attempts int, next_try_at timestamptz, binding boolean)
language sql stable security definer set search_path = public, extensions as $$
  select f.id, f.name, f.path, f.player_id, p.full_name,
         (select t.name from public.team_players tp join public.teams t on t.id = tp.team_id join public.seasons s on s.id = tp.season_id
           where tp.player_id = f.player_id and s.is_current order by t.sort limit 1),
         f.size,
         case when d.id is null or d.status = 'queued' then 'queued'
              when d.status in ('done', 'failed') and f.modified_at > coalesce(d.file_modified_at, '-infinity'::timestamptz) then 'queued'
              else d.status end,
         d.model, d.pages, d.est_input_tokens, d.input_tokens, d.output_tokens, d.cost_micro, d.finished_at, d.error, d.facts,
         d.run_id, d.attempts, d.next_try_at, public.doc_binding(f.id)
    from public.files f
    left join public.players p on p.id = f.player_id
    left join public.doc_reads d on d.file_id = f.id
   where f.project_id = public.my_project() and f.kind = 'contract' and f.removed_at is null and public.can('documents')
   order by p.full_name nulls last, f.name
$$;

revoke execute on function public.doc_queue() from public, anon;
grant execute on function public.doc_queue() to authenticated, service_role;

create or replace function public.doc_run_state() returns jsonb
language plpgsql stable security definer set search_path = public, extensions as $$
declare v_proj uuid := public.my_project(); v_active jsonb; v_last jsonb; v_counts jsonb; v_model text; v_est bigint;
begin
  if not public.can('documents') then raise exception 'err.not_allowed'; end if;
  select to_jsonb(r) || jsonb_build_object(
           'queued', (select count(*) from public.doc_reads d where d.run_id = r.id and d.status = 'queued'),
           'reading', (select count(*) from public.doc_reads d where d.run_id = r.id and d.status = 'reading'),
           'waiting', (select count(*) from public.doc_reads d where d.run_id = r.id and d.status = 'queued' and d.next_try_at > now()))
    into v_active from public.doc_runs r where r.project_id = v_proj and r.status = 'active' order by r.started_at desc limit 1;
  select to_jsonb(r) into v_last from public.doc_runs r where r.project_id = v_proj and r.status <> 'active' order by r.finished_at desc nulls last limit 1;
  select coalesce(jsonb_object_agg(status, n), '{}'::jsonb) into v_counts from (select q.status, count(*) n from public.doc_queue() q group by q.status) x;
  v_model := coalesce(v_active->>'model', public.doc_config('doc_model'), 'claude-opus-5-5');
  select coalesce(sum(q.est_input_tokens), 0) into v_est from public.doc_queue() q where q.status in ('queued', 'reading', 'failed');
  return jsonb_build_object('active', v_active, 'last', v_last, 'counts', v_counts,
    'cost_micro', (select coalesce(sum(cost_micro), 0) from public.doc_reads where project_id = v_proj),
    'est_input_tokens', v_est, 'est_model', v_model,
    'est_cost_micro', public.ai_cost_micro(v_model, least(v_est, 2147483647)::int, 0));
end $$;

create or replace function public.review_decide(p_id uuid, p_action text, p_value text default null, p_note text default null) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare v_proj uuid := public.my_project(); it public.review_items; v_area text; v_val text; v_player uuid; v_status text; v_file uuid;
begin
  if not public.can('review', 2) then raise exception 'err.not_allowed'; end if;
  select * into it from public.review_items where id = p_id and project_id = v_proj;
  if it.id is null then raise exception 'err.not_found'; end if;
  if p_action not in ('dismiss', 'done', 'reopen', 'accept') then raise exception 'err.action_unknown'; end if;
  v_area := public.review_area(it.kind);
  if not public.can(v_area, 2) and not (it.kind = 'folder_unmatched' and (public.can('files', 2) or public.is_admin())) then
    raise exception 'err.not_allowed';
  end if;
  perform set_config('app.review_hold', 'on', true);
  if p_action = 'accept' then
    if it.kind in ('doc_differs', 'doc_fill') then
      if not public.can('contracts', 2) then raise exception 'err.not_allowed'; end if;
      perform public.contract_update(it.contract_id, jsonb_build_object(it.data->>'field', it.data->>'norm'));
    elsif it.kind in ('sheets_differ', 'sheet_vs_doc') then
      if not public.can('contracts', 2) then raise exception 'err.not_allowed'; end if;
      -- no value sent on a sheet_vs_doc item: the person keeps what the signed contract says, as their own decision
      v_val := case when it.kind = 'sheet_vs_doc' and nullif(trim(coalesce(p_value, '')), '') is null then it.data->>'shown'
                    else public.claim_norm(it.data->>'field', 'sheet', p_value) end;
      if v_val is null then raise exception 'err.value_invalid'; end if;
      perform public.contract_update(it.contract_id, jsonb_build_object(it.data->>'field', v_val));
    elsif it.kind = 'folder_unmatched' then
      if not (public.can('files', 2) or public.is_admin()) then raise exception 'err.not_allowed'; end if;
      begin v_player := p_value::uuid; exception when others then raise exception 'err.value_invalid'; end;
      if v_player is null or not exists (select 1 from public.players where id = v_player and project_id = v_proj) then raise exception 'err.value_invalid'; end if;
      update public.files set player_id = v_player, updated_at = now()
       where project_id = v_proj and kind = 'contract' and player_id is null and folder is not distinct from (it.data->>'folder') and player_folder = it.data->>'player_folder';
      update public.unmatched_names set resolved_player = v_player
       where project_id = v_proj and source is not distinct from (it.data->>'folder') and name = it.data->>'player_folder';
      if public.name_key(public.person_from_folder(it.data->>'player_folder')) not in ('', (select name_key from public.players where id = v_player)) then
        insert into public.player_aliases (player_id, alias, name_key)
        values (v_player, public.person_from_folder(it.data->>'player_folder'), public.name_key(public.person_from_folder(it.data->>'player_folder'))) on conflict do nothing;
      end if;
      for v_file in select r.file_id from public.doc_reads r join public.files f on f.id = r.file_id
                     where f.project_id = v_proj and f.player_id = v_player and r.status = 'done'
                       and f.folder is not distinct from (it.data->>'folder') and f.player_folder = it.data->>'player_folder' loop
        perform public.doc_apply_inner(v_file);
      end loop;
      perform public.contracts_build_inner(v_proj);
    elsif it.kind = 'name_check' then
      if not public.can('players', 2) then raise exception 'err.not_allowed'; end if;
      update public.players set name_check = false, name_source = 'manual' where id = it.player_id and project_id = v_proj;
    else
      raise exception 'err.no_accept';
    end if;
  end if;
  v_status := case p_action when 'dismiss' then 'dismissed' when 'reopen' then 'open' else 'done' end;
  update public.review_items set status = v_status,
         decision = case when p_action = 'accept' and p_value is not null then 'accept:' || p_value else p_action end,
         note = coalesce(nullif(trim(coalesce(p_note, '')), ''), note), decided_by = auth.uid(), decided_at = now()
   where id = p_id;
  perform public.audit('review.' || p_action, 'review_item', p_id::text,
    jsonb_build_object('kind', it.kind, 'fingerprint', it.fingerprint, 'value', p_value, 'note', p_note));
  perform set_config('app.review_hold', 'off', true);
  perform public.review_build_inner(v_proj);
  return jsonb_build_object('id', p_id, 'status', (select status from public.review_items where id = p_id));
end $$;

select public.lock_api();
