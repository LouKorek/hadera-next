// Run: deno test supabase/functions/_shared/push_test.ts   (throwaway keys made in memory; the RFC 8291 example values)
import {
  IN_APP_ONLY, PUSH_TYPES, audienceOf, b64url, buildPayload, classify, concat, defaultRoute, encrypt, generateVapidKeys, groupRows, importVapidPrivate,
  isPushEndpoint, pushHeaders, retryAfterSeconds, unb64url, vapidJwt, type Bytes, type PushRow, type PushType,
} from './push.ts'

function assert(cond: unknown, msg: string): void { if (!cond) throw new Error(msg) }
const td = new TextDecoder(), te = new TextEncoder()

// RFC 8291, section 5 and appendix A
const RFC = {
  plain: 'When I grow up, I want to be a watermelon',
  asPrivate: 'yfWPiYE-n46HLnH0KqZOF1fJJU3MYrct3AELtAQ-oRw',
  asPublic: 'BP4z9KsN6nGRTbVYI_c7VJSPQTBtkgcy27mlmlMoZIIgDll6e3vCYLocInmYWAmS6TlzAC8wEqKK6PBru3jl7A8',
  uaPrivate: 'q1dXpw3UpT5VOmu_cf_v6ih07Aems3njxI-JWgLcM94',
  uaPublic: 'BCVxsr7N_eNgVRqvHtD0zTZsEc6-VV-JvLexhqUzORcxaOzi6-AYWXvTBHm4bjyPjs7Vd8pZGH6SRpkNtoIAiw4',
  auth: 'BTBZMqHH6r4Tts7J_aSIgg',
  salt: 'DGv6ra1nlYgDCS1FRnbzlw',
  body: 'DGv6ra1nlYgDCS1FRnbzlwAAEABBBP4z9KsN6nGRTbVYI_c7VJSPQTBtkgcy27ml' + 'mlMoZIIgDll6e3vCYLocInmYWAmS6TlzAC8wEqKK6PBru3jl7A_yl95bQpu6cVPT' +
    'pK4Mqgkf1CXztLVBSt2Ks3oZwbuwXPXLWyouBWLVWGNWQexSgSxsj_Qulcy4a-fN',
}
/** an ECDH key pair from a private scalar and its public point, as the RFC gives them */
async function ecdhPair(priv: string, pub: string): Promise<CryptoKeyPair> {
  const p = unb64url(pub)
  const jwk = { kty: 'EC', crv: 'P-256', d: priv, x: b64url(p.slice(1, 33)), y: b64url(p.slice(33, 65)) }
  const privateKey = await crypto.subtle.importKey('jwk', jwk, { name: 'ECDH', namedCurve: 'P-256' }, true, ['deriveBits'])
  const publicKey = await crypto.subtle.importKey('raw', p, { name: 'ECDH', namedCurve: 'P-256' }, true, [])
  return { privateKey, publicKey }
}
/** The user agent's side (RFC 8291 3.4 / RFC 8188): decrypts a body with its private key and auth secret. */
async function decrypt(body: Bytes, ua: CryptoKeyPair, auth: Bytes): Promise<Bytes> {
  const salt = body.slice(0, 16), idlen = body[20], asPublic = body.slice(21, 21 + idlen), cipher = body.slice(21 + idlen)
  const uaPublic = new Uint8Array(await crypto.subtle.exportKey('raw', ua.publicKey))
  const as = await crypto.subtle.importKey('raw', asPublic, { name: 'ECDH', namedCurve: 'P-256' }, false, [])
  const ecdh = new Uint8Array(await crypto.subtle.deriveBits({ name: 'ECDH', public: as }, ua.privateKey, 256))
  const h = async (k: Bytes, d: Bytes) => new Uint8Array(await crypto.subtle.sign('HMAC', await crypto.subtle.importKey('raw', k, { name: 'HMAC', hash: 'SHA-256' }, false, ['sign']), d))
  const ikm = await h(await h(auth, ecdh), concat(te.encode('WebPush: info\0'), uaPublic, asPublic, [1]))
  const prk = await h(salt, ikm)
  const cek = (await h(prk, concat(te.encode('Content-Encoding: aes128gcm\0'), [1]))).slice(0, 16)
  const nonce = (await h(prk, concat(te.encode('Content-Encoding: nonce\0'), [1]))).slice(0, 12)
  const key = await crypto.subtle.importKey('raw', cek, 'AES-GCM', false, ['decrypt'])
  const rec = new Uint8Array(await crypto.subtle.decrypt({ name: 'AES-GCM', iv: nonce }, key, cipher))
  let end = rec.length - 1
  while (end >= 0 && rec[end] === 0) end--
  assert(rec[end] === 2, 'last record delimiter is 2')
  return rec.slice(0, end)
}

