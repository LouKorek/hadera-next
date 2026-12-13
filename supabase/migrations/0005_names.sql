-- Hadera Next · 0005 · one way to write a player's name
-- The club writes names three ways: "family first" in the squad lists and on the contract folders (where the folder also
-- carries words about the document), and in separate first-name / family-name columns in the pay sheets. From here on a
-- player has a first name and a family name, and is shown everywhere as "first family". The decision comes from the best
-- source there is: a person's correction > separate columns > the club's "family first" habit. A name the rules cannot
-- be sure of is marked for a person to look at; nothing is ever shown that is not part of the name.
-- Safe to run again.

alter table public.players add column if not exists first_name text;
alter table public.players add column if not exists last_name text;
alter table public.players add column if not exists name_source text not null default 'guess';
alter table public.players add column if not exists name_check boolean not null default false;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'players_name_source_ok') then
    alter table public.players add constraint players_name_source_ok check (name_source in ('manual', 'columns', 'rule', 'guess'));
  end if;
end $$;

-- the shown name follows the two parts whenever both are known
create or replace function public.players_key() returns trigger language plpgsql set search_path = public as $$
begin
  if coalesce(new.first_name, '') <> '' and coalesce(new.last_name, '') <> '' then
    new.full_name := trim(new.first_name) || ' ' || trim(new.last_name);
  end if;
  new.name_key := public.name_key(new.full_name); new.updated_at := now(); return new;
end $$;

-- A contract folder is "family first-name" with, sometimes, words about what is inside before or after it. The name is
-- the first run of words that are not such words.
create or replace function public.person_from_folder(p text) returns text language sql immutable set search_path = public as $$
  select trim(coalesce((
    select string_agg(z.w, ' ' order by z.i) from (
      select y.w, y.i, y.d, bool_or(y.d and y.seen > 0) over (order by y.i) as cut from (
        select x.w, x.i, x.d, coalesce(sum((not x.d)::int) over (order by x.i rows between unbounded preceding and 1 preceding), 0) as seen from (
          select t.w, t.i,
                 (t.w = any (array['נספח','הסכם','הסכמי','שחקן','מכתב','נגרע','חוזה','חוזי','טופס','ללא','קטין','השאלה','העברה','התחייבות',
                                   'הבנות','וגמר','גמר','להתקשרות','התקשרות','מהמערכת','מהקבוצה','תמורה','חתום','סרוק','עותק'])
                  or t.w ~ '^[+0-9]') as d
            from unnest(string_to_array(regexp_replace(regexp_replace(coalesce(p, ''), '\+', ' + ', 'g'), '[-–()_.,/]+', ' ', 'g'), ' ')) with ordinality t(w, i)
           where t.w <> '') x) y) z
     where not z.d and not z.cut), ''))
$$;

-- First names the system knows: a fixed list of names that are hardly ever family names, and every first name that came
-- from separate columns or from a person. Compared after name_key, so spelling marks do not matter.
create or replace function public.first_name_words(p_project uuid) returns text[] language sql stable security definer set search_path = public as $$
  select coalesce(array_agg(distinct k), '{}') from (
    select public.name_key(x) k from unnest(array[
      'אורי','עידו','נועם','יובל','איתי','איתן','איתמר','יונתן','יהונתן','דניאל','עמית','רועי','רוי','רואי','גיא','ניר','ליאם','עילאי','עילי','אילי','איליי',
      'אריאל','אוריין','אוראל','אופק','אלון','אביב','אביאל','אביאם','אביתר','אביעד','אליאב','אלעד','אסף','אדם','אדר','אגם','אושר','אושרי','אוהד','ברק',
      'בנימין','גל','גילי','דור','הראל','זוהר','יהלי','יהב','יואב','יותם','ינאי','ירין','ירדן','יצחק','יוחאי','לביא','ליאב','ליאל','ליאור','לירן','ליעד',
      'מאור','מתן','מיכאל','מעין','נהוראי','נבו','נווה','נדב','ניב','נתנאל','עידן','עמרי','עומרי','עומר','עופר','רון','רום','רז','רן','רעי','רותם','רפאל',
      'שגיא','שקד','שילה','שון','שליו','תמיר','תומר','טל','יאיר','נמרוד','ניסים','אופיר','שמעון','יהודה','מרדכי','אלמוג','כארם','מוחמד','אחמד','אמיר',
      'חסן','סולימאן','איברהים','אבראהים','פארס','האדי','אניס','מואמן','אלכסנדר','דמיטרי','ארתור','הנרי','מישל','אוריה','אמיתי','נעם','עמרם','שלמה',
      'אליה','נאור','איהם','סמואל','צח','קורן','סול','בשן','אייל','אייזי','אריה','תאופיק','ניקאס','בינאום','אילאי','עוז','דין','בר','שי','חי']) x
    union all
    select public.name_key(w) from public.players p, unnest(string_to_array(p.first_name, ' ')) w
     where p.project_id = p_project and p.name_source in ('manual', 'columns') and coalesce(p.first_name, '') <> '') s
   where k <> ''
