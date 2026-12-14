// Reports: pick one of the seven, filter it, see it, and take it as Excel or PDF. Rows and totals come whole from the
// database (report_run for the screen, report_export for a file, which also writes the audit line); this screen only
// lays them out. A file is always made from a fresh answer of the database, so it needs the network.
import { useCallback, useEffect, useMemo, useState } from 'react'
import { useSearchParams } from 'react-router-dom'
import { FileSpreadsheet, FileText, FileX2 } from 'lucide-react'
import { supabase } from '../lib/supabase'
import { read } from '../lib/data'
import { useAuth } from '../lib/auth'
import { useLatest } from '../lib/latest'
import { Alert, Button, Card, Empty, Field, PageHeader, PHONE, Select, Spinner, cx, useMedia } from '../components/ui'
import { HelpButton } from '../layouts/AppShell'
import { TableFrame } from '../components/frame'
import { useOnline } from '../components/Offline'
import { REPORTS, buildModel, cellText, filterWords, isNumeric, isReport, whenText, type Model, type ReportId } from '../lib/reports'
import { monthText } from '../lib/payments'
import { t, tErr, type Key } from '../i18n'

interface TeamRow { id: string; name: string; sort: number }

/** the first day of every month from a season's start to its end */
function seasonMonths(from?: string | null, to?: string | null): string[] {
  if (!from || !to) return []
  const out: string[] = []
  let y = Number(from.slice(0, 4)), m = Number(from.slice(5, 7))
  const ey = Number(to.slice(0, 4)), em = Number(to.slice(5, 7))
  while (y < ey || (y === ey && m <= em)) { out.push(`${y}-${String(m).padStart(2, '0')}-01`); m++; if (m > 12) { m = 1; y++ } }
  return out
}

function Preview({ model }: { model: Model }) {
  return (
    <div className="space-y-5">
      {model.summary.length > 0 && (
        <dl className="grid grid-cols-2 gap-x-5 gap-y-2 sm:flex sm:flex-wrap">
          {model.summary.map(s => <div key={s.label}><dt className="text-sm text-muted">{s.label}</dt><dd className="font-bold">{/[א-ת]/.test(s.value) ? <bdi>{s.value}</bdi> : <bdi className="num whitespace-nowrap">{s.value}</bdi>}</dd></div>)}
        </dl>
      )}
      {model.sections.map(sec => (
        <section key={sec.name}>
          {sec.title && <h3 className="mb-2 text-[17px] font-bold">{sec.title}</h3>}
          {sec.rows.length === 0 ? <p className="rounded-lg border border-line bg-paper/50 px-3 py-3 text-muted">{sec.empty}</p> : (
            <TableFrame label={t('frame.table', { name: sec.title || model.head.title })} className="rounded-lg border border-line">
              <table className="w-full text-[14px]">
                <thead className="bg-paper/70">
                  <tr>{sec.cols.map(c => <th key={c.key} className={cx('whitespace-nowrap px-3 py-2 text-start text-[13px] font-bold text-muted', isNumeric(c.type) && 'text-end')}>{c.label}</th>)}</tr>
                </thead>
                <tbody>
                  {sec.rows.map((r, i) => (
                    <tr key={i} data-total={r.total || undefined} className={cx('border-t border-line', r.total === 'team' && 'bg-paper/60 font-bold [--row-tint:color-mix(in_srgb,var(--color-paper)_60%,transparent)]', r.total === 'all' && 'bg-paper font-extrabold')}>
                      {r.cells.map((c, j) => (
                        <td key={j} className={cx('px-3 py-2 align-top', isNumeric(c.t) || c.t === 'date' || (r.total && j === 0) ? 'whitespace-nowrap' : 'min-w-[7rem]', isNumeric(c.t) && 'text-end')}>
                          {c.v == null ? <span className="text-faint">–</span> : isNumeric(c.t) || c.t === 'date' ? <bdi className="num">{cellText(c)}</bdi> : <bdi>{cellText(c)}</bdi>}
                        </td>
                      ))}
                    </tr>
                  ))}
                </tbody>
              </table>
            </TableFrame>
          )}
        </section>
      ))}
    </div>
  )
}

