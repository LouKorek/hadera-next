-- Hadera Next · stage 9b · writes made without a network are applied once
-- On the training ground the network comes and goes. The few things people do on the go (adding or removing a payment,
-- a decision on the review list, one or many at once, marking notifications read, the status of a clause) are kept in
-- the browser while there is no network and sent, in order, when it comes back. Each carries an id the browser made.
-- apply_once(id, fn, args) runs the named function ONCE per id, as the signed-in user with exactly their rights, and
-- keeps the id with a fingerprint of the arguments and what the function returned: the same id again returns that
-- stored answer and changes nothing. Only the functions named below can be reached this way.
--   · An id belongs to the user who used it first: anyone else sending it is refused (err.mutation_foreign).
--   · The same id with another function or other arguments is refused (err.mutation_mismatch).
--   · A call the function refuses (no right, not found, already decided ...) is not kept: nothing was applied.
--   · A decision sent with p_expect_status is applied only while the finding is still in that state, so a decision
--     made without network never overwrites what someone else decided meanwhile (err.review_already_decided).
-- The arguments themselves are not kept (only their md5), and the rows go after 30 days (client_mutations_clean, daily).
-- Safe to run again. Changes no data.

create table if not exists public.client_mutations (
  id uuid primary key,                       -- made by the browser
  user_id uuid not null references public.profiles(id) on delete cascade,
  project_id uuid references public.projects(id) on delete cascade,
  fn text not null,
  args_md5 text not null,
  result jsonb,
  applied_at timestamptz not null default now()
);
create index if not exists client_mutations_applied on public.client_mutations (applied_at);
create index if not exists client_mutations_user on public.client_mutations (user_id, applied_at desc);

-- the functions a write made without network may reach
create or replace function public.apply_once_allowed() returns text[]
language sql immutable set search_path = public, extensions as $$
  select array['payment_add', 'payment_delete', 'review_decide', 'review_decide_many', 'notification_read', 'notifications_read_all', 'clause_set_status']
$$;

create or replace function public.apply_once(p_id uuid, p_fn text, p_args jsonb default '{}'::jsonb) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare v_uid uuid := auth.uid(); a jsonb := coalesce(p_args, '{}'::jsonb); v_md5 text; r public.client_mutations; v_res jsonb;
  v_id uuid; v_ids uuid[]; v_month date; v_paid_on date; v_amount bigint; v_expect text;
begin
  if v_uid is null or not public.is_active_user() then raise exception 'err.not_allowed'; end if;
  if p_id is null or jsonb_typeof(a) <> 'object' then raise exception 'err.value_invalid'; end if;
  if p_fn is null or not (p_fn = any (public.apply_once_allowed())) then raise exception 'err.fn_not_allowed'; end if;
  v_md5 := md5(a::text);
  -- one id at a time: a second call with the same id waits here, then finds the first one's answer
  perform pg_advisory_xact_lock(hashtextextended('client_mutation:' || p_id::text, 0));
  select * into r from public.client_mutations where id = p_id;
  if r.id is not null then
    if r.user_id <> v_uid then raise exception 'err.mutation_foreign'; end if;
    if r.fn <> p_fn or r.args_md5 <> v_md5 then raise exception 'err.mutation_mismatch'; end if;
    return jsonb_build_object('id', p_id, 'status', 'repeat', 'result', r.result, 'applied_at', r.applied_at);
  end if;
  -- the arguments, typed; a value of the wrong shape is refused before anything runs
  begin
    v_id := nullif(coalesce(a->>'p_id', a->>'p_player'), '')::uuid;
    v_month := nullif(a->>'p_month', '')::date;
    v_paid_on := nullif(a->>'p_paid_on', '')::date;
    v_amount := nullif(a->>'p_amount_agorot', '')::bigint;
    v_ids := case when jsonb_typeof(a->'p_ids') = 'array' then array(select x::uuid from jsonb_array_elements_text(a->'p_ids') x) end;
  exception when invalid_text_representation or invalid_datetime_format or datetime_field_overflow or numeric_value_out_of_range then
    raise exception 'err.value_invalid';
  end;
  v_expect := nullif(a->>'p_expect_status', '');
  if v_expect is not null then
    if p_fn = 'review_decide' and coalesce((select status from public.review_items where id = v_id and project_id = public.my_project()), '') <> v_expect then
      raise exception 'err.review_already_decided';
    end if;
    if p_fn = 'review_decide_many' and exists (select 1 from unnest(coalesce(v_ids, '{}')) x
                                                where coalesce((select status from public.review_items where id = x and project_id = public.my_project()), '') <> v_expect) then
      raise exception 'err.review_already_decided';
    end if;
  end if;
  -- the call itself: the function checks the caller's rights as it always does
  if p_fn = 'payment_add' then
    v_res := to_jsonb(public.payment_add(v_id, v_month, v_amount, v_paid_on, a->>'p_note'));
  elsif p_fn = 'payment_delete' then
    perform public.payment_delete(v_id); v_res := 'null'::jsonb;
  elsif p_fn = 'review_decide' then
    v_res := public.review_decide(v_id, a->>'p_action', a->>'p_value', a->>'p_note');
  elsif p_fn = 'review_decide_many' then
    v_res := to_jsonb(public.review_decide_many(v_ids, a->>'p_action', a->>'p_note'));
  elsif p_fn = 'notification_read' then
    perform public.notification_read(v_id); v_res := 'null'::jsonb;
  elsif p_fn = 'notifications_read_all' then
    v_res := to_jsonb(public.notifications_read_all());
  elsif p_fn = 'clause_set_status' then
    v_res := public.clause_set_status(v_id, a->>'p_status', a->>'p_note');
  end if;
  insert into public.client_mutations (id, user_id, project_id, fn, args_md5, result) values (p_id, v_uid, public.my_project(), p_fn, v_md5, v_res);
  return jsonb_build_object('id', p_id, 'status', 'applied', 'result', v_res, 'applied_at', now());
end $$;

-- every day: ids older than 30 days go (a browser never keeps a write that long; see the outbox)
create or replace function public.client_mutations_clean() returns int
language plpgsql security definer set search_path = public, extensions as $$
declare v int;
begin
  delete from public.client_mutations where applied_at < now() - interval '30 days';
  get diagnostics v = row_count;
  return v;
end $$;

-- ───────────────────────── Rights ─────────────────────────
revoke execute on function public.apply_once_allowed(), public.client_mutations_clean() from public, anon, authenticated;
revoke execute on function public.apply_once(uuid,text,jsonb) from public, anon;
grant execute on function public.apply_once(uuid,text,jsonb) to authenticated;

alter table public.client_mutations enable row level security;
drop policy if exists client_mutations_read on public.client_mutations;
-- each person sees only their own ids (and never anyone else's); writes only through apply_once
create policy client_mutations_read on public.client_mutations for select to authenticated using (user_id = (select auth.uid()));
revoke all on public.client_mutations from anon, authenticated;
grant select on public.client_mutations to authenticated;

comment on table public.client_mutations is 'Writes sent from the browser with an id it made (also after being offline): each id is applied once; the arguments are kept only as md5';

-- ───────────────────────── Every day ─────────────────────────
do $$ begin
  if exists (select 1 from pg_proc where proname = 'schedule' and pronamespace = to_regnamespace('cron')) then
    perform cron.schedule('client_mutations_clean', '23 3 * * *', 'select public.client_mutations_clean()');
  end if;
end $$;

select public.lock_api();
