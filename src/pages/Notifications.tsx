import { useCallback, useEffect, useMemo, useState } from 'react'
import { useNavigate, useSearchParams } from 'react-router-dom'
import { Bell, BellRing, CheckCheck, Smartphone } from 'lucide-react'
import { supabase } from '../lib/supabase'
import { read } from '../lib/data'
import { isAdmin, useAuth } from '../lib/auth'
import { Alert, Badge, Button, Card, Empty, PageHeader, Segmented, Select, Spinner, cx } from '../components/ui'
import { HelpButton } from '../layouts/AppShell'
import { PageTools } from '../components/frame'
import { NotifItem } from '../components/Bell'
import { GROUPS, useNotify, type Channel, type DefaultRow, type NotifGroup, type NotifRow, type NotifType, type PrefRow } from '../lib/notify'
import { pushErr, pushOff, pushOn, pushState, type PushState } from '../lib/push'
import { t, tErr } from '../i18n'

type Tab = 'list' | 'prefs' | 'defaults'
const PAGE = 30

// ───────── turning Push on, where a person looks first ─────────
/** On the list itself, while this device gets no Push: says so and turns it on from here (the full card is on "מה לקבל"). */
function PushNudge() {
  const [state, setState] = useState<PushState>('loading')
  const [busy, setBusy] = useState(false)
  const [msg, setMsg] = useState<{ tone: 'good' | 'bad'; text: string } | null>(null)
  const [, setParams] = useSearchParams()
  useEffect(() => { pushState().then(setState).catch(() => setState('unsupported')) }, [])
  const more = () => setParams(p => { const n = new URLSearchParams(p); n.set('tab', 'prefs'); return n })
  async function on() {
    setBusy(true); setMsg(null)
    try { await pushOn(); setMsg({ tone: 'good', text: t('push.nudge.done') }); setState('on') }
    catch (e) { setMsg({ tone: 'bad', text: pushErr(e) }); setState(await pushState().catch(() => 'unsupported' as PushState)) }
    finally { setBusy(false) }
  }
  if (msg?.tone === 'good') return <div className="mb-4"><Alert tone="good">{msg.text}</Alert></div>
  if (state !== 'off' && state !== 'blocked' && state !== 'ios-install') return null
  return (
    <Card data-tour="nt-nudge" className="mb-4 flex flex-col gap-3 border-brand/30 bg-brand-soft/40 p-4 sm:flex-row sm:items-center">
      <span className="flex h-10 w-10 shrink-0 items-center justify-center rounded-full bg-card text-brand-dark"><BellRing size={19} /></span>
      <div className="min-w-0 flex-1">
        <div className="font-bold">{t('push.nudge.t')}</div>
        <p className="mt-0.5 text-sm leading-relaxed text-muted">{state === 'off' ? t('push.nudge.b') : t(`push.st.${state}`)}</p>
        {msg && <p className="mt-1 text-sm font-semibold text-danger">{msg.text}</p>}
      </div>
      <div className="flex shrink-0 flex-wrap gap-2">
        {state === 'off' && <Button variant="primary" loading={busy} disabled={busy} onClick={on}><BellRing size={16} />{t('push.on')}</Button>}
        <Button onClick={more}>{t('push.nudge.more')}</Button>
      </div>
    </Card>
  )
}

