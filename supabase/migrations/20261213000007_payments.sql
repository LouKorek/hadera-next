-- Hadera Next · 0007 · payments: what the contract says is owed each month, what was paid, and what is still open
-- Owed: worked out from the contract itself (monthly sum × number of months, from the first pay month of the season; due on
-- the 9th of the month after). Paid: the months the club marks in its pay sheet, and payments a person records here.
-- One value per month: when a person recorded a payment for a month, that is the month's truth and the sheet's figure
-- for the same month is only shown beside it. Seen by those who may see payments; recorded by those who may edit them.
-- Safe to run again.

create table if not exists public.payments (
  id uuid primary key default gen_random_uuid(),
  project_id uuid not null references public.projects(id) on delete cascade,
  player_id uuid not null references public.players(id) on delete cascade,
  season_id uuid not null references public.seasons(id) on delete cascade,
  month date not null,                               -- the month the payment is for, as its first day
  amount_agorot bigint not null check (amount_agorot >= 0),
  paid_on date,
  source text not null default 'manual',
  note text,
  created_by uuid default auth.uid(),
  created_at timestamptz not null default now()
);
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'payments_source_ok') then
    alter table public.payments add constraint payments_source_ok check (source in ('sheet', 'manual'));
  end if;
  if not exists (select 1 from pg_constraint where conname = 'payments_month_first') then
    alter table public.payments add constraint payments_month_first check (extract(day from month) = 1);
  end if;
end $$;
create unique index if not exists payments_one_sheet_row on public.payments (player_id, month) where source = 'sheet';
create index if not exists payments_season on public.payments (project_id, season_id, player_id);

