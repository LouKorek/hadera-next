import { useCallback, useEffect, useMemo, useState, type ReactNode } from 'react'
import { Link } from 'react-router-dom'
import { Check, ListChecks, RefreshCw } from 'lucide-react'
import { supabase } from '../lib/supabase'
import { read } from '../lib/data'
import { mutate, useOutbox } from '../lib/outbox'
import { isAdmin, useAuth } from '../lib/auth'
import { Alert, Badge, Button, Card, Empty, Field, Modal, PageHeader, SearchInput, Segmented, Select, Spinner, Stat, Textarea, cx } from '../components/ui'
import { HelpButton } from '../layouts/AppShell'
import { PageTools } from '../components/frame'
import { BULK_ACCEPTS, SEV_TONE, SEVERITIES, acceptable, areaOf, docKind, fill, isWorkbook, monthFull, readError, showNorm, todayDate, wbField, wbProblems, wbValue, wbWhen, wbWho, type Area, type ReviewCounts, type ReviewItem, type ReviewKind, type ReviewStatus, type Severity, type SheetValue, KINDS } from '../lib/review'
import { date, hasKey, money, t, tErr, type Key } from '../i18n'
import { byWords } from '../lib/clauses'

type Action = 'accept' | 'done' | 'dismiss' | 'reopen'
interface Ask { item: ReviewItem; action: Action; value?: string; text: ReactNode }
type BulkAction = 'accept' | 'done' | 'dismiss'
interface BulkAsk { items: ReviewItem[]; action: BulkAction }
/** the kinds whose value one document gives, and that can be taken from it all together */
const FROM_DOC: ReviewKind[] = ['doc_fill', 'doc_differs']

/** a field's name inside a sentence */
const fieldName = (f: string): string => hasKey(`review.f.${f}`) ? t(`review.f.${f}` as Key) : f
const N = (n: unknown) => <span className="num">{String(n ?? '–')}</span>
const M = (agorot: unknown) => <bdi className="num whitespace-nowrap">{agorot == null ? '–' : money(Number(agorot))}</bdi>
const B = (s: unknown) => <bdi className="font-semibold">{String(s ?? '')}</bdi>
const V = (field: string, norm: unknown) => <bdi className="num whitespace-nowrap font-semibold">{showNorm(field, norm)}</bdi>
const values = (field: string, list: SheetValue[]) => list.map((v, i) => <span key={i}>{i > 0 && ' / '}{V(field, v.norm)}</span>)

/** The plain sentence of an item: what is wrong, with the values in it. */
function sentence(it: ReviewItem): ReactNode {
  const d = it.data, f = String(d.field ?? '')
  const fld = <span className="font-semibold">{f ? fieldName(f) : ''}</span>
  switch (it.kind) {
    case 'folder_unmatched': return fill('review.s.folder_unmatched', { n: N(d.files), name: B(d.player_folder) })
    case 'name_check': return fill('review.s.name_check', { name: B(d.name ?? it.player_name) })
    case 'sheets_differ': return fill('review.s.sheets_differ', { field: fld, values: values(f, (d.values as SheetValue[]) ?? []) })
    case 'sheet_vs_doc': return fill('review.s.sheet_vs_doc', { field: fld, shown: V(f, d.shown), values: values(f, (d.values as SheetValue[]) ?? []) })
    case 'doc_differs': return fill('review.s.doc_differs', { field: fld, doc: V(f, d.norm), shown: V(f, d.shown) })
    case 'doc_fill': return fill('review.s.doc_fill', { field: fld, doc: V(f, d.norm) })
    case 'doc_failed': return fill('review.s.doc_failed', { error: readError(d.error) })
    case 'doc_minor_unsigned': return fill('review.s.doc_minor_unsigned', { kind: docKind(d.doc_kind) })
    case 'signed_no_file': return t('review.s.signed_no_file')
    case 'needs_contract': return t('review.s.needs_contract')
    case 'paid_no_contract': return fill('review.s.paid_no_contract', { paid: M(d.paid_agorot), months: N(d.months) })
    case 'payment_overdue': return <>{fill('review.s.payment_overdue', { due: M(d.due_to_date_agorot), paid: M(d.paid_agorot), balance: M(d.balance_agorot) })}{Number(d.months_behind) > 0 && <> {fill('review.s.behind', { n: N(d.months_behind) })}</>}</>
    case 'payment_differs': return fill('review.s.payment_differs', { month: <span className="whitespace-nowrap">{monthFull(String(d.month))}</span>, sheet: M(d.sheet_agorot), manual: M(d.manual_agorot) })
    case 'contract_ending': {
      const end = String(d.ends_on ?? '')
      return <>{fill(end < todayDate() ? 'review.s.contract_ended' : 'review.s.contract_ending', { date: N(date(end)) })}{d.ends_approx === true && <> {t('review.approx')}</>}</>
    }
    case 'option_deadline': {
      const dl = String(d.deadline ?? '')
      return fill(dl < todayDate() ? 'review.s.option_passed' : 'review.s.option_deadline', { by: byWords(d.by as string | null), date: N(date(dl)) })
    }
    case 'workbook_edit': case 'workbook_pay_edit': {
      const who = <bdi className="font-semibold">{wbWho(d)}</bdi>, when = <span className="num whitespace-nowrap">{wbWhen(d)}</span>
      const wf = <span className="font-semibold">{wbField(d)}</span>, player = B(it.player_name ?? t('review.noPlayer'))
      const W = (v: unknown) => <bdi className="num whitespace-nowrap font-semibold">{wbValue(d, v)}</bdi>
      if (d.reason === 'structure') return fill('review.s.workbook_structure', { workbook: B(d.workbook), name: who, date: when, what: <span>{wbProblems(d)}</span> })
      if (d.reason === 'invalid') return fill('review.s.workbook_invalid', { field: wf, player, raw: <bdi className="font-semibold">{d.raw == null ? t('review.wb.empty') : `"${String(d.raw)}"`}</bdi>,
        why: hasKey(`review.wbwhy.${String(d.why)}`) ? t(`review.wbwhy.${String(d.why)}` as Key) : '', name: who, date: when })
      return fill('review.s.workbook_edit', { field: wf, player, from: W(d.system_value), to: W(d.workbook_value), name: who, date: when })
    }
  }
}

