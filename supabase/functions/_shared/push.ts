// Web Push, the pure parts (no I/O here, so it is tested on its own: push_test.ts).
// RFC 8291 (message encryption, aes128gcm), RFC 8292 (VAPID), RFC 8030 (the push request). WebCrypto only.
// What a push carries: a type code, a count, an address inside the app and (for one notification) its id. Never a name,
// a sum, a date or a word: the phone builds the text from the app's dictionary (src/sw.ts), so a locked screen shows
// only a generic line per type.

export const PUSH_TYPES = ['review.new_high', 'review.daily', 'contract.ending', 'option.deadline', 'loan.ending', 'payment.overdue',
  'document.missing', 'mismatch.document', 'reading.done', 'system.error', 'ai.budget', 'ai.unavailable', 'sync.error', 'sync.changes', 'test'] as const
/** Notification types that are shown in the app only and never pushed (every type of the database is in one of the two
 *  lists: push_test.ts reads the migrations). None today. */
export const IN_APP_ONLY: readonly string[] = []
export type PushType = typeof PUSH_TYPES[number]

/** A row of a batch, as notify_ticket_open gives it. */
export interface PushRow {
  id: string; subscription: string; endpoint: string; p256dh: string; auth: string
  type: string; route: string; notification: string | null; n: number
}
/** The rows of one device and one type, sent as one push. */
export interface PushGroup { subscription: string; endpoint: string; p256dh: string; auth: string; type: PushType; n: number; route: string; ids: string[]; notification: string | null }
export interface PushPayload { type: PushType; n: number; route: string; id?: string }
export type Outcome = 'sent' | 'failed' | 'gone'
export interface Classified { result: Outcome; retry: boolean; retry_after: number | null; error: string | null }

const te = new TextEncoder()
/** bytes over a plain ArrayBuffer, as WebCrypto takes them */
export type Bytes = Uint8Array<ArrayBuffer>
// sizes the RFCs fix
const P256_POINT = 65          // an uncompressed P-256 public key: 0x04 || x || y
const AUTH_SECRET = 16         // the subscription's auth secret
const SALT = 16
const RECORD_SIZE = 4096       // rs of the one record we send
const GCM_TAG_AND_DELIMITER = 17
const CEK_BYTES = 16
const NONCE_BYTES = 12
const HEADER_FIXED = 21        // salt (16) + rs (4) + idlen (1)
const LAST_RECORD = 2          // the padding delimiter of the last record (RFC 8188 2)
const DAY_SECONDS = 86400
const JWT_HOURS = 12
const MAX_COUNT = 999
const CHUNK = 0x8000           // bytes per String.fromCharCode call

// ───────── base64url ─────────
export function b64url(bytes: Uint8Array): string {
  let s = ''
  for (let i = 0; i < bytes.length; i += CHUNK) s += String.fromCharCode(...bytes.subarray(i, i + CHUNK))
  // standard base64 to the URL alphabet, no padding: "a+b/c==" becomes "a-b_c"
  return btoa(s).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '')
}
export function unb64url(s: string): Bytes {
  // the URL alphabet back to standard base64: "a-b_c" becomes "a+b/c" (padding is added below)
  const t = s.replace(/-/g, '+').replace(/_/g, '/').replace(/=+$/, '')
  const bin = atob(t + '='.repeat((4 - (t.length % 4)) % 4))
  return Uint8Array.from(bin, c => c.charCodeAt(0))
}
export function concat(...parts: (Uint8Array | number[])[]): Bytes {
  const all = parts.map(p => (p instanceof Uint8Array ? p : Uint8Array.from(p)))
  const out = new Uint8Array(all.reduce((n, p) => n + p.length, 0))
  let at = 0
  for (const p of all) { out.set(p, at); at += p.length }
  return out
}

// ───────── where a push may go ─────────
/** The push services of the browsers. A subscription elsewhere is refused (the function never posts to any other host). */
export function isPushEndpoint(endpoint: string): boolean {
  let u: URL
  try { u = new URL(endpoint) } catch { return false }
  if (u.protocol !== 'https:' || u.port !== '' || u.username || u.password) return false
  const h = u.hostname.toLowerCase()
  // Windows push hosts: "wns2-par02p.notify.windows.com" matches, "evil.com.notify.windows.com.x" does not
  return h === 'fcm.googleapis.com' || h === 'updates.push.services.mozilla.com' || h === 'push.apple.com' || h.endsWith('.push.apple.com')
    || /^[a-z0-9-]+\.notify\.windows\.com$/.test(h)
}
/** The audience of the VAPID token: the push service's origin. */
export const audienceOf = (endpoint: string): string => new URL(endpoint).origin

