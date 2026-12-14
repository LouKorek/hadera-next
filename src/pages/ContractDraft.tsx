import { useCallback, useEffect, useMemo, useRef, useState } from 'react'
import { Link, useNavigate, useParams, useSearchParams } from 'react-router-dom'
import { ChevronRight, Copy, Eye, FileDown, FileX2, Plus, Save, Stamp, X } from 'lucide-react'
import { supabase } from '../lib/supabase'
import { useAuth } from '../lib/auth'
import { DateInput, Alert, Badge, Button, Card, DeleteButton, Empty, Field, Input, Modal, PageHeader, Segmented, Select, Spinner, Textarea, cx, useDebounced, useMedia } from '../components/ui'
import { HelpButton } from '../layouts/AppShell'
import {
  applyChange, blank, docNo, fileTitle, form, isKind, KINDS, kindLabel, missing, prefill, printDocument, renderDocument,
  type Data, type FieldDef, type Kind, type Row,
} from '../lib/contractDocs'
import { date, t, tErr } from '../i18n'

interface Draft {
  id: string | null; seq: number | null; kind: Kind; player: string | null; seasonId: string | null; status: 'draft' | 'issued'
  issuedAt: string | null; data: Data; title: string; titleTouched: boolean
}
const snap = (d: Draft, title: string) => JSON.stringify([d.kind, d.player, title, d.data])
const digits = (v: string) => v.replace(/[^\d]/g, '')
const PAGE_W = 820   // the preview frame is drawn this wide (an A4 sheet and a margin) and scaled to the column

// ── The live preview: the document in a frame, scaled to the width it is given ────────────────────────────────
function Preview({ html, height }: { html: string; height: string }) {
  const box = useRef<HTMLDivElement>(null)
  const frame = useRef<HTMLIFrameElement>(null)
  const scrollY = useRef(0)
  const [size, setSize] = useState({ w: 0, h: 0 })
  useEffect(() => {
    const el = box.current
    if (!el) return
    const ro = new ResizeObserver(() => setSize({ w: el.clientWidth, h: el.clientHeight }))
    ro.observe(el)
    return () => ro.disconnect()
  }, [])
  // keep the place in the document while it is drawn again
  const loaded = () => {
    const w = frame.current?.contentWindow
    if (!w) return
    w.scrollTo(0, scrollY.current)
    w.addEventListener('scroll', () => { scrollY.current = w.scrollY }, { passive: true })
  }
  const s = size.w / PAGE_W
  return (
    <div ref={box} className="relative overflow-hidden rounded-xl border border-line bg-[#e6e6e9]" style={{ height }}>
      {s > 0 && html && (
        <iframe ref={frame} title={t('cd.previewTitle')} srcDoc={html} sandbox="allow-same-origin"
          onLoad={loaded}
          className="absolute top-0 border-0"
          style={{ left: 0, width: PAGE_W, height: size.h / s, transform: `scale(${s})`, transformOrigin: 'top left' }} /> // direction-ok
      )}
    </div>
  )
}

// ── The form, drawn from the description of the kind ──────────────────────────────────────────────────────────
function Label({ text, required }: { text: string; required?: boolean }) {
  return <span className="mb-1.5 block text-[13px] font-semibold text-text">{text}{required && <span className="text-danger"> *</span>}</span>
}

