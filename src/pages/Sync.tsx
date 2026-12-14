// The SharePoint sync: is the connection set up, working or failing (and what to do), when the last and the next sync
// are, the check of the connection step by step, the contracts sent to reading, the recent runs and the settings.
import { useCallback, useEffect, useState, type FormEvent, type ReactNode } from 'react'
import { Link } from 'react-router-dom'
import { CheckCircle2, CircleDashed, CloudOff, FileSpreadsheet, FileText, FolderSync, PlugZap, RefreshCcw, TriangleAlert, XCircle } from 'lucide-react'
import { supabase } from '../lib/supabase'
import { read } from '../lib/data'
import { Alert, Badge, Button, Card, Field, Input, Modal, PageHeader, PHONE, Spinner, Td, Th, cx, useMedia } from '../components/ui'
import { TableFrame } from '../components/frame'
import { HelpButton } from '../layouts/AppShell'
import { fill } from '../lib/review'
import { date, hasKey, num, t, tErr, type Key } from '../i18n'

type Conn = 'not_configured' | 'ok' | 'error'
interface Step { step: 'token' | 'site' | 'folder'; ok: boolean | null; code: string | null }
interface Run {
  id: string; kind: string; mode: 'sync' | 'check'; trigger: 'files' | 'clock' | 'person'; status: 'running' | 'ok' | 'partial' | 'failed' | 'not_set_up' | null
  started_at: string; finished_at: string | null; files_seen: number; files_new: number; files_changed: number; files_removed: number; files_uploaded: number
  duration_ms: number | null; error: string | null; error_code: string | null; graph_code: string | null
  /** workbooks this run downloaded but could not read: shown once, as a warning */
  sheets_unread?: number
}
interface Settings { host: string; site_path: string; library: string; folder: string; every_minutes: number; auto_read_per_day: number; auto: boolean; write?: boolean; workbook_edits?: 'review' | 'apply' }
type WbState = 'new' | 'written' | 'locked' | 'edited' | 'damaged' | 'missing' | 'error'
interface Workbook { key: string; kind: 'contracts' | 'payments'; name: string; state: WbState; written_at: string | null; read_at: string | null; last_modified_by: string | null
  last_modified_at: string | null; skips: number; last_error: string | null; pending: number }
interface Status {
  connection: Conn; set_up: boolean; missing: ('tenant' | 'client' | 'secret')[]; not_set_up_at: string | null; last_ok_at: string | null; last_sync_at: string | null
  last_manual_at: string | null; last_error_code: string | null; last_graph_code: string | null; fail_streak: number; last_check: Step[] | null; checked_at: string | null
  running: { id: string; mode: 'sync' | 'check'; trigger: string; started_at: string; files_seen: number; files_uploaded: number; steps: Step[] | null } | null
  next_run_at: string | null; can_edit: boolean; settings: Settings; read_today: number; read_waiting: number; runs: Run[]
  workbooks?: { folder: string; names: string[]; list: Workbook[] }
}

const hm = (iso: string) => new Date(iso).toLocaleTimeString('he-IL', { hour: '2-digit', minute: '2-digit' })
const when = (iso: string | null) => iso ? `${date(iso)} ${hm(iso)}` : ''
const code = (c: string | null) => (c ?? '').replace(/^err\.sync_/, '').replace(/^err\./, '')
const errTitle = (c: string | null) => { const k = `syncerr.${code(c)}`; return hasKey(k) ? t(k) : t('syncerr.unknown') }
const errFix = (c: string | null) => { const k = `syncfix.${code(c)}`; return hasKey(k) ? t(k) : t('syncfix.unknown') }
function duration(ms: number | null): string {
  if (ms == null) return '–'
  const s = Math.max(1, Math.round(ms / 1000))
  return s < 90 ? t('sync.sec', { n: s }) : t('sync.min', { n: Math.round(s / 60) })
}
function how(r: Run): string { return t(r.mode === 'check' ? 'sync.how.check' : r.trigger === 'files' ? 'sync.how.files' : r.trigger === 'clock' ? 'sync.how.clock' : 'sync.how.person') }
/** A run that downloaded workbooks it could not read says so, once (they are not downloaded again until they change) */
function Unread({ r }: { r: Run }) {
  const n = r.sheets_unread ?? 0
  return n > 0 ? <div className="mt-1 text-sm text-warn">{n === 1 ? t('sync.sheetsUnread.one') : t('sync.sheetsUnread.many', { n })}</div> : null
}

