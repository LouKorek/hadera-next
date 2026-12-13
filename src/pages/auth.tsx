import { useEffect, useState, type FormEvent, type ReactNode } from 'react'
import { Link, useNavigate, useParams } from 'react-router-dom'
import { Clock, Lock } from 'lucide-react'
import { supabase, usernameToEmail } from '../lib/supabase'
import { useAuth } from '../lib/auth'
import { Alert, Button, Field, Input } from '../components/ui'
import { Crest, Stripes } from '../lib/brand'
import { t, tErr } from '../i18n'

function AuthFrame({ title, subtitle, children }: { title: string; subtitle?: ReactNode; children: ReactNode }) {
  return (
    <div className="grid min-h-full lg:grid-cols-[1.05fr_1fr]">
      <div className="relative hidden overflow-hidden bg-ink p-12 text-white lg:flex lg:flex-col">
        <Stripes className="absolute -top-10 bottom-[-40px] end-[-60px] w-56 opacity-90" />
        <div className="relative"><Crest size={84} /></div>
        <div className="relative mt-auto max-w-md">
          <div className="font-display text-lg font-bold text-white/70"><bdi>{t('app.name')}</bdi></div>
          <h2 className="mt-2 text-5xl font-extrabold leading-[1.1]">{t('app.club')}</h2>
          <p className="mt-4 text-[17px] leading-relaxed text-white/70">{t('app.tagline')}</p>
        </div>
      </div>
      <div className="flex items-center justify-center px-5 py-10 sm:px-10">
        <div className="w-full max-w-[400px]">
          <div className="mb-8 flex items-center gap-3 rounded-xl bg-ink px-4 py-3 text-white lg:hidden">
            <Crest size={40} />
            <div><div className="font-display font-bold"><bdi>{t('app.name')}</bdi></div><div className="text-xs text-white/60">{t('app.club')}</div></div>
          </div>
          <h1 className="text-3xl font-extrabold leading-tight">{title}</h1>
          {subtitle && <p className="mt-2 text-[15.5px] text-muted">{subtitle}</p>}
          <div className="mt-6">{children}</div>
        </div>
      </div>
    </div>
  )
}

export function LoginPage() {
  const [username, setUsername] = useState('')
  const [password, setPassword] = useState('')
  const [err, setErr] = useState<string | null>(null)
  const [busy, setBusy] = useState(false)
  async function submit(e: FormEvent) {
    e.preventDefault(); setErr(null); setBusy(true)
    const { error } = await supabase.auth.signInWithPassword({ email: usernameToEmail(username), password })
    if (error) setErr(t('login.bad'))
    setBusy(false)
  }
  return (
    <AuthFrame title={t('login.title')} subtitle={t('login.hint')}>
      <form onSubmit={submit} className="space-y-4">
        {err && <Alert>{err}</Alert>}
        <Field label={t('login.username')}><Input dir="ltr" className="text-end" autoFocus autoComplete="username" autoCapitalize="none" spellCheck={false} value={username} onChange={e => setUsername(e.target.value)} required /></Field>
        <Field label={t('login.password')}><Input dir="ltr" className="text-end" type="password" autoComplete="current-password" value={password} onChange={e => setPassword(e.target.value)} required /></Field>
        <Button variant="primary" type="submit" loading={busy} className="w-full">{t('login.submit')}</Button>
        <p className="text-sm text-muted">{t('login.noAccount')}</p>
      </form>
    </AuthFrame>
  )
}

interface Invite { state: 'ok' | 'unknown' | 'expired'; username?: string; full_name?: string; club?: string }
/** The invite link: the user sets their own password, then is signed in. Nobody else ever sees the password. */
export function WelcomePage() {
  const { token } = useParams()
  const nav = useNavigate()
  const [info, setInfo] = useState<Invite | null>(null)
  const [pw, setPw] = useState('')
  const [pw2, setPw2] = useState('')
  const [err, setErr] = useState<string | null>(null)
  const [busy, setBusy] = useState(false)
  useEffect(() => { supabase.rpc('invite_info', { p_token: token }).then(({ data }) => setInfo((data as Invite) ?? { state: 'unknown' })) }, [token])
  async function submit(e: FormEvent) {
    e.preventDefault(); setErr(null)
    if (pw.length < 8) return setErr(t('err.password_short'))
    if (pw !== pw2) return setErr(t('welcome.mismatch'))
    setBusy(true)
    const { data, error } = await supabase.rpc('accept_invite', { p_token: token, p_password: pw })
    if (error) { setErr(tErr(error)); setBusy(false); return }
    await supabase.auth.signOut()
    const { error: e2 } = await supabase.auth.signInWithPassword({ email: usernameToEmail((data as { username: string }).username), password: pw })
    setBusy(false)
    if (e2) nav('/login', { replace: true }); else window.location.replace('/')
  }
  if (!info) return <AuthFrame title={t('welcome.wait')}><span /></AuthFrame>
  if (info.state !== 'ok') return (
    <AuthFrame title={t(info.state === 'expired' ? 'welcome.expired' : 'welcome.used')} subtitle={t(info.state === 'expired' ? 'welcome.expiredHint' : 'welcome.usedHint')}>
      <Link to="/login" className="inline-flex h-10 items-center rounded-lg border border-line-2 px-4 text-sm font-semibold">{t('welcome.toLogin')}</Link>
    </AuthFrame>
  )
  return (
    <AuthFrame title={t('welcome.title', { name: info.full_name || info.username || '' })} subtitle={t('welcome.hint', { club: info.club ?? t('app.club') })}>
      <form onSubmit={submit} className="space-y-4">
        {err && <Alert>{err}</Alert>}
        <div className="rounded-lg bg-black/5 px-3 py-2 text-sm">{t('welcome.usernameIs')} <bdi className="font-bold">{info.username}</bdi></div>
        <Field label={t('welcome.password')} hint={t('welcome.passwordHint')}><Input dir="ltr" className="text-end" type="password" autoComplete="new-password" autoFocus value={pw} onChange={e => setPw(e.target.value)} required /></Field>
        <Field label={t('welcome.repeat')}><Input dir="ltr" className="text-end" type="password" autoComplete="new-password" value={pw2} onChange={e => setPw2(e.target.value)} required /></Field>
        <Button variant="primary" type="submit" loading={busy} className="w-full">{t('welcome.submit')}</Button>
      </form>
    </AuthFrame>
  )
}

export function PendingPage() {
  const { profile, signOut } = useAuth()
  const locked = profile?.status === 'locked'
  return (
    <AuthFrame title={t(locked ? 'pending.locked' : 'pending.waiting')} subtitle={t(locked ? 'pending.lockedHint' : 'pending.waitingHint')}>
      <div className="mb-5 flex h-12 w-12 items-center justify-center rounded-full bg-black/5 text-muted">{locked ? <Lock size={22} /> : <Clock size={22} />}</div>
      <Button onClick={signOut}>{t('common.signOut')}</Button>
    </AuthFrame>
  )
}
