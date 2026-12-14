import { useCallback, useEffect, useState, type FormEvent, type ReactNode } from 'react'
import { Link, useNavigate, useParams } from 'react-router-dom'
import { ChevronRight, FilePen, FileText, FileX2, Pencil } from 'lucide-react'
import { supabase } from '../lib/supabase'
import { read } from '../lib/data'
import { mutate } from '../lib/outbox'
import { useAuth } from '../lib/auth'
import { Alert, Badge, Button, Card, DateInput, Empty, Field, Input, Modal, PageHeader, Select, Spinner, Td, Textarea, Th, cx } from '../components/ui'
import { TableFrame } from '../components/frame'
import { HelpButton } from '../layouts/AppShell'
import { fieldName, nis, showField, STATE_TONE, yesNo, type ContractRow } from '../lib/contracts'
import { FILE_COLS, fileSize, type FileRow } from '../lib/load'
import { BalanceBadge, MonthStrip } from '../components/PayCell'
import { cellOf, seasonMonths, todayIso, type PayRow } from '../lib/payments'
import { date, money, t, tErr, type Key } from '../i18n'
import { CLAUSE_STATUSES, STATUS_TONE, type ClauseRow, type ClauseStatus } from '../lib/clauses'
import { clauseValue, clauseWords, daysLeft } from '../components/Clause'

interface Claim { id: string; field: string; source: 'manual' | 'sheet' | 'document'; origin: string; value: string | null }
interface Change { id: number; field: string; old_value: string | null; new_value: string | null; source: string; at: string }

function Row({ label, children }: { label: string; children: ReactNode }) {
  return <div className="flex items-baseline justify-between gap-4 border-b border-line py-2.5 last:border-0"><dt className="shrink-0 text-sm text-muted">{label}</dt><dd className="min-w-0 text-end font-semibold">{children}</dd></div>
}
const toNis = (a: number | null) => a == null ? '' : String(a / 100)

function EditForm({ c, terms, onClose, onSaved }: { c: ContractRow; terms: string; onClose: () => void; onSaved: () => void }) {
  const [signed, setSigned] = useState(c.signed == null ? '' : String(c.signed))
  const [start, setStart] = useState(c.starts_on ?? '')
  const [end, setEnd] = useState(c.ends_on ?? '')
  const [monthly, setMonthly] = useState(toNis(c.monthly_agorot))
  const [months, setMonths] = useState(c.pay_months == null ? '' : String(c.pay_months))
  const [total, setTotal] = useState(toNis(c.season_total_agorot))
  const [text, setText] = useState(terms)
  const [err, setErr] = useState<string | null>(null)
  const [busy, setBusy] = useState(false)
  async function submit(e: FormEvent) {
    e.preventDefault(); setErr(null)
    // only what was changed is sent: every sent field becomes a decision that outranks the files
    const p: Record<string, unknown> = {}
    if (signed !== (c.signed == null ? '' : String(c.signed)) && signed) p.signed = signed === 'true'
    if (start !== (c.starts_on ?? '') && start) p.starts_on = start
    if (end !== (c.ends_on ?? '') && end) p.ends_on = end
    if (monthly !== toNis(c.monthly_agorot) && monthly !== '') p.monthly_agorot = Math.round(Number(monthly) * 100)
    if (months !== (c.pay_months == null ? '' : String(c.pay_months)) && months !== '') p.pay_months = Number(months)
    if (total !== toNis(c.season_total_agorot) && total !== '') p.season_total_agorot = Math.round(Number(total) * 100)
    if (text !== terms) p.terms_text = text
    if (!Object.keys(p).length) return onClose()
    setBusy(true)
    const { error } = await supabase.rpc('contract_update', { p_id: c.id, p })
    setBusy(false)
    if (error) return setErr(tErr(error))
    onSaved()
  }
  return (
    <Modal open onClose={onClose} title={t('contract.editTitle', { name: c.full_name })}
      footer={<><Button onClick={onClose}>{t('common.cancel')}</Button><Button variant="primary" loading={busy} onClick={e => submit(e as unknown as FormEvent)}>{t('common.save')}</Button></>}>
      <form onSubmit={submit} className="space-y-4">
        {err && <Alert>{err}</Alert>}
        <p className="text-sm text-muted">{t('contract.editHint')}</p>
        <div className="grid gap-4 sm:grid-cols-3">
          <Field label={t('contracts.signed')}><Select value={signed} onChange={e => setSigned(e.target.value)}><option value="">{t('contract.unknown')}</option><option value="true">{t('common.yes')}</option><option value="false">{t('common.no')}</option></Select></Field>
          <Field label={t('contract.start')}><DateInput value={start} onChange={setStart} /></Field>
          <Field label={t('contract.end')}><DateInput value={end} onChange={setEnd} /></Field>
        </div>
        <div className="grid gap-4 sm:grid-cols-3">
          <Field label={t('contract.monthlyNis')}><Input dir="ltr" className="text-end" inputMode="decimal" value={monthly} onChange={e => setMonthly(e.target.value.replace(/[^\d.]/g, ''))} /></Field>
          <Field label={t('contracts.months')}><Input dir="ltr" className="text-end" inputMode="decimal" value={months} onChange={e => setMonths(e.target.value.replace(/[^\d.]/g, ''))} /></Field>
          <Field label={t('contract.totalNis')}><Input dir="ltr" className="text-end" inputMode="decimal" value={total} onChange={e => setTotal(e.target.value.replace(/[^\d.]/g, ''))} /></Field>
        </div>
        <Field label={t('contract.terms')}><Textarea rows={4} value={text} onChange={e => setText(e.target.value)} /></Field>
      </form>
    </Modal>
  )
}

