-- Hadera Next · 0004 contracts
-- A contract is a record. What each source says about it is kept claim by claim; the record shows one value per field:
-- a person's decision first, then (from stage 6) the signed document, then the club's sheets. Every change is logged.
-- Safe to run again.

create or replace function public.num_or_null(p text) returns numeric language plpgsql immutable as $$
begin return nullif(regexp_replace(coalesce(p, ''), '[^0-9.\-]', '', 'g'), '')::numeric; exception when others then return null; end $$;

-- "31.5.2027" is a date; "5.28", "6/2028", "מאי 2027" and "2027" are a month or a season's end: kept as a date, marked approximate.
create or replace function public.loose_date(p text, out d date, out approx boolean) language plpgsql immutable as $$
declare s text := trim(coalesce(p, '')); m text[]; y int; mo int; i int;
  months text[] := array['ינואר','פברואר','מרץ','אפריל','מאי','יוני','יולי','אוגוסט','ספטמבר','אוקטובר','נובמבר','דצמבר'];
begin
  approx := false;
  if s = '' then return; end if;
  begin
    if s ~ '^\d{4}-\d{2}-\d{2}' then d := substring(s, 1, 10)::date; return; end if;
    m := regexp_match(s, '(\d{1,2})[./](\d{1,2})[./](\d{4}|\d{2})');
    if m is not null then y := m[3]::int; if y < 100 then y := y + 2000; end if; d := make_date(y, m[2]::int, m[1]::int); return; end if;
    m := regexp_match(s, '(\d{1,2})[./](\d{4}|\d{2})');
    if m is not null and m[1]::int between 1 and 12 then
      y := m[2]::int; if y < 100 then y := y + 2000; end if;
      d := (make_date(y, m[1]::int, 1) + interval '1 month - 1 day')::date; approx := true; return;
    end if;
    for i in 1..12 loop if position(months[i] in s) > 0 then mo := i; end if; end loop;
    m := regexp_match(s, '(20\d{2})');
    if m is not null then d := (make_date(m[1]::int, coalesce(mo, 6), 1) + interval '1 month - 1 day')::date; approx := true; end if;
  exception when others then d := null; approx := false; end;
end $$;

create table if not exists public.contracts (
  id uuid primary key default gen_random_uuid(),
  project_id uuid not null references public.projects(id) on delete cascade,
  player_id uuid not null references public.players(id) on delete cascade,
  season_id uuid not null references public.seasons(id) on delete cascade,
  origin text not null default 'sheet',      -- sheet: the club's sheets describe it; document: only contract files exist; manual
  signed boolean,
  sheet_has_contract boolean,
  needs_new boolean not null default false,
  starts_on date,
  ends_on date,
  ends_approx boolean not null default false,
  ends_text text,                            -- the end as the source wrote it
  monthly_agorot bigint,
  pay_months numeric(4,1),
  season_total_agorot bigint,
  terms_text text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (project_id, player_id, season_id)
);

create table if not exists public.contract_claims (
  id uuid primary key default gen_random_uuid(),
  contract_id uuid not null references public.contracts(id) on delete cascade,
  field text not null,
  source text not null check (source in ('manual','document','sheet')),
  origin text not null default '',           -- the file and sheet, or the person
  value text,
  at timestamptz not null default now(),
  unique (contract_id, field, source, origin)
);
create index if not exists contract_claims_contract on public.contract_claims (contract_id);

create table if not exists public.change_log (
  id bigint generated always as identity primary key,
  project_id uuid not null references public.projects(id) on delete cascade,
  contract_id uuid references public.contracts(id) on delete cascade,
  field text not null, old_value text, new_value text,
  source text not null default 'manual', changed_by uuid, at timestamptz not null default now()
);
create index if not exists change_log_contract on public.change_log (contract_id, at desc);

create or replace function public.contracts_log() returns trigger language plpgsql security definer set search_path = public as $$
declare k text; o jsonb := to_jsonb(old); n jsonb := to_jsonb(new); v_src text := coalesce(nullif(current_setting('app.change_source', true), ''), 'manual');
begin
  foreach k in array array['signed','sheet_has_contract','needs_new','starts_on','ends_on','ends_approx','monthly_agorot','pay_months','season_total_agorot','terms_text'] loop
    if (o->>k) is distinct from (n->>k) then
      insert into public.change_log (project_id, contract_id, field, old_value, new_value, source, changed_by) values (new.project_id, new.id, k, o->>k, n->>k, v_src, auth.uid());
    end if;
  end loop;
  new.updated_at := now();
  return new;
end $$;
drop trigger if exists contracts_log on public.contracts;
create trigger contracts_log before update on public.contracts for each row execute function public.contracts_log();

-- What the sheets say about one field of one player. Money comes first from the pay sheet (what is actually paid), then the
-- squad lists; dates and marks come first from the squad lists.
create or replace function public.sheet_pick(p_player uuid, p_field text, p_money boolean) returns text
language sql stable security definer set search_path = public as $$
  select data->>p_field from public.sheet_rows
   where player_id = p_player and kind in ('roster','cards','player_pay') and coalesce(data->>p_field, '') <> ''
   order by case kind when 'player_pay' then case when p_money then 0 else 2 end when 'roster' then case when p_money then 1 else 0 end else case when p_money then 2 else 1 end end, read_at desc
   limit 1