Deno.test('base64url: both ways, no padding, the URL alphabet', () => {
  const bytes = new Uint8Array(70_001).map((_, i) => (i * 131) % 256)
  assert(JSON.stringify([...unb64url(b64url(bytes))]) === JSON.stringify([...bytes]), 'round trip')
  assert(b64url(new Uint8Array([251, 255, 191])) === '-_-_', 'url alphabet')
  assert(b64url(te.encode('ab')) === 'YWI', 'no padding')
  assert(td.decode(unb64url('YWI')) === 'ab' && td.decode(unb64url('YWI=')) === 'ab', 'padding optional when reading')
})

Deno.test('encryption equals the example of RFC 8291 (section 5), byte for byte', async () => {
  const body = await encrypt(te.encode(RFC.plain), unb64url(RFC.uaPublic), unb64url(RFC.auth),
    { salt: unb64url(RFC.salt), serverKeys: await ecdhPair(RFC.asPrivate, RFC.asPublic) })
  assert(b64url(body) === RFC.body, 'body differs from the RFC')
  assert(body.length === 86 + 41 + 1 + 16, 'header 86 + plaintext 41 + delimiter + tag 16')
  assert(new DataView(body.buffer).getUint32(16) === 4096 && body[20] === 65, 'rs 4096, keyid of 65 octets')
})

Deno.test('the RFC example decrypts with the user agent\'s key, and so does a fresh message', async () => {
  const ua = await ecdhPair(RFC.uaPrivate, RFC.uaPublic), auth = unb64url(RFC.auth)
  assert(td.decode(await decrypt(unb64url(RFC.body), ua, auth)) === RFC.plain, 'RFC body')
  const fresh = await encrypt(te.encode('{"type":"test","n":1,"route":"/notifications"}'), unb64url(RFC.uaPublic), auth)
  assert(b64url(fresh.slice(0, 16)) !== RFC.salt, 'a fresh salt each time')
  assert(td.decode(await decrypt(fresh, ua, auth)) === '{"type":"test","n":1,"route":"/notifications"}', 'fresh body')
})

Deno.test('encryption refuses keys of the wrong size and a message longer than one record', async () => {
  const bad = async (f: () => Promise<unknown>, code: string) => { try { await f(); throw new Error('no error') } catch (e) { assert((e as Error).message === code, `${code}: ${(e as Error).message}`) } }
  await bad(() => encrypt(te.encode('x'), new Uint8Array(33), unb64url(RFC.auth)), 'err.p256dh')
  await bad(() => encrypt(te.encode('x'), unb64url(RFC.uaPublic), new Uint8Array(8)), 'err.auth')
  await bad(() => encrypt(new Uint8Array(5000), unb64url(RFC.uaPublic), unb64url(RFC.auth)), 'err.too_long')
})

Deno.test('VAPID: a new key pair, and a token of the right shape that the public key verifies', async () => {
  const keys = await generateVapidKeys()
  const pub = unb64url(keys.publicKey)
  assert(pub.length === 65 && pub[0] === 4, 'raw uncompressed P-256 point')
  assert(keys.privateJwk.kty === 'EC' && keys.privateJwk.crv === 'P-256' && typeof keys.privateJwk.d === 'string', 'private JWK')
  const now = 1_800_000_000
  const jwt = await vapidJwt('https://fcm.googleapis.com', 'https://example.supabase.co', await importVapidPrivate(keys.privateJwk), now)
  const [h, c, s] = jwt.split('.')
  assert(!/[=+/]/.test(jwt), 'base64url without padding')
  const head = JSON.parse(td.decode(unb64url(h))), claims = JSON.parse(td.decode(unb64url(c)))
  assert(head.typ === 'JWT' && head.alg === 'ES256', 'header')
  assert(claims.aud === 'https://fcm.googleapis.com' && claims.sub === 'https://example.supabase.co', 'aud and sub')
  assert(claims.exp > now && claims.exp - now <= 24 * 3600, 'exp within 24 hours')
  assert(Object.keys(claims).sort().join() === 'aud,exp,sub', 'nothing else in the claims')
  const sig = unb64url(s)
  assert(sig.length === 64, 'ES256 signature is r || s, 64 bytes')
  const verify = await crypto.subtle.importKey('raw', pub, { name: 'ECDSA', namedCurve: 'P-256' }, false, ['verify'])
  assert(await crypto.subtle.verify({ name: 'ECDSA', hash: 'SHA-256' }, verify, sig, te.encode(`${h}.${c}`)), 'signature verifies')
  const hd = pushHeaders(jwt, keys.publicKey, 'review.new_high')
  assert(hd.Authorization === `vapid t=${jwt}, k=${keys.publicKey}` && hd.TTL === '86400' && hd['Content-Encoding'] === 'aes128gcm' && hd.Urgency === 'high', 'headers')
  assert(pushHeaders(jwt, keys.publicKey, 'review.daily').Urgency === 'normal', 'the daily line is not urgent')
})

