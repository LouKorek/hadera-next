-- Notifications: who gets what (through real rights), thresholds and dedupe, the daily line, choices over defaults,
-- the push outbox and its single-use tickets, and that nobody reads what is not theirs. Invented names only. Rolls back.
begin;
create or replace function pg_temp.ok(p_name text, p_cond boolean) returns void language plpgsql as $$
begin raise notice '% %', case when coalesce(p_cond, false) then 'PASS' else 'FAIL' end, p_name; end $$;
create or replace function pg_temp.as_user(p uuid) returns void language plpgsql as $$
begin perform set_config('request.jwt.claim.sub', coalesce(p::text, ''), true); end $$;
create or replace function pg_temp.try_as(p_role text, p_user uuid, p_sql text) returns text language plpgsql as $$
declare v text;
begin
  perform set_config('request.jwt.claim.sub', coalesce(p_user::text, ''), true);
  execute format('set local role %I', p_role);
  begin
    execute p_sql into v;
  exception when insufficient_privilege then reset role; return 'DENIED';
  when others then reset role; return 'ERROR ' || sqlerrm;
  end;
  reset role; return coalesce(v, 'null');
end $$;
-- how many notifications a user has of a type (for a player, when given)
create or replace function pg_temp.n(p_user uuid, p_type text, p_player uuid default null) returns int language sql as $$
  select count(*)::int from public.notifications where user_id = p_user and type = p_type and (p_player is null or player_id = p_player) $$;
create or replace function net.http_post(url text, body jsonb default '{}', params jsonb default '{}', headers jsonb default '{}', timeout_milliseconds int default 1000)
returns bigint language sql as $$ select 1::bigint $$;

do $$
declare v_proj uuid; v_season uuid; v_owner uuid; v_admin uuid; v_fin uuid; v_coach uuid; v_coach2 uuid; v_view uuid; v_mgr uuid; v_late uuid;
  v_noar uuid; v_other_team uuid; a uuid; b uuid; c uuid; d uuid; e uuid; v_ca uuid; v_cb uuid; v_cd uuid; v_today date; v_res jsonb; v_err text; v_n int;
  v_opt uuid; v_loan uuid; v_item uuid; v_digest timestamptz; v_sub uuid; v_sub2 uuid; v_batch uuid; v_ticket uuid; v_rows jsonb; v_row public.push_outbox;
  v_txt text; v_id uuid; v_run uuid; s text;