$$;
revoke execute on function public.sheet_pick(uuid,text,boolean) from public, anon, authenticated;

-- Builds (or refreshes) the contracts of the current season from everything loaded. A field a person decided is not touched.
create or replace function public.contracts_build(p_project uuid default null) returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_proj uuid := p_project; v_season uuid; r record; v_id uuid; v_new int := 0; v_n int := 0;
  v_signed text; v_has text; v_end text; v_start text; v_monthly numeric; v_months numeric; v_total numeric; v_terms text; v_d date; v_approx boolean; v_s date; v_x boolean; v_files int;
begin
  if auth.uid() is not null then
    if not public.is_admin() then raise exception 'err.admin_only'; end if;
    v_proj := public.my_project();
  end if;
  if v_proj is null then raise exception 'err.project_required'; end if;
  select id into v_season from public.seasons where project_id = v_proj and is_current;
  perform set_config('app.change_source', 'sheet', true);
  for r in select p.id from public.players p where p.project_id = v_proj loop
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
      signed = case when m ? 'signed' then c.signed else case when v_signed = 'כן' or v_signed like 'עד %' then true when v_signed = 'לא' then false end end,
      sheet_has_contract = case when v_has = 'כן' then true when v_has = 'לא' then false end,
      needs_new = coalesce(public.sheet_pick(r.id, 'needs_new', false) = 'כן', false),
      starts_on = case when m ? 'starts_on' then c.starts_on else v_s end,
      ends_on = case when m ? 'ends_on' then c.ends_on else v_d end,
      ends_approx = case when m ? 'ends_on' then c.ends_approx else coalesce(v_approx, false) end,
      ends_text = case when m ? 'ends_on' then c.ends_text else v_end end,
      monthly_agorot = case when m ? 'monthly_agorot' then c.monthly_agorot else round(v_monthly * 100)::bigint end,
      pay_months = case when m ? 'pay_months' then c.pay_months else v_months end,
      season_total_agorot = case when m ? 'season_total_agorot' then c.season_total_agorot else round(v_total * 100)::bigint end,
      terms_text = case when m ? 'terms_text' then c.terms_text else v_terms end
    from (select coalesce(jsonb_object_agg(field, true), '{}'::jsonb) m from public.contract_claims where contract_id = v_id and source = 'manual') x
    where c.id = v_id;
    -- every sheet's own word on every field, so a disagreement between sheets can be seen and decided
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
revoke execute on function public.contracts_build(uuid) from public, anon;
grant execute on function public.contracts_build(uuid) to authenticated, service_role;

-- A person's decision on a contract: the field takes the value and keeps it through every later load.
create or replace function public.contract_update(p_id uuid, p jsonb) returns void
language plpgsql security definer set search_path = public as $$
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
end $$;

-- The contracts of a season, one row each, with what the screen needs: team, documents, sheets that disagree, state.
create or replace function public.contracts_list(p_season uuid)
returns table (id uuid, player_id uuid, full_name text, team_id uuid, team_name text, origin text, signed boolean, sheet_has_contract boolean, needs_new boolean,
               starts_on date, ends_on date, ends_approx boolean, ends_text text, monthly_agorot bigint, pay_months numeric, season_total_agorot bigint,
               documents int, disagreements int, state text)
language sql stable security definer set search_path = public as $$
  select c.id, c.player_id, p.full_name, t.id, t.name, c.origin, c.signed, c.sheet_has_contract, c.needs_new, c.starts_on, c.ends_on, c.ends_approx, c.ends_text,
         c.monthly_agorot, c.pay_months, c.season_total_agorot, d.n, g.n,
         case when c.ends_on < current_date then 'ended' when c.ends_on <= current_date + 90 then 'ending'
              when c.signed is true or d.n > 0 then 'active' else 'unsigned' end
    from public.contracts c
    join public.players p on p.id = c.player_id
    left join lateral (select tp.team_id from public.team_players tp join public.teams tt on tt.id = tp.team_id where tp.player_id = c.player_id and tp.season_id = c.season_id order by tt.sort limit 1) tp on true
    left join public.teams t on t.id = tp.team_id
    cross join lateral (select count(*)::int n from public.files f where f.player_id = c.player_id and f.kind = 'contract' and f.removed_at is null) d
    cross join lateral (select count(*)::int n from (select 1 from public.contract_claims cc where cc.contract_id = c.id and cc.source = 'sheet' and cc.field in ('monthly_agorot','pay_months','season_total_agorot','signed') group by cc.field having count(distinct cc.value) > 1) q) g
   where c.season_id = p_season and c.project_id = public.my_project() and public.can('contracts')
   order by t.sort nulls last, p.full_name
$$;

alter table public.contracts enable row level security;
alter table public.contract_claims enable row level security;
alter table public.change_log enable row level security;
drop policy if exists contracts_read on public.contracts;
create policy contracts_read on public.contracts for select to authenticated using (project_id = (select public.my_project()) and (select public.can('contracts')));
drop policy if exists claims_read on public.contract_claims;
create policy claims_read on public.contract_claims for select to authenticated using ((select public.can('contracts')) and exists (select 1 from public.contracts c where c.id = contract_id));
drop policy if exists change_log_read on public.change_log;
create policy change_log_read on public.change_log for select to authenticated using (project_id = (select public.my_project()) and (select public.can('contracts')));