export default function ReportsPage() {
  const { can, seasons, season: current } = useAuth()
  const online = useOnline()
  const phone = useMedia(PHONE)
  const [params, setParams] = useSearchParams()
  const latest = useLatest()
  const mine = useMemo(() => REPORTS.filter(r => can('reports') && r.areas.every(a => can(a))), [can])
  const asked = params.get('r')
  const id: ReportId | null = isReport(asked) && mine.some(r => r.id === asked) ? asked : mine[0]?.id ?? null
  const def = REPORTS.find(r => r.id === id)
  const seasonId = params.get('season') || current?.id || ''
  const season = seasons.find(s => s.id === seasonId) ?? current
  const team = params.get('team') ?? ''
  const from = params.get('from') ?? ''
  const to = params.get('to') ?? ''
  const [teams, setTeams] = useState<TeamRow[]>([])
  const [model, setModel] = useState<Model | null>(null)
  const [loading, setLoading] = useState(true)
  const [err, setErr] = useState<string | null>(null)
  const [busy, setBusy] = useState<'xlsx' | 'pdf' | null>(null)
  const [note, setNote] = useState<{ ok: boolean; text: string } | null>(null)

  useEffect(() => { read(supabase.from('teams').select('id, name, sort').eq('is_active', true).order('sort')).then(({ data }) => setTeams((data as TeamRow[]) ?? [])) }, [])
  const filters = useMemo(() => ({
    ...(def?.season && seasonId ? { season: seasonId } : {}), ...(team ? { team } : {}),
    ...(def?.months && from ? { from } : {}), ...(def?.months && to ? { to } : {}),
  }), [def, seasonId, team, from, to])

  const load = useCallback(async () => {
    if (!id) { setLoading(false); return }
    const fresh = latest()
    setLoading(true); setErr(null)
    const { data, error } = await read(supabase.rpc('report_run', { p_report: id, p_filters: filters }))
    if (!fresh()) return
    setLoading(false)
    if (error || !data) { setModel(null); setErr(tErr(error)); return }
    setModel(buildModel(data as Record<string, unknown>))
  }, [id, filters, latest])
  useEffect(() => { load() }, [load])

  const set = (k: string, v: string) => setParams(p => { const n = new URLSearchParams(p); if (v) n.set(k, v); else n.delete(k); if (k === 'season') { n.delete('from'); n.delete('to') } return n }, { replace: true })
  const pick = (r: ReportId) => setParams(p => { const n = new URLSearchParams(p); n.set('r', r); return n }, { replace: true })

  async function exportAs(fmt: 'xlsx' | 'pdf') {
    if (!id) return
    setNote(null)
    if (!online) { setNote({ ok: false, text: t('rep.needsNet') }); return }
    setBusy(fmt)
    try {
      // the file comes from a fresh answer of the database, which also writes who exported what
      const { data, error } = await supabase.rpc('report_export', { p_report: id, p_format: fmt, p_filters: filters })
      if (error || !data) { setNote({ ok: false, text: tErr(error) }); return }
      const m = buildModel(data as Record<string, unknown>)
      setModel(m)
      if (fmt === 'xlsx') {
        const { reportWorkbook, saveFile } = await import('../lib/excel')
        saveFile(await reportWorkbook(m), `${m.head.file_name}.xlsx`)
        setNote({ ok: true, text: t('rep.exported', { name: `${m.head.file_name}.xlsx`.replace(/(\d{4}-\d{2}-\d{2}\S*)$/, '\u200e$1') }) })
      } else {
        const { printReport } = await import('../lib/reportPdf')
        printReport(m)
        setNote({ ok: true, text: t('rep.pdfHint') })
      }
    } catch (e) {
      setNote({ ok: false, text: tErr(e) })
    } finally { setBusy(null) }
  }

  if (!mine.length) return (
    <div>
      <PageHeader title={t('nav.reports')} description={t('rep.desc')} />
      <Card><Empty icon={<FileX2 size={20} />} title={t('rep.noReports')}>{t('rep.noReportsHint')}</Empty></Card>
    </div>
  )
  const months = def?.months ? seasonMonths(season?.starts_on, season?.ends_on) : []
  const rowCount = model ? model.sections.reduce((n, s) => n + s.rows.filter(r => !r.total).length, 0) : 0
  return (
    <div>
      <PageHeader title={t('nav.reports')} description={t('rep.desc')} actions={<HelpButton className="hidden border border-line-2 bg-card text-text hover:border-text/40 lg:flex" />} />

      {phone ? (
        // on a phone the seven reports are one choice, so the report itself is on the first screen
        <div data-tour="rep-list" className="mb-4">
          <Field label={t('rep.pick')}>
            <Select className="h-11 font-semibold" value={id ?? ''} onChange={e => pick(e.target.value as ReportId)}>
              {mine.map(r => <option key={r.id} value={r.id}>{t(`rep.r.${r.id}` as Key)}</option>)}
            </Select>
          </Field>
          {id && <p className="mt-1.5 text-[14px] leading-snug text-muted">{t(`rep.about.${id}` as Key)}</p>}
        </div>
      ) : (
      <div data-tour="rep-list" role="radiogroup" aria-label={t('rep.pick')} className="mb-5 grid gap-2 sm:grid-cols-2 xl:grid-cols-4">
        {mine.map(r => (
          <button key={r.id} type="button" role="radio" aria-checked={r.id === id} onClick={() => pick(r.id)}
            className={cx('min-h-11 rounded-xl border px-3.5 py-2.5 text-start transition-colors', r.id === id ? 'border-brand bg-brand/5 ring-1 ring-brand' : 'border-line-2 bg-card hover:border-text/40')}>
            <span className="block font-bold">{t(`rep.r.${r.id}` as Key)}</span>
            <span className="mt-0.5 block text-[13px] leading-snug text-muted">{t(`rep.about.${r.id}` as Key)}</span>
          </button>
        ))}
      </div>
      )}

      <Card className="mb-5 p-4 sm:p-5">
        <div data-tour="rep-filters" className="grid gap-3 sm:grid-cols-2 lg:grid-cols-4">
          {def?.season && (
            <Field label={t('rep.f.season')}>
              <Select className="h-11" value={seasonId} onChange={e => set('season', e.target.value)}>
                {seasons.map(s => <option key={s.id} value={s.id}>{s.label}</option>)}
              </Select>
            </Field>
          )}
          <Field label={t('rep.f.team')}>
            <Select className="h-11" value={team} onChange={e => set('team', e.target.value)}>
              <option value="">{t('rep.f.allTeams')}</option>
              {teams.map(tm => <option key={tm.id} value={tm.id}>{tm.name}</option>)}
            </Select>
          </Field>
          {def?.months && (
            <>
              <Field label={t('rep.f.from')}>
                <Select className="h-11" value={from} onChange={e => set('from', e.target.value)}>
                  <option value="">{t('rep.f.allMonths')}</option>
                  {months.filter(m => !to || m <= to).map(m => <option key={m} value={m}>{monthText(m)}</option>)}
                </Select>
              </Field>
              <Field label={t('rep.f.to')}>
                <Select className="h-11" value={to} onChange={e => set('to', e.target.value)}>
                  <option value="">{t('rep.f.allMonths')}</option>
                  {months.filter(m => !from || m >= from).map(m => <option key={m} value={m}>{monthText(m)}</option>)}
                </Select>
              </Field>
            </>
          )}
        </div>
        <div data-tour="rep-export" className="mt-4 flex flex-col gap-2 border-t border-line pt-4 sm:flex-row sm:flex-wrap sm:items-center">
          <Button variant="primary" className="h-11" loading={busy === 'xlsx'} disabled={!model || !!busy || !online} onClick={() => exportAs('xlsx')}><FileSpreadsheet size={17} />{t('rep.excel')}</Button>
          <Button className="h-11" loading={busy === 'pdf'} disabled={!model || !!busy || !online} onClick={() => exportAs('pdf')}><FileText size={17} />{t('rep.pdf')}</Button>
          {!online && <span className="text-sm text-muted">{t('rep.needsNet')}</span>}
          {note && <span role="status" className={cx('text-sm font-semibold', note.ok ? 'text-good' : 'text-danger')}><bdi>{note.text}</bdi></span>}
        </div>
      </Card>

      <Card data-tour="rep-preview" className="p-4 sm:p-5">
        <div className="mb-4 flex flex-wrap items-baseline justify-between gap-x-4 gap-y-1">
          <h2 className="text-lg font-bold">{id ? t(`rep.r.${id}` as Key) : ''}</h2>
          {model && <span className="text-sm text-muted">{filterWords(model.head)} · {t('rep.h.exported', { when: whenText(model.head.generated_at), by: model.head.by })}</span>}
        </div>
        {loading && !model ? <Spinner /> : err ? <Alert>{err}</Alert> : !model ? null
          : rowCount === 0 && model.sections.every(s => s.rows.length === 0) ? <Empty icon={<FileX2 size={20} />} title={t('rep.empty')}>{t('rep.emptyHint')}</Empty>
          : <div className={cx(loading && 'opacity-60')}><Preview model={model} /></div>}
      </Card>
    </div>
  )
}
