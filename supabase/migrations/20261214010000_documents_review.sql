-- Hadera Next · stage 6 · reading the scanned contracts, and the "לבדיקה" (review) list
-- A. Each contract file can be read once by the document reader (the Edge Function doc-reader). What it found is kept per
--    file (doc_reads.facts, cleaned of personal details), its cost is kept (ai_usage), and the figures it read become
--    claims on the player's contract (source 'document', with the reader's confidence).
--    The one value of a field is now: a person's decision → the document, when its confidence is 'high' (the latest one
--    when several speak) → the club's sheets. A document that is not sure never changes a value by itself: it becomes a
--    finding on the review list instead.
-- B. review_items: everything a person should look at, found again after every load and every decision. A finding keeps
--    its status and decision while it is still true; a finding that is no longer true goes away ('gone'), and comes back
--    open if it returns.
-- Text shown to users is never stored here: kinds, codes and values only. Safe to run again.

-- ───────────────────────── A1. Prices and usage ─────────────────────────
create table if not exists public.ai_prices (
  model text primary key,
  input_usd_per_mtok numeric not null,
  output_usd_per_mtok numeric not null
);
insert into public.ai_prices (model, input_usd_per_mtok, output_usd_per_mtok) values
  ('claude-haiku-5-5', 0.10, 0.50), ('claude-sonnet-5-5', 2, 10), ('claude-opus-5-5', 4, 20)
on conflict (model) do update set input_usd_per_mtok = excluded.input_usd_per_mtok, output_usd_per_mtok = excluded.output_usd_per_mtok;

-- millionths of a dollar: tokens × dollars per million tokens
create or replace function public.ai_cost_micro(p_model text, p_in int, p_out int) returns bigint
language sql stable security definer set search_path = public, extensions as $$
  select round(coalesce(p_in, 0) * input_usd_per_mtok + coalesce(p_out, 0) * output_usd_per_mtok)::bigint
    from public.ai_prices where model = p_model
$$;

create table if not exists public.ai_usage (
  id uuid primary key default gen_random_uuid(),
  project_id uuid not null references public.projects(id) on delete cascade,
  kind text not null check (kind in ('doc', 'assistant')),
  ref uuid,                                  -- doc: the file
  model text not null,
  input_tokens int not null default 0,
  output_tokens int not null default 0,
  cost_micro bigint,
  user_id uuid,
  at timestamptz not null default now()
);
create index if not exists ai_usage_project_at on public.ai_usage (project_id, at desc);

-- ───────────────────────── A2. One reading per contract file ─────────────────────────
create table if not exists public.doc_reads (
  id uuid primary key default gen_random_uuid(),
  project_id uuid not null references public.projects(id) on delete cascade,
  file_id uuid not null unique references public.files(id) on delete cascade,
  status text not null default 'queued' check (status in ('queued', 'reading', 'done', 'failed')),
  model text,
  pages int,
  est_input_tokens int,
  input_tokens int,
  output_tokens int,
  cost_micro bigint,
  facts jsonb,
  error text,
  attempts int not null default 0,
  file_modified_at timestamptz,              -- the file's modified_at when it was read
  started_at timestamptz,
  finished_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create index if not exists doc_reads_project on public.doc_reads (project_id, status);

-- Settings of the system itself, read only by the database (no policy: only the owner and the service role reach it).
create table if not exists public.system_config (key text primary key, value text not null);
insert into public.system_config (key, value) values
  ('functions_url', 'https://lrgugkpwsbjrypvkesav.supabase.co/functions/v1'), ('doc_model', 'claude-opus-5-5')
on conflict (key) do nothing;

-- A run: the files a person (or the system) asked to read or to count, worked through by the database.
create table if not exists public.doc_runs (
  id uuid primary key default gen_random_uuid(),
  project_id uuid not null references public.projects(id) on delete cascade,
  mode text not null check (mode in ('read', 'count')),
  model text not null,
  status text not null default 'active' check (status in ('active', 'done', 'stopped')),
  parallel int not null default 1 check (parallel between 1 and 3),
  requested_by uuid,                         -- null: started from the database by the system owner
  files_total int not null default 0,
  started_at timestamptz not null default now(),
  finished_at timestamptz,
  stop_reason text
);
create unique index if not exists doc_runs_one_active on public.doc_runs (project_id, mode) where status = 'active';

alter table public.doc_reads add column if not exists run_id uuid references public.doc_runs(id) on delete set null;
alter table public.doc_reads add column if not exists next_try_at timestamptz;
alter table public.doc_reads add column if not exists ticket uuid;
alter table public.doc_reads add column if not exists ticket_expires_at timestamptz;
alter table public.doc_reads add column if not exists waits int not null default 0;   -- waits after "busy, try later"
create unique index if not exists doc_reads_ticket on public.doc_reads (ticket) where ticket is not null;
create index if not exists doc_reads_run on public.doc_reads (run_id, status) where run_id is not null;

-- what a document says, with how sure the reader was, and which file said it
alter table public.contract_claims add column if not exists confidence text;
alter table public.contract_claims add column if not exists file_id uuid references public.files(id) on delete cascade;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'contract_claims_confidence_ok') then
    alter table public.contract_claims add constraint contract_claims_confidence_ok check (confidence is null or confidence in ('high', 'medium', 'low'));
  end if;
end $$;
create index if not exists contract_claims_file on public.contract_claims (file_id) where file_id is not null;

