import type { TourMap } from './tour'

/** Which tour belongs to the screen at this address. */
export function tourKey(path: string): string | null {
  const map: Record<string, string> = { '/': 'overview', '/users': 'users', '/players': 'players', '/squads': 'squads', '/settings': 'settings', '/files': 'files', '/sync': 'sync', '/documents': 'documents', '/contracts': 'contracts', '/payments': 'payments', '/liabilities': 'liabilities', '/review': 'review', '/deadlines': 'deadlines', '/transfers': 'transfers', '/notifications': 'notifications', '/assistant': 'assistant', '/reports': 'reports' }
  if (path === '/contracts/drafts') return 'contract-drafts'
  if (path.startsWith('/contracts/drafts/')) return 'contract-draft'
  return map[path] ?? (path.startsWith('/players/') ? 'player' : path.startsWith('/contracts/') ? 'contract' : null)
}

export const TOURS: TourMap = {
  reports: [
    { target: 'page-header', title: 'tour.rep.1.t', body: 'tour.rep.1.b' },
    { target: 'rep-list', title: 'tour.rep.2.t', body: 'tour.rep.2.b' },
    { target: 'rep-filters', title: 'tour.rep.3.t', body: 'tour.rep.3.b' },
    { target: 'rep-export', title: 'tour.rep.4.t', body: 'tour.rep.4.b' },
    { target: 'rep-preview', title: 'tour.rep.5.t', body: 'tour.rep.5.b' },
  ],
  assistant: [
    { target: 'page-header', title: 'tour.ai.1.t', body: 'tour.ai.1.b' },
    { target: 'ai-threads', title: 'tour.ai.2.t', body: 'tour.ai.2.b' },
    { target: 'ai-readonly', title: 'tour.ai.3.t', body: 'tour.ai.3.b' },
    { target: 'ai-suggest', title: 'tour.ai.4.t', body: 'tour.ai.4.b' },
    { target: 'ai-input', title: 'tour.ai.5.t', body: 'tour.ai.5.b' },
    { target: 'ai-tabs', title: 'tour.ai.6.t', body: 'tour.ai.6.b' },
    { target: 'ai-usage-target', title: 'tour.ai.7.t', body: 'tour.ai.7.b' },
  ],
  notifications: [
    { target: 'page-header', title: 'tour.nt.1.t', body: 'tour.nt.1.b' },
    { target: 'nt-tabs', title: 'tour.nt.2.t', body: 'tour.nt.2.b' },
    { target: 'nt-filters', title: 'tour.nt.3.t', body: 'tour.nt.3.b' },
    { target: 'nt-prefs', title: 'tour.nt.4.t', body: 'tour.nt.4.b' },
    { target: 'nt-push', title: 'tour.nt.5.t', body: 'tour.nt.5.b' },
  ],
  // the bell's panel, from its own "?"
  bell: [
    { target: 'bell-panel', title: 'tour.bell.1.t', body: 'tour.bell.1.b' },
    { target: 'bell-readall', title: 'tour.bell.2.t', body: 'tour.bell.2.b' },
    { target: 'bell-all', title: 'tour.bell.3.t', body: 'tour.bell.3.b' },
  ],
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
    { target: 'users-types', title: 'tour.users.3.t', body: 'tour.users.3.b' },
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
  sync: [
    { target: 'sync-state', title: 'tour.sync.1.t', body: 'tour.sync.1.b' },
    { target: 'page-actions', title: 'tour.sync.2.t', body: 'tour.sync.2.b' },
    { target: 'sync-auto', title: 'tour.sync.auto.t', body: 'tour.sync.auto.b' },
    { target: 'sync-workbooks', title: 'tour.sync.wb.t', body: 'tour.sync.wb.b' },
    { target: 'sync-check', title: 'tour.sync.3.t', body: 'tour.sync.3.b' },
    { target: 'sync-read', title: 'tour.sync.4.t', body: 'tour.sync.4.b' },
    { target: 'sync-runs', title: 'tour.sync.5.t', body: 'tour.sync.5.b' },
    { target: 'sync-settings', title: 'tour.sync.6.t', body: 'tour.sync.6.b' },
  ],
  documents: [
    { target: 'page-header', title: 'tour.docs.1.t', body: 'tour.docs.1.b' },
    { target: 'doc-reading', title: 'tour.read.1.t', body: 'tour.read.1.b' },
    { target: 'doc-reading-actions', title: 'tour.read.2.t', body: 'tour.read.2.b' },
    { target: 'doc-files', title: 'tour.read.3.t', body: 'tour.read.3.b' },
  ],
  // the reading panel of the documents screen, from its own "?"
  'doc-reading': [
    { target: 'doc-reading', title: 'tour.read.1.t', body: 'tour.read.1.b' },
    { target: 'doc-reading-actions', title: 'tour.read.2.t', body: 'tour.read.2.b' },
    { target: 'doc-files', title: 'tour.read.3.t', body: 'tour.read.3.b' },
  ],
  review: [
    { target: 'page-header', title: 'tour.review.1.t', body: 'tour.review.1.b' },
    { target: 'review-stats', title: 'tour.review.2.t', body: 'tour.review.2.b' },
    { target: 'review-filters', title: 'tour.review.3.t', body: 'tour.review.3.b' },
    { target: 'review-list', title: 'tour.review.4.t', body: 'tour.review.4.b' },
    { target: 'review-select', title: 'tour.review.5.t', body: 'tour.review.5.b' },
  ],
  deadlines: [
    { target: 'page-header', title: 'tour.dl.1.t', body: 'tour.dl.1.b' },
    { target: 'dl-stats', title: 'tour.dl.2.t', body: 'tour.dl.2.b' },
    { target: 'dl-filters', title: 'tour.dl.3.t', body: 'tour.dl.3.b' },
    { target: 'dl-list', title: 'tour.dl.4.t', body: 'tour.dl.4.b' },
  ],
  transfers: [
    { target: 'page-header', title: 'tour.tr.1.t', body: 'tour.tr.1.b' },
    { target: 'tr-groups', title: 'tour.tr.2.t', body: 'tour.tr.2.b' },
  ],
  // the clauses card of the contract page, from its own "?"
  'contract-clauses': [{ target: 'contract-clauses', title: 'tour.clauses.1.t', body: 'tour.clauses.1.b' }],
  contracts: [{ target: 'page-header', title: 'tour.contracts.1.t', body: 'tour.contracts.1.b' }, { target: 'contracts-filters', title: 'tour.contracts.2.t', body: 'tour.contracts.2.b' }],
  contract: [{ target: 'page-header', title: 'tour.contract.1.t', body: 'tour.contract.1.b' }, { target: 'contract-clauses', title: 'tour.clauses.1.t', body: 'tour.clauses.1.b' }],
  payments: [
    { target: 'page-header', title: 'tour.payments.1.t', body: 'tour.payments.1.b' },
    { target: 'pay-stats', title: 'tour.payments.2.t', body: 'tour.payments.2.b' },
    { target: 'pay-filters', title: 'tour.payments.3.t', body: 'tour.payments.3.b' },
    { target: 'pay-table', title: 'tour.payments.4.t', body: 'tour.payments.4.b' },
    { target: 'pay-legend', title: 'tour.payments.5.t', body: 'tour.payments.5.b' },
  ],
  liabilities: [
    { target: 'liab-stats', title: 'tour.liabilities.1.t', body: 'tour.liabilities.1.b' },
    { target: 'liab-chart', title: 'tour.liabilities.2.t', body: 'tour.liabilities.2.b' },
    { target: 'liab-table', title: 'tour.liabilities.3.t', body: 'tour.liabilities.3.b' },
    { target: 'liab-teams', title: 'tour.liabilities.4.t', body: 'tour.liabilities.4.b' },
  ],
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
