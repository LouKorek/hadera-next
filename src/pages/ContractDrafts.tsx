import { useEffect, useMemo, useState } from 'react'
import { Link, useNavigate } from 'react-router-dom'
import { ChevronRight, FilePlus2, FileSignature } from 'lucide-react'
import { supabase } from '../lib/supabase'
import { read } from '../lib/data'
import { useAuth } from '../lib/auth'
import { Badge, Button, Card, Empty, Modal, PageHeader, SearchInput, Spinner, Td, Th, cx } from '../components/ui'
import { TableFrame } from '../components/frame'
import { HelpButton } from '../layouts/AppShell'
import { docNo, isKind, KINDS, kindLabel, type Data, type Kind } from '../lib/contractDocs'
import { ageOf, type SquadRow } from '../lib/players'
import { date, t } from '../i18n'

interface DraftRow { id: string; seq: number; kind: Kind; player_id: string | null; season_id: string | null; title: string; status: 'draft' | 'issued'; issued_at: string | null; updated_at: string; data: Data | null }

function NewDraft({ onClose }: { onClose: () => void }) {
  const { season } = useAuth()
  const navigate = useNavigate()
  const [kind, setKind] = useState<Kind>('youth-minor')
  const [player, setPlayer] = useState<SquadRow | null>(null)
  const [squad, setSquad] = useState<SquadRow[] | null>(null)
  const [q, setQ] = useState('')
  useEffect(() => {
    if (!season) { setSquad([]); return }
    read(supabase.rpc('squad_list', { p_season: season.id })).then(({ data }) => setSquad((data as SquadRow[]) ?? []))
  }, [season])
  const all = useMemo(() => [...new Map((squad ?? []).map(r => [r.player_id, r])).values()].sort((a, b) => a.full_name.localeCompare(b.full_name, 'he')), [squad])
  const shown = useMemo(() => {
    const words = q.trim().toLowerCase().split(/\s+/).filter(Boolean)
    return all.filter(r => words.every(w => r.full_name.toLowerCase().includes(w)))
  }, [all, q])
  const pick = (r: SquadRow | null) => {
    setPlayer(r)
    // a youth agreement follows the player's age: under 18 is signed with his parents
    const age = ageOf(r?.birth_date ?? null)
    if (r && age != null && (kind === 'youth-minor' || kind === 'youth-adult')) setKind(age < 18 ? 'youth-minor' : 'youth-adult')
  }
  const go = () => navigate(`/contracts/drafts/new?kind=${kind}${player ? `&player=${player.player_id}` : ''}`)
  return (
    <Modal open onClose={onClose} title={t('cdr.newTitle')} wide
      footer={<><Button onClick={onClose}>{t('common.cancel')}</Button><Button variant="primary" onClick={go}>{t('cdr.continue')}</Button></>}>
      <div className="space-y-5">
        <fieldset>
          <legend className="mb-1.5 text-[13px] font-semibold">{t('cdr.pickKind')}</legend>
          <div className="grid gap-2 sm:grid-cols-2" role="radiogroup" aria-label={t('cdr.pickKind')}>
            {KINDS.map(k => (
              <button key={k.kind} type="button" role="radio" aria-checked={kind === k.kind} onClick={() => setKind(k.kind)}
                className={cx('min-h-11 rounded-lg border px-3 py-2 text-start text-[15px] font-semibold transition-colors', kind === k.kind ? 'border-ink bg-ink text-white' : 'border-line-2 bg-card hover:border-text/40')}>
                {t(k.label)}
              </button>
            ))}
          </div>
        </fieldset>
        <div>
          <div className="mb-1.5 text-[13px] font-semibold">{t('cdr.pickPlayer')}</div>
          <p className="mb-2 text-xs text-muted">{t('cdr.pickPlayerHint')}</p>
          {player ? (
            <div className="flex items-center justify-between gap-3 rounded-lg border border-line-2 bg-paper/60 px-3 py-2">
              <span className="min-w-0 font-semibold">{t('cdr.chosen', { name: player.full_name })}</span>
              <Button size="sm" onClick={() => pick(null)}>{t('cdr.noPlayer')}</Button>
            </div>
          ) : (
            <>
              <SearchInput value={q} onChange={setQ} placeholder={t('cdr.searchPlayer')} />
              <div className="scroll-thin mt-2 max-h-64 overflow-y-auto rounded-lg border border-line">
                {squad === null ? <div className="p-4 text-sm text-muted">…</div> : shown.length === 0 ? <div className="p-4 text-sm text-muted">{t('common.nothing')}</div> : shown.slice(0, 40).map(r => (
                  <button key={r.player_id} type="button" onClick={() => pick(r)} className="tap-row flex w-full items-center justify-between gap-3 border-b border-line px-3 py-2 text-start last:border-0 hover:bg-paper">
                    <span className="min-w-0 truncate font-semibold">{r.full_name}</span>
                    <span className="shrink-0 text-sm text-muted">{r.team_name}</span>
                  </button>
                ))}
              </div>
              {shown.length > 40 && <p className="mt-1 text-xs text-muted">{t('cdr.more', { n: 40 })}</p>}
            </>
          )}
        </div>
      </div>
    </Modal>
  )
}

