import {
  LayoutGrid, ListChecks, Bot, FileSignature, Banknote, TrendingUp, CalendarClock, FolderLock, Users2, Shirt, ArrowLeftRight,
  ClipboardCheck, Dumbbell, Swords, Timer, Star, HeartPulse, BriefcaseBusiness, Receipt, Package, MapPinned, MessagesSquare,
  IdCard, Radar, BarChart3, FileSpreadsheet, Bell, FolderTree, RefreshCcw, UserCog, Settings, type LucideIcon,
} from 'lucide-react'
import type { Key } from '../i18n'

export interface NavItem {
  to: string
  label: Key
  icon: LucideIcon
  /** the build stage in which the screen opens; 0 = planned for later ("בקרוב") */
  stage: number
  /** what the screen will hold, shown until it is built */
  about?: Key
  /** content area that must be at least "view" for the item to show */
  area?: string
  adminOnly?: boolean
}
export interface NavGroup { label?: Key; items: NavItem[] }

/** The stage of the build that is live. A screen of a later stage shows "בבנייה". */
export const BUILD_STAGE = 9

export const NAV: NavGroup[] = [
  { items: [
    { to: '/', label: 'nav.overview', icon: LayoutGrid, stage: 1 },
    { to: '/review', label: 'nav.review', icon: ListChecks, stage: 6, about: 'soon.review', area: 'review' },
    { to: '/assistant', label: 'nav.assistant', icon: Bot, stage: 8, about: 'soon.assistant', area: 'assistant' },
  ] },
  { label: 'nav.group.contracts', items: [
    { to: '/contracts', label: 'nav.contracts', icon: FileSignature, stage: 4, about: 'soon.contracts', area: 'contracts' },
    { to: '/payments', label: 'nav.payments', icon: Banknote, stage: 5, about: 'soon.payments', area: 'payments' },
    { to: '/liabilities', label: 'nav.forecast', icon: TrendingUp, stage: 5, about: 'soon.forecast', area: 'payments' },
    // the dates: whoever sees contracts, or the dates alone (without sums: the area 'deadlines', which the database also opens to contracts)
    { to: '/deadlines', label: 'nav.deadlines', icon: CalendarClock, stage: 6, about: 'soon.deadlines', area: 'deadlines' },
    { to: '/documents', label: 'nav.documents', icon: FolderLock, stage: 3, about: 'soon.documents', area: 'documents' },
  ] },
  { label: 'nav.group.players', items: [
    { to: '/players', label: 'nav.players', icon: Users2, stage: 2, about: 'soon.players', area: 'players' },
    { to: '/squads', label: 'nav.squads', icon: Shirt, stage: 2, about: 'soon.squads', area: 'squads' },
    // built from the clauses of the contract files: whoever sees contracts sees it (the area 'transfers' alone does not open contracts)
    { to: '/transfers', label: 'nav.transfers', icon: ArrowLeftRight, stage: 6, about: 'soon.transfers', area: 'contracts' },
  ] },
  // the screens of later stages show to whoever the matrix gives their area (a coach sees training and matches coming)
  { label: 'nav.group.pro', items: [
    { to: '/attendance', label: 'nav.attendance', icon: ClipboardCheck, stage: 0, about: 'soon.attendance', area: 'attendance' },
    { to: '/training', label: 'nav.training', icon: Dumbbell, stage: 0, about: 'soon.training', area: 'training' },
    { to: '/matches', label: 'nav.matches', icon: Swords, stage: 0, about: 'soon.matches', area: 'matches' },
    { to: '/physical', label: 'nav.physical', icon: Timer, stage: 0, about: 'soon.physical', area: 'physical' },
    { to: '/evaluations', label: 'nav.evaluations', icon: Star, stage: 0, about: 'soon.evaluations', area: 'evaluations' },
    { to: '/medical', label: 'nav.medical', icon: HeartPulse, stage: 0, about: 'soon.medical', area: 'medical' },
  ] },
  { label: 'nav.group.club', items: [
    { to: '/staff', label: 'nav.staff', icon: BriefcaseBusiness, stage: 0, about: 'soon.staff', adminOnly: true },
    { to: '/dues', label: 'nav.dues', icon: Receipt, stage: 0, about: 'soon.dues', area: 'dues' },
    { to: '/equipment', label: 'nav.equipment', icon: Package, stage: 0, about: 'soon.equipment', area: 'equipment' },
    { to: '/facilities', label: 'nav.facilities', icon: MapPinned, stage: 0, about: 'soon.facilities', area: 'facilities' },
    { to: '/parents', label: 'nav.parents', icon: MessagesSquare, stage: 0, about: 'soon.parents', area: 'parents' },
    { to: '/registration', label: 'nav.registration', icon: IdCard, stage: 0, about: 'soon.registration', area: 'registration' },
    { to: '/scouting', label: 'nav.scouting', icon: Radar, stage: 0, about: 'soon.scouting', area: 'scouting' },
  ] },
  { label: 'nav.group.insights', items: [
    { to: '/dashboards', label: 'nav.dashboards', icon: BarChart3, stage: 0, about: 'soon.dashboards', area: 'dashboards' },
    { to: '/reports', label: 'nav.reports', icon: FileSpreadsheet, stage: 9, about: 'soon.reports', area: 'reports' },
  ] },
  { label: 'nav.group.system', items: [
    { to: '/notifications', label: 'nav.notifications', icon: Bell, stage: 7, about: 'soon.notifications' },
    { to: '/files', label: 'nav.files', icon: FolderTree, stage: 3, about: 'soon.files', area: 'files' },
    { to: '/sync', label: 'nav.sync', icon: RefreshCcw, stage: 3, about: 'soon.sync', adminOnly: true },
    { to: '/users', label: 'nav.users', icon: UserCog, stage: 1, adminOnly: true },
    { to: '/settings', label: 'nav.settings', icon: Settings, stage: 2, about: 'soon.settings', adminOnly: true },
  ] },
]
export const ALL_ITEMS = NAV.flatMap(g => g.items)
/** live now · being built in this run · planned for later */
export const stateOf = (i: NavItem): 'live' | 'building' | 'soon' => i.stage === 0 ? 'soon' : i.stage <= BUILD_STAGE ? 'live' : 'building'