/** The badge of a run, and for a failed one the reason in words */
function result(r: Run): [string, 'good' | 'warn' | 'bad' | 'info' | 'neutral', string | null] {
  if (r.status === null) return r.error ? [t('sync.res.unfinished'), 'warn', null] : r.finished_at ? [t('sync.res.done'), 'good', null] : [t('sync.res.unfinished'), 'warn', null]
  if (r.status === 'failed') return [t('sync.res.failed'), 'bad', errTitle(r.error_code)]
  return [t(`sync.res.${r.status}` as Key), r.status === 'ok' ? 'good' : r.status === 'running' ? 'info' : r.status === 'partial' ? 'info' : 'warn', null]
}

function StepRow({ s, folder }: { s: Step; folder: string }) {
  const Icon = s.ok === true ? CheckCircle2 : s.ok === false ? XCircle : CircleDashed
  return (
    <li className="flex items-start gap-3 py-2.5">
      <Icon size={20} className={cx('mt-0.5 shrink-0', s.ok === true ? 'text-good' : s.ok === false ? 'text-danger' : 'text-muted')} />
      <div className="min-w-0">
        <div className="font-semibold">{s.step === 'folder' ? t('sync.step.folder', { folder }) : t(`sync.step.${s.step}`)}</div>
        <div className={cx('text-sm', s.ok === false ? 'text-danger' : 'text-muted')}>{s.ok === true ? t('sync.step.ok') : s.ok === false ? errTitle(s.code) : t('sync.step.wait')}</div>
      </div>
    </li>
  )
}

function Fact({ label, children }: { label: string; children: ReactNode }) {
  return <div><dt className="text-sm text-muted">{label}</dt><dd className="font-bold">{children}</dd></div>
}

function SettingsCard({ s, onSaved }: { s: Status; onSaved: () => void }) {
  const [folder, setFolder] = useState(s.settings.folder)
  const [every, setEvery] = useState(String(s.settings.every_minutes))
  const [reads, setReads] = useState(String(s.settings.auto_read_per_day))
  const [busy, setBusy] = useState(false)
  const [msg, setMsg] = useState<{ ok: boolean; text: string } | null>(null)
  async function save(e: FormEvent) {
    e.preventDefault()
    setBusy(true); setMsg(null)
    const p: Record<string, string | number> = {}
    if (folder.trim() !== s.settings.folder) p.folder = folder.trim()
    if (Number(every) !== s.settings.every_minutes) p.every_minutes = Number(every)
    if (Number(reads) !== s.settings.auto_read_per_day) p.auto_read_per_day = Number(reads)
    const { error } = Object.keys(p).length ? await supabase.rpc('sync_settings_set', { p }) : { error: null }
    setBusy(false)
    if (error) { setMsg({ ok: false, text: tErr(error) }); return }
    setMsg({ ok: true, text: t('sync.set.saved') }); onSaved()
  }
  const ro = !s.can_edit
  return (
    <Card data-tour="sync-settings" className="p-5">
      <h2 className="mb-1 text-lg font-bold">{t('sync.set.title')}</h2>
      <p className="mb-4 text-[15px] text-muted">{t('sync.set.where')}: {fill('sync.set.whereVal', { library: <bdi dir="ltr">{s.settings.library}</bdi>, host: <bdi dir="ltr">{s.settings.host + (s.settings.site_path ? '/' + s.settings.site_path : '')}</bdi> })}</p>
      <form onSubmit={save} className="grid gap-4 md:grid-cols-3">
        <Field label={t('sync.set.folder')} hint={t('sync.set.folderHint')}><Input dir="auto" value={folder} disabled={ro} onChange={e => setFolder(e.target.value)} /></Field>
        <Field label={t('sync.set.every')} hint={t('sync.set.everyHint')}><Input type="number" inputMode="numeric" min={5} max={1440} className="num" value={every} disabled={ro} onChange={e => setEvery(e.target.value)} /></Field>
        <Field label={t('sync.set.reads')} hint={t('sync.set.readsHint')}><Input type="number" inputMode="numeric" min={0} max={200} className="num" value={reads} disabled={ro} onChange={e => setReads(e.target.value)} /></Field>
        <div className="flex flex-wrap items-center gap-3 md:col-span-3">
          {ro ? <p className="text-sm text-muted">{t('sync.set.onlyAdmins')}</p> : <Button type="submit" variant="primary" loading={busy}>{t('common.save')}</Button>}
          {msg && <span className={cx('text-sm font-semibold', msg.ok ? 'text-good' : 'text-danger')} role="status">{msg.text}</span>}
        </div>
      </form>
    </Card>
  )
}

