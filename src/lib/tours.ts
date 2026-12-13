import type { TourMap } from './tour'

/** Which tour belongs to the screen at this address. */
export function tourKey(path: string): string | null {
  const map: Record<string, string> = { '/': 'overview', '/users': 'users', '/players': 'players', '/squads': 'squads', '/settings': 'settings' }
  return map[path] ?? (path.startsWith('/players/') ? 'player' : null)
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
}