Deno.test('the payload of every type holds a type code, a count, an address and maybe an id: nothing else', () => {
  // (the address may name a player by id, as /payments?player=<uuid> does: that is not a name)
  const forbidden = ['name', 'balance', 'agorot', 'amount', 'phone', 'id_number', 'address', 'parent', 'ends_on', 'title', 'body']
  for (const type of PUSH_TYPES) {
    const row = { id: 'r1', subscription: 's1', endpoint: 'https://fcm.googleapis.com/fcm/send/x', p256dh: RFC.uaPublic, auth: RFC.auth, type,
      route: type === 'payment.overdue' ? '/payments?player=0f8fad5b-d9cb-469f-a165-70867728950e' : defaultRoute(type as PushType),
      notification: '0f8fad5b-d9cb-469f-a165-70867728950e', n: 1,
      // whatever else a row might carry never reaches the payload
      player_name: 'דוגמה ראשון', balance_agorot: 320000, data: { months_behind: 4 } } as unknown as PushRow
    const [g] = groupRows([row])
    const p = buildPayload(g)
    const json = JSON.stringify(p)
    assert(Object.keys(p).every(k => ['type', 'n', 'route', 'id'].includes(k)), `${type}: keys ${Object.keys(p)}`)
    assert(p.type === type && p.n === 1 && p.route.startsWith('/'), `${type}: values`)
    assert(!forbidden.some(f => json.toLowerCase().includes(f)) && !/[֐-׿]/.test(json) && !/\d{4,}/.test(json.replace(/[0-9a-f-]{36}/gi, '')), `${type}: ${json}`)
  }
})

Deno.test('rows of one device and type become one push with the count; an unknown type or a foreign address is dropped', () => {
  const base = { endpoint: 'https://fcm.googleapis.com/fcm/send/x', p256dh: RFC.uaPublic, auth: RFC.auth, notification: null }
  const rows: PushRow[] = [
    { ...base, id: '1', subscription: 'A', type: 'review.new_high', route: '/review', n: 1 },
    { ...base, id: '2', subscription: 'A', type: 'review.new_high', route: '/review', n: 1 },
    { ...base, id: '3', subscription: 'A', type: 'review.new_high', route: '/review', n: 1 },
    { ...base, id: '4', subscription: 'B', type: 'review.new_high', route: '/review', n: 1 },
    { ...base, id: '5', subscription: 'A', type: 'review.daily', route: '/review', n: 7 },
    { ...base, id: '6', subscription: 'A', type: 'payment.overdue', route: '/payments?player=a', n: 1 },
    { ...base, id: '7', subscription: 'A', type: 'payment.overdue', route: '/payments?player=b', n: 1 },
    { ...base, id: '8', subscription: 'A', type: 'whatever', route: '/x', n: 1 },
  ]
  const g = groupRows(rows)
  const find = (s: string, t: string) => g.find(x => x.subscription === s && x.type === t)!
  assert(g.length === 4, `four pushes, got ${g.length}`)
  assert(find('A', 'review.new_high').n === 3 && find('A', 'review.new_high').ids.join() === '1,2,3', 'three findings, one push that says 3')
  assert(find('B', 'review.new_high').n === 1, 'another device, its own push')
  assert(find('A', 'review.daily').n === 7, 'the daily line keeps its count')
  assert(find('A', 'payment.overdue').route === '/payments' && find('A', 'payment.overdue').n === 2, 'two players: the screen, not one of them')
  assert(buildPayload({ type: 'review.new_high', n: 3, route: '/review', notification: '0f8fad5b-d9cb-469f-a165-70867728950e' }).id === undefined, 'no id for several')
  assert(buildPayload({ type: 'test', n: 1, route: 'https://evil.example', notification: null }).route === '/notifications', 'a foreign address becomes the type\'s screen')
  assert(buildPayload({ type: 'test', n: 1, route: '//evil.example', notification: null }).route === '/notifications', 'a protocol-relative address too')
  assert(buildPayload({ type: 'review.daily', n: 5000, route: '/review', notification: null }).n === 999, 'the count is capped')
})

