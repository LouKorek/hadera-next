-- Hadera Next · audit fixes (the 18 findings of the independent audit of 14.12.2026)
-- A. Access control: players and every FOR ALL policy split or scoped; lock_api also takes TRUNCATE, REFERENCES and
--    TRIGGER away from the signed-in role; every table that holds a player's rows, and every RPC that lists them, is
--    scoped to the person's teams (team_ids / department_ids of the profile); access_read gets the project; audit() is
--    no longer callable from outside; sheet_rows is for admins; contract drafts need the private area.
-- B. Private data out of sheet_rows (and the next imports never put it there); doc_clean catches spaced and dashed
--    numbers; existing rows cleaned (counts in audit_log, never values).
-- C. The assistant's checker: a carriage return ends a comment, control and invisible characters are refused, and the
--    plan (EXPLAIN VERBOSE) is read for calls of system functions.
-- D. Engines: the incremental sync keeps the mass-removal guard; failed readings are counted and capped; a reading
--    never stays "reading"; a workbook that cannot be parsed is not downloaded again until it changes; contract_months
--    never spills past the season; "today" is the club's date (club_today()).
-- E. payments_summary: the money totals of the screens come from the database.
-- The function bodies below are the definitions in force, re-created with the smallest change (generated from the
-- database by gen_audit; every replacement asserted). Safe to run again.



-- ───────────────────────── 0. Helpers: the club's date, and the team scope ─────────────────────────
-- The club's time zone: system_config 'timezone' when set, else the project's, else Asia/Jerusalem.
create or replace function public.club_zone(p_project uuid default null) returns text
language sql stable security definer set search_path = public, extensions as $$
  select coalesce((select nullif(btrim(value), '') from public.system_config where key = 'timezone'),
                  (select nullif(btrim(timezone), '') from public.projects where id = coalesce(p_project, public.my_project())),
                  'Asia/Jerusalem')
$$;
-- The club's date of an instant (23:30 UTC on the 13th is the 14th in Israel), and today.
create or replace function public.club_date(p_at timestamptz, p_project uuid default null) returns date
language sql stable security definer set search_path = public, extensions as $$
  select (p_at at time zone public.club_zone(p_project))::date
$$;
create or replace function public.club_today(p_project uuid default null) returns date
language sql stable security definer set search_path = public, extensions as $$
  select public.club_date(now(), p_project)
$$;

