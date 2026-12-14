-- The season total of a contract when no source states it: monthly x months, marked as computed. Invented data. Rolls back.
begin;
create or replace function pg_temp.ok(p_name text, p_cond boolean) returns void language plpgsql as $$
begin raise notice '% %', case when coalesce(p_cond, false) then 'PASS' else 'FAIL' end, p_name; end $$;
do $$
declare v_proj uuid; v_season uuid; v_p uuid; v_c uuid; r public.contracts; v_logs int;
begin
  select id into v_proj from public.projects limit 1;
  select id into v_season from public.seasons where project_id = v_proj order by starts_on desc limit 1;
  insert into public.players (project_id, full_name) values (v_proj, 'בדיקת סך עונה') returning id into v_p;

  insert into public.contracts (project_id, player_id, season_id, monthly_agorot, pay_months) values (v_proj, v_p, v_season, 1620000, 8) returning id into v_c;
  select * into r from public.contracts where id = v_c;
  perform pg_temp.ok('insert with monthly and months and no total: total = monthly x months, marked computed', r.season_total_agorot = 12960000 and r.season_total_computed);

  update public.contracts set monthly_agorot = 1000000 where id = v_c;
  select * into r from public.contracts where id = v_c;
  perform pg_temp.ok('the monthly sum changes: a computed total follows it', r.season_total_agorot = 8000000 and r.season_total_computed);
  select count(*) into v_logs from public.change_log where contract_id = v_c and field = 'season_total_agorot';
  perform pg_temp.ok('the change log has the total''s change too (the fill runs before the log)', v_logs = 1);

  update public.contracts set pay_months = 9.5 where id = v_c;
  select * into r from public.contracts where id = v_c;
  perform pg_temp.ok('9.5 months: rounded to the agora', r.season_total_agorot = 9500000 and r.season_total_computed);

  update public.contracts set season_total_agorot = 9000000 where id = v_c;
  select * into r from public.contracts where id = v_c;
  perform pg_temp.ok('a stated total stands and is not marked computed', r.season_total_agorot = 9000000 and not r.season_total_computed);

  update public.contracts set monthly_agorot = 1100000 where id = v_c;
  select * into r from public.contracts where id = v_c;
  perform pg_temp.ok('a stated total does not follow the monthly sum', r.season_total_agorot = 9000000 and not r.season_total_computed);

  update public.contracts set season_total_agorot = 9000000, signed = true where id = v_c;
  select * into r from public.contracts where id = v_c;
  perform pg_temp.ok('writing the same stated total again changes nothing', r.season_total_agorot = 9000000 and not r.season_total_computed);

  update public.contracts set season_total_agorot = null where id = v_c;
  select * into r from public.contracts where id = v_c;
  perform pg_temp.ok('the stated total is taken away: computed again', r.season_total_agorot = 10450000 and r.season_total_computed);

  update public.contracts set pay_months = 0 where id = v_c;
  select * into r from public.contracts where id = v_c;
  perform pg_temp.ok('no months: no computed total', r.season_total_agorot is null and not r.season_total_computed);

  update public.contracts set pay_months = null, monthly_agorot = null, season_total_agorot = 500000 where id = v_c;
  select * into r from public.contracts where id = v_c;
  perform pg_temp.ok('a total with no monthly sum (a lump sum) stands', r.season_total_agorot = 500000 and not r.season_total_computed);

  update public.contracts set season_total_agorot = 500000, monthly_agorot = 100000, pay_months = 10 where id = v_c;
  select * into r from public.contracts where id = v_c;
  perform pg_temp.ok('a stated total that differs from monthly x months is kept as stated', r.season_total_agorot = 500000 and not r.season_total_computed);

  perform pg_temp.ok('no contract with a monthly sum and months is left without a total',
    not exists (select 1 from public.contracts where coalesce(monthly_agorot, 0) > 0 and coalesce(pay_months, 0) > 0 and season_total_agorot is null));
  perform pg_temp.ok('a computed total is always monthly x months',
    not exists (select 1 from public.contracts where season_total_computed and season_total_agorot is distinct from round(monthly_agorot * pay_months)::bigint));
end $$;
rollback;
