import type { TourMap } from './tour'

/** Which tour belongs to the screen at this address. */
export function tourKey(path: string): string | null {
  const map: Record<string, string> = { '/': 'overview', '/users': 'users', '/players': 'players', '/squads': 'squads', '/settings': 'settings', '/files': 'files', '/sync': 'sync', '/documents': 'documents', '/contracts': 'contracts' }
  if (path === '/contracts/drafts') return 'contract-drafts'
  if (path.startsWith('/contracts/drafts/')) return 'contract-draft'
  return map[path] ?? (path.startsWith('/players/') ? 'player' : path.startsWith('/contracts/') ? 'contract' : null)
}

export const TOURS: TourMap = {
  overview: [
    { title: 'tour.overview.1.t', body: 'tour.overview.1.b' },
    { target: 'nav', title: 'tour.overview.2.t', body: 'tour.overview.2.b' },
    { target: 'build', title: 'tour.overview.3.t', body: 'tour.overview.3.b' },
    { target: 'help', title: 'tour.overview.4.t', body: 'tour.overview.4.b' },
    { target: 'theme', title: 'tour.overview.5.t', body: 'tour.overview.5.b' },
  ],
  users: [
    { target: 'page-actions', title: 'tour.users.1.t', body: 'tour.users.1.b' },
    { target: 'users-table', title: 'tour.users.2.t', body: 'tour.users.2.b' },
  ],
  players: [
    { title: 'tour.players.1.t', body: 'tour.players.1.b' },
    { target: 'players-filters', title: 'tour.players.2.t', body: 'tour.players.2.b' },
    { target: 'players-table', title: 'tour.players.3.t', body: 'tour.players.3.b' },
  ],
  player: [{ target: 'page-header', title: 'tour.player.1.t', body: 'tour.player.1.b' }],
  squads: [{ target: 'squads-grid', title: 'tour.squads.1.t', body: 'tour.squads.1.b' }],
  settings: [{ target: 'settings-teams', title: 'tour.settings.1.t', body: 'tour.settings.1.b' }],
  files: [{ target: 'page-header', title: 'tour.files.1.t', body: 'tour.files.1.b' }, { target: 'page-actions', title: 'tour.files.2.t', body: 'tour.files.2.b' }],
  sync: [{ target: 'sync-state', title: 'tour.sync.1.t', body: 'tour.sync.1.b' }],
  documents: [{ target: 'page-header', title: 'tour.docs.1.t', body: 'tour.docs.1.b' }],
  contracts: [{ target: 'page-header', title: 'tour.contracts.1.t', body: 'tour.contracts.1.b' }, { target: 'contracts-filters', title: 'tour.contracts.2.t', body: 'tour.contracts.2.b' }],
  contract: [{ target: 'page-header', title: 'tour.contract.1.t', body: 'tour.contract.1.b' }],
  'contract-drafts': [
    { target: 'page-header', title: 'tour.cdr.1.t', body: 'tour.cdr.1.b' },
    { target: 'page-actions', title: 'tour.cdr.2.t', body: 'tour.cdr.2.b' },
    { target: 'drafts-table', title: 'tour.cdr.3.t', body: 'tour.cdr.3.b' },
  ],
  'contract-draft': [
    { target: 'draft-form', title: 'tour.cd.1.t', body: 'tour.cd.1.b' },
    { target: 'draft-preview', title: 'tour.cd.2.t', body: 'tour.cd.2.b' },
    { target: 'draft-title', title: 'tour.cd.3.t', body: 'tour.cd.3.b' },
    { target: 'page-actions', title: 'tour.cd.4.t', body: 'tour.cd.4.b' },
  ],
}
