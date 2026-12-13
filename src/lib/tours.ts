import type { TourMap } from './tour'

/** Which tour belongs to the screen at this address. */
export function tourKey(path: string): string | null {
  const map: Record<string, string> = { '/': 'overview', '/users': 'users' }
  return map[path] ?? null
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
}
