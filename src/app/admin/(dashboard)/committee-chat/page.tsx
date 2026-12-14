'use client'
import { useEffect, useState } from 'react'
import { createClient } from '@/lib/supabase/client'
import { MessageSquare } from 'lucide-react'
import { useLocale } from '@/lib/i18n/LocaleProvider'
import { LoadingDots } from '@/components/shared/LoadingDots'
import ChatThread from '@/components/chat/ChatThread'

// Phase 1 of the Community App plan: the committee-only chat, gated on an
// active admin_users login (the villager-facing general chat lives in the
// separate Community App; this one stays here since admins already have a
// session in this dashboard — no auth handoff needed for this piece yet).
// Reaching this page already required a direct admin login, which is
// exactly what delete_chat_message()/mute_chat_member() treat as
// moderator-tier — so canModerate is unconditionally true here.
export default function CommitteeChatPage() {
  const { isUrdu } = useLocale()
  const supabase = createClient()
  const [groupId, setGroupId] = useState<string | null>(null)
  const [adminId, setAdminId] = useState<string | null>(null)
  const [loading, setLoading] = useState(true)

  useEffect(() => {
    (async () => {
      const { data: { user } } = await supabase.auth.getUser()
      if (!user) { setLoading(false); return }
      const { data: admin } = await supabase.from('admin_users').select('id').eq('auth_user_id', user.id).single()
      if (!admin) { setLoading(false); return }
      setAdminId(admin.id)
      const { data: group } = await supabase.from('chat_groups').select('id').eq('kind', 'committee').single()
      setGroupId(group?.id ?? null)
      setLoading(false)
    })()
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [])

  if (loading) return <div className="text-center py-16 text-slate-500"><LoadingDots /></div>
  if (!adminId) return <div className="text-center py-16 text-slate-500 font-sans text-[14px]">Admin login required.</div>
  if (!groupId) return null

  return (
    <div dir={isUrdu ? 'rtl' : 'ltr'} className="flex flex-col h-[calc(100vh-140px)] max-w-[760px]">
      <h1 className="font-heading text-[14px] font-bold text-dp-primary flex items-center gap-2 mb-4">
        <MessageSquare size={15} /> Committee Chat
      </h1>
      <ChatThread
        groupId={groupId}
        myId={adminId}
        canModerate={true}
        accentBg="bg-dp-primary"
        placeholder="Message the committee…"
        emptyText="No messages yet — start the conversation."
      />
    </div>
  )
}
