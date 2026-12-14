// The browser's own database (IndexedDB), as little as the app needs: the kept reads and the queue of writes.
// Each call is one transaction that resolves when it completes; nothing waits on other work inside a transaction.
import type { Entry, KV } from './cacheCore'
import type { OutItem, OutStore } from './outboxCore'

const NAME = 'hadera-next'
const VERSION = 1
let opening: Promise<IDBDatabase> | null = null

function open(): Promise<IDBDatabase> {
  if (opening) return opening
  opening = new Promise<IDBDatabase>((resolve, reject) => {
    if (typeof indexedDB === 'undefined') return reject(new Error('no indexedDB'))
    const req = indexedDB.open(NAME, VERSION)
    req.onupgradeneeded = () => {
      const db = req.result
      if (!db.objectStoreNames.contains('reads')) db.createObjectStore('reads')
      if (!db.objectStoreNames.contains('outbox')) db.createObjectStore('outbox', { keyPath: 'id' }).createIndex('user', 'user')
    }
    req.onsuccess = () => {
      const db = req.result
      // a newer version of the app in another tab needs the database: let it go, and open again on the next call
      db.onversionchange = () => { db.close(); opening = null }
      resolve(db)
    }
    req.onerror = () => { opening = null; reject(req.error) }
    req.onblocked = () => { /* another tab still holds the old version; the request completes when it closes */ }
  })
  return opening
}

function run<T>(store: 'reads' | 'outbox', mode: IDBTransactionMode, work: (s: IDBObjectStore) => IDBRequest<T> | void): Promise<T | undefined> {
  return open().then(db => new Promise<T | undefined>((resolve, reject) => {
    const tx = db.transaction(store, mode)
    let out: T | undefined
    const req = work(tx.objectStore(store))
    if (req) req.onsuccess = () => { out = req.result }
    tx.oncomplete = () => resolve(out)
    tx.onerror = () => reject(tx.error)
    tx.onabort = () => reject(tx.error)
  }))
}

export const readsKV: KV = {
  get: key => run<Entry>('reads', 'readonly', s => s.get(key) as IDBRequest<Entry>),
  set: (key, value) => run('reads', 'readwrite', s => { s.put(value, key) }).then(() => undefined),
  clear: prefix => run('reads', 'readwrite', s => {
    if (!prefix) { s.clear(); return }
    // the keys of one user lie between "<user>|" and "<user>|￿"
    s.delete(IDBKeyRange.bound(prefix, prefix + '￿'))
  }).then(() => undefined),
}

export const outboxStore: OutStore = {
  list: user => run<OutItem[]>('outbox', 'readonly', s => s.index('user').getAll(user) as IDBRequest<OutItem[]>).then(x => x ?? []),
  put: item => run('outbox', 'readwrite', s => { s.put(item) }).then(() => undefined),
  del: id => run('outbox', 'readwrite', s => { s.delete(id) }).then(() => undefined),
}
/** sign-out: the user's waiting writes go with them */
export const clearOutbox = (user: string) => outboxStore.list(user).then(items => Promise.all(items.map(i => outboxStore.del(i.id)))).then(() => undefined)
