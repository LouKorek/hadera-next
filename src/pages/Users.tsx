import { useCallback, useEffect, useState, type FormEvent, type ReactNode } from 'react'
import { Check, Copy, Link2, Plus } from 'lucide-react'
import { supabase, PROFILE_COLS, ROLES, USERNAME_RE, type Department, type Profile, type Role, type Status, type Team } from '../lib/supabase'
import { read } from '../lib/data'
import { useAuth } from '../lib/auth'
import { Alert, Badge, Button, Card, Empty, Field, Input, Modal, PageHeader, Select, Spinner, Td, Th, cx } from '../components/ui'
import { TableFrame } from '../components/frame'
import { HelpButton } from '../layouts/AppShell'
import { scopeMissing, scopeOf, summarize, userTitle, type RoleMatrix, type ScopeKind } from '../lib/userTypes'
import { date, t, tErr, type Key } from '../i18n'

const STATUS_TONE: Record<Status, 'good' | 'warn' | 'bad'> = { active: 'good', pending: 'warn', locked: 'bad' }
const inviteUrl = (token: string) => `${window.location.origin}/welcome/${token}`

function InviteLink({ name, token, onClose }: { name: string; token: string; onClose: () => void }) {
  const [copied, setCopied] = useState(false)
  const url = inviteUrl(token)
  return (
    <Modal open onClose={onClose} title={t('users.inviteTitle', { name })} footer={<Button onClick={onClose}>{t('common.close')}</Button>}>
      <p className="text-[15px] text-muted">{t('users.inviteHint')}</p>
      <div className="mt-4 flex items-center gap-2">
        <Input readOnly dir="ltr" value={url} onFocus={e => e.target.select()} className="text-[13px]" />
        <Button variant="dark" onClick={async () => { try { await navigator.clipboard.writeText(url); setCopied(true) } catch { /* the field is selectable by hand */ } }}><Copy size={15} />{t(copied ? 'common.copied' : 'common.copy')}</Button>
      </div>
    </Modal>
  )
}

/** The club's departments and teams, and the user types with what each sees (from the database). */
interface Club { deps: Department[]; teams: Team[]; matrix: RoleMatrix | null; access: { user_id: string; area: string; level: number }[] }

const chip = (on: boolean) => cx('inline-flex min-h-10 items-center gap-1.5 rounded-full border px-3.5 text-sm font-semibold transition-colors',
  on ? 'border-ink bg-ink text-white' : 'border-line-2 bg-card text-text hover:border-text/40')

/** The type picker: every type by its name, with one line on what it sees. */
function TypePicker({ value, onChange, canOwner, disabled }: { value: Role | null; onChange: (r: Role) => void; canOwner: boolean; disabled: boolean }) {
  return (
    <div role="radiogroup" aria-label={t('users.type')} className="grid gap-1.5 sm:grid-cols-2">
      {ROLES.filter(r => r !== 'owner' || canOwner || value === 'owner').map(r => {
        const on = r === value
        return (
          <button key={r} type="button" role="radio" aria-checked={on} disabled={disabled && !on} onClick={() => onChange(r)}
            className={cx('flex min-h-[3.25rem] items-start gap-2.5 rounded-lg border px-3 py-2 text-start transition-colors disabled:opacity-45',
              on ? 'border-ink bg-ink/5 ring-1 ring-ink' : 'border-line-2 bg-card hover:border-text/40')}>
            <span className={cx('mt-0.5 flex h-4.5 w-4.5 shrink-0 items-center justify-center rounded-full border', on ? 'border-ink bg-ink text-white' : 'border-line-2')}>{on && <Check size={12} strokeWidth={3} />}</span>
            <span className="min-w-0"><span className="block font-bold leading-snug">{t(`role.${r}` as Key)}</span><span className="block text-[12.5px] leading-snug text-muted">{t(`role.${r}.hint` as Key)}</span></span>
          </button>
        )
      })}
    </div>
  )
}

