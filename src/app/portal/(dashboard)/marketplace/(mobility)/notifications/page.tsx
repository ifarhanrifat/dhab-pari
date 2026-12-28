'use client'

// A dedicated notifications screen — the prototype's own Rider-16 list
// names this as its own screen (اطلاعات), not just a header dropdown.
// Same portal_notifications table and mark-read/delete actions the
// existing PortalNotificationBell dropdown already uses (123) — this is
// the full-list view of the same data.
//
// Phase 4 fix: this screen was never migrated into the (mobility) route
// group and still used the old shop-ink-theme CSS + MarketplaceBottomNav
// — a real visual-regression bug, not a missing feature: landing here
// dropped a rider out of the new design entirely. Moved + restyled only;
// no logic changed.
//
// Design order D3.10 (docs/design-order-dec28.md, R-10): "grouped by trip
// ... with the newest line shown and a count; each row icon + one Urdu
// line + time ... Filters: سب / سفر / ادائیگی. Test and older-than-30-
// days items not shown." This table is shared by EVERY role and ~95
// distinct event_type values (shop orders, equipment bookings, vehicle
// registration, committee notes, etc.) — this is the app's only
// notification list page, not a rider-only one — so grouping/filtering
// only applies to the ride/route-trip subset the spec is actually
// written for; everything else still shows, just under "سب" and never
// force-grouped or mis-labelled as a trip.

import { useEffect, useMemo, useState } from 'react'
import { useRouter } from 'next/navigation'
import { Bell, Bus, Wallet, Trash2 } from 'lucide-react'
import { createClient } from '@/lib/supabase/client'
import { usePortalUser } from '@/hooks/usePortalUser'
import { useLocale } from '@/lib/i18n/LocaleProvider'
import { Chip, ChipRow } from '@/components/ui/Chip'
import { EmptyState } from '@/components/ui/EmptyState'
import { Skeleton } from '@/components/ui/Skeleton'

interface Notification { id: string; event_type: string; title: string; title_ur: string | null; body: string | null; body_ur: string | null; link: string | null; is_read: boolean; created_at: string }
interface RouteInfo { origin: string; destination: string; origin_ur: string | null; destination_ur: string | null; is_test: boolean }
type Category = 'trip' | 'payment' | 'other'
type Row = { kind: 'single'; item: Notification; category: Category } | { kind: 'group'; items: Notification[]; routeId: string; category: 'trip' }

const ROUTE_ID_RE = /[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}/i

function routeIdFromLink(link: string | null): string | null {
  if (!link) return null
  const m = link.match(ROUTE_ID_RE)
  return m ? m[0] : null
}

// Conservative prefix match over the real ~95 event_type values seen
// live, not a hand-kept list of every one — "سفر" covers anything about
// a booked ride or a route's own run; "ادائیگی" only the few genuinely
// money-shaped events; everything else stays "other" (سب only), rather
// than guessing wrong on types this screen was never meant to govern
// (shop orders, equipment, vehicle registration, committee notes...).
function categoryOf(eventType: string): Category {
  if (eventType.startsWith('ride_booking') || eventType.startsWith('ride_dispatch') || eventType.startsWith('route_') || eventType.startsWith('rider_') || eventType.startsWith('trip_') || eventType === 'ladies_seat_warning') return 'trip'
  if (eventType.includes('stake_charged') || eventType.includes('wallet_')) return 'payment'
  return 'other'
}

const THIRTY_DAYS_MS = 30 * 86400000

// P14, 2026-12-24: "22گھ"/"1د" -- a bare number glued to a one-letter
// Urdu abbreviation read as a typo, not a unit. Spelled-out unit word
// (same dr.*Unit keys formatMinutesDuration-style helpers already use
// elsewhere) plus one shared "{time} ago" template.
function timeAgo(iso: string, t: (k: string, f?: string) => string) {
  const secs = Math.floor((Date.now() - new Date(iso).getTime()) / 1000)
  if (secs < 60) return t('g.justNow', 'just now')
  const unit = secs < 3600 ? `${Math.floor(secs / 60)} ${t('dr.minUnit')}`
    : secs < 86400 ? `${Math.floor(secs / 3600)} ${t('dr.hoursUnit')}`
    : `${Math.floor(secs / 86400)} ${t('dr.daysUnit')}`
  return t('g.timeAgoSuffix').replace('{time}', unit)
}

