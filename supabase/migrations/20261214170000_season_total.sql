-- Hadera Next · a season total for every contract that has a monthly sum and a number of months
-- Found on 14.12.2026: the contracts screen summed 477,750 ₪ for the season and the payments screen 607,350 ₪. The
-- difference was one contract whose signed document states the monthly pay and the number of months but has no line
-- "total for the season", so its season total was empty while its payments were counted.
-- Rule: when no source and no person states the season total, it is the monthly sum times the months, and the contract
-- says so (season_total_computed). A stated total always wins and is never replaced; a computed total follows the
-- monthly sum and the months when they change, and goes when they go.
-- Safe to run again. Data: fills the empty totals that can be computed (an audit line with the count).

alter table public.contracts add column if not exists season_total_computed boolean not null default false;
comment on column public.contracts.season_total_computed is 'true: no source states the season total; it is monthly_agorot x pay_months, kept in step by contracts_total_fill';

create or replace function public.contracts_total_fill() returns trigger
language plpgsql set search_path = public, extensions as $$
declare v bigint := case when coalesce(new.monthly_agorot, 0) > 0 and coalesce(new.pay_months, 0) > 0
                         then round(new.monthly_agorot * new.pay_months)::bigint end;
begin
  if tg_op = 'UPDATE' and new.season_total_agorot is not null and new.season_total_agorot is distinct from old.season_total_agorot then
    -- a source or a person states the total: it stands as written
    new.season_total_computed := false;
  elsif new.season_total_agorot is null
        or (tg_op = 'UPDATE' and old.season_total_computed and new.season_total_agorot is not distinct from old.season_total_agorot) then
    -- nobody states it (or it was computed and nobody touched it): monthly x months, or nothing
    new.season_total_agorot := v;
    new.season_total_computed := v is not null;
  elsif tg_op = 'INSERT' then
    new.season_total_computed := false;
  end if;
  return new;
end $$;
revoke execute on function public.contracts_total_fill() from public, anon, authenticated;

-- before contracts_log (triggers of one kind fire in the order of their names), so the change log sees the total
drop trigger if exists contracts_a_total_fill on public.contracts;
create trigger contracts_a_total_fill before insert or update on public.contracts
  for each row execute function public.contracts_total_fill();

-- the contracts that are already there
do $$
declare v_n int; pr record;
begin
  perform set_config('app.change_source', 'document', true);
  for pr in select id from public.projects loop
    update public.contracts set season_total_agorot = null
     where project_id = pr.id and season_total_agorot is null and coalesce(monthly_agorot, 0) > 0 and coalesce(pay_months, 0) > 0;
    get diagnostics v_n = row_count;
    if v_n > 0 then
      insert into public.audit_log (project_id, actor, action, entity, detail)
      values (pr.id, null, 'contracts.total_computed', 'migration', jsonb_build_object('contracts', v_n));
    end if;
  end loop;
  perform set_config('app.change_source', '', true);
end $$;

select public.lock_api();