function Line({ label, value, origin }: { label: string; value: ReactNode; origin?: ReactNode }) {
  return (
    <div className="border-b border-line py-1.5 last:border-0">
      <div className="flex items-baseline justify-between gap-4"><dt className="shrink-0 text-sm text-muted">{label}</dt><dd className="min-w-0 text-end font-semibold">{value}</dd></div>
      {origin && <div className="mt-0.5 break-words text-xs text-muted"><bdi>{origin}</bdi></div>}
    </div>
  )
}

/** The values side by side, each with where it came from. */
function evidence(it: ReviewItem): ReactNode[] {
  const d = it.data, f = String(d.field ?? '')
  const conf = typeof d.confidence === 'string' ? <> · {t('review.ev.conf')}: {t(`review.conf.${d.confidence}` as Key)}</> : null
  const doc = (v: unknown) => <Line key="doc" label={t('review.ev.doc')} value={V(f, v)} origin={<>{it.file_name ?? ''}{conf}</>} />
  const sheets = () => ((d.values as SheetValue[]) ?? []).map((v, i) => <Line key={`s${i}`} label={t('review.ev.sheet')} value={V(f, v.norm)} origin={v.origin} />)
  switch (it.kind) {
    case 'doc_differs': return [doc(d.norm), <Line key="shown" label={t('review.ev.shown')} value={V(f, d.shown)} />]
    case 'doc_fill': return [doc(d.norm), <Line key="shown" label={t('review.ev.shown')} value="–" />]
    case 'sheets_differ': return sheets()
    case 'sheet_vs_doc': return [<Line key="doc" label={t('review.ev.doc')} value={V(f, d.shown)} origin={it.file_name} />, ...sheets()]
    case 'payment_overdue': return [<Line key="d" label={t('review.ev.due')} value={M(d.due_to_date_agorot)} />, <Line key="p" label={t('review.ev.paid')} value={M(d.paid_agorot)} />, <Line key="b" label={t('review.ev.balance')} value={M(d.balance_agorot)} />]
    case 'payment_differs': return [<Line key="s" label={t('review.ev.sheet')} value={M(d.sheet_agorot)} />, <Line key="m" label={t('review.ev.manual')} value={M(d.manual_agorot)} />]
    case 'paid_no_contract': return [<Line key="p" label={t('review.ev.paid')} value={M(d.paid_agorot)} />]
    case 'folder_unmatched': return d.folder ? [<Line key="f" label={t('review.ev.folder')} value={<bdi>{String(d.folder)}</bdi>} />] : []
    case 'option_deadline': return it.file_name ? [<Line key="f" label={t('review.ev.doc')} value={<bdi className="break-words">{it.file_name}</bdi>} origin={typeof d.text === 'string' ? d.text : undefined} />] : []
    case 'doc_failed': case 'doc_minor_unsigned': return it.file_name ? [<Line key="f" label={t('review.ev.doc')} value={<bdi className="break-words">{it.file_name}</bdi>} />] : []
    case 'workbook_edit': case 'workbook_pay_edit': {
      const W = (v: unknown) => <bdi className="num whitespace-nowrap">{wbValue(d, v)}</bdi>
      if (d.reason === 'structure') return [<Line key="w" label={t('review.ev.workbook')} value={<bdi className="break-words">{String(d.workbook ?? '')}</bdi>} />]
      return [
        <Line key="w" label={t('review.ev.workbook')} value={d.reason === 'invalid' ? <bdi>{String(d.raw ?? t('review.wb.empty'))}</bdi> : W(d.workbook_value)} origin={String(d.workbook ?? '')} />,
        <Line key="s" label={t('review.ev.system')} value={W(d.system_value)} />,
        ...(d.reason === 'both' ? [<Line key="b" label={t('review.ev.base')} value={W(d.base_value)} />] : []),
      ]
    }
    default: return []
  }
}

