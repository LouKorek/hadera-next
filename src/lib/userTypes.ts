// The user types of the Users screen: their scope, the title shown with the department or teams, and the plain-language
// summary of what a type sees. The levels come from the database (role_matrix(), built from role_level() itself), so the
// screen and the database cannot drift; the scope kinds below only decide which pickers the form shows (the database
// refuses a scoped type without its scope either way).
import type { Department, Profile, Role, Team } from './supabase'
import { t, type Key } from '../i18n'

export type ScopeKind = 'all' | 'scoped' | 'teams' | 'optional'
export interface RoleRow { role: Role; scope: ScopeKind; levels: Record<string, number> }
export interface RoleMatrix { areas: string[]; roles: RoleRow[] }

/** the same as the database's role_scope(), for the pickers before the matrix has loaded */
export const SCOPE_OF: Record<Role, ScopeKind> = {
  owner: 'all', admin: 'all', finance: 'all', board: 'all', scout: 'all', sporting: 'all',
  dept_manager: 'scoped', coach: 'scoped', team_manager: 'teams', medical: 'optional', observer: 'optional',
}
export const scopeOf = (m: RoleMatrix | null, r: Role): ScopeKind => m?.roles.find(x => x.role === r)?.scope ?? SCOPE_OF[r]
/** a scoped type without its scope cannot be saved */
export const scopeMissing = (kind: ScopeKind, deps: string[], teams: string[]) =>
  (kind === 'scoped' && deps.length + teams.length === 0) || (kind === 'teams' && teams.length === 0)

/** The screens that exist today: what "does not see" is about. The areas of modules not built yet are listed apart. */
// (transfers: the screen of today is built from the contract clauses and opens with contracts; the area itself is a later module)
export const LIVE_AREAS = ['players', 'squads', 'contracts', 'deadlines', 'payments', 'documents', 'private', 'review', 'assistant', 'reports', 'files', 'sync', 'users', 'settings']
const LIVE = new Set(LIVE_AREAS)

/** The title of a user in the list: the type with its department or teams ("מנהל מחלקת נוער · חטיבה עליונה", "צוות אימון – בוגרים"). */
export function userTitle(p: Pick<Profile, 'role' | 'department_ids' | 'team_ids'>, deps: Department[], teams: Team[]): string {
  const type = t(`role.${p.role}` as Key)
  if (SCOPE_OF[p.role] === 'all') return type
  const dn = deps.filter(d => p.department_ids.includes(d.id)).map(d => d.name)
  const tn = teams.filter(x => p.team_ids.includes(x.id)).map(x => x.name)
  if (p.role === 'dept_manager' && dn.length === 1 && tn.length === 0 && dn[0].startsWith('מחלקת')) return t('users.title.dept', { dept: dn[0] })
  const list = [...dn, ...tn]
  return list.length ? t('users.title.with', { type, list: list.join(', ') }) : type
}

export interface Summary { edits: string[]; sees: string[]; notSees: string[]; soon: string[]; limitedDates: boolean }
/** What a type sees, in words: the levels of the type, with a user's own overrides on top (as user_level() reads them). */
export function summarize(levels: Record<string, number>, overrides: Record<string, number> = {}): Summary {
  const lv = (a: string) => {
    const own = (x: string) => overrides[x] ?? levels[x] ?? 0
    return a === 'deadlines' ? Math.max(own('deadlines'), own('contracts')) : own(a)
  }
  const name = (a: string) => t(`area.${a}` as Key)
  const areas = Object.keys(levels)
  // whoever sees contracts sees their dates too: the dates are named apart only when they come without the contracts
  const limitedDates = lv('deadlines') > 0 && lv('contracts') === 0
  const live = areas.filter(a => LIVE.has(a) && !(a === 'deadlines' && lv('contracts') > 0)).sort((x, y) => LIVE_AREAS.indexOf(x) - LIVE_AREAS.indexOf(y))
  return {
    limitedDates,
    edits: live.filter(a => lv(a) >= 2).map(name),
    sees: live.filter(a => lv(a) === 1).map(name),
    notSees: live.filter(a => lv(a) === 0).map(a => (a === 'deadlines' ? t('nav.deadlines') : name(a))),
    soon: areas.filter(a => !LIVE.has(a) && lv(a) > 0).map(a => `${name(a)} (${t(lv(a) >= 2 ? 'users.sum.lv2' : 'users.sum.lv1')})`),
  }
}