/** The departments and teams a scoped type sees. */
function ScopePicker({ role, kind, club, deps, teams, setDeps, setTeams }: { role: Role; kind: ScopeKind; club: Club; deps: string[]; teams: string[]; setDeps: (x: string[]) => void; setTeams: (x: string[]) => void }) {
  const flip = (list: string[], id: string) => list.includes(id) ? list.filter(x => x !== id) : [...list, id]
  const showDeps = kind !== 'teams', showTeams = !(role === 'dept_manager' && teams.length === 0)
  const label = role === 'dept_manager' ? 'users.scope.dept' : kind === 'teams' ? 'users.scope.team' : kind === 'scoped' ? 'users.scope.coach' : 'users.scope.optional'
  const hint = role === 'dept_manager' ? 'users.scope.deptHint' : kind === 'teams' ? 'users.scope.teamHint' : kind === 'scoped' ? 'users.scope.coachHint' : 'users.scope.optionalHint'
  const missing = scopeMissing(kind, deps, teams)
  return (
    <fieldset data-tour="users-scope" className={cx('rounded-lg border p-3.5', missing ? 'border-danger/50 bg-danger-soft/40' : 'border-line')}>
      <legend className="px-1 text-[13px] font-semibold">{t(label as Key)}{kind !== 'optional' && <span className="text-danger"> *</span>}</legend>
      <p className="mb-2.5 text-xs text-muted">{t(hint as Key)}</p>
      {showDeps && <div className="mb-2"><div className="mb-1.5 text-xs font-semibold text-muted">{t('users.scope.departments')}</div>
        <div className="flex flex-wrap gap-1.5">{club.deps.map(d => <button key={d.id} type="button" role="checkbox" aria-checked={deps.includes(d.id)} onClick={() => setDeps(flip(deps, d.id))} className={chip(deps.includes(d.id))}>{deps.includes(d.id) && <Check size={14} />}{d.name}</button>)}</div></div>}
      {showTeams && <div><div className="mb-1.5 text-xs font-semibold text-muted">{t('users.scope.teams')}</div>
        <div className="flex flex-wrap gap-1.5">{club.teams.map(x => <button key={x.id} type="button" role="checkbox" aria-checked={teams.includes(x.id)} onClick={() => setTeams(flip(teams, x.id))} className={chip(teams.includes(x.id))}>{teams.includes(x.id) && <Check size={14} />}{x.name}</button>)}</div></div>}
      {missing && <p role="alert" className="mt-2.5 text-xs font-semibold text-danger">{t('users.scope.required')}</p>}
    </fieldset>
  )
}

function Line({ label, children, tone }: { label: string; children: ReactNode; tone?: 'good' | 'muted' | 'bad' }) {
  return (
    <div className="flex gap-3 border-t border-line py-2 first:border-0 first:pt-0 last:pb-0">
      <dt className={cx('w-20 shrink-0 text-[13px] font-bold', tone === 'bad' ? 'text-danger' : tone === 'good' ? 'text-good' : 'text-muted')}>{label}</dt>
      <dd className="min-w-0 flex-1 text-[14px] leading-relaxed">{children}</dd>
    </div>
  )
}

