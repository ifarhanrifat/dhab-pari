'use client'

// Part E Stage E8, D8.4 (AD-4, Dec 28 design order): "Urdu names
// (روٹ پرمٹ، فٹنس سرٹیفکیٹ، انشورنس، ڈرائیونگ لائسنس), expiry, fleet,
// scan preview."
//
// admin_vehicle_documents() (1143) already gave vehicle_id/document_type/
// expiry_date/status, used by the Overview page's own needs-attention
// list -- widened in 1410 (same zero-arg signature, plain CREATE OR
// REPLACE) to also carry vehicle_number/fleet_id/file_url, since
// nothing before this page ever needed a scan to actually preview.
//
// file_url is a bare storage object key (confirmed live against a
// real QA document), not a public URL -- the compliance-documents
// bucket has its own admin-read RLS policy (1216), which only matters
// for a private bucket, so the preview signs a URL on demand per
// click (admin_vehicle_document_file_path, 1410, same tenant+permission
// gate) instead of eagerly signing every row's file on page load.
//
// Urdu doc-type names reuse mv.docType.* -- already exactly the
// spec's own wording (روٹ پرمٹ / فٹنس سرٹیفکیٹ / انشورنس / ڈرائیونگ
// لائسنس), already used by the fleet owner's own compliance-docs sheet.

import { useEffect, useState } from 'react'
import { ExternalLink } from 'lucide-react'
import { createClient } from '@/lib/supabase/client'
import { toast } from 'sonner'
import { useLocale } from '@/lib/i18n/LocaleProvider'
import { TransportShell } from '@/components/transport/TransportShell'
import { TransportTopBar } from '@/components/transport/TransportTopBar'
import { ResponsiveTable, ResponsiveTableSkeleton, type ResponsiveTableColumn } from '@/components/transport/ResponsiveTable'
import { transportNavItems } from '@/components/transport/transportNav'
import { formatDateEn } from '@/lib/urduFormat'

interface DocRow {
  vehicle_id: string; vehicle_number: string | null; fleet_id: string | null
  document_type: string; expiry_date: string; file_url: string | null; status: 'expired' | 'expiring_soon' | 'valid'
}
interface FleetRow { id: string; name: string }

function prettyRole(role: string) {
  return role.split('_').map((w) => w.charAt(0).toUpperCase() + w.slice(1)).join(' ')
}

