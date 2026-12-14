// The display blocks of an answer, drawn from the rows the server put in them (never from the model's words):
// stat tiles, a table that scrolls inside its frame with the first column pinned, bars and a ranking (the bars grow from
// the start side, as on the forecast screen), and a line over time drawn in SVG (time runs left to right).
import { Link } from 'react-router-dom'
import { Card, ScrollX, Stat, Td, Th, cx } from './ui'
import { fmt, isNumeric, type Block, type ChartBlock, type Unit } from '../lib/assistant'
import { t } from '../i18n'

function Val({ v, unit, className }: { v: unknown; unit: Unit; className?: string }) {
  const s = fmt(v, unit)
  return isNumeric(unit) ? <bdi className={cx('num whitespace-nowrap', className)}>{s}</bdi> : <bdi className={className}>{s}</bdi>
}

function Title({ text }: { text: string }) {
  return text ? <h3 className="mb-2 text-[15px] font-bold">{text}</h3> : null
}

function Stats({ b }: { b: Extract<Block, { kind: 'stat' }> }) {
  return (
    <div>
      <Title text={b.title} />
      <div className={cx('grid gap-3', b.items.length === 1 ? 'grid-cols-1 sm:max-w-xs' : 'grid-cols-1 min-[400px]:grid-cols-2', b.items.length >= 3 && '2xl:grid-cols-4')}>
        {b.items.map((it, i) => <Stat key={i} label={it.label} value={<Val v={it.value} unit={it.unit} className="text-[22px] sm:text-[26px]" />} />)}
      </div>
    </div>
  )
}

function Table({ b }: { b: Extract<Block, { kind: 'table' }> }) {
  return (
    <div>
      <Title text={b.title} />
      <Card className="overflow-hidden">
        <ScrollX className="max-h-[420px] overflow-y-auto">
          <table className="w-full text-[14px]">
            <thead className="sticky top-0 z-10 bg-card"><tr className="border-b border-line-2">{b.columns.map(c => <Th key={c.key}>{c.label}</Th>)}</tr></thead>
            <tbody>
              {b.rows.map((r, i) => (
                <tr key={i} className="border-b border-line last:border-0">
                  {r.map((v, j) => {
                    const id = j === b.link_col ? b.player_ids?.[i] : null
                    const unit = b.columns[j]?.unit ?? 'text'
                    const long = !isNumeric(unit) && String(v ?? '').length > 32
                    return (
                      <Td key={j} className={cx(j === 0 && 'font-semibold', long ? 'min-w-[14rem]' : 'whitespace-nowrap')}>
                        {id ? <Link to={`/players/${id}`} className="tap-auto text-brand-dark hover:underline"><Val v={v} unit={unit} /></Link> : <Val v={v} unit={unit} />}
                      </Td>
                    )
                  })}
                </tr>
              ))}
            </tbody>
          </table>
        </ScrollX>
        {b.cut && <p className="border-t border-line px-4 py-2 text-[13px] text-muted">{t('ai.cut')}</p>}
      </Card>
    </div>
  )
}

function Bars({ b }: { b: ChartBlock }) {
  const max = Math.max(0, ...b.items.map(x => Math.abs(x.value)))
  return (
    <div>
      <Title text={b.title} />
      <Card className="p-4">
        <ol className="space-y-2.5" aria-label={b.title || t(b.kind === 'rank' ? 'ai.kind.rank' : 'ai.kind.bar')}>
          {b.items.map((x, i) => {
            const pct = max > 0 ? Math.max(x.value > 0 ? 1.5 : 0, (Math.abs(x.value) / max) * 100) : 0
            return (
              <li key={i} className="grid grid-cols-1 gap-1 sm:grid-cols-[minmax(0,12rem)_minmax(0,1fr)] sm:items-center sm:gap-3">
                <div className="flex min-w-0 items-center gap-1.5 text-[14px]">
                  {b.kind === 'rank' && <span className="num w-5 shrink-0 text-muted">{i + 1}</span>}
                  {x.player_id ? <Link to={`/players/${x.player_id}`} className="tap-auto truncate font-semibold text-brand-dark hover:underline"><bdi>{x.label}</bdi></Link>
                    : <span className="truncate font-semibold"><bdi>{fmt(x.label, 'text')}</bdi></span>}
                </div>
                <div className="flex min-w-0 items-center gap-2">
                  <div className="h-3.5 min-w-0 flex-1" aria-hidden><div className={cx('h-full rounded-e-full', x.value < 0 ? 'bg-good' : 'bg-text/60')} style={{ width: `${pct}%` }} /></div>
                  <span className="shrink-0 text-end text-[13px] font-semibold"><Val v={x.value} unit={b.unit} /></span>
                </div>
              </li>
            )
          })}
        </ol>
      </Card>
    </div>
  )
}

function Line({ b }: { b: ChartBlock }) {
  const W = 600, H = 160, pts = b.items
  const vals = pts.map(p => p.value)
  const lo = Math.min(0, ...vals), hi = Math.max(...vals, lo + 1)
  const x = (i: number) => (pts.length === 1 ? W / 2 : (i / (pts.length - 1)) * W)
  const y = (v: number) => H - ((v - lo) / (hi - lo)) * (H - 8) - 4
  const path = pts.map((p, i) => `${i ? 'L' : 'M'}${x(i).toFixed(1)},${y(p.value).toFixed(1)}`).join(' ')
  const last = pts[pts.length - 1]
  const mid = pts[Math.floor((pts.length - 1) / 2)]
  return (
    <div>
      <Title text={b.title} />
      <Card className="p-4">
        <div className="mb-2 flex flex-wrap items-baseline justify-between gap-2 text-[13px] text-muted">
          <span>{t('ai.line.last')} <Val v={last.value} unit={b.unit} className="font-semibold text-text" /></span>
          <span>{t('ai.line.max')} <Val v={hi} unit={b.unit} /></span>
        </div>
        {/* time runs left to right on every screen: the chart is laid out left to right on purpose */}
        <div dir="ltr">
          <svg viewBox={`0 0 ${W} ${H}`} preserveAspectRatio="none" className="h-40 w-full" role="img" aria-label={b.title || t('ai.kind.line')}>
            <line x1="0" x2={W} y1={y(lo)} y2={y(lo)} className="stroke-line-2" strokeWidth="1" vectorEffect="non-scaling-stroke" />
            <path d={path} fill="none" className="stroke-brand" strokeWidth="2.5" strokeLinejoin="round" vectorEffect="non-scaling-stroke" />
          </svg>
          <div className="mt-1 flex justify-between gap-2 text-[12.5px] text-muted">
            <span className="num">{fmt(pts[0].label, 'text')}</span>
            {pts.length > 2 && <span className="num">{fmt(mid.label, 'text')}</span>}
            {pts.length > 1 && <span className="num">{fmt(last.label, 'text')}</span>}
          </div>
        </div>
      </Card>
    </div>
  )
}

export function BlockView({ b }: { b: Block }) {
  if (b.kind === 'stat') return <Stats b={b} />
  if (b.kind === 'table') return <Table b={b} />
  if (b.kind === 'line') return b.items.length ? <Line b={b} /> : null
  return b.items.length ? <Bars b={b} /> : null
}
