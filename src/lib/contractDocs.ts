// The contract generator: the forms, the words that fill the agreements, and the finished document.
// Pure logic, no React. The agreements themselves are static files in /public/contracts.
import { supabase } from './supabase'
import { ageOf } from './players'
import { t, type Key } from '../i18n'

export type Kind = 'youth-minor' | 'youth-adult' | 'senior' | 'loan' | 'termination'
export const KINDS: { kind: Kind; label: Key; short: Key }[] = [
  { kind: 'youth-minor', label: 'cd.kind.youth-minor', short: 'cd.short.youth' },
  { kind: 'youth-adult', label: 'cd.kind.youth-adult', short: 'cd.short.youth' },
  { kind: 'senior', label: 'cd.kind.senior', short: 'cd.short.senior' },
  { kind: 'loan', label: 'cd.kind.loan', short: 'cd.short.loan' },
  { kind: 'termination', label: 'cd.kind.termination', short: 'cd.short.termination' },
]
export const isKind = (k: unknown): k is Kind => KINDS.some(x => x.kind === k)
export const kindLabel = (k: Kind) => t(KINDS.find(x => x.kind === k)!.label)
const isYouth = (k: Kind) => k === 'youth-minor' || k === 'youth-adult'

/** The club's fixed details, in one place. */
export const CLUB_DOC = {
  club_reg: '580464964', club_signers: 'אסי קוטין, מנכ״ל', sign_place: 'חדרה', version: '1.0',
  club_name: 'מועדון הכדורגל הפועל חדרה', club_addr: 'רחוב צה״ל 1, חדרה',
} as const

export type Row = Record<string, string>
export type Data = Record<string, string | boolean | Row[] | undefined>
export interface SeasonInfo { label: string; starts_on?: string | null; ends_on?: string | null }

// ── The form of each kind: groups of inputs that the editor draws generically ──────────────────────────────────
export type FieldType = 'text' | 'date' | 'money' | 'number' | 'long' | 'select' | 'toggle' | 'rows' | 'side'
export interface Col { k: string; label: Key; type: 'text' | 'money' | 'number'; placeholder?: Key }
export interface FieldDef {
  k: string; type: FieldType; label: Key; hint?: Key; required?: boolean; placeholder?: Key
  /** select: the choices; with `other` a free text may be written instead */
  options?: Key[]; other?: boolean
  /** rows: the columns of each row and the words of the add button */
  cols?: Col[]; add?: Key
  /** shown only while this yes/no field is on */
  when?: string
}
export interface GroupDef { title: Key; fields: FieldDef[] }

const f = (k: string, type: FieldType, label: Key, more: Partial<FieldDef> = {}): FieldDef => ({ k, type, label, ...more })
const PLAYER = (kind: Kind): GroupDef => ({ title: 'cd.g.player', fields: [
  f('player_name', 'text', 'cd.f.player_name', { required: true }), f('player_id', 'text', 'cd.f.player_id'), f('player_dob', 'date', 'cd.f.player_dob'),
  ...(kind === 'loan' ? [] : [f('player_addr', 'text', 'cd.f.player_addr'), f('player_phone', 'text', 'cd.f.player_phone'), f('player_email', 'text', 'cd.f.player_email')]),
] })
const GUARDIAN = (n: 1 | 2): GroupDef => ({ title: n === 1 ? 'cd.g.g1' : 'cd.g.g2', fields: [
  f(`g${n}_name`, 'text', 'cd.f.g_name'), f(`g${n}_id`, 'text', 'cd.f.g_id'), f(`g${n}_phone`, 'text', 'cd.f.g_phone'), f(`g${n}_addr`, 'text', 'cd.f.g_addr'),
] })
const OPTION: GroupDef = { title: 'cd.g.opt', fields: [
  f('opt_on', 'toggle', 'cd.f.opt_on'), f('opt_kind', 'select', 'cd.f.opt_kind', { options: ['cd.opt.club', 'cd.opt.mutual'], when: 'opt_on' }),
  f('opt_season', 'text', 'cd.f.opt_season', { when: 'opt_on' }), f('opt_until', 'date', 'cd.f.opt_until', { when: 'opt_on' }), f('opt_terms', 'long', 'cd.f.opt_terms', { when: 'opt_on' }),
] }
const SELL_ON = [f('so_on', 'toggle', 'cd.f.so_on'), f('so_pct', 'number', 'cd.f.so_pct', { when: 'so_on' }), f('so_cap', 'money', 'cd.f.so_cap', { when: 'so_on', hint: 'cd.h.so_cap' })]
const SIGN: GroupDef = { title: 'cd.g.sign', fields: [f('sign_date', 'date', 'cd.f.sign_date'), f('sign_place', 'text', 'cd.f.sign_place')] }
const PARTY = (side: 'lender' | 'borrower'): GroupDef => ({ title: side === 'lender' ? 'cd.g.lender' : 'cd.g.borrower', fields: [
  f(`${side}_name`, 'text', 'cd.f.party_name'), f(`${side}_reg`, 'text', 'cd.f.party_reg'), f(`${side}_addr`, 'text', 'cd.f.party_addr'), f(`${side}_signers`, 'text', 'cd.f.party_signers'),
] })

