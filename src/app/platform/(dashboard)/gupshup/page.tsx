'use client'

import { useEffect, useState } from 'react'
import { createClient } from '@/lib/supabase/client'
import { Store, Users, Power } from 'lucide-react'
import { toast } from 'sonner'
import { friendlyError } from '@/lib/errors'
import { LoadingDots } from '@/components/shared/LoadingDots'

interface BusinessRow {
  portal_user_id: string; owner_name: string; shop_names: string | null
  active: boolean; subscription_id: string | null; current_period_end: string | null
}
interface CommitteeRow {
  tenant_id: string; tenant_name: string
  active: boolean; subscription_id: string | null; current_period_end: string | null
}

export default function PlatformGupshupPage() {
  const supabase = createClient()
  const [business, setBusiness] = useState<BusinessRow[] | null>(null)
  const [committee, setCommittee] = useState<CommitteeRow[] | null>(null)
  const [busyKey, setBusyKey] = useState<string | null>(null)

  const load = async () => {
    const [{ data: b, error: be }, { data: c, error: ce }] = await Promise.all([
      supabase.rpc('platform_list_gupshup_business_status'),
      supabase.rpc('platform_list_gupshup_committee_status'),
    ])
    if (be) toast.error(friendlyError(be))
    if (ce) toast.error(friendlyError(ce))
    setBusiness((b as BusinessRow[]) ?? [])
    setCommittee((c as CommitteeRow[]) ?? [])
  }

  useEffect(() => { load() }, [])

  const toggleBusiness = async (row: BusinessRow) => {
    setBusyKey(row.portal_user_id)
    try {
      const { error } = row.active && row.subscription_id
        ? await supabase.rpc('platform_revoke_gupshup_business', { p_subscription_id: row.subscription_id })
        : await supabase.rpc('platform_grant_gupshup_business', { p_portal_user_id: row.portal_user_id, p_months: 1 })
      if (error) throw error
      toast.success(row.active ? 'Business access revoked.' : 'Business access granted for 1 month.')
      await load()
    } catch (e) {
      toast.error(friendlyError(e))
    } finally {
      setBusyKey(null)
    }
  }

  const toggleCommittee = async (row: CommitteeRow) => {
    setBusyKey(row.tenant_id)
    try {
      const { error } = row.active && row.subscription_id
        ? await supabase.rpc('platform_revoke_gupshup_committee', { p_subscription_id: row.subscription_id })
        : await supabase.rpc('platform_grant_gupshup_committee', { p_tenant_id: row.tenant_id, p_months: 1 })
      if (error) throw error
      toast.success(row.active ? 'Committee access revoked.' : 'Committee access granted for 1 month.')
      await load()
    } catch (e) {
      toast.error(friendlyError(e))
    } finally {
      setBusyKey(null)
    }
  }

  return (
    <div>
      <div className="mb-6">
        <h1 className="font-heading text-[26px] font-bold text-dp-on-surface">GupShup Plans</h1>
        <p className="text-dp-on-surface-variant text-[13px] font-sans mt-0.5">
          No self-serve purchase flow exists yet — grant or revoke access here manually. Business is per shop-owner account; Committee is per village.
        </p>
      </div>

      <section className="mb-8">
        <h2 className="flex items-center gap-2 font-sans text-[16px] font-bold text-dp-on-surface mb-3">
          <Store size={17} /> Business — shop owners
        </h2>
        {business === null ? (
          <div className="flex justify-center py-10"><LoadingDots /></div>
        ) : business.length === 0 ? (
          <p className="font-sans text-[13.5px] text-dp-on-surface-variant">No portal users with a shop yet.</p>
        ) : (
          <div className="bg-white border border-dp-outline-variant rounded-lg divide-y divide-dp-outline-variant">
            {business.map((row) => (
              <div key={row.portal_user_id} className="flex items-center justify-between gap-3 px-4 py-3">
                <div className="min-w-0">
                  <p className="font-sans text-[14px] font-semibold text-dp-on-surface truncate">{row.owner_name}</p>
                  <p className="font-sans text-[12px] text-dp-on-surface-variant truncate">{row.shop_names ?? '—'}</p>
                </div>
                <div className="flex items-center gap-3 shrink-0">
                  <span className={`px-2 py-0.5 rounded-full text-[11px] font-bold ${row.active ? 'bg-green-100 text-green-800' : 'bg-gray-100 text-gray-600'}`}>
                    {row.active ? `Active to ${row.current_period_end}` : 'Inactive'}
                  </span>
                  <button
                    onClick={() => toggleBusiness(row)}
                    disabled={busyKey === row.portal_user_id}
                    className={`flex items-center gap-1.5 px-3 py-1.5 rounded-lg text-[12.5px] font-semibold cursor-pointer disabled:opacity-50 ${row.active ? 'bg-red-50 text-red-700 hover:bg-red-100' : 'bg-green-50 text-green-700 hover:bg-green-100'}`}
                  >
                    <Power size={12} /> {row.active ? 'Revoke' : 'Grant 1mo'}
                  </button>
                </div>
              </div>
            ))}
          </div>
        )}
      </section>

      <section>
        <h2 className="flex items-center gap-2 font-sans text-[16px] font-bold text-dp-on-surface mb-3">
          <Users size={17} /> Committee — villages
        </h2>
        {committee === null ? (
          <div className="flex justify-center py-10"><LoadingDots /></div>
        ) : (
          <div className="bg-white border border-dp-outline-variant rounded-lg divide-y divide-dp-outline-variant">
            {committee.map((row) => (
              <div key={row.tenant_id} className="flex items-center justify-between gap-3 px-4 py-3">
                <p className="font-sans text-[14px] font-semibold text-dp-on-surface truncate">{row.tenant_name}</p>
                <div className="flex items-center gap-3 shrink-0">
                  <span className={`px-2 py-0.5 rounded-full text-[11px] font-bold ${row.active ? 'bg-green-100 text-green-800' : 'bg-gray-100 text-gray-600'}`}>
                    {row.active ? `Active to ${row.current_period_end}` : 'Inactive'}
                  </span>
                  <button
                    onClick={() => toggleCommittee(row)}
                    disabled={busyKey === row.tenant_id}
                    className={`flex items-center gap-1.5 px-3 py-1.5 rounded-lg text-[12.5px] font-semibold cursor-pointer disabled:opacity-50 ${row.active ? 'bg-red-50 text-red-700 hover:bg-red-100' : 'bg-green-50 text-green-700 hover:bg-green-100'}`}
                  >
                    <Power size={12} /> {row.active ? 'Revoke' : 'Grant 1mo'}
                  </button>
                </div>
              </div>
            ))}
          </div>
        )}
      </section>
    </div>
  )
}
