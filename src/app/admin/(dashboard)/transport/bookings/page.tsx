'use client'

// Part E Stage E8, D8.3 (AD-3, Dec 28 design order): "table with Urdu
// status pills (from 2.1) and payment method names, passenger, date
// filter default آج, pagination 25."
//
// The backend was already fully built: admin_search_bookings() (1144,
// widened 1193) already unions ride_bookings + manual_ride_bookings,
// already supports a date/status/search filter plus limit/offset
// pagination with a total_count, and already resolves a real passenger
// name (ride_bookings.passenger_name falling back to the portal
// user's own name) -- the only existing caller was trip-history/page.tsx's
// own search box, for a completely different feature (GPS-trail trip
// investigation). This is the first page that uses it as an actual
// bookings table.
//
// Status pills reuse src/lib/status.ts's STATUS_MAP (the shared
// section-2.1 source every other screen already renders through) --
// this RPC returns a flat status string with no boarded_at/
// dropped_off_at/seat_accepted_at breakdown, so rideBookingStatusCode()
// itself doesn't apply here; mapRawStatus below is a smaller, tolerant
// version (known codes -> STATUS_MAP, anything unrecognised falls back
// to a neutral pill with the raw text instead of silently guessing).

import { useEffect, useState } from 'react'
import { ChevronLeft, ChevronRight } from 'lucide-react'
import { createClient } from '@/lib/supabase/client'
import { useLocale } from '@/lib/i18n/LocaleProvider'
import { TransportShell } from '@/components/transport/TransportShell'
import { TransportTopBar, type TransportDateRange } from '@/components/transport/TransportTopBar'
import { ResponsiveTable, ResponsiveTableSkeleton, type ResponsiveTableColumn } from '@/components/transport/ResponsiveTable'
import { transportNavItems } from '@/components/transport/transportNav'
import { StatusPill } from '@/components/ui/StatusPill'
import { TripStatusPill } from '@/components/ui/TripStatusPill'
import type { StatusCode } from '@/lib/status'
import { routeArrowText } from '@/components/transport/RouteLabel'
import { formatDateEn } from '@/lib/urduFormat'

interface BookingRow {
  id: string; source: 'app' | 'counter'; ticket_no: string; passenger_name: string | null; passenger_mobile: string | null
  status: string; travel_date: string; created_at: string; seats: number; total_amount_pkr: number; payment_method: string | null
  origin: string; destination: string; owner_name: string
}

const KNOWN_STATUS: Record<string, StatusCode> = {
  reserved_unpaid: 'reserved_unpaid', pending_transfer: 'pending_transfer', confirmed: 'confirmed', accepted: 'confirmed',
  announced: 'confirmed', in_progress: 'confirmed', approved: 'confirmed', picked_up: 'confirmed', delivered: 'confirmed',
  boarded: 'boarded', completed: 'completed', cancelled: 'cancelled', no_show: 'no_show',
}

function prettyRole(role: string) {
  return role.split('_').map((w) => w.charAt(0).toUpperCase() + w.slice(1)).join(' ')
}
function todayKarachi() {
  return new Date().toLocaleString('en-CA', { timeZone: 'Asia/Karachi' }).slice(0, 10)
}
function rangeStart(range: TransportDateRange): string | null {
  // admin_search_bookings only filters one exact date (p_date) -- week/
  // month ranges would need a widened RPC (p_date_from/p_date_to); out
  // of scope for this pass, so those two options fall back to "no date
  // filter at all" (every booking) rather than silently misfiltering.
  return range === 'today' ? todayKarachi() : null
}

