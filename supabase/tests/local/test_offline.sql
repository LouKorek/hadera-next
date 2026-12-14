-- Writes made without a network (stage 9b): apply_once applies each id once, as the caller, only to the functions on
-- its list; ids belong to their user; a refused call is not kept; old ids are cleaned every day.
-- Invented names and numbers only. Rolls back.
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
-- apply_once as one user (signed in), its answer or its error
create or replace function pg_temp.once(p_user uuid, p_id uuid, p_fn text, p_args jsonb) returns text language sql as $$
  select pg_temp.try_as('authenticated', p_user, format('select public.apply_once(%L::uuid, %L, %L::jsonb)::text', p_id, p_fn, p_args)) $$;
create or replace function net.http_post(url text, body jsonb default '{}', params jsonb default '{}', headers jsonb default '{}', timeout_milliseconds int default 1000)
returns bigint language sql as $$ select 1::bigint $$;

do $$
declare v_proj uuid; v_season uuid; v_owner uuid; v_fin uuid; v_coach uuid; a uuid; v_c uuid; id1 uuid := gen_random_uuid(); id2 uuid := gen_random_uuid();
  id3 uuid := gen_random_uuid(); id4 uuid := gen_random_uuid(); id5 uuid := gen_random_uuid(); id6 uuid := gen_random_uuid(); id7 uuid := gen_random_uuid();
  id8 uuid := gen_random_uuid(); id9 uuid := gen_random_uuid(); id10 uuid := gen_random_uuid(); id11 uuid := gen_random_uuid(); id12 uuid := gen_random_uuid();
  v text; v2 text; j jsonb; v_pay uuid; v_n int; v_audit int; it1 uuid; it2 uuid; it3 uuid; n1 uuid; v_cl uuid; args jsonb;
