import { useCallback, useEffect, useMemo, useState, type ReactNode } from 'react'
import { Link } from 'react-router-dom'
import { ListChecks, RefreshCw } from 'lucide-react'
import { supabase } from '../lib/supabase'
import { isAdmin, useAuth } from '../lib/auth'
import { Alert, Badge, Button, Card, Empty, Field, Modal, PageHeader, SearchInput, Segmented, Select, Spinner, Stat, Textarea, cx } from '../components/ui'
import { HelpButton } from '../layouts/AppShell'
import { ACCEPTS, SEV_TONE, SEVERITIES, areaOf, docKind, fill, monthFull, readError, showNorm, todayDate, type Area, type ReviewCounts, type ReviewItem, type ReviewStatus, type Severity, type SheetValue, KINDS } from '../lib/review'
import { date, hasKey, money, t, tErr, type Key } from '../i18n'

type Action = 'accept' | 'done' | 'dismiss' | 'reopen'
interface Ask { item: ReviewItem; action: Action; value?: string; text: ReactNode }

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
    case 'doc_failed': case 'doc_minor_unsigned': return it.file_name ? [<Line key="f" label={t('review.ev.doc')} value={<bdi className="break-words">{it.file_name}</bdi>} />] : []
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
  if (it.kind === 'doc_differs' && typeof d.decided_by === 'string') out.push(t('review.decidedBy', { by: t(`review.by.${d.decided_by}` as Key) }))
  return out
}

function ItemCard({ it, decide, open, canDecide, canAccept, can }: { it: ReviewItem; decide: (a: Ask) => void; open: (it: ReviewItem) => void; canDecide: boolean; canAccept: boolean; can: (area: string) => boolean }) {
  const d = it.data, f = String(d.field ?? '')
  const ev = evidence(it), nt = notes(it)
  const who = it.player_name ?? t('review.noPlayer')
  const link = 'tap-auto text-sm font-semibold text-brand hover:underline'
  const accept = (value: string | undefined, text: ReactNode) => decide({ item: it, action: 'accept', value, text })
  return (
    <Card className="flex flex-col p-4">
      <div className="flex flex-wrap items-center gap-2">
        <Badge tone={SEV_TONE[it.severity]}>{t(`review.sev.${it.severity}`)}</Badge>
        <span className="text-sm font-semibold text-muted">{t(`review.k.${it.kind}`)}</span>
        {it.status !== 'open' && <Badge tone={it.status === 'done' ? 'good' : 'neutral'}>{t(`review.st.${it.status}`)}</Badge>}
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
      </div>
      {it.status !== 'open' && (it.decided_at || it.note) && (
        <p className="mt-2 text-sm text-muted">{it.decided_at && fill('review.decidedOn', { date: N(date(it.decided_at)) })}{it.note && <> · {t('review.noteIs', { note: '' })}<bdi>{it.note}</bdi></>}</p>
      )}
      {canDecide && (
        <div className="mt-3 border-t border-line pt-3">
          {it.status === 'open' && canAccept && ACCEPTS.includes(it.kind) && (
            <div className="mb-3">
              {it.kind === 'name_check' && (
                <Button variant="primary" onClick={() => accept(undefined, fill('review.m.nameOk', { name: B(d.name ?? it.player_name) }))}>{t('review.a.nameOk')}</Button>
              )}
              {(it.kind === 'doc_differs' || it.kind === 'doc_fill') && (
                <Button variant="primary" onClick={() => accept(undefined, fill('review.m.accept', { field: fieldName(f), name: B(who), value: V(f, d.norm) }))}>{t('review.a.takeDoc')}</Button>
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

function DecideWindow({ ask, onClose, onDone }: { ask: Ask; onClose: () => void; onDone: () => Promise<void> }) {
  const [note, setNote] = useState('')
  const [busy, setBusy] = useState(false)
  const [err, setErr] = useState<string | null>(null)
  const title = ask.action === 'accept' ? t(ask.item.kind === 'folder_unmatched' ? 'review.m.linkTitle' : 'review.m.acceptTitle') : t(ask.action === 'done' ? 'review.m.doneTitle' : 'review.m.dismissTitle')
  async function go() {
    setErr(null); setBusy(true)
    const { error } = await supabase.rpc('review_decide', { p_id: ask.item.id, p_action: ask.action, p_value: ask.value ?? null, p_note: note.trim() || null })
    if (error) { setBusy(false); return setErr(tErr(error)) }
    await onDone(); setBusy(false); onClose()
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
  const load = useCallback(async () => {
    const [l, c] = await Promise.all([supabase.rpc('review_list'), supabase.rpc('review_counts')])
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

  const mayDecide = (it: ReviewItem) => can('review', 2) && (can(areaOf(it.kind), 2) || (it.kind === 'folder_unmatched' && (can('files', 2) || admin)))
  const mayAccept = (it: ReviewItem) => it.kind === 'folder_unmatched' ? (can('files', 2) || admin) : it.kind === 'name_check' ? can('players', 2) : can('contracts', 2)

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
    const { error } = await supabase.rpc('review_decide', { p_id: it.id, p_action: 'reopen', p_value: null, p_note: null })
    if (error) return setErr(tErr(error))
    await load()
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
        actions={<><HelpButton className="hidden border border-line-2 bg-card text-text hover:border-text/40 lg:flex" />{admin && <Button loading={building} onClick={rebuild}><RefreshCw size={15} />{t('review.rebuild')}</Button>}</>} />
      {err && <div className="mb-3"><Alert>{err}</Alert></div>}
      {built && <div className="mb-3"><Alert tone="good">{t('review.rebuilt')}</Alert></div>}
      {rows.length === 0 ? <Card><Empty icon={<ListChecks size={20} />} title={t('review.empty')}>{t('review.emptyHint')}</Empty></Card> : (
        <>
          <div data-tour="review-stats" className="mb-5 grid grid-cols-2 gap-3 lg:grid-cols-4">
            <Stat accent label={t('review.stat.open')} value={<span className="num">{counts?.total ?? 0}</span>} />
            {SEVERITIES.map(s => <Stat key={s} label={t(`review.sev.${s}`)} value={<span className={cx('num', s === 'high' && bySev(s) > 0 && 'text-danger')}>{bySev(s)}</span>} />)}
          </div>
          <div data-tour="review-filters" className="mb-3 flex flex-col gap-2 lg:flex-row lg:items-center">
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
          </div>
          {shown.length === 0 ? <Card><Empty icon={<ListChecks size={20} />} title={t('review.noMatch')} /></Card> : (
            <div data-tour="review-list" className="grid items-start gap-3 xl:grid-cols-2">
              {shown.map(it => <ItemCard key={it.id} it={it} decide={a => a.action === 'reopen' ? reopen(a.item) : setAsk(a)} open={openFile} canDecide={mayDecide(it)} canAccept={mayAccept(it)} can={a => can(a)} />)}
            </div>
          )}
        </>
      )}
      {ask && <DecideWindow ask={ask} onClose={() => setAsk(null)} onDone={load} />}
    </div>
  )
}