export function form(kind: Kind): GroupDef[] {
  if (isYouth(kind)) return [
    PLAYER(kind),
    ...(kind === 'youth-minor' ? [GUARDIAN(1), GUARDIAN(2)] : []),
    { title: 'cd.g.period', fields: [
      f('team', 'text', 'cd.f.team'), f('seasons', 'text', 'cd.f.seasons', { required: true, hint: 'cd.h.seasons' }),
      f('start', 'date', 'cd.f.start'), f('end', 'date', 'cd.f.end'), f('end_cap', 'date', 'cd.f.end_cap'),
      f('status', 'select', 'cd.f.status', { options: ['cd.status.free', 'cd.status.transfer'], other: true }),
    ] },
    { title: 'cd.g.pay', fields: [f('pay_rows', 'rows', 'cd.f.pay_rows', { required: true, add: 'cd.add.season', cols: [
      { k: 'season', label: 'cd.c.season', type: 'text' }, { k: 'amount', label: 'cd.c.monthly', type: 'money' },
      { k: 'months', label: 'cd.c.months', type: 'text', placeholder: 'cd.p.months' }, { k: 'count', label: 'cd.c.count', type: 'number' },
    ] })] },
    { title: 'cd.g.terms', fields: [f('grant', 'text', 'cd.f.grant', { hint: 'cd.h.none' }), f('envelope', 'long', 'cd.f.envelope'), f('benefits', 'long', 'cd.f.benefits')] },
    { title: 'cd.g.pt', fields: [f('pt_on', 'toggle', 'cd.f.pt_on'), f('pt_pct', 'number', 'cd.f.pt_pct', { when: 'pt_on' }), f('pt_points', 'text', 'cd.f.pt_points', { when: 'pt_on', placeholder: 'cd.p.points' })] },
    OPTION,
    { title: 'cd.g.more', fields: [
      f('loan_pay', 'long', 'cd.f.loan_pay'), ...SELL_ON, f('talk_by', 'date', 'cd.f.talk_by'), f('special', 'long', 'cd.f.special', { hint: 'cd.h.none' }),
      ...(kind === 'youth-minor' ? [f('translator', 'text', 'cd.f.translator', { hint: 'cd.h.translator' })] : []),
    ] },
    SIGN,
  ]
  if (kind === 'senior') return [
    PLAYER(kind),
    { title: 'cd.g.period', fields: [f('form_date', 'date', 'cd.f.form_date'), f('seasons', 'text', 'cd.f.seasons', { required: true, hint: 'cd.h.seasons' }), f('start', 'date', 'cd.f.start'), f('end', 'date', 'cd.f.end')] },
    { title: 'cd.g.salary', fields: [f('salary_rows', 'rows', 'cd.f.salary_rows', { required: true, add: 'cd.add.season', cols: [
      { k: 'season', label: 'cd.c.season', type: 'text' }, { k: 'amount', label: 'cd.c.monthly', type: 'money' }, { k: 'count', label: 'cd.c.salaries', type: 'number' },
    ] })] },
    { title: 'cd.g.terms', fields: [f('grant', 'text', 'cd.f.grant_sign', { hint: 'cd.h.none' }), f('bonuses', 'long', 'cd.f.bonuses'), f('benefits', 'long', 'cd.f.benefits_senior'), f('release_text', 'long', 'cd.f.release_text')] },
    OPTION,
    { title: 'cd.g.more', fields: [...SELL_ON, f('special', 'long', 'cd.f.special', { hint: 'cd.h.none' })] },
    SIGN,
  ]
  if (kind === 'loan') return [
    { title: 'cd.g.sides', fields: [f('club_side', 'side', 'cd.f.club_side', { options: ['cd.side.lender', 'cd.side.borrower'] })] },
    PARTY('lender'), PARTY('borrower'),
    PLAYER(kind),
    { title: 'cd.g.loanGuardians', fields: [f('guardians', 'text', 'cd.f.guardians', { hint: 'cd.h.guardians' })] },
    { title: 'cd.g.loan', fields: [
      f('loan_from', 'date', 'cd.f.loan_from', { required: true }), f('loan_to', 'date', 'cd.f.loan_to', { required: true }),
      f('loan_fee', 'text', 'cd.f.loan_fee', { hint: 'cd.h.loan_fee' }), f('pay_share', 'long', 'cd.f.pay_share'), f('insurance_by', 'long', 'cd.f.insurance_by'),
      f('recall_text', 'long', 'cd.f.recall_text'), f('buy_text', 'long', 'cd.f.buy_text'), f('special', 'long', 'cd.f.special', { hint: 'cd.h.none' }),
    ] },
    SIGN,
  ]
  return [
    PLAYER(kind),
    { title: 'cd.g.end', fields: [f('agreements', 'long', 'cd.f.agreements'), f('end_date', 'date', 'cd.f.end_date', { required: true })] },
    { title: 'cd.g.settle', fields: [
      f('total', 'money', 'cd.f.total'),
      f('comp_rows', 'rows', 'cd.f.comp_rows', { add: 'cd.add.comp', cols: [{ k: 'label', label: 'cd.c.label', type: 'text' }, { k: 'amount', label: 'cd.c.amount', type: 'money' }] }),
      f('schedule', 'long', 'cd.f.schedule'),
    ] },
    { title: 'cd.g.terms', fields: [f('benefits', 'long', 'cd.f.benefits_term', { hint: 'cd.h.none' }), f('release_text', 'long', 'cd.f.release_term'), f('guarantor', 'text', 'cd.f.guarantor', { hint: 'cd.h.none' }), f('special', 'long', 'cd.f.special', { hint: 'cd.h.none' })] },
    SIGN,
  ]
}

