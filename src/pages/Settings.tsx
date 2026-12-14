import { useCallback, useEffect, useState, type FormEvent } from 'react'
import { supabase, type Department, type Team } from '../lib/supabase'
import { read } from '../lib/data'
import { useAuth } from '../lib/auth'
import { Alert, Badge, Button, Card, Field, Input, Modal, PageHeader, Spinner, Td, Th } from '../components/ui'
import { TableFrame } from '../components/frame'
import { HelpButton } from '../layouts/AppShell'
import { date, t, tErr } from '../i18n'

function TeamForm({ team, onClose, onSaved }: { team: Team; onClose: () => void; onSaved: () => void }) {
  const [league, setLeague] = useState(team.league ?? '')
  const [age, setAge] = useState(team.age_group ?? '')
  const [no, setNo] = useState(team.ifa_team_no ?? '')
  const [active, setActive] = useState(team.is_active)
  const [err, setErr] = useState<string | null>(null)
  const [busy, setBusy] = useState(false)
  async function submit(e: FormEvent) {
    e.preventDefault(); setErr(null); setBusy(true)
    const { error } = await supabase.from('teams').update({ league: league.trim() || null, age_group: age.trim() || null, ifa_team_no: no.trim() || null, is_active: active }).eq('id', team.id)
    setBusy(false)
    if (error) return setErr(tErr(error))
    onSaved()
  }
  return (
    <Modal open onClose={onClose} title={t('settings.editTeam', { name: team.name })}
      footer={<><Button onClick={onClose}>{t('common.cancel')}</Button><Button variant="primary" loading={busy} onClick={e => submit(e as unknown as FormEvent)}>{t('common.save')}</Button></>}>
      <form onSubmit={submit} className="space-y-4">
        {err && <Alert>{err}</Alert>}
        <Field label={t('settings.league')}><Input value={league} onChange={e => setLeague(e.target.value)} /></Field>
        <div className="grid gap-4 sm:grid-cols-2">
          <Field label={t('settings.ageGroup')}><Input value={age} onChange={e => setAge(e.target.value)} /></Field>
          <Field label={t('overview.ifaNo')}><Input dir="ltr" className="text-end" inputMode="numeric" value={no} onChange={e => setNo(e.target.value)} /></Field>
        </div>
        <label className="flex min-h-11 items-center gap-2.5"><input type="checkbox" className="h-5 w-5 accent-[var(--color-brand)]" checked={active} onChange={e => setActive(e.target.checked)} /><span>{t('settings.active')}</span></label>
      </form>
    </Modal>
  )
}

export default function SettingsPage() {
  const { seasons } = useAuth()
  const [teams, setTeams] = useState<Team[] | null>(null)
  const [deps, setDeps] = useState<Department[]>([])
  const [edit, setEdit] = useState<Team | null>(null)
  const load = useCallback(async () => {
    const [tm, dp] = await Promise.all([read(supabase.from('teams').select('*').order('sort')), read(supabase.from('departments').select('*').order('sort'))])
    setTeams((tm.data as Team[]) ?? []); setDeps((dp.data as Department[]) ?? [])
  }, [])
  useEffect(() => { load() }, [load])
  if (!teams) return <Spinner />
  const depName = (id: string) => deps.find(d => d.id === id)?.name ?? ''
  return (
    <div>
      <PageHeader eyebrow={t('nav.group.system')} title={t('settings.title')} description={t('settings.desc')}
        actions={<HelpButton className="hidden border border-line-2 bg-card text-text hover:border-text/40 lg:flex" />} />
      <div className="grid gap-5 xl:grid-cols-[minmax(0,3fr)_minmax(0,2fr)]">
        <Card data-tour="settings-teams" className="p-5">
          <h2 className="mb-3 text-lg font-bold">{t('settings.teams')}</h2>
          <TableFrame label={t('frame.table', { name: t('settings.teams') })} className="rounded-lg border border-line">
            <table className="w-full min-w-[560px] text-[14.5px]">
              <thead className="bg-paper/70"><tr><Th>{t('overview.team')}</Th><Th>{t('overview.department')}</Th><Th>{t('overview.league')}</Th><Th>{t('overview.ifaNo')}</Th><Th /></tr></thead>
              <tbody>
                {teams.map(tm => (
                  <tr key={tm.id} className="border-t border-line">
                    <Td className="font-bold">{tm.name}{!tm.is_active && <span className="ms-2"><Badge>{t('settings.inactive')}</Badge></span>}</Td>
                    <Td>{depName(tm.department_id)}</Td><Td>{tm.league ?? '–'}</Td><Td><span className="num">{tm.ifa_team_no ?? '–'}</span></Td>
                    <Td><div className="flex justify-end"><Button size="sm" onClick={() => setEdit(tm)}>{t('common.edit')}</Button></div></Td>
                  </tr>
                ))}
              </tbody>
            </table>
          </TableFrame>
        </Card>
        <Card className="p-5">
          <h2 className="mb-1 text-lg font-bold">{t('settings.seasons')}</h2>
          {seasons.map(s => (
            <div key={s.id} className="flex flex-wrap items-center justify-between gap-2 border-b border-line py-3 last:border-0">
              <div><div className="font-bold"><bdi>{s.label}</bdi></div><div className="text-sm text-muted"><span className="num">{date(s.starts_on)}</span> – <span className="num">{date(s.ends_on)}</span></div></div>
              {s.is_current && <Badge tone="good">{t('settings.current')}</Badge>}
            </div>
          ))}
        </Card>
      </div>
      {edit && <TeamForm team={edit} onClose={() => setEdit(null)} onSaved={() => { setEdit(null); load() }} />}
    </div>
  )
}
