'use client'
import { useEffect, useState } from 'react'
import { createClient } from '@/lib/supabase/client'
import { MessageSquare } from 'lucide-react'
import { usePortalUser } from '@/hooks/usePortalUser'
import { useLocale } from '@/lib/i18n/LocaleProvider'
import { LoadingDots } from '@/components/shared/LoadingDots'
import ChatThread from '@/components/chat/ChatThread'

// Portal-side committee chat: for committee members onboarded via the
// invite flow, who access committee features through their one real
// (portal) login rather than a separate admin password. canModerate is
// unconditionally false here — moderation stays with a real, direct admin
// login (/admin/committee-chat), not with a linked portal identity whose
// admin_users row has no auth_user_id of its own.
export default function PortalCommitteeChatPage() {
  const { isUrdu } = useLocale()
  const supabase = createClient()
  const { user: portalUser, loading: userLoading } = usePortalUser()
  const [myAdminId, setMyAdminId] = useState<string | null>(null)
  const [groupId, setGroupId] = useState<string | null>(null)
  const [loading, setLoading] = useState(true)
  const [denied, setDenied] = useState(false)

  useEffect(() => {
    if (!portalUser) { if (!userLoading) setLoading(false); return }
    (async () => {
      const { data: resolvedId } = await supabase.rpc('current_committee_admin_id')
      if (!resolvedId) { setDenied(true); setLoading(false); return }
      setMyAdminId(resolvedId as string)
      const { data: group } = await supabase.from('chat_groups').select('id').eq('kind', 'committee').single()
      setGroupId(group?.id ?? null)
      setLoading(false)
    })()
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [portalUser, userLoading])

  if (loading || userLoading) return <div className="text-center py-16 text-slate-500"><LoadingDots /></div>
  if (!portalUser) return <div className="text-center py-16 text-slate-500 font-sans text-[14px]">Login required.</div>
  if (denied) return <div className="text-center py-16 text-slate-500 font-sans text-[14px]">Your account isn't linked to the committee workspace yet — ask an admin to send you an invite.</div>
  if (!groupId || !myAdminId) return null

  return (
    <div dir={isUrdu ? 'rtl' : 'ltr'} className="flex flex-col h-[calc(100vh-180px)] max-w-[760px] mx-auto">
      <h1 className="font-heading text-[18px] font-bold text-dp2-primary-dark flex items-center gap-2 mb-4">
        <MessageSquare size={18} /> Committee Chat
      </h1>
      <ChatThread
        groupId={groupId}
        myId={myAdminId}
        canModerate={false}
        accentBg="bg-dp2-primary"
        placeholder="Message the committee…"
        emptyText="No messages yet — start the conversation."
      />
    </div>
  )
}