const todayIso = () => { const d = new Date(); return `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}` }
const CLUB_PARTY = (side: 'lender' | 'borrower'): Data => ({ [`${side}_name`]: CLUB_DOC.club_name, [`${side}_reg`]: CLUB_DOC.club_reg, [`${side}_addr`]: CLUB_DOC.club_addr, [`${side}_signers`]: CLUB_DOC.club_signers })

/** A new, empty form of a kind, with what can be known in advance. */
export function blank(kind: Kind, season?: SeasonInfo | null): Data {
  const s = season?.label ?? ''
  const d: Data = { sign_place: CLUB_DOC.sign_place, sign_date: todayIso() }
  if (isYouth(kind)) Object.assign(d, {
    seasons: s, start: season?.starts_on ?? '', end: season?.ends_on ?? '', status: t('cd.status.free'), loan_pay: t('doc.loanPay'),
    opt_kind: t('cd.opt.club'), pt_on: false, opt_on: false, so_on: false, pay_rows: [{ season: s, amount: '', months: '', count: '' }],
  })
  if (kind === 'senior') Object.assign(d, { seasons: s, start: season?.starts_on ?? '', end: season?.ends_on ?? '', opt_kind: t('cd.opt.club'), opt_on: false, so_on: false, salary_rows: [{ season: s, amount: '', count: '' }] })
  if (kind === 'loan') Object.assign(d, { club_side: 'lender', ...CLUB_PARTY('lender'), loan_from: season?.starts_on ?? '', loan_to: season?.ends_on ?? '' })
  if (kind === 'termination') Object.assign(d, { comp_rows: [{ label: '', amount: '' }] })
  return d
}