function RowsField({ f, rows, set, err }: { f: FieldDef; rows: Row[]; set: (rows: Row[]) => void; err?: string | null }) {
  const cols = f.cols ?? []
  const empty = () => Object.fromEntries(cols.map(c => [c.k, ''])) as Row
  const list = rows.length ? rows : [empty()]
  return (
    <div className="sm:col-span-2">
      <Label text={t(f.label)} required={f.required} />
      <div className="space-y-3">
        {list.map((r, i) => (
          <div key={i} className="rounded-lg border border-line bg-paper/40 p-3">
            <div className="mb-2 flex items-center justify-between gap-2">
              <span className="text-sm font-semibold text-muted">{t('cd.row', { n: i + 1 })}</span>
              {list.length > 1 && <Button variant="ghost" size="sm" aria-label={t('cd.removeRow')} title={t('cd.removeRow')} onClick={() => set(list.filter((_, j) => j !== i))}><X size={16} /></Button>}
            </div>
            <div className={cx('grid grid-cols-2 gap-3', cols.length > 2 && 'md:grid-cols-4')}>
              {cols.map(c => (
                <Field key={c.k} label={t(c.label)}>
                  <Input value={r[c.k] ?? ''} placeholder={c.placeholder ? t(c.placeholder) : undefined}
                    {...(c.type === 'text' ? {} : { dir: 'ltr', inputMode: 'numeric' as const, className: 'text-end' })}
                    onChange={e => { const v = c.type === 'text' ? e.target.value : digits(e.target.value); set(list.map((x, j) => (j === i ? { ...x, [c.k]: v } : x))) }} />
                </Field>
              ))}
            </div>
          </div>
        ))}
      </div>
      {err && <span className="mt-1 block text-xs font-medium text-danger">{err}</span>}
      <Button size="sm" className="mt-3" onClick={() => set([...list, empty()])}><Plus size={15} />{t(f.add ?? 'cd.add.season')}</Button>
    </div>
  )
}

function FieldView({ f, data, change, err }: { f: FieldDef; data: Data; change: (k: string, v: Data[string]) => void; err?: string | null }) {
  const v = data[f.k]
  const str = typeof v === 'string' ? v : ''
  const hint = f.hint ? t(f.hint) : undefined
  switch (f.type) {
    case 'rows': return <RowsField f={f} rows={(v as Row[] | undefined) ?? []} set={rows => change(f.k, rows)} err={err} />
    case 'toggle':
    case 'side': {
      const opts = f.type === 'toggle'
        ? [{ value: 'no', label: t('cd.no') }, { value: 'yes', label: t('cd.yes') }]
        : (f.options ?? []).map((o, i) => ({ value: i === 0 ? 'lender' : 'borrower', label: t(o) }))
      const cur = f.type === 'toggle' ? (v ? 'yes' : 'no') : (str || 'lender')
      return (
        <div className="sm:col-span-2" role="group" aria-label={t(f.label)}>
          <Label text={t(f.label)} />
          <Segmented value={cur} onChange={x => change(f.k, f.type === 'toggle' ? x === 'yes' : x)} options={opts} />
        </div>
      )
    }
    case 'select': {
      const flag = `${f.k}__other`
      const texts = (f.options ?? []).map(o => t(o))
      const other = !!data[flag] || (!!str && !texts.includes(str))
      return (
        <div className={cx(f.other && 'sm:col-span-2')}>
          <Field label={t(f.label)} hint={hint}>
            <Select value={other ? '__other' : str} onChange={e => {
              if (e.target.value === '__other') { change(flag, true); change(f.k, '') }
              else { change(flag, false); change(f.k, e.target.value) }
            }}>
              {texts.map(x => <option key={x} value={x}>{x}</option>)}
              {f.other && <option value="__other">{t('cd.status.other')}</option>}
            </Select>
          </Field>
          {other && <div className="mt-2"><Input value={str} aria-label={t(f.label)} onChange={e => change(f.k, e.target.value)} /></div>}
        </div>
      )
    }
    case 'long': return <div className="sm:col-span-2"><Field label={t(f.label)} hint={hint} required={f.required} error={err}><Textarea rows={3} value={str} onChange={e => change(f.k, e.target.value)} /></Field></div>
    case 'date': return <Field label={t(f.label)} hint={hint} required={f.required} error={err}><DateInput value={str} onChange={v => change(f.k, v)} /></Field>
    case 'money':
    case 'number': return <Field label={t(f.label)} hint={hint} required={f.required} error={err}><Input dir="ltr" inputMode="numeric" className="text-end" value={str} onChange={e => change(f.k, digits(e.target.value))} /></Field>
    default: return <Field label={t(f.label)} hint={hint} required={f.required} error={err}><Input dir="auto" value={str} placeholder={f.placeholder ? t(f.placeholder) : undefined} onChange={e => change(f.k, e.target.value)} /></Field>
  }
}

