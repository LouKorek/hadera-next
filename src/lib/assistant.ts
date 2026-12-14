// The assistant on the client: the shapes the database and the function return, the streamed call (lines of JSON:
// progress steps, then the saved answer), how a value of a block is written, and the light formatting of an answer
// (paragraphs, "- " lists, **bold**, [name](player:<id>) links). Nothing here renders HTML from text.
import { createElement, Fragment, type ReactNode } from 'react'
import { Link } from 'react-router-dom'
import { supabase, SUPABASE_KEY, SUPABASE_URL } from './supabase'
import { date, hasKey, money, num, t } from '../i18n'

export type Unit = 'agorot' | 'number' | 'percent' | 'date' | 'text' | 'usd_micro'
export type Block =
  | { kind: 'stat'; title: string; items: { label: string; value: unknown; unit: Unit }[] }
  | { kind: 'table'; title: string; columns: { key: string; label: string; unit: Unit }[]; rows: unknown[][]; player_ids: (string | null)[] | null; link_col: number | null; cut: boolean }
  | ChartBlock
export interface ChartBlock { kind: 'bar' | 'rank' | 'line'; title: string; unit: Unit; items: { label: string; value: number; player_id: string | null }[] }
export type FailCode = 'no_credit' | 'key_rejected' | 'busy' | 'timeout' | 'refusal' | 'stopped' | 'failed' | 'too_long'
export type Step = 'think' | 'query' | 'show' | 'write'

export interface Thread { id: string; title: string; created_at: string; updated_at: string }
export interface Message {
  id: string; thread_id?: string; role: 'user' | 'assistant'; text: string; blocks: Block[]; error: FailCode | null
  cost_micro?: number; created_at: string
}
export interface UsageSummary {
  month: string; target_usd: number; total_micro: number; percent: number | null; calls: number; questions: number
  by_kind: { doc: number; assistant: number }
  by_day: { day: string; doc: number; assistant: number }[]
  by_user: { user_id: string; name: string | null; micro: number; calls: number }[]
  months: { month: string; total_micro: number }[]
}

/** millionths of a dollar → "$ 12.34" (below a cent: "$ 0.004") */
export function usd(micro: number): string {
  const d = (Number(micro) || 0) / 1_000_000
  const digits = d > 0 && d < 0.01 ? 3 : 2
  return `$ ${new Intl.NumberFormat('en-US', { minimumFractionDigits: digits, maximumFractionDigits: digits }).format(d)}`
}

/** A value of a block, written the way the rest of the system writes it. */
export function fmt(v: unknown, unit: Unit): string {
  if (v === null || v === undefined || v === '') return '–'
  const n = Number(v)
  switch (unit) {
    case 'agorot': return Number.isFinite(n) ? money(n) : String(v)
    case 'usd_micro': return Number.isFinite(n) ? usd(n) : String(v)
    case 'percent': return Number.isFinite(n) ? `${num(Math.round(n * 10) / 10)}%` : String(v)
    case 'date': return typeof v === 'string' && /^\d{4}-\d{2}-\d{2}/.test(v) ? date(v) : String(v)
    case 'number': return Number.isFinite(n) && typeof v !== 'boolean' ? num(n) : String(v)
    default:
      if (typeof v === 'boolean') return v ? t('common.yes') : t('common.no')
      if (typeof v === 'string' && /^\d{4}-\d{2}-\d{2}$/.test(v)) return date(v)
      if (typeof v === 'object') return JSON.stringify(v)
      return String(v)
  }
}
/** numbers and dates keep their own direction inside the Hebrew line */
export const isNumeric = (u: Unit) => u !== 'text'