/** A person's word on a clause: open, used, expired or not relevant, with a note. */
function ClauseStatusWindow({ k, name, onClose, onSaved }: { k: ClauseRow; name: string; onClose: () => void; onSaved: (queued: boolean) => void }) {
  const [status, setStatus] = useState<ClauseStatus>(k.status)
  const [note, setNote] = useState('')
  const [busy, setBusy] = useState(false)
  const [err, setErr] = useState<string | null>(null)
  async function save() {
    setErr(null); setBusy(true)
    const r = await mutate('clause_set_status', { p_id: k.id, p_status: status, p_note: note.trim() || null },
      t('outbox.l.clause_set_status', { kind: t(`clause.k.${k.kind}` as Key), player: name, status: t(`clause.st.${status}` as Key) }))
    setBusy(false)
    if (r.error) return setErr(tErr(r.error))
    onSaved(r.queued)
  }
  return (
    <Modal open onClose={onClose} title={t('clause.m.title', { kind: t(`clause.k.${k.kind}` as Key) })}
      footer={<><Button onClick={onClose}>{t('common.cancel')}</Button><Button variant="primary" loading={busy} onClick={save}>{t('common.save')}</Button></>}>
      <div className="space-y-4">
        {err && <Alert>{err}</Alert>}
        <p className="text-[15px]">{t('clause.m.who', { name })}: {clauseValue(k)}</p>
        <Field label={t('clause.status')}>
          <Select value={status} onChange={e => setStatus(e.target.value as ClauseStatus)}>
            {CLAUSE_STATUSES.map(s => <option key={s} value={s}>{t(`clause.st.${s}` as Key)}</option>)}
          </Select>
        </Field>
        <Field label={t('review.m.note')} hint={k.note ? <>{t('review.noteIs', { note: '' })}<bdi>{k.note}</bdi></> : t('review.m.optional')}><Textarea rows={3} value={note} onChange={e => setNote(e.target.value)} /></Field>
        <p className="text-sm text-muted">{t('clause.m.hint')}</p>
      </div>
    </Modal>
  )
}

/** a date a source gave as 2027-05-30 is shown the way every date is shown (30.05.2027); anything else stays as the source wrote it */
const isoDay = (v: string | null): string | null => { const m = /^(\d{4})-(\d{2})-(\d{2})$/.exec(v ?? ''); return m ? `${m[3]}.${m[2]}.${m[1]}` : null }