/** Why a document did not decide by itself, and who decides the value shown now. */
function notes(it: ReviewItem): string[] {
  const d = it.data, out: string[] = []
  if (it.kind === 'doc_differs' || it.kind === 'doc_fill') {
    if (d.binding === false) out.push(t('review.notBinding'))
    else if (d.confidence !== 'high') out.push(t('review.notSure'))
  }
  if (it.kind === 'option_deadline' && d.binding === false) out.push(t('dl.notBinding'))
  if (it.kind === 'doc_differs' && typeof d.decided_by === 'string') out.push(t('review.decidedBy', { by: t(`review.by.${d.decided_by}` as Key) }))
  if (isWorkbook(it.kind)) {
    if (d.reason === 'both') out.push(t('review.wbn.both', { base: wbValue(d, d.base_value) }))
    if (d.reason === 'contradicts_doc') out.push(t('review.wbn.contradicts_doc'))
    if (d.reason === 'lower') out.push(t('review.wbn.lower'))
    if (d.reason !== 'structure' && it.status === 'open') out.push(t('review.wbn.dismiss'))
  }
  return out
}

interface Pick { on: boolean; selected: boolean; toggle: () => void }
function ItemCard({ it, decide, open, canDecide, canAccept, can, siblings, bulk, pick, pending }: { it: ReviewItem; decide: (a: Ask) => void; open: (it: ReviewItem) => void; canDecide: boolean; canAccept: boolean; can: (area: string) => boolean
  /** a decision on it waits to be sent (made without network) */
  pending?: boolean
  /** the open findings of the same document whose values can be taken together (this one included) */
  siblings: ReviewItem[]; bulk: (b: BulkAsk) => void; pick: Pick }) {
  const d = it.data, f = String(d.field ?? '')
  const ev = evidence(it), nt = notes(it)
  const who = it.player_name ?? t('review.noPlayer')
  const link = 'tap-auto text-sm font-semibold text-brand hover:underline'
  const accept = (value: string | undefined, text: ReactNode) => decide({ item: it, action: 'accept', value, text })
  const pickable = pick.on && canDecide && it.status === 'open'
  return (
    <Card className={cx('flex flex-col p-4', pickable && pick.selected && 'ring-2 ring-brand')}>
      <div className="flex flex-wrap items-center gap-2">
        {pickable && (
          <button type="button" role="checkbox" aria-checked={pick.selected} aria-label={t('review.bulk.pick', { name: who })} onClick={pick.toggle}
            className="-my-2 -ms-2 flex h-11 w-11 shrink-0 items-center justify-center rounded-lg hover:bg-black/5">
            <span className={cx('flex h-6 w-6 items-center justify-center rounded-md border-2', pick.selected ? 'border-brand bg-brand text-white' : 'border-line-2 bg-card')}>{pick.selected && <Check size={16} strokeWidth={3} />}</span>
          </button>
        )}
        <Badge tone={SEV_TONE[it.severity]}>{t(`review.sev.${it.severity}`)}</Badge>
        <span className="text-sm font-semibold text-muted">{t(`review.k.${it.kind}`)}</span>
        {it.status !== 'open' && <Badge tone={it.status === 'done' ? 'good' : 'neutral'}>{t(`review.st.${it.status}`)}</Badge>}
        {pending && <Badge tone="info">{t('outbox.pendingDecision')}</Badge>}
        <span className="ms-auto text-xs text-muted">{fill('review.since', { date: N(date(it.first_seen)) })}</span>
      </div>
      <div className="mt-2 text-[17px] font-bold"><bdi>{who}</bdi>{it.team_name && <span className="text-sm font-normal text-muted"> · {it.team_name}</span>}</div>
      <p className="mt-1 text-[15px] leading-relaxed">{sentence(it)}</p>
      {nt.map(x => <p key={x} className="mt-1 text-sm text-muted">{x}</p>)}
      {ev.length > 0 && <dl className="mt-3 rounded-lg border border-line bg-paper/50 px-3 py-1">{ev}</dl>}
      <div className="mt-3 flex flex-wrap gap-x-4 gap-y-1">
        {it.player_id && can('players') && <Link to={`/players/${it.player_id}`} className={link}>{t('review.toPlayer')}</Link>}
        {it.contract_id && can('contracts') && <Link to={`/contracts/${it.contract_id}`} className={link}>{t('review.toContract')}</Link>}
        {it.file_id && can('documents') && <button type="button" onClick={() => open(it)} className={link}>{t('review.openFile')}</button>}
        {areaOf(it.kind) === 'payments' && it.player_id && can('payments') && <Link to={`/payments?player=${it.player_id}`} className={link}>{t('review.toPayments')}</Link>}
        {(it.kind === 'folder_unmatched' || it.kind === 'doc_failed') && can('documents') && <Link to="/documents" className={link}>{t('review.toDocuments')}</Link>}
        {isWorkbook(it.kind) && can('sync') && <Link to="/sync" className={link}>{t('sync.wb.title')}</Link>}
      </div>
      {it.status !== 'open' && (it.decided_at || it.note) && (
        <p className="mt-2 text-sm text-muted">{it.decided_at && fill('review.decidedOn', { date: N(date(it.decided_at)) })}{it.note && <> · {t('review.noteIs', { note: '' })}<bdi>{it.note}</bdi></>}</p>
      )}
      {canDecide && !pick.on && (
        <div className="mt-3 border-t border-line pt-3">
          {it.status === 'open' && canAccept && acceptable(it) && (
            <div className="mb-3">
              {isWorkbook(it.kind) && (
                <Button variant="primary" onClick={() => accept(undefined, it.kind === 'workbook_pay_edit'
                  ? <>{fill('review.m.acceptPay', { name: B(who), month: <span className="whitespace-nowrap">{monthFull(String(d.month ?? '').slice(0, 10))}</span>, value: V('paid_agorot', d.workbook_value) })}{d.reason === 'lower' && <> {t('review.wbn.lower')}</>}</>
                  : fill('review.m.accept', { field: fieldName(f), name: B(who), value: V(f, d.workbook_value) }))}>{t('review.a.takeWorkbook')}</Button>
              )}
              {it.kind === 'name_check' && (
                <Button variant="primary" onClick={() => accept(undefined, fill('review.m.nameOk', { name: B(d.name ?? it.player_name) }))}>{t('review.a.nameOk')}</Button>
              )}
              {(it.kind === 'doc_differs' || it.kind === 'doc_fill') && (
                <div className="flex flex-wrap gap-2">
                  <Button variant="primary" onClick={() => accept(undefined, fill('review.m.accept', { field: fieldName(f), name: B(who), value: V(f, d.norm) }))}>{t('review.a.takeDoc')}</Button>
                  {siblings.length > 1 && <Button onClick={() => bulk({ items: siblings, action: 'accept' })}>{t('review.bulk.fromDoc', { n: siblings.length })}</Button>}
                </div>
              )}
              {(it.kind === 'sheets_differ' || it.kind === 'sheet_vs_doc') && (
                <>
                  <div className="mb-1.5 text-sm font-semibold">{t('review.a.choose')}</div>
                  <div className="grid gap-2 sm:grid-cols-2">
                    {((d.values as SheetValue[]) ?? []).map((v, i) => (
                      <button key={i} type="button" onClick={() => accept(v.value, fill('review.m.accept', { field: fieldName(f), name: B(who), value: V(f, v.norm) }))}
                        className="min-h-10 rounded-lg border border-line-2 bg-card px-3 py-2 text-start hover:border-text/40">
                        <span className="block">{V(f, v.norm)}</span>
                        <span className="block break-words text-xs text-muted"><bdi>{v.origin}</bdi></span>
                      </button>
                    ))}
                  </div>
                  {it.kind === 'sheet_vs_doc' && (
                    <div className="mt-2"><Button onClick={() => accept(undefined, fill('review.m.accept', { field: fieldName(f), name: B(who), value: V(f, d.shown) }))}>{t('review.a.keepDoc')}</Button></div>
                  )}
                </>
              )}
              {it.kind === 'folder_unmatched' && (
                ((d.candidates as { id: string; name: string }[]) ?? []).length === 0 ? <p className="text-sm text-muted">{t('review.noCandidates')}</p> : (
                  <>
                    <div className="mb-1.5 text-sm font-semibold">{t('review.a.isPlayer')}</div>
                    <div className="flex flex-wrap gap-2">
                      {(d.candidates as { id: string; name: string }[]).map(c => (
                        <Button key={c.id} onClick={() => accept(c.id, fill('review.m.link', { folder: B(d.player_folder), name: B(c.name) }))}><bdi>{c.name}</bdi></Button>
                      ))}
                    </div>
                  </>
                )
              )}
            </div>
          )}
          <div className="flex flex-wrap gap-2">
            {it.status === 'open' ? <>
              <Button onClick={() => decide({ item: it, action: 'done', text: t('review.m.done') })}>{t('review.a.done')}</Button>
              <Button variant="ghost" onClick={() => decide({ item: it, action: 'dismiss', text: t('review.m.dismiss') })}>{t('review.a.dismiss')}</Button>
            </> : <Button onClick={() => decide({ item: it, action: 'reopen', text: '' })}>{t('review.a.reopen')}</Button>}
          </div>
        </div>
      )}
    </Card>
  )
}