/** A change to one field. Most simply set the value; the loan's "which side is Hapoel Hadera" fills that side. */
export function applyChange(data: Data, k: string, v: Data[string]): Data {
  const next: Data = { ...data, [k]: v }
  if (k === 'club_side' && (v === 'lender' || v === 'borrower') && v !== data.club_side) {
    const other = v === 'lender' ? 'borrower' : 'lender'
    const club = CLUB_PARTY(other)
    for (const key of Object.keys(club)) if (next[key] === club[key]) next[key] = ''   // the club leaves the other side
    Object.assign(next, CLUB_PARTY(v))
  }
  return next
}

/** The fields still missing before a draft may be saved. */
export function missing(kind: Kind, data: Data): string[] {
  const empty = (k: string) => !String(data[k] ?? '').trim()
  const out: string[] = []
  if (empty('player_name')) out.push('player_name')
  if (isYouth(kind) || kind === 'senior') {
    if (empty('seasons')) out.push('seasons')
    const rk = kind === 'senior' ? 'salary_rows' : 'pay_rows'
    if (!((data[rk] as Row[] | undefined) ?? []).some(r => String(r.amount ?? '').trim())) out.push(rk)
  }
  if (kind === 'loan') { if (empty('loan_from')) out.push('loan_from'); if (empty('loan_to')) out.push('loan_to') }
  if (kind === 'termination' && empty('end_date')) out.push('end_date')
  return out
}

// ── From the form to the words of the document ────────────────────────────────────────────────────────────────
export interface Ctx { seasonLabel: string; seq: number | null }
const BLANK = '__________'
const esc = (s: string) => s.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;').replace(/'/g, '&#39;')
/** Every value that goes into the document passes here: escaped, and kept whole left to right when it has no Hebrew. */
export function val(v: string | null | undefined): string {
  const e = esc(v == null || v === '' ? BLANK : String(v))
  return /[֐-׿]/.test(e) ? e : `<span dir="ltr" style="unicode-bidi:isolate">${e}</span>`
}
/** "2027-01-05" → "05.01.2027" */
export function docDate(iso: unknown): string {
  const m = /^(\d{4})-(\d{2})-(\d{2})/.exec(String(iso ?? ''))
  return m ? `${m[3]}.${m[2]}.${m[1]}` : String(iso ?? '')
}
/** "1500" → "1,500" (whole shekels) */
export function docMoney(v: unknown): string {
  const n = Number(String(v ?? '').replace(/[^\d.]/g, ''))
  return String(v ?? '').trim() === '' || !Number.isFinite(n) ? '' : Math.round(n).toLocaleString('en-US')
}
const field = (v: string) => `<span class="f">${val(v)}</span>`
/**
 * A free-text field that holds only a sum ("5000", "5,000 ₪", "5000 ש״ח") is printed as a sum, with the thousands
 * separator and the ₪ sign after it, so a bare number never stands in a contract. Any other text is printed as written.
 */
