// The reading of the contract files on the documents screen: where the files stand, what it cost, and (for an admin)
// counting, reading and stopping. Per file: its state and a short summary of what was read.
import { useState, type ReactNode } from 'react'
import { ScanText } from 'lucide-react'
import { supabase } from '../lib/supabase'
import { Alert, Badge, Button, Card, Modal, cx } from './ui'
import { HelpButton } from '../layouts/AppShell'
import { docKind, dollars, fill, readError, retrying, type Facts, type PayLine, type QueueRow, type RunState } from '../lib/review'
import { date, money, num, t, tErr, type Key } from '../i18n'

const N = (n: unknown) => <span className="num">{String(n ?? 0)}</span>
const D = (micro: number | null | undefined) => <bdi dir="ltr" className="num whitespace-nowrap font-semibold">{dollars(micro)}</bdi>

export function ReadingPanel({ state, admin, onChanged }: { state: RunState; admin: boolean; onChanged: () => Promise<void> }) {
  const [busy, setBusy] = useState<'count' | 'read' | 'stop' | null>(null)
  const [confirm, setConfirm] = useState(false)
  const [msg, setMsg] = useState<{ tone: 'good' | 'bad'; text: string } | null>(null)
  const c = state.counts ?? {}
  const queued = c.queued ?? 0
  // a read run takes the files waiting and the ones that failed
  const todo = queued + (c.failed ?? 0)
  const run = state.active
  async function request(mode: 'count' | 'read') {
    setMsg(null); setBusy(mode)
    const { data, error } = await supabase.rpc('doc_run_request', { p_mode: mode, p_parallel: 2 })
    setBusy(null); setConfirm(false)
    if (error) return setMsg({ tone: 'bad', text: tErr(error) })
    setMsg({ tone: 'good', text: t('read.started', { n: (data as { files_total?: number } | null)?.files_total ?? 0 }) })
    await onChanged()
  }
  async function stop() {
    if (!run) return
    setMsg(null); setBusy('stop')
    const { error } = await supabase.rpc('doc_run_stop', { p_run: run.id })
    setBusy(null)
    if (error) return setMsg({ tone: 'bad', text: tErr(error) })
    setMsg({ tone: 'good', text: t('read.stopped') })
    await onChanged()
  }
  const tiles: [Key, number, boolean][] = [['read.done', c.done ?? 0, false], ['read.queued', queued, false], ['read.reading', c.reading ?? 0, false], ['read.failed', c.failed ?? 0, (c.failed ?? 0) > 0]]
  const last = !run && state.last?.finished_at ? fill(state.last.status === 'stopped' ? 'read.lastStopped' : 'read.last', { date: N(date(state.last.finished_at)) }) : null
  return (
    <Card data-tour="doc-reading" className="mb-5 p-5">
      <div className="flex items-start justify-between gap-3">
        <div className="min-w-0">
          <h2 className="flex items-center gap-2 text-lg font-bold"><ScanText size={18} className="shrink-0 text-muted" />{t('read.title')}</h2>
          <p className="mt-1 max-w-3xl text-sm text-muted">{t('read.desc')}</p>
        </div>
        <HelpButton tour="doc-reading" className="-mt-1 shrink-0 border border-line-2 bg-card text-text hover:border-text/40" />
      </div>
      <div className="mt-4 grid grid-cols-2 gap-2 sm:grid-cols-4">
        {tiles.map(([k, n, bad]) => (
          <div key={k} className="rounded-lg bg-paper px-3 py-2">
            <div className="text-xs font-semibold text-muted">{t(k)}</div>
            <div className={cx('num font-display text-2xl font-semibold', bad && 'text-danger')}>{n}</div>
          </div>
        ))}
      </div>
      <div className="mt-3 space-y-1 text-[15px]">
        <p>{fill('read.cost', { cost: D(state.cost_micro) })}</p>
        {queued > 0 && (state.est_input_tokens > 0
          ? <p>{fill('read.est', { cost: D(state.est_cost_micro) })} <span className="text-sm text-muted">{fill('read.estHint', { n: <span className="num">{num(state.est_input_tokens)}</span> })}</span></p>
          : <p className="text-sm text-muted">{t('read.estUnknown')}</p>)}
        {run && <p className="font-semibold text-info">{fill(run.mode === 'count' ? 'read.active.count' : 'read.active.read', { reading: N(run.reading), queued: N(run.queued) })} <span className="text-sm font-normal text-muted">{t('read.refresh')}</span></p>}
        {last && <p className="text-sm text-muted">{last}{state.last?.stop_reason && state.last.stop_reason !== 'manual' && <> {readError(state.last.stop_reason)}</>}</p>}
      </div>
      {msg && <div className="mt-3"><Alert tone={msg.tone}>{msg.text}</Alert></div>}
      {admin && (
        <div data-tour="doc-reading-actions" className="mt-4 flex flex-wrap gap-2 border-t border-line pt-4">
          {run ? <Button variant="danger" loading={busy === 'stop'} onClick={stop}>{t('read.stop')}</Button> : <>
            <Button loading={busy === 'count'} disabled={queued === 0} onClick={() => request('count')}>{t('read.count')}</Button>
            <Button variant="primary" disabled={todo === 0} onClick={() => setConfirm(true)}>{t('read.read')}</Button>
          </>}
        </div>
      )}
      {confirm && (
        <Modal open onClose={() => setConfirm(false)} title={t('read.confirmTitle')}
          footer={<><Button onClick={() => setConfirm(false)}>{t('common.cancel')}</Button><Button variant="primary" loading={busy === 'read'} onClick={() => request('read')}>{t('read.go')}</Button></>}>
          <div className="space-y-3 text-[15px] leading-relaxed">
            <p>{fill('read.confirm', { n: N(todo) })}</p>
            {state.est_input_tokens > 0 ? <p className="font-semibold">{fill('read.confirmCost', { cost: D(state.est_cost_micro) })}</p> : <Alert tone="warn">{t('read.confirmUnknown')}</Alert>}
          </div>
        </Modal>
      )}
    </Card>
  )
}

