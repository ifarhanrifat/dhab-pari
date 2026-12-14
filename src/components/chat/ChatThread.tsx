'use client'
import { useEffect, useRef, useState } from 'react'
import { createClient } from '@/lib/supabase/client'
import { Send, Trash2, SmilePlus, ShieldOff, Users, X } from 'lucide-react'
import { toast } from 'sonner'
import { friendlyError } from '@/lib/errors'

interface Reaction { emoji: string; count: number; reacted_by_me: boolean }
interface Message {
  id: string
  body: string
  created_at: string
  sender_portal_user_id: string | null
  sender_admin_user_id: string | null
  sender_name: string | null
  is_deleted: boolean
  reactions: Reaction[] | null
}
interface MutedMember { key: string; portal_user_id: string | null; admin_user_id: string | null; name: string | null; reason: string | null }

const QUICK_EMOJIS = ['👍', '❤️', '😂', '😮', '🙏', '👏']

function timeLabel(iso: string) {
  return new Date(iso).toLocaleTimeString([], { hour: '2-digit', minute: '2-digit' })
}
function isMine(m: Message, myId: string) {
  return m.sender_portal_user_id === myId || m.sender_admin_user_id === myId
}

// Shared by Village Chat and both Committee Chat screens (admin-session and
// portal-session) — one implementation of the message list, reactions,
// self/admin delete and admin muting, so the three screens can't drift.
export default function ChatThread({
  groupId, myId, canModerate, accentBg, placeholder, emptyText,
}: {
  groupId: string
  myId: string
  canModerate: boolean
  accentBg: string
  placeholder: string
  emptyText: string
}) {
  const supabase = createClient()
  const [messages, setMessages] = useState<Message[]>([])
  const [body, setBody] = useState('')
  const [loading, setLoading] = useState(true)
  const [sending, setSending] = useState(false)
  const [pickerFor, setPickerFor] = useState<string | null>(null)
  const [showMuted, setShowMuted] = useState(false)
  const [muted, setMuted] = useState<MutedMember[]>([])
  const bottomRef = useRef<HTMLDivElement>(null)

  const loadMessages = async () => {
    const { data } = await supabase.rpc('get_chat_messages', { p_group_id: groupId })
    setMessages((data ?? []) as Message[])
  }

  useEffect(() => {
    loadMessages().then(() => setLoading(false))
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [groupId])

  useEffect(() => {
    const channel = supabase
      .channel(`chat-thread:${groupId}`)
      .on('postgres_changes', { event: 'INSERT', schema: 'public', table: 'chat_messages', filter: `group_id=eq.${groupId}` },
        async (payload) => {
          const row = payload.new as Message
          const { data: name } = await supabase.rpc('resolve_chat_sender_name', { p_sender_portal_user_id: row.sender_portal_user_id, p_sender_admin_user_id: row.sender_admin_user_id })
          setMessages((cur) => cur.some((m) => m.id === row.id) ? cur : [...cur, { ...row, sender_name: name, is_deleted: false, reactions: [] }])
        })
      .on('postgres_changes', { event: 'UPDATE', schema: 'public', table: 'chat_messages', filter: `group_id=eq.${groupId}` },
        (payload) => {
          const row = payload.new as { id: string; body: string; deleted_at: string | null }
          setMessages((cur) => cur.map((m) => m.id === row.id ? { ...m, body: row.body, is_deleted: !!row.deleted_at } : m))
        })
      .on('postgres_changes', { event: '*', schema: 'public', table: 'chat_reactions' }, () => { loadMessages() })
      .subscribe()
    return () => { supabase.removeChannel(channel) }
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [groupId])

  useEffect(() => { bottomRef.current?.scrollIntoView({ behavior: 'smooth' }) }, [messages.length])

  const send = async () => {
    if (!body.trim() || sending) return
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

  const react = async (messageId: string, emoji: string) => {
    setPickerFor(null)
    const { error } = await supabase.rpc('toggle_chat_reaction', { p_message_id: messageId, p_emoji: emoji })
    if (error) toast.error(friendlyError(error))
    else loadMessages()
  }

  const remove = async (messageId: string) => {
    const { error } = await supabase.rpc('delete_chat_message', { p_message_id: messageId })
    if (error) { toast.error(friendlyError(error)); return }
    setMessages((cur) => cur.map((m) => m.id === messageId ? { ...m, body: '[message deleted]', is_deleted: true } : m))
  }

  const muteSender = async (m: Message) => {
    const reason = window.prompt('Reason for muting (optional):') ?? ''
    const { error } = await supabase.rpc('mute_chat_member', {
      p_group_id: groupId, p_portal_user_id: m.sender_portal_user_id, p_admin_user_id: m.sender_admin_user_id, p_reason: reason || null,
    })
    if (error) { toast.error(friendlyError(error)); return }
    toast.success(`${m.sender_name ?? 'Member'} muted in this chat`)
  }

  const loadMuted = async () => {
    const { data } = await supabase.from('chat_group_mutes').select('id, muted_portal_user_id, muted_admin_user_id, reason').eq('group_id', groupId)
    const rows = await Promise.all((data ?? []).map(async (r) => {
      const { data: name } = await supabase.rpc('resolve_chat_sender_name', { p_sender_portal_user_id: r.muted_portal_user_id, p_sender_admin_user_id: r.muted_admin_user_id })
      return { key: r.id, portal_user_id: r.muted_portal_user_id, admin_user_id: r.muted_admin_user_id, name, reason: r.reason } as MutedMember
    }))
    setMuted(rows)
  }
  const openMuted = () => { setShowMuted(true); loadMuted() }
  const unmute = async (m: MutedMember) => {
    const { error } = await supabase.rpc('unmute_chat_member', { p_group_id: groupId, p_portal_user_id: m.portal_user_id, p_admin_user_id: m.admin_user_id })
    if (error) { toast.error(friendlyError(error)); return }
    setMuted((cur) => cur.filter((x) => x.key !== m.key))
  }

  if (loading) return <div className="text-center py-16 text-slate-500 font-sans text-[14px]">Loading…</div>

  return (
    <div className="flex flex-col flex-1 min-h-0">
      {canModerate && (
        <div className="flex justify-end mb-2">
          <button onClick={openMuted} className="flex items-center gap-1.5 text-[12px] font-sans text-slate-500 hover:text-slate-700 cursor-pointer">
            <Users size={13} /> Muted members
          </button>
        </div>
      )}

      <div className="flex-1 overflow-y-auto bg-white border border-slate-200 rounded-2xl p-4 flex flex-col gap-3 mb-3">
        {messages.length === 0 ? (
          <p className="text-center text-slate-400 font-sans text-[13.5px] py-8">{emptyText}</p>
        ) : messages.map((m) => {
          const mine = isMine(m, myId)
          const canDeleteThis = !m.is_deleted && (mine || canModerate)
          return (
            <div key={m.id} className={`group flex flex-col ${mine ? 'items-end' : 'items-start'}`}>
              <span className="text-[11.5px] text-slate-400 font-sans mb-0.5">{m.sender_name ?? '—'} · {timeLabel(m.created_at)}</span>
              <div className="flex items-center gap-1.5 max-w-[85%]">
                {mine && canDeleteThis && (
                  <button onClick={() => remove(m.id)} className="opacity-0 group-hover:opacity-100 text-slate-400 hover:text-red-500 transition-opacity cursor-pointer shrink-0"><Trash2 size={13} /></button>
                )}
                <div className={`rounded-2xl px-3.5 py-2 font-sans text-[14px] whitespace-pre-wrap break-words ${
                  m.is_deleted ? 'bg-transparent border border-dashed border-slate-300 text-slate-400 italic' : mine ? `${accentBg} text-white` : 'bg-slate-100 text-slate-800'
                }`}>
                  {m.body}
                </div>
                {!mine && canDeleteThis && (
                  <button onClick={() => remove(m.id)} title="Delete (moderation)" className="opacity-0 group-hover:opacity-100 text-slate-400 hover:text-red-500 transition-opacity cursor-pointer shrink-0"><Trash2 size={13} /></button>
                )}
                {!mine && canModerate && !m.is_deleted && (
                  <button onClick={() => muteSender(m)} title="Mute this person" className="opacity-0 group-hover:opacity-100 text-slate-400 hover:text-amber-600 transition-opacity cursor-pointer shrink-0"><ShieldOff size={13} /></button>
                )}
              </div>

              {!m.is_deleted && (
                <div className="flex items-center gap-1 mt-1 flex-wrap">
                  {(m.reactions ?? []).map((r) => (
                    <button key={r.emoji} onClick={() => react(m.id, r.emoji)}
                      className={`text-[12px] font-sans px-1.5 py-0.5 rounded-full border cursor-pointer ${r.reacted_by_me ? 'bg-amber-50 border-amber-300' : 'bg-slate-50 border-slate-200 hover:bg-slate-100'}`}>
                      {r.emoji} {r.count}
                    </button>
                  ))}
                  <div className="relative">
                    <button onClick={() => setPickerFor(pickerFor === m.id ? null : m.id)} className="text-slate-400 hover:text-slate-600 cursor-pointer p-0.5"><SmilePlus size={14} /></button>
                    {pickerFor === m.id && (
                      <div className="absolute z-10 top-6 left-0 bg-white border border-slate-200 rounded-xl shadow-lg px-2 py-1.5 flex gap-1">
                        {QUICK_EMOJIS.map((e) => (
                          <button key={e} onClick={() => react(m.id, e)} className="text-[16px] hover:scale-125 transition-transform cursor-pointer">{e}</button>
                        ))}
                      </div>
                    )}
                  </div>
                </div>
              )}
            </div>
          )
        })}
        <div ref={bottomRef} />
      </div>

      <div className="flex gap-2">
        <input
          value={body}
          onChange={(e) => setBody(e.target.value)}
          onKeyDown={(e) => { if (e.key === 'Enter' && !e.shiftKey) { e.preventDefault(); send() } }}
          placeholder={placeholder}
          maxLength={2000}
          className="input-field flex-1"
        />
        <button onClick={send} disabled={sending || !body.trim()} className={`${accentBg} text-white rounded-xl px-4 flex items-center justify-center disabled:opacity-50 cursor-pointer`}>
          <Send size={16} />
        </button>
      </div>

      {showMuted && (
        <div className="fixed inset-0 bg-black/50 z-[100] flex items-center justify-center p-4" onClick={() => setShowMuted(false)}>
          <div className="bg-white rounded-lg p-5 w-full max-w-sm shadow-xl" onClick={(e) => e.stopPropagation()}>
            <div className="flex items-center justify-between mb-3"><h3 className="font-sans text-[14px] font-bold">Muted members</h3><button onClick={() => setShowMuted(false)} className="cursor-pointer"><X size={18} /></button></div>
            {muted.length === 0 ? (
              <p className="font-sans text-[13px] text-slate-500">No one is muted in this chat.</p>
            ) : (
              <div className="space-y-2">
                {muted.map((m) => (
                  <div key={m.key} className="flex items-center justify-between gap-2 border border-slate-200 rounded-lg px-3 py-2">
                    <div>
                      <p className="font-sans text-[13px] font-semibold text-slate-800">{m.name ?? '—'}</p>
                      {m.reason && <p className="font-sans text-[11.5px] text-slate-500">{m.reason}</p>}
                    </div>
                    <button onClick={() => unmute(m)} className="text-[12px] font-sans font-semibold text-dp-primary hover:underline cursor-pointer">Unmute</button>
                  </div>
                ))}
              </div>
            )}
          </div>
        </div>
      )}
    </div>
  )
}
