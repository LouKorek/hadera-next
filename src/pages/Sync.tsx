import { useEffect, useState } from 'react'
import { Link } from 'react-router-dom'
import { CloudOff, RefreshCcw, TriangleAlert } from 'lucide-react'
import { supabase } from '../lib/supabase'
import { Badge, Card, PageHeader, ScrollX, Spinner, Td, Th, cx } from '../components/ui'
import { HelpButton } from '../layouts/AppShell'
import { date, t } from '../i18n'

interface State { connection: 'not_configured' | 'ok' | 'error'; last_sync_at: string | null; last_manual_at: string | null; last_error: string | null }
interface Run { id: string; kind: string; started_at: string; finished_at: string | null; files_seen: number; files_new: number; files_changed: number; rows_read: number; error: string | null }
const when = (iso: string | null) => iso ? `${date(iso)} ${new Date(iso).toLocaleTimeString('he-IL', { hour: '2-digit', minute: '2-digit' })}` : ''

export default function SyncPage() {
  const [state, setState] = useState<State | null | undefined>(undefined)
  const [runs, setRuns] = useState<Run[]>([])
  useEffect(() => {
    Promise.all([
      supabase.from('sync_state').select('connection, last_sync_at, last_manual_at, last_error').maybeSingle(),
      supabase.from('sync_runs').select('id, kind, started_at, finished_at, files_seen, files_new, files_changed, rows_read, error').order('started_at', { ascending: false }).limit(30),
    ]).then(([s, r]) => { setRuns((r.data as Run[]) ?? []); setState((s.data as State) ?? null) })
  }, [])
  if (state === undefined) return <Spinner />
  const conn = state?.connection ?? 'not_configured'
  const Icon = conn === 'ok' ? RefreshCcw : conn === 'error' ? TriangleAlert : CloudOff
  return (
    <div>
      <PageHeader eyebrow={t('nav.group.system')} title={t('sync.title')} description={t('sync.desc')}
        actions={<HelpButton className="hidden border border-line-2 bg-card text-text hover:border-text/40 lg:flex" />} />
      <Card data-tour="sync-state" className={cx('p-5 sm:p-6', conn !== 'ok' && 'border-warn/40 bg-warn-soft/40')}>
        <div className="flex items-start gap-3">
          <div className={cx('flex h-11 w-11 shrink-0 items-center justify-center rounded-full', conn === 'ok' ? 'bg-good-soft text-good' : 'bg-warn-soft text-warn')}><Icon size={21} /></div>
          <div className="min-w-0">
            <h2 className="text-xl font-bold">{t(conn === 'ok' ? 'sync.on.title' : conn === 'error' ? 'sync.err.title' : 'sync.off.title')}</h2>
            {conn === 'not_configured' && <p className="mt-1.5 max-w-3xl text-[15.5px] leading-relaxed">{t('sync.off.body')}</p>}
            {conn === 'error' && state?.last_error && <p className="mt-1.5 text-[15.5px]"><bdi>{state.last_error}</bdi></p>}
            <dl className="mt-4 flex flex-wrap gap-x-10 gap-y-2 text-[15px]">
              <div><dt className="text-sm text-muted">{t('sync.lastManual')}</dt><dd className="font-bold"><span className="num">{when(state?.last_manual_at ?? null) || t('sync.never')}</span></dd></div>
              {conn !== 'not_configured' && <div><dt className="text-sm text-muted">{t('sync.lastAuto')}</dt><dd className="font-bold"><span className="num">{when(state?.last_sync_at ?? null) || t('sync.never')}</span></dd></div>}
            </dl>
            <Link to="/files" className="mt-4 inline-flex h-10 items-center rounded-lg border border-line-2 bg-card px-4 text-sm font-semibold hover:border-text/40">{t('sync.toFiles')}</Link>
          </div>
        </div>
      </Card>
      <Card className="mt-5 p-5">
        <h2 className="mb-3 text-lg font-bold">{t('sync.runs')}</h2>
        {runs.length === 0 ? <p className="text-muted">{t('sync.noRuns')}</p> : (
          <ScrollX className="rounded-lg border border-line">
            <table className="w-full min-w-[640px] text-[14.5px]">
              <thead className="bg-paper/70"><tr><Th>{t('sync.when')}</Th><Th>{t('sync.how')}</Th><Th>{t('sync.seen')}</Th><Th>{t('sync.new')}</Th><Th>{t('sync.changed')}</Th><Th>{t('sync.rows')}</Th><Th>{t('sync.result')}</Th></tr></thead>
              <tbody>
                {runs.map(r => (
                  <tr key={r.id} className="border-t border-line">
                    <Td><span className="num">{when(r.started_at)}</span></Td><Td>{t(r.kind === 'manual' ? 'sync.manual' : 'sync.auto')}</Td>
                    <Td><span className="num">{r.files_seen}</span></Td><Td><span className="num">{r.files_new}</span></Td><Td><span className="num">{r.files_changed}</span></Td><Td><span className="num">{r.rows_read}</span></Td>
                    <Td>{r.error ? <Badge tone="bad"><bdi>{r.error}</bdi></Badge> : r.finished_at ? <Badge tone="good">{t('sync.ok')}</Badge> : <Badge tone="warn">{t('sync.running')}</Badge>}</Td>
                  </tr>
                ))}
              </tbody>
            </table>
          </ScrollX>
        )}
      </Card>
    </div>
  )
}
