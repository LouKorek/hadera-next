// Run: node scripts/tests/offline.test.ts   (npm run test:offline) — the read cache and the queue of writes, without a browser.
import { readThrough, forgetUser, cacheable, isNetworkError, OFFLINE_NO_COPY, MAX_AGE_MS, ACCESS_KEY, accessFingerprint, syncAccess, type KV, type Entry, type Fetched } from '../../src/lib/offline/cacheCore.ts'
import { leavePush, settleLeftPush, type PushLeaveDeps, type LocalSub } from '../../src/lib/offline/pushLeave.ts'
import { clubDate, clubToday } from '../../src/lib/clubDate.ts'
import { createOutbox, TOO_OLD, isQueueable, type OutItem, type OutStore, type Send } from '../../src/lib/offline/outboxCore.ts'

let fails = 0, n = 0
const ok = (name: string, cond: boolean) => { n++; console.log(cond ? 'PASS' : 'FAIL', name); if (!cond) fails++ }
const sleep = (ms: number) => new Promise(r => setTimeout(r, ms))
function memKV(): KV & { m: Map<string, Entry> } {
  const m = new Map<string, Entry>()
  return { m, get: async k => m.get(k), set: async (k, v) => { m.set(k, v) }, clear: async p => { for (const k of [...m.keys()]) if (k.startsWith(p)) m.delete(k) } }
}
const answer = (data: unknown): Fetched => ({ data, error: null, status: 200 })
const offline: Fetched = { data: null, error: { message: 'TypeError: Failed to fetch' }, status: 0 }
const refused: Fetched = { data: null, error: { message: 'err.not_allowed' }, status: 400 }
const K = '/rest/v1/rpc/payments_table|{"p_season":"s1"}'

async function cache() {
  const kv = memKV()
  let calls = 0
  const r1 = await readThrough({ kv, user: 'u1', key: K, online: () => true, now: () => 1000, fetch: async () => { calls++; return answer([{ paid: 5 }]) } })
  ok("online: the answer is the network's and it is kept for this user", calls === 1 && r1.cachedAt === undefined && JSON.stringify(r1.data) === '[{"paid":5}]' && kv.m.has(`u1|${K}`))
  const r2 = await readThrough({ kv, user: 'u1', key: K, online: () => false, now: () => 2000, fetch: async () => { calls++; return answer('x') } })
  ok('no network: the kept answer at once, with the time it was saved, and no request', calls === 1 && r2.cachedAt === 1000 && JSON.stringify(r2.data) === '[{"paid":5}]' && r2.error === null)
  const r3 = await readThrough({ kv, user: 'u2', key: K, online: () => false, fetch: async () => answer('x') })
  ok('another user never gets my kept answer', r3.data === null && r3.error?.message === OFFLINE_NO_COPY)
  const r4 = await readThrough({ kv, user: 'u1', key: K, online: () => true, now: () => 2000, fetch: async () => offline })
  ok('the request fails for lack of network: the kept answer', r4.cachedAt === 1000 && r4.error === null)
  const r5 = await readThrough({ kv, user: 'u1', key: K, online: () => true, fetch: async () => refused })
  ok('the database says no: that is shown, never an old copy', r5.error?.message === 'err.not_allowed' && r5.data === null)
  let fresh: unknown = null
  const r6 = await readThrough({ kv, user: 'u1', key: K, online: () => true, slowMs: 20, now: () => 2000, onFresh: r => { fresh = r.data },
    fetch: () => sleep(80).then(() => answer([{ paid: 9 }])) })
  ok('a slow network: the kept answer after the wait', r6.cachedAt === 1000 && fresh === null)
  await sleep(120)
  ok("... and the network's answer replaces it when it comes", JSON.stringify(fresh) === '[{"paid":9}]' && kv.m.get(`u1|${K}`)?.at === 2000)
  const r7 = await readThrough({ kv, user: 'u1', key: '/rest/v1/rpc/nothing_kept|{}', online: () => true, slowMs: 10, fetch: () => sleep(40).then(() => answer(7)) })
  ok('slow with nothing kept: wait for the network', r7.data === 7 && r7.cachedAt === undefined)
  for (const key of ['/rest/v1/player_private?select=*', '/rest/v1/player_guardians?player_id=eq.1', '/storage/v1/object/sign/documents/a.pdf', '/rest/v1/rpc/push_devices|{}',
                     '/rest/v1/assistant_messages?select=*', '/rest/v1/rpc/ai_usage_summary|{}', '/functions/v1/assistant', '/rest/v1/rpc/report_export|{}']) {
    const kv2 = memKV()
    await readThrough({ kv: kv2, user: 'u1', key, online: () => true, fetch: async () => answer('secret') })
    if (kv2.m.size) ok(`never kept: ${key}`, false)
  }
  ok('never kept: private details, guardians, files and links, push keys, the assistant, AI usage, exports', !cacheable('/rest/v1/player_private?x') && cacheable(K))
  const r8 = await readThrough({ kv, user: null, key: K, online: () => false, fetch: async () => offline })
  ok('signed out: nothing is read from the cache', r8.cachedAt === undefined && r8.error !== null)
  await readThrough({ kv, user: 'u2', key: K, online: () => true, fetch: async () => answer('u2 data') })
  await forgetUser(kv, 'u1')
  ok("sign-out wipes that user's copies only", !kv.m.has(`u1|${K}`) && kv.m.has(`u2|${K}`))
  await forgetUser(kv, null)
  ok('another user signs in: everything goes', kv.m.size === 0)
  ok('a network failure is told apart from a refusal', isNetworkError(offline) && !isNetworkError(refused) && isNetworkError({ error: { message: 'TypeError: Load failed' } }))
}

