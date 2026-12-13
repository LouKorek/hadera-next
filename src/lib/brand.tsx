import { t } from '../i18n'

/** The crest of Hapoel Hadera, on a white disc so it reads on the dark menu as well. */
export function Crest({ size = 44, className }: { size?: number; className?: string }) {
  return <img src="/brand/logo.png" alt={t('app.club')} width={size} height={size} className={className} style={{ width: size, height: size, borderRadius: '50%', background: '#fff', objectFit: 'contain' }} />
}
/** Three leaning stripes in the club's red and white: the mark that sits behind headers. */
export function Stripes({ className }: { className?: string }) {
  return <div aria-hidden="true" className={className} style={{ background: 'repeating-linear-gradient(90deg, #d71920 0 10px, #fff 10px 20px, transparent 20px 44px)', transform: 'skewX(-18deg)' }} />
}