// ───────── the list ─────────
function ListTab() {
  const { unread, version, markRead, markAll } = useNotify()
  const navigate = useNavigate()
  const [only, setOnly] = useState<'all' | 'unread'>('all')
  const [grp, setGrp] = useState<NotifGroup | ''>('')
  const [rows, setRows] = useState<NotifRow[] | null>(null)
  const [more, setMore] = useState(false)
  const [busy, setBusy] = useState(false)
  const [err, setErr] = useState<string | null>(null)
  const fetchPage = useCallback(async (before: string | null) => {
    const { data, error } = await read(supabase.rpc('notifications_list', { p_limit: PAGE, p_before: before, p_group: grp || null, p_unread: only === 'unread' }))
    if (error) { setErr(tErr(error)); return [] }
    setErr(null)
    const list = (data as NotifRow[]) ?? []
    setMore(list.length === PAGE)
    return list
  }, [grp, only])
  useEffect(() => { let live = true; fetchPage(null).then(l => { if (live) setRows(l) }); return () => { live = false } }, [fetchPage, version])

  async function loadMore() {
    if (!rows?.length) return
    setBusy(true)
    const next = await fetchPage(rows[rows.length - 1].created_at)
    setRows([...rows, ...next]); setBusy(false)
  }
  function open(n: NotifRow) {
    if (!n.read_at) markRead(n.id)
    navigate(n.route.startsWith('/') && !n.route.startsWith('//') ? n.route : '/')
  }

  return (
    <>
      <PushNudge />
      <PageTools data-tour="nt-filters" className="mb-4 flex flex-col gap-2 sm:flex-row sm:items-center">
        <Segmented value={only} onChange={setOnly} options={[{ value: 'all' as const, label: t('nt.f.all') }, { value: 'unread' as const, label: t('nt.f.unread'), count: unread }]} />
        <Select value={grp} onChange={e => setGrp(e.target.value as NotifGroup | '')} className="sm:w-52" aria-label={t('nt.group')}>
          <option value="">{t('nt.allGroups')}</option>
          {GROUPS.map(g => <option key={g} value={g}>{t(`nt.g.${g}`)}</option>)}
        </Select>
        {unread > 0 && <Button className="sm:ms-auto" onClick={() => { markAll() }}><CheckCheck size={16} />{t('nt.readAll')}</Button>}
      </PageTools>
      {err && <div className="mb-3"><Alert>{err}</Alert></div>}
      {!rows ? <Spinner /> : rows.length === 0 ? (
        <Card>{only === 'all' && !grp
          ? <Empty icon={<Bell size={20} />} title={t('nt.empty')}>{t('nt.emptyHint')}</Empty>
          : <Empty icon={<Bell size={20} />} title={t('nt.noMatch')} />}</Card>
      ) : (
        <>
          <Card data-tour="nt-list" className="overflow-hidden"><ul className="divide-y divide-line">{rows.map(n => <li key={n.id}><NotifItem n={n} onOpen={open} /></li>)}</ul></Card>
          {more && <div className="mt-4 flex justify-center"><Button loading={busy} onClick={loadMore}>{t('nt.more')}</Button></div>}
        </>
      )}
    </>
  )
}

// ───────── a type × channel matrix: my choices, or the club's defaults ─────────
interface MatrixRow { type: NotifType; grp: NotifGroup; on: Record<Channel, boolean>; dflt: Record<Channel, boolean>; adminOnly?: boolean }
const CHANNELS: Channel[] = ['in_app', 'push']

function Matrix({ rows, set, tour }: { rows: MatrixRow[]; set: (type: NotifType, ch: Channel, on: boolean | null) => Promise<void>; tour: string }) {
  const [busy, setBusy] = useState<string | null>(null)
  const run = async (key: string, f: () => Promise<void>) => { setBusy(key); try { await f() } finally { setBusy(null) } }
  const groups = GROUPS.map(g => ({ g, rows: rows.filter(r => r.grp === g) })).filter(x => x.rows.length)
  return (
    <Card data-tour={tour} className="overflow-hidden">
      <div className="hidden items-center gap-4 border-b border-line bg-paper/70 px-4 py-2.5 text-xs font-semibold text-muted sm:flex">
        <span className="flex-1">{t('nt.type')}</span>
        {CHANNELS.map(c => <span key={c} className="w-32 text-center">{t(`nt.ch.${c}`)}</span>)}
      </div>
      {groups.map(({ g, rows: list }) => (
        <section key={g}>
          <h3 className="border-b border-line bg-paper/40 px-4 py-2 text-sm font-bold">{t(`nt.g.${g}`)}</h3>
          <ul className="divide-y divide-line">
            {list.map(r => {
              const changed = CHANNELS.some(c => r.on[c] !== r.dflt[c])
              return (
                <li key={r.type} className="flex flex-col gap-2 px-4 py-3 sm:flex-row sm:items-center sm:gap-4">
                  <div className="min-w-0 flex-1">
                    <div className="flex flex-wrap items-center gap-2 font-semibold">{t(`ntype.${r.type}`)}{r.adminOnly && <Badge tone="neutral">{t('nt.adminOnly')}</Badge>}</div>
                    <p className="mt-0.5 text-sm text-muted">{t(`nhelp.${r.type}`)}</p>
                    {changed && (
                      <p className="mt-0.5 text-sm text-muted">{t('nt.changed')} · <button type="button" disabled={!!busy} onClick={() => run(r.type, async () => { for (const c of CHANNELS) await set(r.type, c, null) })}
                        className="tap-auto font-semibold text-brand-dark hover:underline">{t('nt.reset')}</button></p>
                    )}
                  </div>
                  <div className="flex gap-2 sm:gap-4">
                    {CHANNELS.map(c => (
                      <label key={c} className={cx('flex min-h-11 flex-1 cursor-pointer items-center gap-2.5 rounded-lg border border-line px-3 sm:w-32 sm:flex-none sm:justify-center sm:border-0', busy === `${r.type}:${c}` && 'opacity-60')}>
                        <input type="checkbox" className="tap-auto h-5 w-5 accent-[var(--color-brand)]" checked={r.on[c]} disabled={!!busy}
                          onChange={e => { const v = e.target.checked; run(`${r.type}:${c}`, () => set(r.type, c, v)) }} />
                        <span className="text-sm sm:sr-only">{t(`nt.ch.${c}`)}</span>
                      </label>
                    ))}
                  </div>
                </li>
              )
            })}
          </ul>
        </section>
      ))}
    </Card>
  )
}