// ── The page ──────────────────────────────────────────────────────────────────────────────────────────────────
export default function ContractDraftPage() {
  const { id = 'new' } = useParams()
  const [params] = useSearchParams()
  const navigate = useNavigate()
  const { season, seasons, can } = useAuth()
  const canEdit = can('contracts', 2)
  const seesPrivate = can('private')
  const wide = useMedia('(min-width: 1024px)')
  const [d, setD] = useState<Draft | null | undefined>(undefined)
  const [saved, setSaved] = useState('')
  const [err, setErr] = useState<string | null>(null)
  const [note, setNote] = useState<string | null>(null)
  const [errs, setErrs] = useState<Set<string>>(new Set())
  const [busy, setBusy] = useState<'save' | 'pdf' | 'issue' | null>(null)
  const [confirm, setConfirm] = useState(false)
  const [phonePreview, setPhonePreview] = useState(false)
  const [html, setHtml] = useState('')
  const skip = useRef<string | null>(null)   // an address this page moved to itself: nothing to load

  const seasonOf = useCallback((sid: string | null) => seasons.find(s => s.id === sid) ?? season ?? null, [seasons, season])
  const search = params.toString()
  useEffect(() => {
    if (skip.current === id) { skip.current = null; return }
    let live = true
    setErr(null); setNote(null); setErrs(new Set())
    ;(async () => {
      if (id === 'new') {
        const q = new URLSearchParams(search)
        const k = q.get('kind'), player = q.get('player')
        const fixed = isKind(k) ? k : null
        const s = season ? { id: season.id, label: season.label, starts_on: season.starts_on, ends_on: season.ends_on } : null
        let kind: Kind = fixed ?? 'youth-minor', data = blank(kind, s)
        if (player) {
          const p = await prefill(player, { kind: fixed, season: s, seesPrivate })
          kind = p.kind; data = p.data
          if (!p.playerFound && live) setNote(t('cd.noPlayerFound'))
        }
        if (!live) return
        setD({ id: null, seq: null, kind, player: player || null, seasonId: season?.id ?? null, status: 'draft', issuedAt: null, data, title: '', titleTouched: false })
        setSaved('')
      } else {
        const { data } = await supabase.from('contract_drafts').select('id, seq, kind, player_id, season_id, title, status, issued_at, data').eq('id', id).maybeSingle()
        if (!live) return
        const r = data as { id: string; seq: number; kind: string; player_id: string | null; season_id: string | null; title: string; status: 'draft' | 'issued'; issued_at: string | null; data: Data | null } | null
        if (!r || !isKind(r.kind)) { setD(null); return }
        const next: Draft = { id: r.id, seq: r.seq, kind: r.kind, player: r.player_id, seasonId: r.season_id, status: r.status, issuedAt: r.issued_at, data: r.data ?? {}, title: r.title, titleTouched: true }
        setD(next); setSaved(snap(next, r.title))
      }
    })()
    return () => { live = false }
  }, [id, search, season, seesPrivate])

  const seasonLabel = d ? seasonOf(d.seasonId)?.label ?? '' : ''
  const title = d ? (d.titleTouched ? d.title : fileTitle(d.kind, String(d.data.player_name ?? ''), seasonLabel)) : ''
  const dirty = !!d && (d.id == null || snap(d, title) !== saved)
  const locked = !d || d.status === 'issued' || !canEdit

  // the preview follows the form a moment after typing stops
  const quiet = useDebounced(d ? { kind: d.kind, data: d.data, seq: d.seq, title } : null, 300)
  const showPreview = wide || phonePreview
  useEffect(() => {
    if (!quiet || !showPreview) return
    let live = true
    renderDocument(quiet.kind, quiet.data, { seasonLabel, seq: quiet.seq }, { preview: true, title: quiet.title }).then(h => { if (live) setHtml(h) }).catch(() => { if (live) setErr(t('err.general')) })
    return () => { live = false }
  }, [quiet, seasonLabel, showPreview])

  const groups = useMemo(() => (d ? form(d.kind) : []), [d?.kind]) // eslint-disable-line react-hooks/exhaustive-deps
  const labelOf = useCallback((k: string) => {
    for (const g of groups) for (const f of g.fields) if (f.k === k) return t(f.label)
    return k
  }, [groups])

  if (d === undefined) return <Spinner />
  const back = <Link to="/contracts/drafts" className="mb-3 inline-flex items-center gap-1 text-sm font-semibold text-muted hover:text-text"><ChevronRight size={16} className="ltr:-scale-x-100" />{t('cd.back')}</Link>
  if (d === null) return <div>{back}<Card><Empty icon={<FileX2 size={20} />} title={t('cd.notFound')} /></Card></div>

  const change = (k: string, v: Data[string]) => {
    setD(cur => (cur ? { ...cur, data: applyChange(cur.data, k, v) } : cur))
    if (errs.has(k)) setErrs(s => { const n = new Set(s); n.delete(k); return n })
  }
  const setKind = (kind: Kind) => {
    const s = seasonOf(d.seasonId)
    setD({ ...d, kind, data: { ...blank(kind, s), ...d.data } })
  }

  async function save(): Promise<Draft | null> {
    if (!d) return null
    setErr(null)
    const miss = missing(d.kind, d.data)
    if (miss.length) { setErrs(new Set(miss)); setErr(t('cd.fillRequired', { list: miss.map(labelOf).join(', ') })); return null }
    const sid = d.seasonId ?? season?.id ?? null
    const { data, error } = await supabase.rpc('contract_draft_save', { p_id: d.id, p_kind: d.kind, p_player: d.player, p_season: sid, p_title: title, p_data: d.data })
    if (error) { setErr(tErr(error)); return null }
    const r = data as { id: string; seq: number; title: string }
    const next: Draft = { ...d, id: r.id, seq: r.seq, seasonId: sid, title: r.title, titleTouched: true }
    setD(next); setSaved(snap(next, r.title))
    if (!d.id) { skip.current = r.id; navigate(`/contracts/drafts/${r.id}`, { replace: true }) }
    return next
  }
  const run = async (what: 'save' | 'pdf' | 'issue', job: () => Promise<void>) => { setBusy(what); try { await job() } finally { setBusy(null) } }

  const onSave = () => run('save', async () => { await save() })
  const onPdf = () => run('pdf', async () => {
    let cur: Draft | null = d
    if (dirty && !locked) cur = await save()
    if (!cur) return
    const name = cur.titleTouched ? cur.title : title
    const doc = await renderDocument(cur.kind, cur.data, { seasonLabel: seasonOf(cur.seasonId)?.label ?? '', seq: cur.seq }, { preview: false, title: name })
    printDocument(doc, name)
    setNote(t('cd.pdfHint'))
  })
  const onIssue = () => run('issue', async () => {
    let cur: Draft | null = d
    if (dirty) cur = await save()
    if (!cur?.id) { setConfirm(false); return }
    const { error } = await supabase.rpc('contract_draft_issue', { p_id: cur.id })
    setConfirm(false)
    if (error) return setErr(tErr(error))
    setD({ ...cur, status: 'issued', issuedAt: new Date().toISOString() })
  })
  const onDuplicate = () => {
    const next: Draft = { ...d, id: null, seq: null, status: 'draft', issuedAt: null, seasonId: season?.id ?? d.seasonId, title: '', titleTouched: false, data: { ...d.data } }
    setD(next); setSaved(''); setErr(null); setNote(null)
    skip.current = 'new'
    navigate(`/contracts/drafts/new?kind=${d.kind}${d.player ? `&player=${d.player}` : ''}`)
  }
  const onDelete = async () => {
    if (!d.id) return
    const { error } = await supabase.rpc('contract_draft_delete', { p_id: d.id })
    if (error) return setErr(tErr(error))
    navigate('/contracts/drafts', { replace: true })
  }

  const doc = docNo({ seasonLabel, seq: d.seq })
  return (
    <div>
      {back}
      <PageHeader title={kindLabel(d.kind)} pinDescription
        description={<span className="flex flex-wrap items-center gap-2">
          {d.data.player_name ? <span className="font-semibold text-text">{String(d.data.player_name)}</span> : null}
          {d.seq != null && <bdi className="num">{doc}</bdi>}
          <Badge tone={d.status === 'issued' ? 'good' : 'info'}>{t(d.status === 'issued' ? 'cdr.st.issued' : 'cdr.st.draft')}</Badge>
          {!locked && <span className="text-sm">{dirty ? t('cd.unsaved') : t('cd.saved')}</span>}
        </span>}
        actions={<>
          <HelpButton className="hidden border border-line-2 bg-card text-text hover:border-text/40 lg:flex" />
          {!wide && <Button onClick={() => setPhonePreview(true)}><Eye size={16} />{t('cd.preview')}</Button>}
          {!locked && <Button variant="primary" loading={busy === 'save'} disabled={!!busy} onClick={onSave}><Save size={16} />{t('cd.save')}</Button>}
          <Button loading={busy === 'pdf'} disabled={!!busy && busy !== 'pdf'} onClick={onPdf}><FileDown size={16} />{t('cd.pdf')}</Button>
          {!locked && <Button variant="dark" disabled={!!busy} onClick={() => setConfirm(true)}><Stamp size={16} />{t('cd.issue')}</Button>}
          {d.status === 'issued' && canEdit && <Button variant="primary" onClick={onDuplicate}><Copy size={16} />{t('cd.duplicate')}</Button>}
        </>} />

      <div className="mb-4 space-y-2">
        {err && <Alert>{err}</Alert>}
        {note && <Alert tone="info">{note}</Alert>}
        {d.status === 'issued' && <Alert tone="good">{t('cd.issuedNote', { d: date(d.issuedAt) })}</Alert>}
      </div>

      <div className="grid gap-5 lg:grid-cols-[minmax(0,1fr)_minmax(0,1.1fr)] lg:items-start">
        <fieldset disabled={locked} className="min-w-0 space-y-4" data-tour="draft-form">
          <Card className="grid gap-4 p-5 sm:grid-cols-2">
            <Field label={t('cd.kindField')}>
              <Select value={d.kind} disabled={d.id != null || locked} onChange={e => isKind(e.target.value) && setKind(e.target.value)}>
                {KINDS.map(k => <option key={k.kind} value={k.kind}>{t(k.label)}</option>)}
              </Select>
            </Field>
            <div data-tour="draft-title">
              <Field label={t('cd.fileName')} hint={t('cd.fileHint')}>
                <Input value={title} onChange={e => setD({ ...d, title: e.target.value, titleTouched: true })} />
              </Field>
            </div>
          </Card>
          {groups.map(g => (
            <Card key={g.title} className="p-5">
              <h2 className="mb-3 text-lg font-bold">{t(g.title)}</h2>
              <div className="grid gap-4 sm:grid-cols-2">
                {g.fields.filter(f => !f.when || d.data[f.when] === true).map(f => (
                  <FieldView key={f.k} f={f} data={d.data} change={change}
                    err={errs.has(f.k) ? (f.type === 'rows' ? t('cd.oneRow') : t('cd.required')) : null} />
                ))}
              </div>
            </Card>
          ))}
          {d.id && !locked && (
            <Card className="flex flex-wrap items-center justify-between gap-3 p-5">
              <div><div className="font-bold">{t('cd.deleteDraft')}</div><div className="text-sm text-muted">{t('cd.deleteHint')}</div></div>
              <DeleteButton onConfirm={onDelete} label={t('cd.deleteDraft')} />
            </Card>
          )}
        </fieldset>

        {wide && (
          <div className="sticky min-w-0" style={{ top: 'calc(var(--stick-top) + var(--head-h) + .75rem)' }} data-tour="draft-preview">
            <Preview html={html} height="calc(100dvh - var(--stick-top) - var(--head-h) - 1.5rem)" />
          </div>
        )}
      </div>

      {phonePreview && !wide && (
        <Modal open wide onClose={() => setPhonePreview(false)} title={t('cd.previewTitle')}>
          <Preview html={html} height="72dvh" />
        </Modal>
      )}
      {confirm && (
        <Modal open onClose={() => setConfirm(false)} title={t('cd.issueTitle')}
          footer={<><Button onClick={() => setConfirm(false)}>{t('common.cancel')}</Button><Button variant="dark" loading={busy === 'issue'} onClick={onIssue}><Stamp size={16} />{t('cd.issueConfirm')}</Button></>}>
          <p className="text-[15px]">{t('cd.issueBody')}</p>
        </Modal>
      )}
    </div>
  )
}