/** One line of the confirmation window: whose, and what will change. */
function BulkLine({ it, action }: { it: ReviewItem; action: BulkAction }) {
  const d = it.data, f = String(d.field ?? '')
  const what = action === 'accept'
    ? isWorkbook(it.kind) ? <>{wbField(d)}: <bdi className="num">{wbValue(d, d.workbook_value)}</bdi> <span className="text-sm text-muted">({t('review.ev.system')}: <bdi className="num">{wbValue(d, d.system_value)}</bdi>)</span></>
    : it.kind === 'name_check' ? <>{t('review.k.name_check')}: <bdi className="font-semibold">{String(d.name ?? it.player_name ?? '')}</bdi> · {t('review.bulk.nameOk')}</> : <>{fieldName(f)}: {V(f, d.norm)}{it.kind === 'doc_differs' && <span className="text-sm text-muted"> ({t('review.ev.shown')}: <bdi className="num">{showNorm(f, d.shown)}</bdi>)</span>}</>
    : t(`review.k.${it.kind}` as Key)
  return (
    <li className="border-b border-line py-2 last:border-0">
      <div className="font-bold"><bdi>{it.player_name ?? t('review.noPlayer')}</bdi>{it.team_name && <span className="text-sm font-normal text-muted"> · {it.team_name}</span>}</div>
      <div className="text-[15px]">{what}</div>
      {it.file_name && FROM_DOC.includes(it.kind) && <div className="break-words text-xs text-muted"><bdi>{it.file_name}</bdi></div>}
    </li>
  )
}