const yn = (v: boolean | null | undefined) => v === true ? t('common.yes') : v === false ? t('common.no') : t('read.unknown')
const nisWhole = (v: number | null | undefined) => v == null ? null : <bdi className="num whitespace-nowrap">{money(v * 100)}</bdi>
function payLine(p: PayLine, i: number) {
  // the reader writes whole shekels; money() takes agorot
  const parts: ReactNode[] = []
  if (p.monthly != null) parts.push(fill('read.pay.monthly', { v: nisWhole(p.monthly) }))
  if (p.months != null) parts.push(fill('read.pay.months', { v: <span className="num">{p.months}</span> }))
  if (p.total != null) parts.push(fill('read.pay.total', { v: nisWhole(p.total) }))
  return (
    <li key={i}>
      {p.season && <span className="num font-semibold">{p.season}</span>}
      {p.kind && p.kind !== 'salary' && <span className="text-muted"> ({t(`read.pay.kind.${p.kind}` as Key)})</span>}
      {p.season || (p.kind && p.kind !== 'salary') ? ': ' : ''}
      {parts.map((x, j) => <span key={j}>{j > 0 && ' · '}<span className="whitespace-nowrap">{x}</span></span>)}
    </li>
  )
}
function Row({ label, children }: { label: string; children: ReactNode }) {
  return <div className="flex items-baseline justify-between gap-4 border-b border-line py-1.5 last:border-0"><dt className="shrink-0 text-sm text-muted">{label}</dt><dd className="min-w-0 text-end text-sm font-semibold">{children}</dd></div>
}
function Summary({ f, decides }: { f: Facts; decides: boolean }) {
  const s = f.signatures ?? {}
  const pay = (f.pay ?? []).filter(p => p.monthly != null || p.months != null || p.total != null)
  return (
    <dl className="mt-2 rounded-lg border border-line bg-paper/50 px-3 py-1">
      <Row label={t('read.f.kind')}>{docKind(f.doc_kind)}{f.is_minor === true && <span className="font-normal text-muted"> · {t('read.minor')}</span>}</Row>
      <Row label={t('read.f.signed')}>
        <span className="flex flex-wrap justify-end gap-x-3 gap-y-0.5">
          {([['read.sig.player', s.player], ['read.sig.parents', s.parents], ['read.sig.club', s.club], ['read.sig.budget', s.budget_control]] as [Key, boolean | null | undefined][]).map(([k, v]) => (
            <span key={k} className="whitespace-nowrap">{t(k)}: <span className={cx(v === false && 'text-danger')}>{yn(v)}</span></span>
          ))}
        </span>
      </Row>
      <Row label={t('read.f.pay')}>{pay.length ? <ul className="space-y-0.5">{pay.map(payLine)}</ul> : <span className="font-normal text-muted">{t('read.noPay')}</span>}</Row>
      <Row label={t('read.f.start')}><span className="num">{date(f.starts_on) || '–'}</span></Row>
      <Row label={t('read.f.end')}><span className="num">{date(f.ends_on) || '–'}</span></Row>
      <Row label={t('read.f.decides')}><span className={decides ? 'text-good' : 'text-warn'}>{t(decides ? 'read.decides.yes' : 'read.decides.no')}</span></Row>
    </dl>
  )
}