// ───────── what is sent ─────────
// an address inside the app: "/payments?player=1f0e-…" matches; "https://x", "/a b" and "javascript:" do not
const ROUTE = /^\/[A-Za-z0-9/_\-?=&.]*$/
const isType = (t: string): t is PushType => (PUSH_TYPES as readonly string[]).includes(t)

/** The rows of a batch, one push per device and type: three new findings are one push that says 3. */
export function groupRows(rows: PushRow[]): PushGroup[] {
  const map = new Map<string, PushGroup>()
  for (const r of rows) {
    if (!isType(r.type)) continue
    const k = `${r.subscription}|${r.type}`
    const n = Number.isInteger(r.n) && r.n > 0 ? r.n : 1
    const g = map.get(k)
    if (!g) map.set(k, { subscription: r.subscription, endpoint: r.endpoint, p256dh: r.p256dh, auth: r.auth, type: r.type, n, route: r.route, ids: [r.id], notification: r.notification })
    else {
      g.n += n; g.ids.push(r.id); g.notification = null
      if (g.route !== r.route) g.route = r.route.split('?')[0] === g.route.split('?')[0] ? g.route.split('?')[0] : defaultRoute(g.type)
    }
  }
  return [...map.values()]
}
/** Where a type opens when several notifications are sent as one. */
export function defaultRoute(type: PushType): string {
  switch (type) {
    case 'contract.ending': case 'option.deadline': case 'loan.ending': return '/deadlines'
    case 'payment.overdue': return '/payments'
    case 'reading.done': case 'system.error': case 'test': return '/notifications'
    case 'ai.budget': case 'ai.unavailable': return '/assistant'
    case 'sync.error': case 'sync.changes': return '/sync'
    default: return '/review'
  }
}
/** The JSON a device receives. Only these four keys, ever. */
export function buildPayload(g: Pick<PushGroup, 'type' | 'n' | 'route' | 'notification'>): PushPayload {
  if (!isType(g.type)) throw new Error('err.type')
  const route = typeof g.route === 'string' && ROUTE.test(g.route) && !g.route.startsWith('//') ? g.route : defaultRoute(g.type)
  const p: PushPayload = { type: g.type, n: Math.min(Math.max(1, Math.trunc(Number(g.n) || 1)), MAX_COUNT), route }
  // a uuid: "0f8fad5b-d9cb-469f-a165-70867728950e" matches, "x; drop" does not
  if (g.notification && /^[0-9a-f-]{36}$/i.test(g.notification) && p.n === 1) p.id = g.notification
  return p
}
/** Urgency (RFC 8030 5.3): what cannot wait is high. */
export const urgencyOf = (type: PushType): 'high' | 'normal' =>
  type === 'review.new_high' || type === 'payment.overdue' || type === 'option.deadline' || type === 'system.error' || type === 'test' ? 'high' : 'normal'

/** The headers of the push request. TTL a day: a notification of yesterday is no use. */
export function pushHeaders(jwt: string, publicKey: string, type: PushType): Record<string, string> {
  return {
    'Content-Type': 'application/octet-stream', 'Content-Encoding': 'aes128gcm', TTL: String(DAY_SECONDS), Urgency: urgencyOf(type),
    Authorization: `vapid t=${jwt}, k=${publicKey}`,
  }
}

// ───────── what the push service said ─────────
export function retryAfterSeconds(h: string | null, now = Date.now()): number | null {
  if (!h) return null
  // seconds: "120" matches; an HTTP date ("Wed, 21 Oct 2026 07:28:00 GMT") does not and is read as a date below
  if (/^\d+$/.test(h.trim())) return Math.min(Number(h.trim()), DAY_SECONDS)
  const t = Date.parse(h)
  return Number.isFinite(t) ? Math.min(Math.max(0, Math.round((t - now) / 1000)), DAY_SECONDS) : null
}
/** 2xx sent; 404 / 410 the subscription is gone; 429 / 5xx try later; any other answer will not get better by trying. */
export function classify(status: number, retryAfter: string | null = null): Classified {
  if (status >= 200 && status < 300) return { result: 'sent', retry: false, retry_after: null, error: null }
  if (status === 404 || status === 410) return { result: 'gone', retry: false, retry_after: null, error: `http ${status}` }
  if (status === 429 || status >= 500) return { result: 'failed', retry: true, retry_after: retryAfterSeconds(retryAfter), error: `http ${status}` }
  return { result: 'failed', retry: false, retry_after: null, error: `http ${status}` }
}