function BulkWindow({ ask, onClose, onDone }: { ask: BulkAsk; onClose: () => void; onDone: (n: number | null) => Promise<void> }) {
  const [note, setNote] = useState('')
  const [busy, setBusy] = useState(false)
  const [err, setErr] = useState<string | null>(null)
  const n = ask.items.length
  async function go() {
    setErr(null); setBusy(true)
    // decided only while they are all still open: a decision that waited for the network never overwrites someone else's
    const r = await mutate('review_decide_many', { p_ids: ask.items.map(i => i.id), p_action: ask.action, p_note: note.trim() || null, p_expect_status: 'open' },
      t('outbox.l.review_decide_many', { n, action: t(`outbox.act.${ask.action}` as Key) }))
    if (r.error) { setBusy(false); return setErr(tErr(r.error)) }
    await onDone(r.queued ? null : Number(r.data ?? 0)); setBusy(false); onClose()
  }
  return (
    <Modal open onClose={onClose} title={t(`review.bulk.${ask.action}Title` as Key, { n })}
      footer={<><Button onClick={onClose}>{t('common.cancel')}</Button><Button variant="primary" loading={busy} onClick={go}>{t('review.m.confirm')}</Button></>}>
      <div className="space-y-4">
        {err && <Alert>{err}</Alert>}
        <p className="text-[15px] leading-relaxed">{t(`review.bulk.${ask.action}Text` as Key)}</p>
        <ul className="rounded-lg border border-line bg-paper/50 px-3">{ask.items.map(it => <BulkLine key={it.id} it={it} action={ask.action} />)}</ul>
        <Field label={t('review.m.note')} hint={t('review.m.optional')}><Textarea rows={2} value={note} onChange={e => setNote(e.target.value)} /></Field>
      </div>
    </Modal>
  )
}