begin
  select id into v_proj from public.projects where slug = 'hadera';
  select id into v_season from public.seasons where project_id = v_proj and is_current;
  perform public.setup_owner('owner1', 'Owner One');
  select id into v_owner from public.profiles where username = 'owner1';
  perform pg_temp.as_user(v_owner);
  v_fin := (public.admin_create_user('fin1', 'Finance One', 'finance')->>'id')::uuid;
  v_coach := (public.admin_create_user('coach1', 'Coach One', 'coach', null, (select array_agg(id) from public.departments))->>'id')::uuid;
  perform public.import_sheet_rows('lists.xls', '[
    {"sheet":"נוער","kind":"roster","key":"1","roster":{"full_name":"אלף ניסוי","team":"נוער"},"data":{"monthly":"1500","pay_months":"10","signed":"כן"}},
    {"sheet":"נוער","kind":"roster","key":"2","roster":{"full_name":"בית ניסוי","team":"נוער"},"data":{"monthly":"900","signed":"כן"}},
    {"sheet":"נוער","kind":"roster","key":"3","roster":{"full_name":"גימל ניסוי","team":"נוער"},"data":{"monthly":"700","needs_new":"כן"}}]');
  perform public.contracts_build();
  perform public.review_build();
  select id into a from public.players where name_key = public.name_key('אלף ניסוי');
  select id into v_c from public.contracts where player_id = a and season_id = v_season;
  args := jsonb_build_object('p_player', a, 'p_month', '2026-09-01', 'p_amount_agorot', 150000, 'p_paid_on', '2026-10-05', 'p_note', 'מהמגרש');

  -- ───────── once per id ─────────
  v := pg_temp.once(v_owner, id1, 'payment_add', args);
  j := v::jsonb;
  select id into v_pay from public.payments where player_id = a and source = 'manual';
  perform pg_temp.ok('a payment sent with an id is applied, and the answer says so', j->>'status' = 'applied' and (j->>'result') = v_pay::text and (select amount_agorot from public.payments where id = v_pay) = 150000);
  v2 := pg_temp.once(v_owner, id1, 'payment_add', args);
  perform pg_temp.ok('the same id again changes nothing and returns the first answer', (v2::jsonb)->>'status' = 'repeat' and (v2::jsonb)->'result' = j->'result'
    and (select count(*) from public.payments where player_id = a and source = 'manual') = 1);
  v2 := pg_temp.once(v_owner, id1, 'payment_add', args);
  perform pg_temp.ok('and a third time: still one payment', (select count(*) from public.payments where player_id = a and source = 'manual') = 1 and (v2::jsonb)->>'status' = 'repeat');
  perform pg_temp.ok('the id is kept with its user, the function and only a fingerprint of the arguments', exists (select 1 from public.client_mutations
    where id = id1 and user_id = v_owner and fn = 'payment_add' and args_md5 = md5(args::text) and project_id = v_proj)
    and not exists (select 1 from information_schema.columns where table_schema = 'public' and table_name = 'client_mutations' and column_name in ('args', 'p_args', 'amount_agorot')));
  v := pg_temp.once(v_owner, id1, 'payment_add', args || '{"p_amount_agorot": 1}');
  perform pg_temp.ok('the same id with other arguments is refused, nothing changes', v = 'ERROR err.mutation_mismatch'
    and (select count(*) from public.payments where player_id = a and source = 'manual') = 1);
  v := pg_temp.once(v_owner, id1, 'payment_delete', jsonb_build_object('p_id', v_pay));
  perform pg_temp.ok('the same id for another function is refused', v = 'ERROR err.mutation_mismatch'
    and exists (select 1 from public.payments where id = v_pay));
  v := pg_temp.once(v_owner, id2, 'payment_add', args);
  perform pg_temp.ok('two ids with the same arguments are two payments (the id names the act, not its contents)', (v::jsonb)->>'status' = 'applied'
    and (select count(*) from public.payments where player_id = a and source = 'manual') = 2);

  -- ───────── only the functions on the list ─────────
  v := pg_temp.once(v_owner, id3, 'contract_update', jsonb_build_object('p_id', v_c, 'p', '{"monthly_agorot": 1}'));
  perform pg_temp.ok('a function outside the list is refused: a contract edit', v = 'ERROR err.fn_not_allowed'
    and (select monthly_agorot from public.contracts where id = v_c) = 150000);
  v := pg_temp.once(v_owner, id3, 'admin_create_user', '{"p_username":"x1"}');
  perform pg_temp.ok('... creating a user, rebuilding payments, a made-up name: refused', v = 'ERROR err.fn_not_allowed'
    and pg_temp.once(v_owner, id3, 'payments_build', '{}') = 'ERROR err.fn_not_allowed' and pg_temp.once(v_owner, id3, 'payment_add; drop table x', '{}') = 'ERROR err.fn_not_allowed');
  perform pg_temp.ok('a refused function leaves no id behind', not exists (select 1 from public.client_mutations where id = id3));

  -- ───────── the caller's own rights ─────────
  v := pg_temp.once(v_coach, id4, 'payment_add', args);
  perform pg_temp.ok('a coach cannot add a payment through it', v = 'ERROR err.not_allowed'
    and (select count(*) from public.payments where player_id = a and source = 'manual') = 2);
  perform pg_temp.ok('the coach''s refused call is not kept as applied', not exists (select 1 from public.client_mutations where id = id4));
  v := pg_temp.once(v_fin, id4, 'payment_add', args);
  perform pg_temp.ok('finance may (the same right as on the payments screen)', (v::jsonb)->>'status' = 'applied'
    and (select user_id from public.client_mutations where id = id4) = v_fin);
  perform pg_temp.ok('signed out: apply_once cannot be called', pg_temp.try_as('anon', null, format('select public.apply_once(%L::uuid, ''payment_add'', %L::jsonb)::text', gen_random_uuid(), args)) = 'DENIED');
  update public.profiles set status = 'locked' where id = v_coach;
  v := pg_temp.once(v_coach, gen_random_uuid(), 'notifications_read_all', '{}');
  perform pg_temp.ok('a locked user cannot call it', v = 'ERROR err.not_allowed');

  -- ───────── ids belong to their user ─────────
  v := pg_temp.once(v_fin, id1, 'payment_add', args);
  perform pg_temp.ok('another user sending my id is refused and applies nothing', v = 'ERROR err.mutation_foreign'
    and (select count(*) from public.payments where player_id = a and source = 'manual') = 3);
  perform pg_temp.ok('another user cannot read my ids; I read only mine', pg_temp.try_as('authenticated', v_fin, format('select count(*) from public.client_mutations where id = %L', id1)) = '0'
    and pg_temp.try_as('authenticated', v_owner, format('select count(*) from public.client_mutations where id = %L', id1)) = '1'
    and pg_temp.try_as('authenticated', v_fin, 'select count(*) from public.client_mutations') = '1');
  perform pg_temp.ok('nobody writes the ids directly', pg_temp.try_as('authenticated', v_owner, format('insert into public.client_mutations (id, user_id, fn, args_md5) values (%L, %L, ''payment_add'', ''x'') returning 1', gen_random_uuid(), v_owner)) = 'DENIED'
    and pg_temp.try_as('authenticated', v_owner, format('delete from public.client_mutations where id = %L returning 1', id1)) = 'DENIED');

  -- ───────── a refused call is not kept ─────────
  v := pg_temp.once(v_owner, id5, 'payment_delete', jsonb_build_object('p_id', gen_random_uuid()));
  perform pg_temp.ok('removing a payment that is not there fails and is not kept', v = 'ERROR err.not_found'
    and not exists (select 1 from public.client_mutations where id = id5));
  v := pg_temp.once(v_owner, id6, 'payment_add', args || '{"p_month": "not a date"}');
  perform pg_temp.ok('arguments of the wrong shape are refused before anything runs', v = 'ERROR err.value_invalid'
    and pg_temp.once(v_owner, id6, 'payment_delete', '{"p_id": "x"}') = 'ERROR err.value_invalid'
    and pg_temp.try_as('authenticated', v_owner, format('select public.apply_once(null, ''payment_add'', %L::jsonb)::text', args)) = 'ERROR err.value_invalid'
    and not exists (select 1 from public.client_mutations where id = id6));
  v := pg_temp.once(v_owner, id5, 'payment_delete', jsonb_build_object('p_id', v_pay));
  perform pg_temp.ok('a removal applies once; sent again it answers as before, without "not found"', (v::jsonb)->>'status' = 'applied' and not exists (select 1 from public.payments where id = v_pay)
    and (pg_temp.once(v_owner, id5, 'payment_delete', jsonb_build_object('p_id', v_pay))::jsonb)->>'status' = 'repeat');

  -- ───────── review decisions, one and many ─────────
  select id into it1 from public.review_items where kind = 'signed_no_file' and player_id = a;
  select id into it2 from public.review_items where kind = 'signed_no_file' and player_id = (select id from public.players where name_key = public.name_key('בית ניסוי'));
  select id into it3 from public.review_items where kind = 'needs_contract';
  select count(*) into v_audit from public.audit_log where action like 'review.%';
  v := pg_temp.once(v_owner, id7, 'review_decide', jsonb_build_object('p_id', it1, 'p_action', 'done', 'p_note', 'נבדק', 'p_expect_status', 'open'));
  perform pg_temp.ok('a decision applies once, with its audit line', (v::jsonb)->>'status' = 'applied' and (select status from public.review_items where id = it1) = 'done'
    and (select count(*) from public.audit_log where action like 'review.%') = v_audit + 1);
  perform pg_temp.once(v_owner, id7, 'review_decide', jsonb_build_object('p_id', it1, 'p_action', 'done', 'p_note', 'נבדק', 'p_expect_status', 'open'));
  perform pg_temp.ok('sent again: no second decision, no second audit line', (select count(*) from public.audit_log where action like 'review.%') = v_audit + 1);
  perform public.review_decide(it2, 'dismiss', null, 'מישהו אחר החליט');
  perform pg_temp.ok('a decision made without network does not overwrite what someone decided meanwhile',
    pg_temp.once(v_fin, id8, 'review_decide', jsonb_build_object('p_id', it2, 'p_action', 'done', 'p_expect_status', 'open')) = 'ERROR err.review_already_decided'
    and (select status from public.review_items where id = it2) = 'dismissed' and not exists (select 1 from public.client_mutations where id = id8));
  v := pg_temp.once(v_owner, id9, 'review_decide_many', jsonb_build_object('p_ids', jsonb_build_array(it3, it2), 'p_action', 'done', 'p_expect_status', 'open'));
  perform pg_temp.ok('many at once: refused whole when one was decided meanwhile', v = 'ERROR err.review_already_decided'
    and (select status from public.review_items where id = it3) = 'open');
  v := pg_temp.once(v_owner, id9, 'review_decide_many', jsonb_build_object('p_ids', jsonb_build_array(it3), 'p_action', 'done', 'p_expect_status', 'open'));
  perform pg_temp.ok('many at once: applied, with how many were decided', (v::jsonb)->>'status' = 'applied' and (v::jsonb)->>'result' = '1' and (select status from public.review_items where id = it3) = 'done');

  -- ───────── notifications and a clause ─────────
  insert into public.notifications (project_id, user_id, type, route) values (v_proj, v_owner, 'review.daily', '/review'), (v_proj, v_owner, 'review.daily', '/review'), (v_proj, v_owner, 'review.daily', '/review') ;
  select id into n1 from public.notifications where user_id = v_owner and read_at is null limit 1;
  v := pg_temp.once(v_owner, id10, 'notification_read', jsonb_build_object('p_id', n1));
  perform pg_temp.ok('marking one notification read', (v::jsonb)->>'status' = 'applied' and (select read_at is not null from public.notifications where id = n1));
  v := pg_temp.once(v_owner, id11, 'notifications_read_all', '{}');
  v2 := pg_temp.once(v_owner, id11, 'notifications_read_all', '{}');
  perform pg_temp.ok('all read: the repeat returns the first count, not zero', (v::jsonb)->>'result' = (v2::jsonb)->>'result' and ((v::jsonb)->>'result')::int >= 2
    and not exists (select 1 from public.notifications where user_id = v_owner and read_at is null));
  insert into public.contract_clauses (project_id, contract_id, player_id, kind, deadline, "by", source, status) values (v_proj, v_c, a, 'option', current_date + 10, 'club', 'manual', 'open') returning id into v_cl;
  v := pg_temp.once(v_owner, id12, 'clause_set_status', jsonb_build_object('p_id', v_cl, 'p_status', 'used', 'p_note', 'מומש'));
  perform pg_temp.ok('the status of a clause', (v::jsonb)->'result'->>'status' = 'used' and (select status from public.contract_clauses where id = v_cl) = 'used');

  -- ───────── cleaning ─────────
  update public.client_mutations set applied_at = now() - interval '31 days' where id = id1;
  select public.client_mutations_clean() into v_n;
  perform pg_temp.ok('ids older than 30 days are cleaned, newer ones stay', v_n = 1 and not exists (select 1 from public.client_mutations where id = id1) and exists (select 1 from public.client_mutations where id = id2));
  perform pg_temp.ok('the cleaning runs every day by itself', exists (select 1 from cron.job where jobname = 'client_mutations_clean' and command like '%client_mutations_clean()%' and schedule ~ '^\d+ \d+ \* \* \*$'));
  perform pg_temp.ok('the cleaning and the list are closed to signed-in users', not has_function_privilege('authenticated', 'public.client_mutations_clean()', 'execute')
    and not has_function_privilege('authenticated', 'public.apply_once_allowed()', 'execute') and has_function_privilege('authenticated', 'public.apply_once(uuid,text,jsonb)', 'execute'));
  perform pg_temp.ok('row level security is on', (select relrowsecurity from pg_class where oid = 'public.client_mutations'::regclass));
end $$;
rollback;
