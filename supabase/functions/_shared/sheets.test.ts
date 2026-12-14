// Run: node supabase/functions/_shared/sheets.test.ts   (invented names and numbers)
import { parseWorkbook, nameKey, isoDate } from './sheets.ts'
let fails = 0
const ok = (name: string, cond: boolean) => { console.log(cond ? 'PASS' : 'FAIL', name); if (!cond) fails++ }
const teams = ['נוער', 'נערים א על', 'נערים א מערב']
const p = parseWorkbook({
  'נוער': [
    ['שם מלא', 'תעודת זהות', 'תאריך לידה', 'מספר שחקן בהתאחדות', 'קבוצה', 'מספר קבוצה', 'דקות משחק', 'עלות שכר חודשי (₪)', 'שנה במועדון (סגל 2026/27)', 'סיום חוזה'],
    ['דוגמה ראשון', 12345678, 39875, 900001, 'נוער', 2429, 0.55, 1500, 3, '6/2028'],
    ['דוגמה שני', '', '01/03/2009', '', "נערים א' על", '', '40%', '', 'שנה ראשונה', 46568],
    ['סה"כ', '', '', '', '', '', '', 3000],
  ],
  'שחקנים ': [[], ['כותרת'], [], [],
    ['בנק', 'סניף', 'חשבון', 'שם בעל החשבון', 'קבוצה', 'שם פרטי', 'שם משפחה', 'תז', 'סה"כ עלות לעונה', 'עלות שכר חודשי', 'אוגוסט', 'ספטמבר'],
    ['', '', '', '', 'נוער', 'ראשון', 'דוגמה', '012345678', 15000, 1500, 1500, 1500],
    ['10', '123', '456789', 'הורה דוגמה', 'נוער', 'שלישי', 'דוגמה', '000000018', 9000, 900, 900, '']],
  'משכורות': [['קבוצה', 'שם פרטי', 'שם משפחה', 'תפקיד', 'עלות שכר לחודש', 'יולי 2026-27', 'ינואר 2026-27', 'הערות ספטמבר'], ['נוער', 'מאמן', 'לדוגמה', 'מאמן', 4000, 4000, 4000, 'חצי חודש']],
  'סיכום': [['קבוצה', 'מספר כרטיסי שחקן', 'התאמות לשכר'], ['נוער', 30, 12]],
}, teams, 2026)
const r = p.rows
ok('three kinds of sheets are read, the summary is skipped', r.length === 5 && p.skipped.length === 1 && p.skipped[0].sheet === 'סיכום')
ok('the total line is not a player', !r.some(x => /סה/.test(String(x.data.full_name))))
ok('identity number is padded to nine digits and is the row key', r[0].key === '012345678' && r[0].roster?.id_number === '012345678')
ok('an Excel date number becomes a date', r[0].roster?.birth_date === '2009-03-03')
ok('a written date becomes a date', r[1].roster?.birth_date === '2009-03-01' && isoDate('1.3.09') === '2009-03-01')
ok('the team is found despite the apostrophe', r[1].roster?.team === 'נערים א על')
ok('minutes: 0.55 and 40% are both shares', r[0].roster?.minutes_target === 0.55 && r[1].roster?.minutes_target === 0.4)
ok('years at club only when a whole number; the text stays in the row', r[0].roster?.years_at_club === 3 && r[1].roster?.years_at_club === null && r[1].data.years_at_club === 'שנה ראשונה')
ok('a loose contract date is kept as written, a date number is read', r[0].data.end === '6/2028' && r[1].data.end === '2027-06-30')
ok('pay sheet: first and last name joined, months dated by the season', r[2].kind === 'player_pay' && r[2].data.full_name === 'ראשון דוגמה' && JSON.stringify(r[2].data.paid) === '{"2026-08":1500,"2026-09":1500}')
ok('pay sheet matches the squad sheet by identity number', r[2].key === r[0].key)
ok('staff: no player is made; January belongs to the next year; a month note is kept', r[4].kind === 'staff_pay' && r[4].roster === null && JSON.stringify(r[4].data.paid) === '{"2026-07":4000,"2027-01":4000}' && (r[4].data.month_notes as Record<string, string>)['2026-09'] === 'חצי חודש')
ok('private details never leave the parser in a row\'s data: no identity number, no bank details, no unmapped column (audit B6)',
  r.every(x => !['id_number', 'bank', 'branch', 'account', 'account_holder', 'other'].some(k => k in x.data)) && !JSON.stringify(r.map(x => x.data)).includes('456789')
  && !JSON.stringify(r.map(x => x.data)).includes('הורה דוגמה') && r[3].roster?.id_number === '000000018')
ok('name key ignores word order', nameKey('דוגמה ראשון') === nameKey('ראשון דוגמה'))
if (fails) process.exit(1)