/** What a type sees, in plain words: built from role_matrix() (and the user's own overrides), before saving. */
function TypeSummary({ role, kind, club, deps, teams, overrides }: { role: Role; kind: ScopeKind; club: Club; deps: string[]; teams: string[]; overrides?: Record<string, number> }) {
  const row = club.matrix?.roles.find(r => r.role === role)
  if (!row) return <Alert tone="info">{t('users.sum.noMatrix')}</Alert>
  const s = summarize(row.levels, overrides)
  const names = [...club.deps.filter(d => deps.includes(d.id)).map(d => d.name), ...club.teams.filter(x => teams.includes(x.id)).map(x => x.name)]
  const where = kind === 'all' || (kind === 'optional' && names.length === 0) ? t('users.sum.all') : names.length ? names.join(', ') : t('users.sum.none')
  const own = Object.entries(overrides ?? {})
  const list = (xs: string[]) => xs.length ? xs.join(' · ') : t('users.sum.nothing')
  return (
    <div data-tour="users-summary" className="rounded-lg bg-paper/70 p-3.5">
      <h3 className="mb-2 text-[15px] font-bold">{t('users.sum.title', { type: t(`role.${role}` as Key) })}</h3>
      <dl>
        <Line label={t('users.sum.where')} tone={where === t('users.sum.none') ? 'bad' : undefined}>{where}</Line>
        <Line label={t('users.sum.edits')} tone="good">{list(s.edits)}</Line>
        <Line label={t('users.sum.sees')}>{list(s.sees)}</Line>
        <Line label={t('users.sum.notSees')} tone="bad">{list(s.notSees)}</Line>
        {s.soon.length > 0 && <Line label={t('users.sum.soon')} tone="muted">{s.soon.join(' · ')}</Line>}
      </dl>
      {s.limitedDates && <p className="mt-2 text-xs text-muted">{t('users.sum.deadlines')}</p>}
      {role === 'team_manager' && <p className="mt-2 text-xs text-muted">{t('users.sum.tmDocs')}</p>}
      {own.length > 0 && <p className="mt-2 text-xs text-muted">{t('users.sum.overrides')} {own.map(([a, l]) => `${t(`area.${a}` as Key)}: ${t(`users.sum.lv${l}` as Key)}`).join(' · ')}</p>}
    </div>
  )
}

function UserForm({ user, me, canOwner, club, onClose, onSaved }: { user: Profile | null; me: string | undefined; canOwner: boolean; club: Club; onClose: () => void; onSaved: (invite?: { name: string; token: string }) => void }) {
  const [name, setName] = useState(user?.full_name ?? '')
  const [username, setUsername] = useState(user?.username ?? '')
  const [phone, setPhone] = useState(user?.phone ?? '')
  // a new user starts with no type: it is chosen on purpose, and its summary is read before saving
  const [role, setRole] = useState<Role | null>(user?.role ?? null)
  const [status, setStatus] = useState<Status>(user?.status ?? 'active')
  const [deps, setDeps] = useState<string[]>(user?.department_ids ?? [])
  const [teams, setTeams] = useState<string[]>(user?.team_ids ?? [])
  const [err, setErr] = useState<string | null>(null)
  const [busy, setBusy] = useState(false)
  const self = !!user && user.id === me
  const kind: ScopeKind = role ? scopeOf(club.matrix, role) : 'all'
  // a team manager is given teams; a type that sees every team keeps none (the database clears it the same way)
  const sendDeps = kind === 'all' || kind === 'teams' ? [] : deps
  const sendTeams = kind === 'all' ? [] : teams
  const missing = !role || scopeMissing(kind, sendDeps, sendTeams)
  const overrides = user ? Object.fromEntries(club.access.filter(a => a.user_id === user.id).map(a => [a.area, a.level])) : undefined
  async function submit(e: FormEvent) {
    e.preventDefault(); setErr(null)
    if (!name.trim()) return setErr(t('err.name_required'))
    if (!user && !USERNAME_RE.test(username.trim().toLowerCase())) return setErr(t('err.username_format'))
    if (!role) return setErr(t('err.role_required'))
    if (missing) return setErr(t('err.scope_required'))
    setBusy(true)
    if (user) {
      const { error } = await supabase.rpc('admin_update_user', { p_user: user.id, p_full_name: name, p_role: role, p_status: status, p_phone: phone || null, p_department_ids: sendDeps, p_team_ids: sendTeams })
      setBusy(false)
      if (error) return setErr(tErr(error))
      onSaved()
    } else {
      const { data, error } = await supabase.rpc('admin_create_user', { p_username: username, p_full_name: name, p_role: role, p_phone: phone || null, p_department_ids: sendDeps, p_team_ids: sendTeams })
      setBusy(false)
      if (error) return setErr(tErr(error))
      onSaved({ name: name.trim(), token: (data as { invite_token: string }).invite_token })
    }
  }
  return (
    <Modal open onClose={onClose} wide title={user ? t('users.editTitle', { name: user.full_name || user.username }) : t('users.new')}
      footer={<><Button onClick={onClose}>{t('common.cancel')}</Button><Button variant="primary" loading={busy} disabled={missing} onClick={e => submit(e as unknown as FormEvent)}>{user ? t('common.save') : t('users.create')}</Button></>}>
      <form onSubmit={submit} className="space-y-4">
        {err && <Alert>{err}</Alert>}
        <Field label={t('users.name')} required><Input value={name} onChange={e => setName(e.target.value)} autoFocus={!user} /></Field>
        <div className="grid gap-4 sm:grid-cols-2">
          <Field label={t('users.username')} hint={!user ? t('users.usernameHint') : undefined} required>
            <Input dir="ltr" className="text-end" value={username} disabled={!!user} autoCapitalize="none" spellCheck={false} onChange={e => setUsername(e.target.value)} />
          </Field>
          <Field label={t('users.phone')}><Input dir="ltr" className="text-end" inputMode="tel" value={phone} onChange={e => setPhone(e.target.value)} /></Field>
        </div>
        <div>
          <div className="mb-1.5 text-[13px] font-semibold">{t('users.type')}<span className="text-danger"> *</span></div>
          <p className="mb-2 text-xs text-muted">{self ? t('users.ownType') : t('users.typeHint')}</p>
          <TypePicker value={role} canOwner={canOwner} disabled={self} onChange={r => {
            setRole(r)
            // on a phone the list is long: what the chosen type asks for (its scope) and sees comes into view
            setTimeout(() => document.querySelector('[data-tour=users-scope], [data-tour=users-summary]')?.scrollIntoView({ block: 'nearest', behavior: 'smooth' }), 60)
          }} />
        </div>
        {role && kind !== 'all' && <ScopePicker role={role} kind={kind} club={club} deps={kind === 'teams' ? [] : deps} teams={teams} setDeps={setDeps} setTeams={setTeams} />}
        {role && <TypeSummary role={role} kind={kind} club={club} deps={sendDeps} teams={sendTeams} overrides={overrides} />}
        {user && !self && (
          <Field label={t('users.status')}>
            <Select value={status} onChange={e => setStatus(e.target.value as Status)}>
              {(['active', 'locked'] as const).map(s => <option key={s} value={s}>{t(`status.${s}`)}</option>)}
            </Select>
          </Field>
        )}
        <button type="submit" hidden />
      </form>
    </Modal>
  )
}

