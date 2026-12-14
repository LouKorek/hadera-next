-- Hadera Next · stage 6b · the clauses a document names, the dates that need a decision, and deciding many findings at once.
-- A. contract_clauses: what the reader found in a file beyond the main values (an option, a minutes promise, a sell-on
--    percent, a release sum, a grant, bonuses, benefits, a loan, an agent), one row per contract, file and kind. The
--    rows of source 'document' are rebuilt from doc_reads.facts every time the review list is rebuilt (so after every
--    reading, every load and every decision); a person's status and note on a row stay through every rebuild; a row
--    whose file was removed or no longer says it goes away. Money in agorot (the facts say whole shekels).
-- B. deadlines_list: one row per date that needs a decision (a contract's end this season, an option's last day, a
--    loan's end), from 60 days back onwards, with how many days are left and how urgent it is.
-- C. The review list gets a kind option_deadline: an open option whose last day is within 30 days or has passed.
-- D. review_decide_many: done / dismiss / accept on many findings in one transaction, with exactly the rights and the
--    effects of review_decide on each (the work on one finding lives in review_decide_one, which both call); the list is
--    rebuilt once at the end. accept is only for kinds that take no chosen value.
-- Safe to run again. Changes no decision a person took.

-- ───────────────────────── A. The clauses ─────────────────────────
create table if not exists public.contract_clauses (
  id uuid primary key default gen_random_uuid(),
  project_id uuid not null references public.projects(id) on delete cascade,
  contract_id uuid not null references public.contracts(id) on delete cascade,
  player_id uuid not null references public.players(id) on delete cascade,
  file_id uuid references public.files(id) on delete cascade,      -- the document it was read from (null: written by a person)
  kind text not null check (kind in ('option', 'minutes', 'sell_on', 'release', 'grant', 'bonus', 'benefit', 'loan', 'agent')),
  amount_agorot bigint,                      -- release sum, grant, loan fee
  pct numeric,                               -- minutes, sell-on
  deadline date,                             -- an option's last day
  starts_on date,                            -- a loan's first day
  ends_on date,                              -- a loan's last day
  counter_club text,                         -- the other club of a loan, when it is clear which side is ours
  direction text check (direction in ('in', 'out')),   -- a loan: in = loaned to us, out = loaned from us; null = cannot be told
  "by" text,                                 -- an option: club / player / both
  "text" text,                               -- the clause in the document's words, briefly
  data jsonb not null default '{}',          -- the rest of what was read (a loan's clubs, recall, option to buy; an option's yes/no)
  binding boolean not null default false,    -- the document is a contract signed by all who must sign (doc_binding)
  source text not null default 'document' check (source in ('document', 'manual')),
  status text not null default 'open' check (status in ('open', 'used', 'expired', 'dismissed')),
  note text,
  status_by uuid,
  status_at timestamptz,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create unique index if not exists contract_clauses_doc_key on public.contract_clauses (contract_id, file_id, kind) where source = 'document';
create index if not exists contract_clauses_project on public.contract_clauses (project_id, kind);
create index if not exists contract_clauses_file on public.contract_clauses (file_id) where file_id is not null;

-- Is this club name ours? Its words hold all the words of the project's name (or of a name in settings.club_names):
-- "מ.ס. הפועל חדרה" is ours, "מכבי חדרה" and "חדרה" alone are not. Null when no club is named.
create or replace function public.club_ours(p_project uuid, p_club text) returns boolean
language sql stable security definer set search_path = public, extensions as $$
  select case when public.name_key(p_club) = '' then null else exists (
    select 1 from public.projects pr
     cross join lateral (select pr.name n
                         union all
                         select jsonb_array_elements_text(case when jsonb_typeof(pr.settings->'club_names') = 'array' then pr.settings->'club_names' else '[]'::jsonb end)) x
     where pr.id = p_project and public.name_key(x.n) <> ''
       and string_to_array(public.name_key(p_club), ' ') @> string_to_array(public.name_key(x.n), ' ')) end
$$;

-- What the read files say, as clause rows. The contract is the one doc_apply_inner gives the file: of the seasons its
-- pay lines name (an unnamed season is the current one; a season the club does not have is left out; no line: the
-- current season), the current one first, else the latest. A file whose player has no such contract gives nothing.
create or replace function public.clauses_found(p_project uuid)
returns table (contract_id uuid, player_id uuid, file_id uuid, kind text, amount_agorot bigint, pct numeric, deadline date, starts_on date, ends_on date,
               counter_club text, direction text, "by" text, "text" text, data jsonb, binding boolean)
language sql stable security definer set search_path = public, extensions as $$
  with cur as (select id from public.seasons where project_id = p_project and is_current),
  src as (
    select f.id file_id, f.player_id, d.facts fx, public.doc_binding(f.id) binding,
           (select c.id from public.contracts c join public.seasons s on s.id = c.season_id
             where c.project_id = p_project and c.player_id = f.player_id
               and c.season_id = any (case when cardinality(t.ids) = 0 then array[(select id from cur)] else t.ids end)
             order by s.is_current desc, s.starts_on desc limit 1) contract_id
      from public.doc_reads d
      join public.files f on f.id = d.file_id
     cross join lateral (
       select coalesce(array_agg(distinct q.sid) filter (where q.sid is not null), '{}'::uuid[]) ids
         from (select case when nullif(trim(e->>'season'), '') is null then (select id from cur)
                           else (select s.id from public.seasons s where s.project_id = p_project and s.label = trim(e->>'season')) end sid
                 from jsonb_array_elements(case when jsonb_typeof(d.facts->'pay') = 'array' then d.facts->'pay' else '[]'::jsonb end) e
                where jsonb_typeof(e) = 'object') q) t
     where d.project_id = p_project and d.status = 'done' and f.removed_at is null and f.player_id is not null and jsonb_typeof(d.facts) = 'object'),
  parts as (
    select s.*,
           case when jsonb_typeof(s.fx->'option') = 'object' then s.fx->'option' else '{}'::jsonb end o,
           case when jsonb_typeof(s.fx->'minutes') = 'object' then s.fx->'minutes' else '{}'::jsonb end mi,
           case when jsonb_typeof(s.fx->'sell_on') = 'object' then s.fx->'sell_on' else '{}'::jsonb end so,
           case when jsonb_typeof(s.fx->'release') = 'object' then s.fx->'release' else '{}'::jsonb end re,
           case when jsonb_typeof(s.fx->'loan') = 'object' then s.fx->'loan' else '{}'::jsonb end lo
      from src s where s.contract_id is not null),
  txt as (   -- a free text of the facts: a string with something in it, else null
    select p.*,
           case when jsonb_typeof(p.fx->'bonuses') = 'string' then nullif(trim(p.fx->>'bonuses'), '') end bonuses,
           case when jsonb_typeof(p.fx->'benefits') = 'string' then nullif(trim(p.fx->>'benefits'), '') end benefits,
           case when jsonb_typeof(p.fx->'agent') = 'string' then nullif(trim(p.fx->>'agent'), '') end agent,
           case when jsonb_typeof(p.o->'text') = 'string' then nullif(trim(p.o->>'text'), '') end o_text,
           case when jsonb_typeof(p.mi->'text') = 'string' then nullif(trim(p.mi->>'text'), '') end mi_text,
           case when jsonb_typeof(p.so->'text') = 'string' then nullif(trim(p.so->>'text'), '') end so_text,
           case when jsonb_typeof(p.re->'text') = 'string' then nullif(trim(p.re->>'text'), '') end re_text,
           case when jsonb_typeof(p.lo->'from_club') = 'string' then nullif(trim(p.lo->>'from_club'), '') end lo_from,
           case when jsonb_typeof(p.lo->'to_club') = 'string' then nullif(trim(p.lo->>'to_club'), '') end lo_to,
           case when jsonb_typeof(p.lo->'recall') = 'string' then nullif(trim(p.lo->>'recall'), '') end lo_recall,
           case when jsonb_typeof(p.lo->'buy_option') = 'string' then nullif(trim(p.lo->>'buy_option'), '') end lo_buy,
           (public.loose_date(p.o->>'until')).d o_until, (public.loose_date(p.lo->>'from')).d lo_start, (public.loose_date(p.lo->>'to')).d lo_end,
           public.num_or_null(p.mi->>'pct') mi_pct, public.num_or_null(p.so->>'pct') so_pct,
           public.num_or_null(p.re->>'amount') re_amount, public.num_or_null(p.fx->>'grant') grant_amount, public.num_or_null(p.lo->>'fee') lo_fee
      from parts p),
  loan as (
    select x.*, public.club_ours(p_project, x.lo_from) from_ours, public.club_ours(p_project, x.lo_to) to_ours from txt x)
  select l.contract_id, l.player_id, l.file_id, k.kind, k.amount_agorot, k.pct, k.deadline, k.starts_on, k.ends_on, k.counter_club, k.direction, k.by_, k.text_, k.data, l.binding
    from loan l
   cross join lateral (values
     ('option', null::bigint, null::numeric, l.o_until, null::date, null::date, null::text, null::text,
        case when l.o->>'by' in ('club', 'player', 'both') then l.o->>'by' end, l.o_text,
        jsonb_build_object('exists', case when jsonb_typeof(l.o->'exists') = 'boolean' then l.o->'exists' end),
        (l.o->>'exists') = 'true' or l.o_text is not null or l.o_until is not null),
     ('minutes', null, l.mi_pct, null, null, null, null, null, null, l.mi_text, '{}'::jsonb, l.mi_pct is not null or l.mi_text is not null),
     ('sell_on', null, l.so_pct, null, null, null, null, null, null, l.so_text, '{}'::jsonb, l.so_pct is not null or l.so_text is not null),
     ('release', round(l.re_amount * 100)::bigint, null, null, null, null, null, null, null, l.re_text, '{}'::jsonb, l.re_amount is not null or l.re_text is not null),
     ('grant', round(l.grant_amount * 100)::bigint, null, null, null, null, null, null, null, null, '{}'::jsonb, coalesce(l.grant_amount, 0) > 0),
     ('bonus', null, null, null, null, null, null, null, null, l.bonuses, '{}'::jsonb, l.bonuses is not null),
     ('benefit', null, null, null, null, null, null, null, null, l.benefits, '{}'::jsonb, l.benefits is not null),
     ('agent', null, null, null, null, null, null, null, null, l.agent, '{}'::jsonb, l.agent is not null),
     ('loan', round(l.lo_fee * 100)::bigint, null, null, l.lo_start, l.lo_end,
        case when l.to_ours is true and l.from_ours is not true then l.lo_from when l.from_ours is true and l.to_ours is not true then l.lo_to end,
        case when l.to_ours is true and l.from_ours is not true then 'in' when l.from_ours is true and l.to_ours is not true then 'out' end,
        null, null,
        jsonb_build_object('from_club', l.lo_from, 'to_club', l.lo_to, 'recall', l.lo_recall, 'buy_option', l.lo_buy),
        l.lo_from is not null or l.lo_to is not null or l.lo_start is not null or l.lo_end is not null or l.lo_fee is not null)
   ) k(kind, amount_agorot, pct, deadline, starts_on, ends_on, counter_club, direction, by_, text_, data, has)
   where k.has
$$;

-- The 'document' rows again from what was read: new ones come, changed ones change, gone ones go. Status and note stay.
create or replace function public.clauses_build_inner(p_project uuid) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare v_gone int; v_set int;
begin
  if p_project is null then return null; end if;
  with f as materialized (select x.contract_id, x.file_id, x.kind from public.clauses_found(p_project) x)
  delete from public.contract_clauses c
   where c.project_id = p_project and c.source = 'document'
     and not exists (select 1 from f where f.contract_id = c.contract_id and f.file_id = c.file_id and f.kind = c.kind);
  get diagnostics v_gone = row_count;
  insert into public.contract_clauses (project_id, contract_id, player_id, file_id, kind, amount_agorot, pct, deadline, starts_on, ends_on,
                                       counter_club, direction, "by", "text", data, binding, source)
  select p_project, x.contract_id, x.player_id, x.file_id, x.kind, x.amount_agorot, x.pct, x.deadline, x.starts_on, x.ends_on,
         x.counter_club, x.direction, x.by, x.text, x.data, x.binding, 'document'
    from public.clauses_found(p_project) x
  on conflict (contract_id, file_id, kind) where source = 'document' do update set
    player_id = excluded.player_id, amount_agorot = excluded.amount_agorot, pct = excluded.pct, deadline = excluded.deadline,
    starts_on = excluded.starts_on, ends_on = excluded.ends_on, counter_club = excluded.counter_club, direction = excluded.direction,
    "by" = excluded."by", "text" = excluded."text", data = excluded.data, binding = excluded.binding, updated_at = now()
  where (contract_clauses.player_id, contract_clauses.amount_agorot, contract_clauses.pct, contract_clauses.deadline, contract_clauses.starts_on,
         contract_clauses.ends_on, contract_clauses.counter_club, contract_clauses.direction, contract_clauses."by", contract_clauses."text",
         contract_clauses.data, contract_clauses.binding)
        is distinct from
        (excluded.player_id, excluded.amount_agorot, excluded.pct, excluded.deadline, excluded.starts_on, excluded.ends_on, excluded.counter_club,
         excluded.direction, excluded."by", excluded."text", excluded.data, excluded.binding);
  get diagnostics v_set = row_count;
  return jsonb_build_object('set', v_set, 'gone', v_gone);
end $$;

-- the clauses, for those who may see contracts; with one contract's id, that contract's only.
-- days_left: to an option's last day or a loan's end (negative when passed), null when there is none
create or replace function public.clauses_list(p_contract uuid default null)
returns table (id uuid, contract_id uuid, season_label text, player_id uuid, player_name text, team_name text, file_id uuid, file_name text,
               kind text, amount_agorot bigint, pct numeric, deadline date, starts_on date, ends_on date, counter_club text, direction text,
               "by" text, "text" text, data jsonb, binding boolean, source text, status text, note text, status_at timestamptz, updated_at timestamptz,
               days_left int)
language sql stable security definer set search_path = public, extensions as $$
  select k.id, k.contract_id, s.label, k.player_id, p.full_name,
         (select t.name from public.team_players tp join public.teams t on t.id = tp.team_id join public.seasons ss on ss.id = tp.season_id
           where tp.player_id = k.player_id and ss.is_current order by t.sort limit 1),
         k.file_id, f.name, k.kind, k.amount_agorot, k.pct, k.deadline, k.starts_on, k.ends_on, k.counter_club, k.direction,
         k."by", k."text", k.data, k.binding, k.source, k.status, k.note, k.status_at, k.updated_at,
         (coalesce(k.deadline, k.ends_on) - current_date)::int
    from public.contract_clauses k
    join public.players p on p.id = k.player_id
    join public.contracts c on c.id = k.contract_id
    join public.seasons s on s.id = c.season_id
    left join public.files f on f.id = k.file_id
   where k.project_id = public.my_project() and public.can('contracts') and (p_contract is null or k.contract_id = p_contract)
   order by p.full_name, array_position(array['option','loan','release','sell_on','minutes','grant','bonus','benefit','agent'], k.kind), f.name nulls last, k.id
$$;

-- A person's word on a clause: open, used, expired or not relevant, with a note. Kept through every rebuild.
create or replace function public.clause_set_status(p_id uuid, p_status text, p_note text default null) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare v_proj uuid := public.my_project(); k public.contract_clauses;
begin
  if not public.can('contracts', 2) then raise exception 'err.not_allowed'; end if;
  if p_status is null or p_status not in ('open', 'used', 'expired', 'dismissed') then raise exception 'err.status_unknown'; end if;
  update public.contract_clauses set status = p_status, note = coalesce(nullif(trim(coalesce(p_note, '')), ''), note),
         status_by = auth.uid(), status_at = now(), updated_at = now()
   where id = p_id and project_id = v_proj returning * into k;
  if k.id is null then raise exception 'err.not_found'; end if;
  perform public.audit('clause.status', 'contract_clause', p_id::text, jsonb_build_object('kind', k.kind, 'status', p_status, 'note', p_note));
  perform public.review_after(v_proj);
  return jsonb_build_object('id', k.id, 'status', k.status);
end $$;

-- ───────────────────────── B. The dates that need a decision ─────────────────────────
-- contract_end: a contract of the current season ends (an active player, not released this season);
-- option: an open option's last day; loan_end: an open loan ends. From 60 days back on.
-- severity: overdue (passed), high (30 days or less), medium (90 or less), low (later).
create or replace function public.deadlines_list()
returns table (kind text, on_date date, days_left int, severity text, player_id uuid, player_name text, team_name text,
               contract_id uuid, file_id uuid, file_name text, clause_id uuid, data jsonb)
language sql stable security definer set search_path = public, extensions as $$
  with v as (select public.my_project() proj, (select s.id from public.seasons s where s.project_id = public.my_project() and s.is_current) season),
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
  select d.kind, d.on_date, (d.on_date - current_date)::int,
         case when d.on_date < current_date then 'overdue' when d.on_date - current_date <= 30 then 'high'
              when d.on_date - current_date <= 90 then 'medium' else 'low' end,
         d.player_id, p.full_name,
         (select t.name from public.team_players tp join public.teams t on t.id = tp.team_id join public.seasons s on s.id = tp.season_id
           where tp.player_id = d.player_id and s.is_current order by t.sort limit 1),
         d.contract_id, d.file_id, f.name, d.clause_id, d.data
    from d join public.players p on p.id = d.player_id left join public.files f on f.id = d.file_id
   where public.can('contracts') and d.on_date >= current_date - 60
   order by (d.on_date < current_date) desc, d.on_date, p.full_name, d.kind
$$;

-- ───────────────────────── C. The review list: an option's last day ─────────────────────────
create or replace function public.review_area(p_kind text) returns text language sql immutable set search_path = public, extensions as $$
  select case
    when p_kind in ('paid_no_contract', 'payment_overdue', 'payment_differs') then 'payments'
    when p_kind in ('folder_unmatched', 'sheets_differ', 'sheet_vs_doc', 'doc_differs', 'doc_fill', 'doc_failed', 'doc_minor_unsigned',
                    'signed_no_file', 'needs_contract', 'contract_ending', 'option_deadline') then 'contracts'
    else 'players' end
$$;

-- review_build_inner of 020000, with two additions: the clauses are rebuilt first (so they follow every reading, load
-- and decision, exactly as the list does), and the kind option_deadline.
create or replace function public.review_build_inner(p_project uuid) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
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
     where c.project_id = p_project and c.season_id = v_season and c.ends_on is not null and c.ends_on <= current_date + 90 and p.is_active
       and not exists (select 1 from public.team_players tp where tp.player_id = c.player_id and tp.season_id = v_season and tp.status = 'released')
    union all
    -- an open option whose last day is within 30 days or has passed (high from 14 days on)
    select 'option_deadline', 'option_deadline:' || k.id || ':' || k.deadline,
           case when k.deadline <= current_date + 14 then 'high' else 'medium' end,
           k.player_id, k.contract_id, k.file_id,
           jsonb_build_object('deadline', k.deadline, 'by', k."by", 'text', k."text", 'binding', k.binding, 'clause_id', k.id)
      from public.contract_clauses k
     where k.project_id = p_project and k.kind = 'option' and k.status = 'open' and k.deadline is not null and k.deadline <= current_date + 30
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

-- ───────────────────────── D. Deciding: one finding, and many ─────────────────────────
-- The work on one finding: the rights, what accept does, the status, the audit line. It does not rebuild the list;
-- its callers rebuild it once. Never called from a screen.
create or replace function public.review_decide_one(p_id uuid, p_action text, p_value text, p_note text) returns text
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
  return v_status;
end $$;

-- A person's decision on a finding (as in 040000): the work through review_decide_one, then the list once.
create or replace function public.review_decide(p_id uuid, p_action text, p_value text default null, p_note text default null) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare v_proj uuid := public.my_project();
begin
  if not public.can('review', 2) then raise exception 'err.not_allowed'; end if;
  perform set_config('app.review_hold', 'on', true);
  perform public.review_decide_one(p_id, p_action, p_value, p_note);
  perform set_config('app.review_hold', 'off', true);
  perform public.review_build_inner(v_proj);
  return jsonb_build_object('id', p_id, 'status', (select status from public.review_items where id = p_id));
end $$;

-- Many findings at once: all of them or none. accept only on kinds that take no chosen value (a document's value, a
-- name), and never two different values for one field of one contract. Returns how many were decided.
create or replace function public.review_decide_many(p_ids uuid[], p_action text, p_note text default null) returns int
language plpgsql security definer set search_path = public, extensions as $$
declare v_proj uuid := public.my_project(); v_id uuid; v_n int := 0;
begin
  if not public.can('review', 2) then raise exception 'err.not_allowed'; end if;
  if p_action is null or p_action not in ('accept', 'done', 'dismiss') then raise exception 'err.action_unknown'; end if;
  if coalesce(cardinality(p_ids), 0) = 0 then return 0; end if;
  if cardinality(p_ids) > 1000 then raise exception 'err.too_many'; end if;
  if exists (select 1 from unnest(p_ids) x where x is null or not exists (select 1 from public.review_items i where i.id = x and i.project_id = v_proj)) then
    raise exception 'err.not_found';
  end if;
  if p_action = 'accept' then
    if exists (select 1 from public.review_items i where i.id = any (p_ids) and i.kind not in ('doc_fill', 'doc_differs', 'name_check')) then
      raise exception 'err.bulk_accept_kind';
    end if;
    if exists (select 1 from public.review_items i where i.id = any (p_ids) and i.kind in ('doc_fill', 'doc_differs')
                group by i.contract_id, i.data->>'field' having count(distinct i.data->>'norm') > 1) then
      raise exception 'err.bulk_conflict';
    end if;
  end if;
  perform set_config('app.review_hold', 'on', true);
  for v_id in select distinct x from unnest(p_ids) x order by 1 loop
    perform public.review_decide_one(v_id, p_action, null, p_note);
    v_n := v_n + 1;
  end loop;
  perform set_config('app.review_hold', 'off', true);
  perform public.review_build_inner(v_proj);
  return v_n;
end $$;

-- ───────────────────────── Rights ─────────────────────────
-- inner helpers: called by the functions above, never from a screen
revoke execute on function public.club_ours(uuid,text), public.clauses_found(uuid), public.clauses_build_inner(uuid),
  public.review_decide_one(uuid,text,text,text) from public, anon, authenticated;
grant execute on function public.club_ours(uuid,text), public.clauses_found(uuid), public.clauses_build_inner(uuid),
  public.review_decide_one(uuid,text,text,text) to service_role;
-- the screens
revoke execute on function public.clauses_list(uuid), public.clause_set_status(uuid,text,text), public.deadlines_list(),
  public.review_decide_many(uuid[],text,text) from public, anon;
grant execute on function public.clauses_list(uuid), public.clause_set_status(uuid,text,text), public.deadlines_list(),
  public.review_decide_many(uuid[],text,text) to authenticated, service_role;

-- ───────────────────────── Row level security ─────────────────────────
alter table public.contract_clauses enable row level security;
drop policy if exists contract_clauses_read on public.contract_clauses;
create policy contract_clauses_read on public.contract_clauses for select to authenticated
  using (project_id = (select public.my_project()) and (select public.can('contracts')));
-- writes only through the functions above
revoke insert, update, delete on public.contract_clauses from authenticated;
grant select on public.contract_clauses to authenticated;

comment on table public.contract_clauses is 'The clauses a contract file names (option, minutes, sell-on, release, grant, bonuses, benefits, loan, agent), with a person''s status';

-- what is already read gives its clauses now (review_build_inner rebuilds the clauses first)
do $$ declare r record; begin
  for r in select id from public.projects loop
    perform public.review_build_inner(r.id);
  end loop;
end $$;

select public.lock_api();