/** The clock of the sync: on or paused. Everyone who sees the screen sees its state; the owner and admins switch it. */
function AutoCard({ s, onSaved }: { s: Status; onSaved: () => void }) {
  const [busy, setBusy] = useState(false)
  const [msg, setMsg] = useState<{ ok: boolean; text: string } | null>(null)
  const on = s.settings.auto === true
  async function flip() {
    setBusy(true); setMsg(null)
    const { error } = await supabase.rpc('sync_settings_set', { p: { auto: !on } })
    setBusy(false)
    if (error) { setMsg({ ok: false, text: tErr(error) }); return }
    setMsg({ ok: true, text: t('sync.auto.saved', { state: t(on ? 'sync.auto.off' : 'sync.auto.on') }) }); onSaved()
  }
  return (
    <Card data-tour="sync-auto" className="mt-5 p-5">
      <div className="flex flex-col gap-3 sm:flex-row sm:items-center">
        <div className="min-w-0 flex-1">
          <h2 className="text-lg font-bold">{t('sync.auto.title', { n: s.settings.every_minutes })}: <span className={on ? 'text-good' : 'text-warn'}>{t(on ? 'sync.auto.on' : 'sync.auto.off')}</span></h2>
          <p className="mt-1 text-[15px] leading-relaxed text-muted">{t(on ? 'sync.auto.onHint' : 'sync.auto.offHint')}</p>
          {!s.can_edit && <p className="mt-1 text-sm text-muted">{t('sync.auto.onlyAdmins')}</p>}
          {msg && <p className={cx('mt-1 text-sm font-semibold', msg.ok ? 'text-good' : 'text-danger')} role="status">{msg.text}</p>}
        </div>
        {s.can_edit && (
          <button type="button" role="switch" aria-checked={on} disabled={busy} onClick={flip}
            aria-label={t('sync.auto.title', { n: s.settings.every_minutes })}
            className="inline-flex min-h-11 shrink-0 items-center gap-3 self-start rounded-full border border-line-2 bg-card py-1.5 pe-4 ps-1.5 font-semibold hover:border-text/40 disabled:opacity-60 sm:self-auto">
            <span className={cx('relative h-7 w-12 rounded-full transition-colors', on ? 'bg-good' : 'bg-black/20')}>
              <span className={cx('absolute top-0.5 h-6 w-6 rounded-full bg-white shadow transition-all', on ? 'end-0.5' : 'start-0.5')} />
            </span>
            {t(on ? 'sync.auto.turnOff' : 'sync.auto.turnOn')}
          </button>
        )}
      </div>
    </Card>
  )
}


const WB_TONE: Record<WbState, 'good' | 'warn' | 'bad' | 'info' | 'neutral'> = { new: 'neutral', written: 'good', locked: 'info', edited: 'warn', damaged: 'bad', missing: 'warn', error: 'bad' }
const wbErr = (c: string | null) => c && hasKey(`wberr.${c.replace(/^err\./, '')}`) ? t(`wberr.${c.replace(/^err\./, '')}` as Key) : null

/** The system's own Excel workbooks in a sub-folder of the club's folder: what will be made and where, who will see
 *  them, the switch (off by default; owner and admins), what happens to a change a person makes in one, their state,
 *  and "write now" (a sync round now). */