-- ───────────────────────── A3. Small helpers ─────────────────────────
-- Personal details never stay in what was read: these keys go wherever they are (unless they only say yes or no), and every run of 8 or more digits
-- (an identity number, a phone number) and every dashed phone number becomes •••.
create or replace function public.doc_clean(p jsonb) returns jsonb
language plpgsql immutable set search_path = public, extensions as $$
declare r jsonb; k text; v jsonb;
begin
  case jsonb_typeof(p)
    when 'object' then
      r := '{}'::jsonb;
      for k, v in select * from jsonb_each(p) loop
        -- (a yes/no carries no personal detail: signatures.parents stays)
        if lower(k) in ('id_number', 'parents', 'guardians', 'address', 'phone') and jsonb_typeof(v) <> 'boolean' then continue; end if;
        r := r || jsonb_build_object(k, public.doc_clean(v));
      end loop;
      return r;
    when 'array' then
      return coalesce((select jsonb_agg(public.doc_clean(e) order by i) from jsonb_array_elements(p) with ordinality t(e, i)), '[]'::jsonb);
    when 'string' then
      return to_jsonb(regexp_replace(regexp_replace(p #>> '{}', '\d{8,}', '•••', 'g'), '\d{2,3}-\d{3}-?\d{4}', '•••', 'g'));
    else
      return p;
  end case;
end $$;

-- A claim's value in the unit of the contract's column, so values from different sources can be compared:
-- money in agorot (a person writes agorot; sheets and documents write shekels), months as a plain number, dates as
-- YYYY-MM-DD, signed as true/false. Null when the value cannot be read.
create or replace function public.claim_norm(p_field text, p_source text, p_value text) returns text
language plpgsql immutable set search_path = public, extensions as $$
declare n numeric; s text := trim(coalesce(p_value, ''));
begin
  if s = '' then return null; end if;
  if p_field in ('monthly_agorot', 'season_total_agorot') then
    n := public.num_or_null(s);
    if n is null then return null; end if;
    return (case when p_source = 'manual' then round(n) else round(n * 100) end)::bigint::text;
  elsif p_field = 'pay_months' then
    n := public.num_or_null(s);
    return case when n is null then null else trim_scale(n)::text end;
  elsif p_field in ('starts_on', 'ends_on') then
    return (public.loose_date(s)).d::text;
  elsif p_field = 'signed' then
    return case when lower(s) in ('true', 't', 'כן') or s like 'עד %' then 'true' when lower(s) in ('false', 'f', 'לא') then 'false' end;
  end if;
  return s;
end $$;

-- The value a contract shows for a field, in the same form as claim_norm.
create or replace function public.contract_value(c public.contracts, p_field text) returns text
language sql immutable set search_path = public, extensions as $$
  select case p_field
    when 'monthly_agorot' then c.monthly_agorot::text
    when 'season_total_agorot' then c.season_total_agorot::text
    when 'pay_months' then trim_scale(c.pay_months)::text
    when 'starts_on' then c.starts_on::text
    when 'ends_on' then c.ends_on::text
    when 'signed' then c.signed::text
  end
$$;

-- The review list is rebuilt after every change that can touch it, unless a caller holds it to rebuild once at the end.
create or replace function public.review_after(p_project uuid) returns void
language plpgsql security definer set search_path = public, extensions as $$
begin
  if coalesce(current_setting('app.review_hold', true), '') <> 'on' and p_project is not null then
    perform public.review_build_inner(p_project);
  end if;
end $$;

-- ───────────────────────── A4. The value rule ─────────────────────────
-- The high-confidence documents' word on a contract, on every field no person decided. The latest document wins.
create or replace function public.contract_apply_docs_inner(p_contract uuid) returns void
language plpgsql security definer set search_path = public, extensions as $$
declare dj jsonb;
begin
  select coalesce(jsonb_object_agg(q.field, q.v), '{}'::jsonb) into dj from (
    select distinct on (cl.field) cl.field, public.claim_norm(cl.field, 'document', cl.value) v
      from public.contract_claims cl
     where cl.contract_id = p_contract and cl.source = 'document' and cl.confidence = 'high'
       and public.claim_norm(cl.field, 'document', cl.value) is not null
       and not exists (select 1 from public.contract_claims m where m.contract_id = p_contract and m.source = 'manual' and m.field = cl.field)
     order by cl.field, cl.at desc, cl.origin) q;
  if dj = '{}'::jsonb then return; end if;
  perform set_config('app.change_source', 'document', true);
  update public.contracts set
    signed = case when dj ? 'signed' then (dj->>'signed')::boolean else signed end,
    starts_on = case when dj ? 'starts_on' then (dj->>'starts_on')::date else starts_on end,
    ends_on = case when dj ? 'ends_on' then (dj->>'ends_on')::date else ends_on end,
    ends_approx = case when dj ? 'ends_on' then false else ends_approx end,
    ends_text = case when dj ? 'ends_on' then dj->>'ends_on' else ends_text end,
    monthly_agorot = case when dj ? 'monthly_agorot' then (dj->>'monthly_agorot')::bigint else monthly_agorot end,
    pay_months = case when dj ? 'pay_months' then (dj->>'pay_months')::numeric else pay_months end,
    season_total_agorot = case when dj ? 'season_total_agorot' then (dj->>'season_total_agorot')::bigint else season_total_agorot end
  where id = p_contract;
end $$;

-- contracts_build as before (0004), with one change: a field that a high-confidence document decides is not written
-- from the sheets; the document's value is written after, logged as 'document'.
create or replace function public.contracts_build_inner(p_project uuid) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare v_proj uuid := p_project; v_season uuid; r record; v_id uuid; v_new int := 0; v_n int := 0;
  v_signed text; v_has text; v_end text; v_start text; v_monthly numeric; v_months numeric; v_total numeric; v_terms text; v_d date; v_approx boolean; v_s date; v_x boolean; v_files int;
begin
  if v_proj is null then raise exception 'err.project_required'; end if;
  select id into v_season from public.seasons where project_id = v_proj and is_current;
  for r in select p.id from public.players p where p.project_id = v_proj loop
    perform set_config('app.change_source', 'sheet', true);
    v_signed := public.sheet_pick(r.id, 'signed', false); v_has := public.sheet_pick(r.id, 'has_contract', false);
    v_end := coalesce(public.sheet_pick(r.id, 'end', false), public.sheet_pick(r.id, 'squad_end', false)); v_start := public.sheet_pick(r.id, 'start', false);
    v_monthly := public.num_or_null(public.sheet_pick(r.id, 'monthly', true)); v_months := public.num_or_null(public.sheet_pick(r.id, 'pay_months', true));
    v_total := public.num_or_null(public.sheet_pick(r.id, 'season_cost', true)); v_terms := public.sheet_pick(r.id, 'terms', false);
    select count(*) into v_files from public.files where player_id = r.id and kind = 'contract' and removed_at is null;
    if v_signed like 'עד %' and v_end is null then v_end := v_signed; end if;
    select d, approx into v_d, v_approx from public.loose_date(v_end);
    select d, approx into v_s, v_x from public.loose_date(v_start);
    if not coalesce(coalesce(v_monthly, 0) > 0 or coalesce(v_total, 0) > 0 or v_has = 'כן' or v_signed = 'כן' or v_signed like 'עד %' or v_d is not null or v_files > 0, false) then continue; end if;
    select id into v_id from public.contracts where project_id = v_proj and player_id = r.id and season_id = v_season;
    if v_id is null then
      insert into public.contracts (project_id, player_id, season_id, origin) values (v_proj, r.id, v_season,
        case when v_signed is null and v_has is null and v_monthly is null and v_total is null and v_d is null then 'document' else 'sheet' end) returning id into v_id;
      v_new := v_new + 1;
    end if;
    update public.contracts c set
      signed = case when m ? 'signed' or d ? 'signed' then c.signed else case when v_signed = 'כן' or v_signed like 'עד %' then true when v_signed = 'לא' then false end end,
      sheet_has_contract = case when v_has = 'כן' then true when v_has = 'לא' then false end,
      needs_new = coalesce(public.sheet_pick(r.id, 'needs_new', false) = 'כן', false),
      starts_on = case when m ? 'starts_on' or d ? 'starts_on' then c.starts_on else v_s end,
      ends_on = case when m ? 'ends_on' or d ? 'ends_on' then c.ends_on else v_d end,
      ends_approx = case when m ? 'ends_on' or d ? 'ends_on' then c.ends_approx else coalesce(v_approx, false) end,
      ends_text = case when m ? 'ends_on' or d ? 'ends_on' then c.ends_text else v_end end,
      monthly_agorot = case when m ? 'monthly_agorot' or d ? 'monthly_agorot' then c.monthly_agorot else round(v_monthly * 100)::bigint end,
      pay_months = case when m ? 'pay_months' or d ? 'pay_months' then c.pay_months else v_months end,
      season_total_agorot = case when m ? 'season_total_agorot' or d ? 'season_total_agorot' then c.season_total_agorot else round(v_total * 100)::bigint end,
      terms_text = case when m ? 'terms_text' then c.terms_text else v_terms end
    from (select coalesce(jsonb_object_agg(field, true) filter (where source = 'manual'), '{}'::jsonb) m,
                 coalesce(jsonb_object_agg(field, true) filter (where source = 'document' and confidence = 'high'
                                                               and public.claim_norm(field, 'document', value) is not null), '{}'::jsonb) d
            from public.contract_claims where contract_id = v_id) x
    where c.id = v_id;
    perform public.contract_apply_docs_inner(v_id);
    perform set_config('app.change_source', 'sheet', true);
    delete from public.contract_claims where contract_id = v_id and source = 'sheet';
    insert into public.contract_claims (contract_id, field, source, origin, value)
    select distinct on (f.field, s.file_path || ' · ' || s.sheet || case when f.key = 'squad_end' then ' · סגל' else '' end)
           v_id, f.field, 'sheet', s.file_path || ' · ' || s.sheet || case when f.key = 'squad_end' then ' · סגל' else '' end,
           case when f.money then trim(to_char(public.num_or_null(s.data->>f.key), 'FM999999990.##'), '.') else s.data->>f.key end
      from public.sheet_rows s
      cross join (values ('monthly_agorot','monthly',true), ('pay_months','pay_months',true), ('season_total_agorot','season_cost',true), ('signed','signed',false),
                         ('ends_on','end',false), ('ends_on','squad_end',false), ('starts_on','start',false)) f(field, key, money)
     where s.player_id = r.id and s.kind in ('roster','cards','player_pay') and coalesce(s.data->>f.key, '') <> ''
       and (not f.money or public.num_or_null(s.data->>f.key) is not null)
     order by f.field, s.file_path || ' · ' || s.sheet || case when f.key = 'squad_end' then ' · סגל' else '' end, s.read_at desc
    on conflict (contract_id, field, source, origin) do update set value = excluded.value, at = now();
    v_n := v_n + 1;
  end loop;
  return jsonb_build_object('contracts', v_n, 'new', v_new);
end $$;

create or replace function public.contracts_build(p_project uuid default null) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare v_proj uuid := p_project; v jsonb;
begin
  if auth.uid() is not null then
    if not public.is_admin() then raise exception 'err.admin_only'; end if;
    v_proj := public.my_project();
  end if;
  if v_proj is null then raise exception 'err.project_required'; end if;
  v := public.contracts_build_inner(v_proj);
  perform public.review_after(v_proj);
  return v;
end $$;

-- ───────────────────────── A5. From what was read to claims ─────────────────────────
create or replace function public.doc_apply_inner(p_file uuid) returns int
language plpgsql security definer set search_path = public, extensions as $$
declare f public.files; v_facts jsonb; v_cur uuid; v_conf jsonb; v_at timestamptz; v_sig text; v_season uuid; v_targets uuid[]; v_c uuid; v_n int := 0; v_k int;
  v_monthly numeric; v_months numeric; v_total numeric; v_start text; v_end text; v_lines jsonb;
begin
  select * into f from public.files where id = p_file;
  if f.id is null then return 0; end if;
  -- this file's earlier word goes first, wherever it was written
  delete from public.contract_claims where file_id = p_file and source = 'document';
  select facts into v_facts from public.doc_reads where file_id = p_file and status = 'done';
  if f.player_id is null or v_facts is null or f.removed_at is not null or jsonb_typeof(v_facts) <> 'object' then return 0; end if;
  select id into v_cur from public.seasons where project_id = f.project_id and is_current;
  v_conf := case when jsonb_typeof(v_facts->'confidence') = 'object' then v_facts->'confidence' else '{}'::jsonb end;
  v_at := coalesce((public.loose_date(v_facts->>'signed_on')).d::timestamptz, f.modified_at, now());
  if jsonb_typeof(v_facts->'signatures') = 'object' then
    v_sig := case when (v_facts->'signatures'->>'player') = 'true' and (v_facts->'signatures'->>'club') = 'true' then 'true'
                  when (v_facts->'signatures'->>'player') = 'false' or (v_facts->'signatures'->>'club') = 'false' then 'false' end;
  end if;
  v_start := (public.loose_date(v_facts->>'starts_on')).d::text;
  v_end := (public.loose_date(v_facts->>'ends_on')).d::text;

  -- the pay lines, each with the season it names (an unnamed season is the current one; a season the club does not
  -- have is left out)
  select coalesce(jsonb_agg(jsonb_build_object('season_id', x.sid, 'monthly', x.monthly, 'months', x.months, 'total', x.total)), '[]'::jsonb) into v_lines
    from (select case when nullif(trim(e->>'season'), '') is null then v_cur
                      else (select s.id from public.seasons s where s.project_id = f.project_id and s.label = trim(e->>'season')) end sid,
                 public.num_or_null(e->>'monthly') monthly, public.num_or_null(e->>'months') months, public.num_or_null(e->>'total') total
            from jsonb_array_elements(case when jsonb_typeof(v_facts->'pay') = 'array' then v_facts->'pay' else '[]'::jsonb end) e
           where jsonb_typeof(e) = 'object') x
   where x.sid is not null;
  v_targets := array(select distinct (l->>'season_id')::uuid from jsonb_array_elements(v_lines) l);
  if coalesce(array_length(v_targets, 1), 0) = 0 then v_targets := array[v_cur]; end if;

  foreach v_season in array v_targets loop
    if v_season is null then continue; end if;
    -- several pay lines of one season (salary, expenses, travel) are paid together: their sums add up
    select sum((l->>'monthly')::numeric), max((l->>'months')::numeric), sum((l->>'total')::numeric) into v_monthly, v_months, v_total
      from jsonb_array_elements(v_lines) l where (l->>'season_id')::uuid = v_season;
    insert into public.contracts (project_id, player_id, season_id, origin) values (f.project_id, f.player_id, v_season, 'document')
    on conflict (project_id, player_id, season_id) do nothing;
    select id into v_c from public.contracts where project_id = f.project_id and player_id = f.player_id and season_id = v_season;
    insert into public.contract_claims (contract_id, field, source, origin, value, at, confidence, file_id)
    select v_c, x.field, 'document', f.path, x.val, v_at,
           case when v_conf->>x.ck in ('high', 'medium', 'low') then v_conf->>x.ck else 'low' end, p_file
      from (values ('monthly_agorot', trim(to_char(v_monthly, 'FM999999990.##'), '.'), 'monthly'),
                   ('pay_months', trim(to_char(v_months, 'FM999990.##'), '.'), 'months'),
                   ('season_total_agorot', trim(to_char(v_total, 'FM999999990.##'), '.'), 'total'),
                   ('starts_on', v_start, 'starts_on'),
                   ('ends_on', v_end, 'ends_on'),
                   ('signed', v_sig, 'signed')) x(field, val, ck)
     where nullif(x.val, '') is not null
    on conflict (contract_id, field, source, origin) do update
      set value = excluded.value, at = excluded.at, confidence = excluded.confidence, file_id = excluded.file_id;
    get diagnostics v_k = row_count;
    v_n := v_n + v_k;
    perform public.contract_apply_docs_inner(v_c);
  end loop;
  return v_n;
end $$;

-- ───────────────────────── A6. Reading runs, driven by the database ─────────────────────────
-- Nobody's browser reads the files. An admin (or the database owner, or later the sync) asks for a run; the database
-- puts the files into it and, every minute (pg_cron) and after every file that ends, starts the next ones: each start
-- gives the file a single-use ticket and posts it to the Edge Function doc-reader (pg_net). The function opens the
-- ticket, reads the file in the background and reports back with doc_read_finish / doc_estimate_save / doc_read_fail.
create or replace function public.doc_config(p_key text) returns text
language sql stable security definer set search_path = public, extensions as $$
  select value from public.system_config where key = p_key
$$;

-- Starts what can start in the project's active runs, takes back what got stuck, and closes runs that are over.
create or replace function public.doc_tick_inner(p_project uuid) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare r public.doc_runs; v_url text := public.doc_config('functions_url'); v_row public.doc_reads; v_started int := 0; v_reading int;
begin
  if p_project is null then return null; end if;
  perform pg_advisory_xact_lock(hashtext('doc_tick:' || p_project::text));
  for r in select * from public.doc_runs where project_id = p_project and status = 'active' order by started_at loop
    -- (a) a file reading for more than 6 minutes: back in line; its 3rd attempt that hangs ends it
    update public.doc_reads set
        status = case when attempts >= 3 and r.mode = 'read' then 'failed' else 'queued' end,
        error = case when attempts >= 3 then 'err.timeout' else error end,
        finished_at = case when attempts >= 3 and r.mode = 'read' then now() else finished_at end,
        run_id = case when attempts >= 3 and r.mode = 'count' then null else run_id end,
        attempts = case when attempts >= 3 and r.mode = 'count' then 0 else attempts end,
        ticket = null, ticket_expires_at = null, updated_at = now()
     where run_id = r.id and status = 'reading' and started_at < now() - interval '6 minutes';
    -- (b) start files while fewer than "parallel" are reading
    loop
      select count(*) into v_reading from public.doc_reads where run_id = r.id and status = 'reading';
      exit when v_reading >= r.parallel;
      if v_url is null then
        update public.doc_runs set status = 'stopped', finished_at = now(), stop_reason = 'err.no_functions_url' where id = r.id;
        update public.doc_reads set run_id = null where run_id = r.id and status = 'queued';
        exit;
      end if;
      select d.* into v_row from public.doc_reads d join public.files f on f.id = d.file_id
       where d.run_id = r.id and d.status = 'queued' and (d.next_try_at is null or d.next_try_at <= now())
       order by d.created_at, f.path limit 1 for update of d skip locked;
      exit when v_row.id is null;
      update public.doc_reads set status = 'reading', attempts = attempts + 1, started_at = now(), finished_at = null,
             ticket = gen_random_uuid(), ticket_expires_at = now() + interval '10 minutes', updated_at = now()
       where id = v_row.id returning * into v_row;
      perform net.http_post(url := v_url || '/doc-reader', body := jsonb_build_object('ticket', v_row.ticket),
                            headers := '{"Content-Type":"application/json"}'::jsonb, timeout_milliseconds := 5000);
      v_started := v_started + 1;
      v_row := null;
    end loop;
    -- (c) nothing waiting and nothing reading: the run is over
    if not exists (select 1 from public.doc_reads where run_id = r.id and status in ('queued', 'reading'))
       and (select status from public.doc_runs where id = r.id) = 'active' then
      update public.doc_runs set status = 'done', finished_at = now() where id = r.id;
    end if;
  end loop;
  return jsonb_build_object('started', v_started);
end $$;

-- for pg_cron: every project with an active run
create or replace function public.doc_tick() returns void
language plpgsql security definer set search_path = public, extensions as $$
declare v uuid;
begin
  for v in select distinct project_id from public.doc_runs where status = 'active' loop
    perform public.doc_tick_inner(v);
  end loop;
end $$;

-- A run of one project and mode (one active at a time): the files that need it go into it, and it starts.
-- read: every stored contract file that was never read, changed since it was read, or failed.
-- count: every stored contract file not read yet whose size in tokens is not known.
create or replace function public.doc_run_request_inner(p_project uuid, p_mode text, p_parallel int, p_user uuid) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare v_run public.doc_runs; v_added int;
begin
  if p_project is null then raise exception 'err.project_required'; end if;
  if p_mode is null or p_mode not in ('read', 'count') then raise exception 'err.mode_unknown'; end if;
  if p_parallel is null or p_parallel not between 1 and 3 then raise exception 'err.parallel_invalid'; end if;
  perform pg_advisory_xact_lock(hashtext('doc_tick:' || p_project::text));
  select * into v_run from public.doc_runs where project_id = p_project and mode = p_mode and status = 'active';
  if v_run.id is null then
    insert into public.doc_runs (project_id, mode, model, parallel, requested_by, files_total)
    values (p_project, p_mode, coalesce(public.doc_config('doc_model'), 'claude-opus-5-5'), p_parallel, p_user, 0) returning * into v_run;
  end if;
  insert into public.doc_reads (project_id, file_id, status)
  select f.project_id, f.id, 'queued' from public.files f
   where f.project_id = p_project and f.kind = 'contract' and f.removed_at is null and f.storage_path is not null and f.uploaded_at is not null
     and not exists (select 1 from public.doc_reads d where d.file_id = f.id)
  on conflict (file_id) do nothing;
  if p_mode = 'read' then
    update public.doc_reads d set run_id = v_run.id, status = 'queued', attempts = 0, waits = 0, next_try_at = null, ticket = null, ticket_expires_at = null, updated_at = now()
      from public.files f
     where f.id = d.file_id and d.project_id = p_project and f.kind = 'contract' and f.removed_at is null and f.uploaded_at is not null
       and d.run_id is distinct from v_run.id
       and (d.status in ('queued', 'failed') or (d.status = 'done' and f.modified_at > coalesce(d.file_modified_at, '-infinity'::timestamptz)));
  else
    update public.doc_reads d set run_id = v_run.id, attempts = 0, waits = 0, next_try_at = null, updated_at = now()
      from public.files f
     where f.id = d.file_id and d.project_id = p_project and f.kind = 'contract' and f.removed_at is null and f.uploaded_at is not null
       and d.status = 'queued' and d.est_input_tokens is null and d.run_id is null;
  end if;
  get diagnostics v_added = row_count;
  update public.doc_runs set files_total = files_total + v_added where id = v_run.id returning * into v_run;
  perform public.doc_tick_inner(p_project);
  select * into v_run from public.doc_runs where id = v_run.id;
  return jsonb_build_object('run_id', v_run.id, 'mode', v_run.mode, 'model', v_run.model, 'status', v_run.status,
                            'parallel', v_run.parallel, 'files_total', v_run.files_total, 'added', v_added);
end $$;

create or replace function public.doc_run_request(p_mode text default 'read', p_parallel int default 1) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare v jsonb;
begin
  if not public.is_admin() then raise exception 'err.admin_only'; end if;
  v := public.doc_run_request_inner(public.my_project(), p_mode, p_parallel, auth.uid());
  perform public.audit('documents.run', 'doc_run', v->>'run_id', jsonb_build_object('mode', p_mode, 'parallel', p_parallel, 'added', v->'added'));
  return v;
end $$;

-- For the database owner only (SQL editor, or a later sync job): no screen and no key can call it.
create or replace function public.doc_run_start_system(p_mode text default 'read', p_parallel int default 1, p_project uuid default null) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare v_proj uuid := p_project;
begin
  if v_proj is null then
    if (select count(*) from public.projects) <> 1 then raise exception 'err.project_required'; end if;
    select id into v_proj from public.projects;
  end if;
  return public.doc_run_request_inner(v_proj, p_mode, p_parallel, null);
end $$;

create or replace function public.doc_run_stop(p_run uuid) returns void
language plpgsql security definer set search_path = public, extensions as $$
begin
  if not public.is_admin() then raise exception 'err.admin_only'; end if;
  update public.doc_runs set status = 'stopped', finished_at = now(), stop_reason = 'manual'
   where id = p_run and project_id = public.my_project() and status = 'active';
  if not found then raise exception 'err.not_found'; end if;
  update public.doc_reads set run_id = null, next_try_at = null where run_id = p_run and status = 'queued';
  perform public.audit('documents.stop', 'doc_run', p_run::text);
end $$;

-- What the documents screen shows about reading: the run going on, the last one, where the files stand, and money.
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
  select coalesce(sum(q.est_input_tokens), 0) into v_est from public.doc_queue() q where q.status in ('queued', 'reading');
  return jsonb_build_object('active', v_active, 'last', v_last, 'counts', v_counts,
    'cost_micro', (select coalesce(sum(cost_micro), 0) from public.doc_reads where project_id = v_proj),
    'est_input_tokens', v_est, 'est_model', v_model,
    'est_cost_micro', public.ai_cost_micro(v_model, least(v_est, 2147483647)::int, 0));
end $$;

-- The Edge Function's way in: a ticket the database gave out, good once, for 10 minutes, for a file being read.
create or replace function public.doc_ticket_open(p_ticket uuid) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare d public.doc_reads; f public.files; r public.doc_runs;
begin
  select * into d from public.doc_reads where ticket = p_ticket and status = 'reading' and ticket_expires_at > now() for update;
  if d.id is null or p_ticket is null then raise exception 'err.ticket'; end if;
  update public.doc_reads set ticket = null, ticket_expires_at = null, file_modified_at = (select modified_at from public.files where id = d.file_id), updated_at = now()
   where id = d.id;
  select * into f from public.files where id = d.file_id;
  select * into r from public.doc_runs where id = d.run_id;
  if f.storage_path is null then raise exception 'err.ticket'; end if;
  return jsonb_build_object('file_id', f.id, 'storage_path', f.storage_path, 'file_name', f.name,
                            'mode', coalesce(r.mode, 'read'), 'model', coalesce(r.model, public.doc_config('doc_model'), 'claude-opus-5-5'));
end $$;

drop function if exists public.doc_read_start(uuid);
drop function if exists public.doc_read_finish(uuid, text, int, int, int, jsonb, uuid);
create or replace function public.doc_read_finish(p_file uuid, p_model text, p_pages int, p_in int, p_out int, p_facts jsonb) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare f public.files; v_facts jsonb; v_cost bigint; v_claims int; v_before bigint; v_after bigint; v_built jsonb; v_user uuid;
begin
  select * into f from public.files where id = p_file;
  if f.id is null then raise exception 'err.not_found'; end if;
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

-- p_retry_after (seconds): the service was busy (rate limit, overload). The file waits and tries again; this does not
-- count as an attempt, up to 8 waits. Without it the reading failed. In a count run a file that cannot be counted
-- simply leaves the run unread.
drop function if exists public.doc_read_fail(uuid, text);
create or replace function public.doc_read_fail(p_file uuid, p_error text, p_retry_after int default null) returns void
language plpgsql security definer set search_path = public, extensions as $$
declare f public.files; d public.doc_reads; v_mode text; v_err text := left(coalesce(nullif(trim(p_error), ''), 'unknown'), 300);
begin
  select * into f from public.files where id = p_file;
  if f.id is null then raise exception 'err.not_found'; end if;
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

-- The size of a file in tokens, counted for free before reading. In a count run the file goes back to waiting unread.
create or replace function public.doc_estimate_save(p_file uuid, p_tokens int) returns void
language plpgsql security definer set search_path = public, extensions as $$
declare f public.files;
begin
  select * into f from public.files where id = p_file;
  if f.id is null then raise exception 'err.not_found'; end if;
  insert into public.doc_reads (project_id, file_id, status, est_input_tokens) values (f.project_id, f.id, 'queued', p_tokens)
  on conflict (file_id) do update set est_input_tokens = excluded.est_input_tokens, updated_at = now();
  update public.doc_reads d set status = 'queued', run_id = null, attempts = 0, next_try_at = null, error = null, ticket = null, ticket_expires_at = null
   where d.file_id = p_file and d.status = 'reading' and exists (select 1 from public.doc_runs r where r.id = d.run_id and r.mode = 'count');
  perform public.doc_tick_inner(f.project_id);
end $$;

-- The documents screen: every contract file, read or not. A file changed since it was read waits to be read again.
drop function if exists public.doc_queue();
create function public.doc_queue()
returns table (file_id uuid, file_name text, path text, player_id uuid, player_name text, team_name text, size bigint, status text,
               model text, pages int, est_input_tokens int, input_tokens int, output_tokens int, cost_micro bigint,
               finished_at timestamptz, error text, facts jsonb, run_id uuid, attempts int, next_try_at timestamptz)
language sql stable security definer set search_path = public, extensions as $$
  select f.id, f.name, f.path, f.player_id, p.full_name,
         (select t.name from public.team_players tp join public.teams t on t.id = tp.team_id join public.seasons s on s.id = tp.season_id
           where tp.player_id = f.player_id and s.is_current order by t.sort limit 1),
         f.size,
         case when d.id is null or d.status = 'queued' then 'queued'
              when d.status in ('done', 'failed') and f.modified_at > coalesce(d.file_modified_at, '-infinity'::timestamptz) then 'queued'
              else d.status end,
         d.model, d.pages, d.est_input_tokens, d.input_tokens, d.output_tokens, d.cost_micro, d.finished_at, d.error, d.facts,
         d.run_id, d.attempts, d.next_try_at
    from public.files f
    left join public.players p on p.id = f.player_id
    left join public.doc_reads d on d.file_id = f.id
   where f.project_id = public.my_project() and f.kind = 'contract' and f.removed_at is null and public.can('documents')
   order by p.full_name nulls last, f.name
$$;

-- ───────────────────────── B. The review list ─────────────────────────
create table if not exists public.review_items (
  id uuid primary key default gen_random_uuid(),
  project_id uuid not null references public.projects(id) on delete cascade,
  kind text not null,
  fingerprint text not null,
  severity text not null check (severity in ('high', 'medium', 'low')),
  player_id uuid references public.players(id) on delete cascade,
  contract_id uuid references public.contracts(id) on delete cascade,
  file_id uuid references public.files(id) on delete cascade,
  data jsonb not null default '{}',
  status text not null default 'open' check (status in ('open', 'done', 'dismissed', 'gone')),
  decision text,
  note text,
  decided_by uuid,
  decided_at timestamptz,
  first_seen timestamptz not null default now(),
  last_seen timestamptz not null default now(),
  unique (project_id, fingerprint)
);
create index if not exists review_items_project_status on public.review_items (project_id, status);

-- which area a kind belongs to: who may see it and decide it
create or replace function public.review_area(p_kind text) returns text language sql immutable set search_path = public, extensions as $$
  select case
    when p_kind in ('paid_no_contract', 'payment_overdue', 'payment_differs') then 'payments'
    when p_kind in ('folder_unmatched', 'sheets_differ', 'doc_differs', 'doc_fill', 'doc_failed', 'doc_minor_unsigned',
                    'signed_no_file', 'needs_contract', 'contract_ending') then 'contracts'
    else 'players' end
$$;

create or replace function public.review_build_inner(p_project uuid) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare v_now timestamptz := clock_timestamp(); v_season uuid; v_found int; v_gone int;
begin
  if p_project is null then return null; end if;
  select id into v_season from public.seasons where project_id = p_project and is_current;
  with
  cc as (
    select c.id contract_id, c.player_id, cl.field, cl.source, cl.origin, cl.value, cl.confidence, cl.file_id,
           public.claim_norm(cl.field, cl.source, cl.value) norm, public.contract_value(c, cl.field) shown
      from public.contracts c join public.contract_claims cl on cl.contract_id = c.id
     where c.project_id = p_project and cl.field in ('monthly_agorot', 'pay_months', 'season_total_agorot', 'starts_on', 'ends_on', 'signed')),
  dec as (
    select contract_id, field,
           case when bool_or(source = 'manual') then 'manual'
                when bool_or(source = 'document' and confidence = 'high' and norm is not null) then 'document'
                when bool_or(source = 'sheet') then 'sheet' end decider
      from cc group by contract_id, field),
  due as (
    select c.player_id, c.monthly_agorot, m.month, m.due_agorot, m.due_on
      from public.contracts c join public.seasons s on s.id = c.season_id,
           lateral public.contract_months(s.starts_on, c.starts_on, c.monthly_agorot, c.pay_months) m
     where c.project_id = p_project and c.season_id = v_season),
  paidm as (
    select p.player_id, p.month,
           coalesce(sum(p.amount_agorot) filter (where p.source = 'manual'), max(p.amount_agorot) filter (where p.source = 'sheet'))::bigint paid,
           max(p.amount_agorot) filter (where p.source = 'sheet') sheet_a,
           (sum(p.amount_agorot) filter (where p.source = 'manual'))::bigint manual_a
      from public.payments p where p.project_id = p_project and p.season_id = v_season group by p.player_id, p.month),
  bal as (
    select x.player_id, coalesce(x.due_td, 0) due_td, coalesce(y.paid, 0) paid, x.monthly
      from (select player_id, sum(due_agorot) filter (where due_on <= current_date) due_td, max(monthly_agorot) monthly from due group by player_id) x
      left join (select player_id, sum(paid) paid from paidm group by player_id) y on y.player_id = x.player_id),
  found (kind, fingerprint, severity, player_id, contract_id, file_id, data) as (
    -- a contract folder nobody belongs to yet
    select 'folder_unmatched', 'folder_unmatched:' || coalesce(f.folder, '') || '/' || f.player_folder, 'medium', null::uuid, null::uuid, null::uuid,
           jsonb_build_object('folder', f.folder, 'player_folder', f.player_folder, 'files', count(*),
             'candidates', coalesce((select jsonb_agg(jsonb_build_object('id', p.id, 'name', p.full_name) order by p.full_name)
                                       from public.players p
                                      where p.id = any (coalesce((select u.candidates from public.unmatched_names u
                                                                  where u.project_id = p_project and u.source is not distinct from f.folder
                                                                    and u.name = f.player_folder and u.resolved_player is null limit 1), '{}'))), '[]'::jsonb))
      from public.files f
     where f.project_id = p_project and f.kind = 'contract' and f.removed_at is null and f.player_id is null and f.player_folder is not null
     group by f.folder, f.player_folder
    union all
    select 'name_check', 'name_check:' || p.id, 'low', p.id, null, null, jsonb_build_object('name', p.full_name)
      from public.players p where p.project_id = p_project and p.name_check
    union all
    -- sheets that disagree, where neither a person nor a sure document decided
    select 'sheets_differ', 'sheets_differ:' || s.contract_id || ':' || s.field || ':' || md5(string_agg(distinct s.norm, '|' order by s.norm)),
           'medium', s.player_id, s.contract_id, null,
           jsonb_build_object('field', s.field, 'values', jsonb_agg(jsonb_build_object('value', s.value, 'norm', s.norm, 'origin', s.origin) order by s.origin))
      from cc s join dec d on d.contract_id = s.contract_id and d.field = s.field
     where s.source = 'sheet' and s.norm is not null and d.decider = 'sheet'
     group by s.contract_id, s.player_id, s.field
    having count(distinct s.norm) > 1
    union all
    -- a document that says something other than what is shown
    select 'doc_differs', 'doc_differs:' || s.contract_id || ':' || s.field || ':' || s.file_id || ':' || s.norm,
           case when s.field in ('monthly_agorot', 'season_total_agorot', 'pay_months', 'starts_on', 'ends_on') then 'high' else 'medium' end,
           s.player_id, s.contract_id, s.file_id,
           jsonb_build_object('field', s.field, 'value', s.value, 'norm', s.norm, 'confidence', s.confidence, 'shown', s.shown, 'decided_by', d.decider)
      from cc s join dec d on d.contract_id = s.contract_id and d.field = s.field
     where s.source = 'document' and s.norm is not null and s.shown is not null and s.norm <> s.shown
    union all
    -- a document that is not sure, about a field that is empty
    select 'doc_fill', 'doc_fill:' || s.contract_id || ':' || s.field || ':' || s.file_id || ':' || s.norm, 'medium',
           s.player_id, s.contract_id, s.file_id,
           jsonb_build_object('field', s.field, 'value', s.value, 'norm', s.norm, 'confidence', s.confidence)
      from cc s
     where s.source = 'document' and coalesce(s.confidence, 'low') <> 'high' and s.norm is not null and s.shown is null
    union all
    select 'doc_failed', 'doc_failed:' || r.file_id, 'low', f.player_id, null, r.file_id, jsonb_build_object('error', r.error)
      from public.doc_reads r join public.files f on f.id = r.file_id
     where r.project_id = p_project and r.status = 'failed' and f.removed_at is null
    union all
    select 'doc_minor_unsigned', 'doc_minor_unsigned:' || r.file_id, 'high', f.player_id, null, r.file_id,
           jsonb_build_object('doc_kind', r.facts->>'doc_kind')
      from public.doc_reads r join public.files f on f.id = r.file_id
     where r.project_id = p_project and r.status = 'done' and f.removed_at is null
       and (r.facts->>'is_minor') = 'true' and (r.facts->'signatures'->>'parents') = 'false'
    union all
    select 'signed_no_file', 'signed_no_file:' || c.id, 'medium', c.player_id, c.id, null,
           jsonb_build_object('signed', c.signed, 'sheet_has_contract', c.sheet_has_contract)
      from public.contracts c
     where c.project_id = p_project and c.season_id = v_season and (c.signed is true or c.sheet_has_contract is true)
       and not exists (select 1 from public.files f where f.player_id = c.player_id and f.kind = 'contract' and f.removed_at is null)
    union all
    select 'needs_contract', 'needs_contract:' || c.id, 'medium', c.player_id, c.id, null, '{}'::jsonb
      from public.contracts c where c.project_id = p_project and c.season_id = v_season and c.needs_new
    union all
    -- money went out and the contract names no monthly sum
    select 'paid_no_contract', 'paid_no_contract:' || pm.player_id || ':' || v_season, 'high', pm.player_id, c.id, null,
           jsonb_build_object('paid_agorot', sum(pm.paid), 'months', count(*))
      from paidm pm left join public.contracts c on c.player_id = pm.player_id and c.season_id = v_season
     group by pm.player_id, c.id, c.monthly_agorot
    having coalesce(c.monthly_agorot, 0) = 0 and sum(pm.paid) > 0
    union all
    -- behind on pay: owed to this day − paid, as on the payments screen
    select 'payment_overdue', 'payment_overdue:' || b.player_id || ':' || v_season, 'high', b.player_id,
           (select c.id from public.contracts c where c.player_id = b.player_id and c.season_id = v_season), null,
           jsonb_build_object('balance_agorot', b.due_td - b.paid, 'months_behind', ceil((b.due_td - b.paid)::numeric / nullif(b.monthly, 0))::int,
                              'due_to_date_agorot', b.due_td, 'paid_agorot', b.paid)
      from bal b where b.due_td - b.paid > 0
    union all
    select 'payment_differs', 'payment_differs:' || pm.player_id || ':' || pm.month, 'low', pm.player_id, null, null,
           jsonb_build_object('month', pm.month, 'sheet_agorot', pm.sheet_a, 'manual_agorot', pm.manual_a)
      from paidm pm where pm.sheet_a is not null and pm.manual_a is not null and pm.sheet_a <> pm.manual_a
    union all
    select 'contract_ending', 'contract_ending:' || c.id || ':' || c.ends_on, 'medium', c.player_id, c.id, null,
           jsonb_build_object('ends_on', c.ends_on, 'ends_approx', c.ends_approx)
      from public.contracts c join public.players p on p.id = c.player_id
     where c.project_id = p_project and c.season_id = v_season and c.ends_on is not null and c.ends_on <= current_date + 90 and p.is_active
       and not exists (select 1 from public.team_players tp where tp.player_id = c.player_id and tp.season_id = v_season and tp.status = 'released')
  ),
  up as (
    insert into public.review_items (project_id, kind, fingerprint, severity, player_id, contract_id, file_id, data, status, first_seen, last_seen)
    select distinct on (fingerprint) p_project, kind, fingerprint, severity, player_id, contract_id, file_id, data, 'open', v_now, v_now
      from found order by fingerprint
    on conflict (project_id, fingerprint) do update set
      kind = excluded.kind, severity = excluded.severity, player_id = excluded.player_id, contract_id = excluded.contract_id,
      file_id = excluded.file_id, data = excluded.data, last_seen = excluded.last_seen,
      status = case when public.review_items.status = 'gone' then 'open' else public.review_items.status end
    returning 1)
  select count(*) into v_found from up;
  update public.review_items set status = 'gone' where project_id = p_project and status = 'open' and last_seen < v_now;
  get diagnostics v_gone = row_count;
  return jsonb_build_object('found', v_found, 'gone', v_gone);
end $$;

create or replace function public.review_build() returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
begin
  if not public.is_admin() then raise exception 'err.admin_only'; end if;
  return public.review_build_inner(public.my_project());
end $$;

-- may the caller see this kind (and this player)?
create or replace function public.review_visible(p_kind text, p_player uuid) returns boolean
language sql stable security definer set search_path = public, extensions as $$
  select public.can('review') and public.can(public.review_area(p_kind))
     and (p_player is null or public.all_teams_mine() or public.player_in_scope(p_player))
$$;

create or replace function public.review_list()
returns table (id uuid, kind text, severity text, status text, player_id uuid, player_name text, team_name text, contract_id uuid,
               file_id uuid, file_name text, data jsonb, decision text, note text, decided_by uuid, decided_at timestamptz,
               first_seen timestamptz, last_seen timestamptz)
language sql stable security definer set search_path = public, extensions as $$
  select i.id, i.kind, i.severity, i.status, i.player_id, p.full_name,
         (select t.name from public.team_players tp join public.teams t on t.id = tp.team_id join public.seasons s on s.id = tp.season_id
           where tp.player_id = i.player_id and s.is_current order by t.sort limit 1),
         i.contract_id, i.file_id, f.name, i.data, i.decision, i.note, i.decided_by, i.decided_at, i.first_seen, i.last_seen
    from public.review_items i
    left join public.players p on p.id = i.player_id
    left join public.files f on f.id = i.file_id
   where i.project_id = public.my_project() and i.status in ('open', 'done', 'dismissed') and public.review_visible(i.kind, i.player_id)
   order by (i.status = 'open') desc, case i.severity when 'high' then 0 when 'medium' then 1 else 2 end, i.last_seen desc, i.id
$$;

create or replace function public.review_counts() returns jsonb
language sql stable security definer set search_path = public, extensions as $$
  with o as (select i.kind, i.severity from public.review_items i
              where i.project_id = public.my_project() and i.status = 'open' and public.review_visible(i.kind, i.player_id))
  select jsonb_build_object(
    'total', (select count(*) from o),
    'by_kind', coalesce((select jsonb_object_agg(kind, n) from (select kind, count(*) n from o group by kind) a), '{}'::jsonb),
    'by_severity', coalesce((select jsonb_object_agg(severity, n) from (select severity, count(*) n from o group by severity) b), '{}'::jsonb))
$$;

-- A person's decision on a finding. dismiss / done / reopen change only the finding; accept also does what it says.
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
    elsif it.kind = 'sheets_differ' then
      if not public.can('contracts', 2) then raise exception 'err.not_allowed'; end if;
      v_val := public.claim_norm(it.data->>'field', 'sheet', p_value);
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

-- ───────────────────────── B5. The list follows every change ─────────────────────────
-- The functions below are those of 0003, 0005 and 0007, unchanged but for the last step.
create or replace function public.payments_build() returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare v jsonb;
begin
  if not public.is_admin() then raise exception 'err.admin_only'; end if;
  v := public.payments_from_sheets_inner(public.my_project());
  perform public.review_after(public.my_project());
  return v;
end $$;

create or replace function public.players_fix_names() returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare v jsonb;
begin
  if not public.is_admin() then raise exception 'err.admin_only'; end if;
  v := public.players_fix_names_inner(public.my_project());
  perform public.review_after(public.my_project());
  return v;
end $$;

create or replace function public.player_set_name(p_player uuid, p_first text, p_last text) returns void
language plpgsql security definer set search_path = public, extensions as $$
declare v_old text; v_first text := trim(regexp_replace(coalesce(p_first, ''), '\s+', ' ', 'g')); v_last text := trim(regexp_replace(coalesce(p_last, ''), '\s+', ' ', 'g'));
begin
  if not public.is_admin() then raise exception 'err.admin_only'; end if;
  if v_first = '' or v_last = '' then raise exception 'err.name_required'; end if;
  select full_name into v_old from public.players where id = p_player and project_id = public.my_project();
  if v_old is null then raise exception 'err.not_found'; end if;
  update public.players set first_name = v_first, last_name = v_last, name_source = 'manual', name_check = false where id = p_player;
  if public.name_key(v_old) <> public.name_key(v_first || ' ' || v_last) then
    insert into public.player_aliases (player_id, alias, name_key) values (p_player, v_old, public.name_key(v_old)) on conflict do nothing;
  end if;
  perform public.review_after(public.my_project());
end $$;

create or replace function public.contract_update(p_id uuid, p jsonb) returns void
language plpgsql security definer set search_path = public, extensions as $$
declare k text; c public.contracts;
begin
  if not public.can('contracts', 2) then raise exception 'err.not_allowed'; end if;
  select * into c from public.contracts where id = p_id and project_id = public.my_project();
  if c.id is null then raise exception 'err.not_found'; end if;
  perform set_config('app.change_source', 'manual', true);
  update public.contracts set
    signed = case when p ? 'signed' then (p->>'signed')::boolean else signed end,
    starts_on = case when p ? 'starts_on' then (p->>'starts_on')::date else starts_on end,
    ends_on = case when p ? 'ends_on' then (p->>'ends_on')::date else ends_on end,
    ends_approx = case when p ? 'ends_on' then false else ends_approx end,
    monthly_agorot = case when p ? 'monthly_agorot' then (p->>'monthly_agorot')::bigint else monthly_agorot end,
    pay_months = case when p ? 'pay_months' then (p->>'pay_months')::numeric else pay_months end,
    season_total_agorot = case when p ? 'season_total_agorot' then (p->>'season_total_agorot')::bigint else season_total_agorot end,
    terms_text = case when p ? 'terms_text' then nullif(p->>'terms_text', '') else terms_text end
  where id = p_id;
  for k in select jsonb_object_keys(p) loop
    if k in ('signed','starts_on','ends_on','monthly_agorot','pay_months','season_total_agorot','terms_text') then
      insert into public.contract_claims (contract_id, field, source, origin, value) values (p_id, k, 'manual', '', p->>k)
      on conflict (contract_id, field, source, origin) do update set value = excluded.value, at = now();
    end if;
  end loop;
  perform public.review_after(c.project_id);
end $$;

create or replace function public.payment_add(p_player uuid, p_month date, p_amount_agorot bigint, p_paid_on date default null, p_note text default null) returns uuid
language plpgsql security definer set search_path = public, extensions as $$
declare v_proj uuid := public.my_project(); v_season uuid; v_id uuid; v_m date := date_trunc('month', p_month)::date;
begin
  if not public.can('payments', 2) then raise exception 'err.not_allowed'; end if;
  if p_amount_agorot is null or p_amount_agorot < 0 then raise exception 'err.amount_invalid'; end if;
  if not exists (select 1 from public.players where id = p_player and project_id = v_proj) then raise exception 'err.not_found'; end if;
  select id into v_season from public.seasons where project_id = v_proj and v_m between date_trunc('month', starts_on)::date and ends_on order by starts_on desc limit 1;
  if v_season is null then raise exception 'err.month_outside_season'; end if;
  insert into public.payments (project_id, player_id, season_id, month, amount_agorot, paid_on, source, note)
  values (v_proj, p_player, v_season, v_m, p_amount_agorot, p_paid_on, 'manual', nullif(trim(coalesce(p_note, '')), '')) returning id into v_id;
  perform public.review_after(v_proj);
  return v_id;
end $$;

create or replace function public.payment_delete(p_id uuid) returns void language plpgsql security definer set search_path = public, extensions as $$
begin
  if not public.can('payments', 2) then raise exception 'err.not_allowed'; end if;
  delete from public.payments where id = p_id and project_id = public.my_project() and source = 'manual';
  if not found then raise exception 'err.not_found'; end if;
  perform public.review_after(public.my_project());
end $$;

-- 0005's files_link_players, plus: a file read before it had a player now gives its claims, and the list follows.
create or replace function public.files_link_players() returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare v_proj uuid := public.my_project(); v_season uuid; v_seniors uuid; r record; v_name text; v_player uuid; v_left boolean; v_words text[]; v_n int; v_c uuid;
  v_linked int := 0; v_made int := 0; v_unknown int := 0; v_file uuid;
begin
  if not public.is_admin() then raise exception 'err.admin_only'; end if;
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
                 where r2.project_id = v_proj and r2.status = 'done' and f.player_id is not null
                   and not exists (select 1 from public.contract_claims cl where cl.file_id = r2.file_id) loop
    perform public.doc_apply_inner(v_file);
  end loop;
  perform public.review_after(v_proj);
  return jsonb_build_object('linked', v_linked, 'made', v_made, 'unknown', v_unknown);
end $$;

-- ───────────────────────── Rights ─────────────────────────
-- the Edge Function's calls: service role only
revoke execute on function public.doc_ticket_open(uuid), public.doc_read_finish(uuid,text,int,int,int,jsonb),
  public.doc_read_fail(uuid,text,int), public.doc_estimate_save(uuid,int) from public, anon, authenticated;
grant execute on function public.doc_ticket_open(uuid), public.doc_read_finish(uuid,text,int,int,int,jsonb),
  public.doc_read_fail(uuid,text,int), public.doc_estimate_save(uuid,int) to service_role;
-- the database's own: the tick (pg_cron) and a run started by the owner. Nobody else, not even the service role.
revoke execute on function public.doc_tick(), public.doc_tick_inner(uuid), public.doc_run_start_system(text,int,uuid),
  public.doc_run_request_inner(uuid,text,int,uuid), public.doc_config(text) from public, anon, authenticated, service_role;
-- inner helpers: called by the functions above, never from a screen
revoke execute on function public.ai_cost_micro(text,int,int), public.doc_clean(jsonb), public.claim_norm(text,text,text),
  public.contract_value(public.contracts,text), public.review_after(uuid), public.contract_apply_docs_inner(uuid),
  public.contracts_build_inner(uuid), public.doc_apply_inner(uuid), public.review_build_inner(uuid),
  public.review_visible(text,uuid) from public, anon, authenticated;
-- review_area is used by the read policy of review_items, so a signed-in reader must be able to run it (it only names an area)
revoke execute on function public.review_area(text) from public, anon;
grant execute on function public.review_area(text) to authenticated;
grant execute on function public.ai_cost_micro(text,int,int), public.doc_clean(jsonb), public.claim_norm(text,text,text),
  public.contract_value(public.contracts,text), public.review_after(uuid), public.contract_apply_docs_inner(uuid),
  public.contracts_build_inner(uuid), public.doc_apply_inner(uuid), public.review_build_inner(uuid), public.review_area(text),
  public.review_visible(text,uuid) to service_role;
-- the screens
revoke execute on function public.doc_queue(), public.doc_run_request(text,int), public.doc_run_stop(uuid), public.doc_run_state(), public.review_build(), public.review_list(), public.review_counts(),
  public.review_decide(uuid,text,text,text) from public, anon;
grant execute on function public.doc_queue(), public.doc_run_request(text,int), public.doc_run_stop(uuid), public.doc_run_state(), public.review_build(), public.review_list(), public.review_counts(),
  public.review_decide(uuid,text,text,text) to authenticated, service_role;

-- ───────────────────────── Row level security ─────────────────────────
alter table public.ai_prices enable row level security;
alter table public.ai_usage enable row level security;
alter table public.doc_reads enable row level security;
alter table public.review_items enable row level security;
alter table public.system_config enable row level security;
alter table public.doc_runs enable row level security;

drop policy if exists ai_prices_read on public.ai_prices;
create policy ai_prices_read on public.ai_prices for select to authenticated using ((select public.is_admin()));
drop policy if exists ai_usage_read on public.ai_usage;
create policy ai_usage_read on public.ai_usage for select to authenticated
  using (project_id = (select public.my_project()) and (select public.is_admin()));
drop policy if exists doc_runs_read on public.doc_runs;
create policy doc_runs_read on public.doc_runs for select to authenticated
  using (project_id = (select public.my_project()) and (select public.can('documents')));
drop policy if exists doc_reads_read on public.doc_reads;
create policy doc_reads_read on public.doc_reads for select to authenticated
  using (project_id = (select public.my_project()) and (select public.can('documents')));
-- a finding is read by those who may see the review list and the area it belongs to
drop policy if exists review_items_read on public.review_items;
create policy review_items_read on public.review_items for select to authenticated
  using (project_id = (select public.my_project()) and (select public.can('review'))
         and case public.review_area(kind) when 'contracts' then (select public.can('contracts'))
                                           when 'payments' then (select public.can('payments'))
                                           else (select public.can('players')) end);
-- writes only through the functions above
revoke insert, update, delete on public.ai_prices, public.ai_usage, public.doc_reads, public.doc_runs, public.review_items from authenticated;
grant select on public.ai_prices, public.ai_usage, public.doc_runs, public.review_items to authenticated;
revoke all on public.system_config from authenticated;
-- the ticket is never readable through the API: whoever holds it could start a reading
revoke select on public.doc_reads from authenticated;
grant select (id, project_id, file_id, status, model, pages, est_input_tokens, input_tokens, output_tokens, cost_micro, facts, error,
              attempts, file_modified_at, started_at, finished_at, created_at, updated_at, run_id, next_try_at, waits) on public.doc_reads to authenticated;

-- ───────────────────────── Every minute ─────────────────────────
-- pg_net posts the tickets, pg_cron runs the tick. Each is enabled only where the platform has it (the local test
-- database has stand-ins). cron.schedule replaces a job of the same name, so this is safe to run again.
do $$ begin create extension if not exists pg_net with schema extensions; exception when others then null; end $$;
do $$ begin create extension if not exists pg_cron with schema pg_catalog; exception when others then null; end $$;
do $$ begin
  if exists (select 1 from pg_proc where proname = 'schedule' and pronamespace = to_regnamespace('cron')) then
    perform cron.schedule('doc_tick', '* * * * *', 'select public.doc_tick()');
  end if;
end $$;

comment on table public.doc_reads is 'One reading of each contract file by the document reader: what it found (cleaned), its tokens and cost';
comment on table public.review_items is 'The review list: findings for a person to look at, with their status and decision';

select public.lock_api();