-- The team scope of a row reached through a contract or a file (the player's teams, any season, like player_in_scope).
-- A row with no player is in nobody's team scope: only someone with all teams sees it.
create or replace function public.contract_in_scope(p_contract uuid) returns boolean
language sql stable security definer set search_path = public, extensions as $$
  select exists (select 1 from public.contracts c where c.id = p_contract and public.player_in_scope(c.player_id))
$$;
create or replace function public.file_in_scope(p_file uuid) returns boolean
language sql stable security definer set search_path = public, extensions as $$
  select exists (select 1 from public.files f where f.id = p_file and f.player_id is not null and public.player_in_scope(f.player_id))
$$;
-- One question for the RPCs: may the signed-in person see this player's rows (all teams, or one of his teams)?
create or replace function public.sees_player(p_player uuid) returns boolean
language sql stable security definer set search_path = public, extensions as $$
  select public.all_teams_mine() or (p_player is not null and public.player_in_scope(p_player))
$$;


-- ───────────────────────── B6. sheet_rows keep no private detail ─────────────────────────
-- The keys of a sheet row that are never kept (the identity number goes to player_private through the roster part).
create or replace function public.sheet_row_data(p jsonb) returns jsonb
language sql immutable set search_path = public, extensions as $$
  select case when jsonb_typeof(p) = 'object' then p - array['id_number', 'bank', 'branch', 'account', 'account_holder', 'other'] else p end
$$;
-- A row key that is an identity number (digits, maybe "#2" for a repeated row) is kept as a hash of the project and
-- the number: the same file read again finds the same row, and the number itself is not kept. Name keys stay.
create or replace function public.sheet_row_key(p_project uuid, p_key text) returns text
language sql immutable set search_path = public, extensions as $$
  select case when p_key ~ '^[0-9]+(#[0-9]+)?$'
              then 'h:' || encode(extensions.digest(p_project::text || ':' || split_part(p_key, '#', 1), 'sha256'), 'hex')
                   || coalesce('#' || nullif(split_part(p_key, '#', 2), ''), '')
              else p_key end
$$;
revoke execute on function public.sheet_row_data(jsonb), public.sheet_row_key(uuid, text) from public, anon, authenticated;

-- ───────────────────────── B7. doc_clean: numbers written with spaces or dashes ─────────────────────────
-- Free text from a document or the assistant: a run of digits joined by single spaces or dashes ("054 712 3456",
-- "123-456-789", "12 345 678 9") with 7 digits or more is blanked. Dates, year ranges, sums with a currency sign and
-- ids (uuid) are kept as they are; sums with thousands separators ("1,500,000"), years, percentages, minutes and
-- section numbers are short runs and stay.
create or replace function public.doc_clean_text(p text) returns text
language plpgsql immutable set search_path = public, extensions as $$
declare
  s text := p; keep text[] := '{}'; m text; pat text; v_out text := ''; v_pos int; i int;
  pats text[] := array[
    '[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}',                     -- an id
    '(?<![0-9])\d{4}[-/.]\d{1,2}[-/.]\d{1,2}(?![0-9])',                                                                -- 2026-09-01
    '(?<![0-9])\d{1,2}[./-]\d{1,2}[./-](?:\d{4}|\d{2})(?![0-9])',                                                      -- 1.9.2026, 01-09-26
    '(?<![0-9])(?:19|20)\d{2} ?[-–/] ?(?:(?:19|20)\d{2}|\d{2})(?![0-9])',                                              -- 2026-2027, 2026/27
    '(?:₪|\$|€) ?\d[\d,]*(?:\.\d+)?(?: \d{3})*',                                                        -- ₪ 1 500 000
    '\d[\d,]*(?:\.\d+)?(?: \d{3})* ?(?:₪|ש"ח|ש״ח|שח|NIS|ILS|שקלים|שקל|\$|€)'];                         -- 1 500 000 ש"ח
begin
  if s is null or s !~ '\d' then return s; end if;
  foreach pat in array pats loop
    loop
      m := (regexp_match(s, '(' || pat || ')'))[1];
      exit when m is null;
      keep := keep || m;
      s := regexp_replace(s, pat, chr(57343 + cardinality(keep)));
    end loop;
  end loop;
  loop
    m := (regexp_match(s, '(\+?\d(?:[ \-–]?\d)*)'))[1];
    exit when m is null;
    v_pos := strpos(s, m);
    v_out := v_out || left(s, v_pos - 1) || case when length(regexp_replace(m, '\D', '', 'g')) >= 7 then '•••' else m end;
    s := substr(s, v_pos + length(m));
  end loop;
  v_out := v_out || s;
  for i in 1..coalesce(cardinality(keep), 0) loop v_out := replace(v_out, chr(57343 + i), keep[i]); end loop;
  return v_out;
end $$;
revoke execute on function public.doc_clean_text(text) from public, anon, authenticated;


-- ───────────────────────── D. Engines: new columns ─────────────────────────
alter table public.sync_runs add column if not exists mass_removal_allowed boolean not null default false;
alter table public.sync_runs add column if not exists sheets_unread int not null default 0;
alter table public.files add column if not exists parse_failed_at timestamptz;
alter table public.files add column if not exists parse_failed_reason text;
alter table public.doc_reads add column if not exists costly_fails int not null default 0;
alter table public.doc_reads add column if not exists costly_version timestamptz;
comment on column public.sync_runs.mass_removal_allowed is 'The owner''s one-time permission to remove many files was used by this run (it covers all its pages)';
comment on column public.sync_runs.sheets_unread is 'Workbooks this run could not read (too large, or not a workbook it can parse): a warning, shown once';
comment on column public.files.parse_failed_at is 'This version of the workbook could not be read: it is not downloaded again until it changes';
comment on column public.doc_reads.costly_fails is 'Readings of this file version that failed after the model was (or may have been) paid: no tool call, timeout, too long';
comment on column public.doc_reads.costly_version is 'The file version (files.modified_at) costly_fails counts for';


-- The function could not read a workbook it downloaded (too large, damaged, not a workbook): this version is not
-- downloaded again until it changes (sync_pending, sync_file_register_inner), and the run shows it once as a warning.
create or replace function public.sync_sheet_unread(p_run uuid, p_file uuid, p_reason text) returns void
language plpgsql security definer set search_path = public, extensions as $$
declare r public.sync_runs := public.sync_run_live(p_run);
begin
  update public.files set parse_failed_at = now(), parse_failed_reason = left(coalesce(nullif(trim(p_reason), ''), 'unreadable'), 60)
   where id = p_file and project_id = r.project_id and kind = 'sheet' and parse_failed_at is null;
  if found then update public.sync_runs set sheets_unread = sheets_unread + 1 where id = r.id; end if;
end $$;
revoke execute on function public.sync_sheet_unread(uuid, uuid, text) from public, anon, authenticated;
grant execute on function public.sync_sheet_unread(uuid, uuid, text) to service_role;


-- A failure that may have been paid for (the model answered without the tool call, the call timed out, the document
-- was too long, or the reading hung): counted per file version; after 3 such failures (2 re-queues) the file waits for
-- an explicit retry (doc_read_retry) instead of being read again by a general request, the sync's queue or the reclaim.
create or replace function public.doc_fail_costly(p_error text) returns boolean
language sql immutable set search_path = public, extensions as $$
  select coalesce(p_error ~* '^(err\.no_tool_call|err\.api_timeout|err\.timeout)' or p_error ~* 'too.long', false)
$$;
create or replace function public.doc_read_held(d public.doc_reads, p_modified timestamptz) returns boolean
language sql immutable set search_path = public, extensions as $$
  select coalesce(d.status = 'failed' and d.costly_fails >= 3 and d.costly_version is not distinct from p_modified, false)
$$;
revoke execute on function public.doc_fail_costly(text), public.doc_read_held(public.doc_reads, timestamptz) from public, anon, authenticated;

drop function if exists public.doc_read_fail(uuid, text, integer);

CREATE OR REPLACE FUNCTION public.doc_read_fail(p_file uuid, p_error text, p_retry_after integer DEFAULT NULL::integer, p_model text DEFAULT NULL::text, p_in integer DEFAULT NULL::integer, p_out integer DEFAULT NULL::integer)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
declare f public.files; d public.doc_reads; v_mode text; v_err text := left(coalesce(nullif(trim(p_error), ''), 'unknown'), 300); v_cost bigint; v_user uuid;
begin
  select * into f from public.files where id = p_file;
  if f.id is null then raise exception 'err.not_found'; end if;
  perform pg_advisory_xact_lock(hashtext('doc_tick:' || f.project_id::text));
  insert into public.doc_reads (project_id, file_id, status, file_modified_at) values (f.project_id, f.id, 'queued', f.modified_at)
  on conflict (file_id) do nothing;
  select * into d from public.doc_reads where file_id = p_file for update;
  select mode into v_mode from public.doc_runs where id = d.run_id and status = 'active';
  -- what the model was paid for is counted, like a finished reading
  if coalesce(p_in, 0) > 0 or coalesce(p_out, 0) > 0 then
    v_cost := public.ai_cost_micro(coalesce(nullif(p_model, ''), (select model from public.doc_runs where id = d.run_id), public.doc_config('doc_model'), 'claude-opus-5-5'), coalesce(p_in, 0), coalesce(p_out, 0));
    select r.requested_by into v_user from public.doc_runs r where r.id = d.run_id;
    insert into public.ai_usage (project_id, kind, ref, model, input_tokens, output_tokens, cost_micro, user_id)
    values (f.project_id, 'doc', f.id, coalesce(nullif(p_model, ''), (select model from public.doc_runs where id = d.run_id), public.doc_config('doc_model'), 'claude-opus-5-5'),
            coalesce(p_in, 0), coalesce(p_out, 0), v_cost, v_user);
  end if;
  -- a failure that may have cost money counts against this file version
  if p_retry_after is null and public.doc_fail_costly(v_err) then
    update public.doc_reads set costly_fails = case when costly_version is not distinct from f.modified_at then costly_fails + 1 else 1 end,
           costly_version = f.modified_at where id = d.id returning * into d;
  end if;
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
end $function$;


-- The months a contract pays in a season (12 months from the season's start). They start the month after the season
-- starts (or the contract's own first month, if later); when they do not fit before the season's last month and the
-- contract does not start later, they start in the season's first month; a month after the season's last is never
-- returned (a contract that starts mid-season with more months than remain stops at the season's end).
create or replace function public.contract_months(p_season_start date, p_starts_on date, p_monthly bigint, p_months numeric)
returns table (month date, due_agorot bigint, due_on date)
language sql immutable set search_path = public, extensions as $$
  select g.m::date, case when i = ceil(p_months)::int and p_months <> floor(p_months) then round(p_monthly * (p_months - floor(p_months)))::bigint else p_monthly end,
         (g.m + interval '1 month' + interval '8 days')::date
    from (select date_trunc('month', p_season_start) as s0, date_trunc('month', p_season_start) + interval '11 months' as last,
                 greatest(date_trunc('month', p_season_start) + interval '1 month', date_trunc('month', coalesce(p_starts_on, p_season_start))) as first0) f0,
         lateral (select case when f0.first0 = f0.s0 + interval '1 month'
                                   and f0.first0 + make_interval(months => greatest(ceil(coalesce(p_months, 0))::int, 1) - 1) > f0.last
                              then f0.s0 else f0.first0 end as first) f,
         generate_series(1, greatest(ceil(coalesce(p_months, 0))::int, 0)) i,
         lateral (select f.first + make_interval(months => i - 1) as m) g
   where coalesce(p_monthly, 0) > 0 and g.m <= f0.last
$$;


-- ───────────────────────── E. The money totals come from the database ─────────────────────────
-- One computation of a season's pay cells with what is still open in each (a player's payments settle his own months,
-- oldest first): used by report_liabilities, report_paid_vs_due (through pay_players) and payments_summary.
create or replace function public.pay_cells(p_season uuid, p_team text, p_from date, p_to date, p_players uuid[] default null)
returns table (player_id uuid, full_name text, team_name text, n bigint, monthly_agorot bigint, month date, due bigint, due_on date, paid bigint, open bigint)
language sql stable security definer set search_path = public, extensions as $$
  with c as (select x.* from public.report_pay_cells(p_season, p_team, p_from, p_to) x where p_players is null or x.player_id = any (p_players)),
  pool as (select c.player_id, sum(c.paid) as pool from c group by c.player_id)
  select c.player_id, c.full_name, c.team_name, c.n, c.monthly_agorot, c.month, c.due, c.due_on, c.paid,
         (c.due - least(c.due, greatest(0, p.pool - coalesce(sum(c.due) over (partition by c.player_id order by c.month rows between unbounded preceding and 1 preceding), 0))))::bigint
    from c join pool p using (player_id)
$$;
-- Per player: the season's due, due so far (the club's today), paid, the balance and the months behind.
create or replace function public.pay_players(p_season uuid, p_team text, p_from date, p_to date, p_players uuid[] default null)
returns table (player_id uuid, full_name text, team_name text, n bigint, monthly bigint, season_due bigint, due_td bigint, paid bigint, balance bigint, behind int)
language sql stable security definer set search_path = public, extensions as $$
  with pl as (
    select c.player_id, c.full_name, c.team_name, c.n, max(c.monthly_agorot) monthly, sum(c.due)::bigint season_due,
           coalesce(sum(c.due) filter (where c.due_on <= (select public.club_today())), 0)::bigint due_td, sum(c.paid)::bigint paid
      from public.pay_cells(p_season, p_team, p_from, p_to, p_players) c group by c.player_id, c.full_name, c.team_name, c.n)
  select pl.player_id, pl.full_name, pl.team_name, pl.n, pl.monthly, pl.season_due, pl.due_td, pl.paid, (pl.due_td - pl.paid)::bigint,
         case when pl.due_td - pl.paid > 0 and coalesce(pl.monthly, 0) > 0 then ceil((pl.due_td - pl.paid)::numeric / pl.monthly)::int else 0 end
    from pl where pl.season_due <> 0 or pl.paid <> 0 or pl.due_td <> 0
$$;
revoke execute on function public.pay_cells(uuid, text, date, date, uuid[]), public.pay_players(uuid, text, date, date, uuid[]) from public, anon, authenticated;

-- The payments, liabilities and contracts screens' totals (the same rights and team scope as payments_table):
-- totals, per month, per team, the next due date, and the database's today (for the state of each cell).
-- p_players: only these players (the screen's own filter), null: all the person may see.
create or replace function public.payments_summary(p_season uuid, p_team uuid default null, p_players uuid[] default null) returns jsonb
language plpgsql stable security definer set search_path = public, extensions as $$
declare v_today date := public.club_today(); v_team text := public.report_team(p_team); v jsonb;
begin
  if not public.can('payments') then raise exception 'err.not_allowed'; end if;
  if not exists (select 1 from public.seasons where id = p_season and project_id = public.my_project()) then raise exception 'err.not_found'; end if;
  with c as (select * from public.pay_cells(p_season, v_team, null, null, p_players)),
  b as (select * from public.pay_players(p_season, v_team, null, null, p_players)),
  mo as (select month, sum(due) due, sum(paid) paid, sum(open) open, coalesce(min(due_on), (month + interval '1 month' + interval '8 days')::date) due_on from c group by month),
  tmm as (select team_name, month, sum(due) due, sum(paid) paid, sum(open) open from c group by team_name, month),
  tm as (select team_name, public.report_team_sort(team_name) s, jsonb_object_agg(month, jsonb_build_object('due', due, 'paid', paid, 'open', open)) cells,
                sum(due) due, sum(paid) paid, sum(open) open from tmm group by team_name),
  nx as (select min(due_on) d from c where due > 0 and due_on >= v_today)
  select jsonb_build_object(
    'today', v_today, 'season_id', p_season, 'team_id', p_team, 'team', v_team,
    'totals', jsonb_build_object(
      'players', (select count(*) from b),
      'season_due_agorot', coalesce((select sum(season_due) from b), 0), 'due_to_date_agorot', coalesce((select sum(due_td) from b), 0),
      'paid_agorot', coalesce((select sum(paid) from b), 0), 'balance_agorot', coalesce((select sum(balance) from b), 0),
      'open_agorot', coalesce((select sum(balance) filter (where balance > 0) from b), 0), 'owing', (select count(*) filter (where balance > 0) from b),
      'remaining_agorot', coalesce((select sum(greatest(0, season_due - paid)) from b), 0),
      'monthly_agorot', coalesce((select sum(x.monthly_agorot) from public.payments_table(p_season) x
                                  where (v_team is null or x.team_name = v_team) and (p_players is null or x.player_id = any (p_players))), 0),
      'due', coalesce((select sum(due) from c), 0), 'paid', coalesce((select sum(paid) from c), 0), 'open', coalesce((select sum(open) from c), 0),
      'open_past', coalesce((select sum(open) from mo where due_on < v_today), 0)),
    'months', coalesce((select jsonb_agg(jsonb_build_object('month', month, 'due', due, 'paid', paid, 'open', open, 'due_on', due_on, 'past', due_on < v_today) order by month) from mo), '[]'::jsonb),
    'teams', coalesce((select jsonb_agg(jsonb_build_object('team', team_name, 'cells', cells, 'due', due, 'paid', paid, 'open', open) order by s, team_name) from tm), '[]'::jsonb),
    'next', (select case when nx.d is null then null else jsonb_build_object('on', nx.d, 'total', (select sum(due) from c where due > 0 and due_on = nx.d)) end from nx))
    into v;
  return v;
end $$;
revoke execute on function public.payments_summary(uuid, uuid, uuid[]) from public, anon;
grant execute on function public.payments_summary(uuid, uuid, uuid[]) to authenticated;

-- The contracts screen's totals: the same sums as report_contracts (which now takes them from here).
create or replace function public.contracts_summary(p_season uuid, p_team uuid default null) returns jsonb
language sql stable security definer set search_path = public, extensions as $$
  with r as (select c.* from public.contracts_list(p_season) c where p_team is null or c.team_id = p_team)
  select jsonb_build_object('totals', (select jsonb_build_object('contracts', count(*), 'monthly_agorot', coalesce(sum(r.monthly_agorot), 0),
              'season_total_agorot', coalesce(sum(r.season_total_agorot), 0), 'signed', count(*) filter (where r.signed),
              'with_file', count(*) filter (where r.documents > 0)) from r), 'today', public.club_today())
$$;
revoke execute on function public.contracts_summary(uuid, uuid) from public, anon;
grant execute on function public.contracts_summary(uuid, uuid) to authenticated;


-- ───────────────────────── A1. lock_api: no TRUNCATE, REFERENCES or TRIGGER for anyone signed in ─────────────────────────

CREATE OR REPLACE FUNCTION public.lock_api()
 RETURNS void
 LANGUAGE plpgsql
 SET search_path TO 'public', 'extensions'
AS $function$
declare f record;
begin
  for f in
    select p.oid::regprocedure::text as sig, p.proname,
           p.prorettype = 'trigger'::regtype as is_trigger,
           has_function_privilege('authenticated', p.oid, 'execute') as signed_in,
           has_function_privilege('service_role', p.oid, 'execute') as service,
           not exists (select 1 from unnest(coalesce(p.proconfig, '{}')) c where c like 'search_path=%') as loose_path
      from pg_proc p
     where p.pronamespace = 'public'::regnamespace and p.prokind = 'f'
       and not exists (select 1 from pg_depend d where d.objid = p.oid and d.deptype = 'e')   -- not part of an extension
  loop
    if f.is_trigger then
      -- a trigger function is fired by its trigger; nobody calls it
      execute format('revoke execute on function %s from public, anon, authenticated', f.sig);
    else
      -- what a signed-in user or the service could call before, they can call after; the rest of the world cannot
      execute format('revoke execute on function %s from public, anon', f.sig);
      if f.signed_in then execute format('grant execute on function %s to authenticated', f.sig); end if;
      if f.service then execute format('grant execute on function %s to service_role', f.sig); end if;
      if f.proname in ('invite_info', 'accept_invite') then execute format('grant execute on function %s to anon', f.sig); end if;
    end if;
    -- a function always looks names up in the same schemas, whoever calls it
    if f.loose_path then execute format('alter function %s set search_path = public, extensions', f.sig); end if;
  end loop;
  -- tables and counters: a signed-out caller has no business with any of them
  revoke all on all tables in schema public from anon;
  revoke all on all sequences in schema public from anon;
  -- TRUNCATE passes row level security by; REFERENCES and TRIGGER are never the app's: nobody signed in holds them
  revoke truncate, references, trigger on all tables in schema public from authenticated;
  -- and the tables created later start the same way (for the role that runs the migrations)
  alter default privileges in schema public revoke all on tables from anon;
  alter default privileges in schema public revoke all on sequences from anon;
  alter default privileges in schema public revoke truncate, references, trigger on tables from authenticated;
end $function$;


-- ───────────────────────── Functions re-created (A2 scope, B7, C checker, D engines, D15 club_today, E) ─────────────────────────

CREATE OR REPLACE FUNCTION public.contracts_list(p_season uuid)
 RETURNS TABLE(id uuid, player_id uuid, full_name text, team_id uuid, team_name text, origin text, signed boolean, sheet_has_contract boolean, needs_new boolean, starts_on date, ends_on date, ends_approx boolean, ends_text text, monthly_agorot bigint, pay_months numeric, season_total_agorot bigint, documents integer, disagreements integer, state text)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
  select x.id, x.player_id, x.full_name, x.team_id, x.team_name, x.origin, x.signed, x.sheet_has_contract, x.needs_new, x.starts_on, x.ends_on, x.ends_approx,
         x.ends_text, x.monthly_agorot, x.pay_months, x.season_total_agorot, x.documents, x.disagreements, x.state
    from public.contracts_list_inner(public.my_project(), p_season) with ordinality x
   where public.can('contracts') and public.sees_player(x.player_id)
   order by x.ordinality
$function$;

CREATE OR REPLACE FUNCTION public.clauses_list(p_contract uuid DEFAULT NULL::uuid)
 RETURNS TABLE(id uuid, contract_id uuid, season_label text, player_id uuid, player_name text, team_name text, file_id uuid, file_name text, kind text, amount_agorot bigint, pct numeric, deadline date, starts_on date, ends_on date, counter_club text, direction text, by text, text text, data jsonb, binding boolean, source text, status text, note text, status_at timestamp with time zone, updated_at timestamp with time zone, days_left integer)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
  select k.id, k.contract_id, s.label, k.player_id, p.full_name,
         (select t.name from public.team_players tp join public.teams t on t.id = tp.team_id join public.seasons ss on ss.id = tp.season_id
           where tp.player_id = k.player_id and ss.is_current order by t.sort limit 1),
         k.file_id, f.name, k.kind, k.amount_agorot, k.pct, k.deadline, k.starts_on, k.ends_on, k.counter_club, k.direction,
         k."by", k."text", k.data, k.binding, k.source, k.status, k.note, k.status_at, k.updated_at,
         (coalesce(k.deadline, k.ends_on) - (select public.club_today()))::int
    from public.contract_clauses k
    join public.players p on p.id = k.player_id
    join public.contracts c on c.id = k.contract_id
    join public.seasons s on s.id = c.season_id
    left join public.files f on f.id = k.file_id
   where k.project_id = public.my_project() and public.can('contracts') and public.sees_player(k.player_id) and (p_contract is null or k.contract_id = p_contract)
   order by p.full_name, array_position(array['option','loan','release','sell_on','minutes','grant','bonus','benefit','agent'], k.kind), f.name nulls last, k.id
$function$;

CREATE OR REPLACE FUNCTION public.deadlines_list()
 RETURNS TABLE(kind text, on_date date, days_left integer, severity text, player_id uuid, player_name text, team_name text, contract_id uuid, file_id uuid, file_name text, clause_id uuid, data jsonb)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
  with v as (select public.my_project() proj, public.club_today() today, (select s.id from public.seasons s where s.project_id = public.my_project() and s.is_current) season),
  d as (
    select 'contract_end'::text kind, c.ends_on on_date, c.player_id, c.id contract_id, null::uuid file_id, null::uuid clause_id,
           jsonb_build_object('ends_approx', c.ends_approx) data
      from public.contracts c join public.players p on p.id = c.player_id cross join v
     where c.project_id = v.proj and c.season_id = v.season and c.ends_on is not null and p.is_active
       and not exists (select 1 from public.team_players tp where tp.player_id = c.player_id and tp.season_id = v.season and tp.status = 'released')
    union all
    select 'option', k.deadline, k.player_id, k.contract_id, k.file_id, k.id,
           jsonb_build_object('by', k."by", 'text', k."text", 'binding', k.binding)
      from public.contract_clauses k cross join v
     where k.project_id = v.proj and k.kind = 'option' and k.deadline is not null and k.status = 'open'
    union all
    select 'loan_end', k.ends_on, k.player_id, k.contract_id, k.file_id, k.id,
           jsonb_build_object('direction', k.direction, 'counter_club', k.counter_club, 'from_club', k.data->>'from_club', 'to_club', k.data->>'to_club',
                              'starts_on', k.starts_on, 'binding', k.binding)
      from public.contract_clauses k cross join v
     where k.project_id = v.proj and k.kind = 'loan' and k.ends_on is not null and k.status = 'open')
  select d.kind, d.on_date, (d.on_date - (select v.today from v))::int,
         case when d.on_date < (select v.today from v) then 'overdue' when d.on_date - (select v.today from v) <= 30 then 'high'
              when d.on_date - (select v.today from v) <= 90 then 'medium' else 'low' end,
         d.player_id, p.full_name,
         (select t.name from public.team_players tp join public.teams t on t.id = tp.team_id join public.seasons s on s.id = tp.season_id
           where tp.player_id = d.player_id and s.is_current order by t.sort limit 1),
         d.contract_id, d.file_id, f.name, d.clause_id, d.data
    from d join public.players p on p.id = d.player_id left join public.files f on f.id = d.file_id
   where public.can('contracts') and public.sees_player(d.player_id) and d.on_date >= (select v.today from v) - 60
   order by (d.on_date < (select v.today from v)) desc, d.on_date, p.full_name, d.kind
$function$;

CREATE OR REPLACE FUNCTION public.doc_queue()
 RETURNS TABLE(file_id uuid, file_name text, path text, player_id uuid, player_name text, team_name text, size bigint, status text, model text, pages integer, est_input_tokens integer, input_tokens integer, output_tokens integer, cost_micro bigint, finished_at timestamp with time zone, error text, facts jsonb, run_id uuid, attempts integer, next_try_at timestamp with time zone, binding boolean)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
  select f.id, f.name, f.path, f.player_id, p.full_name,
         (select t.name from public.team_players tp join public.teams t on t.id = tp.team_id join public.seasons s on s.id = tp.season_id
           where tp.player_id = f.player_id and s.is_current order by t.sort limit 1),
         f.size,
         case when public.doc_read_held(d, f.modified_at) then 'held'
              when d.id is null or d.status = 'queued' then 'queued'
              when d.status in ('done', 'failed') and f.modified_at > coalesce(d.file_modified_at, '-infinity'::timestamptz) then 'queued'
              else d.status end,
         d.model, d.pages, d.est_input_tokens, d.input_tokens, d.output_tokens, d.cost_micro, d.finished_at, d.error, d.facts,
         d.run_id, d.attempts, d.next_try_at, public.doc_binding(f.id)
    from public.files f
    left join public.players p on p.id = f.player_id
    left join public.doc_reads d on d.file_id = f.id
   where f.project_id = public.my_project() and f.kind = 'contract' and f.removed_at is null and public.can('documents') and public.sees_player(f.player_id)
   order by p.full_name nulls last, f.name
$function$;

CREATE OR REPLACE FUNCTION public.review_visible(p_kind text, p_player uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
  select public.can('review') and public.can(public.review_area(p_kind))
     and public.sees_player(p_player)
$function$;

CREATE OR REPLACE FUNCTION public.report_missing(p_season uuid DEFAULT NULL::uuid, p_team uuid DEFAULT NULL::uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
declare v_proj uuid := public.my_project(); v_season uuid; v_head jsonb; v jsonb; v_team text; v_docs boolean := public.can('documents');
begin
  perform public.report_check('missing');
  v_season := public.report_season(p_season);
  v_team := public.report_team(p_team);
  v_head := public.report_head('missing', v_season, p_team, jsonb_build_object('season', v_season, 'team', p_team));
  with sq as (
    select distinct on (s.player_id) s.player_id, s.full_name, s.team_name, s.status, s.ordinality
      from public.squad_list(v_season, p_team) with ordinality s
     where s.status <> 'released'
     order by s.player_id, s.ordinality),
  cl as (select c.* from public.contracts_list(v_season) with ordinality c),
  decided as (select fingerprint from public.review_items where project_id = v_proj and status in ('done', 'dismissed')),
  nc as (select sq.* from sq where not exists (select 1 from cl where cl.player_id = sq.player_id)),
  snf as (
    select cl.* from cl
     where (cl.signed is true or cl.sheet_has_contract is true) and cl.documents = 0
       and (p_team is null or cl.team_id = p_team)
       and not exists (select 1 from decided where fingerprint = 'signed_no_file:' || cl.id)),
  mu as (
    select p.full_name, f.name file_name, r.facts->>'doc_kind' doc_kind, f.name sort_name,
           (select t.name from public.team_players tp join public.teams t on t.id = tp.team_id
             where tp.player_id = p.id and tp.season_id = v_season order by t.sort limit 1) team_name
      from public.doc_reads r join public.files f on f.id = r.file_id join public.players p on p.id = f.player_id
     where r.project_id = v_proj and r.status = 'done' and f.removed_at is null and public.sees_player(p.id)
       and (r.facts->>'is_minor') = 'true' and (r.facts->'signatures'->>'parents') = 'false'
       and not exists (select 1 from decided where fingerprint = 'doc_minor_unsigned:' || r.file_id)),
  muf as (select * from mu where v_team is null or team_name = v_team)
  select jsonb_build_object(
    'no_contract', coalesce((select jsonb_agg(jsonb_build_object('player', full_name, 'team', team_name, 'status', status) order by ordinality) from nc), '[]'::jsonb),
    'signed_no_file', coalesce((select jsonb_agg(jsonb_build_object('player', full_name, 'team', team_name, 'signed', signed, 'sheet_has_contract', sheet_has_contract)
                                 order by ordinality) from snf), '[]'::jsonb),
    'minor_unsigned', coalesce((select jsonb_agg(jsonb_build_object('player', full_name, 'team', team_name, 'doc_kind', doc_kind, 'file_name', case when v_docs then file_name end)
                                 order by public.report_team_sort(team_name), full_name, sort_name) from muf), '[]'::jsonb),
    'totals', jsonb_build_object('no_contract', (select count(*) from nc), 'signed_no_file', (select count(*) from snf), 'minor_unsigned', (select count(*) from muf)))
    into v;
  return jsonb_build_object('head', v_head) || v;
end $function$;

CREATE OR REPLACE FUNCTION public.payment_add(p_player uuid, p_month date, p_amount_agorot bigint, p_paid_on date DEFAULT NULL::date, p_note text DEFAULT NULL::text)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
declare v_proj uuid := public.my_project(); v_season uuid; v_id uuid; v_m date := date_trunc('month', p_month)::date;
begin
  if not public.can('payments', 2) then raise exception 'err.not_allowed'; end if;
  if p_amount_agorot is null or p_amount_agorot < 0 then raise exception 'err.amount_invalid'; end if;
  if not exists (select 1 from public.players where id = p_player and project_id = v_proj) or not public.sees_player(p_player) then raise exception 'err.not_found'; end if;
  select id into v_season from public.seasons where project_id = v_proj and v_m between date_trunc('month', starts_on)::date and ends_on order by starts_on desc limit 1;
  if v_season is null then raise exception 'err.month_outside_season'; end if;
  insert into public.payments (project_id, player_id, season_id, month, amount_agorot, paid_on, source, note)
  values (v_proj, p_player, v_season, v_m, p_amount_agorot, p_paid_on, 'manual', nullif(trim(coalesce(p_note, '')), '')) returning id into v_id;
  perform public.review_after(v_proj);
  return v_id;
end $function$;

CREATE OR REPLACE FUNCTION public.payment_delete(p_id uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
begin
  if not public.can('payments', 2) then raise exception 'err.not_allowed'; end if;
  delete from public.payments where id = p_id and project_id = public.my_project() and source = 'manual' and public.sees_player(player_id);
  if not found then raise exception 'err.not_found'; end if;
  perform public.review_after(public.my_project());
end $function$;

CREATE OR REPLACE FUNCTION public.contract_update(p_id uuid, p jsonb)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
begin
  if not public.can('contracts', 2) then raise exception 'err.not_allowed'; end if;
  if not exists (select 1 from public.contracts where id = p_id and project_id = public.my_project() and public.sees_player(player_id)) then raise exception 'err.not_found'; end if;
  perform public.contract_update_inner(p_id, p);
end $function$;

CREATE OR REPLACE FUNCTION public.clause_set_status(p_id uuid, p_status text, p_note text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
declare v_proj uuid := public.my_project(); k public.contract_clauses;
begin
  if not public.can('contracts', 2) then raise exception 'err.not_allowed'; end if;
  if p_status is null or p_status not in ('open', 'used', 'expired', 'dismissed') then raise exception 'err.status_unknown'; end if;
  update public.contract_clauses set status = p_status, note = coalesce(nullif(trim(coalesce(p_note, '')), ''), note),
         status_by = auth.uid(), status_at = now(), updated_at = now()
   where id = p_id and project_id = v_proj and public.sees_player(player_id) returning * into k;
  if k.id is null then raise exception 'err.not_found'; end if;
  perform public.audit('clause.status', 'contract_clause', p_id::text, jsonb_build_object('kind', k.kind, 'status', p_status, 'note', p_note));
  perform public.review_after(v_proj);
  return jsonb_build_object('id', k.id, 'status', k.status);
end $function$;

CREATE OR REPLACE FUNCTION public.review_decide_one(p_id uuid, p_action text, p_value text, p_note text)
 RETURNS text
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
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
  if not public.sees_player(it.player_id) then raise exception 'err.not_found'; end if;   -- outside the person's teams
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
    elsif it.kind in ('workbook_edit', 'workbook_pay_edit') then
      if not public.can(v_area, 2) then raise exception 'err.not_allowed'; end if;
      if not exists (select 1 from public.workbook_edits e where e.id = (it.data->>'edit_id')::uuid and e.project_id = v_proj) then raise exception 'err.not_found'; end if;
      perform public.workbook_edit_apply((it.data->>'edit_id')::uuid, 'accept');
    else
      raise exception 'err.no_accept';
    end if;
  elsif it.kind in ('workbook_edit', 'workbook_pay_edit') then
    perform public.workbook_edit_mark((it.data->>'edit_id')::uuid, p_action);
  end if;
  v_status := case p_action when 'dismiss' then 'dismissed' when 'reopen' then 'open' else 'done' end;
  update public.review_items set status = v_status,
         decision = case when p_action = 'accept' and p_value is not null then 'accept:' || p_value else p_action end,
         note = coalesce(nullif(trim(coalesce(p_note, '')), ''), note), decided_by = auth.uid(), decided_at = now()
   where id = p_id;
  perform public.audit('review.' || p_action, 'review_item', p_id::text,
    jsonb_build_object('kind', it.kind, 'fingerprint', it.fingerprint, 'value', p_value, 'note', p_note));
  return v_status;
end $function$;

CREATE OR REPLACE FUNCTION public.contract_draft_save(p_id uuid, p_kind text, p_player uuid, p_season uuid, p_title text, p_data jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare v_proj uuid := public.my_project(); v_id uuid := p_id; v_seq int; v_title text := public.safe_file_name(p_title);
begin
  if not public.can('contracts', 2) or not public.can('private') then raise exception 'err.not_allowed'; end if;
  if v_title = '' then raise exception 'err.title_required'; end if;
  if p_player is not null and (not exists (select 1 from public.players where id = p_player and project_id = v_proj) or not public.sees_player(p_player)) then raise exception 'err.not_found'; end if;
  if v_id is not null and not exists (select 1 from public.contract_drafts d where d.id = v_id and d.project_id = v_proj
                                        and (public.sees_player(d.player_id) or (d.player_id is null and (public.all_teams_mine() or d.created_by = auth.uid())))) then
    raise exception 'err.draft_locked';
  end if;
  if v_id is null then
    perform pg_advisory_xact_lock(hashtext('contract_drafts:' || v_proj::text));
    select coalesce(max(seq), 0) + 1 into v_seq from public.contract_drafts where project_id = v_proj;
    insert into public.contract_drafts (project_id, seq, kind, player_id, season_id, title, data, created_by)
    values (v_proj, v_seq, p_kind, p_player, p_season, v_title, coalesce(p_data, '{}'), auth.uid()) returning id into v_id;
  else
    update public.contract_drafts set kind = p_kind, player_id = p_player, season_id = p_season, title = v_title, data = coalesce(p_data, '{}'),
           updated_by = auth.uid(), updated_at = now()
     where id = v_id and project_id = v_proj and status = 'draft' returning seq into v_seq;
    if v_seq is null then raise exception 'err.draft_locked'; end if;
  end if;
  return jsonb_build_object('id', v_id, 'seq', v_seq, 'title', v_title);
end $function$;

CREATE OR REPLACE FUNCTION public.contract_draft_delete(p_id uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if not public.can('contracts', 2) or not public.can('private') then raise exception 'err.not_allowed'; end if;
  delete from public.contract_drafts where id = p_id and project_id = public.my_project() and status = 'draft'
     and (public.sees_player(player_id) or (player_id is null and (public.all_teams_mine() or created_by = auth.uid())));
  if not found then raise exception 'err.draft_locked'; end if;
end $function$;

CREATE OR REPLACE FUNCTION public.contract_draft_issue(p_id uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
begin
  if not public.can('contracts', 2) or not public.can('private') then raise exception 'err.not_allowed'; end if;
  update public.contract_drafts set status = 'issued', issued_at = now(), updated_by = auth.uid(), updated_at = now()
   where id = p_id and project_id = public.my_project() and status = 'draft'
     and (public.sees_player(player_id) or (player_id is null and (public.all_teams_mine() or created_by = auth.uid())));
  if not found then raise exception 'err.draft_locked'; end if;
end $function$;

CREATE OR REPLACE FUNCTION public.import_sheet_rows(p_file text, p_rows jsonb, p_project uuid DEFAULT NULL::uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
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
    -- what is private reaches player_private through the roster part only; the row keeps no identity number, no bank
    -- details and no unmapped column, and a key that is an identity number is kept as its hash
    insert into public.sheet_rows (project_id, file_path, sheet, row_key, player_id, kind, data)
    values (v_proj, p_file, r->>'sheet', public.sheet_row_key(v_proj, r->>'key'), v_player, r->>'kind',
            public.sheet_row_data(coalesce(r->'data', '{}'::jsonb)))
    on conflict (project_id, file_path, sheet, row_key) do update
      set player_id = excluded.player_id, kind = excluded.kind, data = excluded.data, read_at = now();
    v_rows := v_rows + 1;
  end loop;
  return jsonb_build_object('rows', v_rows,
    'players', (select count(*) from public.players where project_id = v_proj),
    'squad', (select count(*) from public.team_players where season_id = v_season));
end $function$;

CREATE OR REPLACE FUNCTION public.doc_clean(p jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 IMMUTABLE
 SET search_path TO 'public', 'extensions'
AS $function$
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
      return to_jsonb(public.doc_clean_text(p #>> '{}'));
    else
      return p;
  end case;
end $function$;

CREATE OR REPLACE FUNCTION assistant.lex(p text)
 RETURNS TABLE(k text, v text)
 LANGUAGE plpgsql
 IMMUTABLE
 SET search_path TO 'pg_catalog'
AS $function$
declare
  i int := 1; n int := coalesce(length(p), 0); c text; c2 text; j int; d int; buf text; w text;
begin
  while i <= n loop
    c := substr(p, i, 1);
    if c ~ '[[:space:]]' then i := i + 1; continue; end if;
    c2 := substr(p, i, 2);
    if c2 = '--' then
      -- a comment ends at a line feed OR a carriage return, as in PostgreSQL's own scanner
      j := coalesce(least(nullif(strpos(substr(p, i), chr(10)), 0), nullif(strpos(substr(p, i), chr(13)), 0)), 0);
      if j = 0 then exit; end if;
      i := i + j; continue;
    end if;
    if c2 = '/*' then
      d := 1; i := i + 2;
      while i <= n and d > 0 loop
        c2 := substr(p, i, 2);
        if c2 = '/*' then d := d + 1; i := i + 2;
        elsif c2 = '*/' then d := d - 1; i := i + 2;
        else i := i + 1; end if;
      end loop;
      if d > 0 then raise exception 'err.ai_sql' using detail = 'unterminated comment'; end if;
      continue;
    end if;
    if c = '''' then
      j := i + 1; buf := '';
      loop
        if j > n then raise exception 'err.ai_sql' using detail = 'unterminated string'; end if;
        if substr(p, j, 1) = '''' then
          if substr(p, j + 1, 1) = '''' then buf := buf || ''''; j := j + 2; continue; end if;
          exit;
        end if;
        buf := buf || substr(p, j, 1); j := j + 1;
      end loop;
      k := 'str'; v := buf; return next; i := j + 1; continue;
    end if;
    if c = '"' then
      j := i + 1; buf := '';
      loop
        if j > n then raise exception 'err.ai_sql' using detail = 'unterminated quoted name'; end if;
        if substr(p, j, 1) = '"' then
          if substr(p, j + 1, 1) = '"' then buf := buf || '"'; j := j + 2; continue; end if;
          exit;
        end if;
        buf := buf || substr(p, j, 1); j := j + 1;
      end loop;
      if buf = '' then raise exception 'err.ai_sql' using detail = 'empty quoted name'; end if;
      k := 'qident'; v := buf; return next; i := j + 1; continue;
    end if;
    if c ~ '[A-Za-z_]' or ascii(c) > 127 then
      j := i;
      while j <= n and (substr(p, j, 1) ~ '[A-Za-z0-9_]' or ascii(substr(p, j, 1)) > 127) loop j := j + 1; end loop;
      w := lower(substr(p, i, j - i));
      i := j;
      if substr(p, i, 1) = '''' and w in ('e', 'b', 'x', 'n') then
        -- a prefixed string: E'' takes backslash escapes, the others are plain
        j := i + 1; buf := '';
        loop
          if j > n then raise exception 'err.ai_sql' using detail = 'unterminated string'; end if;
          c := substr(p, j, 1);
          if w = 'e' and c = '\' then buf := buf || substr(p, j, 2); j := j + 2; continue; end if;
          if c = '''' then
            if substr(p, j + 1, 1) = '''' then buf := buf || ''''; j := j + 2; continue; end if;
            exit;
          end if;
          buf := buf || c; j := j + 1;
        end loop;
        k := 'str'; v := buf; return next; i := j + 1; continue;
      end if;
      if w = 'u' and substr(p, i, 1) = '&' then raise exception 'err.ai_sql' using detail = 'unicode escapes are not allowed'; end if;
      k := 'ident'; v := w; return next; continue;
    end if;
    if c ~ '[0-9]' or (c = '.' and substr(p, i + 1, 1) ~ '[0-9]') then
      j := i;
      while j <= n and substr(p, j, 1) ~ '[0-9._]' loop j := j + 1; end loop;
      if substr(p, j, 1) ~ '[eE]' and substr(p, j + 1, 2) ~ '^[+-]?[0-9]' then
        j := j + 2;
        while j <= n and substr(p, j, 1) ~ '[0-9]' loop j := j + 1; end loop;
      end if;
      k := 'num'; v := substr(p, i, j - i); return next; i := j; continue;
    end if;
    if c2 = '::' then k := 'op'; v := '::'; return next; i := i + 2; continue; end if;
    if c in ('(', ')', '[', ']', ',', ';', '.', ':') then k := 'punct'; v := c; return next; i := i + 1; continue; end if;
    if c ~ '[-+*/<>=~!@#%^&|`?]' then
      j := i;
      while j <= n and substr(p, j, 1) ~ '[-+*/<>=~!@#%^&|`?]' and substr(p, j, 2) not in ('--', '/*') loop j := j + 1; end loop;
      if j = i then j := i + 1; end if;
      k := 'op'; v := substr(p, i, j - i); return next; i := j; continue;
    end if;
    if c = '$' then raise exception 'err.ai_sql' using detail = 'dollar quoting and parameters are not allowed'; end if;
    raise exception 'err.ai_sql' using detail = format('character %s is not allowed', c);
  end loop;
  return;
end $function$;

CREATE OR REPLACE FUNCTION assistant."check"(p_query text)
 RETURNS text[]
 LANGUAGE plpgsql
 STABLE
 SET search_path TO 'pg_catalog'
AS $function$
declare
  t record; ks text[] := '{}'; vs text[] := '{}'; n int; d int := 0; i int;
  funcs text[] := assistant.allowed_functions(); words text[] := assistant.syntax_words(); bad text[] := assistant.bad_words();
  forbidden text[] := assistant.forbidden_names();
  schemas text[] := array(select nspname::text from pg_namespace);
begin
  if p_query is null or btrim(p_query) = '' then raise exception 'err.ai_not_select' using detail = 'empty'; end if;
  if length(p_query) > 4000 then raise exception 'err.ai_query_long' using detail = 'at most 4000 characters'; end if;
  -- no control character but tab, line feed and carriage return; no invisible or non-ASCII space
  if p_query ~ '[\x01-\x08\x0b\x0c\x0e-\x1f\x7f-\x9f]' then raise exception 'err.ai_sql' using detail = 'control character'; end if;
  if p_query ~ '[\u00a0\u1680\u2000-\u200f\u2028-\u202f\u205f\u2060\u3000\ufeff]' then
    raise exception 'err.ai_sql' using detail = 'invisible or non-ASCII space';
  end if;
  for t in select * from assistant.lex(p_query) loop ks := ks || t.k; vs := vs || t.v; end loop;
  n := coalesce(array_length(ks, 1), 0);
  -- a statement may end with semicolons; one anywhere else is a second statement
  while n > 0 and ks[n] = 'punct' and vs[n] = ';' loop n := n - 1; end loop;
  if n = 0 then raise exception 'err.ai_not_select' using detail = 'empty'; end if;
  if not ((ks[1] = 'ident' and vs[1] in ('select', 'with')) or (ks[1] = 'punct' and vs[1] = '(')) then
    raise exception 'err.ai_not_select' using detail = vs[1];
  end if;
  for i in 1..n loop
    if ks[i] = 'punct' and vs[i] = ';' then raise exception 'err.ai_one_statement'; end if;
    if ks[i] = 'punct' and vs[i] = '(' then d := d + 1; end if;
    if ks[i] = 'punct' and vs[i] = ')' then d := d - 1; if d < 0 then raise exception 'err.ai_sql' using detail = 'unbalanced parentheses'; end if; end if;
    if ks[i] in ('ident', 'qident') then
      if lower(vs[i]) = any (forbidden) or lower(vs[i]) like 'pg\_%' then raise exception 'err.ai_forbidden' using detail = vs[i]; end if;
      if ks[i] = 'ident' and vs[i] = any (bad) then raise exception 'err.ai_not_select' using detail = vs[i]; end if;
      -- schema.anything: no schema is ever named
      if i < n and ks[i + 1] = 'punct' and vs[i + 1] = '.' and vs[i] = any (schemas) then raise exception 'err.ai_forbidden' using detail = vs[i]; end if;
      if i < n and ks[i + 1] = 'punct' and vs[i + 1] = '(' then
        if ks[i] = 'qident' then raise exception 'err.ai_function' using detail = vs[i]; end if;
        if i > 1 and ks[i - 1] = 'punct' and vs[i - 1] = '.' then raise exception 'err.ai_function' using detail = vs[i]; end if;
        if not (vs[i] = any (funcs) or vs[i] = any (words)) then raise exception 'err.ai_function' using detail = vs[i]; end if;
      end if;
    end if;
    if ks[i] = 'op' and vs[i] like '%@%' and vs[i] not in ('@>', '<@') then raise exception 'err.ai_sql' using detail = vs[i]; end if;
  end loop;
  if d <> 0 then raise exception 'err.ai_sql' using detail = 'unbalanced parentheses'; end if;
  return array(select distinct lower(vs[x]) from generate_series(1, n) x where ks[x] in ('ident', 'qident'));
end $function$;

CREATE OR REPLACE FUNCTION assistant.run(p_query text, p_data jsonb)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'pg_catalog', 'pg_temp'
 SET standard_conforming_strings TO 'on'
AS $function$
declare
  v_names text[]; v_cte text := ''; v_sql text; v_plan jsonb; v_rows json; v_ro text; v_err text; v_detail text;
  v_bad text; v_cost numeric; r record; v_n int; v_cols json; v_keep int; v_out json; v_q text;
begin
  v_names := assistant.check(p_query);
  v_q := regexp_replace(p_query, '[;[:space:]]+$', '');
  for r in
    select c.relname::text as name,
           string_agg(format('%I %s', a.attname, format_type(a.atttypid, a.atttypmod)), ', ' order by a.attnum) as defs
      from pg_class c join pg_attribute a on a.attrelid = c.oid and a.attnum > 0 and not a.attisdropped
     where c.relnamespace = 'assistant'::regnamespace and c.relkind = 'v' and c.relname::text = any (v_names)
     group by c.relname
  loop
    v_cte := v_cte || format('%I as (select * from jsonb_to_recordset(coalesce($1->%L, ''[]''::jsonb)) as t(%s)), ', r.name, r.name, r.defs);
  end loop;
  v_sql := case when v_cte <> '' then 'with ' || left(v_cte, -2) || ' ' else '' end
        || 'select json_agg(q) from (select * from (' || v_q || E'\n) q0 limit 201) q';
  begin
    -- everything below runs read only and is rolled back at the end, whatever it did
    set local transaction_read_only = on;
    perform pg_catalog.set_config('TimeZone', coalesce(p_data->>'_zone', 'Asia/Jerusalem'), true);   -- current_date is the club's date
    execute 'explain (verbose, format json) ' || v_sql using p_data into v_plan;
    select string_agg(distinct m[2], ', ') into v_bad
      from jsonb_path_query(v_plan, 'strict $.**') x,
           lateral regexp_matches(x #>> '{}', '(^|[^a-z0-9_$])(pg_[a-z0-9_$]*|set_config|nextval|setval|lo_import|lo_export|dblink[a-z0-9_]*|query_to_xml|pg_notify)\s*\(', 'gi') m
     where jsonb_typeof(x) = 'string';
    if v_bad is not null then raise exception 'err.ai_function' using detail = v_bad; end if;
    select string_agg(distinct x #>> '{}', ', ') into v_bad from jsonb_path_query(v_plan, 'strict $.**."Relation Name"') x;
    if v_bad is not null then raise exception 'err.ai_forbidden' using detail = v_bad; end if;
    select string_agg(distinct x #>> '{}', ', ') into v_bad from jsonb_path_query(v_plan, 'strict $.**."Table Function Name"') x;
    if v_bad is not null then raise exception 'err.ai_function' using detail = v_bad; end if;
    select string_agg(distinct x #>> '{}', ', ') into v_bad from jsonb_path_query(v_plan, 'strict $.**."Function Name"') x
     where x #>> '{}' not in ('jsonb_to_recordset', 'generate_series', 'unnest');
    if v_bad is not null then raise exception 'err.ai_function' using detail = v_bad; end if;
    v_cost := (v_plan #>> '{0,Plan,Total Cost}')::numeric;
    if v_cost > 1000000 then raise exception 'err.ai_too_large' using detail = 'the plan is too expensive'; end if;
    execute v_sql using p_data into v_rows;
    v_ro := current_setting('transaction_read_only');
    raise exception using errcode = 'HNRB1', message = 'assistant.rollback';
  exception
    when sqlstate 'HNRB1' then null;
    when query_canceled then v_err := 'err.ai_timeout';
    when insufficient_privilege then v_err := 'err.ai_forbidden'; v_detail := sqlerrm;
    when read_only_sql_transaction then v_err := 'err.ai_not_select'; v_detail := sqlerrm;
    when program_limit_exceeded or out_of_memory or statement_too_complex then v_err := 'err.ai_too_large'; v_detail := sqlerrm;
    when others then
      v_err := case when sqlerrm like 'err.%' then sqlerrm else 'err.ai_sql' end;
      v_detail := case when sqlerrm like 'err.%' then nullif(pg_catalog.btrim((regexp_match(sqlerrm, '^\S+'))[1]), '') end;
      get stacked diagnostics v_detail = pg_exception_detail;
      if v_err = 'err.ai_sql' then v_detail := sqlerrm; end if;
  end;
  if v_err is not null then raise exception '%', v_err using detail = coalesce(left(v_detail, 300), ''); end if;
  v_n := coalesce(json_array_length(v_rows), 0);
  v_cols := case when v_n > 0 then (select json_agg(key) from json_object_keys(v_rows -> 0) key) else '[]'::json end;
  -- at most 200 rows and 50,000 characters: the rest is cut, and the answer says so
  select count(*) into v_keep from (
    select sum(length(e::text)) over (order by o) as run from json_array_elements(v_rows) with ordinality x(e, o)) s
   where s.run <= 50000;
  v_keep := least(v_keep, 200, v_n);
  if v_n > 0 and v_keep = 0 then raise exception 'err.ai_too_large' using detail = 'a single row is larger than 50,000 characters'; end if;
  select json_agg((select json_agg(f.value) from json_each(e) f) order by o) into v_out
    from json_array_elements(v_rows) with ordinality x(e, o) where o <= v_keep;
  return json_build_object('columns', v_cols, 'rows', coalesce(v_out, '[]'::json), 'row_count', v_keep,
                           'cut', v_n > v_keep, 'read_only', v_ro = 'on');
end $function$;

CREATE OR REPLACE FUNCTION public.assistant_sql(p_query text)
 RETURNS json
 LANGUAGE plpgsql
 SET search_path TO 'public', 'extensions'
 SET statement_timeout TO '6s'
AS $function$
declare v_names text[]; v_data jsonb := '{}'; v_rows jsonb; v_missing text[] := '{}'; d record; v_res json;
begin
  if not public.can('assistant') then raise exception 'err.not_allowed'; end if;
  v_names := assistant.check(p_query);
  for d in select ds.name, ds.area from assistant.datasets ds where ds.name = any (v_names) order by ds.sort loop
    if d.area is null or public.can(d.area) then
      begin
        execute format('select coalesce(jsonb_agg(to_jsonb(v)), ''[]''::jsonb) from assistant.%I v', d.name) into v_rows;
        v_data := v_data || jsonb_build_object(d.name, v_rows);
      exception when others then v_missing := v_missing || d.name;
      end;
    else
      v_missing := v_missing || d.name;
    end if;
  end loop;
  v_res := assistant.run(p_query, v_data || jsonb_build_object('_zone', public.club_zone()));
  return (v_res::jsonb || jsonb_build_object('not_available', to_jsonb(v_missing)))::json;
end $function$;

CREATE OR REPLACE FUNCTION public.contracts_list_inner(p_project uuid, p_season uuid)
 RETURNS TABLE(id uuid, player_id uuid, full_name text, team_id uuid, team_name text, origin text, signed boolean, sheet_has_contract boolean, needs_new boolean, starts_on date, ends_on date, ends_approx boolean, ends_text text, monthly_agorot bigint, pay_months numeric, season_total_agorot bigint, documents integer, disagreements integer, state text)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
  select c.id, c.player_id, p.full_name, t.id, t.name, c.origin, c.signed, c.sheet_has_contract, c.needs_new, c.starts_on, c.ends_on, c.ends_approx, c.ends_text,
         c.monthly_agorot, c.pay_months, c.season_total_agorot, d.n, g.n,
         case when c.ends_on < (select public.club_today(p_project)) then 'ended' when c.ends_on <= (select public.club_today(p_project)) + 90 then 'ending'
              when c.signed is true or d.n > 0 then 'active' else 'unsigned' end
    from public.contracts c
    join public.players p on p.id = c.player_id
    left join lateral (select tp.team_id from public.team_players tp join public.teams tt on tt.id = tp.team_id where tp.player_id = c.player_id and tp.season_id = c.season_id order by tt.sort limit 1) tp on true
    left join public.teams t on t.id = tp.team_id
    cross join lateral (select count(*)::int n from public.files f where f.player_id = c.player_id and f.kind = 'contract' and f.removed_at is null) d
    cross join lateral (select count(*)::int n from (select 1 from public.contract_claims cc where cc.contract_id = c.id and cc.source = 'sheet' and cc.field in ('monthly_agorot','pay_months','season_total_agorot','signed') group by cc.field having count(distinct cc.value) > 1) q) g
   where c.season_id = p_season and c.project_id = p_project
   order by t.sort nulls last, p.full_name
$function$;

CREATE OR REPLACE FUNCTION public.payments_table_inner(p_project uuid, p_season uuid)
 RETURNS TABLE(player_id uuid, full_name text, last_name text, team_name text, contract_id uuid, monthly_agorot bigint, pay_months numeric, season_due_agorot bigint, due_to_date_agorot bigint, paid_agorot bigint, months jsonb)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
  with s as (select id, starts_on, ends_on from public.seasons where id = p_season and project_id = p_project),
  c as (select c.id, c.player_id, c.monthly_agorot, c.pay_months, c.starts_on from public.contracts c, s where c.season_id = s.id and c.project_id = p_project),
  due as (select c.player_id, m.month, m.due_agorot, m.due_on from c, s, lateral public.contract_months(s.starts_on, c.starts_on, c.monthly_agorot, c.pay_months) m),
  paid as (
    select p.player_id, p.month,
           coalesce(sum(p.amount_agorot) filter (where p.source = 'manual'), max(p.amount_agorot) filter (where p.source = 'sheet'))::bigint as paid_agorot,
           max(p.amount_agorot) filter (where p.source = 'sheet') as sheet_agorot,
           (sum(p.amount_agorot) filter (where p.source = 'manual'))::bigint as manual_agorot,
           coalesce(jsonb_agg(jsonb_build_object('id', p.id, 'amount', p.amount_agorot, 'paid_on', p.paid_on, 'note', p.note) order by p.created_at) filter (where p.source = 'manual'), '[]') as manual_rows
      from public.payments p, s where p.season_id = s.id and p.project_id = p_project group by 1, 2),
  cell as (
    select coalesce(d.player_id, pd.player_id) as player_id, coalesce(d.month, pd.month) as month, d.due_agorot, d.due_on, pd.paid_agorot, pd.sheet_agorot, pd.manual_agorot, pd.manual_rows
      from due d full join paid pd on pd.player_id = d.player_id and pd.month = d.month)
  select p.id, p.full_name, p.last_name,
         (select t.name from public.team_players tp join public.teams t on t.id = tp.team_id where tp.player_id = p.id and tp.season_id = p_season order by t.sort limit 1),
         (select c.id from c where c.player_id = p.id limit 1), (select c.monthly_agorot from c where c.player_id = p.id limit 1), (select c.pay_months from c where c.player_id = p.id limit 1),
         coalesce(sum(x.due_agorot), 0)::bigint, coalesce(sum(x.due_agorot) filter (where x.due_on <= (select public.club_today(p_project))), 0)::bigint, coalesce(sum(x.paid_agorot), 0)::bigint,
         jsonb_agg(jsonb_build_object('month', x.month, 'due', x.due_agorot, 'due_on', x.due_on, 'paid', x.paid_agorot, 'sheet', x.sheet_agorot, 'manual', x.manual_agorot, 'rows', coalesce(x.manual_rows, '[]')) order by x.month)
    from cell x join public.players p on p.id = x.player_id
   where p.project_id = p_project
   group by p.id, p.full_name, p.last_name
   order by coalesce(p.last_name, p.full_name), p.first_name
$function$;

CREATE OR REPLACE FUNCTION public.report_paid_vs_due(p_season uuid DEFAULT NULL::uuid, p_team uuid DEFAULT NULL::uuid, p_from date DEFAULT NULL::date, p_to date DEFAULT NULL::date)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
declare v_today date := public.club_today(); v_season uuid; v_head jsonb; v jsonb; v_team text; v_from date := date_trunc('month', p_from)::date; v_to date := date_trunc('month', p_to)::date;
begin
  perform public.report_check('paid_vs_due');
  if v_from > v_to then raise exception 'err.value_invalid'; end if;
  v_season := public.report_season(p_season);
  v_team := public.report_team(p_team);
  v_head := public.report_head('paid_vs_due', v_season, p_team, jsonb_build_object('season', v_season, 'team', p_team, 'from', v_from, 'to', v_to));
  with b as (select * from public.pay_players(v_season, v_team, v_from, v_to)),
  tm as (
    select team_name, public.report_team_sort(team_name) s, count(*) players, sum(season_due) season_due, sum(due_td) due_td, sum(paid) paid, sum(balance) balance,
           coalesce(sum(balance) filter (where balance > 0), 0) open, count(*) filter (where balance > 0) owing
      from b group by team_name)
  select jsonb_build_object(
    'rows', coalesce((select jsonb_agg(jsonb_build_object('player', full_name, 'team', team_name, 'monthly_agorot', monthly, 'season_due_agorot', season_due,
              'due_to_date_agorot', due_td, 'paid_agorot', paid, 'balance_agorot', balance, 'months_behind', behind) order by n) from b), '[]'::jsonb),
    'teams', coalesce((select jsonb_agg(jsonb_build_object('team', team_name, 'players', players, 'season_due_agorot', season_due, 'due_to_date_agorot', due_td,
              'paid_agorot', paid, 'balance_agorot', balance, 'open_agorot', open, 'owing', owing) order by s, team_name) from tm), '[]'::jsonb),
    'totals', (select jsonb_build_object('players', count(*), 'season_due_agorot', coalesce(sum(season_due), 0), 'due_to_date_agorot', coalesce(sum(due_td), 0),
              'paid_agorot', coalesce(sum(paid), 0), 'balance_agorot', coalesce(sum(balance), 0),
              'open_agorot', coalesce(sum(balance) filter (where balance > 0), 0), 'owing', count(*) filter (where balance > 0)) from b))
    into v;
  return jsonb_build_object('head', v_head) || v;
end $function$;

CREATE OR REPLACE FUNCTION public.review_build_inner(p_project uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
declare v_now timestamptz := clock_timestamp(); v_season uuid; v_found int; v_gone int;
begin
  if p_project is null then return null; end if;
  perform public.clauses_build_inner(p_project);
  select id into v_season from public.seasons where project_id = p_project and is_current;
  with
  cc as (
    select c.id contract_id, c.player_id, cl.field, cl.source, cl.origin, cl.value, cl.confidence, cl.file_id,
           public.claim_norm(cl.field, cl.source, cl.value) norm, public.contract_value(c, cl.field) shown,
           (cl.source = 'document' and public.doc_binding(cl.file_id)) binding
      from public.contracts c join public.contract_claims cl on cl.contract_id = c.id
     where c.project_id = p_project and cl.field in ('monthly_agorot', 'pay_months', 'season_total_agorot', 'starts_on', 'ends_on', 'signed')),
  dec as (
    select contract_id, field,
           case when bool_or(source = 'manual') then 'manual'
                when bool_or(source = 'document' and confidence = 'high' and binding and norm is not null) then 'document'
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
      from (select player_id, sum(due_agorot) filter (where due_on <= public.club_today(p_project)) due_td, max(monthly_agorot) monthly from due group by player_id) x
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
           jsonb_build_object('field', s.field, 'value', s.value, 'norm', s.norm, 'confidence', s.confidence, 'binding', s.binding, 'shown', s.shown, 'decided_by', d.decider)
      from cc s join dec d on d.contract_id = s.contract_id and d.field = s.field
     where s.source = 'document' and s.norm is not null and s.shown is not null and s.norm <> s.shown
    union all
    -- a document that is not sure or not signed, about a field that is empty
    select 'doc_fill', 'doc_fill:' || s.contract_id || ':' || s.field || ':' || s.file_id || ':' || s.norm, 'medium',
           s.player_id, s.contract_id, s.file_id,
           jsonb_build_object('field', s.field, 'value', s.value, 'norm', s.norm, 'confidence', s.confidence, 'binding', s.binding)
      from cc s
     where s.source = 'document' and (coalesce(s.confidence, 'low') <> 'high' or not s.binding) and s.norm is not null and s.shown is null
    union all
    -- a sheet that says something other than what a signed document decided: the document's value is shown,
    -- and the difference is put in front of a person
    select 'sheet_vs_doc', 'sheet_vs_doc:' || s.contract_id || ':' || s.field || ':' || md5(string_agg(distinct s.norm, '|' order by s.norm) || '>' || s.shown),
           case when s.field in ('monthly_agorot', 'season_total_agorot', 'pay_months') then 'high' else 'medium' end,
           s.player_id, s.contract_id,
           (select x.file_id from cc x where x.contract_id = s.contract_id and x.field = s.field and x.source = 'document'
               and x.binding and x.confidence = 'high' and x.norm = s.shown order by x.origin limit 1),
           jsonb_build_object('field', s.field, 'shown', s.shown, 'decided_by', 'document',
                              'values', jsonb_agg(jsonb_build_object('value', s.value, 'norm', s.norm, 'origin', s.origin) order by s.origin))
      from cc s join dec d on d.contract_id = s.contract_id and d.field = s.field
     where s.source = 'sheet' and s.norm is not null and d.decider = 'document' and s.shown is not null and s.norm <> s.shown
     group by s.contract_id, s.player_id, s.field, s.shown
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
     where c.project_id = p_project and c.season_id = v_season and c.ends_on is not null and c.ends_on <= public.club_today(p_project) + 90 and p.is_active
       and not exists (select 1 from public.team_players tp where tp.player_id = c.player_id and tp.season_id = v_season and tp.status = 'released')
    union all
    -- an open option whose last day is within 30 days or has passed (high from 14 days on)
    select 'option_deadline', 'option_deadline:' || k.id || ':' || k.deadline,
           case when k.deadline <= public.club_today(p_project) + 14 then 'high' else 'medium' end,
           k.player_id, k.contract_id, k.file_id,
           jsonb_build_object('deadline', k.deadline, 'by', k."by", 'text', k."text", 'binding', k.binding, 'clause_id', k.id)
      from public.contract_clauses k
     where k.project_id = p_project and k.kind = 'option' and k.status = 'open' and k.deadline is not null and k.deadline <= public.club_today(p_project) + 30
    union all
    -- a change a person made in a workbook of the system ("Hadera Next/…") that waits for a decision
    select case when w.kind = 'payments' then 'workbook_pay_edit' else 'workbook_edit' end, 'workbook_edit:' || e.id,
           case when e.reason in ('both', 'contradicts_doc', 'structure') then 'high' else 'medium' end,
           e.player_id, e.contract_id, null, public.workbook_edit_data(e.id)
      from public.workbook_edits e join public.workbooks w on w.id = e.workbook_id
     where e.project_id = p_project and e.status = 'pending'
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
end $function$;

CREATE OR REPLACE FUNCTION public.report_head(p_report text, p_season uuid, p_team uuid, p_filters jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
declare v_proj uuid := public.my_project(); v_tz text; v_club text; v_team text := public.report_team(p_team); v_today date;
begin
  select coalesce(timezone, 'Asia/Jerusalem'), name into v_tz, v_club from public.projects where id = v_proj;
  v_today := public.club_today(v_proj);
  return jsonb_build_object(
    'report', p_report, 'title', public.report_title(p_report), 'club', v_club,
    'season_id', p_season, 'season', (select label from public.seasons where id = p_season),
    'team_id', p_team, 'team', v_team,
    'filters', coalesce(p_filters, '{}'::jsonb),
    'generated_at', now(), 'today', v_today,
    'by', (select coalesce(nullif(trim(full_name), ''), username) from public.profiles where id = auth.uid()),
    'file_name', public.safe_file_name(v_club || ' - ' || public.report_title(p_report) || ' - ' || coalesce(v_team, 'כל הקבוצות') || ' - ' || to_char(v_today, 'YYYY-MM-DD')));
end $function$;

CREATE OR REPLACE FUNCTION public.assistant_context()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
declare p public.profiles; v_tz text;
begin
  select * into p from public.profiles where id = auth.uid() and status = 'active';
  if p.id is null or not public.can('assistant') then raise exception 'err.not_allowed'; end if;
  select coalesce(timezone, 'Asia/Jerusalem') into v_tz from public.projects where id = p.project_id;
  return jsonb_build_object(
    'name', coalesce(p.full_name, p.username), 'role', p.role, 'access', public.my_access(), 'all_teams', public.all_teams_mine(),
    'teams', (select coalesce(jsonb_agg(t.name order by t.sort), '[]'::jsonb) from public.teams t where t.id = any (public.my_team_ids())),
    'today', public.club_today(p.project_id),
    'season', (select s.label from public.seasons s where s.project_id = p.project_id and s.is_current),
    'model', coalesce(nullif(public.doc_config('assistant_model'), ''), 'claude-opus-5-5'));
end $function$;

CREATE OR REPLACE FUNCTION public.sync_page(p_run uuid, p_items jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
declare r public.sync_runs := public.sync_run_live(p_run); s public.sync_state; e jsonb; v_old public.sync_items; v_it public.sync_items;
  v_files text[] := '{}'; v_folders text[] := '{}'; v_aff text[]; x record; v_w jsonb; v_out jsonb := '[]'::jsonb; v_gone uuid[] := '{}'; v_live int; v_base int;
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
    -- the same guard as the full round, counted over all the run's pages: more than max(5, a fifth of the folder's
    -- files) removed in one run stops it (nothing of this page is kept); the owner's permission is used once, per run
    select count(*) into v_live from public.files where project_id = r.project_id and removed_at is null;
    v_base := v_live + r.files_removed;
    if v_base >= 5 and r.files_removed + cardinality(v_gone) > greatest(5, v_base / 5) and not r.mass_removal_allowed then
      if coalesce(public.doc_config('sync_allow_mass_removal'), 'no') <> 'yes' then raise exception 'err.sync_many_removed'; end if;
      update public.system_config set value = 'no' where key = 'sync_allow_mass_removal' and value = 'yes';
      update public.sync_runs set mass_removal_allowed = true where id = r.id;
    end if;
    update public.sync_runs set files_removed = files_removed + public.sync_remove_files_inner(r.project_id, v_gone) where id = r.id;
  end if;
  return jsonb_build_object('work', v_out, 'round_full', s.round_full);
end $function$;

CREATE OR REPLACE FUNCTION public.sync_page_done(p_run uuid, p_next text, p_delta text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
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
    -- (counted with what the run's pages removed already, against the folder as the run found it)
    if v_live + r.files_removed >= 5 and coalesce(array_length(v_gone, 1), 0) + r.files_removed > greatest(5, (v_live + r.files_removed) / 5)
       and not r.mass_removal_allowed and coalesce(public.doc_config('sync_allow_mass_removal'), 'no') <> 'yes' then
      raise exception 'err.sync_many_removed';
    end if;
    if coalesce(array_length(v_gone, 1), 0) > 0 and not r.mass_removal_allowed
       and v_live + r.files_removed >= 5 and coalesce(array_length(v_gone, 1), 0) + r.files_removed > greatest(5, (v_live + r.files_removed) / 5) then
      update public.system_config set value = 'no' where key = 'sync_allow_mass_removal' and value = 'yes';
      update public.sync_runs set mass_removal_allowed = true where id = r.id;
    elsif coalesce(array_length(v_gone, 1), 0) > 0 then
      update public.system_config set value = 'no' where key = 'sync_allow_mass_removal' and value = 'yes';
    end if;
    v_removed := public.sync_remove_files_inner(r.project_id, v_gone);
    update public.sync_items set deleted = true, updated_at = now()
     where project_id = r.project_id and not deleted and seen_round is distinct from s.round_id;
    update public.sync_runs set files_removed = files_removed + v_removed where id = r.id;
  end if;
  update public.sync_state set delta_link = p_delta, next_link = null, round_id = null, round_full = false where project_id = r.project_id;
  return jsonb_build_object('round', 'done', 'removed', v_removed);
end $function$;

CREATE OR REPLACE FUNCTION public.sync_pending(p_run uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
declare r public.sync_runs := public.sync_run_live(p_run);
begin
  return coalesce((select jsonb_agg(jsonb_build_object('file_id', f.id, 'item_id', f.sp_item_id, 'path', f.path, 'kind', f.kind, 'storage_path', f.storage_path,
                                                       'size', f.size, 'upload', f.uploaded_at is null,
                                                       'parse', f.kind = 'sheet' and (f.uploaded_at is null or ((f.read_at is null or f.read_at < f.uploaded_at) and f.parse_failed_at is null))) order by f.path)
                     from (select * from public.files f where f.project_id = r.project_id and f.removed_at is null and f.sp_item_id is not null and f.source = 'sharepoint'
                              and (f.uploaded_at is null or (f.kind = 'sheet' and (f.read_at is null or f.read_at < f.uploaded_at) and f.parse_failed_at is null))
                            order by f.path limit 200) f), '[]'::jsonb);
end $function$;

CREATE OR REPLACE FUNCTION public.sync_file_register_inner(p_project uuid, p_run uuid, p_round uuid, p_item sync_items, p_path text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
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
           parse_failed_at = case when v_changed then null else parse_failed_at end,
           parse_failed_reason = case when v_changed then null else parse_failed_reason end,
           updated_at = now()
     where id = f.id returning * into f;
  end if;
  v_upload := f.uploaded_at is null;
  v_parse := f.kind = 'sheet' and (v_upload or ((f.read_at is null or f.read_at < f.uploaded_at) and f.parse_failed_at is null));
  if f.kind = 'contract' and (v_new or v_changed) then update public.files set sync_read_wanted_at = clock_timestamp() where id = f.id; end if;
  if f.sync_run is distinct from p_run then
    update public.sync_runs set files_seen = files_seen + 1, files_new = files_new + v_new::int, files_changed = files_changed + v_changed::int,
           files_moved = files_moved + v_moved::int where id = p_run;
  end if;
  update public.files set sync_run = p_run, sync_round = coalesce(p_round, sync_round) where id = f.id;
  if not (v_upload or v_parse) then return null; end if;
  return jsonb_build_object('file_id', f.id, 'item_id', p_item.item_id, 'path', p_path, 'kind', f.kind, 'storage_path', f.storage_path,
                            'size', p_item.size, 'upload', v_upload, 'parse', v_parse);
end $function$;

CREATE OR REPLACE FUNCTION public.sync_sheet(p_run uuid, p_file uuid, p_rows jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
declare r public.sync_runs := public.sync_run_live(p_run); f public.files; v jsonb; v_n int;
begin
  select * into f from public.files where id = p_file and project_id = r.project_id and kind = 'sheet' and removed_at is null;
  if f.id is null then raise exception 'err.not_found'; end if;
  if p_rows is null or jsonb_typeof(p_rows) <> 'array' then raise exception 'err.value_invalid'; end if;
  v_n := jsonb_array_length(p_rows);
  v := public.import_sheet_rows(f.path, p_rows, r.project_id);
  update public.files set read_at = now(), rows_read = v_n, parse_failed_at = null, parse_failed_reason = null where id = f.id;
  update public.sync_runs set sheets_read = sheets_read + 1, rows_read = rows_read + v_n where id = r.id;
  return v;
end $function$;

CREATE OR REPLACE FUNCTION public.sync_status()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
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
               r.files_moved, r.files_uploaded, r.files_failed, r.sheets_unread, r.bytes_downloaded, r.sheets_read, r.rows_read, r.contracts_queued, r.contracts_waiting,
               r.duration_ms, r.error, r.error_code, r.graph_code, r.workbooks
          from public.sync_runs r where r.project_id = v_proj order by r.started_at desc limit 20) x), '[]'::jsonb),
    'workbooks', jsonb_build_object(
      'folder', public.workbook_folder_name(), 'names', public.workbook_names(v_proj),
      'list', coalesce((select jsonb_agg(jsonb_build_object('key', w.key, 'kind', w.kind, 'name', w.name, 'state', w.state, 'written_at', w.written_at,
                                                            'read_at', w.read_at, 'last_modified_by', w.last_modified_by, 'last_modified_at', w.last_modified_at,
                                                            'skips', w.skips, 'last_error', w.last_error,
                                                            'pending', (select count(*) from public.workbook_edits e where e.workbook_id = w.id and e.status = 'pending'))
                                         order by w.kind, w.name)
                          from public.workbooks w where w.project_id = v_proj and w.state <> 'retired'), '[]'::jsonb)));
end $function$;

CREATE OR REPLACE FUNCTION public.doc_tick_inner(p_project uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
declare r public.doc_runs; v_url text := public.doc_config('functions_url'); v_row public.doc_reads; v_started int := 0; v_reading int;
begin
  if p_project is null then return null; end if;
  perform pg_advisory_xact_lock(hashtext('doc_tick:' || p_project::text));
  -- a reading that hangs for more than 6 minutes in a run that is no longer active (stopped, or done) never comes back
  -- by itself: it fails with a clear error (and counts as a costly failure of its file version)
  update public.doc_reads d set status = 'failed', error = 'err.timeout', finished_at = now(), next_try_at = null, ticket = null, ticket_expires_at = null,
         costly_fails = case when d.costly_version is not distinct from f.modified_at then d.costly_fails + 1 else 1 end, costly_version = f.modified_at,
         run_id = null, updated_at = now()
    from public.files f
   where f.id = d.file_id and d.project_id = p_project and d.status = 'reading' and d.started_at < now() - interval '6 minutes'
     and not exists (select 1 from public.doc_runs x where x.id = d.run_id and x.status = 'active');
  for r in select * from public.doc_runs where project_id = p_project and status = 'active' order by started_at loop
    -- (a) a file reading for more than 6 minutes: back in line; its 3rd attempt that hangs ends it
    -- (a2) a hang is a costly failure of the file version (a reading): its 3rd one also ends it (it waits for a retry)
    update public.doc_reads d set
        costly_fails = x.nf, costly_version = x.ver,
        status = case when r.mode = 'read' and (d.attempts >= 3 or x.nf >= 3) then 'failed' else 'queued' end,
        error = case when d.attempts >= 3 or (r.mode = 'read' and x.nf >= 3) then 'err.timeout' else d.error end,
        finished_at = case when r.mode = 'read' and (d.attempts >= 3 or x.nf >= 3) then now() else d.finished_at end,
        run_id = case when d.attempts >= 3 and r.mode = 'count' then null else d.run_id end,
        attempts = case when d.attempts >= 3 and r.mode = 'count' then 0 else d.attempts end,
        ticket = null, ticket_expires_at = null, updated_at = now()
      from (select d2.id,
                   case when r.mode <> 'read' then d2.costly_fails when d2.costly_version is not distinct from f.modified_at then d2.costly_fails + 1 else 1 end as nf,
                   case when r.mode = 'read' then f.modified_at else d2.costly_version end as ver
              from public.doc_reads d2 join public.files f on f.id = d2.file_id
             where d2.run_id = r.id and d2.status = 'reading' and d2.started_at < now() - interval '6 minutes') x
     where d.id = x.id;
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
end $function$;

CREATE OR REPLACE FUNCTION public.doc_tick()
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
declare v uuid;
begin
  for v in select project_id from public.doc_runs where status = 'active'
           union select project_id from public.doc_reads where status = 'reading' and started_at < now() - interval '6 minutes' loop
    perform public.doc_tick_inner(v);
  end loop;
end $function$;

CREATE OR REPLACE FUNCTION public.doc_run_request_inner(p_project uuid, p_mode text, p_parallel integer, p_user uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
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
       and d.run_id is distinct from v_run.id and not public.doc_read_held(d, f.modified_at)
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
end $function$;

CREATE OR REPLACE FUNCTION public.sync_reads_queue_inner(p_project uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
declare v_limit int := greatest(coalesce(nullif(public.doc_config('sync_auto_read_per_day'), '')::int, 10), 0); v_tz text; v_today date;
  v_used int; v_pick uuid[]; v_run public.doc_runs; v_n int := 0; v_wait int;
begin
  select coalesce(timezone, 'Asia/Jerusalem') into v_tz from public.projects where id = p_project;
  v_today := public.club_today(p_project);
  -- read already, and not changed since: nothing to do
  update public.files f set sync_read_wanted_at = null
   where f.project_id = p_project and f.sync_read_wanted_at is not null
     and (f.removed_at is not null or exists (select 1 from public.doc_reads d where d.file_id = f.id and ((d.status = 'reading' and d.started_at >= now() - interval '6 minutes') or (d.status = 'queued' and d.run_id is not null) or public.doc_read_held(d, f.modified_at)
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
     where file_id = any (v_pick) and (status <> 'reading' or started_at < now() - interval '6 minutes');
    get diagnostics v_n = row_count;
    update public.doc_runs set files_total = files_total + v_n where id = v_run.id;
    update public.files set sync_read_wanted_at = null where id = any (v_pick);
    insert into public.sync_read_log (project_id, file_id, day) select p_project, x, v_today from unnest(v_pick) x on conflict do nothing;
    perform public.doc_tick_inner(p_project);
  end if;
  select count(*) into v_wait from public.files where project_id = p_project and sync_read_wanted_at is not null and removed_at is null;
  return jsonb_build_object('queued', v_n, 'waiting', v_wait, 'limit', v_limit, 'used_today', v_used + v_n);
end $function$;

CREATE OR REPLACE FUNCTION public.report_liabilities(p_season uuid DEFAULT NULL::uuid, p_team uuid DEFAULT NULL::uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
declare v_season uuid; v_head jsonb; v jsonb; v_team text; v_start date; v_today date;
begin
  perform public.report_check('liabilities');
  v_season := public.report_season(p_season);
  v_team := public.report_team(p_team);
  v_head := public.report_head('liabilities', v_season, p_team, jsonb_build_object('season', v_season, 'team', p_team));
  v_today := (v_head->>'today')::date;
  select starts_on into v_start from public.seasons where id = v_season;
  with st as (select * from public.pay_cells(v_season, v_team, null, null)),
  mo as (
    select month, sum(due) due, sum(paid) paid, sum(open) open,
           coalesce(min(due_on), (month + interval '1 month' + interval '8 days')::date) due_on
      from st group by month),
  tmm as (select team_name, month, sum(due) due, sum(paid) paid, sum(open) open from st group by team_name, month),
  tm as (
    select team_name, public.report_team_sort(team_name) s,
           jsonb_object_agg(month, jsonb_build_object('due', due, 'paid', paid, 'open', open)) cells, sum(due) due, sum(paid) paid, sum(open) open
      from tmm group by team_name),
  -- the next seasons: payments_table of each later season, the player's team as in this season
  fut as (select s.id, s.label, s.starts_on from public.seasons s where s.project_id = public.my_project() and s.starts_on > v_start),
  fx as (
    select f.label, f.starts_on, x.player_id, x.season_due_agorot due,
           coalesce(x.team_name, (select t.name from public.team_players tp join public.teams t on t.id = tp.team_id
                                   where tp.player_id = x.player_id and tp.season_id = v_season order by t.sort limit 1)) team_name
      from fut f cross join lateral public.payments_table(f.id) x),
  fxf as (select * from fx where (v_team is null or team_name = v_team) and due > 0),
  fst as (select label, starts_on, team_name, sum(due) due, count(distinct player_id) players from fxf group by label, starts_on, team_name),
  fs as (
    select label, starts_on, sum(due) due,
           jsonb_agg(jsonb_build_object('team', team_name, 'due', due, 'players', players) order by public.report_team_sort(team_name), team_name) teams
      from fst group by label, starts_on)
  select jsonb_build_object(
    'months', coalesce((select jsonb_agg(jsonb_build_object('month', month, 'due_on', due_on, 'past', due_on < v_today) order by month) from mo), '[]'::jsonb),
    'teams', coalesce((select jsonb_agg(jsonb_build_object('team', team_name, 'cells', cells, 'due', due, 'paid', paid, 'open', open) order by s, team_name) from tm), '[]'::jsonb),
    'totals', jsonb_build_object(
      'cells', coalesce((select jsonb_object_agg(month, jsonb_build_object('due', due, 'paid', paid, 'open', open)) from mo), '{}'::jsonb),
      'due', coalesce((select sum(due) from st), 0), 'paid', coalesce((select sum(paid) from st), 0), 'open', coalesce((select sum(open) from st), 0),
      'open_past', coalesce((select sum(open) from mo where due_on < v_today), 0)),
    'forecast', coalesce((select jsonb_agg(jsonb_build_object('season', label, 'due', due, 'players', (select count(distinct player_id) from fxf where fxf.label = fs.label),
                          'teams', teams) order by starts_on) from fs), '[]'::jsonb))
    into v;
  return jsonb_build_object('head', v_head) || v;
end $function$;

CREATE OR REPLACE FUNCTION public.report_contracts(p_season uuid DEFAULT NULL::uuid, p_team uuid DEFAULT NULL::uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public', 'extensions'
AS $function$
declare v_season uuid; v_head jsonb; v jsonb;
begin
  perform public.report_check('contracts');
  v_season := public.report_season(p_season);
  v_head := public.report_head('contracts', v_season, p_team, jsonb_build_object('season', v_season, 'team', p_team));
  with r as (
    select c.* from public.contracts_list(v_season) with ordinality c where p_team is null or c.team_id = p_team),
  tm as (
    select r.team_name, min(r.ordinality) n, count(*) contracts, coalesce(sum(r.monthly_agorot), 0) monthly_agorot,
           coalesce(sum(r.season_total_agorot), 0) season_total_agorot, count(*) filter (where r.signed) signed, count(*) filter (where r.documents > 0) with_file
      from r group by r.team_name)
  select jsonb_build_object(
    'rows', coalesce((select jsonb_agg(jsonb_build_object(
              'player', r.full_name, 'team', r.team_name, 'state', r.state, 'origin', r.origin, 'starts_on', r.starts_on, 'ends_on', r.ends_on,
              'ends_approx', r.ends_approx, 'monthly_agorot', r.monthly_agorot, 'pay_months', r.pay_months, 'season_total_agorot', r.season_total_agorot,
              'signed', r.signed, 'has_file', r.documents > 0) order by r.ordinality) from r), '[]'::jsonb),
    'teams', coalesce((select jsonb_agg(jsonb_build_object('team', tm.team_name, 'contracts', tm.contracts, 'monthly_agorot', tm.monthly_agorot,
              'season_total_agorot', tm.season_total_agorot, 'signed', tm.signed, 'with_file', tm.with_file) order by tm.n) from tm), '[]'::jsonb),
    'totals', public.contracts_summary(v_season, p_team)->'totals')
    into v;
  return jsonb_build_object('head', v_head) || v;
end $function$;


-- ───────────────────────── A1. Policies: no FOR ALL that lets a scoped person write outside his teams ─────────────────────────
-- players: insert, update (team scope on both sides), delete only for an admin of the same project
drop policy if exists players_write on public.players;
drop policy if exists players_insert on public.players;
create policy players_insert on public.players for insert to authenticated
  with check (project_id = (select public.my_project()) and (select public.can('players', 2)));
drop policy if exists players_update on public.players;
create policy players_update on public.players for update to authenticated
  using (project_id = (select public.my_project()) and (select public.can('players', 2)) and ((select public.all_teams_mine()) or public.player_in_scope(id)))
  with check (project_id = (select public.my_project()) and (select public.can('players', 2)) and ((select public.all_teams_mine()) or public.player_in_scope(id)));
drop policy if exists players_delete on public.players;
create policy players_delete on public.players for delete to authenticated
  using (project_id = (select public.my_project()) and (select public.is_admin()));

-- team_players: the new row is in the person's teams too
drop policy if exists team_players_write on public.team_players;
create policy team_players_write on public.team_players for all to authenticated
  using ((select public.can('squads', 2)) and exists (select 1 from public.teams t where t.id = team_id and t.project_id = (select public.my_project()))
         and ((select public.all_teams_mine()) or team_id = any ((select public.my_team_ids())::uuid[])))
  with check ((select public.can('squads', 2)) and exists (select 1 from public.teams t where t.id = team_id and t.project_id = (select public.my_project()))
         and ((select public.all_teams_mine()) or team_id = any ((select public.my_team_ids())::uuid[])));

-- player_private / player_guardians: read and write in the team scope; delete only for an admin
drop policy if exists private_read on public.player_private;
create policy private_read on public.player_private for select to authenticated
  using (project_id = (select public.my_project()) and (select public.can('private'))
         and ((select public.all_teams_mine()) or public.player_in_scope(player_id)));
drop policy if exists private_write on public.player_private;
drop policy if exists private_insert on public.player_private;
create policy private_insert on public.player_private for insert to authenticated
  with check (project_id = (select public.my_project()) and (select public.can('private', 2)) and ((select public.all_teams_mine()) or public.player_in_scope(player_id)));
drop policy if exists private_update on public.player_private;
create policy private_update on public.player_private for update to authenticated
  using (project_id = (select public.my_project()) and (select public.can('private', 2)) and ((select public.all_teams_mine()) or public.player_in_scope(player_id)))
  with check (project_id = (select public.my_project()) and (select public.can('private', 2)) and ((select public.all_teams_mine()) or public.player_in_scope(player_id)));
drop policy if exists private_delete on public.player_private;
create policy private_delete on public.player_private for delete to authenticated
  using (project_id = (select public.my_project()) and (select public.is_admin()));

drop policy if exists guardians_read on public.player_guardians;
create policy guardians_read on public.player_guardians for select to authenticated
  using (project_id = (select public.my_project()) and (select public.can('private'))
         and ((select public.all_teams_mine()) or public.player_in_scope(player_id)));
drop policy if exists guardians_write on public.player_guardians;
drop policy if exists guardians_insert on public.player_guardians;
create policy guardians_insert on public.player_guardians for insert to authenticated
  with check (project_id = (select public.my_project()) and (select public.can('private', 2)) and ((select public.all_teams_mine()) or public.player_in_scope(player_id)));
drop policy if exists guardians_update on public.player_guardians;
create policy guardians_update on public.player_guardians for update to authenticated
  using (project_id = (select public.my_project()) and (select public.can('private', 2)) and ((select public.all_teams_mine()) or public.player_in_scope(player_id)))
  with check (project_id = (select public.my_project()) and (select public.can('private', 2)) and ((select public.all_teams_mine()) or public.player_in_scope(player_id)));
drop policy if exists guardians_delete on public.player_guardians;
create policy guardians_delete on public.player_guardians for delete to authenticated
  using (project_id = (select public.my_project()) and (select public.is_admin()));
-- departments_write, seasons_write, teams_write (FOR ALL): owner/admin of the same project on both sides; unchanged.

-- ───────────────────────── A2. Read policies: the team scope ─────────────────────────
drop policy if exists payments_read on public.payments;
create policy payments_read on public.payments for select to authenticated
  using (project_id = (select public.my_project()) and (select public.can('payments'))
         and ((select public.all_teams_mine()) or public.player_in_scope(player_id)));
drop policy if exists contracts_read on public.contracts;
create policy contracts_read on public.contracts for select to authenticated
  using (project_id = (select public.my_project()) and (select public.can('contracts'))
         and ((select public.all_teams_mine()) or public.player_in_scope(player_id)));
-- contract_claims: through the contract (its own read policy, now scoped)
drop policy if exists claims_read on public.contract_claims;
create policy claims_read on public.contract_claims for select to authenticated
  using ((select public.can('contracts')) and exists (select 1 from public.contracts c where c.id = contract_id)
         and ((select public.all_teams_mine()) or public.contract_in_scope(contract_id)));
drop policy if exists change_log_read on public.change_log;
create policy change_log_read on public.change_log for select to authenticated
  using (project_id = (select public.my_project()) and (select public.can('contracts'))
         and ((select public.all_teams_mine()) or public.contract_in_scope(contract_id)));
drop policy if exists review_items_read on public.review_items;
create policy review_items_read on public.review_items for select to authenticated
  using (project_id = (select public.my_project()) and (select public.can('review'))
         and case public.review_area(kind) when 'contracts' then (select public.can('contracts')) when 'payments' then (select public.can('payments'))
                  else (select public.can('players')) end
         and ((select public.all_teams_mine()) or public.player_in_scope(player_id)));
drop policy if exists contract_clauses_read on public.contract_clauses;
create policy contract_clauses_read on public.contract_clauses for select to authenticated
  using (project_id = (select public.my_project()) and (select public.can('contracts'))
         and ((select public.all_teams_mine()) or public.player_in_scope(player_id)));
drop policy if exists doc_reads_read on public.doc_reads;
create policy doc_reads_read on public.doc_reads for select to authenticated
  using (project_id = (select public.my_project()) and (select public.can('documents'))
         and ((select public.all_teams_mine()) or public.file_in_scope(file_id)));
drop policy if exists files_read on public.files;
create policy files_read on public.files for select to authenticated
  using (project_id = (select public.my_project()) and ((select public.can('files')) or (select public.can('documents')))
         and ((select public.all_teams_mine()) or public.player_in_scope(player_id)));

-- ───────────────────────── A3. access_read: the admin's own project ─────────────────────────
drop policy if exists access_read on public.user_access;
create policy access_read on public.user_access for select to authenticated
  using (user_id = (select auth.uid())
         or ((select public.is_admin()) and exists (select 1 from public.profiles p where p.id = user_id and p.project_id = (select public.my_project()))));

-- ───────────────────────── A5. sheet_rows: admins only; contract drafts: the private area too ─────────────────────────
drop policy if exists sheet_rows_read on public.sheet_rows;
create policy sheet_rows_read on public.sheet_rows for select to authenticated
  using (project_id = (select public.my_project()) and (select public.is_admin()));
drop policy if exists contract_drafts_read on public.contract_drafts;
create policy contract_drafts_read on public.contract_drafts for select to authenticated
  using (project_id = (select public.my_project()) and (select public.can('contracts')) and (select public.can('private'))
         and ((select public.all_teams_mine()) or public.player_in_scope(player_id) or (player_id is null and created_by = (select auth.uid()))));
-- the app writes these tables only through its RPCs: no direct write
revoke insert, update, delete on public.contract_drafts, public.sheet_rows, public.payments, public.contracts, public.contract_claims,
  public.change_log, public.files from authenticated;

-- ───────────────────────── A4. audit(): only the database's own functions write the audit log ─────────────────────────
revoke execute on function public.audit(text, text, text, jsonb) from public, anon, authenticated;


-- ───────────────────────── B. Existing rows (the owner's written approval; counts in audit_log, never values) ─────────────────────────
-- One function, so the tests run exactly what the migration runs. Idempotent: a second run changes nothing and writes no line.
create or replace function public.audit_fix_private_data() returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare pr record; v_twins int; v_rows int; v_reads int; v_clauses int; v_all jsonb := '{}';
begin
  for pr in select id from public.projects loop
    -- sheet_rows: a hashed twin (a later import of the same row) wins over the old row with the plain number
    delete from public.sheet_rows o
     where o.project_id = pr.id and o.row_key ~ '^[0-9]+(#[0-9]+)?$'
       and exists (select 1 from public.sheet_rows n where n.project_id = o.project_id and n.file_path = o.file_path and n.sheet = o.sheet
                    and n.row_key = public.sheet_row_key(o.project_id, o.row_key));
    get diagnostics v_twins = row_count;
    update public.sheet_rows
       set data = public.sheet_row_data(data), row_key = public.sheet_row_key(project_id, row_key)
     where project_id = pr.id
       and (row_key ~ '^[0-9]+(#[0-9]+)?$' or data ?| array['id_number', 'bank', 'branch', 'account', 'account_holder', 'other']);
    get diagnostics v_rows = row_count;
    -- document readings and clauses: the stronger cleaning of free text
    update public.doc_reads set facts = public.doc_clean(facts)
     where project_id = pr.id and facts is not null and facts is distinct from public.doc_clean(facts);
    get diagnostics v_reads = row_count;
    update public.contract_clauses set "text" = public.doc_clean_text("text")
     where project_id = pr.id and "text" is not null and "text" is distinct from public.doc_clean_text("text");
    get diagnostics v_clauses = row_count;
    if v_twins + v_rows + v_reads + v_clauses > 0 then
      insert into public.audit_log (project_id, actor, action, entity, detail)
      values (pr.id, null, 'audit_fix.private_data', 'migration',
              jsonb_build_object('sheet_rows_cleaned', v_rows, 'sheet_rows_twins_removed', v_twins, 'doc_reads_cleaned', v_reads, 'clauses_cleaned', v_clauses));
    end if;
    v_all := v_all || jsonb_build_object(pr.id::text, jsonb_build_object('sheet_rows_cleaned', v_rows, 'sheet_rows_twins_removed', v_twins,
                                                                         'doc_reads_cleaned', v_reads, 'clauses_cleaned', v_clauses));
  end loop;
  return v_all;
end $$;
revoke execute on function public.audit_fix_private_data() from public, anon, authenticated, service_role;
select public.audit_fix_private_data();


-- An explicit retry of one file (owner / admin): its count of costly failures starts again and it is read once more.
create or replace function public.doc_read_retry(p_file uuid) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare v_proj uuid := public.my_project(); f public.files; v_run public.doc_runs;
begin
  if not public.is_admin() then raise exception 'err.admin_only'; end if;
  select * into f from public.files where id = p_file and project_id = v_proj and kind = 'contract' and removed_at is null;
  if f.id is null or f.uploaded_at is null then raise exception 'err.not_found'; end if;
  perform pg_advisory_xact_lock(hashtext('doc_tick:' || v_proj::text));
  if exists (select 1 from public.doc_reads where file_id = p_file and status = 'reading') then raise exception 'err.busy'; end if;
  select * into v_run from public.doc_runs where project_id = v_proj and mode = 'read' and status = 'active';
  if v_run.id is null then
    insert into public.doc_runs (project_id, mode, model, parallel, requested_by, files_total)
    values (v_proj, 'read', coalesce(public.doc_config('doc_model'), 'claude-opus-5-5'), 1, auth.uid(), 0) returning * into v_run;
  end if;
  insert into public.doc_reads (project_id, file_id, status) values (v_proj, p_file, 'queued') on conflict (file_id) do nothing;
  update public.doc_reads set run_id = v_run.id, status = 'queued', attempts = 0, waits = 0, costly_fails = 0, next_try_at = null,
         ticket = null, ticket_expires_at = null, updated_at = now() where file_id = p_file;
  update public.doc_runs set files_total = files_total + 1 where id = v_run.id;
  perform public.audit('documents.retry', 'file', p_file::text);
  perform public.doc_tick_inner(v_proj);
  return jsonb_build_object('run_id', v_run.id, 'file_id', p_file);
end $$;
revoke execute on function public.doc_read_retry(uuid) from public, anon;
grant execute on function public.doc_read_retry(uuid) to authenticated;

revoke execute on function public.doc_read_fail(uuid, text, integer, text, integer, integer) from public, anon, authenticated;
grant execute on function public.doc_read_fail(uuid, text, integer, text, integer, integer) to service_role;


-- assistant.run stays owned by assistant_reader (it runs the question with that role's rights, none)
do $$ begin
  grant create on schema assistant to assistant_reader;
  alter function assistant.run(text, jsonb) owner to assistant_reader;
  revoke create on schema assistant from assistant_reader;
end $$;
revoke execute on function assistant.run(text, jsonb) from public, anon;
grant execute on function assistant.run(text, jsonb) to authenticated;

select public.lock_api();