function memStore(): OutStore & { m: Map<string, OutItem> } {
  const m = new Map<string, OutItem>()
  return { m, list: async u => [...m.values()].filter(i => i.user === u).map(i => ({ ...i })), put: async i => { m.set(i.id, { ...i }) }, del: async id => { m.delete(id) } }
}

async function queue() {
  const store = memStore()
  let t = 100, seq = 0
  const seen: string[] = []
  const applied = new Set<string>()
  let net = false
  let refuse: string | null = null
  // the database: applies each id once; refuses what it is told to
  const send: Send = async (id, fn) => {
    seen.push(`${id}:${fn}`)
    if (!net) return { ok: false, network: true, error: 'TypeError: Failed to fetch' }
    if (refuse === id) return { ok: false, network: false, error: 'err.review_already_decided' }
    if (applied.has(id)) return { ok: true, result: 'repeat' }
    applied.add(id); return { ok: true, result: 'applied' }
  }
  const ob = createOutbox(store, send, { now: () => t++, newId: () => `id${++seq}` })
  const a = await ob.enqueue('u1', 'payment_add', { p_amount_agorot: 150000 }, 'תשלום')
  const b = await ob.enqueue('u1', 'review_decide', { p_id: 'r1', p_action: 'done', p_expect_status: 'open' }, 'החלטה')
  const c = await ob.enqueue('u1', 'notification_read', { p_id: 'n1' }, 'נקראה')
  await ob.enqueue('u2', 'payment_delete', { p_id: 'p9' }, 'מחיקה')
  ok('each write waits with an id made for it, per user', (await ob.list('u1')).map(i => i.id).join() === 'id1,id2,id3' && (await ob.list('u2')).length === 1)
  let r = await ob.flush('u1')
  ok('no network: the round stops at the first item and nothing is lost', r.stopped && r.sent === 0 && (await ob.list('u1')).length === 3 && (await ob.list('u1')).every(i => i.state === 'waiting'))
  ok('a waiting item can be cancelled', await ob.cancel('u1', c.id) && (await ob.list('u1')).length === 2)
  ok('another user cannot cancel mine', !(await ob.cancel('u2', a.id)) && (await ob.list('u1')).length === 2)
  net = true; refuse = b.id; seen.length = 0
  r = await ob.flush('u1')
  const left = await ob.list('u1')
  ok('the network returns: sent in order, oldest first', seen.join() === 'id1:payment_add,id2:review_decide')
  ok('a refusal is kept as failed with the reason, never dropped', r.sent === 1 && r.failed === 1 && left.length === 1 && left[0].id === b.id && left[0].state === 'failed' && left[0].error === 'err.review_already_decided')
  seen.length = 0
  await ob.flush('u1')
  ok('a failed item is not sent again by itself', seen.length === 0)
  ok('a failed item cannot be cancelled as if waiting; it is dismissed by the person', !(await ob.cancel('u1', b.id)) && await ob.dismiss('u1', b.id) && (await ob.list('u1')).length === 0)
  ok('each id was applied exactly once', applied.size === 1 && applied.has('id1'))
  // an answer lost on the way back: the same id is sent again and the database answers "repeat"
  const d = await ob.enqueue('u1', 'payment_add', { p_amount_agorot: 1 }, 'תשלום')
  applied.add(d.id)
  r = await ob.flush('u1')
  ok('sending again after a lost answer applies nothing twice', r.sent === 1 && applied.size === 2 && (await ob.list('u1')).length === 0)
  // a page closed while sending
  const e = await ob.enqueue('u1', 'clause_set_status', { p_id: 'k1', p_status: 'used' }, 'סעיף')
  await store.put({ ...e, state: 'sending' })
  await ob.recover('u1')
  ok('an item left "sending" by a closed page waits again', (await ob.list('u1'))[0].state === 'waiting')
  await ob.flush('u1')
  // too old
  const f = await ob.enqueue('u1', 'payment_delete', { p_id: 'p1' }, 'מחיקה')
  t += 21 * 24 * 3600 * 1000; seen.length = 0
  await ob.flush('u1')
  ok('an item older than twenty days is not sent; it is shown as failed', seen.length === 0 && (await ob.list('u1')).find(i => i.id === f.id)?.error === TOO_OLD)
  ok('only the writes people do on the go may wait', isQueueable('payment_add') && isQueueable('review_decide_many') && !isQueueable('contract_update') && !isQueueable('sync_request'))
  let threw = false
  try { await ob.enqueue('u1', 'contract_update' as never, {}, 'x') } catch { threw = true }
  ok('a contract edit cannot be queued', threw)
  // two rounds at once share one
  const g = await ob.enqueue('u2', 'payment_add', {}, 'x')
  const [x1, x2] = await Promise.all([ob.flush('u2'), ob.flush('u2')])
  ok('two rounds asked at once are one round', x1 === x2 || (x1.sent + x2.sent === 2 && !(await ob.list('u2')).some(i => i.id === g.id)))
}

