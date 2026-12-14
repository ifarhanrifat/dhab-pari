'use client'
import { useEffect, useState } from 'react'
import { createClient } from '@/lib/supabase/client'
import { MessageSquare } from 'lucide-react'
import { useLocale } from '@/lib/i18n/LocaleProvider'
import { LoadingDots } from '@/components/shared/LoadingDots'
import ChatThread from '@/components/chat/ChatThread'

// Closes a gap flagged when Village Chat shipped: there was no admin-side
// view of it at all, so moderation only existed in theory (the RPC already
// allowed it, nothing could reach it). Read-only for posting — an admin
// here has no portal identity to post as — but full moderation (delete,
// mute) via ChatThread's canModerate path, same as Committee Chat.
export default function AdminCommunityChatPage() {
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
      const { data: group } = await supabase.from('chat_groups').select('id').eq('kind', 'general').single()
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
        <MessageSquare size={15} /> Village Chat (moderation)
      </h1>
      <ChatThread
        groupId={groupId}
        myId={null}
        canModerate={true}
        canPost={false}
        accentBg="bg-dp-primary"
        placeholder=""
        emptyText="No messages yet."
      />
    </div>
  )
}