export default function ContractPage() {
  const { id } = useParams()
  const { season, can } = useAuth()
  const navigate = useNavigate()
  const [c, setC] = useState<ContractRow | null | undefined>(undefined)
  const [terms, setTerms] = useState('')
  const [totalComputed, setTotalComputed] = useState(false)
  const [claims, setClaims] = useState<Claim[]>([])
  const [log, setLog] = useState<Change[]>([])
  const [files, setFiles] = useState<FileRow[]>([])
  const [edit, setEdit] = useState(false)
  const [err, setErr] = useState<string | null>(null)
  const [pay, setPay] = useState<PayRow | null>(null)
  const [clauses, setClauses] = useState<ClauseRow[]>([])
  const [setting, setSetting] = useState<ClauseRow | null>(null)
  const [queued, setQueued] = useState(false)
  const seesPay = can('payments')
  const load = useCallback(async () => {
    if (!id || !season) return
    const [list, row, cl, lg, pt, kc] = await Promise.all([
      read(supabase.rpc('contracts_list', { p_season: season.id })),
      read(supabase.from('contracts').select('terms_text, season_total_computed').eq('id', id).maybeSingle()),
      read(supabase.from('contract_claims').select('id, field, source, origin, value').eq('contract_id', id).order('field')),
      read(supabase.from('change_log').select('id, field, old_value, new_value, source, at').eq('contract_id', id).order('at', { ascending: false }).limit(100)),
      seesPay ? read(supabase.rpc('payments_table', { p_season: season.id })) : Promise.resolve({ data: [] }),
      read(supabase.rpc('clauses_list', { p_contract: id })),
    ])
    if (kc.error) setErr(tErr(kc.error))
    setClauses((kc.data as ClauseRow[]) ?? [])
    const me = ((list.data as ContractRow[]) ?? []).find(x => x.id === id) ?? null
    setTerms((row.data as { terms_text: string | null } | null)?.terms_text ?? ''); setTotalComputed((row.data as { season_total_computed?: boolean } | null)?.season_total_computed === true); setClaims((cl.data as Claim[]) ?? []); setLog((lg.data as Change[]) ?? [])
    if (me) { const f = await read(supabase.from('files').select(FILE_COLS).eq('player_id', me.player_id).eq('kind', 'contract').is('removed_at', null).order('path')); setFiles((f.data as FileRow[]) ?? []) }
    setPay(me ? ((pt.data as PayRow[]) ?? []).find(x => x.player_id === me.player_id) ?? null : null)
    setC(me)
  }, [id, season, seesPay])
  useEffect(() => { load() }, [load])
  async function open(r: FileRow) {
    setErr(null)
    if (!r.storage_path || !r.uploaded_at) return setErr(t('docs.notStored'))
    const tab = window.open('', '_blank')
    const { data, error } = await supabase.storage.from('documents').createSignedUrl(r.storage_path, 300)
    if (error || !data) { tab?.close(); return setErr(error?.message ?? t('docs.notStored')) }
    if (tab) tab.location.href = data.signedUrl
  }
  if (c === undefined) return <Spinner />
  const back = <Link to="/contracts" className="mb-3 inline-flex items-center gap-1 text-sm font-semibold text-muted hover:text-text"><ChevronRight size={16} className="ltr:-scale-x-100" />{t('contract.back')}</Link>
  if (!c) return <div>{back}<Card><Empty icon={<FileX2 size={20} />} title={t('err.not_found')} /></Card></div>
  const differing = new Set(Object.entries(claims.filter(x => x.source === 'sheet').reduce<Record<string, Set<string>>>((a, x) => { (a[x.field] ??= new Set()).add(x.value ?? ''); return a }, {})).filter(([, v]) => v.size > 1).map(([k]) => k))
  return (
    <div>
      {back}
      <PageHeader title={c.full_name} pinDescription description={<span className="flex flex-wrap items-center gap-2">{c.team_name && <span>{c.team_name}</span>}<Badge tone={STATE_TONE[c.state]}>{t(`contracts.st.${c.state}`)}</Badge>{c.origin === 'document' && <Badge>{t('contracts.fromFiles')}</Badge>}{c.disagreements > 0 && <Badge tone="warn">{t('contracts.disagree')}</Badge>}</span>}
        actions={<><HelpButton className="hidden border border-line-2 bg-card text-text hover:border-text/40 lg:flex" />{can('contracts', 2) && <><Button onClick={() => navigate(`/contracts/drafts/new?player=${c.player_id}`)}><FilePen size={15} />{t('cdr.forPlayer')}</Button><Button variant="primary" onClick={() => setEdit(true)}><Pencil size={15} />{t('contract.edit')}</Button></>}</>} />
      {err && <div className="mb-3"><Alert>{err}</Alert></div>}
      {queued && <div className="mb-3"><Alert tone="info">{t('outbox.queuedNote')}</Alert></div>}
      <div className="grid gap-5 lg:grid-cols-2">
        <Card className="p-5">
          <h2 className="mb-1 text-lg font-bold">{t('contract.main')}</h2>
          <dl>
            <Row label={t('contract.start')}><span className="num">{date(c.starts_on) || '–'}</span></Row>
            <Row label={t('contract.end')}><span className="num">{date(c.ends_on) || '–'}</span>{c.ends_approx && <span className="ms-1 text-xs font-normal text-muted">({t('contracts.approx')})</span>}</Row>
            {c.ends_text && (c.ends_approx || !c.ends_on) && <Row label={t('contract.endAs')}><bdi>{c.ends_text}</bdi></Row>}
            <Row label={t('contracts.signed')}>{yesNo(c.signed)}</Row>
            <Row label={t('contract.sheetHas')}>{yesNo(c.sheet_has_contract)}</Row>
            {c.needs_new && <Row label={t('contract.needsNew')}>{t('common.yes')}</Row>}
          </dl>
          <Link to={`/players/${c.player_id}`} className="tap-auto mt-3 inline-block text-sm font-semibold text-brand hover:underline">{t('contract.toPlayer')}</Link>
        </Card>
        <Card className="p-5">
          <h2 className="mb-1 text-lg font-bold">{t('contract.pay')}</h2>
          <dl>
            <Row label={t('contracts.monthly')}><bdi className="num">{nis(c.monthly_agorot)}</bdi></Row>
            <Row label={t('contracts.months')}><span className="num">{c.pay_months ?? '–'}</span></Row>
            <Row label={t('contracts.total')}><bdi className="num">{nis(c.season_total_agorot)}</bdi></Row>
          </dl>
          {totalComputed && c.season_total_agorot != null && <p className="mt-3 text-sm text-muted">{t('contract.totalComputed')}</p>}
          {c.origin === 'document' && c.monthly_agorot == null && <p className="mt-3 text-sm text-muted">{t('contract.payHint')}</p>}
        </Card>
        <Card className="p-5">
          <h2 className="mb-2 text-lg font-bold">{t('contract.terms')}</h2>
          {terms ? <p className="whitespace-pre-wrap text-[15px] leading-relaxed">{terms}</p> : <p className="text-muted">{t('contract.noTerms')}</p>}
        </Card>
        <Card className="p-5">
          <h2 className="mb-1 text-lg font-bold">{t('contract.docs')}</h2>
          {files.length === 0 ? <p className="py-2 text-muted">{t('contract.noDocs')}</p> : files.map(r => (
            <div key={r.id} className="flex items-center gap-3 border-b border-line py-2.5 last:border-0">
              <FileText size={17} className="shrink-0 text-muted" />
              <div className="min-w-0 flex-1"><div className="break-words font-semibold"><bdi>{r.name}</bdi></div><div className="text-sm text-muted"><span dir="ltr" className="num">{fileSize(r.size)}</span></div></div>
              <Button size="sm" onClick={() => open(r)}>{t('docs.open')}</Button>
            </div>
          ))}
        </Card>
      </div>
      <Card data-tour="contract-clauses" className="mt-5 p-5">
        <div className="flex items-center justify-between gap-2">
          <h2 className="text-lg font-bold">{t('contract.clauses')}</h2>
          <HelpButton tour="contract-clauses" className="text-muted hover:bg-black/5 hover:text-text" />
        </div>
        <p className="mb-2 mt-1 max-w-3xl text-sm text-muted">{t('contract.clausesHint')}</p>
        {clauses.length === 0 ? <p className="py-2 text-muted">{t('contract.noClauses')}</p> : (
          <ul>
            {clauses.map(k => {
              const words = clauseWords(k), left = daysLeft(k), value = clauseValue(k)
              return (
                <li key={k.id} className="flex flex-col gap-2 border-b border-line py-3 last:border-0 sm:flex-row sm:items-start sm:gap-4">
                  <div className="min-w-0 flex-1">
                    <div className="flex flex-wrap items-center gap-2">
                      <span className="font-bold">{t(`clause.k.${k.kind}` as Key)}</span>
                      <Badge tone={STATUS_TONE[k.status]}>{t(`clause.st.${k.status}` as Key)}</Badge>
                      {k.source === 'document' ? <Badge tone={k.binding ? 'good' : 'warn'}>{t(k.binding ? 'clause.binding' : 'clause.notBinding')}</Badge> : <Badge>{t('clause.manual')}</Badge>}
                    </div>
                    {value && <div className="mt-1 text-[15px]">{value}{left && k.status === 'open' && <span className="ms-2 text-sm text-muted">({left})</span>}</div>}
                    {words && <p className="mt-0.5 break-words text-sm text-muted"><bdi>{words}</bdi></p>}
                    {k.note && <p className="mt-0.5 text-sm text-muted">{t('review.noteIs', { note: '' })}<bdi>{k.note}</bdi></p>}
                    {k.file_id && (
                      <button type="button" onClick={() => { const f = files.find(x => x.id === k.file_id); if (f) open(f); else setErr(t('docs.notStored')) }}
                        className="tap-auto mt-1 text-start text-sm font-semibold text-brand hover:underline">{t('dl.toFile')} · <bdi className="font-normal">{k.file_name}</bdi></button>
                    )}
                  </div>
                  {can('contracts', 2) && <Button size="sm" className="self-start" onClick={() => setSetting(k)}>{t('clause.setStatus')}</Button>}
                </li>
              )
            })}
          </ul>
        )}
      </Card>
      {seesPay && (
        <Card data-tour="contract-pay" className="mt-5 p-5">
          <div className="flex flex-wrap items-center justify-between gap-2">
            <h2 className="text-lg font-bold">{t('nav.payments')}</h2>
            <Link to={`/payments?player=${c.player_id}`} className="tap-auto text-sm font-semibold text-brand hover:underline">{t('pay.toAll')}</Link>
          </div>
          {!pay || seasonMonths([pay]).length === 0 ? <p className="mt-2 text-muted">{t('pay.cardEmpty')}</p> : (
            <>
              <div className="mt-2 flex flex-wrap items-center gap-x-5 gap-y-2 text-[15px]">
                <span>{t('pay.paid')} <bdi className="num font-bold">{money(pay.paid_agorot)}</bdi></span>
                <span>{t('pay.stat.due')} <bdi className="num font-bold">{money(pay.due_to_date_agorot)}</bdi></span>
                <span className="inline-flex items-center gap-2">{t('pay.balance')} <BalanceBadge row={pay} /></span>
              </div>
              <MonthStrip months={seasonMonths([pay])} cells={mo => cellOf(pay, mo)} today={todayIso()} />
            </>
          )}
        </Card>
      )}
      <Card className="mt-5 p-5">
        <h2 className="text-lg font-bold">{t('contract.sources')}</h2>
        <p className="mb-3 mt-1 max-w-3xl text-sm text-muted">{t('contract.sourcesHint')}</p>
        {claims.length === 0 ? <p className="text-muted">–</p> : (
          <TableFrame label={t('frame.table', { name: t('contract.sources') })} className="rounded-lg border border-line">
            <table className="w-full min-w-[640px] text-[14.5px]">
              <thead className="bg-paper/70"><tr><Th>{t('contract.field')}</Th><Th>{t('contract.source')}</Th><Th>{t('contract.where')}</Th><Th>{t('contract.value')}</Th></tr></thead>
              <tbody>
                {claims.map(x => (
                  <tr key={x.id} className={cx('border-t border-line', differing.has(x.field) && x.source === 'sheet' && 'bg-warn-soft/40')}>
                    <Td className="font-bold">{fieldName(x.field)}{differing.has(x.field) && x.source === 'sheet' && <span className="ms-2 text-xs font-normal text-warn">{t('contract.differs')}</span>}</Td>
                    <Td>{t(`contract.src.${x.source}` as Key)}</Td>
                    <Td className="max-w-[340px] text-muted"><bdi className="break-words">{x.origin || '–'}</bdi></Td>
                    <Td><bdi className="num">{x.source === 'manual' ? showField(x.field, x.value) : x.field.endsWith('_agorot') && x.value ? `₪ ${Number(x.value).toLocaleString('he-IL')}` : isoDay(x.value) ?? x.value ?? '–'}</bdi></Td>
                  </tr>
                ))}
              </tbody>
            </table>
          </TableFrame>
        )}
      </Card>
      <Card className="mt-5 p-5">
        <h2 className="mb-2 text-lg font-bold">{t('contract.history')}</h2>
        {log.length === 0 ? <p className="text-muted">{t('contract.noHistory')}</p> : (
          <ul>
            {log.map(x => (
              <li key={x.id} className="flex flex-wrap items-baseline gap-x-3 gap-y-0.5 border-b border-line py-2 text-[15px] last:border-0">
                <span className="num text-sm text-muted">{date(x.at)}</span>
                <span className="font-bold">{fieldName(x.field)}</span>
                <span><bdi className="num text-muted">{showField(x.field, x.old_value)}</bdi> ← <bdi className="num font-semibold">{showField(x.field, x.new_value)}</bdi></span>
                <Badge tone={x.source === 'manual' ? 'info' : 'neutral'}>{t(`contract.by.${x.source}` as Key)}</Badge>
              </li>
            ))}
          </ul>
        )}
      </Card>
      {setting && <ClauseStatusWindow k={setting} name={c.full_name} onClose={() => setSetting(null)} onSaved={q => { setSetting(null); setQueued(q); if (!q) load() }} />}
      {edit && <EditForm c={c} terms={terms} onClose={() => setEdit(false)} onSaved={() => { setEdit(false); load() }} />}
    </div>
  )
}
