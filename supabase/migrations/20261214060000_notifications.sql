-- Hadera Next · stage 7 · notifications: the bell inside the system, and Web Push to the phone
-- A. Rights evaluated for a given user (can_user and friends): a notification reaches only someone who may see its area,
--    exactly as the screens decide it for the person signed in.
-- B. The kinds of notification (notification_types), each person's choices (notification_prefs), the club's defaults
--    (project_notification_defaults), the notifications themselves (codes and data, never words), and a dedupe key per
--    person and event (notification_once) so the same event never notifies twice.
-- C. notify_events / notify_build_inner: what is due now, for whom. Run by pg_cron every 15 minutes (notify_tick) and, for a
--    new finding of the review list, at once (a trigger on review_items: the finding is inserted, its notifications follow
--    in the same transaction).
-- D. Web Push: the devices (push_subscriptions), the outbox (push_outbox), single-use tickets per batch (notify_batches),
--    and the key pair (push_keys), made by the Edge Function notify-dispatch on first use. The private key is read only by
--    the service role: no policy, no grant to signed-in users, never returned by a function.
-- E. The functions behind the bell and the notifications screen.
-- Push messages carry a type code, a count and an address in the app; never a name, a sum or a personal detail (the words
-- are built on the phone from the dictionary). Safe to run again.

-- ───────────────────────── A. Rights of a given user ─────────────────────────
-- A user's level in one area, as can() reads it for the person signed in: what an admin set for them, else what their
-- role gives. 0 for a user who is not active.
create or replace function public.user_level(p_user uuid, p_area text) returns smallint
language sql stable security definer set search_path = public, extensions as $$
  select coalesce((select coalesce((select a.level from public.user_access a where a.user_id = p.id and a.area = p_area),
                                   public.role_level(p.role, p_area))
                     from public.profiles p where p.id = p_user and p.status = 'active'), 0)::smallint
$$;

-- can() for any user
create or replace function public.can_user(p_user uuid, p_area text, p_level int default 1) returns boolean
language sql stable security definer set search_path = public, extensions as $$
  select public.user_level(p_user, p_area) >= p_level
$$;

-- Everyone active in a project, with what notifications need to know about them, worked out once per run:
-- their level in each area a notification can belong to, whether they see every team (all_teams_mine()), and the teams
-- they see (my_team_ids()). The rules are those of can(), all_teams_mine() and player_in_scope(), for each user.
create or replace function public.notify_users(p_project uuid)
returns table (user_id uuid, role public.app_role, cutoff timestamptz, lv jsonb, all_teams boolean, teams uuid[])
language sql stable security definer set search_path = public, extensions as $$
  select p.id, p.role,
         greatest(coalesce(nullif(public.doc_config('notify_since'), '')::timestamptz, '-infinity'::timestamptz), coalesce(p.approved_at, p.created_at)),
         (select jsonb_object_agg(a, public.user_level(p.id, a)) from unnest(array['review', 'contracts', 'payments', 'documents', 'settings', 'players']) a),
         p.role in ('owner', 'admin', 'finance') or (p.team_ids = '{}' and p.department_ids = '{}'),
         coalesce(array(select t.id from public.teams t where t.project_id = p.project_id
                         and (t.id = any (p.team_ids) or t.department_id = any (p.department_ids))), '{}')
    from public.profiles p where p.project_id = p_project and p.status = 'active'
$$;

-- ───────────────────────── B. Kinds, choices, notifications ─────────────────────────
create table if not exists public.notification_types (
  code text primary key,
  area text not null,                        -- the content area a person must see to get it
  grp text not null check (grp in ('review', 'contracts', 'payments', 'documents', 'system')),
  admin_only boolean not null default false, -- owner and admin only
  in_app_default boolean not null default true,
  push_default boolean not null default false,
  severity text not null check (severity in ('high', 'medium', 'low')),
  sort int not null default 0
);
insert into public.notification_types (code, area, grp, admin_only, in_app_default, push_default, severity, sort) values
  ('review.new_high',   'review',    'review',    false, true, true,  'high',   10),
  ('review.daily',      'review',    'review',    false, true, false, 'low',    20),
  ('contract.ending',   'contracts', 'contracts', false, true, true,  'medium', 30),
  ('option.deadline',   'contracts', 'contracts', false, true, true,  'high',   40),
  ('loan.ending',       'contracts', 'contracts', false, true, true,  'medium', 50),
  ('payment.overdue',   'payments',  'payments',  false, true, true,  'high',   60),
  ('document.missing',  'contracts', 'documents', false, true, true,  'high',   70),
  ('mismatch.document', 'contracts', 'documents', false, true, false, 'medium', 80),
  ('reading.done',      'documents', 'system',    true,  true, false, 'low',    90),
  ('system.error',      'settings',  'system',    true,  true, true,  'high',  100)
on conflict (code) do update set area = excluded.area, grp = excluded.grp, admin_only = excluded.admin_only,
  in_app_default = excluded.in_app_default, push_default = excluded.push_default, severity = excluded.severity, sort = excluded.sort;

-- a person's own choice per kind and channel (none: the club's default, else the kind's)
create table if not exists public.notification_prefs (
  user_id uuid not null references public.profiles(id) on delete cascade,
  type text not null references public.notification_types(code) on delete cascade,
  channel text not null check (channel in ('in_app', 'push')),
  enabled boolean not null,
  updated_at timestamptz not null default now(),
  primary key (user_id, type, channel)
);

-- the club's default per kind and channel, set by an admin
create table if not exists public.project_notification_defaults (
  project_id uuid not null references public.projects(id) on delete cascade,
  type text not null references public.notification_types(code) on delete cascade,
  channel text not null check (channel in ('in_app', 'push')),
  enabled boolean not null,
  updated_by uuid,
  updated_at timestamptz not null default now(),
  primary key (project_id, type, channel)
);

-- one event, one person, once: e.g. contract.ending:<contract>:<end>:30. Written for everyone the event concerns,
-- whether or not they chose to get it, so turning a kind on later does not bring back what already passed.
create table if not exists public.notification_once (
  user_id uuid not null references public.profiles(id) on delete cascade,
  key text not null,
  created_at timestamptz not null default now(),
  primary key (user_id, key)
);