/** Every type and what it sees, from the same matrix the database enforces. */
function TypesCard({ club }: { club: Club }) {
  if (!club.matrix) return null
  return (
    <Card data-tour="users-types" className="mt-5 p-5">
      <h2 className="text-lg font-bold">{t('users.types')}</h2>
      <p className="mb-3 text-sm text-muted">{t('users.typesHint')}</p>
      <div className="grid gap-3 lg:grid-cols-2">
        {club.matrix.roles.map(r => {
          const s = summarize(r.levels)
          return (
            <div key={r.role} className="rounded-lg border border-line p-3.5">
              <div className="font-bold">{t(`role.${r.role}` as Key)} <span className="text-sm font-normal text-muted">· {t(r.scope === 'all' ? 'users.sum.all' : r.scope === 'optional' ? 'users.scope.optional' : r.role === 'team_manager' ? 'users.scope.team' : r.role === 'dept_manager' ? 'users.scope.dept' : 'users.scope.coach')}</span></div>
              <dl className="mt-1.5">
                <Line label={t('users.sum.edits')} tone="good">{s.edits.join(' · ') || t('users.sum.nothing')}</Line>
                <Line label={t('users.sum.sees')}>{s.sees.join(' · ') || t('users.sum.nothing')}</Line>
                <Line label={t('users.sum.notSees')} tone="bad">{s.notSees.join(' · ') || t('users.sum.nothing')}</Line>
              </dl>
            </div>
          )
        })}
      </div>
    </Card>
  )
}