function DecideWindow({ ask, onClose, onDone }: { ask: Ask; onClose: () => void; onDone: (queued: boolean) => Promise<void> }) {
  const [note, setNote] = useState('')
  const [busy, setBusy] = useState(false)
  const [err, setErr] = useState<string | null>(null)
  const title = ask.action === 'accept' ? t(ask.item.kind === 'folder_unmatched' ? 'review.m.linkTitle' : 'review.m.acceptTitle') : t(ask.action === 'done' ? 'review.m.doneTitle' : 'review.m.dismissTitle')
  async function go() {
    setErr(null); setBusy(true)
    const r = await mutate('review_decide', { p_id: ask.item.id, p_action: ask.action, p_value: ask.value ?? null, p_note: note.trim() || null, p_expect_status: ask.item.status },
      t('outbox.l.review_decide', { action: t(`outbox.act.${ask.action}` as Key), kind: t(`review.k.${ask.item.kind}` as Key), player: ask.item.player_name ?? t('review.noPlayer') }))
    if (r.error) { setBusy(false); return setErr(tErr(r.error)) }
    await onDone(r.queued); setBusy(false); onClose()
  }
  return (
    <Modal open onClose={onClose} title={title}
      footer={<><Button onClick={onClose}>{t('common.cancel')}</Button><Button variant="primary" loading={busy} onClick={go}>{t('review.m.confirm')}</Button></>}>
      <div className="space-y-4">
        {err && <Alert>{err}</Alert>}
        <p className="text-[15px] leading-relaxed">{ask.text}</p>
        <Field label={t('review.m.note')} hint={t('review.m.optional')}><Textarea rows={3} value={note} onChange={e => setNote(e.target.value)} /></Field>
      </div>
    </Modal>
  )
}