/** One file's reading: its state, pages and cost, the error of a failed one, and what was read from a read one. */
export function FileReading({ r, admin = false, onChanged }: { r: QueueRow; admin?: boolean; onChanged?: () => Promise<void> }) {
  const wait = retrying(r)
  const [busy, setBusy] = useState(false)
  const [err, setErr] = useState<string | null>(null)
  // a file whose reading failed three times (paid each time) is read again only when a person asks
  async function retry() {
    setBusy(true); setErr(null)
    const { error } = await supabase.rpc('doc_read_retry', { p_file: r.file_id })
    setBusy(false)
    if (error) setErr(tErr(error)); else await onChanged?.()
  }
  const st: [Key, 'good' | 'info' | 'warn' | 'bad' | 'neutral'] = r.status === 'done' ? ['read.st.done', 'good'] : r.status === 'failed' ? ['read.st.failed', 'bad']
    : r.status === 'held' ? ['read.st.held', 'warn']
    : r.status === 'reading' ? ['read.st.reading', 'info'] : wait ? ['read.st.retry', 'warn'] : ['read.st.queued', 'neutral']
  return (
    <div className="mt-1">
      <div className="flex flex-wrap items-center gap-x-3 gap-y-1 text-sm text-muted">
        <Badge tone={st[1]}>{t(st[0])}</Badge>
        {r.pages != null && <span>{fill('read.pages', { n: N(r.pages) })}</span>}
        {r.status === 'done' && r.cost_micro != null && <bdi dir="ltr" className="num">{dollars(r.cost_micro)}</bdi>}
      </div>
      {r.status === 'failed' && <p className="mt-1 text-sm text-danger">{readError(r.error)}</p>}
      {r.status === 'held' && (
        <div className="mt-1 text-sm">
          <p className="text-danger">{readError(r.error)}</p>
          <p className="mt-0.5 text-muted">{t('read.held')}</p>
          {admin && <Button size="sm" className="mt-1.5" loading={busy} onClick={retry}>{t('read.retryOne')}</Button>}
          {err && <p className="mt-1 text-danger">{err}</p>}
        </div>
      )}
      {r.status === 'done' && r.facts && (
        <details className="mt-1">
          <summary className="cursor-pointer py-1 text-sm font-semibold text-brand">{t('read.what')}</summary>
          <Summary f={r.facts} decides={r.binding === true} />
        </details>
      )}
    </div>
  )
}