// ───────── audit E17: rights taken away, and old copies ─────────
async function rights() {
  const kv = memKV()
  const day = 24 * 60 * 60 * 1000
  const read = (user: string, now: number, online = false) => readThrough({ kv, user, key: K, online: () => online, now: () => now, fetch: async () => answer([{ paid: 7 }]) })
  await read('u1', 1000, true)
  const fin = accessFingerprint({ role: 'finance', team_ids: [], department_ids: [] }, { payments: 2, contracts: 1 })
  ok('rights: the fingerprint does not depend on the order of areas or teams',
    accessFingerprint({ role: 'dept_manager', team_ids: ['b', 'a'] }, { b: 1, a: 2 }) === accessFingerprint({ role: 'dept_manager', team_ids: ['a', 'b'] }, { a: 2, b: 1 }))
  ok('rights: the first fingerprint on a device clears what was kept before it (the rights it was kept under are not known)', await syncAccess(kv, 'u1', fin, () => 1) && !kv.m.has(`u1|${K}`))
  await read('u1', 2000, true)
  ok('rights: the same rights again: the kept reads stay', !(await syncAccess(kv, 'u1', fin)) && kv.m.has(`u1|${K}`))
  const noPay = accessFingerprint({ role: 'finance', team_ids: [], department_ids: [] }, { payments: 0, contracts: 1 })
  ok('rights: payments taken away: every kept read of the user goes, before anything is shown', (await syncAccess(kv, 'u1', noPay)) && !kv.m.has(`u1|${K}`) && kv.m.has(`u1|${ACCESS_KEY}`))
  const r = await read('u1', 3000)
  ok('rights: offline after that: no pay data is shown (err.offline_nocache)', r.data === null && r.error?.message === OFFLINE_NO_COPY)
  await read('u2', 1000, true)
  await syncAccess(kv, 'u2', accessFingerprint({ role: 'dept_manager', team_ids: ['t1'] }, { payments: 1 }))
  await read('u2', 1000, true); await read('u1', 1000, true)
  await syncAccess(kv, 'u2', accessFingerprint({ role: 'dept_manager', team_ids: ['t1', 't2'] }, { payments: 1 }))
  ok('rights: a team added or removed also counts as a change', !kv.m.has(`u2|${K}`))
  ok('rights: another user\'s kept reads are untouched', kv.m.has(`u1|${K}`))
  // a copy older than 14 days is not shown
  await read('u1', 10_000, true)
  ok('age: a copy of 13 days is shown', (await read('u1', 10_000 + 13 * day)).cachedAt === 10_000)
  const old = await read('u1', 10_000 + MAX_AGE_MS + 1)
  ok('age: a copy older than 14 days is not shown (err.offline_nocache)', old.data === null && old.error?.message === OFFLINE_NO_COPY && MAX_AGE_MS === 14 * day)
}