$$;
revoke execute on function public.first_name_words(uuid) from public, anon, authenticated;

-- Splits a name written "family first". sure = the rules leave no real doubt.
create or replace function public.split_family_first(p_name text, p_firsts text[])
returns table (first_name text, last_name text, sure boolean) language plpgsql stable set search_path = public as $$
declare w text[] := array(select x from unnest(string_to_array(trim(regexp_replace(coalesce(p_name, ''), '\s+', ' ', 'g')), ' ')) x where x <> '');
        n int := coalesce(array_length(w, 1), 0); k int := 1; i int; hit int;
begin
  if n = 0 then return query select null::text, null::text, false; return; end if;
  if n = 1 then return query select null::text, w[1], false; return; end if;
  if n = 2 then
    -- a known first name in front of a word that is not one: this row was probably written the other way round
    return query select w[2], w[1], not (public.name_key(w[1]) = any (p_firsts) and not public.name_key(w[2]) = any (p_firsts));
    return;
  end if;
  -- a family name that opens with a particle takes the next word with it (בן זאב, אבו רוקן, עבד אל נור, נסר אלדין)
  if w[1] = any (array['בן','אבו','אבן','דה','דל','די','ון','אל','עבד','סימן','בת']) then
    k := 2;
    if w[2] in ('אל', 'א') and n >= 4 then k := 3; end if;
  elsif w[2] in ('אלדין', 'אל-דין', 'אלדן') then k := 2;
  end if;
  if k >= n then k := n - 1; end if;
  for i in k + 1 .. n loop
    if public.name_key(w[i]) = any (p_firsts) then hit := i; exit; end if;
  end loop;
  if hit is null then
    return query select array_to_string(w[k + 1:n], ' '), array_to_string(w[1:k], ' '), false;
  else
    return query select array_to_string(w[hit:n], ' '), array_to_string(w[1:hit - 1], ' '), hit = k + 1;
  end if;
end $$;

-- Decides the name of every player of the project from the best source, and says how many it touched.
create or replace function public.players_fix_names_inner(p_project uuid) returns jsonb
language plpgsql security definer set search_path = public as $$
declare r record; v_firsts text[]; v_first text; v_last text; v_sure boolean; v_raw text; v_folder text; v_src text;
        v_cols int := 0; v_rule int := 0; v_check int := 0; v_pass int;
