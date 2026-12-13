-- Hadera Next: two files that finish at the same moment no longer block each other.
-- Each of the reader's three ways back into the database (finish, fail, count) rebuilt contracts and the review list
-- first and took the project's lock only at the end, inside the tick; two at once could deadlock, and the file whose
-- save was thrown out was marked failed although it had been read. Now each takes the project's lock first, so they
-- run one after the other. The same lock inside the tick is taken again by the same transaction, which is allowed.
-- Safe to run again.

create or replace function public.doc_read_finish(p_file uuid, p_model text, p_pages int, p_in int, p_out int, p_facts jsonb) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare f public.files; v_facts jsonb; v_cost bigint; v_claims int; v_before bigint; v_after bigint; v_built jsonb; v_user uuid;
begin
  select * into f from public.files where id = p_file;
  if f.id is null then raise exception 'err.not_found'; end if;
  perform pg_advisory_xact_lock(hashtext('doc_tick:' || f.project_id::text));
  if p_facts is null or jsonb_typeof(p_facts) <> 'object' then raise exception 'err.facts_invalid'; end if;
  v_facts := public.doc_clean(p_facts);
  v_cost := public.ai_cost_micro(p_model, p_in, p_out);
  select r.requested_by into v_user from public.doc_reads d join public.doc_runs r on r.id = d.run_id where d.file_id = p_file;
  insert into public.doc_reads (project_id, file_id, status, file_modified_at, started_at)
  values (f.project_id, f.id, 'done', f.modified_at, now()) on conflict (file_id) do nothing;
  update public.doc_reads set status = 'done', model = p_model, pages = p_pages, input_tokens = p_in, output_tokens = p_out, cost_micro = v_cost,
         facts = v_facts, error = null, finished_at = now(), next_try_at = null, ticket = null, ticket_expires_at = null, updated_at = now()
   where file_id = p_file;
  insert into public.ai_usage (project_id, kind, ref, model, input_tokens, output_tokens, cost_micro, user_id)
  values (f.project_id, 'doc', f.id, p_model, coalesce(p_in, 0), coalesce(p_out, 0), v_cost, v_user);
  -- everything that follows is rebuilt once, at the end
  perform set_config('app.review_hold', 'on', true);
  v_claims := public.doc_apply_inner(p_file);
  select count(*) into v_before from public.change_log where project_id = f.project_id;
  v_built := public.contracts_build_inner(f.project_id);
  select count(*) into v_after from public.change_log where project_id = f.project_id;
  if v_after <> v_before or (v_built->>'new')::int > 0 then perform public.payments_from_sheets_inner(f.project_id); end if;
  perform set_config('app.review_hold', 'off', true);
  perform public.review_build_inner(f.project_id);
  perform public.doc_tick_inner(f.project_id);
  return jsonb_build_object('status', 'done', 'input_tokens', p_in, 'output_tokens', p_out, 'cost_micro', v_cost, 'claims', v_claims);
end $$;

create or replace function public.doc_read_fail(p_file uuid, p_error text, p_retry_after int default null) returns void
language plpgsql security definer set search_path = public, extensions as $$
declare f public.files; d public.doc_reads; v_mode text; v_err text := left(coalesce(nullif(trim(p_error), ''), 'unknown'), 300);
begin
  select * into f from public.files where id = p_file;
  if f.id is null then raise exception 'err.not_found'; end if;
  perform pg_advisory_xact_lock(hashtext('doc_tick:' || f.project_id::text));
  insert into public.doc_reads (project_id, file_id, status, file_modified_at) values (f.project_id, f.id, 'queued', f.modified_at)
  on conflict (file_id) do nothing;
  select * into d from public.doc_reads where file_id = p_file for update;
  select mode into v_mode from public.doc_runs where id = d.run_id and status = 'active';
  if p_retry_after is not null and d.waits < 8 and v_mode is not null then
    update public.doc_reads set status = 'queued', next_try_at = now() + make_interval(secs => greatest(p_retry_after, 1)),
           waits = waits + 1, attempts = greatest(attempts - 1, 0), error = v_err, ticket = null, ticket_expires_at = null, updated_at = now()
     where id = d.id;
  elsif v_mode = 'count' then
    update public.doc_reads set status = 'queued', run_id = null, attempts = 0, next_try_at = null, error = v_err,
           ticket = null, ticket_expires_at = null, updated_at = now() where id = d.id;
  else
    update public.doc_reads set status = 'failed', error = v_err, finished_at = now(), next_try_at = null,
           ticket = null, ticket_expires_at = null, updated_at = now() where id = d.id;
  end if;
  perform public.review_after(f.project_id);
  perform public.doc_tick_inner(f.project_id);
end $$;

create or replace function public.doc_estimate_save(p_file uuid, p_tokens int) returns void
language plpgsql security definer set search_path = public, extensions as $$
declare f public.files;
begin
  select * into f from public.files where id = p_file;
  if f.id is null then raise exception 'err.not_found'; end if;
  perform pg_advisory_xact_lock(hashtext('doc_tick:' || f.project_id::text));
  insert into public.doc_reads (project_id, file_id, status, est_input_tokens) values (f.project_id, f.id, 'queued', p_tokens)
  on conflict (file_id) do update set est_input_tokens = excluded.est_input_tokens, updated_at = now();
  update public.doc_reads d set status = 'queued', run_id = null, attempts = 0, next_try_at = null, error = null, ticket = null, ticket_expires_at = null
   where d.file_id = p_file and d.status = 'reading' and exists (select 1 from public.doc_runs r where r.id = d.run_id and r.mode = 'count');
  perform public.doc_tick_inner(f.project_id);
end $$;

select public.lock_api();
