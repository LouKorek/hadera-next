import { useCallback, useEffect, useMemo, useRef, useState } from 'react'
import { FolderTree, FolderUp } from 'lucide-react'
import { supabase, type Team } from '../lib/supabase'
import { read } from '../lib/data'
import { useAuth, isAdmin } from '../lib/auth'
import { Alert, Badge, Button, Card, Empty, Modal, PageHeader, SearchInput, Segmented, Spinner, Stat, Td, Th } from '../components/ui'
import { PageTools, TableFrame } from '../components/frame'
import { HelpButton } from '../layouts/AppShell'
import { FILE_COLS, fileSize, loadFolder, type FileRow, type Progress, type Summary } from '../lib/load'
import { date, t, type Key } from '../i18n'

type Kind = 'all' | 'sheet' | 'contract' | 'other'

function LoadPanel({ progress, summary, onClose }: { progress: Progress; summary: Summary | null; onClose: () => void }) {
  const running = !summary
  const pct = !running ? 100 : progress.total ? Math.max(4, Math.round((progress.done / progress.total) * 100)) : 8
  const line = progress.step === 'upload' ? t('load.upload', { done: progress.done, total: progress.total }) : t(`load.${summary ? (summary.fatal ? 'failed' : 'done') : progress.step}` as Key)
  const rows: [Key, number][] = summary ? [['load.sum.files', summary.files], ['load.sum.sent', summary.sent], ['load.sum.rows', summary.rows], ['load.sum.players', summary.players], ['load.sum.linked', summary.linked], ['load.sum.made', summary.made], ['load.sum.unknown', summary.unknown], ['load.sum.payments', summary.payments]] : []
  return (
    <Modal open onClose={() => { if (!running) onClose() }} title={t('load.title')} footer={<Button variant="primary" disabled={running} onClick={onClose}>{t('common.close')}</Button>}>
      <div className="font-bold">{line}</div>
      <div className="mt-3 h-2.5 overflow-hidden rounded-full bg-black/10"><div className="h-full rounded-full bg-brand transition-[width]" style={{ width: `${pct}%` }} /></div>
      {running && <p className="mt-3 text-sm text-muted">{t('load.keepOpen')}</p>}
      {summary?.fatal && <div className="mt-4"><Alert>{summary.fatal.startsWith('load.') ? t(summary.fatal as Key) : summary.fatal}</Alert></div>}
      {summary && !summary.fatal && (
        <ul className="mt-4 space-y-1.5 text-[15px]">
          {rows.filter(([, n]) => n > 0).map(([k, n]) => <li key={k}>{t(k, { n })}</li>)}
          {summary.errors.length > 0 && <li className="font-bold text-bad">{t('load.sum.errors', { n: summary.errors.length })}</li>}
        </ul>
      )}
      {summary && summary.errors.length > 0 && <ul className="mt-2 max-h-40 overflow-y-auto text-sm text-muted">{summary.errors.map(e => <li key={e}><bdi>{e}</bdi></li>)}</ul>}
    </Modal>
  )
}

