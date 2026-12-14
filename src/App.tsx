import { lazy, Suspense, type ComponentType } from 'react'
import { Navigate, Route, Routes, useLocation } from 'react-router-dom'
import { useAuth, isAdmin } from './lib/auth'
import { Spinner } from './components/ui'
import AppShell from './layouts/AppShell'
import { LoginPage, PendingPage, WelcomePage } from './pages/auth'
import { ComingSoon, Need } from './pages/misc'
import { ALL_ITEMS, stateOf } from './lib/nav'

// After a new deploy, a tab that was already open asks for page files that no longer exist.
// Reload once to pick up the new version instead of showing a blank screen.
function page<T extends ComponentType>(load: () => Promise<{ default: T }>) {
  return lazy(() => load().catch(err => {
    let reloaded = false
    try { reloaded = sessionStorage.getItem('haderanext.reloaded') === '1'; sessionStorage.setItem('haderanext.reloaded', '1') } catch { /* storage blocked */ }
    if (!reloaded) { window.location.reload(); return new Promise<{ default: T }>(() => {}) }
    throw err
  }))
}
const Overview = page(() => import('./pages/Overview'))
const UsersPage = page(() => import('./pages/Users'))
const PlayersPage = page(() => import('./pages/Players'))
const PlayerPage = page(() => import('./pages/Player'))
const SquadsPage = page(() => import('./pages/Squads'))
const SettingsPage = page(() => import('./pages/Settings'))
const FilesPage = page(() => import('./pages/Files'))
const SyncPage = page(() => import('./pages/Sync'))
const DocumentsPage = page(() => import('./pages/Documents'))
const ContractsPage = page(() => import('./pages/Contracts'))
const ContractPage = page(() => import('./pages/Contract'))
const ContractDraftsPage = page(() => import('./pages/ContractDrafts'))
const ContractDraftPage = page(() => import('./pages/ContractDraft'))
const PaymentsPage = page(() => import('./pages/Payments'))
const LiabilitiesPage = page(() => import('./pages/Liabilities'))
const ReviewPage = page(() => import('./pages/Review'))
const DeadlinesPage = page(() => import('./pages/Deadlines'))
const TransfersPage = page(() => import('./pages/Transfers'))
const NotificationsPage = page(() => import('./pages/Notifications'))
const AssistantPage = page(() => import('./pages/Assistant'))
const ReportsPage = page(() => import('./pages/Reports'))

export default function App() {
  const { loading, session, profile, can } = useAuth()
  const { pathname } = useLocation()

  // An invite link works before sign-in (and for someone signed in as another user).
  if (pathname.startsWith('/welcome/')) return <Routes><Route path="/welcome/:token" element={<WelcomePage />} /></Routes>
  if (loading) return <Spinner />
  if (!session) return (
    <Routes>
      <Route path="/login" element={<LoginPage />} />
      <Route path="*" element={<Navigate to="/login" replace />} />
    </Routes>
  )
  if (!profile || profile.status !== 'active') return <PendingPage />

  const admin = isAdmin(profile)
  return (
    <Routes>
      <Route element={<AppShell />}>
        <Route index element={<Suspense fallback={<Spinner />}><Overview /></Suspense>} />
        <Route path="users" element={<Need ok={admin}><Suspense fallback={<Spinner />}><UsersPage /></Suspense></Need>} />
        <Route path="players" element={<Need ok={can('players')}><Suspense fallback={<Spinner />}><PlayersPage /></Suspense></Need>} />
        <Route path="players/:id" element={<Need ok={can('players')}><Suspense fallback={<Spinner />}><PlayerPage /></Suspense></Need>} />
        <Route path="squads" element={<Need ok={can('squads')}><Suspense fallback={<Spinner />}><SquadsPage /></Suspense></Need>} />
        <Route path="settings" element={<Need ok={admin}><Suspense fallback={<Spinner />}><SettingsPage /></Suspense></Need>} />
        <Route path="files" element={<Need ok={can('files')}><Suspense fallback={<Spinner />}><FilesPage /></Suspense></Need>} />
        <Route path="sync" element={<Need ok={admin}><Suspense fallback={<Spinner />}><SyncPage /></Suspense></Need>} />
        <Route path="documents" element={<Need ok={can('documents')}><Suspense fallback={<Spinner />}><DocumentsPage /></Suspense></Need>} />
        <Route path="contracts" element={<Need ok={can('contracts')}><Suspense fallback={<Spinner />}><ContractsPage /></Suspense></Need>} />
        {/* the contract generator comes before contracts/:id, so "drafts" is not read as a contract */}
        <Route path="contracts/drafts" element={<Need ok={can('contracts')}><Suspense fallback={<Spinner />}><ContractDraftsPage /></Suspense></Need>} />
        <Route path="contracts/drafts/:id" element={<Need ok={can('contracts')}><Suspense fallback={<Spinner />}><ContractDraftPage /></Suspense></Need>} />
        <Route path="contracts/:id" element={<Need ok={can('contracts')}><Suspense fallback={<Spinner />}><ContractPage /></Suspense></Need>} />
        <Route path="payments" element={<Need ok={can('payments')}><Suspense fallback={<Spinner />}><PaymentsPage /></Suspense></Need>} />
        <Route path="review" element={<Need ok={can('review')}><Suspense fallback={<Spinner />}><ReviewPage /></Suspense></Need>} />
        <Route path="liabilities" element={<Need ok={can('payments')}><Suspense fallback={<Spinner />}><LiabilitiesPage /></Suspense></Need>} />
        <Route path="deadlines" element={<Need ok={can('deadlines')}><Suspense fallback={<Spinner />}><DeadlinesPage /></Suspense></Need>} />
        <Route path="transfers" element={<Need ok={can('contracts')}><Suspense fallback={<Spinner />}><TransfersPage /></Suspense></Need>} />
        {/* the assistant reads with the person's own rights; the usage tab inside it is for owner and admin */}
        <Route path="assistant" element={<Need ok={can('assistant')}><Suspense fallback={<Spinner />}><AssistantPage /></Suspense></Need>} />
        {/* the reports: the area "reports", and inside each report the rights of the screen it comes from */}
        <Route path="reports" element={<Need ok={can('reports')}><Suspense fallback={<Spinner />}><ReportsPage /></Suspense></Need>} />
        {/* everyone has notifications: each sees only their own, of the areas they may see */}
        <Route path="notifications" element={<Suspense fallback={<Spinner />}><NotificationsPage /></Suspense>} />
        {/* every screen of the system has an address from the first day; one that is not built yet says what it will hold */}
        {ALL_ITEMS.filter(i => stateOf(i) !== 'live').map(i => (
          <Route key={i.to} path={i.to.slice(1)} element={<Need ok={(!i.adminOnly || admin) && (!i.area || can(i.area))}><ComingSoon item={i} /></Need>} />
        ))}
        <Route path="*" element={<Navigate to="/" replace />} />
      </Route>
      <Route path="/login" element={<Navigate to="/" replace />} />
    </Routes>
  )
}