export default function UsersPage() {
  const { profile } = useAuth()
  const [rows, setRows] = useState<Profile[] | null>(null)
  const [club, setClub] = useState<Club>({ deps: [], teams: [], matrix: null, access: [] })
  const [form, setForm] = useState<Profile | 'new' | null>(null)
  const [invite, setInvite] = useState<{ name: string; token: string } | null>(null)
  const [err, setErr] = useState<string | null>(null)
  const load = useCallback(async () => {
    const [{ data, error }, dp, tm, mx, ac] = await Promise.all([
      read(supabase.from('profiles').select(PROFILE_COLS).order('created_at')),
      read(supabase.from('departments').select('*').order('sort')),
      read(supabase.from('teams').select('*').eq('is_active', true).order('sort')),
      read(supabase.rpc('role_matrix')),
      read(supabase.from('user_access').select('user_id, area, level')),
    ])
    if (error) setErr(tErr(error))
    setClub({ deps: (dp.data as Department[]) ?? [], teams: (tm.data as Team[]) ?? [], matrix: (mx.data as RoleMatrix | null) ?? null, access: (ac.data as Club['access']) ?? [] })
    setRows((data as unknown as Profile[]) ?? [])
  }, [])
  useEffect(() => { load() }, [load])
  async function newLink(u: Profile) {
    setErr(null)
    const { data, error } = await supabase.rpc('admin_issue_invite', { p_user: u.id })
    if (error) return setErr(tErr(error))
    setInvite({ name: u.full_name || u.username, token: data as string }); load()
  }
  if (!rows) return <Spinner />
  const canOwner = profile?.role === 'owner'
  return (
    <div data-fill>
      <PageHeader eyebrow={t('nav.group.system')} title={t('users.title')} description={t('users.desc')}
        actions={<><HelpButton className="hidden border border-line-2 bg-card text-text hover:border-text/40 lg:flex" /><Button variant="primary" onClick={() => setForm('new')}><Plus size={16} />{t('users.new')}</Button></>} />
      {err && <div className="mb-3"><Alert>{err}</Alert></div>}
      <Card data-tour="users-table" data-fill-grow>
        {rows.length === 0 ? <Empty icon={<Plus size={20} />} title={t('users.empty')} /> : (
          <TableFrame label={t('frame.table', { name: t('users.title') })}>
            <table className="w-full min-w-[720px] text-[14.5px]">
              <thead><tr className="border-b border-line-2"><Th>{t('users.name')}</Th><Th>{t('users.username')}</Th><Th>{t('users.type')}</Th><Th>{t('users.status')}</Th><Th>{t('users.lastSeen')}</Th><Th /></tr></thead>
              <tbody>
                {rows.map(u => {
                  const waiting = !u.invite_accepted_at && !u.last_seen_at
                  const editable = u.role !== 'owner' || canOwner
                  return (
                    <tr key={u.id} className="border-b border-line last:border-0">
                      <Td className="font-bold">{u.full_name || u.username}{u.id === profile?.id && <span className="ms-2 text-xs font-normal text-muted">{t('users.you')}</span>}</Td>
                      <Td><bdi>{u.username}</bdi></Td>
                      <Td>{userTitle(u, club.deps, club.teams)}</Td>
                      <Td><Badge tone={waiting && u.status === 'active' ? 'info' : STATUS_TONE[u.status]}>{waiting && u.status === 'active' ? t('users.invited') : t(`status.${u.status}`)}</Badge></Td>
                      <Td><span className="num text-muted">{u.last_seen_at ? date(u.last_seen_at) : t('common.never')}</span></Td>
                      <Td>
                        {editable && <div className="flex justify-end gap-1">
                          <Button size="sm" variant="ghost" onClick={() => newLink(u)}><Link2 size={14} />{t('users.newInvite')}</Button>
                          <Button size="sm" onClick={() => setForm(u)}>{t('common.edit')}</Button>
                        </div>}
                      </Td>
                    </tr>
                  )
                })}
              </tbody>
            </table>
          </TableFrame>
        )}
      </Card>
      <TypesCard club={club} />
      {form && <UserForm user={form === 'new' ? null : form} me={profile?.id} canOwner={canOwner} club={club} onClose={() => setForm(null)} onSaved={inv => { setForm(null); load(); if (inv) setInvite(inv) }} />}
      {invite && <InviteLink name={invite.name} token={invite.token} onClose={() => setInvite(null)} />}
    </div>
  )
}