function WorkbooksCard({ s, onSaved, running }: { s: Status; onSaved: () => void; running: boolean }) {
  const [busy, setBusy] = useState<'flip' | 'edits' | 'now' | null>(null)
  const [msg, setMsg] = useState<{ ok: boolean; text: string } | null>(null)
  const [confirm, setConfirm] = useState(false)
  const phone = useMedia(PHONE)
  const on = s.settings.write === true, edits = s.settings.workbook_edits ?? 'review'
  const wb = s.workbooks ?? { folder: 'Hadera Next', names: [], list: [] }
  const path = <bdi dir="auto" className="font-semibold">{`${s.settings.folder}/${wb.folder}`}</bdi>
  async function set(p: Record<string, unknown>, what: 'flip' | 'edits', ok: string) {
    setBusy(what); setMsg(null)
    const { error } = await supabase.rpc('sync_settings_set', { p })
    setBusy(null)
    if (error) { setMsg({ ok: false, text: tErr(error) }); return }
    setMsg({ ok: true, text: ok }); onSaved()
  }
  async function now() {
    setBusy('now'); setMsg(null)
    const { error } = await supabase.rpc('sync_request')
    setBusy(null)
    setMsg(error ? { ok: false, text: tErr(error) } : { ok: true, text: t('sync.wb.started') }); onSaved()
  }
  const files = (
    <ul className="mt-1.5 space-y-1">
      {wb.names.map(n => <li key={n} className="flex items-center gap-2 text-[15px]"><FileSpreadsheet size={16} className="shrink-0 text-good" /><bdi className="min-w-0 break-words">{n}</bdi></li>)}
    </ul>
  )
  const when = (iso: string | null) => iso ? <span className="num whitespace-nowrap">{date(iso)} {hm(iso)}</span> : <span className="text-muted">{t('sync.wb.never')}</span>
  const pending = (w: Workbook) => w.pending > 0 ? <Link to="/review" className="tap-auto font-semibold text-warn hover:underline"><span className="num">{num(w.pending)}</span></Link> : <span className="num text-muted">0</span>
  return (
    <Card data-tour="sync-workbooks" className="mt-5 p-5">
      <div className="flex flex-col gap-3 sm:flex-row sm:items-start">
        <div className="min-w-0 flex-1">
          <h2 className="text-lg font-bold">{t('sync.wb.title')}: <span className={on ? 'text-good' : 'text-muted'}>{t(on ? 'sync.wb.on' : 'sync.wb.off')}</span></h2>
          <p className="mt-1 max-w-3xl text-[15px] leading-relaxed">{t('sync.wb.intro')}</p>
        </div>
        {s.can_edit && (
          <button type="button" role="switch" aria-checked={on} disabled={busy !== null} onClick={() => on ? set({ write: false }, 'flip', t('sync.wb.saved', { state: t('sync.wb.off') })) : setConfirm(true)}
            aria-label={t('sync.wb.title')}
            className="inline-flex min-h-11 shrink-0 items-center gap-3 self-start rounded-full border border-line-2 bg-card py-1.5 pe-4 ps-1.5 font-semibold hover:border-text/40 disabled:opacity-60">
            <span className={cx('relative h-7 w-12 rounded-full transition-colors', on ? 'bg-good' : 'bg-black/20')}>
              <span className={cx('absolute top-0.5 h-6 w-6 rounded-full bg-white shadow transition-all', on ? 'end-0.5' : 'start-0.5')} />
            </span>
            {t(on ? 'sync.wb.turnOff' : 'sync.wb.turnOn')}
          </button>
        )}
      </div>
      <p className="mt-2 max-w-3xl text-[15px] leading-relaxed text-muted">{fill('sync.wb.where', { folder: <bdi dir="ltr" className="font-semibold text-text">{wb.folder}</bdi>, club: <bdi dir="auto" className="font-semibold text-text">{s.settings.folder}</bdi> })}</p>
      <p className="mt-1 text-[15px] text-muted">{t(on ? 'sync.wb.onHint' : 'sync.wb.offHint')}</p>
      <div className="mt-3"><Alert tone="warn">{t('sync.wb.privacy')}</Alert></div>
      {!s.can_edit && <p className="mt-2 text-sm text-muted">{t('sync.wb.onlyAdmins')}</p>}
      {msg && <p className={cx('mt-2 text-sm font-semibold', msg.ok ? 'text-good' : 'text-danger')} role="status">{msg.text}</p>}

      <div className="mt-4 grid gap-5 lg:grid-cols-2">
        <div>
          <h3 className="font-bold">{t('sync.wb.edits')}</h3>
          <div role="radiogroup" aria-label={t('sync.wb.edits')} className="mt-2 grid gap-2">
            {(['review', 'apply'] as const).map(k => (
              <button key={k} type="button" role="radio" aria-checked={edits === k} disabled={!s.can_edit || busy !== null}
                onClick={() => edits !== k && set({ workbook_edits: k }, 'edits', t('sync.set.saved'))}
                className={cx('min-h-11 rounded-lg border px-3 py-2.5 text-start disabled:cursor-default', edits === k ? 'border-brand bg-card ring-1 ring-brand' : 'border-line-2 bg-card hover:border-text/40', !s.can_edit && edits !== k && 'opacity-70')}>
                <span className="flex items-center gap-2 font-semibold">
                  <span className={cx('flex h-4 w-4 shrink-0 items-center justify-center rounded-full border-2', edits === k ? 'border-brand' : 'border-line-2')}>{edits === k && <span className="h-2 w-2 rounded-full bg-brand" />}</span>
                  {t(`sync.wb.edits.${k}`)}
                </span>
                <span className="mt-0.5 block ps-6 text-sm leading-relaxed text-muted">{t(`sync.wb.edits.${k}Hint`)}</span>
              </button>
            ))}
          </div>
        </div>
        <div>
          <h3 className="font-bold">{t('sync.wb.files')}</h3>
          <p className="text-sm text-muted">{path}</p>
          {files}
        </div>
      </div>

      {wb.list.length > 0 ? (
        <div className="mt-5">
          <h3 className="mb-2 font-bold">{t('sync.wb.list')}</h3>
          {phone ? (
            <ul className="divide-y divide-line">
              {wb.list.map(w => (
                <li key={w.key} className="py-3">
                  <bdi className="block break-words font-semibold">{w.name}</bdi>
                  <div className="mt-1"><Badge tone={WB_TONE[w.state]}>{t(`sync.wb.st.${w.state}`)}</Badge></div>
                  {wbErr(w.last_error) && w.state === 'error' && <div className="mt-0.5 text-sm text-danger">{wbErr(w.last_error)}</div>}
                  <dl className="mt-1 grid grid-cols-2 gap-x-4 gap-y-0.5 text-sm">
                    <dt className="text-muted">{t('sync.wb.written')}</dt><dd>{when(w.written_at)}</dd>
                    <dt className="text-muted">{t('sync.wb.read')}</dt><dd>{when(w.read_at)}</dd>
                    <dt className="text-muted">{t('sync.wb.by')}</dt><dd><bdi>{w.last_modified_by ?? '–'}</bdi></dd>
                    <dt className="text-muted">{t('sync.wb.pending')}</dt><dd>{pending(w)}</dd>
                  </dl>
                </li>))}
            </ul>
          ) : (
            <TableFrame label={t('frame.table', { name: t('sync.wb.list') })} className="rounded-lg border border-line">
              <table className="w-full min-w-[760px] text-[14.5px]">
                <thead className="bg-paper/70"><tr><Th>{t('sync.wb.file')}</Th><Th>{t('sync.wb.state')}</Th><Th>{t('sync.wb.written')}</Th><Th>{t('sync.wb.read')}</Th><Th>{t('sync.wb.by')}</Th><Th>{t('sync.wb.pending')}</Th></tr></thead>
                <tbody>
                  {wb.list.map(w => (
                    <tr key={w.key} className="border-t border-line">
                      <Td><bdi className="font-semibold">{w.name}</bdi></Td>
                      <Td><Badge tone={WB_TONE[w.state]}>{t(`sync.wb.st.${w.state}`)}</Badge>{wbErr(w.last_error) && w.state === 'error' && <div className="mt-1 text-sm text-danger">{wbErr(w.last_error)}</div>}</Td>
                      <Td>{when(w.written_at)}</Td><Td>{when(w.read_at)}</Td><Td><bdi>{w.last_modified_by ?? '–'}</bdi></Td><Td>{pending(w)}</Td>
                    </tr>))}
                </tbody>
              </table>
            </TableFrame>
          )}
        </div>
      ) : on && <p className="mt-4 text-[15px] text-muted">{t('sync.wb.none')}</p>}

      {s.can_edit && on && (
        <div className="mt-4 flex flex-col gap-2 border-t border-line pt-4 sm:flex-row sm:items-center">
          <Button variant="primary" className="max-sm:w-full" loading={busy === 'now'} disabled={running} onClick={now}><FileSpreadsheet size={16} />{t('sync.wb.now')}</Button>
          <span className="text-sm text-muted">{t('sync.wb.nowHint')}</span>
        </div>
      )}

      <Modal open={confirm} onClose={() => setConfirm(false)} title={t('sync.wb.confirmTitle')}
        footer={<><Button onClick={() => setConfirm(false)}>{t('common.cancel')}</Button>
          <Button variant="primary" loading={busy === 'flip'} onClick={async () => { await set({ write: true }, 'flip', t('sync.wb.saved', { state: t('sync.wb.on') })); setConfirm(false) }}>{t('sync.wb.confirmOk')}</Button></>}>
        <div className="space-y-3">
          <p className="text-[15px] leading-relaxed">{fill('sync.wb.confirmBody', { folder: path })}</p>
          {files}
          <Alert tone="warn">{t('sync.wb.privacy')}</Alert>
          <p className="text-sm text-muted">{t(edits === 'apply' ? 'sync.wb.edits.applyHint' : 'sync.wb.edits.reviewHint')}</p>
        </div>
      </Modal>
    </Card>
  )
}