create table if not exists public.notifications (
  id uuid primary key default gen_random_uuid(),
  project_id uuid not null references public.projects(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  type text not null references public.notification_types(code),
  data jsonb not null default '{}',          -- codes, counts and dates; never a name or a sum of money
  route text not null default '/',           -- where in the app it opens
  dedupe_key text,
  player_id uuid references public.players(id) on delete set null,
  contract_id uuid references public.contracts(id) on delete set null,
  file_id uuid references public.files(id) on delete set null,
  review_item_id uuid references public.review_items(id) on delete set null,
  clause_id uuid references public.contract_clauses(id) on delete set null,
  in_app boolean not null default true,      -- false: made only to be pushed (the person turned the bell off for it)
  created_at timestamptz not null default now(),
  read_at timestamptz
);
create index if not exists notifications_user_at on public.notifications (user_id, created_at desc, id desc);
create index if not exists notifications_unread on public.notifications (user_id) where read_at is null and in_app;

-- ───────────────────────── D. Web Push: devices, outbox, tickets, keys ─────────────────────────
create table if not exists public.push_subscriptions (
  id uuid primary key default gen_random_uuid(),
  project_id uuid not null references public.projects(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  endpoint text not null unique,
  p256dh text not null,
  auth text not null,
  label text,                                -- "iPhone · Safari", from the browser's user agent
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  last_ok_at timestamptz,
  failed_at timestamptz,
  fail_count int not null default 0
);
create index if not exists push_subscriptions_user on public.push_subscriptions (user_id);

-- a batch of pushes (or the request to make the key pair), with its single-use ticket
create table if not exists public.notify_batches (
  id uuid primary key default gen_random_uuid(),
  project_id uuid not null references public.projects(id) on delete cascade,
  kind text not null check (kind in ('push', 'keys')),
  ticket uuid unique,
  expires_at timestamptz not null,
  opened_at timestamptz,
  created_at timestamptz not null default now()
);

create table if not exists public.push_outbox (
  id uuid primary key default gen_random_uuid(),
  project_id uuid not null references public.projects(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  notification_id uuid references public.notifications(id) on delete cascade,   -- null: a test push
  subscription_id uuid references public.push_subscriptions(id) on delete set null,
  type text not null,                        -- a notification type, or 'test'
  route text not null default '/',
  status text not null default 'queued' check (status in ('queued', 'sending', 'sent', 'failed', 'gone')),
  attempts int not null default 0,
  batch_id uuid references public.notify_batches(id) on delete set null,
  next_try_at timestamptz,
  last_error text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  sent_at timestamptz
);
create index if not exists push_outbox_project_status on public.push_outbox (project_id, status);
create index if not exists push_outbox_batch on public.push_outbox (batch_id) where batch_id is not null;

-- The Web Push (VAPID) key pair of the system. One row, made by notify-dispatch with the service role on first use.
create table if not exists public.push_keys (
  id smallint primary key default 1 check (id = 1),
  public_key text not null,                  -- base64url of the raw P-256 point: what a browser subscribes with
  private_jwk jsonb not null,                -- never leaves the service role
  created_at timestamptz not null default now()
);

-- from when on events notify: what happened before the system had notifications does not flood anyone
insert into public.system_config (key, value) values ('notify_since', now()::text), ('notify_daily_hour', '8')
on conflict (key) do nothing;

-- ───────────────────────── C. What is due ─────────────────────────
-- Is this kind on for this person and channel? Their choice, else the club's default, else the kind's.
create or replace function public.notify_on(p_user uuid, p_project uuid, p_type text, p_channel text) returns boolean
language sql stable security definer set search_path = public, extensions as $$
  select coalesce(
    (select enabled from public.notification_prefs where user_id = p_user and type = p_type and channel = p_channel),
    (select enabled from public.project_notification_defaults where project_id = p_project and type = p_type and channel = p_channel),
    (select case p_channel when 'push' then push_default else in_app_default end from public.notification_types where code = p_type),
    false)
$$;

-- Which kind of notification a finding of the review list gives. Some kinds have their own notification; the end of a
-- contract and an option's last day come from the contracts themselves (contract.ending, option.deadline), a reading that
-- failed from the reading runs; every other finding is a new high one (at once) or part of the daily line.
create or replace function public.notify_kind_type(p_kind text, p_severity text) returns text
language sql immutable set search_path = public, extensions as $$
  select case
    when p_kind = 'payment_overdue' then 'payment.overdue'
    when p_kind in ('signed_no_file', 'doc_minor_unsigned') then 'document.missing'
    when p_kind in ('doc_differs', 'sheet_vs_doc') then 'mismatch.document'
    when p_kind in ('contract_ending', 'option_deadline', 'doc_failed') then null
    when p_severity = 'high' then 'review.new_high'
    else 'review.daily' end
$$;

-- the last moment of a local day: a threshold crossed on a day counts as having happened that day
create or replace function public.notify_day_end(p_day date, p_tz text) returns timestamptz
language sql stable set search_path = public, extensions as $$
  select ((p_day + 1)::timestamp at time zone p_tz) - interval '1 microsecond'
$$;

-- Everything that is due now in a project, one row per event (not yet per person). With p_items, only those findings.
--   contract.ending  90, 30, 7 days before a current contract ends, and on the day (the nearest threshold only)
--   option.deadline  30, 14, 7, 1 days before an open option's last day
--   loan.ending      30, 7 days before an open loan ends
--   payment.overdue  when the finding appears, and every 7 days while it stays open
--   document.missing / mismatch.document / review.new_high   when the finding appears
--   reading.done     a reading run ended;  system.error  a run stopped by an error or read nothing, or pushes failed today
create or replace function public.notify_events(p_project uuid, p_now timestamptz, p_items uuid[] default null)
returns table (type text, key text, at timestamptz, kind text, player_id uuid, contract_id uuid, file_id uuid,
               review_item_id uuid, clause_id uuid, route text, data jsonb)
language sql stable security definer set search_path = public, extensions as $$
  with v as (
    select pr.id proj, coalesce(pr.timezone, 'Asia/Jerusalem') tz, (p_now at time zone coalesce(pr.timezone, 'Asia/Jerusalem'))::date today,
           (select s.id from public.seasons s where s.project_id = pr.id and s.is_current) season
      from public.projects pr where pr.id = p_project),
  ce as (
    select c.id, c.player_id, c.ends_on, c.ends_approx, (c.ends_on - v.today) days, v.tz,
           (select min(x) from unnest(array[0, 7, 30, 90]) x where x >= c.ends_on - v.today) th
      from v join public.contracts c on c.project_id = v.proj and c.season_id = v.season
      join public.players p on p.id = c.player_id
     where p_items is null and c.ends_on is not null and p.is_active and c.ends_on between v.today and v.today + 90
       and not exists (select 1 from public.team_players tp where tp.player_id = c.player_id and tp.season_id = v.season and tp.status = 'released')),
  op as (
    select k.id, k.player_id, k.contract_id, k.file_id, k.deadline, k."by", (k.deadline - v.today) days, v.tz,
           (select min(x) from unnest(array[1, 7, 14, 30]) x where x >= k.deadline - v.today) th
      from v join public.contract_clauses k on k.project_id = v.proj
     where p_items is null and k.kind = 'option' and k.status = 'open' and k.deadline between v.today and v.today + 30),
  lo as (
    select k.id, k.player_id, k.contract_id, k.file_id, k.ends_on, k.direction, (k.ends_on - v.today) days, v.tz,
           (select min(x) from unnest(array[7, 30]) x where x >= k.ends_on - v.today) th
      from v join public.contract_clauses k on k.project_id = v.proj
     where p_items is null and k.kind = 'loan' and k.status = 'open' and k.ends_on between v.today and v.today + 30),
  ri as (
    select i.*, public.notify_kind_type(i.kind, i.severity) t, v.tz, v.today
      from v join public.review_items i on i.project_id = v.proj
     where i.status = 'open' and (p_items is null or i.id = any (p_items))),
  po as (
    select ri.*, greatest(floor((ri.today - (ri.first_seen at time zone ri.tz)::date) / 7.0)::int, 0) n
      from ri where ri.t = 'payment.overdue'),
  rr as (
    select r.id, r.files_total, r.status, r.stop_reason, r.finished_at,
           (select count(*) from public.doc_reads d where d.run_id = r.id and d.status = 'done')::int n_read,
           (select count(*) from public.doc_reads d where d.run_id = r.id and d.status = 'failed')::int n_failed
      from public.doc_runs r
     where p_items is null and r.project_id = p_project and r.mode = 'read' and r.status in ('done', 'stopped')
       and r.finished_at is not null and r.finished_at > p_now - interval '7 days'),
  pf as (
    select count(distinct o.subscription_id)::int devices, count(*)::int n, max(o.updated_at) last_at, v.today
      from v join public.push_outbox o on o.project_id = v.proj
     where p_items is null and o.status = 'failed' and o.type <> 'test' and (o.updated_at at time zone v.tz)::date = v.today
     group by v.today)
  select 'contract.ending', 'contract.ending:' || ce.id || ':' || ce.ends_on || ':' || ce.th, public.notify_day_end(ce.ends_on - ce.th, ce.tz),
         null, ce.player_id, ce.id, null::uuid, null::uuid, null::uuid, '/contracts/' || ce.id,
         jsonb_build_object('days', ce.days, 'threshold', ce.th, 'ends_on', ce.ends_on, 'approx', ce.ends_approx)
    from ce
  union all
  select 'option.deadline', 'option.deadline:' || op.id || ':' || op.deadline || ':' || op.th, public.notify_day_end(op.deadline - op.th, op.tz),
         null, op.player_id, op.contract_id, op.file_id, null, op.id, '/deadlines',
         jsonb_build_object('days', op.days, 'threshold', op.th, 'deadline', op.deadline, 'by', op."by")
    from op
  union all
  select 'loan.ending', 'loan.ending:' || lo.id || ':' || lo.ends_on || ':' || lo.th, public.notify_day_end(lo.ends_on - lo.th, lo.tz),
         null, lo.player_id, lo.contract_id, lo.file_id, null, lo.id, '/transfers',
         jsonb_build_object('days', lo.days, 'threshold', lo.th, 'ends_on', lo.ends_on, 'direction', lo.direction)
    from lo
  union all
  select 'payment.overdue', 'payment.overdue:' || po.id || ':' || po.n, po.first_seen + po.n * interval '7 days',
         po.kind, po.player_id, po.contract_id, null, po.id, null,
         case when po.player_id is null then '/payments' else '/payments?player=' || po.player_id end,
         jsonb_build_object('months_behind', po.data->'months_behind', 'repeat', po.n)
    from po
  union all
  select ri.t, ri.t || ':' || ri.id, ri.first_seen, ri.kind, ri.player_id, ri.contract_id, ri.file_id, ri.id, null,
         case when ri.kind = 'signed_no_file' and ri.contract_id is not null then '/contracts/' || ri.contract_id else '/review' end,
         case ri.t when 'review.new_high' then jsonb_build_object('kind', ri.kind)
                   when 'document.missing' then jsonb_build_object('kind', ri.kind, 'doc_kind', ri.data->'doc_kind')
                   else jsonb_build_object('kind', ri.kind, 'field', ri.data->'field') end
    from ri where ri.t in ('review.new_high', 'document.missing', 'mismatch.document')
  union all
  select 'reading.done', 'reading.done:' || rr.id, rr.finished_at, null, null, null, null, null, null, '/documents',
         jsonb_build_object('total', rr.files_total, 'read', rr.n_read, 'failed', rr.n_failed)
    from rr where rr.status = 'done'
  union all
  select 'system.error', 'system.error:reading:' || rr.id, rr.finished_at, null, null, null, null, null, null, '/documents',
         jsonb_build_object('what', 'reading', 'failed', rr.n_failed, 'reason', rr.stop_reason)
    from rr where (rr.status = 'stopped' and rr.stop_reason like 'err.%') or (rr.status = 'done' and rr.n_failed > 0 and rr.n_read = 0)
  union all
  select 'system.error', 'system.error:push:' || pf.today, pf.last_at, null, null, null, null, null, null, '/notifications',
         jsonb_build_object('what', 'push', 'devices', pf.devices)
    from pf where pf.n > 0
$$;

-- Makes the notifications that are due, for every person they concern who may see their area, once each, with the
-- daily line of the review list after its hour; queues a push for each device of those who chose push. Calling it
-- again makes nothing new. p_now is for the tests; p_items: only those findings (the trigger on review_items).
create or replace function public.notify_build_inner(p_project uuid, p_now timestamptz default now(), p_items uuid[] default null) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare v_tz text; v_today date; v_digest timestamptz; v_made int := 0; v_pushed int := 0;
begin
  if p_project is null then return null; end if;
  select coalesce(timezone, 'Asia/Jerusalem') into v_tz from public.projects where id = p_project;
  if v_tz is null then return null; end if;
  v_today := (p_now at time zone v_tz)::date;
  -- the daily line: from its hour on (8:00 by default), about the findings of the 24 hours before that hour
  v_digest := (v_today::timestamp + make_interval(hours => coalesce(nullif(public.doc_config('notify_daily_hour'), '')::int, 8))) at time zone v_tz;
  if p_items is not null or p_now < v_digest then v_digest := null; end if;

  with us as materialized (select * from public.notify_users(p_project)),
  ev as materialized (
    select e.*, coalesce((select array_agg(tp.team_id) from public.team_players tp where tp.player_id = e.player_id), '{}') pteams
      from public.notify_events(p_project, p_now, p_items) e),
  el1 as (
    select ev.type, ev.key, ev.player_id, ev.contract_id, ev.file_id, ev.review_item_id, ev.clause_id, ev.route, ev.data, us.user_id
      from ev cross join us join public.notification_types nt on nt.code = ev.type
     where ev.at >= us.cutoff
       and (not nt.admin_only or us.role in ('owner', 'admin'))
       and (us.lv->>nt.area)::int >= 1
       -- a finding of the review list: as review_visible() decides it for this user
       and (ev.kind is null or ((us.lv->>'review')::int >= 1 and coalesce((us.lv->>public.review_area(ev.kind))::int, 0) >= 1))
       and (ev.player_id is null or us.all_teams or ev.pteams && us.teams)),
  dg as (
    select us.user_id, count(*)::int n
      from us join public.review_items i on i.project_id = p_project
     where v_digest is not null and v_digest >= us.cutoff and (us.lv->>'review')::int >= 1
       and i.status = 'open' and public.notify_kind_type(i.kind, i.severity) = 'review.daily'
       and i.first_seen >= greatest(v_digest - interval '1 day', us.cutoff) and i.first_seen < v_digest
       and coalesce((us.lv->>public.review_area(i.kind))::int, 0) >= 1
       and (i.player_id is null or us.all_teams
            or coalesce((select array_agg(tp.team_id) from public.team_players tp where tp.player_id = i.player_id), '{}') && us.teams)
     group by us.user_id),
  el as (
    select * from el1
    union all
    select 'review.daily', 'review.daily:' || v_today, null::uuid, null::uuid, null::uuid, null::uuid, null::uuid, '/review',
           jsonb_build_object('n', dg.n, 'day', v_today), dg.user_id
      from dg where dg.n > 0),
  fresh as (
    select el.* from el where not exists (select 1 from public.notification_once o where o.user_id = el.user_id and o.key = el.key)),
  once as (
    insert into public.notification_once (user_id, key) select distinct user_id, key from fresh
    on conflict do nothing returning user_id, key),
  pick as materialized (
    select f.*, public.notify_on(f.user_id, p_project, f.type, 'in_app') in_app, public.notify_on(f.user_id, p_project, f.type, 'push') push
      from fresh f join once o on o.user_id = f.user_id and o.key = f.key),
  made as (
    insert into public.notifications (project_id, user_id, type, data, route, dedupe_key, player_id, contract_id, file_id, review_item_id, clause_id, in_app)
    select p_project, user_id, type, data, route, key, player_id, contract_id, file_id, review_item_id, clause_id, in_app
      from pick where in_app or push
    returning id, user_id, type, route, dedupe_key),
  queued as (
    insert into public.push_outbox (project_id, user_id, notification_id, subscription_id, type, route)
    select p_project, m.user_id, m.id, s.id, m.type, m.route
      from made m join pick k on k.user_id = m.user_id and k.key = m.dedupe_key
      join public.push_subscriptions s on s.user_id = m.user_id
     where k.push
    returning 1)
  select (select count(*) from made), (select count(*) from queued) into v_made, v_pushed;
  return jsonb_build_object('made', v_made, 'pushed', v_pushed);
end $$;

-- ───────────────────────── D2. Sending: batches and tickets ─────────────────────────
-- Puts queued pushes into batches of up to 50 (at most 4 batches at a time), gives each batch a single-use ticket and
-- posts it to notify-dispatch (pg_net). Takes back what got stuck (a ticket older than 10 minutes with no report): it is
-- tried again, at most 3 attempts. A push not sent within a day is dropped.
create or replace function public.notify_dispatch_inner(p_project uuid) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare v_url text := public.doc_config('functions_url'); v_batch public.notify_batches; v_n int; v_batches int := 0; v_rows int := 0;
begin
  if p_project is null then return null; end if;
  perform pg_advisory_xact_lock(hashtext('notify_tick:' || p_project::text));
  -- (a) stuck in a batch whose report never came
  with stuck as (
    update public.push_outbox o set status = case when o.attempts >= 3 then 'failed' else 'queued' end,
           last_error = coalesce(o.last_error, 'err.timeout'), batch_id = null, updated_at = now()
      from public.notify_batches b
     where o.batch_id = b.id and o.project_id = p_project and o.status = 'sending' and b.created_at < now() - interval '10 minutes'
    returning o.subscription_id, o.status)
  update public.push_subscriptions s set failed_at = now(), fail_count = s.fail_count + 1
    from stuck where stuck.status = 'failed' and s.id = stuck.subscription_id;
  -- (b) the device is gone, or the push is too old to matter
  update public.push_outbox set status = 'gone', updated_at = now() where project_id = p_project and status = 'queued' and subscription_id is null;
  update public.push_outbox set status = 'failed', last_error = 'err.expired', updated_at = now()
   where project_id = p_project and status = 'queued' and created_at < now() - interval '1 day';
  if v_url is null then return jsonb_build_object('batches', 0, 'rows', 0); end if;
  -- (c) the queued ones, in batches
  for i in 1..4 loop
    insert into public.notify_batches (project_id, kind, ticket, expires_at)
    values (p_project, 'push', gen_random_uuid(), now() + interval '10 minutes') returning * into v_batch;
    with pick as (
      select o.id from public.push_outbox o
       where o.project_id = p_project and o.status = 'queued' and o.subscription_id is not null and (o.next_try_at is null or o.next_try_at <= now())
       order by o.created_at, o.id limit 50 for update skip locked)
    update public.push_outbox o set status = 'sending', attempts = o.attempts + 1, batch_id = v_batch.id, updated_at = now()
      from pick where o.id = pick.id;
    get diagnostics v_n = row_count;
    if v_n = 0 then delete from public.notify_batches where id = v_batch.id; exit; end if;
    perform net.http_post(url := v_url || '/notify-dispatch', body := jsonb_build_object('ticket', v_batch.ticket),
                          headers := '{"Content-Type":"application/json"}'::jsonb, timeout_milliseconds := 5000);
    v_batches := v_batches + 1; v_rows := v_rows + v_n;
  end loop;
  return jsonb_build_object('batches', v_batches, 'rows', v_rows);
end $$;

-- No key pair yet: ask notify-dispatch to make one (once a minute at most). True while the key is on its way.
create or replace function public.notify_keys_request_inner(p_project uuid) returns boolean
language plpgsql security definer set search_path = public, extensions as $$
declare v_url text := public.doc_config('functions_url'); v_batch public.notify_batches;
begin
  if exists (select 1 from public.push_keys) then return false; end if;
  if v_url is null or p_project is null then return false; end if;
  perform pg_advisory_xact_lock(hashtext('notify_keys'));
  if exists (select 1 from public.notify_batches where kind = 'keys' and opened_at is null and created_at > now() - interval '1 minute') then return true; end if;
  insert into public.notify_batches (project_id, kind, ticket, expires_at)
  values (p_project, 'keys', gen_random_uuid(), now() + interval '10 minutes') returning * into v_batch;
  perform net.http_post(url := v_url || '/notify-dispatch', body := jsonb_build_object('ticket', v_batch.ticket),
                        headers := '{"Content-Type":"application/json"}'::jsonb, timeout_milliseconds := 5000);
  return true;
end $$;

-- for pg_cron, every 15 minutes: what is due in every project, then the pushes; old rows go
create or replace function public.notify_tick() returns void
language plpgsql security definer set search_path = public, extensions as $$
declare v uuid;
begin
  for v in select id from public.projects where is_active loop
    begin
      perform public.notify_build_inner(v, now(), null);
    exception when others then raise warning 'notify_build %: %', v, sqlerrm;
    end;
    perform public.notify_dispatch_inner(v);
  end loop;
  delete from public.push_outbox where status in ('sent', 'failed', 'gone') and updated_at < now() - interval '30 days';
  delete from public.notify_batches b where b.created_at < now() - interval '30 days'
     and not exists (select 1 from public.push_outbox o where o.batch_id = b.id);
end $$;

-- The Edge Function's way in: a ticket the database gave out, good once, for 10 minutes. For a push batch: the devices
-- and, for each, only a type code, an address in the app and a count. Never a name, a sum or a word.
create or replace function public.notify_ticket_open(p_ticket uuid) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare b public.notify_batches;
begin
  select * into b from public.notify_batches where ticket = p_ticket and expires_at > now() and opened_at is null for update;
  if b.id is null or p_ticket is null then raise exception 'err.ticket'; end if;
  update public.notify_batches set ticket = null, opened_at = now() where id = b.id;
  update public.push_outbox set status = 'gone', updated_at = now() where batch_id = b.id and status = 'sending' and subscription_id is null;
  return jsonb_build_object('kind', b.kind, 'batch', b.id, 'subject', public.doc_config('push_subject'),
    'rows', coalesce((
      select jsonb_agg(jsonb_build_object('id', o.id, 'subscription', s.id, 'endpoint', s.endpoint, 'p256dh', s.p256dh, 'auth', s.auth,
                                          'type', o.type, 'route', o.route, 'notification', o.notification_id,
                                          'n', coalesce(case when o.type = 'review.daily' then (n.data->>'n')::int end, 1))
                       order by o.created_at, o.id)
        from public.push_outbox o join public.push_subscriptions s on s.id = o.subscription_id
        left join public.notifications n on n.id = o.notification_id
       where o.batch_id = b.id and o.status = 'sending'), '[]'::jsonb));
end $$;

-- What the push service said, per row of an opened batch: sent; failed (tried again later, up to 3 attempts, unless
-- p_results says it will not help); gone (the device unsubscribed or expired: its subscription is removed).
create or replace function public.notify_push_report(p_batch uuid, p_results jsonb) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
declare r record; o public.push_outbox; v_sent int := 0; v_failed int := 0; v_gone int := 0; v_retry int := 0;
begin
  if not exists (select 1 from public.notify_batches where id = p_batch and opened_at is not null) then raise exception 'err.ticket'; end if;
  if p_results is null or jsonb_typeof(p_results) <> 'array' then raise exception 'err.results_invalid'; end if;
  for r in select * from jsonb_to_recordset(p_results) as x(id uuid, result text, retry boolean, retry_after int, error text) loop
    select * into o from public.push_outbox where id = r.id and batch_id = p_batch and status = 'sending' for update;
    continue when o.id is null;
    if r.result = 'sent' then
      update public.push_outbox set status = 'sent', sent_at = now(), last_error = null, updated_at = now() where id = o.id;
      update public.push_subscriptions set last_ok_at = now(), failed_at = null, fail_count = 0 where id = o.subscription_id;
      v_sent := v_sent + 1;
    elsif r.result = 'gone' then
      update public.push_outbox set status = 'gone', last_error = left(r.error, 200), updated_at = now() where id = o.id;
      delete from public.push_subscriptions where id = o.subscription_id;
      v_gone := v_gone + 1;
    elsif coalesce(r.retry, true) and o.attempts < 3 then
      update public.push_outbox set status = 'queued', batch_id = null, last_error = left(r.error, 200), updated_at = now(),
             next_try_at = now() + make_interval(secs => greatest(coalesce(r.retry_after, 0), 120 * o.attempts)) where id = o.id;
      v_retry := v_retry + 1;
    else
      update public.push_outbox set status = 'failed', last_error = left(coalesce(r.error, r.result), 200), updated_at = now() where id = o.id;
      update public.push_subscriptions set failed_at = now(), fail_count = fail_count + 1 where id = o.subscription_id;
      v_failed := v_failed + 1;
    end if;
  end loop;
  return jsonb_build_object('sent', v_sent, 'retry', v_retry, 'failed', v_failed, 'gone', v_gone);
end $$;

-- ───────────────────────── C2. At once: a new finding, a new push ─────────────────────────
-- The findings a statement inserts into the review list give their notifications in the same transaction, once per
-- statement for all of them (a first load that finds 200 things runs this once, not 200 times). Findings that were
-- already there and only change do not notify again. A failure here never stops the list from being built: the tick
-- catches up.
create or replace function public.notify_review_items_after() returns trigger
language plpgsql security definer set search_path = public, extensions as $$
declare r record;
begin
  for r in select n.project_id, array_agg(n.id) ids from new_items n where n.status = 'open' group by n.project_id loop
    begin
      perform public.notify_build_inner(r.project_id, now(), r.ids);
    exception when others then raise warning 'notify findings %: %', r.project_id, sqlerrm;
    end;
  end loop;
  return null;
end $$;
drop trigger if exists review_items_notify on public.review_items;
create trigger review_items_notify after insert on public.review_items referencing new table as new_items
  for each statement execute function public.notify_review_items_after();

-- A push queued in a transaction is sent when the transaction commits (a deferred trigger), not 15 minutes later.
create or replace function public.notify_outbox_after() returns trigger
language plpgsql security definer set search_path = public, extensions as $$
begin
  if exists (select 1 from public.push_outbox where id = new.id and status = 'queued') then
    begin
      perform public.notify_dispatch_inner(new.project_id);
    exception when others then raise warning 'notify dispatch %: %', new.project_id, sqlerrm;
    end;
  end if;
  return null;
end $$;
drop trigger if exists push_outbox_dispatch on public.push_outbox;
create constraint trigger push_outbox_dispatch after insert on public.push_outbox deferrable initially deferred
  for each row execute function public.notify_outbox_after();

-- ───────────────────────── E. The bell and the notifications screen ─────────────────────────
-- My notifications, newest first. The player's name only while I may still see the area; a sum of money (taken from
-- the finding now, never stored in the notification) only for someone who may see payments or contracts.
create or replace function public.notifications_list(p_limit int default 30, p_before timestamptz default null,
                                                     p_group text default null, p_unread boolean default false)
returns table (id uuid, type text, grp text, severity text, data jsonb, route text, player_id uuid, player_name text,
               created_at timestamptz, read_at timestamptz)
language sql stable security definer set search_path = public, extensions as $$
  select n.id, n.type, nt.grp, nt.severity,
         n.data || case
           when n.type = 'payment.overdue' and public.can('payments') then
             coalesce((select jsonb_build_object('balance_agorot', i.data->'balance_agorot') from public.review_items i where i.id = n.review_item_id), '{}'::jsonb)
           when n.type = 'mismatch.document' and public.can('contracts') then
             coalesce((select jsonb_strip_nulls(jsonb_build_object('doc', case when i.kind = 'doc_differs' then i.data->'norm' else i.data->'shown' end,
                                                                   'shown', case when i.kind = 'doc_differs' then i.data->'shown' end))
                         from public.review_items i where i.id = n.review_item_id), '{}'::jsonb)
           else '{}'::jsonb end,
         n.route, n.player_id,
         case when n.player_id is not null and public.can(nt.area) and (public.all_teams_mine() or public.player_in_scope(n.player_id)) then p.full_name end,
         n.created_at, n.read_at
    from public.notifications n
    join public.notification_types nt on nt.code = n.type
    left join public.players p on p.id = n.player_id
   where n.user_id = auth.uid() and n.project_id = public.my_project() and n.in_app
     and (p_before is null or n.created_at < p_before)
     and (p_group is null or nt.grp = p_group)
     and (not coalesce(p_unread, false) or n.read_at is null)
   order by n.created_at desc, n.id desc
   limit least(greatest(coalesce(p_limit, 30), 1), 100)
$$;

create or replace function public.notifications_unread() returns int
language sql stable security definer set search_path = public, extensions as $$
  select count(*)::int from public.notifications
   where user_id = auth.uid() and project_id = public.my_project() and in_app and read_at is null
$$;

create or replace function public.notification_read(p_id uuid) returns void
language plpgsql security definer set search_path = public, extensions as $$
begin
  if not exists (select 1 from public.notifications where id = p_id and user_id = auth.uid()) then raise exception 'err.not_found'; end if;
  update public.notifications set read_at = now() where id = p_id and user_id = auth.uid() and read_at is null;
end $$;

create or replace function public.notifications_read_all() returns int
language plpgsql security definer set search_path = public, extensions as $$
declare v int;
begin
  update public.notifications set read_at = now() where user_id = auth.uid() and read_at is null and in_app;
  get diagnostics v = row_count;
  return v;
end $$;

-- the kinds I may get, with what is on for me now and what the default would be
create or replace function public.notification_prefs_get()
returns table (type text, grp text, severity text, sort int, in_app boolean, push boolean, in_app_default boolean, push_default boolean)
language sql stable security definer set search_path = public, extensions as $$
  select nt.code, nt.grp, nt.severity, nt.sort,
         public.notify_on(auth.uid(), public.my_project(), nt.code, 'in_app'), public.notify_on(auth.uid(), public.my_project(), nt.code, 'push'),
         coalesce((select d.enabled from public.project_notification_defaults d where d.project_id = public.my_project() and d.type = nt.code and d.channel = 'in_app'), nt.in_app_default),
         coalesce((select d.enabled from public.project_notification_defaults d where d.project_id = public.my_project() and d.type = nt.code and d.channel = 'push'), nt.push_default)
    from public.notification_types nt
   where public.is_active_user() and (not nt.admin_only or public.is_admin()) and public.can(nt.area)
   order by nt.sort
$$;

-- my choice for one kind and channel; null: back to the default
create or replace function public.notification_pref_set(p_type text, p_channel text, p_on boolean) returns jsonb
language plpgsql security definer set search_path = public, extensions as $$
begin
  if not public.is_active_user() then raise exception 'err.not_allowed'; end if;
  if p_channel is null or p_channel not in ('in_app', 'push') then raise exception 'err.channel_unknown'; end if;
  if not exists (select 1 from public.notification_types nt where nt.code = p_type and (not nt.admin_only or public.is_admin()) and public.can(nt.area)) then
    raise exception 'err.not_found';
  end if;
  if p_on is null then
    delete from public.notification_prefs where user_id = auth.uid() and type = p_type and channel = p_channel;
  else
    insert into public.notification_prefs (user_id, type, channel, enabled) values (auth.uid(), p_type, p_channel, p_on)
    on conflict (user_id, type, channel) do update set enabled = excluded.enabled, updated_at = now();
  end if;
  return jsonb_build_object('type', p_type, 'in_app', public.notify_on(auth.uid(), public.my_project(), p_type, 'in_app'),
                            'push', public.notify_on(auth.uid(), public.my_project(), p_type, 'push'));
end $$;

-- the club's defaults (admin): every kind, with the club's choice and the kind's own
create or replace function public.notification_defaults_get()
returns table (type text, grp text, severity text, sort int, admin_only boolean, in_app boolean, push boolean, in_app_type boolean, push_type boolean)
language plpgsql stable security definer set search_path = public, extensions as $$
begin
  if not public.is_admin() then raise exception 'err.admin_only'; end if;
  return query
  select nt.code, nt.grp, nt.severity, nt.sort, nt.admin_only,
         coalesce((select d.enabled from public.project_notification_defaults d where d.project_id = public.my_project() and d.type = nt.code and d.channel = 'in_app'), nt.in_app_default),
         coalesce((select d.enabled from public.project_notification_defaults d where d.project_id = public.my_project() and d.type = nt.code and d.channel = 'push'), nt.push_default),
         nt.in_app_default, nt.push_default
    from public.notification_types nt order by nt.sort;
end $$;

create or replace function public.notification_defaults_set(p_type text, p_channel text, p_on boolean) returns void
language plpgsql security definer set search_path = public, extensions as $$
begin
  if not public.is_admin() then raise exception 'err.admin_only'; end if;
  if p_channel is null or p_channel not in ('in_app', 'push') then raise exception 'err.channel_unknown'; end if;
  if not exists (select 1 from public.notification_types where code = p_type) then raise exception 'err.not_found'; end if;
  if p_on is null then
    delete from public.project_notification_defaults where project_id = public.my_project() and type = p_type and channel = p_channel;
  else
    insert into public.project_notification_defaults (project_id, type, channel, enabled, updated_by)
    values (public.my_project(), p_type, p_channel, p_on, auth.uid())
    on conflict (project_id, type, channel) do update set enabled = excluded.enabled, updated_by = excluded.updated_by, updated_at = now();
  end if;
  perform public.audit('notify.default', 'notification_type', p_type, jsonb_build_object('channel', p_channel, 'on', p_on));
end $$;

-- The public key a browser subscribes with. None yet: notify-dispatch is asked to make the pair, and null comes back
-- (the screen asks again a moment later).
create or replace function public.push_public_key() returns text
language plpgsql security definer set search_path = public, extensions as $$
declare v text;
begin
  if not public.is_active_user() then raise exception 'err.not_allowed'; end if;
  select public_key into v from public.push_keys where id = 1;
  if v is null then perform public.notify_keys_request_inner(public.my_project()); end if;
  return v;
end $$;

-- This device, for me. A device that belonged to someone else (another person signed in on it) becomes mine.
-- The endpoint must be one of the browsers' push services, and the keys of the right size.
create or replace function public.push_subscribe(p_endpoint text, p_p256dh text, p_auth text, p_label text default null) returns uuid
language plpgsql security definer set search_path = public, extensions as $$
declare v uuid;
begin
  if not public.is_active_user() then raise exception 'err.not_allowed'; end if;
  -- only the browsers' push services: the function never posts anywhere else (same list as isPushEndpoint in _shared/push.ts)
  if p_endpoint is null or length(p_endpoint) > 2048 or p_endpoint ~ '[[:space:]]'
     or p_endpoint !~* '^https://(fcm\.googleapis\.com|updates\.push\.services\.mozilla\.com|([a-z0-9-]+\.)*push\.apple\.com|[a-z0-9-]+\.notify\.windows\.com)/'
     or p_p256dh is null or p_p256dh !~ '^[A-Za-z0-9_-]{86,88}={0,2}$'
     or p_auth is null or p_auth !~ '^[A-Za-z0-9_-]{21,24}={0,2}$' then
    raise exception 'err.push_invalid';
  end if;
  insert into public.push_subscriptions (project_id, user_id, endpoint, p256dh, auth, label)
  values (public.my_project(), auth.uid(), p_endpoint, p_p256dh, p_auth, left(nullif(trim(coalesce(p_label, '')), ''), 60))
  on conflict (endpoint) do update set project_id = excluded.project_id, user_id = excluded.user_id, p256dh = excluded.p256dh, auth = excluded.auth,
    label = excluded.label, updated_at = now(), failed_at = null, fail_count = 0
  returning id into v;
  return v;
end $$;

create or replace function public.push_unsubscribe(p_endpoint text) returns boolean
language plpgsql security definer set search_path = public, extensions as $$
begin
  delete from public.push_subscriptions where endpoint = p_endpoint and user_id = auth.uid();
  return found;
end $$;

-- my devices
create or replace function public.push_devices()
returns table (id uuid, endpoint text, label text, created_at timestamptz, last_ok_at timestamptz, failed_at timestamptz)
language sql stable security definer set search_path = public, extensions as $$
  select s.id, s.endpoint, s.label, s.created_at, s.last_ok_at, s.failed_at
    from public.push_subscriptions s where s.user_id = auth.uid() and public.is_active_user() order by s.created_at
$$;

-- A test push to each of my devices (sent when this call ends). Once in 30 seconds at most.
create or replace function public.push_test() returns int
language plpgsql security definer set search_path = public, extensions as $$
declare v int;
begin
  if not public.is_active_user() then raise exception 'err.not_allowed'; end if;
  if not exists (select 1 from public.push_subscriptions where user_id = auth.uid()) then raise exception 'err.push_no_device'; end if;
  if exists (select 1 from public.push_outbox where user_id = auth.uid() and type = 'test' and created_at > now() - interval '30 seconds') then
    raise exception 'err.push_wait';
  end if;
  insert into public.push_outbox (project_id, user_id, subscription_id, type, route)
  select public.my_project(), auth.uid(), s.id, 'test', '/notifications' from public.push_subscriptions s where s.user_id = auth.uid();
  get diagnostics v = row_count;
  return v;
end $$;

-- ───────────────────────── Rights ─────────────────────────
-- inner helpers and the database's own: never from a screen
revoke execute on function public.user_level(uuid,text), public.can_user(uuid,text,int), public.notify_users(uuid), public.notify_on(uuid,uuid,text,text), public.notify_kind_type(text,text),
  public.notify_day_end(date,text), public.notify_events(uuid,timestamptz,uuid[]), public.notify_build_inner(uuid,timestamptz,uuid[]),
  public.notify_dispatch_inner(uuid), public.notify_keys_request_inner(uuid), public.notify_tick(),
  public.notify_review_items_after(), public.notify_outbox_after() from public, anon, authenticated;
revoke execute on function public.notify_tick(), public.notify_build_inner(uuid,timestamptz,uuid[]), public.notify_dispatch_inner(uuid),
  public.notify_keys_request_inner(uuid) from service_role;
-- the Edge Function's calls: service role only
revoke execute on function public.notify_ticket_open(uuid), public.notify_push_report(uuid,jsonb) from public, anon, authenticated;
grant execute on function public.notify_ticket_open(uuid), public.notify_push_report(uuid,jsonb) to service_role;
-- the screens
revoke execute on function public.notifications_list(int,timestamptz,text,boolean), public.notifications_unread(), public.notification_read(uuid),
  public.notifications_read_all(), public.notification_prefs_get(), public.notification_pref_set(text,text,boolean),
  public.notification_defaults_get(), public.notification_defaults_set(text,text,boolean), public.push_public_key(),
  public.push_subscribe(text,text,text,text), public.push_unsubscribe(text), public.push_devices(), public.push_test() from public, anon;
grant execute on function public.notifications_list(int,timestamptz,text,boolean), public.notifications_unread(), public.notification_read(uuid),
  public.notifications_read_all(), public.notification_prefs_get(), public.notification_pref_set(text,text,boolean),
  public.notification_defaults_get(), public.notification_defaults_set(text,text,boolean), public.push_public_key(),
  public.push_subscribe(text,text,text,text), public.push_unsubscribe(text), public.push_devices(), public.push_test() to authenticated;

-- ───────────────────────── Row level security ─────────────────────────
alter table public.notification_types enable row level security;
alter table public.notification_prefs enable row level security;
alter table public.project_notification_defaults enable row level security;
alter table public.notification_once enable row level security;
alter table public.notifications enable row level security;
alter table public.push_subscriptions enable row level security;
alter table public.notify_batches enable row level security;
alter table public.push_outbox enable row level security;
alter table public.push_keys enable row level security;

drop policy if exists notification_types_read on public.notification_types;
create policy notification_types_read on public.notification_types for select to authenticated using ((select public.is_active_user()));
drop policy if exists notification_prefs_read on public.notification_prefs;
create policy notification_prefs_read on public.notification_prefs for select to authenticated using (user_id = (select auth.uid()));
drop policy if exists notification_defaults_read on public.project_notification_defaults;
create policy notification_defaults_read on public.project_notification_defaults for select to authenticated
  using (project_id = (select public.my_project()));
-- a person reads only their own notifications (this is also what Realtime sends them)
drop policy if exists notifications_read on public.notifications;
create policy notifications_read on public.notifications for select to authenticated
  using (user_id = (select auth.uid()) and project_id = (select public.my_project()));
drop policy if exists push_subscriptions_read on public.push_subscriptions;
create policy push_subscriptions_read on public.push_subscriptions for select to authenticated using (user_id = (select auth.uid()));
-- notification_once, notify_batches, push_outbox, push_keys: no policy. Only the functions above and the service role.

revoke all on public.notification_types, public.notification_prefs, public.project_notification_defaults, public.notification_once,
  public.notifications, public.push_subscriptions, public.notify_batches, public.push_outbox, public.push_keys from anon, authenticated;
grant select on public.notification_types, public.notification_prefs, public.project_notification_defaults, public.notifications to authenticated;
-- a device's keys stay with the functions; its owner sees only which devices they have
grant select (id, label, created_at, last_ok_at, failed_at) on public.push_subscriptions to authenticated;
-- the key pair: the Edge Function (service role) makes it and reads it; nobody else
revoke all on public.push_keys from public;
grant select, insert on public.push_keys to service_role;

-- ───────────────────────── Realtime and the clock ─────────────────────────
-- The bell hears a new notification at once where the platform has Realtime (RLS lets each person receive only their own rows).
do $$ begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime')
     and not exists (select 1 from pg_publication_tables where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = 'notifications') then
    alter publication supabase_realtime add table public.notifications;
  end if;
exception when others then null;
end $$;

do $$ begin
  if exists (select 1 from pg_proc where proname = 'schedule' and pronamespace = to_regnamespace('cron')) then
    perform cron.schedule('notify_tick', '*/15 * * * *', 'select public.notify_tick()');
  end if;
end $$;

comment on table public.notifications is 'Each person''s notifications: a type and data (codes, never words), where it opens, when it was read';
comment on table public.push_keys is 'The Web Push key pair. Service role only: no policy, no grant to signed-in users';
comment on table public.push_outbox is 'Pushes to send, one per notification and device, with their attempts and outcome';

select public.lock_api();
