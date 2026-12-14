import { useCallback, useEffect, useMemo, useState } from 'react'
import { Link } from 'react-router-dom'
import { FileText, FolderLock } from 'lucide-react'
import { supabase } from '../lib/supabase'
import { read } from '../lib/data'
import { isAdmin, useAuth } from '../lib/auth'
import { FileReading, ReadingPanel } from '../components/Reading'
import type { QueueRow, RunState } from '../lib/review'
import { Alert, Badge, Button, Card, Empty, PageHeader, SearchInput, Spinner, Stat } from '../components/ui'
import { HelpButton } from '../layouts/AppShell'
import { PageTools } from '../components/frame'
import { FILE_COLS, fileSize, type FileRow } from '../lib/load'
import { date, t, tErr } from '../i18n'

export default function DocumentsPage() {
  const [rows, setRows] = useState<FileRow[] | null>(null)
  const [q, setQ] = useState('')
  const [err, setErr] = useState<string | null>(null)
  const { profile } = useAuth()
  const admin = isAdmin(profile)
  const [queue, setQueue] = useState<Map<string, QueueRow>>(new Map())
  const [run, setRun] = useState<RunState | null>(null)
  useEffect(() => {
    read(supabase.from('files').select(FILE_COLS).eq('kind', 'contract').is('removed_at', null).order('path')).then(({ data }) => setRows((data as FileRow[]) ?? []))
  }, [])
  // the reading: where every file stands, and the run going on
  const loadReading = useCallback(async () => {
    const [q, st] = await Promise.all([supabase.rpc('doc_queue'), read(supabase.rpc('doc_run_state'))])
    if (q.error || st.error) setErr(tErr(q.error ?? st.error))
    setQueue(new Map(((q.data as QueueRow[]) ?? []).map(r => [r.file_id, r])))
    setRun((st.data as RunState) ?? null)
  }, [])
  useEffect(() => { loadReading() }, [loadReading])
  // while a run is going on the screen follows it every 10 seconds; it stops when the run ends or the screen is left
  const active = !!run?.active
  useEffect(() => {
    if (!active) return
    const id = window.setInterval(loadReading, 10000)
    return () => window.clearInterval(id)
  }, [active, loadReading])
  const groups = useMemo(() => {
    const words = q.trim().toLowerCase().split(/\s+/).filter(Boolean)
    const map = new Map<string, FileRow[]>()
    for (const r of rows ?? []) {
      const key = `${r.folder ?? ''}/${r.player_folder ?? ''}`
      if (!words.every(w => (r.player_folder ?? '').toLowerCase().includes(w))) continue
      map.set(key, [...(map.get(key) ?? []), r])
    }
    return [...map.values()]
  }, [rows, q])
  async function open(r: FileRow) {
    setErr(null)
    if (!r.storage_path || !r.uploaded_at) return setErr(t('docs.notStored'))
    // the tab is opened at once, inside the click, so the browser does not block it
    const tab = window.open('', '_blank')
    const { data, error } = await supabase.storage.from('documents').createSignedUrl(r.storage_path, 300)
    if (error || !data) { tab?.close(); return setErr(error?.message ?? t('docs.notStored')) }
    if (tab) tab.location.href = data.signedUrl
  }
  if (!rows) return <Spinner />
  return (
    <div>
      <PageHeader eyebrow={t('nav.group.contracts')} title={t('docs.title')} description={t('docs.desc')} filters={[q.trim() && <bdi>{q.trim()}</bdi>]}
        actions={<HelpButton className="hidden border border-line-2 bg-card text-text hover:border-text/40 lg:flex" />} />
      {rows.length === 0 ? <Card><Empty icon={<FolderLock size={20} />} title={t('docs.empty')}>{t('docs.emptyHint')}</Empty></Card> : (
        <>
          <div className="mb-5 grid grid-cols-2 gap-3 lg:grid-cols-4">
            <Stat accent label={t('docs.files')} value={<span className="num">{rows.length}</span>} />
            <Stat label={t('docs.players')} value={<span className="num">{new Set(rows.map(r => `${r.folder}/${r.player_folder}`)).size}</span>} />
            <Stat label={t('files.unlinked')} value={<span className="num">{rows.filter(r => !r.player_id).length}</span>} />
          </div>
          {run && <ReadingPanel state={run} admin={admin} onChanged={loadReading} />}
          <PageTools className="mb-3"><SearchInput value={q} onChange={setQ} placeholder={t('docs.search')} className="sm:w-80" /></PageTools>
          {err && <div className="mb-3"><Alert>{err}</Alert></div>}
          {groups.length === 0 ? <Card><Empty icon={<FolderLock size={20} />} title={t('files.noMatch')} /></Card> : (
            <div data-tour="doc-files" className="grid gap-3 lg:grid-cols-2">
              {groups.map(g => (
                <Card key={g[0].id} className="p-4">
                  <div className="flex flex-wrap items-center justify-between gap-2">
                    <div className="min-w-0">
                      <div className="text-[17px] font-bold">{g[0].player_folder}</div>
                      <div className="truncate text-sm text-muted">{g[0].folder}</div>
                    </div>
                    {g[0].player_id ? <Link to={`/players/${g[0].player_id}`} className="tap-auto text-sm font-semibold text-brand hover:underline">{t('docs.toPlayer')}</Link> : <Badge tone="warn">{t('docs.noPlayer')}</Badge>}
                  </div>
                  <ul className="mt-2">
                    {g.map(r => (
                      <li key={r.id} className="border-t border-line py-2.5">
                        <div className="flex items-center gap-3">
                          <FileText size={17} className="shrink-0 text-muted" />
                          <div className="min-w-0 flex-1">
                            <div className="break-words font-semibold"><bdi>{r.name}</bdi></div>
                            <div className="text-sm text-muted"><span dir="ltr" className="num">{fileSize(r.size)}</span>{r.modified_at && <> · <span className="num">{date(r.modified_at)}</span></>}</div>
                          </div>
                          <Button size="sm" onClick={() => open(r)}>{t('docs.open')}</Button>
                        </div>
                        {queue.get(r.id) && <div className="ps-8"><FileReading r={queue.get(r.id)!} admin={admin} onChanged={loadReading} /></div>}
                      </li>
                    ))}
                  </ul>
                </Card>
              ))}
            </div>
          )}
        </>
      )}
    </div>
  )
}
