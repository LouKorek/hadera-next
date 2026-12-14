import { useCallback, useEffect, useMemo, useRef, useState, type FormEvent, type KeyboardEvent } from 'react'
import { useSearchParams } from 'react-router-dom'
import { Bot, Check, Copy, Loader2, MessageSquarePlus, Pencil, Send, Sparkles, Square } from 'lucide-react'
import { supabase } from '../lib/supabase'
import { isAdmin, useAuth } from '../lib/auth'
import { Alert, Button, Card, DeleteButton, Empty, Input, PageHeader, Segmented, Select, Spinner, Stat, Td, Textarea, Th, cx } from '../components/ui'
import { TableFrame } from '../components/frame'
import { HelpButton } from '../layouts/AppShell'
import { BlockView } from '../components/AssistantBlocks'
import { ask, failText, plainAnswer, renderAnswer, usd, type Message, type Step, type Thread, type UsageSummary } from '../lib/assistant'
import { relTime } from '../lib/notify'
import { monthFull } from '../lib/review'
import { num, t, tErr, type Key } from '../i18n'

type Tab = 'chat' | 'usage'

/** Questions to start from, only of what this person may see. */
function useSuggestions(): Key[] {
  const { can } = useAuth()
  return useMemo(() => {
    const out: Key[] = []
    if (can('contracts')) out.push('ai.q.commitment', 'ai.q.ending')
    if (can('payments')) out.push('ai.q.underpaid')
    if (can('review')) out.push('ai.q.review')
    if (can('players')) out.push('ai.q.squads')
    out.push('ai.q.howPay', 'ai.q.howReview')
    return out.slice(0, 6)
  }, [can])
}

// ───────── one message ─────────
function Answer({ m }: { m: Message }) {
  const [copied, setCopied] = useState(false)
  async function copy() {
    try { await navigator.clipboard.writeText(plainAnswer(m.text)); setCopied(true); window.setTimeout(() => setCopied(false), 1800) } catch { /* the browser refused */ }
  }
  return (
    <div className="min-w-0 space-y-4">
      {m.text && <div className="space-y-2 text-[15.5px] leading-relaxed">{renderAnswer(m.text)}</div>}
      {(m.blocks ?? []).map((b, i) => <BlockView key={i} b={b} />)}
      {m.error && <Alert tone={m.error === 'stopped' ? 'info' : 'bad'}>{failText(m.error)}</Alert>}
      {m.text && (
        <div className="flex items-center gap-2">
          <Button variant="ghost" size="sm" className="tap-auto h-10 sm:h-8" onClick={copy}>{copied ? <Check size={15} /> : <Copy size={15} />}{t(copied ? 'common.copied' : 'ai.copy')}</Button>
        </div>
      )}
    </div>
  )
}

function Bubble({ m }: { m: Message }) {
  if (m.role === 'user') {
    return <div className="ms-auto w-fit max-w-[85%] whitespace-pre-wrap break-words rounded-2xl rounded-ee-sm bg-ink px-4 py-2.5 text-[15px] text-white">{m.text}</div>
  }
  return (
    <div className="flex gap-3">
      <span className="mt-0.5 flex h-8 w-8 shrink-0 items-center justify-center rounded-full bg-brand-soft text-brand-dark" aria-hidden><Bot size={17} /></span>
      <Answer m={m} />
    </div>
  )
}

const STEP_KEY: Record<Step, Key> = { think: 'ai.step.think', query: 'ai.step.query', show: 'ai.step.show', write: 'ai.step.write' }

