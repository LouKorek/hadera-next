-- Hadera Next · a date typed into a workbook the way the workbook shows it
--
-- Found on the first real edit in Excel Online (14.12.2026): the club's Excel is set to a region that puts the month
-- first, so "31.05.2027" typed into a date cell is text to it, and the cell's own rule ("a date between ...") refused
-- it. The person was told "not a valid date" for the very form the cell shows and its hint asks for.
--   - The writer (xlsx_write.ts, same commit) now gives a date cell a rule that takes a real date in the range or the
--     date typed as text with dots, slashes or dashes; the reader always read both, and the database refuses an
--     impossible date as before (it comes to the review list as "invalid" and the cell is written again).
--   - The hint of a date cell and the explanations sheet say how to type a date, and why not with slashes.
--   - Every workbook is written again at the next run, so the files in SharePoint get the new rule.
-- Safe to run twice. Nothing is removed.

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
      (13, 'starts_on', 'תחילת חוזה', 'date', true, 13, 'כותבים עם נקודות, יום.חודש.שנה: 31.05.2027.'),
      (14, 'ends_on', 'סיום חוזה', 'date', true, 13, 'כותבים עם נקודות, יום.חודש.שנה: 31.05.2027.'),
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

create or replace function public.workbook_explain(p_kind text, p_mode text) returns jsonb language sql immutable set search_path = public, extensions as $$
  select jsonb_build_array(
    'החוברת הזאת נוצרת ומתעדכנת על ידי מערכת Hadera Next, בתיקייה "' || public.workbook_folder_name() || '". כשמשהו משתנה במערכת, היא נכתבת מחדש.',
    'מותר לשנות רק את התאים הצהובים: ' || case when p_kind = 'contracts' then 'חוזה חתום, תחילת חוזה, סיום חוזה, שכר חודשי, חודשי תשלום וסה"כ לעונה (רק בשורה של שחקן שיש לו חוזה).'
                                              else 'הסכום ששולם בכל חודש.' end,
    case when p_mode = 'apply' then 'שינוי בתא צהוב נקרא למערכת בסנכרון הבא ונכנס כהחלטה של אדם. אם גם במערכת הערך השתנה, או שחוזה חתום קובע אותו, הוא מגיע קודם לרשימה "לבדיקה".'
         else 'שינוי בתא צהוב נקרא למערכת בסנכרון הבא ומגיע לרשימה "לבדיקה". הוא נכנס רק אחרי שאדם במערכת מאשר אותו.' end,
    'אסור למחוק או להוסיף שורות, לשנות את העמודה הנסתרת "מזהה – לא לשנות", או לשנות תאים אחרים. חוברת ששונתה כך לא נקראת, שום ערך לא נלקח ממנה, והמערכת כותבת אותה מחדש.',
    'סכומים בשקלים. תאריך כותבים עם נקודות, יום.חודש.שנה: 31.05.2027. עם לוכסנים, Excel שמוגדר לאזור אחר עלול להחליף בין היום לחודש.',
    'גיליונות ה‑Excel המקוריים של המועדון וקבצי החוזים בתיקייה לא משתנים לעולם.',
    'כל מי שהתיקייה משותפת איתו ב‑SharePoint רואה את כל מה שכתוב כאן, כולל שכר ותשלומים. אין כאן מספרי זהות, שמות הורים, כתובות או טלפונים.')
$$;

-- the files in SharePoint carry the old rule until they are written again
update public.workbooks set force_write = true, updated_at = now() where not force_write;

select public.lock_api();