export default function FilesPage() {
  const { profile, project, season } = useAuth()
  const admin = isAdmin(profile)
  const [rows, setRows] = useState<FileRow[] | null>(null)
  const [kind, setKind] = useState<Kind>('all')
  const [q, setQ] = useState('')
  const [progress, setProgress] = useState<Progress | null>(null)
  const [summary, setSummary] = useState<Summary | null>(null)
  const input = useRef<HTMLInputElement>(null)
  const load = useCallback(async () => {
    const { data } = await read(supabase.from('files').select(FILE_COLS).is('removed_at', null).order('path'))
    setRows((data as FileRow[]) ?? [])
  }, [])
  useEffect(() => { load() }, [load])
  async function picked(list: FileList | null) {
    if (!list?.length || !season) return
    setSummary(null); setProgress({ step: 'register', done: 0, total: list.length })
    const { data: teams } = await read(supabase.from('teams').select('name'))
    const res = await loadFolder([...list], { root: project?.sharepoint_root ?? null, teams: ((teams as Pick<Team, 'name'>[]) ?? []).map(x => x.name), seasonStartYear: Number(season.starts_on.slice(0, 4)), onProgress: setProgress })
    setSummary(res); load()
    if (input.current) input.current.value = ''
  }
  const shown = useMemo(() => {
    const words = q.trim().toLowerCase().split(/\s+/).filter(Boolean)
    return (rows ?? []).filter(r => (kind === 'all' || r.kind === kind) && words.every(w => r.path.toLowerCase().includes(w)))
  }, [rows, kind, q])
  if (!rows) return <Spinner />
  const n = (k: Kind) => rows.filter(r => r.kind === k).length
  const contracts = rows.filter(r => r.kind === 'contract')
  const state = (r: FileRow): [Key, 'good' | 'info' | 'warn' | 'neutral'] => !r.uploaded_at ? ['files.st.waiting', 'warn'] : r.kind === 'sheet' ? (r.read_at ? ['files.st.read', 'good'] : ['files.st.stored', 'neutral']) : r.kind === 'contract' ? (r.player_id ? ['files.st.linked', 'good'] : ['files.st.unlinked', 'warn']) : ['files.st.stored', 'neutral']
  return (
    <div data-fill>
      <PageHeader eyebrow={t('nav.group.system')} title={t('files.title')} description={t('files.desc')}
        filters={[kind !== 'all' && t(kind === 'sheet' ? 'files.sheets' : 'files.contracts'), q.trim() && <bdi>{q.trim()}</bdi>]}
        actions={<><HelpButton className="hidden border border-line-2 bg-card text-text hover:border-text/40 lg:flex" />
          {admin && <Button variant="primary" onClick={() => input.current?.click()}><FolderUp size={16} />{t(rows.length ? 'files.loadAgain' : 'files.load')}</Button>}</>} />
      <input ref={input} type="file" multiple hidden onChange={e => picked(e.target.files)} {...{ webkitdirectory: '', directory: '' }} />
      {rows.length === 0 ? <Card><Empty icon={<FolderTree size={20} />} title={t('files.empty')}>{t('files.emptyHint')}</Empty></Card> : (
        <>
          <div className="mb-5 grid grid-cols-2 gap-3 lg:grid-cols-4">
            <Stat accent label={t('files.total')} value={<span className="num">{rows.length}</span>} />
            <Stat label={t('files.sheets')} value={<span className="num">{n('sheet')}</span>} />
            <Stat label={t('files.linked')} value={<span className="num">{contracts.filter(r => r.player_id).length}</span>} />
            <Stat label={t('files.unlinked')} value={<span className="num">{contracts.filter(r => !r.player_id).length}</span>} />
          </div>
          <PageTools className="mb-3 flex flex-col gap-2 sm:flex-row sm:items-center">
            <Segmented value={kind} onChange={setKind} options={[{ value: 'all', label: t('files.all'), count: rows.length }, { value: 'sheet', label: t('files.sheets'), count: n('sheet') }, { value: 'contract', label: t('files.contracts'), count: n('contract') }]} />
            <SearchInput value={q} onChange={setQ} placeholder={t('files.search')} className="sm:ms-auto sm:w-80" />
          </PageTools>
          <Card data-fill-grow>
            {shown.length === 0 ? <Empty icon={<FolderTree size={20} />} title={t('files.noMatch')} /> : (
              <TableFrame label={t('frame.table', { name: t('files.title') })}>
                <table className="w-full min-w-[760px] text-[14.5px]">
                  <thead><tr className="border-b border-line-2"><Th>{t('files.name')}</Th><Th>{t('files.where')}</Th><Th>{t('files.kind')}</Th><Th>{t('files.size')}</Th><Th>{t('files.modified')}</Th><Th>{t('files.state')}</Th></tr></thead>
                  <tbody>
                    {shown.map(r => { const [k, tone] = state(r); return (
                      <tr key={r.id} className="border-b border-line last:border-0">
                        <Td className="max-w-[320px] font-bold"><bdi className="break-words">{r.name}</bdi></Td>
                        <Td className="max-w-[260px] text-muted">{r.player_folder ?? r.folder ?? '–'}</Td>
                        <Td>{t(`files.kind.${r.kind}`)}</Td>
                        <Td><span dir="ltr" className="num">{fileSize(r.size)}</span></Td>
                        <Td><span className="num">{date(r.modified_at) || '–'}</span></Td>
                        <Td><Badge tone={tone}>{t(k)}</Badge></Td>
                      </tr>) })}
                  </tbody>
                </table>
              </TableFrame>
            )}
          </Card>
        </>
      )}
      {progress && <LoadPanel progress={progress} summary={summary} onClose={() => { setProgress(null); setSummary(null) }} />}
    </div>
  )
}