// ───────── the threads ─────────
function ThreadList({ threads, current, onPick, onNew, onRename, onDelete }: {
  threads: Thread[]; current: string | null; onPick: (id: string) => void; onNew: () => void
  onRename: (id: string, title: string) => Promise<void>; onDelete: (id: string) => Promise<void>
}) {
  const [editing, setEditing] = useState<string | null>(null)
  const [title, setTitle] = useState('')
  return (
    <Card data-tour="ai-threads" className="overflow-hidden">
      <div className="border-b border-line p-3"><Button variant="primary" className="w-full" onClick={onNew}><MessageSquarePlus size={16} />{t('ai.new')}</Button></div>
      {threads.length === 0 ? <p className="px-4 py-5 text-sm text-muted">{t('ai.threadsEmpty')}</p> : (
        <ul className="scroll-thin max-h-[60vh] divide-y divide-line overflow-y-auto">
          {threads.map(th => (
            <li key={th.id} className={cx(th.id === current && 'bg-paper')}>
              {editing === th.id ? (
                <form className="flex items-center gap-2 p-2" onSubmit={async e => { e.preventDefault(); await onRename(th.id, title); setEditing(null) }}>
                  <Input value={title} onChange={e => setTitle(e.target.value)} maxLength={120} autoFocus aria-label={t('ai.rename')} />
                  <Button type="submit" size="sm" variant="dark">{t('common.save')}</Button>
                </form>
              ) : (
                <>
                  <button type="button" onClick={() => onPick(th.id)} className="tap-row block w-full px-4 py-2.5 text-start hover:bg-paper">
                    <span className={cx('line-clamp-2 text-[14.5px]', th.id === current ? 'font-bold' : 'font-semibold')}>{th.title || t('ai.untitled')}</span>
                    <span className="mt-0.5 block text-xs text-muted">{relTime(th.updated_at)}</span>
                  </button>
                  {th.id === current && (
                    <div className="flex items-center gap-1 px-2 pb-2">
                      <Button variant="ghost" size="sm" onClick={() => { setTitle(th.title); setEditing(th.id) }}><Pencil size={14} />{t('ai.rename')}</Button>
                      <DeleteButton onConfirm={() => onDelete(th.id)} />
                    </div>
                  )}
                </>
              )}
            </li>
          ))}
        </ul>
      )}
    </Card>
  )
}