Deno.test('push service answers: sent, gone, try later, or will not help', () => {
  const c = (s: number, r: string | null = null) => classify(s, r)
  assert(c(201).result === 'sent' && c(200).result === 'sent' && c(202).result === 'sent', '2xx')
  assert(c(410).result === 'gone' && c(404).result === 'gone' && !c(410).retry, 'gone')
  assert(c(429, '30').result === 'failed' && c(429, '30').retry && c(429, '30').retry_after === 30, '429 with Retry-After')
  assert(c(503).retry && c(500).error === 'http 500', '5xx tried again')
  assert(c(403).result === 'failed' && !c(403).retry && !c(400).retry && !c(413).retry, '4xx will not help')
  const now = Date.parse('2026-12-14T10:00:00Z')
  assert(retryAfterSeconds('Mon, 14 Dec 2026 10:02:00 GMT', now) === 120 && retryAfterSeconds(null) === null && retryAfterSeconds('x') === null, 'Retry-After as a date')
})

Deno.test('only the browsers\' push services, over https', () => {
  for (const ok of ['https://fcm.googleapis.com/fcm/send/abc', 'https://updates.push.services.mozilla.com/wpush/v2/abc', 'https://web.push.apple.com/QAbc',
    'https://wns2-par02p.notify.windows.com/w/?token=abc']) assert(isPushEndpoint(ok), ok)
  for (const bad of ['http://fcm.googleapis.com/fcm/send/abc', 'https://fcm.googleapis.com:8443/x', 'https://localhost/x', 'https://169.254.169.254/latest',
    'https://push.apple.com.evil.example/x', 'https://user:pw@fcm.googleapis.com/x', 'not a url', 'https://a.b.notify.windows.com/x']) assert(!isPushEndpoint(bad), bad)
  assert(audienceOf('https://web.push.apple.com/QAbc?x=1') === 'https://web.push.apple.com', 'audience is the origin')
})

// every notification type the migrations create is pushed (with a route and the phone's words) or listed as in-app only
Deno.test('every notification type of the database can be pushed, or is listed as in-app only (audit D9)', async () => {
  const dir = new URL('../../migrations/', import.meta.url)
  const codes = new Set<string>()
  for await (const f of Deno.readDir(dir)) {
    if (!f.name.endsWith('.sql')) continue
    const sql = await Deno.readTextFile(new URL(f.name, dir))
    for (const m of sql.matchAll(/insert into public\.notification_types[^;]*?values([^;]*);/gis)) for (const c of m[1].matchAll(/\(\s*'([a-z_]+\.[a-z_]+)'/g)) codes.add(c[1])
  }
  assert(codes.size >= 14, `found ${codes.size} types`)
  const missing = [...codes].filter(c => !(PUSH_TYPES as readonly string[]).includes(c) && !IN_APP_ONLY.includes(c))
  assert(missing.length === 0, `not pushable and not in-app only: ${missing.join(', ')}`)
  assert(defaultRoute('sync.error') === '/sync' && defaultRoute('sync.changes') === '/sync', 'sync opens the sync screen')
  const he = await Deno.readTextFile(new URL('../../../src/i18n/he.ts', import.meta.url))
  const noWords = (PUSH_TYPES as readonly string[]).filter(t => !he.includes(`'pushmsg.${t}.one'`) || !he.includes(`'pushmsg.${t}.many'`))
  assert(noWords.length === 0, `the phone has no words for: ${noWords.join(', ')}`)
  const g = groupRows([{ id: '1', subscription: 's', endpoint: 'https://fcm.googleapis.com/x', p256dh: 'p', auth: 'a', type: 'sync.error', route: '/sync', notification: null, n: 1 }])
  assert(g.length === 1 && buildPayload(g[0]).route === '/sync', 'a sync.error row is sent')
})
