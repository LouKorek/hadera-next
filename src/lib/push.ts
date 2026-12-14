// Web Push on this device: where it stands, turning it on and off, and a test. The browser's subscription is made with
// the system's public key (push_public_key) and saved with push_subscribe; the private key never leaves the server.
import { supabase } from './supabase'
import { isInstalled } from './install'
import { t, tErr, type Key } from '../i18n'
import { leavePush, settleLeftPush, type PushLeaveDeps } from './offline/pushLeave'

export type PushState = 'loading' | 'unsupported' | 'ios-install' | 'blocked' | 'nosw' | 'off' | 'on'

export const isIos = (): boolean => /iPad|iPhone|iPod/.test(navigator.userAgent) || (navigator.platform === 'MacIntel' && navigator.maxTouchPoints > 1)
const supported = (): boolean => 'serviceWorker' in navigator && typeof window.PushManager !== 'undefined' && typeof window.Notification !== 'undefined'

/** "iPhone · Safari": a short name for the device, from the browser's own description. */
export function deviceLabel(): string {
  const ua = navigator.userAgent
  const os = isIos() ? (/iPad/.test(ua) || navigator.maxTouchPoints > 1 && !/iPhone/.test(ua) ? 'iPad' : 'iPhone') : /Android/.test(ua) ? 'Android' : /Windows/.test(ua) ? 'Windows' : /Mac OS X/.test(ua) ? 'Mac' : /Linux/.test(ua) ? 'Linux' : ''
  const br = /Edg\//.test(ua) ? 'Edge' : /SamsungBrowser/.test(ua) ? 'Samsung Internet' : /Firefox\//.test(ua) ? 'Firefox' : /Chrome\//.test(ua) ? 'Chrome' : /Safari\//.test(ua) ? 'Safari' : ''
  return [os, br].filter(Boolean).join(' · ')
}

async function registration(): Promise<ServiceWorkerRegistration | undefined> {
  try { return await navigator.serviceWorker.getRegistration() } catch { return undefined }
}

/** Where push stands on this device. On: the browser has a subscription and the server knows it. */
export async function pushState(): Promise<PushState> {
  if (!supported()) return isIos() && !isInstalled() ? 'ios-install' : 'unsupported'
  if (Notification.permission === 'denied') return 'blocked'
  const reg = await registration()
  if (!reg) return 'nosw'
  const sub = await reg.pushManager.getSubscription().catch(() => null)
  if (!sub || Notification.permission !== 'granted') return 'off'
  const { data } = await supabase.rpc('push_devices')
  return ((data as { endpoint: string }[] | null) ?? []).some(d => d.endpoint === sub.endpoint) ? 'on' : 'off'
}

/** base64url to bytes, as applicationServerKey takes them */
function keyBytes(b64: string): Uint8Array<ArrayBuffer> {
  // the URL alphabet back to standard base64: "a-b_c" becomes "a+b/c"
  const s = b64.replace(/-/g, '+').replace(/_/g, '/')
  const bin = atob(s + '='.repeat((4 - (s.length % 4)) % 4))
  return Uint8Array.from(bin, c => c.charCodeAt(0))
}
const wait = (ms: number) => new Promise(r => setTimeout(r, ms))
class PushError extends Error { key: Key; constructor(key: Key) { super(key); this.key = key } }
/** the words for what went wrong */
export const pushErr = (e: unknown): string => e instanceof PushError ? t(e.key) : tErr(e)

/** Asks the browser for permission (first, inside the tap: iPhone requires it), then subscribes and saves the device. */
export async function pushOn(): Promise<void> {
  const perm = await Notification.requestPermission()
  if (perm !== 'granted') throw new PushError('push.err.denied')
  const reg = await registration()
  if (!reg) throw new PushError('push.err.nosw')
  // the key pair is made by the server the first time it is asked for: a few seconds
  let key: string | null = null
  for (let i = 0; i < 6 && !key; i++) {
    const { data, error } = await supabase.rpc('push_public_key')
    if (error) throw error
    key = (data as string | null) ?? null
    if (!key) await wait(2500)
  }
  if (!key) throw new PushError('push.err.nokey')
  const old = await reg.pushManager.getSubscription()
  if (old) { await supabase.rpc('push_unsubscribe', { p_endpoint: old.endpoint }); await old.unsubscribe().catch(() => false) }
  const sub = await reg.pushManager.subscribe({ userVisibleOnly: true, applicationServerKey: keyBytes(key) })
  const j = sub.toJSON()
  const { error } = await supabase.rpc('push_subscribe', { p_endpoint: sub.endpoint, p_p256dh: j.keys?.p256dh ?? '', p_auth: j.keys?.auth ?? '', p_label: deviceLabel() })
  if (error) { await sub.unsubscribe().catch(() => false); throw error }
}

export async function pushOff(): Promise<void> {
  const reg = await registration()
  const sub = await reg?.pushManager.getSubscription()
  if (!sub) return
  await supabase.rpc('push_unsubscribe', { p_endpoint: sub.endpoint })
  await sub.unsubscribe().catch(() => false)
}

// ───────── signing out (the rules are in ./offline/pushLeave.ts) ─────────
const LEFT = 'hn.push.left'
function leaveDeps(): PushLeaveDeps {
  return {
    sub: async () => { const reg = await registration(); return (await reg?.pushManager.getSubscription()) ?? null },
    online: () => navigator.onLine !== false,
    remove: endpoint => supabase.rpc('push_unsubscribe', { p_endpoint: endpoint }),
    getMark: () => { try { return localStorage.getItem(LEFT) } catch { return null } },
    setMark: v => { try { if (v) localStorage.setItem(LEFT, v); else localStorage.removeItem(LEFT) } catch { /* storage blocked */ } },
  }
}
/** Sign-out: this device stops getting the user's pushes (best effort, a short wait at most). */
export const pushLeave = (user: string | null) => ('serviceWorker' in navigator ? leavePush(leaveDeps(), user) : Promise.resolve('none' as const))
/** Sign-in: a subscription left by a sign-out without network goes first. */
export const pushSettle = (user: string) => ('serviceWorker' in navigator ? settleLeftPush(leaveDeps(), user) : Promise.resolve('none' as const))
