-- Contract drafts (0006). Prints PASS/FAIL notices.
begin;
create or replace function pg_temp.ok(p text, c boolean) returns void language plpgsql as $$ begin raise notice '% %', case when c then 'PASS' else 'FAIL' end, p; end $$;
create or replace function pg_temp.as_user(p uuid) returns void language plpgsql as $$
begin perform set_config('request.jwt.claim.sub', coalesce(p::text, ''), true); end $$;
do $$
declare v_owner uuid; v_coach uuid; v_fin uuid; v_p uuid; r jsonb; r2 jsonb; v_err text;
begin
  perform public.setup_owner('owner1', 'Owner One');
  select id into v_owner from public.profiles where username = 'owner1';
  perform pg_temp.as_user(v_owner);
  v_coach := (public.admin_create_user('coach1', 'Coach One', 'coach', null, (select array_agg(id) from public.departments))->>'id')::uuid;
  insert into public.players (project_id, full_name) values (public.my_project(), 'דוגמה ראשון') returning id into v_p;
  r := public.contract_draft_save(null, 'youth-minor', v_p, null, 'הפועל חדרה - הסכם: שחקן / דוגמה?  2026-27', '{"team":"נוער"}');
  perform pg_temp.ok('a draft is saved and numbered 1', (r->>'seq')::int = 1);
  perform pg_temp.ok('the file name loses what Windows forbids', r->>'title' = 'הפועל חדרה - הסכם שחקן דוגמה 2026-27');
  r2 := public.contract_draft_save(null, 'loan', null, null, 'שני', '{}');
  perform pg_temp.ok('the next one is numbered 2', (r2->>'seq')::int = 2);
  r2 := public.contract_draft_save((r->>'id')::uuid, 'youth-minor', v_p, null, 'שם חדש', '{"team":"נערים"}');
  perform pg_temp.ok('saving again keeps the number and changes the fields', (r2->>'seq')::int = 1 and (select data->>'team' from public.contract_drafts where id = (r->>'id')::uuid) = 'נערים');
  perform public.contract_draft_issue((r->>'id')::uuid);
  begin perform public.contract_draft_save((r->>'id')::uuid, 'youth-minor', v_p, null, 'x', '{}'); v_err := null; exception when others then v_err := sqlerrm; end;
  perform pg_temp.ok('an issued draft cannot be changed', v_err = 'err.draft_locked');
  begin perform public.contract_draft_delete((r->>'id')::uuid); v_err := null; exception when others then v_err := sqlerrm; end;
  perform pg_temp.ok('an issued draft cannot be deleted', v_err = 'err.draft_locked');
  begin perform public.contract_draft_save(null, 'made-up', null, null, 'x', '{}'); v_err := null; exception when others then v_err := sqlerrm; end;
  perform pg_temp.ok('an unknown kind is refused', v_err is not null);
  perform pg_temp.as_user(v_coach);
  begin perform public.contract_draft_save(null, 'loan', null, null, 'x', '{}'); v_err := null; exception when others then v_err := sqlerrm; end;
  perform pg_temp.ok('a coach cannot make a draft', v_err = 'err.not_allowed');
  perform pg_temp.ok('a coach may not see contracts, so the read rule hides drafts from him', not public.can('contracts'));
  perform pg_temp.as_user(v_owner);
  perform pg_temp.ok('the owner may, and both drafts are his project''s', public.can('contracts') and (select count(*) from public.contract_drafts where project_id = public.my_project()) = 2);
  perform pg_temp.ok('the table is closed by row level security with one read rule', (select relrowsecurity from pg_class where oid = 'public.contract_drafts'::regclass) and (select count(*) from pg_policies where tablename = 'contract_drafts') = 1);
end $$;
rollback;
