-- Hadera Next · stage 9b · reports (Excel and PDF)
-- Seven reports, each one function that returns the whole report as one JSON document: a head (club, report, filters,
-- who asks, when, the file name), the rows and the totals. Rows AND totals are worked out here, from the same functions
-- the screens read (contracts_list, payments_table, deadlines_list, squad_list, review_list), never summed in the
-- browser. So a report shows exactly what the person may see on the matching screen, with the screen's own rules
-- for rights and team scope, and nothing a screen does not show: no identity numbers, no parents, no addresses, no phones.
--   report_contracts      חוזים לפי קבוצה                (contracts_list)
--   report_pay_schedule   לוח תשלומים חודשי              (payments_table)
--   report_paid_vs_due    שולם מול מגיע                  (payments_table)
--   report_liabilities    התחייבויות לעונה ותחזית        (payments_table, this season and the next ones)
--   report_deadlines      אופציות ומועדים                (deadlines_list)
--   report_missing        שחקנים בלי חוזה ומסמכים חסרים  (squad_list, contracts_list, the read documents)
--   report_review         פריטים פתוחים לבדיקה           (review_list)
-- report_run(report, filters) runs one of them by name (the screen's preview); report_export(report, format, filters)
-- runs it and writes one line to the audit log: who, which report, which filters and format. Never the data.
-- Money in agorot, dates as yyyy-mm-dd; the browser only lays them out.
-- Safe to run again. Changes no data.

-- ───────────────────────── The catalogue and the rules every report shares ─────────────────────────
create or replace function public.report_title(p_report text) returns text
language sql immutable set search_path = public, extensions as $$
  select case p_report
    when 'contracts' then 'חוזים לפי קבוצה'
    when 'pay_schedule' then 'לוח תשלומים חודשי'
    when 'paid_vs_due' then 'שולם מול מגיע'
    when 'liabilities' then 'התחייבויות לעונה ותחזית'
    when 'deadlines' then 'אופציות ומועדים'
    when 'missing' then 'שחקנים בלי חוזה ומסמכים חסרים'
    when 'review' then 'פריטים פתוחים לבדיקה' end
$$;

-- A report needs the area "reports" and the area of the screen it comes from.
create or replace function public.report_allowed(p_report text) returns boolean
language sql stable security definer set search_path = public, extensions as $$
  select public.can('reports') and case
    when p_report = 'contracts' then public.can('contracts')
    when p_report in ('pay_schedule', 'paid_vs_due', 'liabilities') then public.can('payments')
    when p_report = 'deadlines' then public.can('contracts')
    when p_report = 'missing' then public.can('contracts') and public.can('players')
    when p_report = 'review' then public.can('review')
    else false end
$$;

create or replace function public.report_check(p_report text) returns void
language plpgsql stable security definer set search_path = public, extensions as $$
begin
  if public.report_title(p_report) is null then raise exception 'err.report_unknown'; end if;
  if auth.uid() is null or not public.report_allowed(p_report) then raise exception 'err.not_allowed'; end if;
end $$;

-- The season a report is about: the one asked for (of this club), else the current one.
create or replace function public.report_season(p_season uuid) returns uuid
language plpgsql stable security definer set search_path = public, extensions as $$
declare v uuid;
begin
  if p_season is null then
    select id into v from public.seasons where project_id = public.my_project() and is_current;
  else
    select id into v from public.seasons where id = p_season and project_id = public.my_project();
    if v is null then raise exception 'err.not_found'; end if;
  end if;
  return v;
end $$;

-- The team a report is about: one of this club's (its name), or none for all teams.
create or replace function public.report_team(p_team uuid) returns text
language plpgsql stable security definer set search_path = public, extensions as $$
declare v text;
begin
  if p_team is null then return null; end if;
  select name into v from public.teams where id = p_team and project_id = public.my_project();
  if v is null then raise exception 'err.not_found'; end if;
  return v;
end $$;

-- The head of every report: what it is, for which filters, who asked and when, and the file name, cleaned by the one
-- rule of safe_file_name: "הפועל חדרה - <report> - <team or כל הקבוצות> - <yyyy-mm-dd>" (the ending is added by the browser).
create or replace function public.report_head(p_report text, p_season uuid, p_team uuid, p_filters jsonb) returns jsonb
language plpgsql stable security definer set search_path = public, extensions as $$
declare v_proj uuid := public.my_project(); v_tz text; v_club text; v_team text := public.report_team(p_team); v_today date;
begin
  select coalesce(timezone, 'Asia/Jerusalem'), name into v_tz, v_club from public.projects where id = v_proj;
  v_today := (now() at time zone v_tz)::date;
  return jsonb_build_object(
    'report', p_report, 'title', public.report_title(p_report), 'club', v_club,
    'season_id', p_season, 'season', (select label from public.seasons where id = p_season),
    'team_id', p_team, 'team', v_team,
    'filters', coalesce(p_filters, '{}'::jsonb),
    'generated_at', now(), 'today', v_today,
    'by', (select coalesce(nullif(trim(full_name), ''), username) from public.profiles where id = auth.uid()),
    'file_name', public.safe_file_name(v_club || ' - ' || public.report_title(p_report) || ' - ' || coalesce(v_team, 'כל הקבוצות') || ' - ' || to_char(v_today, 'YYYY-MM-DD')));
end $$;

-- ───────────────────────── 1. חוזים לפי קבוצה ─────────────────────────
-- One row per contract of the season as on the contracts screen; totals per team (in the teams' order) and overall.
create or replace function public.report_contracts(p_season uuid default null, p_team uuid default null) returns jsonb
language plpgsql stable security definer set search_path = public, extensions as $$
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
    'totals', (select jsonb_build_object('contracts', count(*), 'monthly_agorot', coalesce(sum(r.monthly_agorot), 0),
              'season_total_agorot', coalesce(sum(r.season_total_agorot), 0), 'signed', count(*) filter (where r.signed),
              'with_file', count(*) filter (where r.documents > 0)) from r))
    into v;
  return jsonb_build_object('head', v_head) || v;
end $$;

-- ───────────────────────── The pay cells of a season, as the payments screen has them ─────────────────────────
-- One row per player and month of payments_table (with its rights and team scope), the team as the screen shows it,
-- within an optional range of months. Internal: the three pay reports read it.
create or replace function public.report_pay_cells(p_season uuid, p_team text, p_from date, p_to date)
returns table (player_id uuid, full_name text, team_name text, n bigint, monthly_agorot bigint, month date, due bigint, due_on date, paid bigint)
language sql stable security definer set search_path = public, extensions as $$
  select x.player_id, x.full_name, x.team_name, x.ordinality, x.monthly_agorot, (m->>'month')::date, coalesce((m->>'due')::bigint, 0),
         (m->>'due_on')::date, coalesce((m->>'paid')::bigint, 0)
    from public.payments_table(p_season) with ordinality x
   cross join lateral jsonb_array_elements(x.months) m
   where (p_team is null or x.team_name = p_team)
     and (m->>'month')::date between coalesce(p_from, '-infinity'::date) and coalesce(p_to, 'infinity'::date)
$$;

-- the order of the teams on every report: as the club sorts them; players with no team last
create or replace function public.report_team_sort(p_team text) returns int
language sql stable security definer set search_path = public, extensions as $$
  select coalesce((select sort from public.teams where project_id = public.my_project() and name = p_team), 100000)
$$;

-- ───────────────────────── 2. לוח תשלומים חודשי ─────────────────────────
-- Per player, what the contract makes due in each month (by the month the pay is for); totals per month, per team and overall.
create or replace function public.report_pay_schedule(p_season uuid default null, p_team uuid default null, p_from date default null, p_to date default null) returns jsonb
language plpgsql stable security definer set search_path = public, extensions as $$
declare v_season uuid; v_head jsonb; v jsonb; v_team text; v_from date := date_trunc('month', p_from)::date; v_to date := date_trunc('month', p_to)::date;
begin
  perform public.report_check('pay_schedule');
  if v_from > v_to then raise exception 'err.value_invalid'; end if;
  v_season := public.report_season(p_season);
  v_team := public.report_team(p_team);
  v_head := public.report_head('pay_schedule', v_season, p_team, jsonb_build_object('season', v_season, 'team', p_team, 'from', v_from, 'to', v_to));
  with c as (select * from public.report_pay_cells(v_season, v_team, v_from, v_to) where due > 0),
  pl as (select player_id, full_name, team_name, n, jsonb_object_agg(month, due) cells, sum(due) total from c group by player_id, full_name, team_name, n),
  tmm as (select team_name, month, sum(due) due from c group by team_name, month),
  tm as (select team_name, public.report_team_sort(team_name) s, jsonb_object_agg(month, due) cells, sum(due) total from tmm group by team_name),
  mo as (select month, sum(due) due from c group by month)
  select jsonb_build_object(
    'months', coalesce((select jsonb_agg(month order by month) from mo), '[]'::jsonb),
    'rows', coalesce((select jsonb_agg(jsonb_build_object('player', full_name, 'team', team_name, 'cells', cells, 'total', total) order by n) from pl), '[]'::jsonb),
    'teams', coalesce((select jsonb_agg(jsonb_build_object('team', team_name, 'cells', cells, 'total', total) order by s, team_name) from tm), '[]'::jsonb),
    'totals', jsonb_build_object('cells', coalesce((select jsonb_object_agg(month, due) from mo), '{}'::jsonb),
                                 'total', coalesce((select sum(due) from c), 0), 'players', (select count(*) from pl)))
    into v;
  return jsonb_build_object('head', v_head) || v;
end $$;

-- ───────────────────────── 3. שולם מול מגיע ─────────────────────────
-- Per player: due to this day, paid, balance (due to date − paid; positive = the club still owes) and about how many
-- months behind (balance ÷ monthly sum, rounded up, as on the review list). Without a range of months the figures are
-- exactly the payments screen's; with one, only the months in it count.
create or replace function public.report_paid_vs_due(p_season uuid default null, p_team uuid default null, p_from date default null, p_to date default null) returns jsonb
language plpgsql stable security definer set search_path = public, extensions as $$
declare v_season uuid; v_head jsonb; v jsonb; v_team text; v_from date := date_trunc('month', p_from)::date; v_to date := date_trunc('month', p_to)::date;
begin
  perform public.report_check('paid_vs_due');
  if v_from > v_to then raise exception 'err.value_invalid'; end if;
  v_season := public.report_season(p_season);
  v_team := public.report_team(p_team);
  v_head := public.report_head('paid_vs_due', v_season, p_team, jsonb_build_object('season', v_season, 'team', p_team, 'from', v_from, 'to', v_to));
  with c as (select * from public.report_pay_cells(v_season, v_team, v_from, v_to)),
  pl as (
    select player_id, full_name, team_name, n, max(monthly_agorot) monthly, sum(due)::bigint season_due,
           coalesce(sum(due) filter (where due_on <= current_date), 0)::bigint due_td, sum(paid)::bigint paid
      from c group by player_id, full_name, team_name, n),
  b as (
    select pl.*, due_td - paid balance,
           case when due_td - paid > 0 and coalesce(monthly, 0) > 0 then ceil((due_td - paid)::numeric / monthly)::int else 0 end behind
      from pl where season_due <> 0 or paid <> 0 or due_td <> 0),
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
end $$;

-- ───────────────────────── 4. התחייבויות לעונה ותחזית ─────────────────────────
-- Per team and month: what the contracts make due (commitment), what was paid and what is still open. Open follows each
-- player's balance exactly as the forecast screen does: all of a player's payments settle his months oldest first, so
-- the open sums add up to the season's remaining commitment (due for the season − paid, per player, never below 0).
-- Then the next seasons, when contracts of several seasons give them: per team what is due in each later season.
create or replace function public.report_liabilities(p_season uuid default null, p_team uuid default null) returns jsonb
language plpgsql stable security definer set search_path = public, extensions as $$
declare v_season uuid; v_head jsonb; v jsonb; v_team text; v_start date; v_today date;
begin
  perform public.report_check('liabilities');
  v_season := public.report_season(p_season);
  v_team := public.report_team(p_team);
  v_head := public.report_head('liabilities', v_season, p_team, jsonb_build_object('season', v_season, 'team', p_team));
  v_today := (v_head->>'today')::date;
  select starts_on into v_start from public.seasons where id = v_season;
  with c as (select * from public.report_pay_cells(v_season, v_team, null, null)),
  pool as (select player_id, sum(paid) pool from c group by player_id),
  st as (
    select c.*, c.due - least(c.due, greatest(0, p.pool - coalesce(sum(c.due) over (partition by c.player_id order by c.month rows between unbounded preceding and 1 preceding), 0)))::bigint open
      from c join pool p using (player_id)),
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
end $$;

-- ───────────────────────── 5. אופציות ומועדים ─────────────────────────
-- The dates that need a decision, as on the deadlines screen (from 60 days back on). The file's name only for those
-- who may see documents.
create or replace function public.report_deadlines(p_team uuid default null) returns jsonb
language plpgsql stable security definer set search_path = public, extensions as $$
declare v_head jsonb; v jsonb; v_team text; v_docs boolean := public.can('documents');
begin
  perform public.report_check('deadlines');
  v_team := public.report_team(p_team);
  v_head := public.report_head('deadlines', null, p_team, jsonb_build_object('team', p_team));
  with d as (select x.* from public.deadlines_list() with ordinality x where v_team is null or x.team_name = v_team)
  select jsonb_build_object(
    'rows', coalesce((select jsonb_agg(jsonb_build_object('kind', d.kind, 'on_date', d.on_date, 'days_left', d.days_left, 'severity', d.severity,
              'player', d.player_name, 'team', d.team_name, 'by', d.data->>'by', 'text', d.data->>'text', 'direction', d.data->>'direction',
              'counter_club', d.data->>'counter_club', 'ends_approx', (d.data->>'ends_approx')::boolean, 'binding', (d.data->>'binding')::boolean,
              'file_name', case when v_docs then d.file_name end) order by d.ordinality) from d), '[]'::jsonb),
    'totals', jsonb_build_object('count', (select count(*) from d),
      'by_severity', jsonb_build_object('overdue', (select count(*) from d where severity = 'overdue'), 'high', (select count(*) from d where severity = 'high'),
                                        'medium', (select count(*) from d where severity = 'medium'), 'low', (select count(*) from d where severity = 'low')),
      'by_kind', jsonb_build_object('contract_end', (select count(*) from d where kind = 'contract_end'), 'option', (select count(*) from d where kind = 'option'),
                                    'loan_end', (select count(*) from d where kind = 'loan_end'))))
    into v;
  return jsonb_build_object('head', v_head) || v;
end $$;

-- ───────────────────────── 6. שחקנים בלי חוזה ומסמכים חסרים ─────────────────────────
-- Three lists, by the rules of the review list:
--   no_contract     a player in a squad of the season (not released) who has no contract that season;
--   signed_no_file  a contract marked signed (or "has a contract" in a sheet) and no contract file at all;
--   minor_unsigned  a read document of a minor where the parents did not sign.
-- A finding a person already decided on the review list (done / not relevant) is not listed again.
create or replace function public.report_missing(p_season uuid default null, p_team uuid default null) returns jsonb
language plpgsql stable security definer set search_path = public, extensions as $$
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
     where r.project_id = v_proj and r.status = 'done' and f.removed_at is null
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
end $$;

-- ───────────────────────── 7. פריטים פתוחים לבדיקה ─────────────────────────
-- The open findings of the review list the person may see, by severity and kind, with only the details a line needs.
create or replace function public.report_review(p_team uuid default null) returns jsonb
language plpgsql stable security definer set search_path = public, extensions as $$
declare v_head jsonb; v jsonb; v_team text; v_docs boolean := public.can('documents');
begin
  perform public.report_check('review');
  v_team := public.report_team(p_team);
  v_head := public.report_head('review', null, p_team, jsonb_build_object('team', p_team));
  with i as (select x.* from public.review_list() with ordinality x where x.status = 'open' and (v_team is null or x.team_name = v_team))
  select jsonb_build_object(
    'rows', coalesce((select jsonb_agg(jsonb_build_object('kind', i.kind, 'severity', i.severity, 'player', i.player_name, 'team', i.team_name,
              'file_name', case when v_docs then i.file_name end, 'first_seen', i.first_seen, 'last_seen', i.last_seen,
              'data', coalesce((select jsonb_object_agg(e.key, e.value) from jsonb_each(i.data) e
                                 where e.key in ('field', 'value', 'norm', 'shown', 'values', 'month', 'balance_agorot', 'months_behind', 'due_to_date_agorot', 'paid_agorot',
                                                 'months', 'ends_on', 'ends_approx', 'deadline', 'by', 'folder', 'player_folder', 'files', 'sheet_agorot', 'manual_agorot',
                                                 'doc_kind', 'error', 'name', 'decided_by', 'binding', 'confidence')), '{}'::jsonb))
              order by case i.severity when 'high' then 0 when 'medium' then 1 else 2 end, i.kind, i.ordinality) from i), '[]'::jsonb),
    'totals', jsonb_build_object('total', (select count(*) from i),
      'by_kind', coalesce((select jsonb_object_agg(kind, n) from (select kind, count(*) n from i group by kind) a), '{}'::jsonb),
      'by_severity', coalesce((select jsonb_object_agg(severity, n) from (select severity, count(*) n from i group by severity) b), '{}'::jsonb)))
    into v;
  return jsonb_build_object('head', v_head) || v;
end $$;

-- ───────────────────────── One report by name, and its export ─────────────────────────
-- filters: {"season": uuid, "team": uuid, "from": "yyyy-mm-01", "to": "yyyy-mm-01"}; what a report does not take is ignored.
create or replace function public.report_run(p_report text, p_filters jsonb default '{}'::jsonb) returns jsonb
language plpgsql stable security definer set search_path = public, extensions as $$
declare f jsonb := coalesce(p_filters, '{}'::jsonb); v_season uuid; v_team uuid; v_from date; v_to date;
begin
  if jsonb_typeof(f) <> 'object' then raise exception 'err.value_invalid'; end if;
  perform public.report_check(p_report);
  begin
    v_season := nullif(f->>'season', '')::uuid; v_team := nullif(f->>'team', '')::uuid;
    v_from := nullif(f->>'from', '')::date; v_to := nullif(f->>'to', '')::date;
  exception when invalid_text_representation or invalid_datetime_format or datetime_field_overflow then
    raise exception 'err.value_invalid';
  end;
  return case p_report
    when 'contracts' then public.report_contracts(v_season, v_team)
    when 'pay_schedule' then public.report_pay_schedule(v_season, v_team, v_from, v_to)
    when 'paid_vs_due' then public.report_paid_vs_due(v_season, v_team, v_from, v_to)
    when 'liabilities' then public.report_liabilities(v_season, v_team)
    when 'deadlines' then public.report_deadlines(v_team)
    when 'missing' then public.report_missing(v_season, v_team)
    when 'review' then public.report_review(v_team) end;
end $$;

-- The export: the report as it is now (never a copy kept in the browser), and one line in the audit log with who,
-- which report, which format and which filters. The data itself is not written anywhere.
create or replace function public.report_export(p_report text, p_format text, p_filters jsonb default '{}'::jsonb) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare v jsonb;
begin
  if p_format is null or p_format not in ('xlsx', 'pdf') then raise exception 'err.value_invalid'; end if;
  v := public.report_run(p_report, p_filters);
  perform public.audit('report.export', 'report', p_report, jsonb_build_object('format', p_format, 'filters', v->'head'->'filters'));
  return v;
end $$;

-- ───────────────────────── Rights ─────────────────────────
-- the inner helpers: only the report functions call them
revoke execute on function public.report_title(text), public.report_allowed(text), public.report_check(text), public.report_season(uuid), public.report_team(uuid),
  public.report_head(text,uuid,uuid,jsonb), public.report_pay_cells(uuid,text,date,date), public.report_team_sort(text)
  from public, anon, authenticated;
-- the reports themselves: signed-in users (each checks its own rights)
revoke execute on function public.report_contracts(uuid,uuid), public.report_pay_schedule(uuid,uuid,date,date), public.report_paid_vs_due(uuid,uuid,date,date),
  public.report_liabilities(uuid,uuid), public.report_deadlines(uuid), public.report_missing(uuid,uuid), public.report_review(uuid),
  public.report_run(text,jsonb), public.report_export(text,text,jsonb) from public, anon;
grant execute on function public.report_contracts(uuid,uuid), public.report_pay_schedule(uuid,uuid,date,date), public.report_paid_vs_due(uuid,uuid,date,date),
  public.report_liabilities(uuid,uuid), public.report_deadlines(uuid), public.report_missing(uuid,uuid), public.report_review(uuid),
  public.report_run(text,jsonb), public.report_export(text,text,jsonb) to authenticated;

select public.lock_api();
