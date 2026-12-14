-- Hadera Next · stage 9c · the system's own Excel workbooks in SharePoint: the second direction of the sync
-- The owner's decision (13.12.2026): the club keeps updating Excel in its folder and the system updates from it, and the
-- other way round. To make that reliable the system creates and keeps, in the sub-folder "Hadera Next" of the club's
-- folder, workbooks IN ITS OWN STRUCTURE: "חוזים ושחקנים – <קבוצה>.xlsx" (one per team that has players) and
-- "תשלומים – <עונה>.xlsx", with fixed columns, a hidden row id, value validation and locked cells.
--   · A change in the system is written to the workbook (the content comes from the same functions the screens read:
--     contracts_list and payments_table, through their new inner forms; a workbook is written only when its content
--     changed, at most once a run).
--   · A change in a workbook is read back and compared HERE, three ways: what the system last wrote (the snapshot), what
--     the workbook says now, what the system says now. A change never changes a value silently by default
--     (workbook_edits = 'review'): it becomes a finding of the review list (kinds workbook_edit / workbook_pay_edit).
--     With 'apply' a changed cell is applied at once as a person's decision, except when both sides changed or a signed
--     contract decides the field: those always go to review. Only the allowlisted columns are editable; anything else
--     (another cell, a row deleted or added, an id changed, a damaged structure) is one finding "changed in a way the
--     system cannot read", nothing is applied, and the workbook is written again from the system.
--   · The three original club workbooks and the contract files are never written: the function writes only inside the
--     sub-folder (its own guard), and the read sync ignores the sub-folder as a source of club data (sync_path_ok,
--     files_register).
-- EVERYTHING IS OFF BY DEFAULT: nothing is written to SharePoint until the owner or an admin switches sync_write on.
-- Safe to run again. Changes no data.

-- ───────────────────────── A. Settings ─────────────────────────
insert into public.system_config (key, value) values
  ('sync_write', 'off'), ('workbook_edits', 'review'),
  ('workbook_cap_month_agorot', '50000000'),       -- 500,000 ₪: above it a month's pay or payment is not a sane value
  ('workbook_cap_season_agorot', '600000000')      -- 6,000,000 ₪ for a season's total
on conflict (key) do nothing;

-- The sub-folder of the system, by name, directly under the club's folder. One place.
create or replace function public.workbook_folder_name() returns text language sql immutable set search_path = public, extensions as $$
  select 'Hadera Next'::text