// ───────── the answer's light formatting ─────────
const LINK = /\[([^\]\n]{1,80})\]\(player:([0-9a-f-]{36})\)/gi
function inline(s: string, key: string): ReactNode[] {
  const out: ReactNode[] = []
  let i = 0
  // links first, then **bold** inside the plain parts
  for (const m of s.matchAll(LINK)) {
    if (m.index! > i) out.push(...bold(s.slice(i, m.index), `${key}b${i}`))
    out.push(createElement(Link, { key: `${key}l${m.index}`, to: `/players/${m[2]}`, className: 'tap-auto font-semibold text-brand-dark underline underline-offset-2' }, createElement('bdi', null, m[1])))
    i = m.index! + m[0].length
  }
  if (i < s.length) out.push(...bold(s.slice(i), `${key}b${i}`))
  return out
}
function bold(s: string, key: string): ReactNode[] {
  return s.split(/\*\*([^*]+)\*\*/g).map((part, j) => (j % 2 ? createElement('strong', { key: `${key}${j}`, className: 'font-bold' }, part) : part))
}
/** Paragraphs and "- " lists, with bold and player links. */
export function renderAnswer(text: string): ReactNode {
  const parts: ReactNode[] = []
  const lines = text.replace(/\r/g, '').split('\n')
  let para: string[] = [], list: string[] = []
  const flushPara = () => { if (para.length) parts.push(createElement('p', { key: `p${parts.length}` }, ...inline(para.join(' '), `p${parts.length}`))); para = [] }
  const flushList = () => {
    if (list.length) parts.push(createElement('ul', { key: `u${parts.length}`, className: 'list-disc space-y-1 ps-5' },
      ...list.map((li, k) => createElement('li', { key: k }, ...inline(li, `u${parts.length}-${k}`)))))
    list = []
  }
  for (const raw of lines) {
    const l = raw.trim()
    if (!l) { flushPara(); flushList(); continue }
    const item = /^[-•*]\s+(.*)$/.exec(l) ?? /^\d+[.)]\s+(.*)$/.exec(l)
    if (item) { flushPara(); list.push(item[1]) } else { flushList(); para.push(l.replace(/^#+\s*/, '')) }
  }
  flushPara(); flushList()
  return createElement(Fragment, null, ...parts)
}
/** The answer as plain text, for copying: links become names, bold marks go. */
export const plainAnswer = (text: string) => text.replace(LINK, '$1').replace(/\*\*([^*]+)\*\*/g, '$1')

// ───────── the call ─────────
export type AskEvent = { t: 'start'; thread_id: string } | { t: 'step'; step: Step } | { t: 'done'; thread_id: string; message: Message }
/** Asks the assistant. Progress arrives through onEvent; the saved answer is the last event. A refusal before the
 *  question starts (not allowed, too long) throws its code. */
export async function ask(threadId: string | null, question: string, onEvent: (e: AskEvent) => void, signal: AbortSignal): Promise<void> {
  const { data } = await supabase.auth.getSession()
  const token = data.session?.access_token
  if (!token) throw new Error('err.not_allowed')
  const res = await fetch(`${SUPABASE_URL}/functions/v1/assistant`, {
    method: 'POST', signal,
    headers: { Authorization: `Bearer ${token}`, apikey: SUPABASE_KEY, 'Content-Type': 'application/json' },
    body: JSON.stringify({ thread_id: threadId, question }),
  })
  if (!res.ok || !res.body) {
    const j = await res.json().catch(() => null) as { error?: string } | null
    throw new Error(j?.error && /^err\./.test(j.error) ? j.error : 'ai.err.failed')
  }
  const reader = res.body.getReader()
  const dec = new TextDecoder()
  let buf = ''
  for (;;) {
    const { value, done } = await reader.read()
    if (done) break
    buf += dec.decode(value, { stream: true })
    let nl: number
    while ((nl = buf.indexOf('\n')) >= 0) {
      const line = buf.slice(0, nl).trim(); buf = buf.slice(nl + 1)
      if (line) { try { onEvent(JSON.parse(line) as AskEvent) } catch { /* a broken line is skipped */ } }
    }
  }
}

/** The words of a failure, for the person. */
export const failText = (code: string): string => { const k = `ai.err.${code}`; return hasKey(k) ? t(k) : t('ai.err.failed') }
