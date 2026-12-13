import type { ReactNode } from 'react'
import { Link, Navigate } from 'react-router-dom'
import { Card, PageHeader, Badge } from '../components/ui'
import { stateOf, type NavItem } from '../lib/nav'
import { t } from '../i18n'

/** A screen the user may not open leads back to the overview. */
export function Need({ ok, children }: { ok: boolean; children: ReactNode }) {
  return ok ? <>{children}</> : <Navigate to="/" replace />
}

/** A screen that is planned and not built yet: it says what it will hold. */
export function ComingSoon({ item }: { item: NavItem }) {
  const building = stateOf(item) === 'building'
  const Icon = item.icon
  return (
    <div>
      <PageHeader title={t(item.label)} />
      <Card className="max-w-2xl p-6 sm:p-8">
        <div className="flex h-12 w-12 items-center justify-center rounded-full bg-paper text-muted"><Icon size={22} /></div>
        <div className="mt-4"><Badge tone={building ? 'info' : 'neutral'}>{t(building ? 'common.building' : 'common.soon')}</Badge></div>
        <h2 className="mt-3 text-xl font-bold">{building ? t('soon.building', { n: item.stage }) : t('soon.title')}</h2>
        {item.about && <><div className="label-caps mt-5 text-muted">{t('soon.what')}</div><p className="mt-1 text-[15.5px] leading-relaxed">{t(item.about)}</p></>}
        <Link to="/" className="mt-6 inline-flex h-10 items-center rounded-lg border border-line-2 px-4 text-sm font-semibold hover:border-text/40">{t('soon.back')}</Link>
      </Card>
    </div>
  )
}