-- The sheet's marks → payments. Run after every load; replaces the sheet's rows of the season, never a person's.
create or replace function public.payments_from_sheets_inner(p_project uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_season uuid; v_from date; v_to date; v_n int;
begin
  select id, starts_on, ends_on into v_season, v_from, v_to from public.seasons where project_id = p_project and is_current;
  if v_season is null then return jsonb_build_object('payments', 0); end if;
  delete from public.payments where project_id = p_project and season_id = v_season and source = 'sheet';
  insert into public.payments (project_id, player_id, season_id, month, amount_agorot, source, created_by)
  select p_project, x.player_id, v_season, x.m, x.agorot, 'sheet', null from (
    select distinct on (sr.player_id, to_date(e.k || '-01', 'YYYY-MM-DD'))
           sr.player_id, to_date(e.k || '-01', 'YYYY-MM-DD') m, round(public.num_or_null(e.v) * 100)::bigint agorot
      from public.sheet_rows sr, jsonb_each_text(sr.data->'paid') e(k, v)
     where sr.project_id = p_project and sr.kind = 'player_pay' and sr.player_id is not null
       and e.k ~ '^\d{4}-(0[1-9]|1[0-2])$' and public.num_or_null(e.v) is not null and public.num_or_null(e.v) > 0
     order by sr.player_id, to_date(e.k || '-01', 'YYYY-MM-DD'), sr.read_at desc) x
   where x.m between date_trunc('month', v_from)::date and v_to;
  get diagnostics v_n = row_count;
  return jsonb_build_object('payments', v_n);
end $$;
revoke execute on function public.payments_from_sheets_inner(uuid) from public, anon, authenticated;

create or replace function public.payments_build() returns jsonb language plpgsql security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'err.admin_only'; end if;
  return public.payments_from_sheets_inner(public.my_project());
end $$;
grant execute on function public.payments_build() to authenticated;

-- The months a contract pays, with the sum owed in each and the day it falls due.
create or replace function public.contract_months(p_season_start date, p_starts_on date, p_monthly bigint, p_months numeric)
returns table (month date, due_agorot bigint, due_on date) language sql immutable as $$
  select m::date, case when i = ceil(p_months)::int and p_months <> floor(p_months) then round(p_monthly * (p_months - floor(p_months)))::bigint else p_monthly end,
         (m + interval '1 month' + interval '8 days')::date
    from (select greatest(date_trunc('month', p_season_start) + interval '1 month', date_trunc('month', coalesce(p_starts_on, p_season_start))) as first) f,
         generate_series(1, greatest(ceil(coalesce(p_months, 0))::int, 0)) i,
         lateral (select f.first + make_interval(months => i - 1) as m) g
   where coalesce(p_monthly, 0) > 0
$$;

-- One row per player who is owed or was paid in the season, with every month of his.
create or replace function public.payments_table(p_season uuid)
returns table (player_id uuid, full_name text, last_name text, team_name text, contract_id uuid, monthly_agorot bigint, pay_months numeric,
               season_due_agorot bigint, due_to_date_agorot bigint, paid_agorot bigint, months jsonb)
language sql stable security definer set search_path = public as $$
  with s as (select id, starts_on, ends_on from public.seasons where id = p_season and project_id = public.my_project()),
  c as (select c.id, c.player_id, c.monthly_agorot, c.pay_months, c.starts_on from public.contracts c, s where c.season_id = s.id and c.project_id = public.my_project()),
  due as (select c.player_id, m.month, m.due_agorot, m.due_on from c, s, lateral public.contract_months(s.starts_on, c.starts_on, c.monthly_agorot, c.pay_months) m),
  paid as (
    select p.player_id, p.month,
           coalesce(sum(p.amount_agorot) filter (where p.source = 'manual'), max(p.amount_agorot) filter (where p.source = 'sheet'))::bigint as paid_agorot,
           max(p.amount_agorot) filter (where p.source = 'sheet') as sheet_agorot,
           (sum(p.amount_agorot) filter (where p.source = 'manual'))::bigint as manual_agorot,
           coalesce(jsonb_agg(jsonb_build_object('id', p.id, 'amount', p.amount_agorot, 'paid_on', p.paid_on, 'note', p.note) order by p.created_at) filter (where p.source = 'manual'), '[]') as manual_rows
      from public.payments p, s where p.season_id = s.id and p.project_id = public.my_project() group by 1, 2),
  cell as (
    select coalesce(d.player_id, pd.player_id) as player_id, coalesce(d.month, pd.month) as month, d.due_agorot, d.due_on, pd.paid_agorot, pd.sheet_agorot, pd.manual_agorot, pd.manual_rows
      from due d full join paid pd on pd.player_id = d.player_id and pd.month = d.month)
  select p.id, p.full_name, p.last_name,
         (select t.name from public.team_players tp join public.teams t on t.id = tp.team_id where tp.player_id = p.id and tp.season_id = p_season order by t.sort limit 1),
         (select c.id from c where c.player_id = p.id limit 1), (select c.monthly_agorot from c where c.player_id = p.id limit 1), (select c.pay_months from c where c.player_id = p.id limit 1),
         coalesce(sum(x.due_agorot), 0)::bigint, coalesce(sum(x.due_agorot) filter (where x.due_on <= current_date), 0)::bigint, coalesce(sum(x.paid_agorot), 0)::bigint,
         jsonb_agg(jsonb_build_object('month', x.month, 'due', x.due_agorot, 'due_on', x.due_on, 'paid', x.paid_agorot, 'sheet', x.sheet_agorot, 'manual', x.manual_agorot, 'rows', coalesce(x.manual_rows, '[]')) order by x.month)
    from cell x join public.players p on p.id = x.player_id
   where public.can('payments') and (public.all_teams_mine() or exists (select 1 from public.team_players tp where tp.player_id = p.id and tp.season_id = p_season and tp.team_id = any (public.my_team_ids())))
   group by p.id, p.full_name, p.last_name
   order by coalesce(p.last_name, p.full_name), p.first_name
$$;
grant execute on function public.payments_table(uuid) to authenticated;

create or replace function public.payment_add(p_player uuid, p_month date, p_amount_agorot bigint, p_paid_on date default null, p_note text default null) returns uuid
language plpgsql security definer set search_path = public as $$
declare v_proj uuid := public.my_project(); v_season uuid; v_id uuid; v_m date := date_trunc('month', p_month)::date;
begin
  if not public.can('payments', 2) then raise exception 'err.not_allowed'; end if;
  if p_amount_agorot is null or p_amount_agorot < 0 then raise exception 'err.amount_invalid'; end if;
  if not exists (select 1 from public.players where id = p_player and project_id = v_proj) then raise exception 'err.not_found'; end if;
  select id into v_season from public.seasons where project_id = v_proj and v_m between date_trunc('month', starts_on)::date and ends_on order by starts_on desc limit 1;
  if v_season is null then raise exception 'err.month_outside_season'; end if;
  insert into public.payments (project_id, player_id, season_id, month, amount_agorot, paid_on, source, note)
  values (v_proj, p_player, v_season, v_m, p_amount_agorot, p_paid_on, 'manual', nullif(trim(coalesce(p_note, '')), '')) returning id into v_id;
  return v_id;
end $$;

create or replace function public.payment_delete(p_id uuid) returns void language plpgsql security definer set search_path = public as $$
begin
  if not public.can('payments', 2) then raise exception 'err.not_allowed'; end if;
  delete from public.payments where id = p_id and project_id = public.my_project() and source = 'manual';
  if not found then raise exception 'err.not_found'; end if;
end $$;
revoke execute on function public.payment_add(uuid,date,bigint,date,text), public.payment_delete(uuid) from public, anon;
grant execute on function public.payment_add(uuid,date,bigint,date,text), public.payment_delete(uuid) to authenticated;

alter table public.payments enable row level security;
drop policy if exists payments_read on public.payments;
create policy payments_read on public.payments for select to authenticated
  using (project_id = (select public.my_project()) and (select public.can('payments')));
grant select on public.payments to authenticated;