// ───────── Web Push on this device ─────────
const STATE_TONE: Record<PushState, 'good' | 'neutral' | 'bad' | 'warn'> = { loading: 'neutral', on: 'good', off: 'neutral', blocked: 'bad', unsupported: 'warn', 'ios-install': 'warn', nosw: 'warn' }
const STATE_BADGE: Partial<Record<PushState, 'push.b.on' | 'push.b.off' | 'push.b.blocked' | 'push.b.unsupported'>> = { on: 'push.b.on', off: 'push.b.off', blocked: 'push.b.blocked', unsupported: 'push.b.unsupported', 'ios-install': 'push.b.unsupported', nosw: 'push.b.off' }

function PushCard() {
  const [state, setState] = useState<PushState>('loading')
  const [devices, setDevices] = useState(0)
  const [busy, setBusy] = useState<'on' | 'off' | 'test' | null>(null)
  const [msg, setMsg] = useState<{ tone: 'good' | 'bad'; text: string } | null>(null)
  const check = useCallback(async () => {
    setState(await pushState().catch(() => 'unsupported' as PushState))
    const { data } = await supabase.rpc('push_devices')
    setDevices(((data as unknown[]) ?? []).length)
  }, [])
  useEffect(() => { check() }, [check])
  async function act(what: 'on' | 'off' | 'test') {
    setBusy(what); setMsg(null)
    try {
      if (what === 'on') await pushOn()
      else if (what === 'off') await pushOff()
      else { const { error } = await supabase.rpc('push_test'); if (error) throw error; setMsg({ tone: 'good', text: t('push.testSent') }) }
    } catch (e) { setMsg({ tone: 'bad', text: pushErr(e) }) }
    setBusy(null)
    await check()
  }
  const badge = STATE_BADGE[state]
  return (
    <Card data-tour="nt-push" className="order-first p-5 lg:order-none">
      <div className="flex items-center gap-3">
        <span className="flex h-10 w-10 shrink-0 items-center justify-center rounded-full bg-paper text-muted"><Smartphone size={19} /></span>
        <h2 className="min-w-0 flex-1 text-lg font-bold">{t('push.title')}</h2>
        {badge && <Badge tone={STATE_TONE[state]}>{t(badge)}</Badge>}
      </div>
      <p className="mt-3 text-[15px] leading-relaxed">{t(`push.st.${state}`)}</p>
      {devices > 0 && <p className="mt-1 text-sm text-muted">{t('push.devices', { n: '' })}<span className="num">{devices}</span></p>}
      {msg && <div className="mt-3"><Alert tone={msg.tone}>{msg.text}</Alert></div>}
      {(state === 'off' || state === 'on') && (
        <div className="mt-4 flex flex-wrap gap-2 max-sm:[&>button]:flex-1">
          {state === 'off' && <Button variant="primary" loading={busy === 'on'} disabled={!!busy} onClick={() => act('on')}><BellRing size={16} />{t('push.on')}</Button>}
          {state === 'on' && <Button loading={busy === 'off'} disabled={!!busy} onClick={() => act('off')}>{t('push.off')}</Button>}
          {devices > 0 && <Button loading={busy === 'test'} disabled={!!busy} onClick={() => act('test')}>{t('push.test')}</Button>}
        </div>
      )}
      <p className="mt-4 text-sm text-muted">{t('push.privacy')}</p>
      <div className="mt-4 space-y-3 border-t border-line pt-4">
        <section className={cx(state === 'ios-install' && 'rounded-lg bg-warn-soft/60 p-3')}>
          <h3 className="text-sm font-bold">{t('push.help.iphone.t')}</h3>
          <p className="mt-0.5 text-sm leading-relaxed text-muted">{t('push.help.iphone.b')}</p>
        </section>
        <section className={cx(state === 'blocked' && 'rounded-lg bg-danger-soft/60 p-3')}>
          <h3 className="text-sm font-bold">{t('push.help.blocked.t')}</h3>
          <p className="mt-0.5 text-sm leading-relaxed text-muted">{t('push.help.blocked.b')}</p>
        </section>
      </div>
    </Card>
  )
}