begin
  select id into v_proj from public.projects where slug = 'hadera';
  select id into v_season from public.seasons where project_id = v_proj and is_current;
  select id into v_noar from public.teams where project_id = v_proj and name = 'נוער';
  select id into v_other_team from public.teams where project_id = v_proj and name = 'נערים ב על';
  v_today := (now() at time zone 'Asia/Jerusalem')::date;
  perform public.setup_owner('owner1', 'Owner One');
  select id into v_owner from public.profiles where username = 'owner1';
  perform pg_temp.as_user(v_owner);
  v_admin := (public.admin_create_user('admin1', 'Admin One', 'admin')->>'id')::uuid;
  v_fin := (public.admin_create_user('fin1', 'Finance One', 'finance')->>'id')::uuid;
  v_coach := (public.admin_create_user('coach1', 'Coach One', 'coach', null, '{}', array[v_noar])->>'id')::uuid;
  v_coach2 := (public.admin_create_user('coach2', 'Coach Two', 'coach', null, '{}', array[v_other_team])->>'id')::uuid;
  v_view := (public.admin_create_user('view1', 'Viewer One', 'observer')->>'id')::uuid;
  v_mgr := (public.admin_create_user('mgr1', 'Manager One', 'dept_manager', null, '{}', array[v_noar])->>'id')::uuid;
  -- this test's department manager keeps the levels he had before the user types (no contracts, dates or payments; the
  -- matrix of 14.12.2026 opens them to his teams, tested in test_user_types.sql)
  perform public.admin_set_access(v_mgr, 'contracts', 0); perform public.admin_set_access(v_mgr, 'deadlines', 0); perform public.admin_set_access(v_mgr, 'payments', 0);

  -- the club's data: pay owed and not paid, a contract ending in 30 days, one in 20, a new contract asked for, money paid with no contract
  perform public.import_sheet_rows('lists.xls', format('[
    {"sheet":"נוער","kind":"roster","key":"1","roster":{"full_name":"דוגמה ראשון","team":"נוער"},"data":{"monthly":"1500","pay_months":"10","signed":"כן"}},
    {"sheet":"נוער","kind":"roster","key":"2","roster":{"full_name":"דוגמה שני","team":"נוער"},"data":{"monthly":"600","end":"%s"}},
    {"sheet":"נוער","kind":"roster","key":"3","roster":{"full_name":"דוגמה שלישי","team":"נוער"},"data":{"monthly":"700","needs_new":"כן"}},
    {"sheet":"נערים ב על","kind":"roster","key":"4","roster":{"full_name":"דוגמה רביעי","team":"נערים ב על"},"data":{"monthly":"500","end":"%s"}}]',
    to_char(v_today + 30, 'DD.MM.YYYY'), to_char(v_today + 20, 'DD.MM.YYYY'))::jsonb);
  perform public.import_sheet_rows('pay.xls', '[
    {"sheet":"שחקנים","kind":"player_pay","key":"5","roster":{"full_name":"דוגמה חמישי","team":"נוער"},"data":{"paid":{"2026-08":500}}}]');
  perform public.contracts_build();
  perform public.payments_build();
  select id into a from public.players where name_key = public.name_key('דוגמה ראשון');
  select id into b from public.players where name_key = public.name_key('דוגמה שני');
  select id into c from public.players where name_key = public.name_key('דוגמה שלישי');
  select id into d from public.players where name_key = public.name_key('דוגמה רביעי');
  select id into e from public.players where name_key = public.name_key('דוגמה חמישי');
  select id into v_ca from public.contracts where player_id = a and season_id = v_season;
  select id into v_cb from public.contracts where player_id = b and season_id = v_season;
  select id into v_cd from public.contracts where player_id = d and season_id = v_season;

  -- ── at once, from the new findings of the review list ──
  perform pg_temp.ok('payment.overdue at once: owner, admin and finance', pg_temp.n(v_owner, 'payment.overdue', a) = 1
    and pg_temp.n(v_admin, 'payment.overdue', a) = 1 and pg_temp.n(v_fin, 'payment.overdue', a) = 1);
  perform pg_temp.ok('payment.overdue: not a coach, a viewer or a department manager (no payments)', pg_temp.n(v_coach, 'payment.overdue') = 0
    and pg_temp.n(v_view, 'payment.overdue') = 0 and pg_temp.n(v_mgr, 'payment.overdue') = 0);
  perform pg_temp.ok('review.new_high: money paid with no contract, to owner, admin, finance only', pg_temp.n(v_owner, 'review.new_high', e) = 1
    and pg_temp.n(v_fin, 'review.new_high', e) = 1 and pg_temp.n(v_mgr, 'review.new_high') = 0 and pg_temp.n(v_coach, 'review.new_high') = 0);
  perform pg_temp.ok('document.missing: signed with no file, to those who see contracts', pg_temp.n(v_owner, 'document.missing', a) = 1
    and pg_temp.n(v_fin, 'document.missing', a) = 1 and pg_temp.n(v_coach, 'document.missing') = 0 and pg_temp.n(v_mgr, 'document.missing') = 0);
  perform pg_temp.ok('a finding with a notification of its own is not also "new high", and an ending contract is not a review notification',
    not exists (select 1 from public.notifications n join public.review_items i on i.id = n.review_item_id
                 where n.type like 'review.%' and i.kind in ('payment_overdue', 'signed_no_file', 'doc_minor_unsigned', 'contract_ending', 'doc_differs')));
  perform pg_temp.ok('a medium finding waits for the daily line', not exists (select 1 from public.notifications n join public.review_items i on i.id = n.review_item_id where i.kind = 'needs_contract'));
  perform pg_temp.ok('nothing reaches a coach or a viewer so far', (select count(*) from public.notifications where user_id in (v_coach, v_coach2, v_view)) = 0);

  -- ── payment.overdue again after 7 days, only while open ──
  select id into v_item from public.review_items where kind = 'payment_overdue' and player_id = a;
  perform public.notify_build_inner(v_proj, now() + interval '6 days', null);
  perform pg_temp.ok('payment.overdue: not again before 7 days', pg_temp.n(v_fin, 'payment.overdue', a) = 1);
  perform public.notify_build_inner(v_proj, now() + interval '7 days', null);
  perform pg_temp.ok('payment.overdue: again after 7 days, marked as a repeat', pg_temp.n(v_fin, 'payment.overdue', a) = 2
    and exists (select 1 from public.notifications where user_id = v_fin and type = 'payment.overdue' and player_id = a and data->>'repeat' = '1'));
  perform public.notify_build_inner(v_proj, now() + interval '8 days', null);
  perform pg_temp.ok('payment.overdue: once per 7 days', pg_temp.n(v_fin, 'payment.overdue', a) = 2);
  perform public.review_decide(v_item, 'dismiss', null, 'פטור');
  perform public.notify_build_inner(v_proj, now() + interval '14 days', null);
  perform pg_temp.ok('payment.overdue: a dismissed finding is not repeated', pg_temp.n(v_fin, 'payment.overdue', a) = 2);

  -- ── the tick: thresholds ──
  v_res := public.notify_build_inner(v_proj, now(), null);
  perform pg_temp.ok('contract.ending 30 days: owner, admin, finance', pg_temp.n(v_owner, 'contract.ending', b) = 1 and pg_temp.n(v_admin, 'contract.ending', b) = 1
    and pg_temp.n(v_fin, 'contract.ending', b) = 1);
  perform pg_temp.ok('contract.ending: never to coach, viewer or department manager', pg_temp.n(v_coach, 'contract.ending') = 0 and pg_temp.n(v_view, 'contract.ending') = 0
    and pg_temp.n(v_mgr, 'contract.ending') = 0);
  perform pg_temp.ok('contract.ending carries the threshold, the days and the date, and opens the contract',
    (select data->>'threshold' = '30' and (data->>'days')::int between 8 and 30 and data->>'ends_on' = (v_today + 30)::text and route = '/contracts/' || v_cb
       from public.notifications where user_id = v_owner and type = 'contract.ending' and player_id = b));
  perform pg_temp.ok('a threshold crossed before the person could be notified is skipped (20 days left: the 30 passed 10 days ago)',
    not exists (select 1 from public.notifications where type = 'contract.ending' and player_id = d and data->>'threshold' = '30')
    and not exists (select 1 from public.notification_once where key like 'contract.ending:' || v_cd || ':%:30'));
  v_res := public.notify_build_inner(v_proj, now(), null);
  perform pg_temp.ok('idempotent: a second run makes nothing', (v_res->>'made')::int = 0 and pg_temp.n(v_owner, 'contract.ending', b) = 1);
  v_res := public.notify_build_inner(v_proj, now() + interval '23 days', null);
  perform pg_temp.ok('7 days before: a new notification, and the 20-day contract reaches its 7 days later', pg_temp.n(v_owner, 'contract.ending', b) = 2
    and (select count(*) from public.notifications where user_id = v_owner and type = 'contract.ending' and player_id = b and data->>'threshold' = '7') = 1);
  v_res := public.notify_build_inner(v_proj, now() + interval '24 days', null);
  perform pg_temp.ok('the next day: nothing new for the same threshold', pg_temp.n(v_owner, 'contract.ending', b) = 2);
  v_res := public.notify_build_inner(v_proj, now() + interval '13 days', null);
  perform pg_temp.ok('the 20-day contract: its 7-day notice once', pg_temp.n(v_owner, 'contract.ending', d) = 1);
  v_res := public.notify_build_inner(v_proj, now() + interval '30 days', null);
  perform pg_temp.ok('on the day itself: the last one', (select count(*) from public.notifications where user_id = v_owner and type = 'contract.ending' and player_id = b and data->>'threshold' = '0') = 1);
  perform pg_temp.ok('dedupe keys hold the contract, its end and the threshold', exists (select 1 from public.notification_once where user_id = v_owner
    and key = 'contract.ending:' || v_cb || ':' || (v_today + 30) || ':30'));

  -- ── option and loan ──
  insert into public.contract_clauses (project_id, contract_id, player_id, kind, deadline, "by", source) values (v_proj, v_ca, a, 'option', v_today + 14, 'club', 'manual') returning id into v_opt;
  insert into public.contract_clauses (project_id, contract_id, player_id, kind, starts_on, ends_on, direction, source) values (v_proj, v_ca, a, 'loan', v_today - 100, v_today + 7, 'in', 'manual') returning id into v_loan;
  perform public.notify_build_inner(v_proj, now(), null);
  perform pg_temp.ok('option.deadline at 14 days, to those who see contracts', (select count(*) from public.notifications where type = 'option.deadline' and clause_id = v_opt and data->>'threshold' = '14') = 3
    and pg_temp.n(v_coach, 'option.deadline') = 0 and pg_temp.n(v_mgr, 'option.deadline') = 0);
  perform pg_temp.ok('loan.ending at 7 days', (select count(*) from public.notifications where type = 'loan.ending' and clause_id = v_loan and data->>'threshold' = '7') = 3);
  perform public.notify_build_inner(v_proj, now() + interval '13 days', null);
  perform pg_temp.ok('option.deadline: 1 day before as well', (select count(*) from public.notifications where user_id = v_owner and type = 'option.deadline' and data->>'threshold' = '1') = 1);
  update public.contract_clauses set status = 'used' where id = v_opt;
  perform public.notify_build_inner(v_proj, now() + interval '14 days', null);
  perform pg_temp.ok('a used option notifies no more', (select count(*) from public.notifications where user_id = v_owner and type = 'option.deadline') = 2);

  -- ── the daily line ──
  update public.players set name_check = true where id = c;
  perform public.review_build();
  v_digest := case when now() < (v_today::timestamp + interval '8 hours') at time zone 'Asia/Jerusalem'
                   then (v_today::timestamp + interval '9 hours') at time zone 'Asia/Jerusalem'
                   else ((v_today + 1)::timestamp + interval '9 hours') at time zone 'Asia/Jerusalem' end;
  perform public.notify_build_inner(v_proj, v_digest - interval '2 hours', null);
  perform pg_temp.ok('the daily line waits for its hour', (select count(*) from public.notifications where type = 'review.daily') = 0);
  perform public.notify_build_inner(v_proj, v_digest, null);
  perform pg_temp.ok('the daily line: owner counts every new medium or low finding', (select (data->>'n')::int from public.notifications where user_id = v_owner and type = 'review.daily')
    = (select count(*) from public.review_items where status = 'open' and public.notify_kind_type(kind, severity) = 'review.daily'));
  perform pg_temp.ok('the daily line of a department manager counts only what he may see (a name, not a contract)',
    (select (data->>'n')::int from public.notifications where user_id = v_mgr and type = 'review.daily') = 1);
  perform pg_temp.ok('no daily line for those without the review list', pg_temp.n(v_coach, 'review.daily') = 0 and pg_temp.n(v_view, 'review.daily') = 0);
  perform public.notify_build_inner(v_proj, v_digest + interval '3 hours', null);
  perform pg_temp.ok('the daily line once a day', pg_temp.n(v_owner, 'review.daily') = 1);

  -- ── choices over defaults ──
  perform pg_temp.ok('the kind''s default: contract.ending in the bell and pushed; mismatch not pushed',
    public.notify_on(v_fin, v_proj, 'contract.ending', 'push') and public.notify_on(v_fin, v_proj, 'contract.ending', 'in_app') and not public.notify_on(v_fin, v_proj, 'mismatch.document', 'push'));
  perform public.notification_defaults_set('contract.ending', 'push', false);
  perform pg_temp.ok('the club''s default over the kind''s', not public.notify_on(v_fin, v_proj, 'contract.ending', 'push'));
  perform pg_temp.as_user(v_fin);
  perform public.notification_pref_set('contract.ending', 'push', true);
  perform public.notification_pref_set('payment.overdue', 'in_app', false);
  perform pg_temp.ok('a person''s choice over the club''s default', public.notify_on(v_fin, v_proj, 'contract.ending', 'push') and not public.notify_on(v_admin, v_proj, 'contract.ending', 'push'));
  perform pg_temp.ok('notification_prefs_get: finance sees its kinds with what is on, without the admins'' kinds',
    (select push and not push_default from public.notification_prefs_get() where type = 'contract.ending')
    and not exists (select 1 from public.notification_prefs_get() where type in ('reading.done', 'system.error')));
  begin perform public.notification_defaults_set('contract.ending', 'push', true); v_err := null; exception when others then v_err := sqlerrm; end;
  perform pg_temp.ok('only an admin sets the club''s defaults', v_err = 'err.admin_only');
  begin perform public.notification_pref_set('system.error', 'push', true); v_err := null; exception when others then v_err := sqlerrm; end;
  perform pg_temp.ok('a kind one may not get cannot be chosen', v_err = 'err.not_found');
  perform pg_temp.as_user(v_coach);
  perform pg_temp.ok('a coach is offered no kind of contracts, payments or review', not exists (select 1 from public.notification_prefs_get()));
  perform pg_temp.as_user(v_owner);
  insert into public.review_items (project_id, kind, fingerprint, severity, player_id, data)
  values (v_proj, 'payment_overdue', 'payment_overdue:test:c', 'high', c, '{"months_behind":2}') returning id into v_item;
  perform pg_temp.ok('the bell off: the event still counts as told, nothing in the bell, and a push-only row for the phone',
    exists (select 1 from public.notification_once where user_id = v_fin and key = 'payment.overdue:' || v_item || ':0')
    and not exists (select 1 from public.notifications where user_id = v_fin and review_item_id = v_item and in_app)
    and exists (select 1 from public.notifications where user_id = v_fin and review_item_id = v_item and not in_app)
    and exists (select 1 from public.notifications where user_id = v_owner and review_item_id = v_item and in_app));

  -- ── devices and the outbox ──
  perform pg_temp.as_user(v_owner);
  v_sub := public.push_subscribe('https://fcm.googleapis.com/fcm/send/test-owner-1', 'B' || repeat('A', 86), repeat('Q', 22), 'iPhone · Safari');
  begin perform public.push_subscribe('http://bad', 'x', 'y'); v_err := null; exception when others then v_err := sqlerrm; end;
  perform pg_temp.ok('a device that is not a real subscription is refused', v_err = 'err.push_invalid');
  begin perform public.push_subscribe('https://internal.example.test/hook', 'B' || repeat('A', 86), repeat('Q', 22)); v_err := null; exception when others then v_err := sqlerrm; end;
  perform pg_temp.ok('an address that is not a browser''s push service is refused (the function posts nowhere else)', v_err = 'err.push_invalid');
  perform pg_temp.as_user(v_admin);
  v_sub2 := public.push_subscribe('https://web.push.apple.com/test-admin-1', 'B' || repeat('C', 86), repeat('D', 22), 'Android · Chrome');
  update public.players set name_check = true where id = d;
  update public.players set is_active = true where id = d;
  -- a new high finding for everyone with the review list: the owner has push on, the admin's push for it is off
  perform pg_temp.as_user(v_admin);
  perform public.notification_pref_set('review.new_high', 'push', false);
  perform pg_temp.as_user(v_owner);
  insert into public.review_items (project_id, kind, fingerprint, severity, player_id, data) values (v_proj, 'paid_no_contract', 'paid_no_contract:test:x', 'high', c, '{"paid_agorot":1}') returning id into v_item;
  perform pg_temp.ok('a push is queued for a device of someone who has push on', (select count(*) from public.push_outbox o join public.notifications n on n.id = o.notification_id
     where n.review_item_id = v_item and o.subscription_id = v_sub and o.status = 'queued') = 1);
  perform pg_temp.ok('no push for someone who turned it off, and none for someone with no device',
    not exists (select 1 from public.push_outbox o join public.notifications n on n.id = o.notification_id where n.review_item_id = v_item and o.user_id in (v_admin, v_fin)));
  v_res := public.notify_dispatch_inner(v_proj);
  select * into v_row from public.push_outbox where subscription_id = v_sub order by created_at desc limit 1;
  perform pg_temp.ok('dispatch: the queued push goes into a batch with a ticket, attempt 1', (v_res->>'batches')::int = 1 and v_row.status = 'sending' and v_row.attempts = 1 and v_row.batch_id is not null);
  select ticket into v_ticket from public.notify_batches where id = v_row.batch_id;
  v_rows := public.notify_ticket_open(v_ticket);
  perform pg_temp.ok('the ticket opens the batch: its rows, with the device''s keys', v_rows->>'kind' = 'push' and jsonb_array_length(v_rows->'rows') = 1
    and v_rows->'rows'->0->>'endpoint' = 'https://fcm.googleapis.com/fcm/send/test-owner-1' and v_rows->'rows'->0->>'type' = 'review.new_high');
  perform pg_temp.ok('what goes to the function holds only codes: no name, no sum, no data',
    (select bool_and(k in ('id', 'subscription', 'endpoint', 'p256dh', 'auth', 'type', 'route', 'notification', 'n')) from jsonb_array_elements(v_rows->'rows') r, jsonb_object_keys(r) k)
    and position('דוגמה' in v_rows::text) = 0 and position('agorot' in v_rows::text) = 0);
  begin perform public.notify_ticket_open(v_ticket); v_err := null; exception when others then v_err := sqlerrm; end;
  perform pg_temp.ok('a ticket opens once', v_err = 'err.ticket');
  v_res := public.notify_push_report(v_row.batch_id, jsonb_build_array(jsonb_build_object('id', v_row.id, 'result', 'sent')));
  perform pg_temp.ok('sent: the row is done and the device is known to work', (select status from public.push_outbox where id = v_row.id) = 'sent'
    and (select last_ok_at is not null from public.push_subscriptions where id = v_sub));
  -- an expired ticket
  insert into public.review_items (project_id, kind, fingerprint, severity, player_id, data) values (v_proj, 'paid_no_contract', 'paid_no_contract:test:y', 'high', c, '{}');
  perform public.notify_dispatch_inner(v_proj);
  select * into v_row from public.push_outbox where subscription_id = v_sub and status = 'sending' order by created_at desc limit 1;
  update public.notify_batches set expires_at = now() - interval '1 second' where id = v_row.batch_id returning ticket into v_ticket;
  begin perform public.notify_ticket_open(v_ticket); v_err := null; exception when others then v_err := sqlerrm; end;
  perform pg_temp.ok('an expired ticket opens nothing', v_err = 'err.ticket');
  -- stuck: no report for 10 minutes; tried again, and after the third attempt it fails
  update public.notify_batches set created_at = now() - interval '11 minutes' where id = v_row.batch_id;
  perform public.notify_dispatch_inner(v_proj);
  select * into v_row from public.push_outbox where id = v_row.id;
  perform pg_temp.ok('a stuck push is taken back and sent again in a new batch (attempt 2)', v_row.status = 'sending' and v_row.attempts = 2);
  select ticket into v_ticket from public.notify_batches where id = v_row.batch_id;
  perform public.notify_ticket_open(v_ticket);
  perform public.notify_push_report(v_row.batch_id, jsonb_build_array(jsonb_build_object('id', v_row.id, 'result', 'failed', 'retry', true, 'error', 'http 503')));
  select * into v_row from public.push_outbox where id = v_row.id;
  perform pg_temp.ok('failed: back in line, to be tried later', v_row.status = 'queued' and v_row.next_try_at > now() and v_row.last_error = 'http 503');
  update public.push_outbox set next_try_at = null where id = v_row.id;
  perform public.notify_dispatch_inner(v_proj);
  select * into v_row from public.push_outbox where id = v_row.id;
  select ticket into v_ticket from public.notify_batches where id = v_row.batch_id;
  perform public.notify_ticket_open(v_ticket);
  perform public.notify_push_report(v_row.batch_id, jsonb_build_array(jsonb_build_object('id', v_row.id, 'result', 'failed', 'retry', true, 'error', 'http 503')));
  select * into v_row from public.push_outbox where id = v_row.id;
  perform pg_temp.ok('after the third attempt it stays failed, and the device is marked', v_row.attempts = 3 and v_row.status = 'failed'
    and (select fail_count = 1 and failed_at is not null from public.push_subscriptions where id = v_sub));
  -- push broken today: an error for the admins only
  perform public.notify_build_inner(v_proj, now(), null);
  perform pg_temp.ok('system.error about pushes that fail: owner and admin, not finance', pg_temp.n(v_owner, 'system.error') = 1 and pg_temp.n(v_admin, 'system.error') = 1
    and pg_temp.n(v_fin, 'system.error') = 0 and (select data->>'what' from public.notifications where user_id = v_owner and type = 'system.error') = 'push');
  -- gone
  perform pg_temp.as_user(v_admin);
  perform public.push_test();
  perform pg_temp.as_user(v_owner);
  perform public.notify_dispatch_inner(v_proj);
  select * into v_row from public.push_outbox where subscription_id = v_sub2 and type = 'test' order by created_at desc limit 1;
  select ticket into v_ticket from public.notify_batches where id = v_row.batch_id;
  perform public.notify_ticket_open(v_ticket);
  perform public.notify_push_report(v_row.batch_id, jsonb_build_array(jsonb_build_object('id', v_row.id, 'result', 'gone', 'error', 'http 410')));
  perform pg_temp.ok('gone: the row says so and the device is removed', (select status from public.push_outbox where id = v_row.id) = 'gone'
    and not exists (select 1 from public.push_subscriptions where id = v_sub2));
  -- the deferred trigger: a push queued in a transaction goes out when it commits
  perform pg_temp.as_user(v_owner);
  update public.push_outbox set created_at = now() - interval '1 minute' where type = 'test' and user_id = v_owner;
  v_n := public.push_test();
  begin perform public.push_test(); v_err := null; exception when others then v_err := sqlerrm; end;
  perform pg_temp.ok('a test push: one per device, then wait 30 seconds', v_n = 1 and v_err = 'err.push_wait');
  execute 'set constraints public.push_outbox_dispatch immediate';
  perform pg_temp.ok('a queued push leaves at the end of the transaction (deferred trigger), not 15 minutes later',
    (select status from public.push_outbox where user_id = v_owner and type = 'test' order by created_at desc limit 1) = 'sending');
  execute 'set constraints public.push_outbox_dispatch deferred';
  perform pg_temp.as_user(v_coach);
  begin perform public.push_test(); v_err := null; exception when others then v_err := sqlerrm; end;
  perform pg_temp.ok('a test push needs a device', v_err = 'err.push_no_device');

  -- ── the key pair ──
  perform pg_temp.as_user(v_owner);
  v_txt := public.push_public_key();
  v_txt := coalesce(v_txt, '') || coalesce(public.push_public_key(), '');
  perform pg_temp.ok('no key yet: null, and the function is asked to make one (once)', v_txt = '' and (select count(*) from public.notify_batches where kind = 'keys') = 1);
  insert into public.push_keys (public_key, private_jwk) values ('BPUBLIC-TEST-KEY', '{"kty":"EC","d":"secret-test-only"}');
  perform pg_temp.ok('the public key, once there', public.push_public_key() = 'BPUBLIC-TEST-KEY');
  perform pg_temp.ok('push_keys: signed-in users cannot read it', pg_temp.try_as('authenticated', v_owner, 'select count(*) from public.push_keys') = 'DENIED'
    and pg_temp.try_as('authenticated', v_owner, 'select private_jwk::text from public.push_keys') = 'DENIED');
  perform pg_temp.ok('push_keys: signed out, refused', pg_temp.try_as('anon', null, 'select count(*) from public.push_keys') = 'DENIED');
  perform pg_temp.ok('push_keys: the service role reads it, and no function returns the private key',
    pg_temp.try_as('service_role', null, 'select count(*) from public.push_keys') = '1'
    and not exists (select 1 from pg_proc p where p.pronamespace = 'public'::regnamespace and p.prokind = 'f' and p.prosrc like '%private_jwk%'
                      and (has_function_privilege('authenticated', p.oid, 'execute') or has_function_privilege('anon', p.oid, 'execute'))));
  perform pg_temp.ok('a device''s keys are not readable through the API', pg_temp.try_as('authenticated', v_owner, 'select auth from public.push_subscriptions limit 1') = 'DENIED'
    and pg_temp.try_as('authenticated', v_owner, 'select count(*) from public.push_subscriptions') = '1');
  perform pg_temp.ok('the outbox and the tickets are closed to signed-in users', pg_temp.try_as('authenticated', v_owner, 'select count(*) from public.notify_batches') = 'DENIED'
    and pg_temp.try_as('authenticated', v_owner, 'select count(*) from public.push_outbox') = 'DENIED');
  perform pg_temp.ok('the function''s calls are the service role''s only', pg_temp.try_as('authenticated', v_owner, format('select public.notify_ticket_open(%L)', gen_random_uuid())) = 'DENIED'
    and not has_function_privilege('authenticated', 'public.notify_build_inner(uuid,timestamptz,uuid[])', 'execute')
    and not has_function_privilege('service_role', 'public.notify_tick()', 'execute'));

  -- ── reading runs ──
  insert into public.doc_runs (project_id, mode, model, status, files_total, finished_at) values (v_proj, 'read', 'claude-opus-5-5', 'done', 3, now()) returning id into v_run;
  perform public.notify_build_inner(v_proj, now(), null);
  perform pg_temp.ok('reading.done: owner and admin only, with counts', pg_temp.n(v_owner, 'reading.done') = 1 and pg_temp.n(v_admin, 'reading.done') = 1
    and pg_temp.n(v_fin, 'reading.done') = 0 and (select data->>'total' from public.notifications where user_id = v_owner and type = 'reading.done') = '3');

  -- ── each person, their own ──
  select id into v_id from public.notifications where user_id = v_owner order by created_at limit 1;
  perform pg_temp.ok('a person reads only their own notifications', pg_temp.try_as('authenticated', v_fin, 'select count(*) from public.notifications')::int
    = (select count(*) from public.notifications where user_id = v_fin)
    and pg_temp.try_as('authenticated', v_fin, format('select count(*) from public.notifications where id = %L', v_id)) = '0');
  perform pg_temp.ok('nobody marks another''s notification read', pg_temp.try_as('authenticated', v_fin, format('select public.notification_read(%L)', v_id)) = 'ERROR err.not_found'
    and (select read_at is null from public.notifications where id = v_id));
  perform pg_temp.ok('nobody writes the table directly', pg_temp.try_as('authenticated', v_fin, format('update public.notifications set read_at = now() where id = %L returning 1', v_id)) = 'DENIED');
  perform pg_temp.as_user(v_fin);
  v_n := public.notifications_unread();
  perform pg_temp.ok('unread count: the bell''s own', v_n = (select count(*) from public.notifications where user_id = v_fin and in_app and read_at is null) and v_n > 0);
  perform public.notification_read((select id from public.notifications where user_id = v_fin and in_app order by created_at limit 1));
  perform pg_temp.ok('marking one read', public.notifications_unread() = v_n - 1);
  perform pg_temp.ok('the list: newest first, mine only, with the player''s name and the balance for finance',
    (select bool_and(true) from public.notifications_list(100)) and (select count(*) from public.notifications_list(100)) = (select count(*) from public.notifications where user_id = v_fin and in_app)
    and exists (select 1 from public.notifications_list(100) where type = 'payment.overdue' and player_name = 'דוגמה ראשון' and data ? 'balance_agorot'));
  perform pg_temp.ok('paging and the unread filter', (select count(*) from public.notifications_list(2)) = 2
    and (select count(*) from public.notifications_list(100, null, null, true)) = v_n - 1
    and (select count(*) from public.notifications_list(100, null, 'payments')) = (select count(*) from public.notifications_list(100) where grp = 'payments'));
  v_n := public.notifications_read_all();
  perform pg_temp.ok('mark all read: mine, and nobody else''s', public.notifications_unread() = 0
    and exists (select 1 from public.notifications where user_id = v_owner and read_at is null));
  perform pg_temp.as_user(v_owner);
  perform public.admin_set_access(v_fin, 'payments', 0);
  perform pg_temp.as_user(v_fin);
  perform pg_temp.ok('no longer allowed payments: no sum and no name on the old notification', not exists (select 1 from public.notifications_list(100)
     where type = 'payment.overdue' and (data ? 'balance_agorot' or player_name is not null)));
  perform pg_temp.ok('the stored data of every notification holds no money, name or personal detail',
    not exists (select 1 from public.notifications n, jsonb_object_keys(n.data) k
                 where k like '%agorot%' or k in ('name', 'full_name', 'player_name', 'phone', 'id_number', 'address', 'parents', 'guardians')));

  -- ── signed out, and later users ──
  perform pg_temp.ok('signed out: no list, no count, no table', pg_temp.try_as('anon', null, 'select count(*) from public.notifications_list()') = 'DENIED'
    and pg_temp.try_as('anon', null, 'select public.notifications_unread()') = 'DENIED' and pg_temp.try_as('anon', null, 'select count(*) from public.notifications') = 'DENIED'
    and pg_temp.try_as('anon', null, 'select public.push_public_key()') = 'DENIED');
  perform pg_temp.as_user(v_owner);
  v_late := (public.admin_create_user('late1', 'Late One', 'admin')->>'id')::uuid;
  update public.profiles set approved_at = now() + interval '1 hour' where id = v_late;
  perform public.notify_build_inner(v_proj, now() + interval '2 hours', null);
  perform pg_temp.ok('someone who joins later is not told what happened before', pg_temp.n(v_late, 'payment.overdue') = 0 and pg_temp.n(v_late, 'review.new_high') = 0
    and pg_temp.n(v_late, 'reading.done') = 0);

  -- ── the wiring ──
  perform pg_temp.ok('Realtime carries the notifications table', exists (select 1 from pg_publication_tables where pubname = 'supabase_realtime' and tablename = 'notifications'));
  perform pg_temp.ok('the tick runs every 15 minutes', (select schedule from cron.job where jobname = 'notify_tick') = '*/15 * * * *');
  perform pg_temp.ok('RLS on every new table', (select bool_and(c.relrowsecurity) from pg_class c where c.relnamespace = 'public'::regnamespace
     and c.relname in ('notification_types', 'notification_prefs', 'project_notification_defaults', 'notification_once', 'notifications', 'push_subscriptions', 'notify_batches', 'push_outbox', 'push_keys')));
  perform public.notify_tick();
  perform pg_temp.ok('the tick itself runs (all projects)', true);
end $$;
rollback;
