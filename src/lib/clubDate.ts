// The club's calendar date. The database says "today" in the club's time zone (club_today()); the screens must too:
// an instant (a timestamptz such as "2026-12-13T23:30:00+00:00") is shown as the club's date of that instant (the 14th
// in Israel), never by cutting the string. A plain date ("2027-05-31") is a date and stays as it is.
export const CLUB_ZONE = 'Asia/Jerusalem'
const fmt = new Intl.DateTimeFormat('en-CA', { timeZone: CLUB_ZONE, year: 'numeric', month: '2-digit', day: '2-digit' })

/** yyyy-mm-dd of an instant in the club's time zone. */
export function clubIso(d: Date): string {
  const p = Object.fromEntries(fmt.formatToParts(d).map(x => [x.type, x.value]))
  return `${p.year}-${p.month}-${p.day}`
}
/** A value from the database as the club's yyyy-mm-dd: a plain date as it is, an instant converted; '' when unreadable. */
export function clubDate(iso: string | null | undefined): string {
  if (!iso) return ''
  if (/^\d{4}-\d{2}-\d{2}$/.test(iso)) return iso
  const d = new Date(iso)
  return Number.isNaN(d.getTime()) ? '' : clubIso(d)
}
/** Today, the club's date (the same as the database's club_today()). */
export const clubToday = (now: Date = new Date()): string => clubIso(now)