export const sumOrText = (v: string): string | { html: string } =>
  /^\s*₪?\s*\d[\d,]*(\.\d+)?\s*(₪|ש["״]ח|שקלים|שקל)?\s*$/.test(v) ? { html: `${val(docMoney(v))} ₪` } : v
/** A dictionary sentence with {parts} filled by HTML (each part already passed through val). */
const fill = (key: Key, parts: Record<string, string>) => esc(t(key)).replace(/\{(\w+)\}/g, (m, k: string) => (k in parts ? parts[k] : m))

export const docNo = (ctx: Ctx) => ctx.seq == null ? t('doc.draft') : `${ctx.seasonLabel.replace(/\//g, '-')}/${String(ctx.seq).padStart(3, '0')}`

/** A token is plain text (escaped when placed) or ready HTML whose values were each passed through val. */
type Tok = string | { html: string }
export function tokens(kind: Kind, data: Data, ctx: Ctx): Record<string, Tok> {
  const s = (k: string) => String(data[k] ?? '').trim()
  const or = (k: string, dflt: Key) => s(k) || t(dflt)
  const rows = (k: string) => ((data[k] as Row[] | undefined) ?? []).filter(r => Object.values(r).some(x => String(x ?? '').trim()))
  const li = (items: string[]) => ({ html: items.length ? items.map(x => `<li>${x}</li>`).join('') : `<li>${field('')}</li>` })
  const money = (v: unknown) => `${field(docMoney(v))} ₪`
  const out: Record<string, Tok> = {
    doc_no: docNo(ctx), version: CLUB_DOC.version, club_reg: CLUB_DOC.club_reg, club_signers: CLUB_DOC.club_signers,
    player_name: s('player_name'), player_id: s('player_id'), player_dob: docDate(s('player_dob')), player_addr: s('player_addr'),
    player_phone: s('player_phone'), player_email: s('player_email'), sign_date: docDate(s('sign_date')), sign_place: s('sign_place'), special: or('special', 'doc.none'),
  }
  const opt = () => data.opt_on
    ? { html: fill('doc.opt', { kind: val(s('opt_kind')), season: val(s('opt_season')), until: val(docDate(s('opt_until'))), terms: val(s('opt_terms')) }) }
    : t('doc.notIncluded')
  // the percent sign belongs to its number: "55%" is written as one closed unit, so the sign can never land on the wrong side
  const pctText = (v: string) => v ? `${v.replace(/%/g, '').trim()}%` : ''
  const so = () => !data.so_on ? t('doc.notIncluded')
    : { html: s('so_cap') ? fill('doc.soCap', { pct: val(pctText(s('so_pct'))), cap: `${val(docMoney(s('so_cap')))} ₪` }) : fill('doc.so', { pct: val(pctText(s('so_pct'))) }) }
  if (isYouth(kind)) {
    Object.assign(out, {
      team: s('team'), seasons: s('seasons'), start: docDate(s('start')), end: docDate(s('end')), end_cap: docDate(s('end_cap')), status: s('status'),
      grant: s('grant') ? sumOrText(s('grant')) : t('doc.none'), envelope: s('envelope'), benefits: s('benefits'), loan_pay: or('loan_pay', 'doc.loanPay'), talk_by: docDate(s('talk_by')),
      pt_text: data.pt_on ? { html: fill('doc.pt', { pct: val(pctText(s('pt_pct'))), points: val(s('pt_points')) }) } : t('doc.notIncluded'),
      opt_text: opt(), so_text: so(),
      pay_rows: li(rows('pay_rows').map(r => fill('doc.payRow', { season: val(r.season), amount: money(r.amount), months: val(r.months), count: val(r.count) }))),
    })
    if (kind === 'youth-minor') for (const n of [1, 2]) for (const p of ['name', 'id', 'phone', 'addr']) out[`g${n}_${p}`] = s(`g${n}_${p}`)
    if (kind === 'youth-minor') out.translator = s('translator')
  }
  if (kind === 'senior') Object.assign(out, {
    form_date: docDate(s('form_date')), seasons: s('seasons'), start: docDate(s('start')), end: docDate(s('end')), grant: s('grant') ? sumOrText(s('grant')) : t('doc.none'),
    bonuses: s('bonuses'), benefits: s('benefits'), release_text: or('release_text', 'doc.notSet'), opt_text: opt(), so_text: so(),
    salary_rows: li(rows('salary_rows').map(r => fill('doc.salaryRow', { season: val(r.season), amount: money(r.amount), count: val(r.count) }))),
  })
  if (kind === 'loan') {
    for (const side of ['lender', 'borrower']) for (const p of ['name', 'reg', 'addr', 'signers']) out[`${side}_${p}`] = s(`${side}_${p}`)
    Object.assign(out, {
      guardians: s('guardians'), loan_from: docDate(s('loan_from')), loan_to: docDate(s('loan_to')), loan_fee: s('loan_fee') ? sumOrText(s('loan_fee')) : t('doc.noFee'),
      pay_share: s('pay_share'), insurance_by: s('insurance_by'), recall_text: or('recall_text', 'doc.notIncluded'), buy_text: or('buy_text', 'doc.notIncluded'),
    })
  }
  if (kind === 'termination') Object.assign(out, {
    agreements: s('agreements'), end_date: docDate(s('end_date')), total: { html: `${val(docMoney(s('total')))} ₪` }, schedule: s('schedule'),
    benefits: or('benefits', 'doc.none'), release_text: s('release_text'), guarantor: or('guarantor', 'doc.none'),
    comp_rows: li(rows('comp_rows').map(r => fill('doc.compRow', { label: val(r.label), amount: money(r.amount) }))),
  })
  return out
}

/** The suggested file name: "הפועל חדרה - הסכם השאלה - <player> - 2026-27" */
export function fileTitle(kind: Kind, playerName: string, seasonLabel: string): string {
  const short = t(KINDS.find(x => x.kind === kind)!.short)
  return [t('app.club'), short, playerName.trim(), seasonLabel.replace(/\//g, '-')].filter(Boolean).join(' - ')
}

// ── The document ──────────────────────────────────────────────────────────────────────────────────────────────
const cache = new Map<string, Promise<string>>()
function load(name: string): Promise<string> {
  let p = cache.get(name)
  if (!p) {
    p = fetch(`/contracts/${name}`).then(r => { if (!r.ok) throw new Error(`contracts/${name}: ${r.status}`); return r.text() })
    p.catch(() => cache.delete(name))
    cache.set(name, p)
  }
  return p
}
// On the screen the preview looks like a sheet of A4 paper; printing uses the page rules of contract.css.
const PREVIEW_CSS = '@media screen{html{background:#e6e6e9}body{width:210mm;min-height:297mm;margin:18px auto;padding:24mm 20mm;background:#fff;box-shadow:0 1px 8px rgba(0,0,0,.16)}}.f{background:#fff3c4}'

/** A whole HTML document, ready for the preview frame or for printing. */
export async function renderDocument(kind: Kind, data: Data, ctx: Ctx, opts: { preview: boolean; title?: string }): Promise<string> {
  const [body, css, meta] = await Promise.all([load(`${kind}.html`), load('contract.css'), load('templates.json')])
  const info = (JSON.parse(meta) as Record<string, { title: string; fields: string[]; raw: string[] }>)[kind]
  const tok = tokens(kind, data, ctx)
  const put = (name: string) => { const v = tok[name]; return v == null ? val('') : typeof v === 'string' ? val(v) : v.html }
  const filled = body.replace(/\{\{(\w+)\}\}/g, (_, n: string) => put(n)).replace(/\[\[(\w+)\]\]/g, (_, n: string) => { const v = tok[n]; return v == null ? '' : typeof v === 'string' ? val(v) : v.html })
  const foot = `${t('app.club')} · ${info?.title ?? ''}`.replace(/\\/g, '\\\\').replace(/"/g, '\\"')
  const title = opts.title ?? fileTitle(kind, String(data.player_name ?? ''), ctx.seasonLabel)
  const style = css.replace('__FOOT__', foot) + (opts.preview ? PREVIEW_CSS : '')
  return `<!DOCTYPE html><html lang="he" dir="rtl"><head><meta charset="utf-8"><base href="${location.origin}/"><title>${esc(title)}</title><style>${style}</style></head><body>${filled}</body></html>`
}

/** Prints a document from a hidden frame. The browser suggests the document's title as the file name of the PDF. */
export function printDocument(html: string, title: string) {
  const frame = document.createElement('iframe')
  frame.setAttribute('aria-hidden', 'true')
  frame.style.cssText = 'position:fixed;width:0;height:0;border:0;opacity:0;pointer-events:none;bottom:0'
  const before = document.title
  const cleanup = () => { document.title = before; window.setTimeout(() => frame.remove(), 1000) }
  frame.onload = async () => {
    const w = frame.contentWindow
    if (!w) return cleanup()
    try { await frame.contentDocument?.fonts?.ready } catch { /* fonts are a nicety */ }
    document.title = title
    w.addEventListener('afterprint', cleanup, { once: true })
    w.focus(); w.print()
    window.setTimeout(() => { document.title = before }, 2000)
  }
  frame.srcdoc = html
  document.body.appendChild(frame)
}

// ── What the system already knows about the player ───────────────────────────────────────────────────────────
/** The first data of a new draft for a player: only what the user may see. Picks the youth kind by age when the caller did not. */
export async function prefill(playerId: string, opts: { kind?: Kind | null; season: (SeasonInfo & { id: string }) | null; seesPrivate: boolean }): Promise<{ kind: Kind; data: Data; playerFound: boolean }> {
  const [pl, sq, pr, gu] = await Promise.all([
    supabase.from('players').select('full_name, first_name, last_name, birth_date').eq('id', playerId).maybeSingle(),
    opts.season ? supabase.from('team_players').select('team_id').eq('player_id', playerId).eq('season_id', opts.season.id) : Promise.resolve({ data: [] }),
    opts.seesPrivate ? supabase.from('player_private').select('id_number, address').eq('player_id', playerId).maybeSingle() : Promise.resolve({ data: null }),
    opts.seesPrivate ? supabase.from('player_guardians').select('full_name, phone, id_number').eq('player_id', playerId).limit(2) : Promise.resolve({ data: [] }),
  ])
  const p = pl.data as { full_name: string; first_name: string | null; last_name: string | null; birth_date: string | null } | null
  const age = ageOf(p?.birth_date ?? null)
  const kind: Kind = opts.kind ?? (age != null && age >= 18 ? 'youth-adult' : 'youth-minor')
  const data = blank(kind, opts.season)
  if (!p) return { kind, data, playerFound: false }
  const teamId = ((sq.data as { team_id: string }[] | null) ?? [])[0]?.team_id
  const team = teamId ? (await supabase.from('teams').select('name').eq('id', teamId).maybeSingle()).data as { name: string } | null : null
  const priv = pr.data as { id_number: string | null; address: string | null } | null
  const gs = ((gu.data as { full_name: string; phone: string | null; id_number: string | null }[] | null) ?? []).slice(0, 2)
  Object.assign(data, {
    player_name: p.full_name || [p.first_name, p.last_name].filter(Boolean).join(' '), player_dob: p.birth_date ?? '',
    player_id: priv?.id_number ?? '', player_addr: priv?.address ?? '',
  })
  if (team?.name && isYouth(kind)) data.team = team.name
  if (kind === 'youth-minor') gs.forEach((g, i) => Object.assign(data, { [`g${i + 1}_name`]: g.full_name, [`g${i + 1}_id`]: g.id_number ?? '', [`g${i + 1}_phone`]: g.phone ?? '' }))
  if (kind === 'loan' && age != null && age < 18) data.guardians = gs.map(g => g.full_name).join(' · ')
  return { kind, data, playerFound: true }
}
