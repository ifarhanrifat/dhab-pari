'use client'
import { useEffect, useRef, useState } from 'react'
import { createClient } from '@/lib/supabase/client'
import { MessageSquare, Send } from 'lucide-react'
import { toast } from 'sonner'
import { friendlyError } from '@/lib/errors'
import { usePortalUser } from '@/hooks/usePortalUser'
import { useLocale } from '@/lib/i18n/LocaleProvider'
import { LoadingDots } from '@/components/shared/LoadingDots'

interface Message {
  id: string
  body: string
  created_at: string
  sender_admin_user_id: string
  sender_name: string | null
}

function timeLabel(iso: string) {
  return new Date(iso).toLocaleTimeString([], { hour: '2-digit', minute: '2-digit' })
}

// Portal-side committee chat: for committee members onboarded via the
// invite flow, who access committee features through their one real
// (portal) login rather than a separate admin password. Same backend as
// /admin/committee-chat — post_community_chat_message() resolves whichever
// identity is actually logged in; get_chat_messages()/
// current_committee_admin_id() resolve past admin_users' own RLS, which
// otherwise hides even your own linked row from a portal session.
export default function PortalCommitteeChatPage() {
  const { isUrdu } = useLocale()
  const supabase = createClient()
  const { user: portalUser, loading: userLoading } = usePortalUser()
  const [myAdminId, setMyAdminId] = useState<string | null>(null)
  const [groupId, setGroupId] = useState<string | null>(null)
  const [messages, setMessages] = useState<Message[]>([])
  const [body, setBody] = useState('')
  const [loading, setLoading] = useState(true)
  const [sending, setSending] = useState(false)
  const [denied, setDenied] = useState(false)
  const bottomRef = useRef<HTMLDivElement>(null)

  useEffect(() => {
    if (!portalUser) { if (!userLoading) setLoading(false); return }
    (async () => {
      const { data: resolvedId } = await supabase.rpc('current_committee_admin_id')
      if (!resolvedId) { setDenied(true); setLoading(false); return }
      setMyAdminId(resolvedId as string)
      const { data: group } = await supabase.from('chat_groups').select('id').eq('kind', 'committee').single()
      if (!group) { setLoading(false); return }
      setGroupId(group.id)
      const { data: msgs } = await supabase.rpc('get_chat_messages', { p_group_id: group.id })
      setMessages((msgs ?? []) as Message[])
      setLoading(false)
    })()
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [portalUser, userLoading])

  useEffect(() => {
    if (!groupId) return
    const channel = supabase
      .channel(`portal-committee-chat:${groupId}`)
      .on('postgres_changes', { event: 'INSERT', schema: 'public', table: 'chat_messages', filter: `group_id=eq.${groupId}` },
        async (payload) => {
          const row = payload.new as Message
          const { data: name } = await supabase.rpc('resolve_chat_sender_name', { p_sender_portal_user_id: null, p_sender_admin_user_id: row.sender_admin_user_id })
          setMessages((cur) => cur.some((m) => m.id === row.id) ? cur : [...cur, { ...row, sender_name: name }])
        })
      .subscribe()
    return () => { supabase.removeChannel(channel) }
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [groupId])

  useEffect(() => { bottomRef.current?.scrollIntoView({ behavior: 'smooth' }) }, [messages.length])

  const send = async () => {
    if (!groupId || !body.trim() || sending) return
    setSending(true)
    const text = body.trim()
    setBody('')
    try {
      const { error } = await supabase.rpc('post_community_chat_message', { p_group_id: groupId, p_body: text })
      if (error) throw error
    } catch (e) {
      toast.error(friendlyError(e))
      setBody(text)
    } finally {
      setSending(false)
    }
  }

  if (loading || userLoading) return <div className="text-center py-16 text-slate-500"><LoadingDots /></div>
  if (!portalUser) return <div className="text-center py-16 text-slate-500 font-sans text-[14px]">Login required.</div>
  if (denied) return <div className="text-center py-16 text-slate-500 font-sans text-[14px]">Your account isn't linked to the committee workspace yet — ask an admin to send you an invite.</div>

  return (
    <div dir={isUrdu ? 'rtl' : 'ltr'} className="flex flex-col h-[calc(100vh-180px)] max-w-[760px] mx-auto">
      <h1 className="font-heading text-[18px] font-bold text-dp2-primary-dark flex items-center gap-2 mb-4">
        <MessageSquare size={18} /> Committee Chat
      </h1>
      <div className="flex-1 overflow-y-auto bg-white border border-dp2-card-border rounded-2xl p-4 flex flex-col gap-3 mb-3">
        {messages.length === 0 ? (
          <p className="text-center text-slate-400 font-sans text-[13.5px] py-8">No messages yet — start the conversation.</p>
        ) : messages.map((m) => (
          <div key={m.id} className={`flex flex-col ${m.sender_admin_user_id === myAdminId ? 'items-end' : 'items-start'}`}>
            <span className="text-[11.5px] text-slate-400 font-sans mb-0.5">{m.sender_name ?? '—'} · {timeLabel(m.created_at)}</span>
            <div className={`rounded-2xl px-3.5 py-2 max-w-[80%] font-sans text-[14px] whitespace-pre-wrap break-words ${
              m.sender_admin_user_id === myAdminId ? 'bg-dp2-primary text-white' : 'bg-slate-100 text-slate-800'
            }`}>
              {m.body}
            </div>
          </div>
        ))}
        <div ref={bottomRef} />
      </div>
      <div className="flex gap-2">
        <input
          value={body}
          onChange={(e) => setBody(e.target.value)}
          onKeyDown={(e) => { if (e.key === 'Enter' && !e.shiftKey) { e.preventDefault(); send() } }}
          placeholder="Message the committee…"
          maxLength={2000}
          className="input-field flex-1"
        />
        <button onClick={send} disabled={sending || !body.trim()} className="bg-dp2-primary text-white rounded-xl px-4 flex items-center justify-center disabled:opacity-50">
          <Send size={16} />
        </button>
      </div>
    </div>
  )
}
