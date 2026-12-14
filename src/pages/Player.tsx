import { useEffect, useState, type FormEvent, type ReactNode } from 'react'
import { Link, useNavigate, useParams } from 'react-router-dom'
import { ArrowLeftRight, Banknote, ChevronRight, FilePen, FileSignature, Lock, Pencil, UserX } from 'lucide-react'
import { supabase, type Team } from '../lib/supabase'
import { read } from '../lib/data'
import { isAdmin, useAuth } from '../lib/auth'
import { Alert, Badge, Button, Card, Empty, Field, Input, Modal, PageHeader, Spinner } from '../components/ui'
import { HelpButton } from '../layouts/AppShell'
import { ageOf, pct, SQUAD_TONE, type SquadStatus } from '../lib/players'
import { date, t, tErr } from '../i18n'

interface Player { id: string; full_name: string; first_name: string | null; last_name: string | null; name_check: boolean; birth_date: string | null; position: string | null; notes: string | null }
interface Squad { team_id: string; season_id: string; status: SquadStatus; years_at_club: number | null; minutes_target: number | null; loan_club: string | null }
interface Guardian { id: string; full_name: string; relation: string | null; phone: string | null }

function Row({ label, children }: { label: string; children: ReactNode }) {
  return <div className="flex items-baseline justify-between gap-4 border-b border-line py-2.5 last:border-0"><dt className="shrink-0 text-sm text-muted">{label}</dt><dd className="min-w-0 text-end font-semibold">{children}</dd></div>
}

// The name is kept as two parts and shown as "first family" everywhere. A correction made here stays for good.
function NameEditor({ p, onClose, onSaved }: { p: Player; onClose: () => void; onSaved: (first: string, last: string) => void }) {
  const [first, setFirst] = useState(p.first_name ?? '')
  const [last, setLast] = useState(p.last_name ?? p.full_name)
  const [saving, setSaving] = useState(false)
  const [err, setErr] = useState<string | null>(null)
  const save = async (e: FormEvent) => {
    e.preventDefault(); setErr(null); setSaving(true)
    const { error } = await supabase.rpc('player_set_name', { p_player: p.id, p_first: first, p_last: last })
    setSaving(false)
    if (error) return setErr(tErr(error))
    onSaved(first.trim(), last.trim())
  }
  return (
    <Modal open onClose={onClose} title={t('player.nameEdit')}
      footer={<><Button onClick={onClose}>{t('common.cancel')}</Button><Button variant="primary" loading={saving} onClick={save} disabled={!first.trim() || !last.trim()}>{t('common.save')}</Button></>}>
      <form onSubmit={save} className="space-y-4">
        <p className="text-sm text-muted">{t('player.nameEditHint')}</p>
        {err && <Alert>{err}</Alert>}
        <Field label={t('player.firstName')} required><Input value={first} onChange={e => setFirst(e.target.value)} autoFocus /></Field>
        <Field label={t('player.lastName')} required><Input value={last} onChange={e => setLast(e.target.value)} /></Field>
        <Button type="button" onClick={() => { setFirst(last); setLast(first) }}><ArrowLeftRight size={16} />{t('player.nameSwap')}</Button>
        <button type="submit" hidden />
      </form>
    </Modal>
  )
}