function PrefsTab() {
  const [rows, setRows] = useState<PrefRow[] | null>(null)
  const [err, setErr] = useState<string | null>(null)
  const load = useCallback(() => read(supabase.rpc('notification_prefs_get')).then(({ data, error }) => { setErr(error ? tErr(error) : null); setRows((data as PrefRow[]) ?? []) }), [])
  useEffect(() => { load() }, [load])
  const set = async (type: NotifType, ch: Channel, on: boolean | null) => {
    const { error } = await supabase.rpc('notification_pref_set', { p_type: type, p_channel: ch, p_on: on })
    if (error) setErr(tErr(error))
    await load()
  }
  const matrix = useMemo<MatrixRow[]>(() => (rows ?? []).map(r => ({ type: r.type, grp: r.grp, on: { in_app: r.in_app, push: r.push }, dflt: { in_app: r.in_app_default, push: r.push_default } })), [rows])
  return (
    <div className="grid gap-5 lg:grid-cols-[minmax(0,3fr)_minmax(0,2fr)] lg:items-start">
      <div>
        <p className="mb-3 text-[15px] text-muted">{t('nt.prefs.hint')}</p>
        {err && <div className="mb-3"><Alert>{err}</Alert></div>}
        {!rows ? <Spinner /> : rows.length === 0
          ? <Card data-tour="nt-prefs"><Empty icon={<Bell size={20} />} title={t('nt.prefsEmpty')}>{t('nt.prefsEmptyHint')}</Empty></Card>
          : <Matrix rows={matrix} set={set} tour="nt-prefs" />}
      </div>
      <PushCard />
    </div>
  )
}

function DefaultsTab() {
  const [rows, setRows] = useState<DefaultRow[] | null>(null)
  const [err, setErr] = useState<string | null>(null)
  const load = useCallback(() => read(supabase.rpc('notification_defaults_get')).then(({ data, error }) => { setErr(error ? tErr(error) : null); setRows((data as DefaultRow[]) ?? []) }), [])
  useEffect(() => { load() }, [load])
  const set = async (type: NotifType, ch: Channel, on: boolean | null) => {
    const { error } = await supabase.rpc('notification_defaults_set', { p_type: type, p_channel: ch, p_on: on })
    if (error) setErr(tErr(error))
    await load()
  }
  const matrix = useMemo<MatrixRow[]>(() => (rows ?? []).map(r => ({ type: r.type, grp: r.grp, adminOnly: r.admin_only, on: { in_app: r.in_app, push: r.push }, dflt: { in_app: r.in_app_type, push: r.push_type } })), [rows])
  return (
    <div className="max-w-3xl">
      <p className="mb-3 text-[15px] text-muted">{t('nt.defaults.hint')}</p>
      {err && <div className="mb-3"><Alert>{err}</Alert></div>}
      {!rows ? <Spinner /> : <Matrix rows={matrix} set={set} tour="nt-defaults" />}
    </div>
  )
}

export default function NotificationsPage() {
  const { profile } = useAuth()
  const admin = isAdmin(profile)
  const [params, setParams] = useSearchParams()
  const raw = params.get('tab')
  const tab: Tab = raw === 'prefs' || (raw === 'defaults' && admin) ? raw : 'list'
  const setTab = (v: Tab) => setParams(v === 'list' ? {} : { tab: v }, { replace: true })
  const tabs: { value: Tab; label: string }[] = [{ value: 'list', label: t('nt.tab.list') }, { value: 'prefs', label: t('nt.tab.prefs') }, ...(admin ? [{ value: 'defaults' as Tab, label: t('nt.tab.defaults') }] : [])]
  return (
    <div>
      <PageHeader title={t('nav.notifications')} description={t('nt.desc')} actions={<HelpButton className="hidden border border-line-2 bg-card text-text hover:border-text/40 lg:flex" />} />
      <div data-tour="nt-tabs" className="mb-5"><Segmented value={tab} onChange={setTab} options={tabs} /></div>
      {tab === 'list' ? <ListTab /> : tab === 'prefs' ? <PrefsTab /> : <DefaultsTab />}
    </div>
  )
}
