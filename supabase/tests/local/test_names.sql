-- Names: one way to write a player's name (0005). Prints PASS/FAIL notices.
do $$
declare f text[] := public.first_name_words(null); a text; b text; s boolean; n int := 0; bad int := 0;
  procedure_dummy int;
begin
  -- folder → name
  if public.person_from_folder('גולן עידן הסכם + נספח') = 'גולן עידן' then n := n + 1; raise notice 'PASS folder: words about the document are dropped'; else bad := bad + 1; raise notice 'FAIL folder 1: %', public.person_from_folder('גולן עידן הסכם + נספח'); end if;
  if public.person_from_folder('גנות ברק נגרע מהמערכת') = 'גנות ברק' then n := n + 1; raise notice 'PASS folder: "נגרע" and after is dropped'; else bad := bad + 1; raise notice 'FAIL folder 2'; end if;
  if public.person_from_folder('גדליה אוריה +הסכם העברה') = 'גדליה אוריה' then n := n + 1; raise notice 'PASS folder: a plus sign ends the name'; else bad := bad + 1; raise notice 'FAIL folder 3'; end if;
  if public.person_from_folder('חג''אזי איברהים') = 'חג''אזי איברהים' then n := n + 1; raise notice 'PASS folder: a plain name is kept whole'; else bad := bad + 1; raise notice 'FAIL folder 4'; end if;
  -- family first → parts
  select first_name, last_name, sure into a, b, s from public.split_family_first('לוי גל', f);
  if a = 'גל' and b = 'לוי' and s then n := n + 1; raise notice 'PASS split: two words'; else bad := bad + 1; raise notice 'FAIL split 2w: % / % / %', a, b, s; end if;
  select first_name, last_name, sure into a, b, s from public.split_family_first('בן זאב אורי', f);
  if a = 'אורי' and b = 'בן זאב' and s then n := n + 1; raise notice 'PASS split: family that opens with a particle'; else bad := bad + 1; raise notice 'FAIL split particle: % / % / %', a, b, s; end if;
  select first_name, last_name, sure into a, b, s from public.split_family_first('קרן עמית אריה', f);
  if a = 'עמית אריה' and b = 'קרן' and s then n := n + 1; raise notice 'PASS split: two first names'; else bad := bad + 1; raise notice 'FAIL split 2 firsts: % / % / %', a, b, s; end if;
  select first_name, last_name, sure into a, b, s from public.split_family_first('עבד אל נור ג''מאל', f);
  if b = 'עבד אל נור' and a = 'ג''מאל' then n := n + 1; raise notice 'PASS split: three-word family'; else bad := bad + 1; raise notice 'FAIL split 3w family: % / %', a, b; end if;
  select first_name, last_name, sure into a, b, s from public.split_family_first('אלקיים וייס יונתן', f);
  if b = 'אלקיים וייס' and a = 'יונתן' and not s then n := n + 1; raise notice 'PASS split: double family is split and marked for a look'; else bad := bad + 1; raise notice 'FAIL split double: % / % / %', a, b, s; end if;
  select first_name, last_name, sure into a, b, s from public.split_family_first('יובל כלשהו', f);
  if not s then n := n + 1; raise notice 'PASS split: a first name in front is marked for a look'; else bad := bad + 1; raise notice 'FAIL split reversed'; end if;
  raise notice 'names: % passed, % failed', n, bad;
end $$;
