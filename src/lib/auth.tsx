import { createContext, useCallback, useContext, useEffect, useRef, useState, type ReactNode } from 'react'
import type { Session } from '@supabase/supabase-js'
import { supabase, PROFILE_COLS, type Profile, type Project, type Season } from './supabase'
import { read, setCacheUser, forgetCache, checkAccess } from './data'
import { accessFingerprint } from './offline/cacheCore'
import { pushLeave, pushSettle } from './push'
import { forgetOutbox, pendingCount } from './outbox'
import { t } from '../i18n'

/** The session kept on this device, when it cannot be renewed because there is no network: enough to show the kept copies. */
function storedSession(): Session | null {
  try {
    const key = (supabase.auth as unknown as { storageKey?: string }).storageKey
    const raw = key ? localStorage.getItem(key) : null
    const s = raw ? JSON.parse(raw) as Session : null
    return s?.user?.id ? s : null
  } catch { return null }
}

interface AuthState {
  loading: boolean
  session: Session | null
  profile: Profile | null
  project: Project | null
  seasons: Season[]
  season: Season | null
  /** My level per content area: 0 none, 1 view, 2 edit */
  access: Record<string, number>
  can: (area: string, level?: 1 | 2) => boolean
  refresh: () => Promise<void>
  signOut: () => Promise<void>
}
const Ctx = createContext<AuthState | null>(null)

export function AuthProvider({ children }: { children: ReactNode }) {
  const [loading, setLoading] = useState(true)
  const [session, setSession] = useState<Session | null>(null)
  const [profile, setProfile] = useState<Profile | null>(null)
  const [project, setProject] = useState<Project | null>(null)
  const [seasons, setSeasons] = useState<Season[]>([])
  const [access, setAccess] = useState<Record<string, number>>({})
  const currentUser = useRef<string | null>(null)

  const load = useCallback(async (s: Session | null) => {
    setSession(s)
    if (!s) { setProfile(null); setProject(null); setSeasons([]); setAccess({}); setLoading(false); return }
    await setCacheUser(s.user.id)
    if (navigator.onLine !== false) {
      // the user's rights, fresh: if they changed since his reads were kept (a right or a team taken away), the kept
      // reads go before anything is shown; and a push subscription left on the device by a sign-out without network goes
      const [fp, fa] = await Promise.all([supabase.from('profiles').select('role, team_ids, department_ids').eq('id', s.user.id).maybeSingle(), supabase.rpc('my_access')])
      if (!fp.error && !fa.error && fp.data) await checkAccess(accessFingerprint(fp.data as Profile, fa.data as Record<string, number> | null))
      void pushSettle(s.user.id)
    }
    const { data: p } = await read(supabase.from('profiles').select(PROFILE_COLS).eq('id', s.user.id).maybeSingle())
    const me = p as Profile | null
    setProfile(me)
    if (me && me.status === 'active') {
      if (navigator.onLine !== false) supabase.rpc('touch_last_seen').then(() => {})
      const [{ data: pr }, { data: se }, { data: ac }] = await Promise.all([
        read(supabase.from('projects').select('*').eq('id', me.project_id).maybeSingle()),
        read(supabase.from('seasons').select('*').eq('project_id', me.project_id).order('label')),
        read(supabase.rpc('my_access')),
      ])
      setProject(pr as Project | null)
      setSeasons((se as Season[]) ?? [])
      setAccess((ac as Record<string, number>) ?? {})
    }
    setLoading(false)
  }, [])

  useEffect(() => {
    supabase.auth.getSession().then(({ data, error }) => {
      // no network and the sign-in could not be renewed: open on the kept copies of the last user, and try again when the network returns
      const s = data.session ?? (error && (error as { status?: number }).status === 0 ? storedSession() : null)
      currentUser.current = s?.user.id ?? null
      load(s)
    })
    // Supabase re-emits SIGNED_IN whenever the tab regains focus. Only a real change of user may reload the app,
    // otherwise every open form would be lost when someone switches tabs.
    const { data: sub } = supabase.auth.onAuthStateChange((evt, s) => {
      const prev = currentUser.current
      const next = s?.user.id ?? null
      if (evt === 'SIGNED_OUT') void forgetCache(prev)
      if (evt === 'SIGNED_OUT' || (evt === 'SIGNED_IN' && next !== prev)) { currentUser.current = next; setLoading(true); load(s) }
      else setSession(s)
    })
    // the network is back: renew the sign-in (it may have been opened from the kept session)
    const back = () => { supabase.auth.getSession().then(({ data, error }) => { if (data.session) setSession(data.session); else if (!error) load(null) }) }
    window.addEventListener('online', back)
    return () => { sub.subscription.unsubscribe(); window.removeEventListener('online', back) }
  }, [load])

  const value: AuthState = {
    loading, session, profile, project, seasons, access,
    season: seasons.find(s => s.is_current) ?? seasons[seasons.length - 1] ?? null,
    can: (area, level = 1) => profile?.role === 'owner' || (access[area] ?? 0) >= level,
    refresh: async () => { const { data } = await supabase.auth.getSession(); await load(data.session) },
    // sign-out takes the kept copies and the waiting writes of this user off the device; writes not yet sent are asked about first
    signOut: async () => {
      const n = await pendingCount()
      if (n > 0 && !window.confirm(t('offline.signOutPending', { n }))) return
      const id = session?.user.id ?? null
      await forgetOutbox(id)
      await forgetCache(id)
      // this device stops getting the user's pushes, while the session still lets it say so (a short wait at most)
      await pushLeave(id)
      await supabase.auth.signOut()
    },
  }
  return <Ctx.Provider value={value}>{children}</Ctx.Provider>
}

export function useAuth() {
  const c = useContext(Ctx)
  if (!c) throw new Error('useAuth outside provider')
  return c
}
export const isAdmin = (p: Profile | null) => !!p && p.status === 'active' && (p.role === 'owner' || p.role === 'admin')