begin
  -- 1. separate first-name / family-name columns are the club's own split
  for r in select p.id, s.fn, s.ln from public.players p
            join lateral (select trim(sr.data->>'first_name') fn, trim(sr.data->>'last_name') ln from public.sheet_rows sr
                           where sr.player_id = p.id and coalesce(trim(sr.data->>'first_name'), '') <> '' and coalesce(trim(sr.data->>'last_name'), '') <> ''
                           order by sr.read_at desc limit 1) s on true
           where p.project_id = p_project and p.name_source <> 'manual' loop
    update public.players set first_name = r.fn, last_name = r.ln, name_source = 'columns', name_check = false
     where id = r.id and (first_name, last_name, name_source) is distinct from (r.fn, r.ln, 'columns');
    v_cols := v_cols + 1;
  end loop;
  -- 2. everyone else: the "family first" writing of the squad lists, else of the contract folder, else what there is.
  --    Two passes, so that names learned in the first help the second.
  for v_pass in 1 .. 2 loop
    v_firsts := public.first_name_words(p_project);
    for r in select p.id, p.full_name, p.first_name, p.last_name, p.name_source from public.players p
              where p.project_id = p_project and p.name_source in ('rule', 'guess') loop
      select trim(sr.data->>'full_name') into v_raw from public.sheet_rows sr
       where sr.player_id = r.id and coalesce(trim(sr.data->>'first_name'), '') = '' and coalesce(trim(sr.data->>'full_name'), '') <> ''
       order by sr.read_at desc limit 1;
      select public.person_from_folder(f.player_folder) into v_folder from public.files f
       where f.player_id = r.id and f.player_folder is not null and f.removed_at is null order by f.path limit 1;
      v_raw := coalesce(nullif(v_raw, ''), nullif(v_folder, ''));
      if v_raw is null then
        -- no source left: clean the name itself, and if it was already split keep the order it has
        if r.last_name is not null then continue; end if;
        v_raw := public.person_from_folder(r.full_name);
      end if;
      select s.first_name, s.last_name, s.sure into v_first, v_last, v_sure from public.split_family_first(v_raw, v_firsts) s;
      if v_last is null then continue; end if;
      -- the folder is a second witness of the order: if it opens with another word, a person should look
      if v_sure and coalesce(v_folder, '') <> '' and split_part(v_folder, ' ', 1) <> split_part(v_last, ' ', 1)
         and public.name_key(v_folder) = public.name_key(v_raw) then v_sure := false; end if;
      v_src := case when v_sure then 'rule' else 'guess' end;
      update public.players set first_name = v_first, last_name = v_last, name_source = v_src, name_check = not v_sure,
             full_name = case when v_first is null then v_last else full_name end
       where id = r.id and (first_name, last_name, name_source, name_check) is distinct from (v_first, v_last, v_src, not v_sure);
    end loop;
  end loop;
  select count(*) filter (where name_source = 'rule'), count(*) filter (where name_check) into v_rule, v_check from public.players where project_id = p_project;
  return jsonb_build_object('columns', v_cols, 'rule', v_rule, 'check', v_check);
end $$;
revoke execute on function public.players_fix_names_inner(uuid) from public, anon, authenticated;

create or replace function public.players_fix_names() returns jsonb language plpgsql security definer set search_path = public as $$
begin
  if not public.is_admin() then raise exception 'err.admin_only'; end if;
  return public.players_fix_names_inner(public.my_project());
end $$;
grant execute on function public.players_fix_names() to authenticated;

-- A person's correction: stays for good, and the earlier writing is kept as another name of the player.
create or replace function public.player_set_name(p_player uuid, p_first text, p_last text) returns void
language plpgsql security definer set search_path = public as $$
declare v_old text; v_first text := trim(regexp_replace(coalesce(p_first, ''), '\s+', ' ', 'g')); v_last text := trim(regexp_replace(coalesce(p_last, ''), '\s+', ' ', 'g'));
begin
  if not public.is_admin() then raise exception 'err.admin_only'; end if;
  if v_first = '' or v_last = '' then raise exception 'err.name_required'; end if;
  select full_name into v_old from public.players where id = p_player and project_id = public.my_project();
  if v_old is null then raise exception 'err.not_found'; end if;
  update public.players set first_name = v_first, last_name = v_last, name_source = 'manual', name_check = false where id = p_player;
  if public.name_key(v_old) <> public.name_key(v_first || ' ' || v_last) then
    insert into public.player_aliases (player_id, alias, name_key) values (p_player, v_old, public.name_key(v_old)) on conflict do nothing;
  end if;
end $$;
grant execute on function public.player_set_name(uuid, text, text) to authenticated;

-- The squad list: family name decides the order, and the list says which names wait for a look.
drop function if exists public.squad_list(uuid, uuid);
create function public.squad_list(p_season uuid, p_team uuid default null)
returns table (player_id uuid, full_name text, birth_date date, team_id uuid, team_name text, status public.squad_status,
               years_at_club int, minutes_target numeric, loan_club text, ifa_player_no text, last_name text, name_check boolean)
