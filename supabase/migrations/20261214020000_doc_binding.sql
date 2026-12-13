-- Hadera Next: which document may decide a value.
-- The rule Lou set: a person's decision, then a SIGNED contract, then the sheets, and every disagreement between
-- sheets and files goes to the review list. Until now any document read with certainty decided; from here only a
-- document that is a contract and carries the signatures does (the player's and the club's, and the parents' for a
-- minor). Anything else a document says is shown in the review list, never applied by itself. When a signed document
-- does decide and a sheet says otherwise, that too is listed (kind sheet_vs_doc).
-- Safe to run again.

create or replace function public.doc_kind_is_contract(p_kind text) returns boolean
language sql immutable set search_path = public, extensions as $$
  select coalesce(p_kind, 'other') in ('ifa_form', 'minor', 'club_youth', 'training', 'veteran', 'annex', 'loan', 'no_pay_form')
$$;

-- true when what was read from this file may decide a contract's value
create or replace function public.doc_binding(p_file uuid) returns boolean
language sql stable security definer set search_path = public, extensions as $$
  select coalesce((
    select (d.facts->'signatures'->>'player') = 'true' and (d.facts->'signatures'->>'club') = 'true'
           and ((d.facts->>'is_minor') is distinct from 'true' or (d.facts->'signatures'->>'parents') = 'true')
           and public.doc_kind_is_contract(d.facts->>'doc_kind')
      from public.doc_reads d where d.file_id = p_file and d.status = 'done'), false)
$$;

create or replace function public.contract_apply_docs_inner(p_contract uuid) returns void
language plpgsql security definer set search_path = public, extensions as $$
declare dj jsonb;
begin
  select coalesce(jsonb_object_agg(q.field, q.v), '{}'::jsonb) into dj from (
    select distinct on (cl.field) cl.field, public.claim_norm(cl.field, 'document', cl.value) v
      from public.contract_claims cl
     where cl.contract_id = p_contract and cl.source = 'document' and cl.confidence = 'high' and public.doc_binding(cl.file_id)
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
                 coalesce(jsonb_object_agg(field, true) filter (where source = 'document' and confidence = 'high' and public.doc_binding(file_id)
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
    -- a letter, a release or another paper that is not a contract never opens a contract by itself
    if not public.doc_kind_is_contract(v_facts->>'doc_kind')
       and not exists (select 1 from public.contracts where project_id = f.project_id and player_id = f.player_id and season_id = v_season) then continue; end if;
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

create or replace function public.review_area(p_kind text) returns text language sql immutable set search_path = public, extensions as $$
  select case
    when p_kind in ('paid_no_contract', 'payment_overdue', 'payment_differs') then 'payments'
    when p_kind in ('folder_unmatched', 'sheets_differ', 'sheet_vs_doc', 'doc_differs', 'doc_fill', 'doc_failed', 'doc_minor_unsigned',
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

revoke execute on function public.doc_binding(uuid), public.doc_kind_is_contract(text) from public, anon, authenticated;
grant execute on function public.doc_binding(uuid), public.doc_kind_is_contract(text) to service_role;

-- what is already read is weighed again by the new rule
do $$ declare r record; begin
  for r in select d.file_id, d.project_id from public.doc_reads d where d.status = 'done' loop
    perform public.doc_apply_inner(r.file_id);
  end loop;
  for r in select id from public.projects loop
    perform public.contracts_build_inner(r.id);
    perform public.review_build_inner(r.id);
  end loop;
end $$;

select public.lock_api();
