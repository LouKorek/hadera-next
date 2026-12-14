import { useEffect, useState } from 'react'
import { Link } from 'react-router-dom'
import { Check, ListChecks } from 'lucide-react'
import { supabase, type Department, type Team } from '../lib/supabase'
import { read } from '../lib/data'
import { useAuth, isAdmin } from '../lib/auth'
import { Badge, Card, PageHeader, Spinner, Stat, Td, Th, cx } from '../components/ui'
import { TableFrame } from '../components/frame'
import { HelpButton } from '../layouts/AppShell'
import { BUILD_STAGE } from '../lib/nav'
import { SEV_TONE, SEVERITIES, type ReviewCounts } from '../lib/review'
import { t, type Key } from '../i18n'

const STAGES = [1, 2, 3, 4, 5, 6, 7, 8, 9]

export default function Overview() {
  const { profile, season, can } = useAuth()
  const seesReview = can('review')
  const [review, setReview] = useState<ReviewCounts | null>(null)
  useEffect(() => { if (seesReview) read(supabase.rpc('review_counts')).then(({ data }) => setReview((data as ReviewCounts) ?? null)) }, [seesReview])
  const [teams, setTeams] = useState<Team[] | null>(null)
  const [deps, setDeps] = useState<Department[]>([])
  const [users, setUsers] = useState<number | null>(null)
  useEffect(() => {
    Promise.all([
      read(supabase.from('teams').select('*').eq('is_active', true).order('sort')),
      read(supabase.from('departments').select('*').order('sort')),
      isAdmin(profile) ? read(supabase.from('profiles').select('id', { count: 'exact', head: true })) : Promise.resolve({ count: null }),
    ]).then(([tm, dp, us]) => { setTeams((tm.data as Team[]) ?? []); setDeps((dp.data as Department[]) ?? []); setUsers(us.count ?? null) })
  }, [profile])
  if (!teams) return <Spinner />
  const depName = (id: string) => deps.find(d => d.id === id)?.name ?? ''
  return (
    <div>
      <PageHeader eyebrow={season ? t('overview.eyebrow', { s: season.label }) : undefined} title={t('overview.title')}
        description={<>{t('overview.hello', { name: profile?.full_name || profile?.username || '' })}. {t('overview.desc')}</>}
        actions={<HelpButton className="hidden border border-line-2 bg-card text-text hover:border-text/40 lg:flex" />} />

      <div data-tour="overview-stats" className="grid grid-cols-2 gap-3 lg:grid-cols-4">
        <Stat accent label={t('overview.stage')} value={<span className="num">{BUILD_STAGE}</span>} sub={t('overview.stageOf', { n: BUILD_STAGE })} />
        <Stat label={t('overview.teams')} value={<span className="num">{teams.length}</span>} />
        <Stat label={t('overview.departments')} value={<span className="num">{deps.length}</span>} />
        {users !== null && <Stat label={t('overview.users')} value={<span className="num">{users}</span>} />}
      </div>

      {seesReview && review && (
        <Card data-tour="overview-review" className="mt-5 p-5">
          <div className="flex flex-wrap items-center justify-between gap-2">
            <h2 className="flex items-center gap-2 text-lg font-bold"><ListChecks size={18} className="text-muted" />{t('overview.review')}</h2>
            <Link to="/review" className="tap-auto text-sm font-semibold text-brand hover:underline">{t('overview.reviewAll')}</Link>
          </div>
          {review.total === 0 ? <p className="mt-2 text-muted">{t('overview.reviewNone')}</p> : (
            <div className="mt-2 flex flex-wrap items-center gap-x-4 gap-y-2">
              <span className="text-[15px]"><span className="num font-display text-3xl font-semibold">{review.total}</span> {t('overview.reviewOpen')}</span>
              <span className="flex flex-wrap gap-2">
                {SEVERITIES.filter(s => (review.by_severity?.[s] ?? 0) > 0).map(s => <Badge key={s} tone={SEV_TONE[s]}>{t(`review.sev.${s}`)} <span className="num">{review.by_severity?.[s]}</span></Badge>)}
              </span>
            </div>
          )}
        </Card>
      )}

      <div className="mt-5 grid gap-5 lg:grid-cols-[minmax(0,2fr)_minmax(0,3fr)]">
        <Card data-tour="build" className="p-5">
          <h2 className="text-lg font-bold">{t('overview.build')}</h2>
          <ol className="mt-3 space-y-1.5">
            {STAGES.map(n => {
              const done = n <= BUILD_STAGE, now = n === BUILD_STAGE + 1
              return (
                <li key={n} className="flex items-center gap-3">
                  <span className={cx('num flex h-7 w-7 shrink-0 items-center justify-center rounded-full text-[13px] font-bold', done ? 'bg-good-soft text-good' : now ? 'bg-ink text-white' : 'bg-black/5 text-muted')}>{done ? <Check size={15} /> : n}</span>
                  <span className={cx('flex-1', !done && !now && 'text-muted')}>{t(`build.${n}` as Key)}</span>
                  <span className="text-xs text-muted">{t(done ? 'overview.done' : now ? 'overview.now' : 'overview.next')}</span>
                </li>
              )
            })}
          </ol>
        </Card>

        <Card className="p-5">
          <h2 className="mb-3 text-lg font-bold">{t('overview.teamsTitle')}</h2>
          <TableFrame label={t('frame.table', { name: t('overview.teamsTitle') })} className="rounded-lg border border-line">
            <table className="w-full min-w-[520px] text-[14.5px]">
              <thead className="bg-paper/70"><tr><Th>{t('overview.team')}</Th><Th>{t('overview.department')}</Th><Th>{t('overview.league')}</Th><Th>{t('overview.ifaNo')}</Th></tr></thead>
              <tbody>
                {teams.map(tm => (
                  <tr key={tm.id} className="border-t border-line">
                    <Td className="font-bold">{tm.name}</Td><Td>{depName(tm.department_id)}</Td><Td>{tm.league ?? '–'}</Td><Td><span className="num">{tm.ifa_team_no ?? '–'}</span></Td>
                  </tr>
                ))}
              </tbody>
            </table>
          </TableFrame>
        </Card>
      </div>
    </div>
  )
}
