/// <reference lib="webworker" />
// Hadera Next service worker: the whole app is stored on the device, so it opens without network;
// Also Web Push.
import { cleanupOutdatedCaches, createHandlerBoundToURL, precacheAndRoute } from 'workbox-precaching'
import { NavigationRoute, registerRoute } from 'workbox-routing'
import { clientsClaim } from 'workbox-core'
import { he } from './i18n/he'

declare let self: ServiceWorkerGlobalScope & { __WB_MANIFEST: Parameters<typeof precacheAndRoute>[0] }

cleanupOutdatedCaches()
precacheAndRoute(self.__WB_MANIFEST)
registerRoute(new NavigationRoute(createHandlerBoundToURL('/index.html')))
self.skipWaiting()
clientsClaim()

// A push carries a type code, a count, an address in the app and maybe a notification id: never a name or a sum.
// Its words come from the app's own dictionary, so a locked screen shows only a generic line per type.
interface PushPayload { type?: string; n?: number; route?: string; id?: string }
const dict = he as Record<string, string>
const word = (key: string, n = 1): string | undefined => dict[key]?.replaceAll('{n}', String(n))

self.addEventListener('push', e => {
  let d: PushPayload = {}
  try { d = e.data ? (e.data.json() as PushPayload) : {} } catch { d = {} }
  const n = Number.isInteger(d.n) && (d.n as number) > 0 ? (d.n as number) : 1
  const type = typeof d.type === 'string' ? d.type : ''
  const title = word(`pushmsg.${type}.${n > 1 ? 'many' : 'one'}`, n) ?? word('pushmsg.fallback') ?? 'Hadera Next'
  const body = type === 'test' ? word('pushmsg.test.body') : word('pushmsg.body')
  // only an address inside the app: "/payments?player=…", never another site
  const route = typeof d.route === 'string' && /^\/(?!\/)/.test(d.route) ? d.route : '/notifications'
  const link = d.id && /^[0-9a-f-]{36}$/i.test(d.id) ? `${route}${route.includes('?') ? '&' : '?'}nid=${d.id}` : route
  e.waitUntil(self.registration.showNotification(title, {
    body: body ?? '', icon: '/icon-192.png', badge: '/icon-192.png', lang: 'he', dir: 'rtl', tag: type || 'hadera-next', data: { link },
  }))
})

// A tap on a notification: an open window of the app goes there (the app moves without reloading), else one is opened.
self.addEventListener('notificationclick', e => {
  e.notification.close()
  const link = (e.notification.data && typeof e.notification.data.link === 'string' && e.notification.data.link.startsWith('/')) ? e.notification.data.link : '/'
  const url = new URL(link, self.location.origin).href
  e.waitUntil(self.clients.matchAll({ type: 'window', includeUncontrolled: true }).then(async list => {
    const mine = list.find(c => new URL(c.url).origin === self.location.origin)
    if (mine) {
      const w = await mine.focus().catch(() => mine)
      w.postMessage({ type: 'hn-open', url: link })
      return
    }
    await self.clients.openWindow(url)
  }))
})