export default function AdminTransportBookingsPage() {
  const { t, isUrdu } = useLocale()
  const supabase = createClient()

  const [loading, setLoading] = useState(true)
  const [authorized, setAuthorized] = useState<boolean | null>(null)
  const [adminName, setAdminName] = useState('')
  const [adminRole, setAdminRole] = useState('')

  const [rows, setRows] = useState<BookingRow[]>([])
  const [totalCount, setTotalCount] = useState(0)
  const [search, setSearch] = useState('')
  const [dateRange, setDateRange] = useState<TransportDateRange>('today')
  const [page, setPage] = useState(0)
  const PAGE_SIZE = 25

  useEffect(() => {
    load()
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [search, dateRange, page])

  const load = async () => {
    setLoading(true)
    const { data: { user } } = await supabase.auth.getUser()
    if (user) {
      const { data: admin } = await supabase.from('admin_users').select('full_name, role').eq('auth_user_id', user.id).maybeSingle()
      setAdminName(admin?.full_name ?? '')
      setAdminRole(admin?.role ?? '')
    }

    const { data: canView } = await supabase.rpc('current_admin_permission', { perm: 'manage_parties' })
    setAuthorized(!!canView)
    if (!canView) { setLoading(false); return }

    const { data } = await supabase.rpc('admin_search_bookings', {
      p_query: search.trim() || null, p_date: rangeStart(dateRange), p_status: null, p_limit: PAGE_SIZE, p_offset: page * PAGE_SIZE,
    })
    const result = (data ?? { rows: [], total_count: 0 }) as { rows: BookingRow[]; total_count: number }
    setRows(result.rows)
    setTotalCount(result.total_count)
    setLoading(false)
  }

  const handleLogout = async () => {
    await supabase.auth.signOut()
    window.location.href = '/admin/login'
  }

  const navItems = transportNavItems(t)

  if (authorized === false) {
    return (
      <TransportShell navItems={navItems} roleLabel={adminRole ? prettyRole(adminRole) : ''} userName={adminName} onLogout={handleLogout} embedded>
        <TransportTopBar title={t('atbk.pageHeading')} />
        <main className="p-4 md:p-6 max-w-[1100px] mx-auto" dir={isUrdu ? 'rtl' : 'ltr'}>
          <p className="font-sans tr-text-body text-center py-10" style={{ color: 'var(--color-tr-text-muted)' }}>{t('ato.notAuthorizedHint')}</p>
        </main>
      </TransportShell>
    )
  }

  const columns: ResponsiveTableColumn<BookingRow>[] = [
    { key: 'ticket', label: t('atbk.ticketColumnLabel'), isTitle: true, render: (r) => <span className="font-bold ltr-num" dir="ltr">{r.ticket_no}</span> },
    { key: 'passenger', label: t('atbk.passengerColumnLabel'), render: (r) => <span className="truncate">{r.passenger_name || '—'}</span> },
    { key: 'route', label: t('atbk.routeColumnLabel'), render: (r) => <span className="truncate">{routeArrowText(r.origin, r.destination)}</span> },
    { key: 'date', label: t('atbk.dateColumnLabel'), render: (r) => <span className="ltr-num">{formatDateEn(r.travel_date)}</span> },
    { key: 'bus', label: t('atbk.busColumnLabel'), render: (r) => <span className="truncate">{r.owner_name}</span> },
    { key: 'seats', label: t('atbk.seatsColumnLabel'), render: (r) => <span className="ltr-num">{r.seats}</span> },
    { key: 'amount', label: t('atbk.amountColumnLabel'), render: (r) => <span className="ltr-num">₨{Math.round(r.total_amount_pkr).toLocaleString('en-US')}</span> },
    { key: 'method', label: t('atbk.methodColumnLabel'), render: (r) => <span>{r.payment_method ? t(`pp.method.${r.payment_method}`) : '—'}</span> },
    {
      key: 'status', label: t('atbk.statusColumnLabel'), render: (r) => {
        const code = KNOWN_STATUS[r.status]
        return code ? <TripStatusPill code={code} isUrdu={isUrdu} /> : <StatusPill tone="neutral" label={r.status} />
      },
    },
    { key: 'source', label: t('atbk.sourceColumnLabel'), render: (r) => <span className="font-sans tr-text-label" style={{ color: 'var(--color-tr-text-muted)' }}>{r.source === 'app' ? t('atbk.sourceAppLabel') : t('atbk.sourceCounterLabel')}</span> },
  ]

  return (
    <TransportShell navItems={navItems} roleLabel={adminRole ? prettyRole(adminRole) : ''} userName={adminName} onLogout={handleLogout} embedded>
      <TransportTopBar title={t('atbk.pageHeading')}
        search={{ value: search, onChange: (v) => { setSearch(v); setPage(0) }, placeholder: t('atbk.searchPlaceholder') }}
        dateRange={{ value: dateRange, onChange: (v) => { setDateRange(v); setPage(0) } }} />
      <main className="p-4 md:p-6 max-w-[1100px] mx-auto space-y-4" dir={isUrdu ? 'rtl' : 'ltr'}>
        <div className="flex gap-1.5 md:hidden">
          <input value={search} onChange={(e) => { setSearch(e.target.value); setPage(0) }} placeholder={t('atbk.searchPlaceholder')}
            className="flex-1 px-3 py-2 rounded-lg border font-sans tr-text-body" style={{ borderColor: 'var(--color-tr-border)' }} />
        </div>
        {loading ? <ResponsiveTableSkeleton rows={5} /> : (
          <>
            <ResponsiveTable columns={columns} rows={rows} rowKey={(r) => r.id} emptyMessage={t('atbk.noBookingsHint')} />
            {totalCount > PAGE_SIZE && (
              <div className="flex items-center justify-between font-sans tr-text-label" style={{ color: 'var(--color-tr-text-muted)' }}>
                <button onClick={() => setPage((p) => Math.max(0, p - 1))} disabled={page === 0}
                  className="flex items-center gap-1 px-3 py-1.5 rounded-lg disabled:opacity-40 cursor-pointer" style={{ border: '1px solid var(--color-tr-border)' }}>
                  {isUrdu ? <ChevronRight size={14} /> : <ChevronLeft size={14} />} {t('atbk.prevPageBtn')}
                </button>
                <span className="ltr-num">{page * PAGE_SIZE + 1}–{Math.min((page + 1) * PAGE_SIZE, totalCount)} / {totalCount}</span>
                <button onClick={() => setPage((p) => ((p + 1) * PAGE_SIZE < totalCount ? p + 1 : p))} disabled={(page + 1) * PAGE_SIZE >= totalCount}
                  className="flex items-center gap-1 px-3 py-1.5 rounded-lg disabled:opacity-40 cursor-pointer" style={{ border: '1px solid var(--color-tr-border)' }}>
                  {t('atbk.nextPageBtn')} {isUrdu ? <ChevronLeft size={14} /> : <ChevronRight size={14} />}
                </button>
              </div>
            )}
          </>
        )}
      </main>
    </TransportShell>
  )
}