// ───────── audit E18: signing out takes the device's push off the account ─────────
async function push() {
  const mk = (online: boolean, removeOk = true, hang = false) => {
    const st = { removed: [] as string[], unsub: 0, mark: null as string | null }
    const sub: LocalSub = { endpoint: 'https://fcm.googleapis.com/x', unsubscribe: async () => { st.unsub++; return true } }
    const d: PushLeaveDeps = {
      sub: async () => sub, online: () => online,
      remove: async e => { if (hang) await sleep(200); st.removed.push(e); return { error: removeOk ? null : { message: 'x' } } },
      getMark: () => st.mark, setMark: v => { st.mark = v },
    }
    return { d, st }
  }
  let x = mk(true)
  ok('push: online sign-out removes the subscription on the database and on the device', (await leavePush(x.d, 'u1')) === 'removed' && x.st.removed.length === 1 && x.st.unsub === 1 && x.st.mark === null)
  x = mk(false)
  ok('push: offline sign-out marks it on the device (and ends the local subscription)', (await leavePush(x.d, 'u1')) === 'marked' && x.st.removed.length === 0 && JSON.parse(x.st.mark!).user === 'u1')
  ok('push: the next sign-in by another user removes the old subscription first, and the mark', (await settleLeftPush(x.d, 'u2')) === 'cleared' && x.st.unsub >= 2 && x.st.mark === null && x.st.removed.length === 0)
  x = mk(false); await leavePush(x.d, 'u1')
  ok('push: the same user back: his row on the database goes too', (await settleLeftPush(x.d, 'u1')) === 'cleared' && x.st.removed.length === 1 && x.st.mark === null)
  x = mk(true, true, true)
  const t0 = Date.now()
  ok('push: a database that does not answer does not hold the sign-out (short wait, then the mark)', (await leavePush(x.d, 'u1', 50)) === 'marked' && Date.now() - t0 < 150 && x.st.mark !== null)
  x = mk(true, false)
  ok('push: a refusal also leaves the mark', (await leavePush(x.d, 'u1')) === 'marked')
  const none: PushLeaveDeps = { sub: async () => null, online: () => true, remove: async () => ({ error: null }), getMark: () => null, setMark: () => {} }
  ok('push: no subscription, nothing to do', (await leavePush(none, 'u1')) === 'none' && (await settleLeftPush(none, 'u1')) === 'none')
}

// ───────── audit D15: the club's date around midnight ─────────
function dates() {
  ok('date: 23:30 UTC on 13 December is 14 December in Israel', clubDate('2026-12-13T23:30:00+00:00') === '2026-12-14' && clubDate('2026-12-13T23:30:00Z') === '2026-12-14')
  ok('date: 21:59 UTC on 13 December is still the 13th', clubDate('2026-12-13T21:59:00Z') === '2026-12-13')
  ok('date: summer: 21:30 UTC on 13 June is the 14th', clubDate('2026-06-13T21:30:00.123456+00:00') === '2026-06-14')
  ok('date: a plain date stays itself', clubDate('2027-05-31') === '2027-05-31' && clubDate(null) === '' && clubDate('x') === '')
  ok('date: today is the club\'s', clubToday(new Date('2026-12-13T23:30:00Z')) === '2026-12-14')
}

await cache()
await queue()
await rights()
await push()
dates()
console.log(`${n - fails} of ${n} passed`)
if (fails) process.exit(1)
