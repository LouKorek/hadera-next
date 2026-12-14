// What the shell says about the network: no network (and what still works), a screen that shows kept data and from
// when, and the writes that wait to be sent: how many, the list, cancel a waiting one, see why one failed.
import { useEffect, useState } from 'react'
import { CloudOff, History, RefreshCw, Send } from 'lucide-react'
import { useStale } from '../lib/data'
import { cancelItem, dismissItem, flush, useOutbox, type OutItem } from '../lib/outbox'
import { Badge, Button, Modal, cx } from './ui'
import { stickVar } from './frame'
import { dateTime as whenText, hasKey, t, type Key } from '../i18n'

export function useOnline(): boolean {
  const [on, setOn] = useState(typeof navigator === 'undefined' || navigator.onLine !== false)
  useEffect(() => {
    const a = () => setOn(true), b = () => setOn(false)
    window.addEventListener('online', a); window.addEventListener('offline', b)
    return () => { window.removeEventListener('online', a); window.removeEventListener('offline', b) }
  }, [])
  return on
}

const reason = (e?: string) => (e && hasKey(e) ? t(e as Key) : t('err.general'))

function Item({ it }: { it: OutItem }) {
  const st = it.state
  return (
    <li className="flex flex-col gap-1.5 border-b border-line py-3 last:border-0 sm:flex-row sm:items-center sm:gap-3">
      <div className="min-w-0 flex-1">
        <div className="font-semibold"><bdi>{it.label}</bdi></div>
        <div className="text-sm text-muted">{t('outbox.at', { when: whenText(new Date(it.at).toISOString()) })}</div>
        {st === 'failed' && <div className="text-sm text-danger">{t('outbox.why', { reason: reason(it.error) })}</div>}
      </div>
      <div className="flex items-center gap-2">
        <Badge tone={st === 'failed' ? 'bad' : st === 'sending' ? 'info' : 'neutral'}>{t(`outbox.st.${st}`)}</Badge>
        {st === 'waiting' && <Button className="h-11" onClick={() => cancelItem(it.id)}>{t('outbox.cancel')}</Button>}
        {st === 'failed' && <Button className="h-11" onClick={() => dismissItem(it.id)}>{t('outbox.dismiss')}</Button>}
      </div>
    </li>
  )
}

/** The bar at the top of every screen (from a tablet up it stays in view above the screen's title); empty when the network is there, nothing is kept on the screen and nothing waits. */
export function OfflineBar({ onRefresh }: { onRefresh: () => void }) {
  const online = useOnline()
  const stale = useStale()
  const items = useOutbox()
  const [open, setOpen] = useState(false)
  const waiting = items.filter(i => i.state !== 'failed').length
  const failed = items.filter(i => i.state === 'failed').length
  if (online && stale.since === null && items.length === 0) return null
  return (
    <div ref={stickVar('--offline-h')} className="offline-bar mb-4 space-y-2" data-tour="offline-bar">
      {!online && (
        <div role="status" className="flex items-start gap-2.5 rounded-lg border border-warn/40 bg-warn-soft px-3.5 py-2.5 text-[15px] text-text">
          <CloudOff size={18} className="mt-0.5 shrink-0 text-warn" /><span>{t('offline.banner')}</span>
        </div>
      )}
      {(stale.since !== null || items.length > 0) && (
        <div className="flex flex-wrap items-center gap-2">
          {stale.since !== null && (
            <span role="status" className="inline-flex min-h-11 items-center gap-2 rounded-lg bg-black/5 px-3 text-sm text-muted">
              <History size={15} className="shrink-0" />{t('offline.cached', { when: whenText(new Date(stale.since).toISOString()) })}
              {stale.fresh && <button type="button" onClick={onRefresh} className="ms-1 inline-flex min-h-11 items-center gap-1 font-semibold text-brand hover:underline"><RefreshCw size={14} />{t('offline.refresh')}</button>}
            </span>
          )}
          {items.length > 0 && (
            <button type="button" onClick={() => setOpen(true)} className={cx('inline-flex min-h-11 items-center gap-2 rounded-lg border px-3 text-sm font-semibold',
              failed ? 'border-danger/40 bg-danger-soft text-danger' : 'border-line-2 bg-card text-text hover:border-text/40')}>
              <Send size={15} className="shrink-0 rtl:-scale-x-100" />
              {waiting > 0 && <span>{t('outbox.count', { n: waiting })}</span>}
              {waiting > 0 && failed > 0 && <span aria-hidden>·</span>}
              {failed > 0 && <span>{t('outbox.countFailed', { n: failed })}</span>}
            </button>
          )}
        </div>
      )}
      <Modal open={open} onClose={() => setOpen(false)} title={t('outbox.title')}
        footer={<><Button onClick={() => setOpen(false)}>{t('common.close')}</Button>{online && waiting > 0 && <Button variant="primary" onClick={() => { void flush() }}><Send size={15} className="rtl:-scale-x-100" />{t('outbox.sendNow')}</Button>}</>}>
        <p className="mb-2 text-[15px] text-muted">{t('outbox.desc')}</p>
        {items.length === 0 ? <p className="py-4 text-center text-muted">{t('outbox.empty')}</p> : <ul>{items.map(i => <Item key={i.id} it={i} />)}</ul>}
      </Modal>
    </div>
  )
}
