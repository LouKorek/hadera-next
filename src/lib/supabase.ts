import { createClient } from '@supabase/supabase-js'

export const SUPABASE_URL = import.meta.env.VITE_SUPABASE_URL as string
export const SUPABASE_KEY = import.meta.env.VITE_SUPABASE_KEY as string
export const configured = !!(SUPABASE_URL && SUPABASE_KEY)

export const supabase = createClient(SUPABASE_URL || 'http://localhost:54321', SUPABASE_KEY || 'not-set', {
  auth: { persistSession: true, autoRefreshToken: true },
})

/** Logins are usernames; Supabase Auth needs an email, so each username maps to an internal address that never receives mail. */
export const usernameToEmail = (u: string) => `${u.trim().toLowerCase()}@users.haderanext.app`
export const USERNAME_RE = /^[a-z0-9._-]{3,32}$/   // matches "dana.levi" and "lou_k"; not "Da" or "דנה"

export type Role = 'owner' | 'admin' | 'finance' | 'board' | 'dept_manager' | 'coach' | 'scout' | 'sporting' | 'team_manager' | 'medical' | 'observer'
/** the user types, in the order the Users screen offers them (the database's role_order()) */
export const ROLES: Role[] = ['owner', 'admin', 'finance', 'board', 'dept_manager', 'coach', 'scout', 'sporting', 'team_manager', 'medical', 'observer']
export type Status = 'pending' | 'active' | 'locked'

export interface Profile {
  id: string; username: string; full_name: string | null; phone: string | null; role: Role; status: Status; lang: string
  org_id: string | null; project_id: string | null; department_ids: string[]; team_ids: string[]; tours_seen: string[]
  invite_expires_at: string | null; invite_accepted_at: string | null; approved_at: string | null; last_seen_at: string | null; created_at: string
}
/** the columns a signed-in user may read (the invite token itself is never readable) */
export const PROFILE_COLS = 'id, username, full_name, phone, role, status, lang, org_id, project_id, department_ids, team_ids, tours_seen, invite_expires_at, invite_accepted_at, approved_at, last_seen_at, created_at'

export interface Project { id: string; name: string; slug: string; timezone: string; sharepoint_root: string | null; settings: Record<string, unknown> | null }
export interface Season { id: string; project_id: string; label: string; starts_on: string; ends_on: string; is_current: boolean }
export interface Department { id: string; code: string; name: string; sort: number }
export interface Team { id: string; department_id: string; name: string; age_group: string | null; league: string | null; ifa_team_no: string | null; sort: number; is_active: boolean }