language sql stable security definer set search_path = public as $$
  select p.id, p.full_name, p.birth_date, t.id, t.name, tp.status, tp.years_at_club, tp.minutes_target, tp.loan_club, r.ifa_player_no,
         p.last_name, p.name_check
    from public.team_players tp
    join public.players p on p.id = tp.player_id
    join public.teams t on t.id = tp.team_id
    left join public.player_registrations r on r.player_id = p.id and r.season_id = tp.season_id
   where tp.season_id = p_season and t.project_id = public.my_project() and public.can('players')
     and (p_team is null or tp.team_id = p_team)
     and (public.all_teams_mine() or tp.team_id = any (public.my_team_ids()))
   order by t.sort, coalesce(p.last_name, p.full_name), p.first_name
$$;
grant execute on function public.squad_list(uuid, uuid) to authenticated;

-- Folders → players, now reading only the name out of the folder, and settling the names at the end.
create or replace function public.files_link_players() returns jsonb
language plpgsql security definer set search_path = public as $$
declare v_proj uuid := public.my_project(); v_season uuid; v_seniors uuid; r record; v_name text; v_player uuid; v_left boolean; v_words text[]; v_n int; v_c uuid;
  v_linked int := 0; v_made int := 0; v_unknown int := 0;
begin
  if not public.is_admin() then raise exception 'err.admin_only'; end if;
  select id into v_season from public.seasons where project_id = v_proj and is_current;
  select t.id into v_seniors from public.teams t join public.departments d on d.id = t.department_id where t.project_id = v_proj and d.code = 'seniors' order by t.sort limit 1;
  for r in select distinct folder, player_folder from public.files
            where project_id = v_proj and kind = 'contract' and player_id is null and removed_at is null and player_folder is not null loop
    v_left := r.player_folder like '%נגרע%';
    v_name := public.person_from_folder(r.player_folder);
    if public.name_key(v_name) = '' then continue; end if;
    v_player := public.match_player(v_proj, v_name);
    if v_player is null then
      v_words := string_to_array(public.name_key(v_name), ' ');
      select count(distinct x.id), min(x.id::text)::uuid into v_n, v_c from (
        select p.id, p.name_key k from public.players p where p.project_id = v_proj
        union all select a.player_id, a.name_key from public.player_aliases a join public.players p on p.id = a.player_id where p.project_id = v_proj) x
       where array_length(v_words, 1) >= 2 and array_length(string_to_array(x.k, ' '), 1) >= 2
         and (string_to_array(x.k, ' ') <@ v_words or v_words <@ string_to_array(x.k, ' '));
      if v_n = 1 then
        v_player := v_c;
        insert into public.player_aliases (player_id, alias, name_key) values (v_player, v_name, public.name_key(v_name)) on conflict do nothing;
      end if;
    end if;
    if v_player is null and r.folder like '%בוגרים%' and v_seniors is not null then
      insert into public.players (project_id, full_name) values (v_proj, v_name) returning id into v_player;
      insert into public.team_players (team_id, season_id, player_id, status, source)
      values (v_seniors, v_season, v_player, case when v_left then 'released' else 'active' end::public.squad_status, 'document') on conflict do nothing;
      v_made := v_made + 1;
    end if;
    if v_player is null then
      insert into public.unmatched_names (project_id, source, name, name_key, candidates)
      values (v_proj, r.folder, r.player_folder, public.name_key(v_name), coalesce(array(
        select p.id from public.players p where p.project_id = v_proj
           and (select count(*) from unnest(v_words) w where w = any (string_to_array(p.name_key, ' '))) >= 2 limit 5), '{}'))
      on conflict do nothing;
      v_unknown := v_unknown + 1;
    else
      update public.files set player_id = v_player where project_id = v_proj and kind = 'contract' and folder is not distinct from r.folder and player_folder = r.player_folder;
      delete from public.unmatched_names where project_id = v_proj and source = r.folder and name = r.player_folder;
      v_linked := v_linked + 1;
    end if;
  end loop;
  perform public.players_fix_names_inner(v_proj);
  return jsonb_build_object('linked', v_linked, 'made', v_made, 'unknown', v_unknown);
end $$;