export default function MarketplaceNotificationsPage() {
  const { t, isUrdu } = useLocale()
  const { user, loading: userLoading } = usePortalUser()
  const router = useRouter()
  const supabase = createClient()

  const [items, setItems] = useState<Notification[] | null>(null)
  const [routes, setRoutes] = useState<Record<string, RouteInfo>>({})
  const [filter, setFilter] = useState<'all' | 'trip' | 'payment'>('all')
  // Read once, not inside the useMemo below — react-hooks/purity flags
  // Date.now() called directly in a memoized computation's body.
  const [cutoff] = useState(() => Date.now() - THIRTY_DAYS_MS)

  const load = () => {
    if (!user) return
    supabase.from('portal_notifications').select('id, event_type, title, title_ur, body, body_ur, link, is_read, created_at')
      .eq('portal_user_id', user.id).order('created_at', { ascending: false }).limit(100)
      .then(({ data }) => setItems((data ?? []) as Notification[]))
  }
  useEffect(load, [user]) // eslint-disable-line react-hooks/exhaustive-deps

  // Route lookups are public-readable (vehicles/vehicle_routes are both
  // "FOR SELECT USING (true)") — but `authenticated` turns out to have
  // no GRANT SELECT on `vehicles` at all (a separate, pre-existing gap
  // unrelated to this feature — see migration 1332's own comment), so
  // this goes through that migration's RPC instead of a raw client read.
  useEffect(() => {
    if (!items) return
    const ids = Array.from(new Set(items.map((n) => routeIdFromLink(n.link)).filter((id): id is string => !!id)))
    if (ids.length === 0) return
    supabase.rpc('notification_route_labels', { p_route_ids: ids })
      .then(({ data }) => {
        const map: Record<string, RouteInfo> = {}
        for (const r of (data ?? []) as { id: string; origin: string; destination: string; origin_ur: string | null; destination_ur: string | null; is_test: boolean }[]) {
          map[r.id] = { origin: r.origin, destination: r.destination, origin_ur: r.origin_ur, destination_ur: r.destination_ur, is_test: r.is_test }
        }
        setRoutes(map)
      })
  }, [items]) // eslint-disable-line react-hooks/exhaustive-deps

  const open = async (ids: string[], link: string | null) => {
    const unread = ids.filter((id) => items?.find((x) => x.id === id && !x.is_read))
    if (unread.length > 0) {
      await supabase.from('portal_notifications').update({ is_read: true }).in('id', unread)
      setItems((cur) => cur?.map((x) => (unread.includes(x.id) ? { ...x, is_read: true } : x)) ?? null)
    }
    if (link) router.push(link)
  }
  const remove = async (e: React.MouseEvent, id: string) => {
    e.stopPropagation()
    await supabase.from('portal_notifications').delete().eq('id', id)
    setItems((cur) => cur?.filter((x) => x.id !== id) ?? null)
  }
  const markAllRead = async () => {
    if (!user) return
    await supabase.from('portal_notifications').update({ is_read: true }).eq('portal_user_id', user.id).eq('is_read', false)
    setItems((cur) => cur?.map((x) => ({ ...x, is_read: true })) ?? null)
  }

  const rows = useMemo<Row[]>(() => {
    if (!items) return []
    const visible = items.filter((n) => {
      if (new Date(n.created_at).getTime() < cutoff) return false
      const routeId = routeIdFromLink(n.link)
      if (routeId && routes[routeId]?.is_test) return false
      return true
    })

    const groups = new Map<string, Notification[]>()
    const out: Row[] = []
    for (const n of visible) {
      const category = categoryOf(n.event_type)
      const routeId = category === 'trip' ? routeIdFromLink(n.link) : null
      if (routeId && routes[routeId]) {
        const day = n.created_at.slice(0, 10)
        const key = `${routeId}_${day}`
        if (!groups.has(key)) groups.set(key, [])
        groups.get(key)!.push(n)
      } else {
        out.push({ kind: 'single', item: n, category })
      }
    }
    for (const [key, group] of groups) {
      const routeId = key.split('_')[0]
      out.push({ kind: 'group', items: group.sort((a, b) => b.created_at.localeCompare(a.created_at)), routeId, category: 'trip' })
    }

    return out.sort((a, b) => {
      const ta = a.kind === 'group' ? a.items[0].created_at : a.item.created_at
      const tb = b.kind === 'group' ? b.items[0].created_at : b.item.created_at
      return tb.localeCompare(ta)
    })
  }, [items, routes, cutoff])

  const filteredRows = rows.filter((r) => filter === 'all' || r.category === filter)
  const unreadCount = items?.filter((n) => !n.is_read).length ?? 0

  if (userLoading || items === null) {
    return (
      <div className="flex flex-col gap-3">
        <div className="flex items-center gap-2"><Bell size={19} className="text-dp-primary" /><Skeleton className="h-6 w-32" /></div>
        {[0, 1, 2].map((i) => <Skeleton key={i} className="h-[72px] w-full rounded-2xl" />)}
      </div>
    )
  }

  const CategoryIcon = { trip: Bus, payment: Wallet, other: Bell }

  return (
    <div className="flex flex-col gap-3">
      <div className="flex items-center justify-between gap-3">
        <h1 className="font-bold text-[20px] sm:text-[22px] text-dp-primary flex items-center gap-2"><Bell size={19} /> {t('g.notifications')}</h1>
        {unreadCount > 0 && (
          <div className="flex items-center gap-2">
            <span className="text-[11px] font-bold px-2.5 py-1 rounded-full bg-[#166534] text-white">{t('mp.newCountBadge').replace('{n}', String(unreadCount))}</span>
            <button onClick={markAllRead} className="text-[12px] font-semibold text-[#166534] hover:underline cursor-pointer">{t('g.markAllRead')}</button>
          </div>
        )}
      </div>

      <ChipRow>
        <Chip selected={filter === 'all'} onClick={() => setFilter('all')}>{t('g.notifFilterAll')}</Chip>
        <Chip selected={filter === 'trip'} onClick={() => setFilter('trip')} icon={<Bus size={14} />}>{t('g.notifFilterTrip')}</Chip>
        <Chip selected={filter === 'payment'} onClick={() => setFilter('payment')} icon={<Wallet size={14} />}>{t('g.notifFilterPayment')}</Chip>
      </ChipRow>

      {filteredRows.length === 0 ? (
        <EmptyState icon={Bell} message={t('g.noNotifications')} />
      ) : (
        <div className="flex flex-col gap-2">
          {filteredRows.map((r) => {
            const newest = r.kind === 'group' ? r.items[0] : r.item
            const anyUnread = r.kind === 'group' ? r.items.some((x) => !x.is_read) : !newest.is_read
            const Icon = CategoryIcon[r.category]
            const line = isUrdu && newest.body_ur ? newest.body_ur : isUrdu && newest.title_ur ? newest.title_ur : (newest.body ?? newest.title)
            const routeInfo = r.kind === 'group' ? routes[r.routeId] : null
            const tripLabel = routeInfo
              ? `${isUrdu && routeInfo.origin_ur ? routeInfo.origin_ur : routeInfo.origin} ${isUrdu ? '←' : '→'} ${isUrdu && routeInfo.destination_ur ? routeInfo.destination_ur : routeInfo.destination}`
              : null
            return (
              <div key={r.kind === 'group' ? r.routeId + newest.created_at.slice(0, 10) : newest.id}
                onClick={() => open(r.kind === 'group' ? r.items.map((x) => x.id) : [newest.id], newest.link)}
                className="flex items-start gap-3 bg-white border border-[#e5e2d0] rounded-2xl overflow-hidden cursor-pointer hover:border-[#166534] transition-colors"
                style={{ borderInlineStartWidth: anyUnread ? 4 : 1, borderInlineStartColor: anyUnread ? '#D4AF37' : undefined }}>
                <div className="shrink-0 ps-3.5 py-3"><Icon size={16} className="text-[#64748b]" /></div>
                <div className="flex-1 min-w-0 py-3 pe-2">
                  {tripLabel && <p className="text-[12px] font-bold text-[#166534] truncate">{tripLabel}</p>}
                  <p className={`text-[13px] ${anyUnread ? 'font-bold text-[#1e293b]' : 'font-medium text-[#64748b]'}`}>{line}</p>
                  {r.kind === 'group' && r.items.length > 1 && (
                    <p className="text-[11px] text-[#94a3b8] mt-0.5">{t('g.notifMoreCount').replace('{n}', String(r.items.length - 1))}</p>
                  )}
                </div>
                <div className="flex items-center gap-2 pe-3.5 py-3 shrink-0">
                  <span className="text-[11px] text-[#94a3b8]">{timeAgo(newest.created_at, t)}</span>
                  {r.kind === 'single' && (
                    <button onClick={(e) => remove(e, newest.id)} className="text-[#94a3b8] hover:text-red-600 cursor-pointer"><Trash2 size={13} /></button>
                  )}
                </div>
              </div>
            )
          })}
        </div>
      )}
    </div>
  )
}