export default function PlayerPage() {
  const { id } = useParams()
  const { seasons, season, can, profile } = useAuth()
  const admin = isAdmin(profile)
  const navigate = useNavigate()
  const [editName, setEditName] = useState(false)
  const seesPrivate = can('private')
  const [p, setP] = useState<Player | null | undefined>(undefined)
  const [squads, setSquads] = useState<Squad[]>([])
  const [teams, setTeams] = useState<Team[]>([])
  const [ifa, setIfa] = useState<string | null>(null)
  const [aliases, setAliases] = useState<string[]>([])
  const [priv, setPriv] = useState<{ id_number: string | null; address: string | null } | null>(null)
  const [guardians, setGuardians] = useState<Guardian[]>([])
  const [contractId, setContractId] = useState<string | null>(null)
  const seesContracts = can('contracts'), seesPay = can('payments')
  useEffect(() => {
    if (!id) return
    Promise.all([
      read(supabase.from('players').select('id, full_name, first_name, last_name, name_check, birth_date, position, notes').eq('id', id).maybeSingle()),
      read(supabase.from('team_players').select('team_id, season_id, status, years_at_club, minutes_target, loan_club').eq('player_id', id)),
      read(supabase.from('teams').select('*').order('sort')),
      read(supabase.from('player_registrations').select('ifa_player_no, season_id').eq('player_id', id)),
      read(supabase.from('player_aliases').select('alias').eq('player_id', id)),
      seesPrivate ? supabase.from('player_private').select('id_number, address').eq('player_id', id).maybeSingle() : Promise.resolve({ data: null }),
      seesPrivate ? supabase.from('player_guardians').select('id, full_name, relation, phone').eq('player_id', id) : Promise.resolve({ data: [] }),
      seesContracts && season ? read(supabase.from('contracts').select('id').eq('player_id', id).eq('season_id', season.id).limit(1)) : Promise.resolve({ data: [] }),
    ]).then(([pl, sq, tm, reg, al, pr, gu, ct]) => {
      setContractId(((ct.data as { id: string }[] | null) ?? [])[0]?.id ?? null)
      setSquads((sq.data as Squad[]) ?? []); setTeams((tm.data as Team[]) ?? [])
      setIfa(((reg.data as { ifa_player_no: string | null }[]) ?? []).find(r => r.ifa_player_no)?.ifa_player_no ?? null)
      setAliases(((al.data as { alias: string }[]) ?? []).map(a => a.alias))
      setPriv(pr.data as typeof priv); setGuardians((gu.data as Guardian[]) ?? [])
      setP((pl.data as Player) ?? null)
    })
  }, [id, seesPrivate, seesContracts, season])
  if (p === undefined) return <Spinner />
  const back = <Link to="/players" className="mb-3 inline-flex items-center gap-1 text-sm font-semibold text-muted hover:text-text"><ChevronRight size={16} className="ltr:-scale-x-100" />{t('player.back')}</Link>
  if (!p) return <div>{back}<Card><Empty icon={<UserX size={20} />} title={t('player.notFound')}>{t('player.notFoundHint')}</Empty></Card></div>
  const age = ageOf(p.birth_date)
  const teamName = (tid: string) => teams.find(x => x.id === tid)?.name ?? ''
  const seasonLabel = (sid: string) => seasons.find(x => x.id === sid)?.label ?? ''
  return (
    <div>
      {back}
      <PageHeader title={p.full_name} pinDescription description={squads.map(s => teamName(s.team_id)).filter(Boolean).join(' · ') || undefined}
        actions={<>{can('contracts', 2) && <Button onClick={() => navigate(`/contracts/drafts/new?player=${p.id}`)}><FilePen size={16} />{t('cdr.forPlayer')}</Button>}{admin && <Button onClick={() => setEditName(true)}><Pencil size={16} />{t('player.nameEdit')}</Button>}<HelpButton className="hidden border border-line-2 bg-card text-text hover:border-text/40 lg:flex" /></>} />
      {admin && p.name_check && <div className="mb-5"><Alert tone="warn">{t('player.nameCheckHint')}</Alert></div>}
      {editName && <NameEditor p={p} onClose={() => setEditName(false)} onSaved={(first, last) => { setP({ ...p, first_name: first, last_name: last, full_name: `${first} ${last}`, name_check: false }); setEditName(false) }} />}
      <div className="grid gap-5 lg:grid-cols-2">
        <Card className="p-5">
          <h2 className="mb-1 text-lg font-bold">{t('player.details')}</h2>
          <dl>
            <Row label={t('players.born')}><span className="num">{date(p.birth_date) || '–'}</span></Row>
            <Row label={t('players.age')}><span className="num">{age ?? '–'}</span></Row>
            <Row label={t('players.ifaNo')}><span className="num">{ifa ?? '–'}</span></Row>
            {aliases.length > 0 && <Row label={t('player.aliases')}>{aliases.join(' · ')}</Row>}
          </dl>
        </Card>
        <Card className="p-5">
          <h2 className="mb-1 text-lg font-bold">{t('player.squads')}</h2>
          {squads.length === 0 ? <p className="py-3 text-muted">{t('squads.none')}</p> : squads.map(s => (
            <div key={s.team_id + s.season_id} className="border-b border-line py-3 last:border-0">
              <div className="flex flex-wrap items-center justify-between gap-2">
                <div className="font-bold">{teamName(s.team_id)} <span className="font-normal text-muted">· {t('player.season')} <bdi>{seasonLabel(s.season_id)}</bdi></span></div>
                <Badge tone={SQUAD_TONE[s.status]}>{t(`squad.${s.status}`)}</Badge>
              </div>
              <div className="mt-1 flex flex-wrap gap-x-5 gap-y-1 text-sm text-muted">
                {s.years_at_club != null && <span>{t('players.years')}: <span className="num font-semibold text-text">{s.years_at_club}</span></span>}
                {s.minutes_target != null && <span>{t('players.minutes')}: <span className="num font-semibold text-text">{pct(s.minutes_target)}</span></span>}
                {s.loan_club && <span>{t('player.loanClub')}: <span className="font-semibold text-text">{s.loan_club}</span></span>}
              </div>
            </div>
          ))}
        </Card>
        {seesPrivate && (
          <Card className="p-5">
            <h2 className="flex items-center gap-2 text-lg font-bold"><Lock size={16} className="text-muted" />{t('player.private')}</h2>
            <p className="mb-1 text-sm text-muted">{t('player.privateHint')}</p>
            <dl>
              <Row label={t('player.idNumber')}><span className="num">{priv?.id_number ?? t('player.none')}</span></Row>
              <Row label={t('player.address')}>{priv?.address ?? t('player.none')}</Row>
              <Row label={t('player.guardians')}>{guardians.length ? guardians.map(g => <div key={g.id}>{g.full_name}{g.phone && <span className="num ms-2 font-normal text-muted">{g.phone}</span>}</div>) : t('player.none')}</Row>
            </dl>
          </Card>
        )}
        {(seesContracts || seesPay) && (
          <Card data-tour="player-money" className="p-5">
            <h2 className="text-lg font-bold">{t('player.contract')}</h2>
            {seesContracts && !contractId && <p className="mt-2 text-[15px] text-muted">{t('player.noContract')}</p>}
            <div className="mt-2 flex flex-wrap gap-2">
              {seesContracts && contractId && <Link to={`/contracts/${contractId}`} className="inline-flex h-10 items-center gap-2 rounded-lg border border-line-2 px-4 text-sm font-semibold hover:border-text/40"><FileSignature size={16} />{t('player.toContract')}</Link>}
              {seesPay && <Link to={`/payments?player=${p.id}`} className="inline-flex h-10 items-center gap-2 rounded-lg border border-line-2 px-4 text-sm font-semibold hover:border-text/40"><Banknote size={16} />{t('player.toPayments')}</Link>}
            </div>
          </Card>
        )}
      </div>
    </div>
  )
}
