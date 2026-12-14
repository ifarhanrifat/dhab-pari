'use client'
import { useEffect, useState } from 'react'
import { createClient } from '@/lib/supabase/client'
import { MessageSquare } from 'lucide-react'
import { usePortalUser } from '@/hooks/usePortalUser'
import { useLocale } from '@/lib/i18n/LocaleProvider'
import { LoadingDots } from '@/components/shared/LoadingDots'
import ChatThread from '@/components/chat/ChatThread'

// Phase 1 of the Community App plan, interim placement: this is the same
// database/RLS/RPC layer the separate Community App will use once its own
// subdomain is live — built here first as a real portal screen so every
// portal account can use the general village chat today, not blocked on
// standing up a second deployment. Moderation here is self-delete only —
// general-chat moderation by an admin needs an admin-side screen, which
// doesn't exist yet (deliberately out of this slice's scope).
export default function CommunityChatPage() {
  const { isUrdu, t } = useLocale()
  const supabase = createClient()
  const { user: portalUser, loading: userLoading } = usePortalUser()
  const [groupId, setGroupId] = useState<string | null>(null)
  const [loading, setLoading] = useState(true)

  useEffect(() => {
    if (!portalUser) { if (!userLoading) setLoading(false); return }
    supabase.from('chat_groups').select('id').eq('kind', 'general').single().then(({ data }) => {
      setGroupId(data?.id ?? null)
      setLoading(false)
    })
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [portalUser, userLoading])

  if (loading || userLoading) return <div className="text-center py-16 text-slate-500"><LoadingDots /></div>
  if (!portalUser) return <div className="text-center py-16 text-slate-500 font-sans text-[14px]">{t('cc.loginRequired', 'Login required.')}</div>
  if (!groupId) return null

  return (
    <div dir={isUrdu ? 'rtl' : 'ltr'} className="flex flex-col h-[calc(100vh-180px)] max-w-[760px] mx-auto">
      <h1 className="font-heading text-[18px] font-bold text-dp2-primary-dark flex items-center gap-2 mb-4">
        <MessageSquare size={18} /> {t('cc.pageTitle', 'Village Chat')}
      </h1>
      <ChatThread
        groupId={groupId}
        myId={portalUser.id}
        canModerate={false}
        accentBg="bg-dp2-primary"
        placeholder={t('cc.placeholder', 'Message the village…')}
        emptyText={t('cc.noneYet', 'No messages yet — start the conversation.')}
      />
    </div>
  )
}
