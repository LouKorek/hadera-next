-- Hadera Next: nobody who is not signed in can reach the database.
-- Until now this rested on row level security alone: Supabase gives the signed-out role ("anon") the right to call
-- every new function and to address every new table, and the rules inside each function and each policy turned it
-- away. This migration takes the right itself away, so a forgotten check in one place is no longer enough to leak.
-- The invitation screen is the one thing a signed-out person uses: invite_info and accept_invite stay open to it.
-- Safe to run again. Changes no data.

-- One place that puts the whole API in order. Every later migration ends with: select public.lock_api();
create or replace function public.lock_api() returns void language plpgsql set search_path = public, extensions as $$
declare f record;
begin
  for f in
    select p.oid::regprocedure::text as sig, p.proname,
           p.prorettype = 'trigger'::regtype as is_trigger,
           has_function_privilege('authenticated', p.oid, 'execute') as signed_in,
           has_function_privilege('service_role', p.oid, 'execute') as service,
           not exists (select 1 from unnest(coalesce(p.proconfig, '{}')) c where c like 'search_path=%') as loose_path
      from pg_proc p
     where p.pronamespace = 'public'::regnamespace and p.prokind = 'f'
       and not exists (select 1 from pg_depend d where d.objid = p.oid and d.deptype = 'e')   -- not part of an extension
  loop
    if f.is_trigger then
      -- a trigger function is fired by its trigger; nobody calls it
      execute format('revoke execute on function %s from public, anon, authenticated', f.sig);
    else
      -- what a signed-in user or the service could call before, they can call after; the rest of the world cannot
      execute format('revoke execute on function %s from public, anon', f.sig);
      if f.signed_in then execute format('grant execute on function %s to authenticated', f.sig); end if;
      if f.service then execute format('grant execute on function %s to service_role', f.sig); end if;
      if f.proname in ('invite_info', 'accept_invite') then execute format('grant execute on function %s to anon', f.sig); end if;
    end if;
    -- a function always looks names up in the same schemas, whoever calls it
    if f.loose_path then execute format('alter function %s set search_path = public, extensions', f.sig); end if;
  end loop;
  -- tables and counters: a signed-out caller has no business with any of them
  revoke all on all tables in schema public from anon;
  revoke all on all sequences in schema public from anon;
end $$;
revoke execute on function public.lock_api() from public, anon, authenticated;

-- what is created from now on starts closed to signed-out callers as well
alter default privileges in schema public revoke all on tables from anon;
alter default privileges in schema public revoke all on sequences from anon;
alter default privileges in schema public revoke execute on functions from anon;

select public.lock_api();