$$;
-- Is this path (inside the club's folder) in the system's own sub-folder?
create or replace function public.workbook_path(p_path text) returns boolean language sql immutable set search_path = public, extensions as $$
  select split_part(trim(both '/' from coalesce(p_path, '')), '/', 1) = public.workbook_folder_name()
$$;

-- ───────────────────────── B. Tables ─────────────────────────
create table if not exists public.workbooks (
  id uuid primary key default gen_random_uuid(),
  project_id uuid not null references public.projects(id) on delete cascade,
  key text not null,                        -- contracts:<team id> | payments:<season id>
  kind text not null check (kind in ('contracts', 'payments')),
  team_id uuid references public.teams(id) on delete set null,
  season_id uuid references public.seasons(id) on delete cascade,
  name text not null,                       -- the file name in the sub-folder
  item_id text,                             -- SharePoint's id of the file
  etag text,                                -- the eTag of what the system wrote last
  written_hash text,                        -- md5 of the content written last
  snapshot jsonb,                           -- what was written last: ids in order, editable cells (e), other cells (o)
  layout jsonb,                             -- the columns as written last (the reader reads by them)
  written_at timestamptz,
  read_etag text,                           -- the eTag read back last
  read_at timestamptz,
  last_modified_by text,                    -- display name of who saved the file last (Graph lastModifiedBy); nothing else
  last_modified_at timestamptz,
  plan_hash text, plan_snapshot jsonb, plan_layout jsonb, plan_run uuid,   -- what the current run is writing
  force_write boolean not null default false,
  state text not null default 'new' check (state in ('new', 'written', 'locked', 'edited', 'damaged', 'missing', 'error', 'retired')),
  skips int not null default 0,
  last_error text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique (project_id, key)
);

create table if not exists public.workbook_edits (
  id uuid primary key default gen_random_uuid(),
  project_id uuid not null references public.projects(id) on delete cascade,
  workbook_id uuid not null references public.workbooks(id) on delete cascade,
  reason text not null check (reason in ('edit', 'both', 'contradicts_doc', 'lower', 'invalid', 'structure')),
  player_id uuid references public.players(id) on delete cascade,
  contract_id uuid references public.contracts(id) on delete cascade,
  row_id text,
  field text,                               -- the column key: a contract field, or m:YYYY-MM for a month's payment
  month date,
  base_value text,                          -- what the system wrote last
  workbook_value text,                      -- what the workbook says (canonical: agorot, YYYY-MM-DD, true/false)
  system_value text,                        -- what the system said when it was read
  raw text,                                 -- what was typed, when it could not be read
  details jsonb not null default '{}',
  edited_by text,                           -- Graph lastModifiedBy display name
  edited_at timestamptz,
  status text not null default 'pending' check (status in ('pending', 'applied', 'dismissed', 'done', 'gone')),
  applied_how text check (applied_how in ('auto', 'accept')),
  decided_at timestamptz,
  created_at timestamptz not null default clock_timestamp()
);
create index if not exists workbook_edits_wb on public.workbook_edits (workbook_id, row_id, field);
create index if not exists workbook_edits_pending on public.workbook_edits (project_id) where status = 'pending';

alter table public.sync_state add column if not exists system_folder_id text;
alter table public.sync_runs add column if not exists chain_done boolean not null default false;
alter table public.sync_runs add column if not exists workbooks jsonb not null default '{}'::jsonb;

-- ───────────────────────── C. The read sync ignores the sub-folder ─────────────────────────
-- sync_path_ok of 080000 with one condition more: nothing in "Hadera Next/" is a file of the club.
create or replace function public.sync_path_ok(p_path text) returns boolean
language sql immutable set search_path = public, extensions as $$
  select coalesce(p_path, '') <> '' and not public.workbook_path(p_path)
     and not exists (select 1 from unnest(string_to_array(p_path, '/')) s
                     where s = '' or s like '.%' or s like '~$%' or s in ('desktop.ini', 'Thumbs.db'))
$$;

-- files_register of 080000 with one line more: a path in the system's sub-folder is not registered (the manual load).
create or replace function public.files_register(p_files jsonb) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare v_proj uuid := public.my_project(); v_run uuid; f jsonb; v_path text; v_p record;
  v_id uuid; v_old public.files; v_upload boolean; v_new int := 0; v_changed int := 0; v_out jsonb := '[]'::jsonb;
begin
  if not public.is_admin() then raise exception 'err.admin_only'; end if;
  insert into public.sync_runs (project_id, kind, started_by) values (v_proj, 'manual', auth.uid()) returning id into v_run;
  for f in select * from jsonb_array_elements(p_files) loop
    v_path := trim(both '/' from coalesce(f->>'path', ''));
    if v_path = '' then continue; end if;
    if public.workbook_path(v_path) then continue; end if;      -- the system's own workbooks are not club data
    select * into v_p from public.files_parts(v_path);
    select * into v_old from public.files where project_id = v_proj and path = v_path;
    if v_old.id is null then
      insert into public.files (project_id, path, name, ext, folder, player_folder, kind, size, modified_at)
      values (v_proj, v_path, v_p.name, v_p.ext, v_p.folder, v_p.player_folder, v_p.kind, (f->>'size')::bigint, (f->>'modified')::timestamptz)
      returning id into v_id;
      update public.files set storage_path = v_proj::text || '/' || v_id::text || '.' || coalesce(v_p.ext, 'bin') where id = v_id;
      v_new := v_new + 1; v_upload := true;
    else
      v_id := v_old.id;
      v_upload := v_old.uploaded_at is null or v_old.size is distinct from (f->>'size')::bigint or v_old.modified_at is distinct from (f->>'modified')::timestamptz;
      if v_upload and v_old.uploaded_at is not null then v_changed := v_changed + 1; end if;
      update public.files set size = (f->>'size')::bigint, modified_at = (f->>'modified')::timestamptz, kind = v_p.kind, removed_at = null,
             sp_hash = case when v_upload then null else sp_hash end, updated_at = now() where id = v_id;
    end if;
    v_out := v_out || jsonb_build_object('id', v_id, 'path', v_path, 'kind', v_p.kind, 'upload', v_upload,
      'storage_path', v_proj::text || '/' || v_id::text || '.' || coalesce(v_p.ext, 'bin'));
  end loop;
  update public.sync_runs set files_seen = jsonb_array_length(v_out), files_new = v_new, files_changed = v_changed where id = v_run;
  return jsonb_build_object('run_id', v_run, 'files', v_out);
end $$;

-- ───────────────────────── D. The screens' functions, for any project ─────────────────────────
-- contracts_list of 0004, its body as an inner function of a project (the sync has no signed-in person); the screen's
-- function is the same rows with the same check around them.
create or replace function public.contracts_list_inner(p_project uuid, p_season uuid)
returns table (id uuid, player_id uuid, full_name text, team_id uuid, team_name text, origin text, signed boolean, sheet_has_contract boolean, needs_new boolean,
               starts_on date, ends_on date, ends_approx boolean, ends_text text, monthly_agorot bigint, pay_months numeric, season_total_agorot bigint,
               documents int, disagreements int, state text)
language sql stable security definer set search_path = public, extensions as $$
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
   where c.season_id = p_season and c.project_id = p_project
   order by t.sort nulls last, p.full_name
$$;

create or replace function public.contracts_list(p_season uuid)
returns table (id uuid, player_id uuid, full_name text, team_id uuid, team_name text, origin text, signed boolean, sheet_has_contract boolean, needs_new boolean,
               starts_on date, ends_on date, ends_approx boolean, ends_text text, monthly_agorot bigint, pay_months numeric, season_total_agorot bigint,
               documents int, disagreements int, state text)
language sql stable security definer set search_path = public, extensions as $$
  select x.id, x.player_id, x.full_name, x.team_id, x.team_name, x.origin, x.signed, x.sheet_has_contract, x.needs_new, x.starts_on, x.ends_on, x.ends_approx,
         x.ends_text, x.monthly_agorot, x.pay_months, x.season_total_agorot, x.documents, x.disagreements, x.state
    from public.contracts_list_inner(public.my_project(), p_season) with ordinality x
   where public.can('contracts')
   order by x.ordinality
$$;

-- payments_table of 0007 in the same way: the inner function of a project (the whole club), the screen's function the
-- same rows with its rights and its team scope.
create or replace function public.payments_table_inner(p_project uuid, p_season uuid)
returns table (player_id uuid, full_name text, last_name text, team_name text, contract_id uuid, monthly_agorot bigint, pay_months numeric,
               season_due_agorot bigint, due_to_date_agorot bigint, paid_agorot bigint, months jsonb)
language sql stable security definer set search_path = public, extensions as $$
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
         coalesce(sum(x.due_agorot), 0)::bigint, coalesce(sum(x.due_agorot) filter (where x.due_on <= current_date), 0)::bigint, coalesce(sum(x.paid_agorot), 0)::bigint,
         jsonb_agg(jsonb_build_object('month', x.month, 'due', x.due_agorot, 'due_on', x.due_on, 'paid', x.paid_agorot, 'sheet', x.sheet_agorot, 'manual', x.manual_agorot, 'rows', coalesce(x.manual_rows, '[]')) order by x.month)
    from cell x join public.players p on p.id = x.player_id
   where p.project_id = p_project
   group by p.id, p.full_name, p.last_name
   order by coalesce(p.last_name, p.full_name), p.first_name
$$;

create or replace function public.payments_table(p_season uuid)
returns table (player_id uuid, full_name text, last_name text, team_name text, contract_id uuid, monthly_agorot bigint, pay_months numeric,
               season_due_agorot bigint, due_to_date_agorot bigint, paid_agorot bigint, months jsonb)
language sql stable security definer set search_path = public, extensions as $$
  select x.player_id, x.full_name, x.last_name, x.team_name, x.contract_id, x.monthly_agorot, x.pay_months, x.season_due_agorot, x.due_to_date_agorot,
         x.paid_agorot, x.months
    from public.payments_table_inner(public.my_project(), p_season) with ordinality x
   where public.can('payments') and (public.all_teams_mine() or exists (select 1 from public.team_players tp where tp.player_id = x.player_id and tp.season_id = p_season and tp.team_id = any (public.my_team_ids())))
   order by x.ordinality
$$;

-- contract_update of 010000: its body is the inner function (a person's decision on a field, kept through every load);
-- the screen's function checks the rights and the project around it, exactly as before. A decision taken from a workbook
-- of the system goes through the same inner function.
create or replace function public.contract_update_inner(p_id uuid, p jsonb) returns void
language plpgsql security definer set search_path = public, extensions as $$
declare k text; c public.contracts;
begin
  select * into c from public.contracts where id = p_id;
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

create or replace function public.contract_update(p_id uuid, p jsonb) returns void
language plpgsql security definer set search_path = public, extensions as $$
begin
  if not public.can('contracts', 2) then raise exception 'err.not_allowed'; end if;
  if not exists (select 1 from public.contracts where id = p_id and project_id = public.my_project()) then raise exception 'err.not_found'; end if;
  perform public.contract_update_inner(p_id, p);
end $$;

-- Who decides a field of a contract now, as on the review list (review_build_inner's "dec"): a person, else a signed
-- contract read with certainty, else the sheets. Null: nobody said anything.
create or replace function public.contract_decider(p_contract uuid, p_field text) returns text
language sql stable security definer set search_path = public, extensions as $$
  select case when bool_or(cl.source = 'manual') then 'manual'
              when bool_or(cl.source = 'document' and cl.confidence = 'high' and public.doc_binding(cl.file_id)
                           and public.claim_norm(cl.field, cl.source, cl.value) is not null) then 'document'
              when bool_or(cl.source = 'sheet') then 'sheet' end
    from public.contract_claims cl where cl.contract_id = p_contract and cl.field = p_field
$$;

-- ───────────────────────── E. The workbooks: one definition for the writer and the reader ─────────────────────────
-- A column: key (a contract field, or m:YYYY-MM for a month), title, type (id, text, int, num, money, date, yesno),
-- editable, width, help. The function writes and reads by these; the comparison below uses the same keys.
-- Cells travel as canonical text: money in agorot, months as a plain number, dates YYYY-MM-DD, yes/no as true/false.
create or replace function public.workbook_month_title(p_month date) returns text language sql immutable set search_path = public, extensions as $$
  select (array['ינואר','פברואר','מרץ','אפריל','מאי','יוני','יולי','אוגוסט','ספטמבר','אוקטובר','נובמבר','דצמבר'])[extract(month from p_month)::int]
         || ' ' || extract(year from p_month)::int
$$;

create or replace function public.workbook_months(p_season uuid) returns setof date language sql stable security definer set search_path = public, extensions as $$
  select g::date from public.seasons s, generate_series(date_trunc('month', s.starts_on), date_trunc('month', s.ends_on), interval '1 month') g where s.id = p_season order by 1
$$;

create or replace function public.workbook_columns(p_kind text, p_season uuid) returns jsonb
language sql stable security definer set search_path = public, extensions as $$
  with c(ord, key, title, type, editable, width, help) as (
    select * from (values
      (1, 'id', 'מזהה – לא לשנות', 'id', false, 14, 'המזהה של השורה במערכת (עמודה נסתרת). אסור לשנות, למחוק או להעתיק אותו.'),
      (2, 'name', 'שם השחקן', 'text', false, 24, 'השם כפי שהוא במערכת.'),
      (3, 'team', 'קבוצה', 'text', false, 16, 'הקבוצה של השחקן בעונה הנוכחית.')) v
    union all
    select * from (values
      (10, 'birth_year', 'שנת לידה', 'int', false, 10, 'רק השנה. מספר זהות, הורים, כתובת וטלפון לא נכתבים בחוברת.'),
      (11, 'state', 'מצב החוזה', 'text', false, 15, 'פעיל, מסתיים בקרוב (90 יום), הסתיים, לא חתום, או אין חוזה.'),
      (12, 'signed', 'חוזה חתום', 'yesno', true, 11, 'כן או לא.'),
      (13, 'starts_on', 'תחילת חוזה', 'date', true, 13, 'תאריך בפורמט יום.חודש.שנה.'),
      (14, 'ends_on', 'סיום חוזה', 'date', true, 13, 'תאריך בפורמט יום.חודש.שנה.'),
      (15, 'monthly_agorot', 'שכר חודשי (₪)', 'money', true, 15, 'בשקלים, עד שתי ספרות אחרי הנקודה.'),
      (16, 'pay_months', 'חודשי תשלום', 'num', true, 11, 'מספר החודשים שמשלמים בעונה, בין 0 ל‑12.'),
      (17, 'season_total_agorot', 'סה"כ לעונה (₪)', 'money', true, 16, 'בשקלים.'),
      (18, 'decides', 'מי קובע כל ערך', 'text', false, 46, 'לכל ערך: אדם (החלטה במערכת), חוזה חתום (נקרא בוודאות), או גיליון (גיליונות ה‑Excel של המועדון).'),
      (19, 'has_file', 'יש קובץ חוזה', 'yesno', false, 12, 'האם יש קובץ חוזה של השחקן בתיקייה.'),
      (20, 'open_items', 'פריטים פתוחים לבדיקה', 'int', false, 13, 'כמה פריטים של השחקן ממתינים להחלטה ברשימה "לבדיקה" במערכת.')) v
     where p_kind = 'contracts'
    union all
    select * from (values
      (10, 'monthly_agorot', 'שכר חודשי (₪)', 'money', false, 15, 'מהחוזה במערכת.'),
      (11, 'pay_months', 'חודשי תשלום', 'num', false, 11, 'מהחוזה במערכת.'),
      (12, 'season_due_agorot', 'מגיע לכל העונה (₪)', 'money', false, 17, 'שכר חודשי כפול חודשי התשלום.')) v
     where p_kind = 'payments'
    union all
    select 100 + row_number() over (order by m)::int, 'm:' || to_char(m, 'YYYY-MM'), public.workbook_month_title(m), 'money', true, 13,
           'כמה שולם בחודש הזה, בשקלים. ריק: לא נרשם תשלום.'
      from public.workbook_months(p_season) m where p_kind = 'payments'
    union all
    select * from (values
      (200, 'due_to_date_agorot', 'מגיע עד היום (₪)', 'money', false, 16, 'סכום החודשים שמועד התשלום שלהם (ה‑9 בחודש שאחרי) כבר הגיע.'),
      (201, 'paid_agorot', 'שולם (₪)', 'money', false, 14, 'כל מה ששולם בעונה.'),
      (202, 'balance_agorot', 'יתרה (₪)', 'money', false, 14, 'מגיע עד היום פחות שולם. יותר מאפס: המועדון חייב.')) v
     where p_kind = 'payments')
  -- the limits a cell is checked against in the workbook (Excel's own validation); the database checks the same again
  select jsonb_agg(jsonb_strip_nulls(jsonb_build_object('key', key, 'title', title, 'type', type, 'editable', editable, 'width', width, 'help', help,
           'min', case when editable and type in ('money', 'num') then '0' when editable and type = 'date' then '2000-01-01' end,
           'max', case when editable and type = 'money' and key = 'season_total_agorot' then (coalesce(nullif(public.doc_config('workbook_cap_season_agorot'), '')::bigint, 600000000) / 100)::text
                       when editable and type = 'money' then (coalesce(nullif(public.doc_config('workbook_cap_month_agorot'), '')::bigint, 50000000) / 100)::text
                       when editable and type = 'num' then '12' when editable and type = 'date' then '2100-12-31' end)) order by ord) from c
$$;

-- One row per player of a team's squad this season: the contract as contracts_list shows it.
create or replace function public.workbook_contract_rows(p_project uuid, p_team uuid) returns jsonb
language sql stable security definer set search_path = public, extensions as $$
  with s as (select id from public.seasons where project_id = p_project and is_current),
  sq as (select distinct p.id, p.full_name, p.birth_date, t.name team
           from public.team_players tp join public.players p on p.id = tp.player_id join public.teams t on t.id = tp.team_id, s
          where tp.season_id = s.id and tp.team_id = p_team and t.project_id = p_project),
  c as (select * from public.contracts_list_inner(p_project, (select id from s))),
  fields(f, word, n) as (values ('signed', 'חתימה', 1), ('starts_on', 'תחילה', 2), ('ends_on', 'סיום', 3), ('monthly_agorot', 'שכר', 4), ('pay_months', 'חודשים', 5), ('season_total_agorot', 'סה"כ', 6))
  select coalesce(jsonb_agg(jsonb_build_object(
           'id', sq.id::text, 'cid', c.id,
           'edit', case when c.id is null then '[]'::jsonb else '["signed","starts_on","ends_on","monthly_agorot","pay_months","season_total_agorot"]'::jsonb end,
           'cells', jsonb_build_object(
             'name', sq.full_name, 'team', sq.team, 'birth_year', extract(year from sq.birth_date)::int::text,
             'state', case when c.id is null then 'אין חוזה' else case c.state when 'active' then 'פעיל' when 'ending' then 'מסתיים בקרוב' when 'ended' then 'הסתיים' else 'לא חתום' end end,
             'signed', c.signed::text, 'starts_on', c.starts_on::text, 'ends_on', c.ends_on::text,
             'monthly_agorot', c.monthly_agorot::text, 'pay_months', trim_scale(c.pay_months)::text, 'season_total_agorot', c.season_total_agorot::text,
             'decides', case when c.id is not null then (
                select nullif(string_agg(g.who || ': ' || g.words, ' · ' order by g.o), '') from (
                  select d.who, min(d.o) o, string_agg(d.word, ', ' order by d.n) words from (
                    select fl.word, fl.n, case public.contract_decider(c.id, fl.f) when 'manual' then 'אדם' when 'document' then 'חוזה חתום' when 'sheet' then 'גיליון' end who,
                           case public.contract_decider(c.id, fl.f) when 'manual' then 1 when 'document' then 2 else 3 end o
                      from fields fl) d
                   where d.who is not null group by d.who) g) end,
             'has_file', (exists (select 1 from public.files f where f.player_id = sq.id and f.kind = 'contract' and f.removed_at is null))::text,
             'open_items', (select count(*) from public.review_items i where i.project_id = p_project and i.player_id = sq.id and i.status = 'open')::text))
         order by sq.full_name, sq.id), '[]'::jsonb)
    from sq left join c on c.player_id = sq.id
$$;

-- One row per player with a contract this season: payments_table as the payments screen shows it, and the totals.
create or replace function public.workbook_payment_rows(p_project uuid, p_season uuid) returns jsonb
language sql stable security definer set search_path = public, extensions as $$
  with x as (select t.*, t.due_to_date_agorot - t.paid_agorot balance_agorot from public.payments_table_inner(p_project, p_season) with ordinality t(player_id, full_name, last_name, team_name, contract_id, monthly_agorot, pay_months, season_due_agorot, due_to_date_agorot, paid_agorot, months, ord)
             where t.contract_id is not null),
  m as (select mo from public.workbook_months(p_season) mo),
  cellm as (select x.player_id, m.mo, (select (e->>'paid')::bigint from jsonb_array_elements(x.months) e where (e->>'month')::date = m.mo) paid from x, m)
  select jsonb_build_object(
    'rows', coalesce((select jsonb_agg(jsonb_build_object(
        'id', x.player_id::text, 'cid', x.contract_id,
        'edit', (select jsonb_agg('m:' || to_char(mo, 'YYYY-MM') order by mo) from m),
        'cells', jsonb_build_object('name', x.full_name, 'team', x.team_name, 'monthly_agorot', x.monthly_agorot::text, 'pay_months', trim_scale(x.pay_months)::text,
                                    'season_due_agorot', x.season_due_agorot::text, 'due_to_date_agorot', x.due_to_date_agorot::text, 'paid_agorot', x.paid_agorot::text,
                                    'balance_agorot', x.balance_agorot::text)
                 || coalesce((select jsonb_object_agg('m:' || to_char(cm.mo, 'YYYY-MM'), cm.paid::text) from cellm cm where cm.player_id = x.player_id), '{}'::jsonb))
        order by x.ord) from x), '[]'::jsonb),
    'totals', jsonb_build_object('id', 'total', 'cid', null, 'edit', '[]'::jsonb,
        'cells', jsonb_build_object('name', 'סה"כ', 'team', null, 'monthly_agorot', (select sum(monthly_agorot) from x)::text, 'pay_months', null,
                                    'season_due_agorot', (select coalesce(sum(season_due_agorot), 0) from x)::text,
                                    'due_to_date_agorot', (select coalesce(sum(due_to_date_agorot), 0) from x)::text,
                                    'paid_agorot', (select coalesce(sum(paid_agorot), 0) from x)::text,
                                    'balance_agorot', (select coalesce(sum(balance_agorot), 0) from x)::text)
                 || coalesce((select jsonb_object_agg('m:' || to_char(m.mo, 'YYYY-MM'), (select sum(cm.paid) from cellm cm where cm.mo = m.mo)::text) from m), '{}'::jsonb)))
$$;

-- The explanations sheet: what this is, what may be changed, who sees it.
create or replace function public.workbook_explain(p_kind text, p_mode text) returns jsonb language sql immutable set search_path = public, extensions as $$
  select jsonb_build_array(
    'החוברת הזאת נוצרת ומתעדכנת על ידי מערכת Hadera Next, בתיקייה "' || public.workbook_folder_name() || '". כשמשהו משתנה במערכת, היא נכתבת מחדש.',
    'מותר לשנות רק את התאים הצהובים: ' || case when p_kind = 'contracts' then 'חוזה חתום, תחילת חוזה, סיום חוזה, שכר חודשי, חודשי תשלום וסה"כ לעונה (רק בשורה של שחקן שיש לו חוזה).'
                                              else 'הסכום ששולם בכל חודש.' end,
    case when p_mode = 'apply' then 'שינוי בתא צהוב נקרא למערכת בסנכרון הבא ונכנס כהחלטה של אדם. אם גם במערכת הערך השתנה, או שחוזה חתום קובע אותו, הוא מגיע קודם לרשימה "לבדיקה".'
         else 'שינוי בתא צהוב נקרא למערכת בסנכרון הבא ומגיע לרשימה "לבדיקה". הוא נכנס רק אחרי שאדם במערכת מאשר אותו.' end,
    'אסור למחוק או להוסיף שורות, לשנות את העמודה הנסתרת "מזהה – לא לשנות", או לשנות תאים אחרים. חוברת ששונתה כך לא נקראת, שום ערך לא נלקח ממנה, והמערכת כותבת אותה מחדש.',
    'סכומים בשקלים. תאריכים בפורמט יום.חודש.שנה.',
    'גיליונות ה‑Excel המקוריים של המועדון וקבצי החוזים בתיקייה לא משתנים לעולם.',
    'כל מי שהתיקייה משותפת איתו ב‑SharePoint רואה את כל מה שכתוב כאן, כולל שכר ותשלומים. אין כאן מספרי זהות, שמות הורים, כתובות או טלפונים.')
$$;

-- What a workbook says now. With p_overlay, a change a person made that waits for a decision stays in its cell (the
-- workbook does not undo the person's change while it waits); without it, the system's own values only.
create or replace function public.workbook_content(p_wb public.workbooks, p_overlay boolean default true) returns jsonb
language plpgsql stable security definer set search_path = public, extensions as $$
declare v_rows jsonb; v_totals jsonb; v_pay jsonb; e record; v_mode text;
begin
  v_mode := case when coalesce(public.doc_config('workbook_edits'), 'review') = 'apply' then 'apply' else 'review' end;
  if p_wb.kind = 'contracts' then
    v_rows := public.workbook_contract_rows(p_wb.project_id, p_wb.team_id);
  else
    v_pay := public.workbook_payment_rows(p_wb.project_id, p_wb.season_id);
    v_rows := v_pay->'rows'; v_totals := v_pay->'totals';
  end if;
  if p_overlay then
    for e in select row_id, field, workbook_value from public.workbook_edits
              where workbook_id = p_wb.id and status = 'pending' and reason in ('edit', 'both', 'contradicts_doc', 'lower') and workbook_value is not null
              order by created_at loop
      select jsonb_agg(case when r->>'id' = e.row_id and (r->'edit') ? e.field then jsonb_set(r, array['cells', e.field], to_jsonb(e.workbook_value)) else r end order by o)
        into v_rows from jsonb_array_elements(v_rows) with ordinality x(r, o);
    end loop;
  end if;
  return jsonb_build_object('key', p_wb.key, 'kind', p_wb.kind, 'name', p_wb.name,
    'sheet', case when p_wb.kind = 'contracts' then 'חוזים' else 'תשלומים' end,
    'title', case when p_wb.kind = 'contracts' then 'חוזים ושחקנים' else 'תשלומים' end,
    'layout', public.workbook_columns(p_wb.kind, p_wb.season_id), 'rows', coalesce(v_rows, '[]'::jsonb), 'totals', v_totals,
    'explain', public.workbook_explain(p_wb.kind, v_mode));
end $$;

-- What is kept of a written workbook to compare with later: the ids in order, the editable cells (e) and every other
-- cell (o) of each row, as canonical text.
create or replace function public.workbook_snapshot(p_content jsonb) returns jsonb
language sql immutable set search_path = public, extensions as $$
  with r as (select x.r, x.o from jsonb_array_elements(coalesce(p_content->'rows', '[]'::jsonb) || case when p_content->'totals' is null or jsonb_typeof(p_content->'totals') = 'null' then '[]'::jsonb else jsonb_build_array(p_content->'totals') end) with ordinality x(r, o)),
  k as (select l->>'key' key from jsonb_array_elements(p_content->'layout') l where l->>'key' <> 'id')
  select jsonb_build_object(
    'ids', coalesce((select jsonb_agg(r.r->>'id' order by r.o) from r), '[]'::jsonb),
    'e', coalesce((select jsonb_object_agg(r.r->>'id', (select coalesce(jsonb_object_agg(k.key, r.r->'cells'->k.key), '{}'::jsonb) from k where (r.r->'edit') ? k.key)) from r), '{}'::jsonb),
    'o', coalesce((select jsonb_object_agg(r.r->>'id', (select coalesce(jsonb_object_agg(k.key, r.r->'cells'->k.key), '{}'::jsonb) from k where not (r.r->'edit') ? k.key)) from r), '{}'::jsonb))
$$;

-- The workbooks a project has: one per team with players this season, and the payments of the season. Rows are made
-- (and named) here; a workbook whose team has no players any more is retired (its file stays, nothing is written).
create or replace function public.workbooks_ensure(p_project uuid) returns int
language plpgsql security definer set search_path = public, extensions as $$
declare v_season public.seasons; v_keys text[] := '{}'; t record; v_n int := 0;
begin
  select * into v_season from public.seasons where project_id = p_project and is_current;
  if v_season.id is null then return 0; end if;
  for t in select tm.id, tm.name from public.teams tm
            where tm.project_id = p_project and exists (select 1 from public.team_players tp where tp.team_id = tm.id and tp.season_id = v_season.id)
            order by tm.sort, tm.name loop
    insert into public.workbooks as w (project_id, key, kind, team_id, season_id, name)
    values (p_project, 'contracts:' || t.id, 'contracts', t.id, v_season.id, public.safe_file_name('חוזים ושחקנים – ' || t.name) || '.xlsx')
    on conflict (project_id, key) do update set name = excluded.name, season_id = excluded.season_id,
      state = case when w.state = 'retired' then 'new' else w.state end, updated_at = now();
    v_keys := v_keys || ('contracts:' || t.id); v_n := v_n + 1;
  end loop;
  insert into public.workbooks as w (project_id, key, kind, team_id, season_id, name)
  values (p_project, 'payments:' || v_season.id, 'payments', null, v_season.id, public.safe_file_name('תשלומים – ' || replace(v_season.label, '/', '-')) || '.xlsx')
  on conflict (project_id, key) do update set name = excluded.name, state = case when w.state = 'retired' then 'new' else w.state end, updated_at = now();
  v_keys := v_keys || ('payments:' || v_season.id); v_n := v_n + 1;
  update public.workbooks set state = 'retired', updated_at = now() where project_id = p_project and not (key = any (v_keys)) and state <> 'retired';
  return v_n;
end $$;

-- The file names the switch will create (shown before it is switched on).
create or replace function public.workbook_names(p_project uuid) returns jsonb
language sql stable security definer set search_path = public, extensions as $$
  with s as (select * from public.seasons where project_id = p_project and is_current)
  select coalesce(jsonb_agg(n order by o, n), '[]'::jsonb) from (
    select public.safe_file_name('חוזים ושחקנים – ' || t.name) || '.xlsx' n, t.sort o
      from public.teams t, s where t.project_id = p_project and exists (select 1 from public.team_players tp where tp.team_id = t.id and tp.season_id = s.id)
    union all
    select public.safe_file_name('תשלומים – ' || replace(s.label, '/', '-')) || '.xlsx', 100000 from s) x
$$;

-- ───────────────────────── F. One change a person made, its value, and what accepting it does ─────────────────────────
-- What the system says now for the cell of a change.
create or replace function public.workbook_system_value(p_edit uuid) returns text
language sql stable security definer set search_path = public, extensions as $$
  select case when w.kind = 'contracts' then (select public.contract_value(c, e.field) from public.contracts c where c.id = e.contract_id)
              else (select coalesce(sum(p.amount_agorot) filter (where p.source = 'manual'), max(p.amount_agorot) filter (where p.source = 'sheet'))::bigint::text
                      from public.payments p where p.project_id = e.project_id and p.season_id = w.season_id and p.player_id = e.player_id and p.month = e.month) end
    from public.workbook_edits e join public.workbooks w on w.id = e.workbook_id where e.id = p_edit
$$;

-- The data of the finding on the review list.
create or replace function public.workbook_edit_data(p_edit uuid) returns jsonb
language sql stable security definer set search_path = public, extensions as $$
  select jsonb_strip_nulls(jsonb_build_object('edit_id', e.id, 'reason', e.reason, 'workbook', w.name, 'book', w.kind,
           'field', case when w.kind = 'payments' and e.field like 'm:%' then 'paid_agorot' else e.field end, 'month', e.month,
           'workbook_value', e.workbook_value, 'system_value', public.workbook_system_value(e.id), 'base_value', e.base_value, 'raw', e.raw,
           'why', e.details->>'why', 'problems', e.details->'problems', 'edited_by', e.edited_by, 'edited_at', e.edited_at))
    from public.workbook_edits e join public.workbooks w on w.id = e.workbook_id where e.id = p_edit
$$;

-- A change of a workbook as a person's decision: a contract field through contract_update_inner (the claim of a
-- person, kept through every load), a month's payment as a manual payment so that the month shows the workbook's sum.
-- The audit line says it came from the workbook. p_how: auto (workbook_edits = 'apply') or accept (a person on the
-- review list; the caller checks the rights).
create or replace function public.workbook_edit_apply(p_edit uuid, p_how text) returns void
language plpgsql security definer set search_path = public, extensions as $$
declare e public.workbook_edits; w public.workbooks; v_t bigint; v_m bigint; v_rows jsonb; v_note text;
begin
  select * into e from public.workbook_edits where id = p_edit for update;
  if e.id is null then raise exception 'err.not_found'; end if;
  if e.reason in ('invalid', 'structure') or e.workbook_value is null then raise exception 'err.no_accept'; end if;
  if e.status not in ('pending', 'applied') then raise exception 'err.review_already_decided'; end if;
  select * into w from public.workbooks where id = e.workbook_id;
  if w.kind = 'contracts' then
    if e.contract_id is null or not exists (select 1 from public.contracts where id = e.contract_id and project_id = e.project_id) then raise exception 'err.not_found'; end if;
    perform public.contract_update_inner(e.contract_id, jsonb_build_object(e.field, e.workbook_value));
  else
    v_t := e.workbook_value::bigint;
    if v_t < 0 then raise exception 'err.amount_invalid'; end if;
    select (sum(amount_agorot) filter (where source = 'manual'))::bigint, coalesce(jsonb_agg(jsonb_build_object('id', id, 'amount', amount_agorot, 'paid_on', paid_on, 'note', note)) filter (where source = 'manual'), '[]')
      into v_m, v_rows from public.payments where project_id = e.project_id and season_id = w.season_id and player_id = e.player_id and month = e.month;
    v_note := left('מחוברת Excel של המערכת' || coalesce(' (' || e.edited_by || ')', ''), 200);
    if v_m is null or v_t > v_m then
      insert into public.payments (project_id, player_id, season_id, month, amount_agorot, source, note, created_by)
      values (e.project_id, e.player_id, w.season_id, e.month, v_t - coalesce(v_m, 0), 'manual', v_note, auth.uid());
    elsif v_t < v_m then
      -- lower than what was recorded: only a person, on the review list, replaces the month's recorded payments
      if p_how <> 'accept' then raise exception 'err.workbook_lower'; end if;
      delete from public.payments where project_id = e.project_id and season_id = w.season_id and player_id = e.player_id and month = e.month and source = 'manual';
      insert into public.payments (project_id, player_id, season_id, month, amount_agorot, source, note, created_by)
      values (e.project_id, e.player_id, w.season_id, e.month, v_t, 'manual', v_note, auth.uid());
    end if;
  end if;
  update public.workbook_edits set status = 'applied', applied_how = p_how, decided_at = now() where id = e.id;
  insert into public.audit_log (project_id, actor, action, entity, entity_id, detail)
  values (e.project_id, auth.uid(), 'workbook.apply', case when w.kind = 'contracts' then 'contract' else 'payment' end,
          coalesce(e.contract_id::text, e.player_id::text),
          jsonb_strip_nulls(jsonb_build_object('from', 'workbook', 'workbook', w.name, 'field', e.field, 'month', e.month, 'value', e.workbook_value,
                                               'before', e.system_value, 'edited_by', e.edited_by, 'edited_at', e.edited_at, 'how', p_how,
                                               'replaced', case when w.kind = 'payments' and v_t < v_m then v_rows end)));
  perform public.review_after(e.project_id);
end $$;

-- dismiss / done / reopen of a change: the workbook gets the system's value back at the next write
create or replace function public.workbook_edit_mark(p_edit uuid, p_action text) returns void
language plpgsql security definer set search_path = public, extensions as $$
declare e public.workbook_edits;
begin
  select * into e from public.workbook_edits where id = p_edit for update;
  if e.id is null then return; end if;
  if p_action = 'reopen' then
    if e.status in ('dismissed', 'done', 'applied') then update public.workbook_edits set status = 'pending', decided_at = null where id = e.id; end if;
  elsif p_action in ('dismiss', 'done') and e.status = 'pending' then
    update public.workbook_edits set status = case p_action when 'dismiss' then 'dismissed' else 'done' end, decided_at = now() where id = e.id;
  end if;
  update public.workbooks set force_write = true, updated_at = now() where id = e.workbook_id;
end $$;

-- Is a value of a workbook acceptable at all? Null: yes; else why not (the screen says it in words).
create or replace function public.workbook_invalid(p_type text, p_field text, p_value text, p_bad text) returns text
language plpgsql stable set search_path = public, extensions as $$
declare n numeric; d date; v_cap bigint;
begin
  if p_bad is not null then return case p_type when 'date' then 'date' when 'yesno' then 'yesno' else 'number' end; end if;
  if p_value is null then return 'cleared'; end if;
  begin
    if p_type = 'money' then
      n := p_value::numeric;
      if n <> round(n) then return 'number'; end if;
      if n < 0 then return 'negative'; end if;
      v_cap := case when p_field = 'season_total_agorot' then coalesce(nullif(public.doc_config('workbook_cap_season_agorot'), '')::bigint, 600000000)
                    else coalesce(nullif(public.doc_config('workbook_cap_month_agorot'), '')::bigint, 50000000) end;
      if n > v_cap then return 'cap'; end if;
    elsif p_type = 'num' then
      n := p_value::numeric;
      if n < 0 then return 'negative'; end if;
      if n > 12 or n * 100 <> round(n * 100) then return 'range'; end if;
    elsif p_type = 'date' then
      d := p_value::date;
      if d < date '2000-01-01' or d > date '2100-12-31' then return 'range'; end if;
    elsif p_type = 'yesno' then
      if p_value not in ('true', 'false') then return 'yesno'; end if;
    end if;
  exception when others then return case p_type when 'date' then 'date' else 'number' end;
  end;
  return null;
end $$;

-- ───────────────────────── G. The function's way in (service role) ─────────────────────────
-- The write step of a run. Nothing when the switch is off (the function then sends nothing to Microsoft but reads).
-- Runs the chain of the manual load once (as sync_finish would) so the workbooks carry this run's values, makes the
-- workbook rows, and gives the known files to check.
create or replace function public.workbook_start(p_run uuid) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare r public.sync_runs := public.sync_run_live(p_run); s public.sync_state; v_link jsonb;
begin
  if r.mode <> 'sync' or coalesce(public.doc_config('sync_write'), 'off') <> 'on' then return jsonb_build_object('on', false); end if;
  if not r.chain_done and r.files_new + r.files_changed + r.files_removed + r.files_moved + r.files_uploaded + r.sheets_read > 0 then
    perform set_config('app.review_hold', 'on', true);
    v_link := public.files_link_players_inner(r.project_id);
    perform public.contracts_build_inner(r.project_id);
    perform public.payments_from_sheets_inner(r.project_id);
    perform set_config('app.review_hold', 'off', true);
    perform public.review_build_inner(r.project_id);
    update public.sync_runs set chain_done = true, players_linked = coalesce((v_link->>'linked')::int, 0), folders_unmatched = coalesce((v_link->>'unknown')::int, 0)
     where id = r.id;
  end if;
  perform public.workbooks_ensure(r.project_id);
  select * into s from public.sync_state where project_id = r.project_id;
  return jsonb_build_object('on', true, 'folder_name', public.workbook_folder_name(), 'club_folder_id', s.folder_item_id, 'system_folder_id', s.system_folder_id,
    'known', coalesce((select jsonb_agg(jsonb_build_object('key', w.key, 'name', w.name, 'item_id', w.item_id, 'etag', w.etag, 'read_etag', w.read_etag,
                                                           'layout', w.layout, 'sheet', case when w.kind = 'contracts' then 'חוזים' else 'תשלומים' end) order by w.key)
                         from public.workbooks w where w.project_id = r.project_id and w.state <> 'retired' and w.item_id is not null), '[]'::jsonb));
end $$;

-- The sub-folder "Hadera Next" was found or made: its id (the function's guard writes only into it).
create or replace function public.workbook_folder(p_run uuid, p_item text) returns void
language plpgsql security definer set search_path = public, extensions as $$
declare r public.sync_runs := public.sync_run_live(p_run);
begin
  if coalesce(public.doc_config('sync_write'), 'off') <> 'on' then raise exception 'err.sync_write_off'; end if;
  if coalesce(p_item, '') = '' then raise exception 'err.value_invalid'; end if;
  update public.sync_state set system_folder_id = p_item where project_id = r.project_id;
end $$;

-- A workbook's file is gone from the sub-folder (a person deleted or moved it): it is written again as a new file.
create or replace function public.workbook_gone(p_run uuid, p_key text) returns void
language plpgsql security definer set search_path = public, extensions as $$
declare r public.sync_runs := public.sync_run_live(p_run);
begin
  update public.workbooks set item_id = null, etag = null, read_etag = null, state = 'missing', force_write = true, updated_at = now()
   where project_id = r.project_id and key = p_key;
end $$;

-- What was read back from a workbook whose eTag changed, and the three-way comparison of every cell:
--   B what the system wrote last (snapshot) · W what the workbook says now · S what the system says now.
-- p_read: {problems: [code], rows: [{id, cells: {key: canonical | null}, bad: {key: raw text}}]} (the reader of the
-- function, by the layout written last). p_by / p_at: lastModifiedBy's display name and lastModifiedDateTime.
create or replace function public.workbook_read(p_run uuid, p_key text, p_etag text, p_by text, p_at timestamptz, p_read jsonb) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare r public.sync_runs := public.sync_run_live(p_run); w public.workbooks; v_mode text; v_snap jsonb; v_cur jsonb; v_curmap jsonb;
  v_by text := left(nullif(regexp_replace(trim(coalesce(p_by, '')), '[[:cntrl:]]', '', 'g'), ''), 120);
  v_problems jsonb := '[]'::jsonb; v_ids text[]; v_read jsonb; x record; f text; v_type text; b text; v text; v_bad text; s text; v_why text; v_reason text;
  v_cid uuid; v_month date; v_edit uuid; v_del int; v_add int; v_chg int; v_dup int; v_other jsonb := '[]'::jsonb; v_types jsonb; v_titles jsonb;
  v_n_new int := 0; v_n_applied int := 0; v_n_invalid int := 0; v_struct boolean := false; v_m bigint; v_names jsonb;
begin
  if coalesce(public.doc_config('sync_write'), 'off') <> 'on' then raise exception 'err.sync_write_off'; end if;
  if p_read is null or jsonb_typeof(p_read) <> 'object' or jsonb_typeof(p_read->'rows') <> 'array' then raise exception 'err.value_invalid'; end if;
  select * into w from public.workbooks where project_id = r.project_id and key = p_key for update;
  if w.id is null then raise exception 'err.not_found'; end if;
  v_mode := case when coalesce(public.doc_config('workbook_edits'), 'review') = 'apply' then 'apply' else 'review' end;
  v_snap := w.snapshot;
  v_cur := public.workbook_content(w, false);
  select coalesce(jsonb_object_agg(c->>'id', c), '{}'::jsonb) into v_curmap from jsonb_array_elements(v_cur->'rows') c;
  select jsonb_object_agg(l->>'key', l->>'type'), jsonb_object_agg(l->>'key', l->>'title') into v_types, v_titles from jsonb_array_elements(coalesce(w.layout, v_cur->'layout')) l;
  select coalesce(jsonb_object_agg(o.kk, o.vv->'name'), '{}'::jsonb) into v_names from jsonb_each(coalesce(v_snap->'o', '{}'::jsonb)) o(kk, vv);

  -- ───── the structure: the reader's own findings, the ids, the cells nobody may change ─────
  if jsonb_typeof(p_read->'problems') = 'array' then v_problems := p_read->'problems'; end if;
  if v_snap is null then v_problems := v_problems || '"unknown"'::jsonb; end if;
  v_ids := array(select jsonb_array_elements_text(coalesce(v_snap->'ids', '[]'::jsonb)));
  select count(*) filter (where not (i = any (array(select rr->>'id' from jsonb_array_elements(p_read->'rows') rr where rr->>'id' is not null))))
    into v_del from unnest(v_ids) i;
  select count(*) filter (where rr->>'id' is null), count(*) filter (where rr->>'id' is not null and not (rr->>'id' = any (v_ids)))
    into v_add, v_chg from jsonb_array_elements(p_read->'rows') rr;
  select count(*) into v_dup from (select rr->>'id' from jsonb_array_elements(p_read->'rows') rr where rr->>'id' is not null group by 1 having count(*) > 1) q;
  if v_snap is not null then
    for x in select rr as row from jsonb_array_elements(p_read->'rows') rr where rr->>'id' = any (v_ids) loop
      for f in select k from jsonb_object_keys(coalesce(v_snap->'o'->(x.row->>'id'), '{}'::jsonb)) k loop
        if (x.row->'bad') ? f or (x.row->'cells'->>f) is distinct from (v_snap->'o'->(x.row->>'id')->>f) then
          v_other := v_other || jsonb_build_object('row', coalesce(v_names->>(x.row->>'id'), x.row->>'id'), 'column', coalesce(v_titles->>f, f));
        end if;
      end loop;
    end loop;
  end if;
  if v_del > 0 then v_problems := v_problems || jsonb_build_object('deleted', v_del); end if;
  if v_add > 0 then v_problems := v_problems || jsonb_build_object('added', v_add); end if;
  if v_chg > 0 or v_dup > 0 then v_problems := v_problems || jsonb_build_object('ids', v_chg + v_dup); end if;
  if jsonb_array_length(v_other) > 0 then
    v_problems := v_problems || jsonb_build_object('cells', jsonb_array_length(v_other), 'examples', (select jsonb_agg(e) from (select e from jsonb_array_elements(v_other) e limit 5) q));
  end if;

  perform set_config('app.review_hold', 'on', true);
  if jsonb_array_length(v_problems) > 0 then
    -- nothing is taken from it; one finding (the open one is brought up to date), and it is written again
    v_struct := true;
    update public.workbook_edits set details = jsonb_build_object('problems', v_problems), edited_by = v_by, edited_at = p_at
     where workbook_id = w.id and reason = 'structure' and status = 'pending' returning id into v_edit;
    if v_edit is null then
      insert into public.workbook_edits (project_id, workbook_id, reason, details, edited_by, edited_at)
      values (r.project_id, w.id, 'structure', jsonb_build_object('problems', v_problems), v_by, p_at);
      v_n_new := 1;
    end if;
  else
    for x in select rr as row from jsonb_array_elements(p_read->'rows') rr loop
      v_cid := nullif(v_curmap->(x.row->>'id')->>'cid', '')::uuid;
      for f in select k from jsonb_object_keys(coalesce(v_snap->'e'->(x.row->>'id'), '{}'::jsonb)) k loop
        v_type := v_types->>f;
        b := v_snap->'e'->(x.row->>'id')->>f;
        v := x.row->'cells'->>f;
        v_bad := x.row->'bad'->>f;
        v_month := case when f like 'm:%' then to_date(substr(f, 3) || '-01', 'YYYY-MM-DD') end;
        if v_bad is null and v is not distinct from b then
          -- back to what was written: a change of this cell that waited for the next write is withdrawn
          update public.workbook_edits set status = 'gone' where workbook_id = w.id and row_id = x.row->>'id' and field = f and status = 'pending'
             and created_at > coalesce(w.written_at, '-infinity'::timestamptz);
          continue;
        end if;
        s := v_curmap->(x.row->>'id')->'cells'->>f;
        v_why := public.workbook_invalid(v_type, f, v, v_bad);
        if v_why is not null then v_reason := 'invalid';
        elsif v is not distinct from s then
          continue;                                         -- the system already says the same
        elsif s is distinct from b then v_reason := 'both';  -- the system changed too since the last write
        elsif v_mode = 'review' then v_reason := 'edit';
        elsif w.kind = 'contracts' and public.contract_decider(v_cid, f) = 'document' then v_reason := 'contradicts_doc';
        else
          v_reason := 'apply';
          if w.kind = 'payments' then
            select (sum(amount_agorot) filter (where source = 'manual'))::bigint into v_m
              from public.payments where project_id = r.project_id and season_id = w.season_id and player_id = (x.row->>'id')::uuid and month = v_month;
            if v_m is not null and v::bigint < v_m then v_reason := 'lower'; end if;
          end if;
        end if;
        -- the same value of the same cell was already taken in since the last write: nothing new
        continue when exists (select 1 from public.workbook_edits e where e.workbook_id = w.id and e.row_id = x.row->>'id' and e.field = f
                                 and e.workbook_value is not distinct from case when v_reason = 'invalid' then null else v end
                                 and e.raw is not distinct from case when v_reason = 'invalid' then coalesce(v_bad, v) end
                                 and e.created_at > coalesce(w.written_at, '-infinity'::timestamptz) and e.status <> 'gone');
        -- another value of the same cell that waited gives way to this one
        update public.workbook_edits set status = 'gone' where workbook_id = w.id and row_id = x.row->>'id' and field = f and status = 'pending';
        insert into public.workbook_edits (project_id, workbook_id, reason, player_id, contract_id, row_id, field, month, base_value, workbook_value, system_value, raw,
                                           details, edited_by, edited_at)
        values (r.project_id, w.id, case when v_reason = 'apply' then 'edit' else v_reason end, (x.row->>'id')::uuid, v_cid, x.row->>'id', f, v_month, b,
                case when v_reason = 'invalid' then null else v end, s, case when v_reason = 'invalid' then coalesce(v_bad, v) end,
                case when v_why is not null then jsonb_build_object('why', v_why) else '{}'::jsonb end, v_by, p_at)
        returning id into v_edit;
        v_n_new := v_n_new + 1;
        if v_reason = 'invalid' then v_n_invalid := v_n_invalid + 1; end if;
        if v_reason = 'apply' then perform public.workbook_edit_apply(v_edit, 'auto'); v_n_applied := v_n_applied + 1; end if;
      end loop;
    end loop;
  end if;
  update public.workbooks set read_etag = p_etag, read_at = now(), last_modified_by = v_by, last_modified_at = p_at,
         state = case when v_struct then 'damaged'
                      when exists (select 1 from public.workbook_edits e where e.workbook_id = w.id and e.status = 'pending') then 'edited' else state end,
         force_write = force_write or v_struct or v_n_invalid > 0, updated_at = now()
   where id = w.id;
  update public.sync_runs set workbooks = workbooks || jsonb_build_object('read', coalesce((workbooks->>'read')::int, 0) + 1,
         'edits', coalesce((workbooks->>'edits')::int, 0) + v_n_new, 'applied', coalesce((workbooks->>'applied')::int, 0) + v_n_applied) where id = r.id;
  perform set_config('app.review_hold', 'off', true);
  perform public.review_build_inner(r.project_id);
  return jsonb_build_object('edits', v_n_new, 'applied', v_n_applied, 'invalid', v_n_invalid, 'structure', v_struct);
end $$;

-- What to write now: every workbook whose content changed since it was written (or that must be written again), once a
-- run. The content goes to the function whole; what is kept to compare with later is kept until the write is confirmed.
create or replace function public.workbook_plan(p_run uuid) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare r public.sync_runs := public.sync_run_live(p_run); w public.workbooks; v_c jsonb; v_hash text; v_out jsonb := '[]'::jsonb;
begin
  if coalesce(public.doc_config('sync_write'), 'off') <> 'on' then raise exception 'err.sync_write_off'; end if;
  for w in select * from public.workbooks where project_id = r.project_id and state <> 'retired' and plan_run is distinct from p_run order by kind, name for update loop
    v_c := public.workbook_content(w, true);
    v_hash := md5(v_c::text);
    continue when w.item_id is not null and w.written_hash = v_hash and not w.force_write;
    update public.workbooks set plan_hash = v_hash, plan_snapshot = public.workbook_snapshot(v_c), plan_layout = v_c->'layout', plan_run = p_run where id = w.id;
    v_out := v_out || jsonb_build_object('key', w.key, 'name', w.name, 'item_id', w.item_id, 'etag', coalesce(w.read_etag, w.etag), 'hash', v_hash, 'content', v_c);
  end loop;
  return v_out;
end $$;

-- A workbook was written (the eTag SharePoint gave back): what was written is what is compared with from now on.
create or replace function public.workbook_written(p_run uuid, p_key text, p_item text, p_etag text, p_hash text) returns void
language plpgsql security definer set search_path = public, extensions as $$
declare r public.sync_runs := public.sync_run_live(p_run); w public.workbooks;
begin
  select * into w from public.workbooks where project_id = r.project_id and key = p_key for update;
  if w.id is null or w.plan_run is distinct from p_run or w.plan_hash is distinct from p_hash then raise exception 'err.not_found'; end if;
  if coalesce(p_item, '') = '' then raise exception 'err.value_invalid'; end if;
  update public.workbooks set item_id = p_item, etag = p_etag, read_etag = p_etag, written_hash = p_hash, snapshot = plan_snapshot, layout = plan_layout,
         written_at = clock_timestamp(), force_write = false, skips = 0, last_error = null,
         state = case when exists (select 1 from public.workbook_edits e where e.workbook_id = w.id and e.status = 'pending') then 'edited' else 'written' end,
         updated_at = now()
   where id = w.id;
  update public.sync_runs set workbooks = workbooks || jsonb_build_object('written', coalesce((workbooks->>'written')::int, 0) + 1) where id = r.id;
end $$;

-- Not written this time: open in Excel or locked (409 / 412 / 423), or a write that failed. The next run tries again.
create or replace function public.workbook_skipped(p_run uuid, p_key text, p_code text) returns void
language plpgsql security definer set search_path = public, extensions as $$
declare r public.sync_runs := public.sync_run_live(p_run); v_code text := case when p_code ~ '^err\.[a-z_]+$' then p_code else 'err.sync_unknown' end;
begin
  update public.workbooks set state = case when v_code = 'err.workbook_locked' then 'locked' else 'error' end, skips = skips + 1, last_error = v_code,
         plan_run = null, updated_at = now()
   where project_id = r.project_id and key = p_key;
  update public.sync_runs set workbooks = workbooks || jsonb_build_object('skipped', coalesce((workbooks->>'skipped')::int, 0) + 1) where id = r.id;
end $$;

-- ───────────────────────── H. The run's end: the chain once ─────────────────────────
-- sync_finish of 080000; the chain of the manual load is not run again when the write step already ran it this run.
create or replace function public.sync_finish(p_run uuid, p_stats jsonb) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare r public.sync_runs := public.sync_run_live(p_run); v_status text := coalesce(p_stats->>'status', 'ok'); v_code text := nullif(p_stats->>'error_code', '');
  v_graph text := left(nullif(p_stats->>'graph_code', ''), 80); v_link jsonb; v_q jsonb := '{}'::jsonb; v_changes int; v_worked boolean;
begin
  if v_code = 'err.sync_not_set_up' then v_status := 'not_set_up'; end if;
  if v_status not in ('ok', 'partial', 'failed', 'not_set_up') then raise exception 'err.value_invalid'; end if;
  if v_code is not null and v_code !~ '^err\.[a-z_]+$' then v_code := 'err.sync_unknown'; end if;
  if v_graph is not null and v_graph !~ '^[A-Za-z0-9_.-]+$' then v_graph := null; end if;
  v_worked := r.mode = 'sync' and not r.chain_done and (r.files_new + r.files_changed + r.files_removed + r.files_moved + r.files_uploaded + r.sheets_read > 0);
  if v_worked then
    -- the chain of the manual load (src/lib/load.ts), once; the review list is rebuilt once at the end
    perform set_config('app.review_hold', 'on', true);
    v_link := public.files_link_players_inner(r.project_id);
    perform public.contracts_build_inner(r.project_id);
    perform public.payments_from_sheets_inner(r.project_id);
    perform set_config('app.review_hold', 'off', true);
    perform public.review_build_inner(r.project_id);
  end if;
  if r.mode = 'sync' and v_status in ('ok', 'partial') then v_q := public.sync_reads_queue_inner(r.project_id); end if;
  update public.sync_runs set status = v_status, finished_at = now(), error_code = v_code, graph_code = v_graph, error = v_code,
         steps = case when jsonb_typeof(p_stats->'steps') = 'array' then p_stats->'steps' end,
         files_failed = greatest(coalesce((p_stats->>'files_failed')::int, 0), 0),
         duration_ms = coalesce((p_stats->>'duration_ms')::int, (extract(epoch from now() - started_at) * 1000)::int),
         players_linked = case when v_link is null then players_linked else coalesce((v_link->>'linked')::int, 0) end,
         folders_unmatched = case when v_link is null then folders_unmatched else coalesce((v_link->>'unknown')::int, 0) end,
         contracts_queued = coalesce((v_q->>'queued')::int, 0), contracts_waiting = coalesce((v_q->>'waiting')::int, 0)
   where id = r.id returning * into r;
  if v_status = 'not_set_up' then
    update public.sync_state set connection = 'not_configured', not_set_up_at = now(), last_error_code = v_code,
           missing = array(select m from unnest(array['tenant', 'client', 'secret']) m
                            where m in (select jsonb_array_elements_text(case when jsonb_typeof(p_stats->'missing') = 'array' then p_stats->'missing' else '[]'::jsonb end))),
           last_check = case when r.mode = 'check' then r.steps else last_check end, checked_at = case when r.mode = 'check' then now() else checked_at end
     where project_id = r.project_id;
  elsif v_status = 'failed' then
    update public.sync_state set last_check = case when r.mode = 'check' then r.steps else last_check end,
           checked_at = case when r.mode = 'check' then now() else checked_at end, not_set_up_at = null, missing = null where project_id = r.project_id;
    perform public.sync_failed_inner(r.project_id, r.id, coalesce(v_code, 'err.sync_unknown'), v_graph);
  else
    update public.sync_state set connection = 'ok', last_ok_at = now(), last_sync_at = case when r.mode = 'sync' then now() else last_sync_at end,
           last_error = null, last_error_code = null, last_graph_code = null, fail_streak = 0, error_notified = false, not_set_up_at = null, missing = null,
           last_check = case when r.mode = 'check' then r.steps else last_check end, checked_at = case when r.mode = 'check' then now() else checked_at end
     where project_id = r.project_id;
  end if;
  v_changes := r.files_new + r.files_changed;
  if r.mode = 'sync' and v_changes > 0 then
    perform public.ai_notify(r.project_id, 'sync.changes', 'sync.changes:' || r.id::text,
                             jsonb_build_object('n', v_changes, 'queued', r.contracts_queued, 'waiting', r.contracts_waiting), '/sync');
  end if;
  return jsonb_build_object('status', r.status, 'queued', r.contracts_queued, 'waiting', r.contracts_waiting);
end $$;

-- ───────────────────────── I. Settings and what the Sync screen shows ─────────────────────────
-- sync_settings_get of 120000 with two keys more: write (the switch) and workbook_edits ('review' | 'apply').
create or replace function public.sync_settings_get() returns jsonb
language sql stable security definer set search_path = public, extensions as $$
  select jsonb_build_object(
    'host', coalesce(public.doc_config('sp_host'), ''), 'site_path', coalesce(public.doc_config('sp_site_path'), ''),
    'library', coalesce(public.doc_config('sp_library'), ''), 'folder', coalesce(public.doc_config('sp_folder'), ''),
    'every_minutes', coalesce(nullif(public.doc_config('sync_every_minutes'), '')::int, 15),
    'auto_read_per_day', coalesce(nullif(public.doc_config('sync_auto_read_per_day'), '')::int, 10),
    'auto', coalesce(public.doc_config('sync_auto'), 'off') = 'on',
    'write', coalesce(public.doc_config('sync_write'), 'off') = 'on',
    'workbook_edits', case when coalesce(public.doc_config('workbook_edits'), 'review') = 'apply' then 'apply' else 'review' end)
$$;

-- sync_settings_set of 120000 with two keys more, owner and admin only (as every setting), each change audited.
create or replace function public.sync_settings_set(p jsonb) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare v_proj uuid := public.my_project(); k text; v text; v_moved boolean := false; v_n int;
begin
  if not public.is_admin() then raise exception 'err.admin_only'; end if;
  if p is null or jsonb_typeof(p) <> 'object' then raise exception 'err.value_invalid'; end if;
  for k in select jsonb_object_keys(p) loop
    v := trim(coalesce(p->>k, ''));
    if k = 'every_minutes' then
      begin v_n := v::int; exception when others then raise exception 'err.sync_every_invalid'; end;
      if v_n is null or v_n < 5 or v_n > 1440 then raise exception 'err.sync_every_invalid'; end if;
      insert into public.system_config (key, value) values ('sync_every_minutes', v_n::text) on conflict (key) do update set value = excluded.value;
    elsif k = 'auto_read_per_day' then
      begin v_n := v::int; exception when others then raise exception 'err.sync_reads_invalid'; end;
      if v_n is null or v_n < 0 or v_n > 200 then raise exception 'err.sync_reads_invalid'; end if;
      insert into public.system_config (key, value) values ('sync_auto_read_per_day', v_n::text) on conflict (key) do update set value = excluded.value;
    elsif k = 'auto' then
      -- the clock: on or paused (sync_tick_inner of 090000 starts nothing while it is off)
      if jsonb_typeof(p->k) <> 'boolean' then raise exception 'err.sync_auto_invalid'; end if;
      insert into public.system_config (key, value) values ('sync_auto', case when (p->>k)::boolean then 'on' else 'off' end)
      on conflict (key) do update set value = excluded.value;
    elsif k = 'write' then
      -- the system's own workbooks in the sub-folder: written only while this is on
      if jsonb_typeof(p->k) <> 'boolean' then raise exception 'err.sync_write_invalid'; end if;
      insert into public.system_config (key, value) values ('sync_write', case when (p->>k)::boolean then 'on' else 'off' end)
      on conflict (key) do update set value = excluded.value;
    elsif k = 'workbook_edits' then
      if jsonb_typeof(p->k) <> 'string' or v not in ('review', 'apply') then raise exception 'err.workbook_edits_invalid'; end if;
      insert into public.system_config (key, value) values ('workbook_edits', v) on conflict (key) do update set value = excluded.value;
    elsif k in ('host', 'site_path', 'library', 'folder') then
      v := trim(both '/' from v);
      if k = 'host' and v !~ '^[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+$' then raise exception 'err.sync_host_invalid'; end if;
      if k in ('library', 'folder') and v = '' then raise exception 'err.sync_folder_invalid'; end if;
      if length(v) > 300 or v ~ '[\\:*?"<>|#%]' then raise exception 'err.sync_folder_invalid'; end if;
      if v is distinct from public.doc_config('sp_' || k) then
        insert into public.system_config (key, value) values ('sp_' || k, v) on conflict (key) do update set value = excluded.value;
        v_moved := true;
        if k = 'folder' then update public.projects set sharepoint_root = split_part(v, '/', array_length(string_to_array(v, '/'), 1)) where id = v_proj; end if;
      end if;
    else
      raise exception 'err.value_invalid';
    end if;
  end loop;
  if v_moved then
    update public.sync_state set site_id = null, drive_id = null, folder_item_id = null, delta_link = null, next_link = null,
           round_id = null, round_full = false, system_folder_id = null where project_id = v_proj;
  end if;
  perform public.audit('sync.settings', 'project', v_proj::text, p);
  return public.sync_settings_get();
end $$;

-- sync_status of 080000 with one key more: the workbooks of the system (what will be made, where, and their state).
create or replace function public.sync_status() returns jsonb
language plpgsql stable security definer set search_path = public, extensions as $$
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
               r.files_moved, r.files_uploaded, r.files_failed, r.bytes_downloaded, r.sheets_read, r.rows_read, r.contracts_queued, r.contracts_waiting,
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
end $$;

-- ───────────────────────── J. The review list: the new kinds ─────────────────────────
-- review_area of 050000 with two kinds more: a change in a contracts workbook (contracts) and in the payments
-- workbook (payments). Two kinds, one meaning, because who may see and decide follows the kind alone.
create or replace function public.review_area(p_kind text) returns text language sql immutable set search_path = public, extensions as $$
  select case
    when p_kind in ('paid_no_contract', 'payment_overdue', 'payment_differs', 'workbook_pay_edit') then 'payments'
    when p_kind in ('folder_unmatched', 'sheets_differ', 'sheet_vs_doc', 'doc_differs', 'doc_fill', 'doc_failed', 'doc_minor_unsigned',
                    'signed_no_file', 'needs_contract', 'contract_ending', 'option_deadline', 'workbook_edit') then 'contracts'
    else 'players' end
$$;

-- review_build_inner of 050000, with one addition: the changes made in the system's workbooks that wait for a decision.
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
end $$;

-- review_decide_one of 050000, with the new kinds: accept takes the workbook's value as a person's decision (with the
-- audit line saying it came from the workbook); dismiss and done keep the system's value (the workbook gets it back at
-- the next write); reopen puts the change back on the list.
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
end $$;

-- review_decide_many of 050000: accept also on the workbook changes that carry a value (not an unreadable value, not a
-- damaged workbook), and never two different values for one field of one contract, whichever kind brings them.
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
    if exists (select 1 from public.review_items i where i.id = any (p_ids)
                and (i.kind not in ('doc_fill', 'doc_differs', 'name_check', 'workbook_edit', 'workbook_pay_edit')
                     or (i.kind in ('workbook_edit', 'workbook_pay_edit') and coalesce(i.data->>'reason', '') in ('invalid', 'structure')))) then
      raise exception 'err.bulk_accept_kind';
    end if;
    if exists (select 1 from public.review_items i where i.id = any (p_ids) and i.kind in ('doc_fill', 'doc_differs', 'workbook_edit')
                group by i.contract_id, i.data->>'field'
               having count(distinct case when i.kind = 'workbook_edit' then i.data->>'workbook_value' else i.data->>'norm' end) > 1) then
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

comment on column assistant.review.kind is 'Finding kind: payment_overdue, paid_no_contract, doc_differs, sheet_vs_doc, sheets_differ, doc_fill, signed_no_file, needs_contract, contract_ending, option_deadline, doc_minor_unsigned, doc_failed, payment_differs, folder_unmatched, name_check, workbook_edit (a change in a contracts workbook of the system), workbook_pay_edit (a change in its payments workbook)';

-- ───────────────────────── Rights ─────────────────────────
-- the Edge Function's calls: service role only
revoke execute on function public.workbook_start(uuid), public.workbook_folder(uuid,text), public.workbook_gone(uuid,text),
  public.workbook_read(uuid,text,text,text,timestamptz,jsonb), public.workbook_plan(uuid), public.workbook_written(uuid,text,text,text,text),
  public.workbook_skipped(uuid,text,text) from public, anon, authenticated;
grant execute on function public.workbook_start(uuid), public.workbook_folder(uuid,text), public.workbook_gone(uuid,text),
  public.workbook_read(uuid,text,text,text,timestamptz,jsonb), public.workbook_plan(uuid), public.workbook_written(uuid,text,text,text,text),
  public.workbook_skipped(uuid,text,text) to service_role;
-- the database's own helpers: nobody calls them from outside
revoke execute on function public.workbook_folder_name(), public.workbook_path(text), public.contracts_list_inner(uuid,uuid), public.payments_table_inner(uuid,uuid),
  public.contract_update_inner(uuid,jsonb), public.contract_decider(uuid,text), public.workbook_month_title(date), public.workbook_months(uuid),
  public.workbook_columns(text,uuid), public.workbook_contract_rows(uuid,uuid), public.workbook_payment_rows(uuid,uuid), public.workbook_explain(text,text),
  public.workbook_content(public.workbooks,boolean), public.workbook_snapshot(jsonb), public.workbooks_ensure(uuid), public.workbook_names(uuid),
  public.workbook_system_value(uuid), public.workbook_edit_data(uuid), public.workbook_edit_apply(uuid,text), public.workbook_edit_mark(uuid,text),
  public.workbook_invalid(text,text,text,text)
  from public, anon, authenticated, service_role;
-- the screens (as before)
revoke execute on function public.contracts_list(uuid), public.payments_table(uuid), public.contract_update(uuid,jsonb), public.sync_status(),
  public.sync_settings_set(jsonb), public.files_register(jsonb), public.review_decide_many(uuid[],text,text) from public, anon;
grant execute on function public.contracts_list(uuid), public.payments_table(uuid), public.contract_update(uuid,jsonb), public.sync_status(),
  public.sync_settings_set(jsonb), public.files_register(jsonb), public.review_decide_many(uuid[],text,text) to authenticated;

-- ───────────────────────── Row level security ─────────────────────────
alter table public.workbooks enable row level security;
alter table public.workbook_edits enable row level security;
-- no policy: the Sync screen reads them through sync_status, the review list through review_list
revoke all on public.workbooks, public.workbook_edits from anon, authenticated;

comment on table public.workbooks is 'The system''s own Excel workbooks in the sub-folder "Hadera Next" of the club''s SharePoint folder: what was written last, to compare with what is read back';
comment on table public.workbook_edits is 'Changes a person made in a workbook of the system, as read back: applied, or waiting on the review list';

select public.lock_api();