export default function SyncPage() {
  const [s, setS] = useState<Status | null>(null)
  const [loadErr, setLoadErr] = useState(false)
  const [note, setNote] = useState<{ ok: boolean; text: string } | null>(null)
  const [asking, setAsking] = useState<'sync' | 'check' | null>(null)
  const phone = useMedia(PHONE)
  const load = useCallback(async () => {
    const { data, error } = await read(supabase.rpc('sync_status'))
    if (error || !data) { setLoadErr(true); return }
    setLoadErr(false); setS(data as Status)
  }, [])
  useEffect(() => { load() }, [load])
  // while a run works, the screen follows it
  useEffect(() => {
    if (!s?.running) return
    const id = window.setInterval(load, 4000)
    return () => window.clearInterval(id)
  }, [s?.running, load])

  async function ask(mode: 'sync' | 'check') {
    setAsking(mode); setNote(null)
    const { error } = await supabase.rpc(mode === 'sync' ? 'sync_request' : 'sync_check')
    setAsking(null)
    setNote(error ? { ok: false, text: tErr(error) } : { ok: true, text: t(mode === 'sync' ? 'sync.started' : 'sync.checkStarted') })
    load()
  }

  if (!s) return loadErr ? <Card className="p-5"><Alert>{t('sync.loadErr')}</Alert><Button className="mt-3" onClick={load}>{t('sync.retry')}</Button></Card> : <Spinner />
  const notSetUp = s.connection === 'not_configured' && (s.not_set_up_at != null || s.missing.length > 0)
  const unknown = s.connection === 'not_configured' && !notSetUp
  const Icon = s.connection === 'ok' ? RefreshCcw : s.connection === 'error' ? TriangleAlert : notSetUp ? CloudOff : PlugZap
  const checking = s.running?.mode === 'check'
  const steps: Step[] = (checking ? s.running?.steps : s.last_check) ?? [{ step: 'token', ok: null, code: null }, { step: 'site', ok: null, code: null }, { step: 'folder', ok: null, code: null }]
  const next: ReactNode = s.next_run_at && !s.running && s.settings.auto !== false ? (notSetUp ? t('sync.nextAfterSetup') : new Date(s.next_run_at).getTime() - Date.now() < 60_000 ? t('sync.nextSoon')
    : fill('sync.nextAbout', { time: <span className="num">{date(s.next_run_at) === date(new Date().toISOString()) ? hm(s.next_run_at) : when(s.next_run_at)}</span> })) : null
  return (
    <div>
      <PageHeader eyebrow={t('nav.group.system')} title={t('sync.title')} description={t('sync.desc')}
        actions={<><HelpButton className="hidden border border-line-2 bg-card text-text hover:border-text/40 lg:flex" />
          {s.can_edit && <>
            <Button onClick={() => ask('check')} loading={asking === 'check'} disabled={!!s.running}><PlugZap size={16} />{t('sync.check')}</Button>
            <Button variant="primary" onClick={() => ask('sync')} loading={asking === 'sync'} disabled={!!s.running}><FolderSync size={16} />{t('sync.now')}</Button>
          </>}</>} />
      {note && <div className="mb-4"><Alert tone={note.ok ? 'good' : 'bad'}>{note.text}</Alert></div>}

      <Card data-tour="sync-state" className={cx('p-5 sm:p-6', s.connection === 'error' ? 'border-danger/40 bg-danger-soft/30' : s.connection !== 'ok' && 'border-warn/40 bg-warn-soft/40')}>
        <div className="flex items-start gap-3">
          <div className={cx('flex h-11 w-11 shrink-0 items-center justify-center rounded-full', s.connection === 'ok' ? 'bg-good-soft text-good' : s.connection === 'error' ? 'bg-danger-soft text-danger' : 'bg-warn-soft text-warn')}><Icon size={21} /></div>
          <div className="min-w-0 flex-1">
            <h2 className="text-xl font-bold">{t(s.connection === 'ok' ? 'sync.on.title' : s.connection === 'error' ? 'sync.err.title' : notSetUp ? 'sync.off.title' : 'sync.unknown.title')}</h2>
            {s.connection === 'ok' && <p className="mt-1.5 max-w-3xl text-[15.5px] leading-relaxed">{t('sync.on.body', { n: s.settings.every_minutes })}</p>}
            {unknown && <p className="mt-1.5 max-w-3xl text-[15.5px] leading-relaxed">{t('sync.unknown.body')}</p>}
            {notSetUp && <>
              <p className="mt-1.5 max-w-3xl text-[15.5px] leading-relaxed">{t('sync.off.body')}</p>
              {s.missing.length > 0 && <div className="mt-3"><p className="font-semibold">{t('sync.off.missing')}</p>
                <ul className="mt-1 list-disc space-y-0.5 ps-5 text-[15px]">{s.missing.map(m => <li key={m}>{t(`sync.miss.${m}`)}</li>)}</ul></div>}
              <p className="mt-3 max-w-3xl text-[15px] leading-relaxed">{t('sync.off.todo')}</p>
            </>}
            {s.connection === 'error' && <div className="mt-1.5 max-w-3xl text-[15.5px] leading-relaxed">
              <p className="font-semibold">{errTitle(s.last_error_code)}{s.fail_streak > 1 && <span className="font-normal text-muted"> · {t('sync.err.times', { n: s.fail_streak })}</span>}</p>
              <p className="mt-1"><span className="font-semibold">{t('sync.err.todo')}</span> {errFix(s.last_error_code)}</p>
              {s.last_graph_code && <p className="mt-1 text-sm text-muted">{t('sync.err.code')} <bdi dir="ltr" className="font-mono">{s.last_graph_code}</bdi></p>}
            </div>}
            {s.running && <div className="mt-4 flex items-center gap-2 rounded-lg bg-card/70 px-3 py-2 text-[15px]" role="status">
              <RefreshCcw size={16} className="shrink-0 animate-spin text-brand" />
              <span>{checking ? t('sync.checking') : <><b>{t('sync.running.title')}.</b> {t('sync.running.body', { seen: num(s.running.files_seen), stored: num(s.running.files_uploaded) })}</>}</span>
            </div>}
            <dl className="mt-4 flex flex-wrap gap-x-10 gap-y-2 text-[15px]">
              <Fact label={t('sync.lastAuto')}><span className="num">{when(s.last_sync_at) || t('sync.never')}</span></Fact>
              {next && <Fact label={t('sync.nextRun')}>{next}</Fact>}
              <Fact label={t('sync.lastManual')}><span className="num">{when(s.last_manual_at) || t('sync.never')}</span></Fact>
            </dl>
          </div>
        </div>
      </Card>

      <AutoCard s={s} onSaved={load} />
      <WorkbooksCard s={s} onSaved={load} running={!!s.running} />

      <div className="mt-5 grid gap-5 lg:grid-cols-2">
        <Card data-tour="sync-check" className="p-5">
          <h2 className="text-lg font-bold">{t('sync.steps')}</h2>
          {!checking && !s.last_check ? <p className="mt-2 text-[15px] text-muted">{t('sync.noCheck')}</p> : <>
            <ul className="mt-1 divide-y divide-line">{steps.map(x => <StepRow key={x.step} s={x} folder={s.settings.folder} />)}</ul>
            {!checking && s.checked_at && <p className="mt-1 text-sm text-muted">{fill('sync.checkedAt', { when: <span className="num">{when(s.checked_at)}</span> })}</p>}
          </>}
        </Card>
        <Card data-tour="sync-read" className="p-5">
          <h2 className="text-lg font-bold">{t('sync.read.title')}</h2>
          <p className="mt-1.5 text-[15px] leading-relaxed text-muted">{t('sync.read.body', { n: s.settings.auto_read_per_day })}</p>
          <dl className="mt-3 flex flex-wrap gap-x-10 gap-y-2 text-[15px]">
            <Fact label={t('sync.read.today')}><span className="num">{num(s.read_today)} / {num(s.settings.auto_read_per_day)}</span></Fact>
            <Fact label={t('sync.read.waiting')}><span className={cx('num', s.read_waiting > 0 && 'text-warn')}>{num(s.read_waiting)}</span></Fact>
          </dl>
          <Link to="/documents" className="mt-4 inline-flex h-10 items-center gap-2 rounded-lg border border-line-2 bg-card px-4 text-sm font-semibold hover:border-text/40"><FileText size={16} />{t('sync.read.go')}</Link>
        </Card>
      </div>

      <Card data-tour="sync-runs" className="mt-5 p-5">
        <h2 className="mb-3 text-lg font-bold">{t('sync.runs')}</h2>
        {s.runs.length === 0 ? <p className="text-muted">{t('sync.noRuns')}</p> : phone ? (
          <ul className="divide-y divide-line">
            {s.runs.map(r => { const [label, tone, why] = result(r); return (
              <li key={r.id} className="py-3">
                <div className="flex items-center justify-between gap-2"><span className="num font-semibold">{when(r.started_at)}</span><Badge tone={tone}>{label}</Badge></div>
                <div className="mt-1 text-sm text-muted">{how(r)} · <span className="num">{duration(r.duration_ms)}</span></div>
                {why && <div className="mt-0.5 text-sm text-danger">{why}</div>}
                {r.mode === 'sync' && <div className="mt-0.5 text-sm">{fill('sync.counts', { n: <span className="num">{num(r.files_new)}</span>, c: <span className="num">{num(r.files_changed)}</span>,
                  r: <span className="num">{num(r.files_removed)}</span>, s: <span className="num">{num(r.files_uploaded)}</span> })}</div>}
                <Unread r={r} />
              </li>) })}
          </ul>
        ) : (
          <TableFrame label={t('frame.table', { name: t('sync.runs') })} className="rounded-lg border border-line">
            <table className="w-full min-w-[720px] text-[14.5px]">
              <thead className="bg-paper/70"><tr><Th>{t('sync.when')}</Th><Th>{t('sync.how')}</Th><Th>{t('sync.new')}</Th><Th>{t('sync.changed')}</Th><Th>{t('sync.removed')}</Th><Th>{t('sync.stored')}</Th><Th>{t('sync.dur')}</Th><Th>{t('sync.result')}</Th></tr></thead>
              <tbody>
                {s.runs.map(r => { const [label, tone, why] = result(r); const counts = r.mode === 'sync'; return (
                  <tr key={r.id} className="border-t border-line">
                    <Td><span className="num whitespace-nowrap">{when(r.started_at)}</span></Td><Td>{how(r)}</Td>
                    <Td><span className="num">{counts ? num(r.files_new) : '–'}</span></Td><Td><span className="num">{counts ? num(r.files_changed) : '–'}</span></Td>
                    <Td><span className="num">{counts ? num(r.files_removed) : '–'}</span></Td><Td><span className="num">{counts ? num(r.files_uploaded) : '–'}</span></Td>
                    <Td><span className="num whitespace-nowrap">{duration(r.duration_ms)}</span></Td>
                    <Td><Badge tone={tone}>{label}</Badge>{why && <div className="mt-1 text-sm text-danger">{why}</div>}<Unread r={r} /></Td>
                  </tr>) })}
              </tbody>
            </table>
          </TableFrame>
        )}
      </Card>

      <div className="mt-5 grid gap-5 lg:grid-cols-3">
        <div className="lg:col-span-2"><SettingsCard key={JSON.stringify(s.settings)} s={s} onSaved={load} /></div>
        <Card data-tour="sync-manual" className="p-5">
          <h2 className="text-lg font-bold">{t('sync.manual.title')}</h2>
          <p className="mt-1.5 text-[15px] leading-relaxed text-muted">{t('sync.manual.body')}</p>
          <Link to="/files" className="mt-4 inline-flex h-10 items-center rounded-lg border border-line-2 bg-card px-4 text-sm font-semibold hover:border-text/40">{t('sync.toFiles')}</Link>
        </Card>
      </div>
    </div>
  )
}