export default function AdminTransportDocumentsPage() {
  const { t, isUrdu } = useLocale()
  const supabase = createClient()

  const [loading, setLoading] = useState(true)
  const [authorized, setAuthorized] = useState<boolean | null>(null)
  const [adminName, setAdminName] = useState('')
  const [adminRole, setAdminRole] = useState('')

  const [docs, setDocs] = useState<DocRow[]>([])
  const [fleets, setFleets] = useState<FleetRow[]>([])
  const [statusFilter, setStatusFilter] = useState<'all' | 'expired' | 'expiring_soon'>('all')
  const [previewingId, setPreviewingId] = useState<string | null>(null)

  useEffect(() => {
    load()
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [])

  const load = async () => {
    const { data: { user } } = await supabase.auth.getUser()
    if (user) {
      const { data: admin } = await supabase.from('admin_users').select('full_name, role').eq('auth_user_id', user.id).maybeSingle()
      setAdminName(admin?.full_name ?? '')
      setAdminRole(admin?.role ?? '')
    }

    const { data: canView } = await supabase.rpc('current_admin_permission', { perm: 'manage_parties' })
    setAuthorized(!!canView)
    if (!canView) { setLoading(false); return }

    const [{ data: docsData }, { data: fleetsData }] = await Promise.all([
      supabase.rpc('admin_vehicle_documents'),
      supabase.from('fleets').select('id, name').order('name'),
    ])
    setDocs((docsData ?? []) as DocRow[])
    setFleets((fleetsData ?? []) as FleetRow[])
    setLoading(false)
  }

  const handleLogout = async () => {
    await supabase.auth.signOut()
    window.location.href = '/admin/login'
  }

  const previewDoc = async (row: DocRow) => {
    const rowKey = `${row.vehicle_id}-${row.document_type}`
    setPreviewingId(rowKey)
    const { data: path, error } = await supabase.rpc('admin_vehicle_document_file_path', { p_vehicle_id: row.vehicle_id, p_document_type: row.document_type })
    if (error || !path) { setPreviewingId(null); toast.error(t('atd.noScanHint')); return }
    const { data: signed } = await supabase.storage.from('vehicle_compliance_documents').createSignedUrl(path as string, 300)
    setPreviewingId(null)
    if (!signed?.signedUrl) { toast.error(t('atd.noScanHint')); return }
    window.open(signed.signedUrl, '_blank', 'noopener,noreferrer')
  }

  const navItems = transportNavItems(t)

  if (loading || authorized === null) {
    return (
      <TransportShell navItems={navItems} roleLabel={adminRole ? prettyRole(adminRole) : ''} userName={adminName} onLogout={handleLogout} embedded>
        <TransportTopBar title={t('atd.pageHeading')} />
        <main className="p-4 md:p-6 max-w-[1100px] mx-auto" dir={isUrdu ? 'rtl' : 'ltr'}>
          <ResponsiveTableSkeleton rows={5} />
        </main>
      </TransportShell>
    )
  }

  if (!authorized) {
    return (
      <TransportShell navItems={navItems} roleLabel={adminRole ? prettyRole(adminRole) : ''} userName={adminName} onLogout={handleLogout} embedded>
        <TransportTopBar title={t('atd.pageHeading')} />
        <main className="p-4 md:p-6 max-w-[1100px] mx-auto" dir={isUrdu ? 'rtl' : 'ltr'}>
          <p className="font-sans tr-text-body text-center py-10" style={{ color: 'var(--color-tr-text-muted)' }}>{t('ato.notAuthorizedHint')}</p>
        </main>
      </TransportShell>
    )
  }

  const fleetName = new Map(fleets.map((f) => [f.id, f.name]))
  const filtered = statusFilter === 'all' ? docs : docs.filter((d) => d.status === statusFilter)
  const sorted = [...filtered].sort((a, b) => a.expiry_date.localeCompare(b.expiry_date))

  const columns: ResponsiveTableColumn<DocRow>[] = [
    { key: 'type', label: t('atd.typeColumnLabel'), isTitle: true, render: (d) => <span className="font-bold">{t(`mv.docType.${d.document_type}`)}</span> },
    { key: 'plate', label: t('atb.plateColumnLabel'), render: (d) => <span className="ltr-num">{d.vehicle_number || '—'}</span> },
    { key: 'fleet', label: t('atb.fleetColumnLabel'), render: (d) => <span className="truncate">{d.fleet_id ? (fleetName.get(d.fleet_id) ?? '—') : '—'}</span> },
    { key: 'expiry', label: t('atd.expiryColumnLabel'), render: (d) => <span className="ltr-num">{formatDateEn(d.expiry_date)}</span> },
    {
      key: 'status', label: t('atb.statusColumnLabel'), render: (d) => (
        <span className={`status-pill ${d.status === 'expired' ? 'status-pill-error' : d.status === 'expiring_soon' ? 'status-pill-warning' : 'status-pill-success'}`}>
          {d.status === 'expired' ? t('mv.docStatusExpired') : d.status === 'expiring_soon' ? t('mv.docStatusExpiringSoon') : t('mv.docStatusValid')}
        </span>
      ),
    },
    {
      key: 'scan', label: t('atd.scanColumnLabel'), render: (d) => {
        const rowKey = `${d.vehicle_id}-${d.document_type}`
        if (!d.file_url) return <span style={{ color: 'var(--color-tr-text-muted)' }}>{t('atd.noScanHint')}</span>
        return (
          <button onClick={() => previewDoc(d)} disabled={previewingId === rowKey}
            className="flex items-center gap-1 font-sans tr-text-label font-bold cursor-pointer disabled:opacity-50" style={{ color: 'var(--color-tr-accent)' }}>
            <ExternalLink size={13} /> {previewingId === rowKey ? t('action.loading') : t('atd.viewScanBtn')}
          </button>
        )
      },
    },
  ]

  return (
    <TransportShell navItems={navItems} roleLabel={adminRole ? prettyRole(adminRole) : ''} userName={adminName} onLogout={handleLogout} embedded>
      <TransportTopBar title={t('atd.pageHeading')} />
      <main className="p-4 md:p-6 max-w-[1100px] mx-auto space-y-4" dir={isUrdu ? 'rtl' : 'ltr'}>
        <div className="flex gap-2">
          {(['all', 'expired', 'expiring_soon'] as const).map((k) => (
            <button key={k} onClick={() => setStatusFilter(k)}
              className={`px-3 py-1.5 rounded-full font-sans tr-text-label font-bold cursor-pointer ${statusFilter === k ? 'bg-[var(--color-tr-accent)] text-white' : ''}`}
              style={statusFilter !== k ? { border: '1px solid var(--color-tr-border)', color: 'var(--color-tr-text-muted)' } : undefined}>
              {k === 'all' ? t('atb.kindFilterAll') : k === 'expired' ? t('mv.docStatusExpired') : t('mv.docStatusExpiringSoon')}
            </button>
          ))}
        </div>
        <ResponsiveTable columns={columns} rows={sorted} rowKey={(d) => `${d.vehicle_id}-${d.document_type}`} emptyMessage={t('atd.noDocsHint')} />
      </main>
    </TransportShell>
  )
}