// ───────── VAPID (RFC 8292) ─────────
export interface VapidKeys { publicKey: string; privateJwk: JsonWebKey }
/** A new P-256 key pair: the public key as a browser needs it (base64url of the raw point), the private one as a JWK. */
export async function generateVapidKeys(): Promise<VapidKeys> {
  const k = await crypto.subtle.generateKey({ name: 'ECDSA', namedCurve: 'P-256' }, true, ['sign', 'verify']) as CryptoKeyPair
  const raw = new Uint8Array(await crypto.subtle.exportKey('raw', k.publicKey))
  const jwk = await crypto.subtle.exportKey('jwk', k.privateKey)
  return { publicKey: b64url(raw), privateJwk: { kty: jwk.kty, crv: jwk.crv, x: jwk.x, y: jwk.y, d: jwk.d } }
}
export const importVapidPrivate = (jwk: JsonWebKey): Promise<CryptoKey> =>
  crypto.subtle.importKey('jwk', { kty: 'EC', crv: 'P-256', x: jwk.x, y: jwk.y, d: jwk.d }, { name: 'ECDSA', namedCurve: 'P-256' }, false, ['sign'])
/** A signed VAPID token for one push service, good for 12 hours (the limit is 24). */
export async function vapidJwt(audience: string, subject: string, key: CryptoKey, nowSec = Math.floor(Date.now() / 1000)): Promise<string> {
  const head = b64url(te.encode(JSON.stringify({ typ: 'JWT', alg: 'ES256' })))
  const body = b64url(te.encode(JSON.stringify({ aud: audience, exp: nowSec + JWT_HOURS * 3600, sub: subject })))
  // WebCrypto signs ECDSA as r || s (64 bytes): exactly what a JWS ES256 signature is
  const sig = new Uint8Array(await crypto.subtle.sign({ name: 'ECDSA', hash: 'SHA-256' }, key, te.encode(`${head}.${body}`)))
  return `${head}.${body}.${b64url(sig)}`
}

// ───────── Message encryption (RFC 8291, aes128gcm of RFC 8188) ─────────
async function hmac(key: Bytes, data: Bytes): Promise<Bytes> {
  const k = await crypto.subtle.importKey('raw', key, { name: 'HMAC', hash: 'SHA-256' }, false, ['sign'])
  return new Uint8Array(await crypto.subtle.sign('HMAC', k, data))
}
export interface EncryptOptions { salt?: Bytes; serverKeys?: CryptoKeyPair; rs?: number }
/** The body of a push: salt, record size, the server's public key, then the encrypted record (one record, delimiter 2). */
export async function encrypt(plain: Bytes, uaPublic: Bytes, authSecret: Bytes, o: EncryptOptions = {}): Promise<Bytes> {
  if (uaPublic.length !== P256_POINT || uaPublic[0] !== 4) throw new Error('err.p256dh')
  if (authSecret.length !== AUTH_SECRET) throw new Error('err.auth')
  const rs = o.rs ?? RECORD_SIZE
  if (plain.length + GCM_TAG_AND_DELIMITER > rs) throw new Error('err.too_long')
  const salt = o.salt ?? crypto.getRandomValues(new Uint8Array(SALT))
  const as = o.serverKeys ?? await crypto.subtle.generateKey({ name: 'ECDH', namedCurve: 'P-256' }, true, ['deriveBits']) as CryptoKeyPair
  const asPublic = new Uint8Array(await crypto.subtle.exportKey('raw', as.publicKey))
  const ua = await crypto.subtle.importKey('raw', uaPublic, { name: 'ECDH', namedCurve: 'P-256' }, false, [])
  const ecdh = new Uint8Array(await crypto.subtle.deriveBits({ name: 'ECDH', public: ua }, as.privateKey, 256))
  // HKDF: PRK_key = HMAC(auth, ecdh); IKM = HMAC(PRK_key, "WebPush: info" 0 ua as 1)
  const ikm = await hmac(await hmac(authSecret, ecdh), concat(te.encode('WebPush: info\0'), uaPublic, asPublic, [1]))
  const prk = await hmac(salt, ikm)
  const cek = (await hmac(prk, concat(te.encode('Content-Encoding: aes128gcm\0'), [1]))).slice(0, CEK_BYTES)
  const nonce = (await hmac(prk, concat(te.encode('Content-Encoding: nonce\0'), [1]))).slice(0, NONCE_BYTES)
  const key = await crypto.subtle.importKey('raw', cek, 'AES-GCM', false, ['encrypt'])
  const cipher = new Uint8Array(await crypto.subtle.encrypt({ name: 'AES-GCM', iv: nonce }, key, concat(plain, [LAST_RECORD])))
  const head = new Uint8Array(HEADER_FIXED + asPublic.length)
  head.set(salt, 0)
  new DataView(head.buffer).setUint32(SALT, rs)
  head[HEADER_FIXED - 1] = asPublic.length
  head.set(asPublic, HEADER_FIXED)
  return concat(head, cipher)
}
