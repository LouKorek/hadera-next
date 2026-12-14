import { useCallback, useEffect, useState, type FormEvent } from 'react'
import { Copy, Link2, Plus } from 'lucide-react'
import { supabase, PROFILE_COLS, ROLES, USERNAME_RE, type Profile, type Role, type Status } from '../lib/supabase'
import { read } from '../lib/data'
import { useAuth } from '../lib/auth'
import { Alert, Badge, Button, Card, Empty, Field, Input, Modal, PageHeader, Select, Spinner, Td, Th } from '../components/ui'
import { TableFrame } from '../components/frame'
import { HelpButton } from '../layouts/AppShell'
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

function UserForm({ user, canOwner, onClose, onSaved }: { user: Profile | null; canOwner: boolean; onClose: () => void; onSaved: (invite?: { name: string; token: string }) => void }) {
  const [name, setName] = useState(user?.full_name ?? '')
  const [username, setUsername] = useState(user?.username ?? '')
  const [phone, setPhone] = useState(user?.phone ?? '')
  const [role, setRole] = useState<Role>(user?.role ?? 'finance')
  const [status, setStatus] = useState<Status>(user?.status ?? 'active')
  const [err, setErr] = useState<string | null>(null)
  const [busy, setBusy] = useState(false)
  async function submit(e: FormEvent) {
    e.preventDefault(); setErr(null)
    if (!name.trim()) return setErr(t('err.name_required'))
    if (!user && !USERNAME_RE.test(username.trim().toLowerCase())) return setErr(t('err.username_format'))
    setBusy(true)
    if (user) {
      const { error } = await supabase.rpc('admin_update_user', { p_user: user.id, p_full_name: name, p_role: role, p_status: status, p_phone: phone || null, p_department_ids: user.department_ids, p_team_ids: user.team_ids })
      setBusy(false)
      if (error) return setErr(tErr(error))
      onSaved()
    } else {
      const { data, error } = await supabase.rpc('admin_create_user', { p_username: username, p_full_name: name, p_role: role, p_phone: phone || null })
      setBusy(false)
      if (error) return setErr(tErr(error))
      onSaved({ name: name.trim(), token: (data as { invite_token: string }).invite_token })
    }
  }
  return (
    <Modal open onClose={onClose} title={user ? t('users.editTitle', { name: user.full_name || user.username }) : t('users.new')}
      footer={<><Button onClick={onClose}>{t('common.cancel')}</Button><Button variant="primary" loading={busy} onClick={e => submit(e as unknown as FormEvent)}>{user ? t('common.save') : t('users.create')}</Button></>}>
      <form onSubmit={submit} className="space-y-4">
        {err && <Alert>{err}</Alert>}
        <Field label={t('users.name')} required><Input value={name} onChange={e => setName(e.target.value)} autoFocus={!user} /></Field>
        <div className="grid gap-4 sm:grid-cols-2">
          <Field label={t('users.username')} hint={!user ? t('users.usernameHint') : undefined} required>
            <Input dir="ltr" className="text-end" value={username} disabled={!!user} autoCapitalize="none" spellCheck={false} onChange={e => setUsername(e.target.value)} />
          </Field>
          <Field label={t('users.phone')}><Input dir="ltr" className="text-end" inputMode="tel" value={phone} onChange={e => setPhone(e.target.value)} /></Field>
        </div>
        <Field label={t('users.role')} hint={t(`role.${role}.hint` as Key)}>
          <Select value={role} onChange={e => setRole(e.target.value as Role)}>
            {ROLES.filter(r => r !== 'owner' || canOwner).map(r => <option key={r} value={r}>{t(`role.${r}`)}</option>)}
          </Select>
        </Field>
        {user && (
          <Field label={t('users.status')}>
            <Select value={status} onChange={e => setStatus(e.target.value as Status)}>
              {(['active', 'locked'] as const).map(s => <option key={s} value={s}>{t(`status.${s}`)}</option>)}
            </Select>
          </Field>
        )}
      </form>
    </Modal>
  )
}

export default function UsersPage() {
  const { profile } = useAuth()
  const [rows, setRows] = useState<Profile[] | null>(null)
  const [form, setForm] = useState<Profile | 'new' | null>(null)
  const [invite, setInvite] = useState<{ name: string; token: string } | null>(null)
  const [err, setErr] = useState<string | null>(null)
  const load = useCallback(async () => {
    const { data } = await read(supabase.from('profiles').select(PROFILE_COLS).order('created_at'))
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
              <thead><tr className="border-b border-line-2"><Th>{t('users.name')}</Th><Th>{t('users.username')}</Th><Th>{t('users.role')}</Th><Th>{t('users.status')}</Th><Th>{t('users.lastSeen')}</Th><Th /></tr></thead>
              <tbody>
                {rows.map(u => {
                  const waiting = !u.invite_accepted_at && !u.last_seen_at
                  const editable = u.role !== 'owner' || canOwner
                  return (
                    <tr key={u.id} className="border-b border-line last:border-0">
                      <Td className="font-bold">{u.full_name || u.username}{u.id === profile?.id && <span className="ms-2 text-xs font-normal text-muted">{t('users.you')}</span>}</Td>
                      <Td><bdi>{u.username}</bdi></Td>
                      <Td>{t(`role.${u.role}`)}</Td>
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
      {form && <UserForm user={form === 'new' ? null : form} canOwner={canOwner} onClose={() => setForm(null)} onSaved={inv => { setForm(null); load(); if (inv) setInvite(inv) }} />}
      {invite && <InviteLink name={invite.name} token={invite.token} onClose={() => setInvite(null)} />}
    </div>
  )
}