export default function ContractDraftsPage() {
  const { seasons, can } = useAuth()
  const navigate = useNavigate()
  const [rows, setRows] = useState<DraftRow[] | null>(null)
  const [creating, setCreating] = useState(false)
  useEffect(() => {
    supabase.from('contract_drafts').select('id, seq, kind, player_id, season_id, title, status, issued_at, updated_at, data').order('updated_at', { ascending: false })
      .then(({ data }) => setRows(((data as DraftRow[]) ?? []).filter(r => isKind(r.kind))))
  }, [])
  if (!rows) return <Spinner />
  const label = (sid: string | null) => seasons.find(s => s.id === sid)?.label ?? ''
  return (
    <div data-fill>
      <Link to="/contracts" className="mb-3 inline-flex items-center gap-1 text-sm font-semibold text-muted hover:text-text"><ChevronRight size={16} className="ltr:-scale-x-100" />{t('cdr.back')}</Link>
      <PageHeader title={t('cdr.title')} description={t('cdr.desc')}
        actions={<><HelpButton className="hidden border border-line-2 bg-card text-text hover:border-text/40 lg:flex" />{can('contracts', 2) && <Button variant="primary" onClick={() => setCreating(true)}><FilePlus2 size={16} />{t('cdr.new')}</Button>}</>} />
      <Card data-tour="drafts-table" data-fill-grow>
        {rows.length === 0 ? <Empty icon={<FileSignature size={20} />} title={t('cdr.empty')}>{t('cdr.emptyHint')}</Empty> : (
          <TableFrame label={t('frame.table', { name: t('cdr.title') })}>
            <table className="w-full min-w-[820px] text-[14.5px]">
              <thead><tr className="border-b border-line-2"><Th>{t('cdr.no')}</Th><Th>{t('cdr.file')}</Th><Th>{t('cdr.kind')}</Th><Th>{t('cdr.player')}</Th><Th>{t('cdr.status')}</Th><Th>{t('cdr.updated')}</Th></tr></thead>
              <tbody>
                {rows.map(r => (
                  <tr key={r.id} onClick={() => navigate(`/contracts/drafts/${r.id}`)} className="cursor-pointer border-b border-line last:border-0 hover:bg-paper/60">
                    <Td><bdi className="num whitespace-nowrap">{docNo({ seasonLabel: label(r.season_id), seq: r.seq })}</bdi></Td>
                    <Td className="max-w-[340px] font-bold"><Link to={`/contracts/drafts/${r.id}`} onClick={e => e.stopPropagation()} className="break-words hover:text-brand hover:underline"><bdi>{r.title}</bdi></Link></Td>
                    <Td>{kindLabel(r.kind)}</Td>
                    <Td>{String(r.data?.player_name ?? '') || '–'}</Td>
                    <Td><Badge tone={r.status === 'issued' ? 'good' : 'info'}>{t(r.status === 'issued' ? 'cdr.st.issued' : 'cdr.st.draft')}</Badge></Td>
                    <Td><span className="num">{date(r.updated_at)}</span></Td>
                  </tr>
                ))}
              </tbody>
            </table>
          </TableFrame>
        )}
      </Card>
      {creating && <NewDraft onClose={() => setCreating(false)} />}
    </div>
  )
}