// ───────── the conversation ─────────
function ChatTab() {
  const [params, setParams] = useSearchParams()
  const current = params.get('thread')
  const suggestions = useSuggestions()
  const [threads, setThreads] = useState<Thread[] | null>(null)
  const [msgs, setMsgs] = useState<Message[] | null>(null)
  const [err, setErr] = useState<string | null>(null)
  const [q, setQ] = useState('')
  const [busy, setBusy] = useState<{ step: Step; question: string } | null>(null)
  const stop = useRef<AbortController | null>(null)
  const end = useRef<HTMLDivElement>(null)
  const box = useRef<HTMLFormElement>(null)
  // a phone's keyboard takes the lower part of the screen: the box that is being typed in comes back into view
  useEffect(() => {
    const vv = window.visualViewport
    if (!vv) return
    const keep = () => {
      const f = box.current
      if (!f || !f.contains(document.activeElement)) return
      const over = f.getBoundingClientRect().bottom - (vv.offsetTop + vv.height)
      if (over > 1) window.scrollBy({ top: over, behavior: 'instant' })
    }
    vv.addEventListener('resize', keep)
    return () => vv.removeEventListener('resize', keep)
  }, [])

  const loadThreads = useCallback(async () => {
    const { data, error } = await supabase.from('assistant_threads').select('id, title, created_at, updated_at').order('updated_at', { ascending: false }).limit(100)
    if (error) setErr(tErr(error))
    setThreads((data as Thread[]) ?? [])
  }, [])
  useEffect(() => { loadThreads() }, [loadThreads])
  useEffect(() => {
    if (busy) return
    if (!current) { setMsgs([]); return }
    setMsgs(null)
    supabase.from('assistant_messages').select('id, thread_id, role, text, blocks, error, cost_micro, created_at').eq('thread_id', current).order('created_at')
      .then(({ data, error }) => { if (error) setErr(tErr(error)); setMsgs((data as Message[]) ?? []) })
  // a thread that a question just made is already on the screen: it is not loaded again while the answer comes
  // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [current])
  useEffect(() => { if (busy || (msgs && msgs.length)) end.current?.scrollIntoView({ block: 'end', behavior: 'smooth' }) }, [msgs, busy])

  const pick = (id: string | null) => setParams(id ? { thread: id } : {}, { replace: false })
  async function send(text: string) {
    const question = text.trim()
    if (!question || busy) return
    setErr(null); setQ('')
    const mine: Message = { id: `q${Date.now()}`, role: 'user', text: question, blocks: [], error: null, created_at: new Date().toISOString() }
    setMsgs(m => [...(m ?? []), mine])
    setBusy({ step: 'think', question })
    const ctrl = new AbortController(); stop.current = ctrl
    let thread = current
    try {
      await ask(current, question, e => {
        if (e.t === 'start' && e.thread_id !== thread) { thread = e.thread_id; setParams({ thread: e.thread_id }, { replace: true }) }
        else if (e.t === 'step') setBusy(b => (b ? { ...b, step: e.step } : b))
        else if (e.t === 'done') setMsgs(m => [...(m ?? []), { ...e.message, id: e.message.id ?? `a${Date.now()}` }])
      }, ctrl.signal)
    } catch (e) {
      const m = e instanceof Error ? e.message : ''
      if (ctrl.signal.aborted) setMsgs(x => [...(x ?? []), { id: `s${Date.now()}`, role: 'assistant', text: '', blocks: [], error: 'stopped', created_at: new Date().toISOString() }])
      else setErr(m.startsWith('err.') ? tErr(m) : t('ai.err.failed'))
    } finally {
      setBusy(null); stop.current = null
      loadThreads()
    }
  }
  function submit(e: FormEvent) { e.preventDefault(); send(q) }
  function onKey(e: KeyboardEvent<HTMLTextAreaElement>) { if (e.key === 'Enter' && !e.shiftKey && !e.nativeEvent.isComposing) { e.preventDefault(); send(q) } }
  async function rename(id: string, title: string) {
    const { error } = await supabase.rpc('assistant_thread_rename', { p_id: id, p_title: title })
    if (error) setErr(tErr(error)); await loadThreads()
  }
  async function remove(id: string) {
    const { error } = await supabase.rpc('assistant_thread_delete', { p_id: id })
    if (error) { setErr(tErr(error)); return }
    if (id === current) pick(null)
    await loadThreads()
  }

  const empty = msgs !== null && msgs.length === 0 && !busy
  return (
    <div className="grid gap-5 lg:grid-cols-[17rem_minmax(0,1fr)] lg:items-start">
      <div className="hidden lg:block">
        {threads ? <ThreadList threads={threads} current={current} onPick={pick} onNew={() => pick(null)} onRename={rename} onDelete={remove} /> : <Spinner />}
      </div>
      <div className="min-w-0">
        {/* on a phone and a tablet the threads are a list to choose from, above the conversation */}
        <div className="mb-4 flex gap-2 lg:hidden">
          <Select value={current ?? ''} onChange={e => pick(e.target.value || null)} aria-label={t('ai.threads')} className="min-w-0 flex-1">
            <option value="">{t('ai.newShort')}</option>
            {(threads ?? []).map(th => <option key={th.id} value={th.id}>{th.title || t('ai.untitled')}</option>)}
          </Select>
          <Button variant="primary" onClick={() => pick(null)} aria-label={t('ai.new')}><MessageSquarePlus size={16} /><span className="max-sm:sr-only">{t('ai.newShort')}</span></Button>
        </div>
        <p data-tour="ai-readonly" className="mb-4 flex items-start gap-2 rounded-lg border border-info/25 bg-info-soft px-3 py-2 text-sm text-info"><Sparkles size={16} className="mt-0.5 shrink-0" />{t('ai.readonly')}</p>
        {err && <div className="mb-3"><Alert>{err}</Alert></div>}
        {msgs === null ? <Spinner /> : (
          <div className="space-y-6">
            {empty && (
              <Card data-tour="ai-suggest" className="p-5">
                <Empty icon={<Bot size={20} />} title={t('ai.emptyTitle')}>{t('ai.emptyHint')}</Empty>
                <div className="-mt-6 grid gap-2 sm:grid-cols-2">
                  {suggestions.map(k => (
                    <button key={k} type="button" onClick={() => send(t(k))}
                      className="tap-row rounded-lg border border-line-2 bg-card px-3.5 py-2.5 text-start text-[14.5px] font-semibold hover:border-text/40">{t(k)}</button>
                  ))}
                </div>
              </Card>
            )}
            {msgs.map(m => <Bubble key={m.id} m={m} />)}
            {busy && (
              <div className="flex items-center gap-3 text-[15px] text-muted" role="status" aria-live="polite">
                <span className="flex h-8 w-8 shrink-0 items-center justify-center rounded-full bg-brand-soft text-brand-dark"><Loader2 size={17} className="animate-spin" /></span>
                {t(STEP_KEY[busy.step])}
              </div>
            )}
            {/* the end of the thread stops above the question box, which stays at the bottom */}
            <div ref={end} className="scroll-mb-36" />
          </div>
        )}
        <form ref={box} data-tour="ai-input" onSubmit={submit} className="sticky bottom-0 z-10 mt-6 -mx-1 bg-paper px-1 pb-[max(.5rem,var(--safe-bottom))] pt-2">
          <div className="flex items-end gap-2 rounded-xl border border-line-2 bg-card p-2 focus-within:border-ink">
            <Textarea value={q} onChange={e => setQ(e.target.value)} onKeyDown={onKey} rows={2} maxLength={2000} placeholder={t('ai.placeholder')} aria-label={t('ai.placeholder')}
              className="min-h-11 resize-none border-0 focus:ring-0" disabled={!!busy} />
            {busy
              ? <Button type="button" variant="secondary" className="h-11 shrink-0" onClick={() => stop.current?.abort()}><Square size={15} />{t('ai.stop')}</Button>
              : <Button type="submit" variant="primary" className="h-11 shrink-0" disabled={!q.trim()} aria-label={t('ai.send')}><Send size={16} className="rtl:-scale-x-100" /><span className="max-sm:sr-only">{t('ai.send')}</span></Button>}
          </div>
          <p className="mt-1 px-1 text-xs text-muted">{t('ai.inputHint')}</p>
        </form>
      </div>
    </div>
  )
}

// ───────── AI usage (owner and admin) ─────────
function DayBars({ days, month }: { days: UsageSummary['by_day']; month: string }) {
  const n = new Date(Number(month.slice(0, 4)), Number(month.slice(5, 7)), 0).getDate()
  const by = new Map(days.map(d => [Number(d.day.slice(8, 10)), d]))
  const max = Math.max(1, ...days.map(d => d.doc + d.assistant))
  const W = n * 10, H = 120
  return (
    // time runs left to right on every screen
    <div dir="ltr">
      <svg viewBox={`0 0 ${W} ${H}`} preserveAspectRatio="none" className="h-32 w-full" role="img" aria-label={t('ai.u.byDay')}>
        {Array.from({ length: n }, (_, i) => {
          const d = by.get(i + 1)
          const hd = d ? (d.doc / max) * (H - 4) : 0, ha = d ? (d.assistant / max) * (H - 4) : 0
          return (
            <g key={i}>
              {hd > 0 && <rect x={i * 10 + 1.5} width="7" y={H - hd} height={hd} className="fill-text/40" />}
              {ha > 0 && <rect x={i * 10 + 1.5} width="7" y={H - hd - ha} height={ha} className="fill-brand" />}
            </g>
          )
        })}
      </svg>
      <div className="mt-1 flex justify-between text-[12.5px] text-muted"><span className="num">1</span><span className="num">{Math.ceil(n / 2)}</span><span className="num">{n}</span></div>
    </div>
  )
}

function UsageTab() {
  const [month, setMonth] = useState<string | null>(null)
  const [s, setS] = useState<UsageSummary | null>(null)
  const [months, setMonths] = useState<string[]>([])
  const [err, setErr] = useState<string | null>(null)
  const [target, setTarget] = useState('')
  const [saving, setSaving] = useState(false)
  const [saved, setSaved] = useState(false)
  const load = useCallback(async () => {
    const { data, error } = await supabase.rpc('ai_usage_summary', { p_month: month })
    if (error) { setErr(tErr(error)); setS(null); return }
    const x = data as UsageSummary
    setErr(null); setS(x); setTarget(String(x.target_usd))
    setMonths(ms => [...new Set([...ms, x.month, ...x.months.map(m => m.month)])].sort().reverse())
  }, [month])
  useEffect(() => { load() }, [load])
  async function saveTarget(e: FormEvent) {
    e.preventDefault()
    const v = Number(target.replace(',', '.'))
    if (!Number.isFinite(v) || v < 0) { setErr(t('err.ai_budget_invalid')); return }
    setSaving(true); setSaved(false)
    const { error } = await supabase.rpc('ai_budget_set', { p_usd: v })
    setSaving(false)
    if (error) { setErr(tErr(error)); return }
    setSaved(true); load()
  }
  if (!s) return err ? <Alert>{err}</Alert> : <Spinner />
  const pct = s.percent ?? 0
  const tone = pct >= 100 ? 'bg-danger' : pct >= 80 ? 'bg-warn' : 'bg-good'
  const kinds: { k: 'doc' | 'assistant'; cls: string }[] = [{ k: 'doc', cls: 'bg-text/40' }, { k: 'assistant', cls: 'bg-brand' }]
  const maxKind = Math.max(s.by_kind.doc, s.by_kind.assistant, 1)
  return (
    <div className="space-y-5">
      <div className="flex flex-col gap-2 sm:flex-row sm:items-center">
        <Select value={s.month} onChange={e => setMonth(e.target.value)} className="sm:w-56" aria-label={t('ai.u.month')}>
          {months.map(m => <option key={m} value={m}>{monthFull(m)}</option>)}
        </Select>
        <p className="text-sm text-muted sm:ms-auto">{t('ai.u.targetNote')}</p>
      </div>
      {err && <Alert>{err}</Alert>}
      <div data-tour="ai-usage-stats" className="grid grid-cols-2 gap-3 lg:grid-cols-4">
        <Stat accent={pct >= 100} label={t('ai.u.total')} value={<bdi className="num whitespace-nowrap text-[24px] sm:text-[32px]">{usd(s.total_micro)}</bdi>} sub={<>{t('ai.u.ofTarget')} <bdi className="num">{usd(s.target_usd * 1_000_000)}</bdi></>} />
        <Stat label={t('ai.u.percent')} value={<span className="num">{num(Math.round(pct))}%</span>} />
        <Stat label={t('ai.u.questions')} value={<span className="num">{num(s.questions)}</span>} />
        <Stat label={t('ai.u.calls')} value={<span className="num">{num(s.calls)}</span>} />
      </div>
      <Card data-tour="ai-usage-target" className="p-5">
        <h2 className="text-lg font-bold">{t('ai.u.vsTarget')}</h2>
        <div className="mt-3 h-4 overflow-hidden rounded-full bg-black/5" aria-hidden><div className={cx('h-full rounded-e-full', tone)} style={{ width: `${Math.min(100, Math.max(pct > 0 ? 1.5 : 0, pct))}%` }} /></div>
        <p className="mt-2 text-sm text-muted">{pct >= 100 ? t('ai.u.over') : pct >= 80 ? t('ai.u.near') : t('ai.u.under')}</p>
        <form onSubmit={saveTarget} className="mt-4 flex flex-wrap items-end gap-2 border-t border-line pt-4">
          <label className="block">
            <span className="mb-1.5 block text-[13px] font-semibold">{t('ai.u.target')}</span>
            <div className="flex items-center gap-2"><span className="num text-muted">$</span>
              <Input type="number" inputMode="decimal" min={0} step="1" dir="ltr" value={target} onChange={e => { setTarget(e.target.value); setSaved(false) }} className="w-32" /></div>
          </label>
          <Button type="submit" variant="dark" loading={saving}>{t('common.save')}</Button>
          {saved && <span className="text-sm font-semibold text-good">{t('ai.u.saved')}</span>}
        </form>
      </Card>
      {s.calls === 0 ? <Card><Empty icon={<Sparkles size={20} />} title={t('ai.u.empty')}>{t('ai.u.emptyHint')}</Empty></Card> : (
        <div className="grid gap-5 xl:grid-cols-2">
          <Card className="p-5">
            <h2 className="text-lg font-bold">{t('ai.u.byKind')}</h2>
            <ul className="mt-4 space-y-3">
              {kinds.map(({ k, cls }) => (
                <li key={k} className="grid grid-cols-[minmax(0,8.5rem)_minmax(0,1fr)] items-center gap-3">
                  <span className="text-[14px] font-semibold">{t(`ai.u.kind.${k}`)}</span>
                  <div className="flex min-w-0 items-center gap-2">
                    <div className="h-3.5 min-w-0 flex-1" aria-hidden><div className={cx('h-full rounded-e-full', cls)} style={{ width: `${(s.by_kind[k] / maxKind) * 100}%` }} /></div>
                    <bdi className="num shrink-0 text-[13px] font-semibold">{usd(s.by_kind[k])}</bdi>
                  </div>
                </li>
              ))}
            </ul>
          </Card>
          <Card data-tour="ai-usage-days" className="p-5">
            <h2 className="text-lg font-bold">{t('ai.u.byDay')}</h2>
            <div className="mb-2 mt-1 flex flex-wrap gap-x-4 gap-y-1 text-sm text-muted">
              <span className="inline-flex items-center gap-1.5"><span className="h-3 w-5 rounded-sm bg-text/40" />{t('ai.u.kind.doc')}</span>
              <span className="inline-flex items-center gap-1.5"><span className="h-3 w-5 rounded-sm bg-brand" />{t('ai.u.kind.assistant')}</span>
            </div>
            <DayBars days={s.by_day} month={s.month} />
          </Card>
          <Card className="self-start">
            <h2 className="px-5 pb-2 pt-5 text-lg font-bold">{t('ai.u.byUser')}</h2>
            {s.by_user.length === 0 ? <p className="px-5 pb-5 text-sm text-muted">{t('ai.u.noUsers')}</p> : (
              <TableFrame label={t('frame.table', { name: t('ai.u.byUser') })}>
                <table className="w-full text-[14.5px]">
                  <thead><tr className="border-y border-line-2 bg-paper/70"><Th>{t('ai.u.user')}</Th><Th>{t('ai.u.calls')}</Th><Th>{t('ai.u.cost')}</Th></tr></thead>
                  <tbody>{s.by_user.map(u => (
                    <tr key={u.user_id} className="border-b border-line last:border-0"><Td className="font-semibold"><bdi>{u.name ?? '–'}</bdi></Td><Td><span className="num">{num(u.calls)}</span></Td><Td><bdi className="num whitespace-nowrap">{usd(u.micro)}</bdi></Td></tr>
                  ))}</tbody>
                </table>
              </TableFrame>
            )}
          </Card>
          <Card className="self-start">
            <h2 className="px-5 pb-2 pt-5 text-lg font-bold">{t('ai.u.months')}</h2>
            <TableFrame label={t('frame.table', { name: t('ai.u.months') })}>
              <table className="w-full text-[14.5px]">
                <thead><tr className="border-y border-line-2 bg-paper/70"><Th>{t('ai.u.month')}</Th><Th>{t('ai.u.cost')}</Th></tr></thead>
                <tbody>{s.months.map(m => (
                  <tr key={m.month} className="border-b border-line last:border-0"><Td className="whitespace-nowrap font-semibold">{monthFull(m.month)}</Td><Td><bdi className="num whitespace-nowrap">{usd(m.total_micro)}</bdi></Td></tr>
                ))}</tbody>
              </table>
            </TableFrame>
            <p className="border-t border-line px-5 py-3 text-[13px] text-muted">{t('ai.u.since')}</p>
          </Card>
        </div>
      )}
    </div>
  )
}

export default function AssistantPage() {
  const { profile } = useAuth()
  const admin = isAdmin(profile)
  const [params, setParams] = useSearchParams()
  const tab: Tab = params.get('tab') === 'usage' && admin ? 'usage' : 'chat'
  const setTab = (v: Tab) => setParams(v === 'chat' ? {} : { tab: v }, { replace: true })
  return (
    <div>
      <PageHeader title={t('nav.assistant')} description={t('ai.desc')} actions={<HelpButton className="hidden border border-line-2 bg-card text-text hover:border-text/40 lg:flex" />} />
      {admin && <div data-tour="ai-tabs" className="mb-5"><Segmented value={tab} onChange={setTab} options={[{ value: 'chat' as Tab, label: t('ai.tab.chat') }, { value: 'usage' as Tab, label: t('ai.tab.usage') }]} /></div>}
      {tab === 'chat' ? <ChatTab /> : <UsageTab />}
    </div>
  )
}