export default function ReviewPage() {
  const { can, profile } = useAuth()
  const admin = isAdmin(profile)
  const [rows, setRows] = useState<ReviewItem[] | null>(null)
  const [counts, setCounts] = useState<ReviewCounts | null>(null)
  const [status, setStatus] = useState<ReviewStatus>('open')
  const [group, setGroup] = useState('')
  const [sev, setSev] = useState<Severity | ''>('')
  const [q, setQ] = useState('')
  const [ask, setAsk] = useState<Ask | null>(null)
  const [err, setErr] = useState<string | null>(null)
  const [building, setBuilding] = useState(false)
  const [built, setBuilt] = useState(false)
  const [selecting, setSelecting] = useState(false)
  const [selected, setSelected] = useState<Set<string>>(new Set())
  const [bulkAsk, setBulkAsk] = useState<BulkAsk | null>(null)
  const [applied, setApplied] = useState<number | null>(null)
  const [queuedNote, setQueuedNote] = useState(false)
  // findings with a decision that waits to be sent: shown as such, and not decided twice
  const outbox = useOutbox()
  const pendingIds = useMemo(() => {
    const ids = new Set<string>()
    for (const i of outbox) {
      if (i.fn === 'review_decide' && typeof i.args.p_id === 'string') ids.add(i.args.p_id)
      if (i.fn === 'review_decide_many' && Array.isArray(i.args.p_ids)) for (const x of i.args.p_ids) ids.add(String(x))
    }
    return ids
  }, [outbox])
  const load = useCallback(async () => {
    const [l, c] = await Promise.all([read(supabase.rpc('review_list')), read(supabase.rpc('review_counts'))])
    if (l.error || c.error) setErr(tErr(l.error ?? c.error))
    setRows((l.data as ReviewItem[]) ?? []); setCounts((c.data as ReviewCounts) ?? null)
  }, [])
  useEffect(() => { load() }, [load])

  const base = useMemo(() => {
    const words = q.trim().toLowerCase().split(/\s+/).filter(Boolean)
    return (rows ?? []).filter(r => (!group || (group.startsWith('k:') ? r.kind === group.slice(2) : areaOf(r.kind) === group)) && (!sev || r.severity === sev)
      && words.every(w => `${r.player_name ?? ''} ${String(r.data.player_folder ?? '')}`.toLowerCase().includes(w)))
  }, [rows, group, sev, q])
  const shown = useMemo(() => base.filter(r => r.status === status), [base, status])
  // the open findings of each document whose values can be taken together
  const byFile = useMemo(() => {
    const m = new Map<string, ReviewItem[]>()
    for (const r of rows ?? []) if (r.status === 'open' && r.file_id && FROM_DOC.includes(r.kind)) m.set(r.file_id, [...(m.get(r.file_id) ?? []), r])
    return m
  }, [rows])
  useEffect(() => { setSelecting(false); setSelected(new Set()) }, [status])

  const mayDecide = (it: ReviewItem) => can('review', 2) && (can(areaOf(it.kind), 2) || (it.kind === 'folder_unmatched' && (can('files', 2) || admin)))
  const mayAccept = (it: ReviewItem) => it.kind === 'folder_unmatched' ? (can('files', 2) || admin) : it.kind === 'name_check' ? can('players', 2)
    : it.kind === 'workbook_pay_edit' ? can('payments', 2) : can('contracts', 2)

  const picked = (rows ?? []).filter(r => r.status === 'open' && selected.has(r.id) && mayDecide(r))
  const pickAccept = picked.length > 0 && picked.every(r => BULK_ACCEPTS.includes(r.kind) && acceptable(r) && mayAccept(r))
  const pickable = shown.filter(r => r.status === 'open' && mayDecide(r))
  const toggle = (id: string) => setSelected(s => { const n = new Set(s); if (n.has(id)) n.delete(id); else n.add(id); return n })
  async function bulkDone(n: number | null) {
    setSelected(new Set()); setSelecting(false); setApplied(n); setQueuedNote(n === null)
    if (n !== null) await load()
  }
  async function decided(queued: boolean) { setQueuedNote(queued); if (!queued) await load() }

  async function rebuild() {
    setErr(null); setBuilt(false); setBuilding(true)
    const { error } = await supabase.rpc('review_build')
    setBuilding(false)
    if (error) return setErr(tErr(error))
    setBuilt(true); await load()
  }
  // reopening asks nothing: it only puts the item back on the open list
  async function reopen(it: ReviewItem) {
    setErr(null)
    const r = await mutate('review_decide', { p_id: it.id, p_action: 'reopen', p_value: null, p_note: null, p_expect_status: it.status },
      t('outbox.l.review_decide', { action: t('outbox.act.reopen'), kind: t(`review.k.${it.kind}` as Key), player: it.player_name ?? t('review.noPlayer') }))
    if (r.error) return setErr(tErr(r.error))
    await decided(r.queued)
  }
  async function openFile(it: ReviewItem) {
    setErr(null)
    // the tab is opened at once, inside the click, so the browser does not block it
    const tab = window.open('', '_blank')
    const { data: f } = await supabase.from('files').select('storage_path, uploaded_at').eq('id', it.file_id!).maybeSingle()
    const r = f as { storage_path: string | null; uploaded_at: string | null } | null
    if (!r?.storage_path || !r.uploaded_at) { tab?.close(); return setErr(t('docs.notStored')) }
    const { data, error } = await supabase.storage.from('documents').createSignedUrl(r.storage_path, 300)
    if (error || !data) { tab?.close(); return setErr(error?.message ?? t('docs.notStored')) }
    if (tab) tab.location.href = data.signedUrl
  }

  if (!rows) return <Spinner />
  const bySev = (s: Severity) => counts?.by_severity?.[s] ?? 0
  return (
    <div>
      <PageHeader title={t('nav.review')} description={<>{t('review.desc')} <span className="mt-1 block text-sm">{t('review.rule')}</span></>}
        filters={[status !== 'open' && t(`review.st.${status}`), group && (group.startsWith('k:') ? t(`review.k.${group.slice(2)}` as Key) : t(`review.group.${group as Area}`)), sev && t(`review.sev.${sev}`), q.trim() && <bdi>{q.trim()}</bdi>]}
        actions={<><HelpButton className="hidden border border-line-2 bg-card text-text hover:border-text/40 lg:flex" />{admin && <Button loading={building} onClick={rebuild}><RefreshCw size={15} />{t('review.rebuild')}</Button>}</>} />
      {err && <div className="mb-3"><Alert>{err}</Alert></div>}
      {built && <div className="mb-3"><Alert tone="good">{t('review.rebuilt')}</Alert></div>}
      {applied != null && <div className="mb-3"><Alert tone="good">{t('review.bulk.applied', { n: applied })}</Alert></div>}
      {queuedNote && <div className="mb-3"><Alert tone="info">{t('outbox.queuedNote')}</Alert></div>}
      {rows.length === 0 ? <Card><Empty icon={<ListChecks size={20} />} title={t('review.empty')}>{t('review.emptyHint')}</Empty></Card> : (
        <>
          <div data-tour="review-stats" className="mb-5 grid grid-cols-2 gap-3 lg:grid-cols-4">
            <Stat accent label={t('review.stat.open')} value={<span className="num">{counts?.total ?? 0}</span>} />
            {SEVERITIES.map(s => <Stat key={s} label={t(`review.sev.${s}`)} value={<span className={cx('num', s === 'high' && bySev(s) > 0 && 'text-danger')}>{bySev(s)}</span>} />)}
          </div>
          <PageTools data-tour="review-filters" className="mb-3 flex flex-col gap-2 lg:flex-row lg:items-center">
            <Segmented value={status} onChange={setStatus} options={(['open', 'done', 'dismissed'] as ReviewStatus[]).map(s => ({ value: s, label: t(`review.st.${s}`), count: base.filter(r => r.status === s).length }))} />
            <div className="grid grid-cols-2 gap-2 lg:ms-auto lg:flex">
              <Select value={group} onChange={e => setGroup(e.target.value)} className="lg:w-56" aria-label={t('review.group.all')}>
                <option value="">{t('review.group.all')}</option>
                {(['contracts', 'payments', 'players'] as Area[]).map(g => (
                  <optgroup key={g} label={t(`review.group.${g}`)}>
                    <option value={g}>{t('review.group.whole', { group: t(`review.group.${g}`) })}</option>
                    {KINDS.filter(k => areaOf(k) === g).map(k => <option key={k} value={`k:${k}`}>{t(`review.k.${k}`)} ({(rows ?? []).filter(r => r.kind === k && r.status === status).length})</option>)}
                  </optgroup>
                ))}
              </Select>
              <Select value={sev} onChange={e => setSev(e.target.value as Severity | '')} className="lg:w-40" aria-label={t('review.sev.all')}>
                <option value="">{t('review.sev.all')}</option>
                {SEVERITIES.map(s => <option key={s} value={s}>{t(`review.sev.${s}`)}</option>)}
              </Select>
            </div>
            <SearchInput value={q} onChange={setQ} placeholder={t('review.search')} className="lg:w-64" />
          </PageTools>
          {status === 'open' && (selecting || pickable.length > 0) && (
            <div className="mb-3 flex">
              <Button data-tour="review-select" className="max-sm:w-full" onClick={() => { setSelecting(x => !x); setSelected(new Set()) }}>{t(selecting ? 'review.bulk.stop' : 'review.bulk.select')}</Button>
            </div>
          )}
          {shown.length === 0 ? <Card><Empty icon={<ListChecks size={20} />} title={t('review.noMatch')} /></Card> : (
            <div data-tour="review-list" className={cx('grid items-start gap-3 xl:grid-cols-2', selecting && 'pb-40 sm:pb-24')}>
              {shown.map(it => <ItemCard key={it.id} it={it} decide={a => a.action === 'reopen' ? reopen(a.item) : setAsk(a)} open={openFile} canDecide={mayDecide(it) && !pendingIds.has(it.id)} canAccept={mayAccept(it)} can={a => can(a)} pending={pendingIds.has(it.id)}
                siblings={it.file_id && FROM_DOC.includes(it.kind) && it.status === 'open' ? byFile.get(it.file_id) ?? [] : []} bulk={b => { setApplied(null); setBulkAsk(b) }}
                pick={{ on: selecting, selected: selected.has(it.id), toggle: () => toggle(it.id) }} />)}
            </div>
          )}
        </>
      )}
      {selecting && (
        // the bar of the selection, above the phone's bottom edge; beside the menu from a laptop up
        <div className="fixed inset-x-0 bottom-0 z-30 border-t border-line bg-card px-4 pb-[max(.75rem,var(--safe-bottom))] pt-3 shadow-[0_-6px_20px_rgb(0_0_0/0.08)] lg:start-64">
          <div className="mx-auto flex max-w-[1240px] flex-wrap items-center gap-x-3 gap-y-2">
            <span className="font-bold" aria-live="polite">{fill('review.bulk.selected', { n: <span className="num">{picked.length}</span> })}</span>
            {picked.length < pickable.length
              ? <button type="button" className="tap-auto text-sm font-semibold text-brand hover:underline" onClick={() => setSelected(new Set(pickable.map(r => r.id)))}>{t('review.bulk.allShown')}</button>
              : <button type="button" className="tap-auto text-sm font-semibold text-brand hover:underline" onClick={() => setSelected(new Set())}>{t('review.bulk.clear')}</button>}
            <div className="flex w-full flex-wrap gap-2 sm:ms-auto sm:w-auto [&>button]:flex-1 sm:[&>button]:flex-none">
              {pickAccept && <Button variant="primary" onClick={() => setBulkAsk({ items: picked, action: 'accept' })}>{t(picked.some(r => isWorkbook(r.kind)) ? 'review.bulk.acceptValues' : 'review.bulk.accept')}</Button>}
              <Button disabled={picked.length === 0} onClick={() => setBulkAsk({ items: picked, action: 'done' })}>{t('review.a.done')}</Button>
              <Button disabled={picked.length === 0} variant="ghost" onClick={() => setBulkAsk({ items: picked, action: 'dismiss' })}>{t('review.a.dismiss')}</Button>
            </div>
          </div>
        </div>
      )}
      {bulkAsk && <BulkWindow ask={bulkAsk} onClose={() => setBulkAsk(null)} onDone={bulkDone} />}
      {ask && <DecideWindow ask={ask} onClose={() => setAsk(null)} onDone={decided} />}
    </div>
  )
}

