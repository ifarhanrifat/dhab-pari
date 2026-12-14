'use client'
import { useEffect, useRef, useState } from 'react'
import { createClient } from '@/lib/supabase/client'
import { Send, Trash2, SmilePlus, ShieldOff, Users, X, Image as ImageIcon, Mic, Square, CornerUpLeft, Check, CheckCheck } from 'lucide-react'
import { toast } from 'sonner'
import { friendlyError } from '@/lib/errors'

interface Reaction { emoji: string; count: number; reacted_by_me: boolean }
interface MentionTag { id: string; name: string }
interface Message {
  id: string
  body: string
  created_at: string
  sender_portal_user_id: string | null
  sender_admin_user_id: string | null
  sender_name: string | null
  is_deleted: boolean
  reactions: Reaction[] | null
  kind: 'text' | 'image' | 'voice'
  attachment_path: string | null
  attachment_duration_seconds: number | null
  reply_to_message_id: string | null
  reply_to_body: string | null
  reply_to_sender_name: string | null
  seen: boolean
  mentions: MentionTag[] | null
}
interface MutedMember { key: string; portal_user_id: string | null; admin_user_id: string | null; name: string | null; reason: string | null }
interface MemberOption { id: string; name: string; is_portal: boolean }

function renderBody(body: string, mentions: MentionTag[] | null, mine: boolean) {
  if (!mentions || mentions.length === 0) return body
  const names = mentions.map((m) => m.name).filter(Boolean).sort((a, b) => b.length - a.length).map((n) => n.replace(/[.*+?^${}()|[\]\\]/g, '\\$&'))
  if (names.length === 0) return body
  const re = new RegExp(`(@(?:${names.join('|')}))`, 'g')
  const parts = body.split(re)
  return parts.map((part, i) => part.startsWith('@') && names.some((n) => `@${n}` === part)
    ? <span key={i} className={`font-semibold ${mine ? 'text-white' : 'text-dp-primary'}`}>{part}</span>
    : <span key={i}>{part}</span>)
}

const QUICK_EMOJIS = ['👍', '❤️', '😂', '😮', '🙏', '👏']

function timeLabel(iso: string) {
  return new Date(iso).toLocaleTimeString([], { hour: '2-digit', minute: '2-digit' })
}
function isMine(m: Message, myId: string) {
  return m.sender_portal_user_id === myId || m.sender_admin_user_id === myId
}
function extFor(file: File) {
  const fromName = file.name.split('.').pop()
  if (fromName && fromName.length <= 5) return fromName.toLowerCase()
  return file.type.split('/')[1] ?? 'bin'
}

function AttachmentView({ path, kind, duration, onLoaded }: { path: string; kind: 'image' | 'voice'; duration: number | null; onLoaded?: () => void }) {
  const supabase = createClient()
  const [url, setUrl] = useState<string | null>(null)
  useEffect(() => {
    let cancelled = false
    supabase.storage.from('chat_media').createSignedUrl(path, 3600).then(({ data }) => {
      if (!cancelled && data?.signedUrl) setUrl(data.signedUrl)
    })
    return () => { cancelled = true }
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [path])
  if (!url) return <div className="w-40 h-28 bg-slate-100 rounded-lg animate-pulse" />
  if (kind === 'image') {
    return <img src={url} alt="" onLoad={onLoaded} className="max-w-[240px] max-h-[320px] rounded-lg object-cover" />
  }
  return (
    <div className="flex items-center gap-2">
      <audio controls src={url} className="h-9" style={{ maxWidth: 220 }} />
      {duration != null && <span className="text-[11px] text-slate-400 font-sans">{Math.round(duration)}s</span>}
    </div>
  )
}

// Shared by Village Chat and both Committee Chat screens (admin-session,
// portal-session, and a read-only admin moderation view) — one
// implementation of the message list, reactions, reply-to, attachments,
// self/admin delete, admin muting and seen-receipts, so the screens can't
// drift from each other.
export default function ChatThread({
  groupId, myId, canModerate, canPost = true, accentBg, placeholder, emptyText,
}: {
  groupId: string
  myId: string | null
  canModerate: boolean
  canPost?: boolean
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
  const [replyingTo, setReplyingTo] = useState<Message | null>(null)
  const [recording, setRecording] = useState(false)
  const [mentionQuery, setMentionQuery] = useState<string | null>(null)
  const [mentionResults, setMentionResults] = useState<MemberOption[]>([])
  const [pendingMentions, setPendingMentions] = useState<(MemberOption)[]>([])
  const bottomRef = useRef<HTMLDivElement>(null)
  const fileInputRef = useRef<HTMLInputElement>(null)
  const recorderRef = useRef<MediaRecorder | null>(null)
  const recordedChunksRef = useRef<Blob[]>([])
  const recordStartRef = useRef<number>(0)

  const loadMessages = async () => {
    const { data } = await supabase.rpc('get_chat_messages', { p_group_id: groupId })
    setMessages((data ?? []) as Message[])
  }

  useEffect(() => {
    loadMessages().then(() => setLoading(false))
    if (canPost) supabase.rpc('mark_chat_read', { p_thread_type: 'chat_group', p_thread_ref_id: groupId })
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [groupId])

  useEffect(() => {
    const channel = supabase
      .channel(`chat-thread:${groupId}`)
      .on('postgres_changes', { event: 'INSERT', schema: 'public', table: 'chat_messages', filter: `group_id=eq.${groupId}` },
        () => { loadMessages(); if (canPost) supabase.rpc('mark_chat_read', { p_thread_type: 'chat_group', p_thread_ref_id: groupId }) })
      .on('postgres_changes', { event: 'UPDATE', schema: 'public', table: 'chat_messages', filter: `group_id=eq.${groupId}` },
        (payload) => {
          const row = payload.new as { id: string; body: string; deleted_at: string | null }
          setMessages((cur) => cur.map((m) => m.id === row.id ? { ...m, body: row.body, is_deleted: !!row.deleted_at } : m))
        })
      .on('postgres_changes', { event: '*', schema: 'public', table: 'chat_reactions' }, () => { loadMessages() })
      .on('postgres_changes', { event: '*', schema: 'public', table: 'chat_read_marks', filter: `thread_ref_id=eq.${groupId}` }, () => { loadMessages() })
      .subscribe()
    return () => { supabase.removeChannel(channel) }
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [groupId])

  useEffect(() => { bottomRef.current?.scrollIntoView({ behavior: 'smooth' }) }, [messages.length])

  const send = async (kind: 'text' | 'image' | 'voice' = 'text', attachmentPath: string | null = null, durationSeconds: number | null = null) => {
    if (kind === 'text' && !body.trim()) return
    if (sending) return
    setSending(true)
    const text = body.trim()
    const replyId = replyingTo?.id ?? null
    const mentionedPortalIds = pendingMentions.filter((m) => m.is_portal).map((m) => m.id)
    const mentionedAdminIds = pendingMentions.filter((m) => !m.is_portal).map((m) => m.id)
    setBody('')
    setReplyingTo(null)
    setPendingMentions([])
    setMentionQuery(null)
    try {
      const { error } = await supabase.rpc('post_community_chat_message', {
        p_group_id: groupId, p_body: text, p_reply_to_message_id: replyId,
        p_kind: kind, p_attachment_path: attachmentPath, p_attachment_duration_seconds: durationSeconds,
        p_mentioned_portal_ids: mentionedPortalIds.length ? mentionedPortalIds : null,
        p_mentioned_admin_ids: mentionedAdminIds.length ? mentionedAdminIds : null,
      })
      if (error) throw error
    } catch (e) {
      toast.error(friendlyError(e))
      if (kind === 'text') setBody(text)
    } finally {
      setSending(false)
    }
  }

  useEffect(() => {
    if (mentionQuery === null) { setMentionResults([]); return }
    const t = setTimeout(async () => {
      const { data } = await supabase.rpc('search_chat_members', { p_group_id: groupId, p_query: mentionQuery })
      setMentionResults((data ?? []) as MemberOption[])
    }, 150)
    return () => clearTimeout(t)
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [mentionQuery, groupId])

  const onBodyChange = (val: string) => {
    setBody(val)
    const match = val.match(/@(\w*)$/)
    setMentionQuery(match ? match[1] : null)
  }
  const selectMention = (opt: MemberOption) => {
    setBody((cur) => cur.replace(/@(\w*)$/, `@${opt.name} `))
    setPendingMentions((cur) => cur.some((m) => m.id === opt.id) ? cur : [...cur, opt])
    setMentionQuery(null)
  }

  const pickImage = () => fileInputRef.current?.click()
  const onImageChosen = async (e: React.ChangeEvent<HTMLInputElement>) => {
    const file = e.target.files?.[0]
    e.target.value = ''
    if (!file) return
    if (file.size > 8 * 1024 * 1024) { toast.error('Image must be under 8MB'); return }
    setSending(true)
    try {
      const path = `${groupId}/${crypto.randomUUID()}.${extFor(file)}`
      const { error: upErr } = await supabase.storage.from('chat_media').upload(path, file, { contentType: file.type || 'application/octet-stream' })
      if (upErr) throw upErr
      await send('image', path)
    } catch (e) {
      toast.error(friendlyError(e))
    } finally {
      setSending(false)
    }
  }

  const startRecording = async () => {
    try {
      const stream = await navigator.mediaDevices.getUserMedia({ audio: true })
      const recorder = new MediaRecorder(stream)
      recordedChunksRef.current = []
      recorder.ondataavailable = (e) => { if (e.data.size > 0) recordedChunksRef.current.push(e.data) }
      recorder.onstop = async () => {
        stream.getTracks().forEach((t) => t.stop())
        const durationSeconds = (Date.now() - recordStartRef.current) / 1000
        if (durationSeconds < 1) return
        const blob = new Blob(recordedChunksRef.current, { type: 'audio/webm' })
        setSending(true)
        try {
          const path = `${groupId}/${crypto.randomUUID()}.webm`
          const { error: upErr } = await supabase.storage.from('chat_media').upload(path, blob, { contentType: 'audio/webm' })
          if (upErr) throw upErr
          await send('voice', path, Math.round(durationSeconds))
        } catch (e) {
          toast.error(friendlyError(e))
        } finally {
          setSending(false)
        }
      }
      recorderRef.current = recorder
      recordStartRef.current = Date.now()
      recorder.start()
      setRecording(true)
    } catch {
      toast.error('Microphone access denied or unavailable')
    }
  }
  const stopRecording = () => {
    recorderRef.current?.stop()
    setRecording(false)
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
          const mine = myId != null && isMine(m, myId)
          const canDeleteThis = !m.is_deleted && (mine || canModerate)
          return (
            <div key={m.id} className={`group flex flex-col ${mine ? 'items-end' : 'items-start'}`}>
              <span className="text-[11.5px] text-slate-400 font-sans mb-0.5">{m.sender_name ?? '—'} · {timeLabel(m.created_at)}</span>

              {m.reply_to_message_id && !m.is_deleted && (
                <div className={`text-[11.5px] font-sans px-2.5 py-1 mb-0.5 rounded-lg border-l-2 max-w-[75%] truncate ${mine ? 'border-white/60 bg-white/10 text-white/80' : 'border-slate-300 bg-slate-50 text-slate-500'}`}>
                  <span className="font-semibold">{m.reply_to_sender_name ?? '—'}: </span>{m.reply_to_body}
                </div>
              )}

              <div className="flex items-center gap-1.5 max-w-[85%]">
                {mine && canPost && !m.is_deleted && (
                  <button onClick={() => setReplyingTo(m)} title="Reply" className="opacity-0 group-hover:opacity-100 text-slate-400 hover:text-slate-600 transition-opacity cursor-pointer shrink-0"><CornerUpLeft size={13} /></button>
                )}
                {mine && canDeleteThis && (
                  <button onClick={() => remove(m.id)} className="opacity-0 group-hover:opacity-100 text-slate-400 hover:text-red-500 transition-opacity cursor-pointer shrink-0"><Trash2 size={13} /></button>
                )}
                <div className={`rounded-2xl font-sans text-[14px] whitespace-pre-wrap break-words ${m.kind === 'text' ? 'px-3.5 py-2' : 'p-1.5'} ${
                  m.is_deleted ? 'bg-transparent border border-dashed border-slate-300 text-slate-400 italic px-3.5 py-2' : mine ? `${accentBg} text-white` : 'bg-slate-100 text-slate-800'
                }`}>
                  {m.is_deleted ? m.body : m.kind === 'text' ? renderBody(m.body, m.mentions, mine) : (
                    <div className="flex flex-col gap-1">
                      <AttachmentView path={m.attachment_path!} kind={m.kind} duration={m.attachment_duration_seconds} />
                      {m.body && <span className="px-2 pb-1">{renderBody(m.body, m.mentions, mine)}</span>}
                    </div>
                  )}
                </div>
                {!mine && canPost && !m.is_deleted && (
                  <button onClick={() => setReplyingTo(m)} title="Reply" className="opacity-0 group-hover:opacity-100 text-slate-400 hover:text-slate-600 transition-opacity cursor-pointer shrink-0"><CornerUpLeft size={13} /></button>
                )}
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
                  {canPost && (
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
                  )}
                  {mine && (
                    <span className="text-slate-400 ml-0.5" title={m.seen ? 'Seen' : 'Sent'}>
                      {m.seen ? <CheckCheck size={13} className="text-sky-500" /> : <Check size={13} />}
                    </span>
                  )}
                </div>
              )}
            </div>
          )
        })}
        <div ref={bottomRef} />
      </div>

      {canPost && (
        <>
          {replyingTo && (
            <div className="flex items-center justify-between gap-2 bg-slate-50 border border-slate-200 rounded-xl px-3 py-2 mb-2">
              <div className="min-w-0">
                <p className="text-[11px] font-sans font-semibold text-slate-500">Replying to {replyingTo.sender_name ?? '—'}</p>
                <p className="text-[12.5px] font-sans text-slate-600 truncate">{replyingTo.is_deleted ? '[message deleted]' : replyingTo.body || (replyingTo.kind === 'image' ? 'Photo' : 'Voice message')}</p>
              </div>
              <button onClick={() => setReplyingTo(null)} className="shrink-0 text-slate-400 hover:text-slate-600 cursor-pointer"><X size={16} /></button>
            </div>
          )}
          <div className="flex gap-2 items-center relative">
            {mentionQuery !== null && mentionResults.length > 0 && (
              <div className="absolute bottom-[calc(100%+6px)] left-0 bg-white border border-slate-200 rounded-xl shadow-lg py-1 w-56 max-h-48 overflow-y-auto z-20">
                {mentionResults.map((opt) => (
                  <button key={opt.id} onClick={() => selectMention(opt)} className="w-full text-left px-3 py-1.5 font-sans text-[13px] text-slate-700 hover:bg-slate-50 cursor-pointer">
                    {opt.name}
                  </button>
                ))}
              </div>
            )}
            <input ref={fileInputRef} type="file" accept="image/*" className="hidden" onChange={onImageChosen} />
            <button onClick={pickImage} disabled={sending || recording} className="text-slate-500 hover:text-slate-700 p-2 cursor-pointer disabled:opacity-40" title="Send a photo"><ImageIcon size={18} /></button>
            {recording ? (
              <button onClick={stopRecording} className="text-red-600 p-2 cursor-pointer animate-pulse" title="Stop recording"><Square size={18} /></button>
            ) : (
              <button onClick={startRecording} disabled={sending} className="text-slate-500 hover:text-slate-700 p-2 cursor-pointer disabled:opacity-40" title="Record a voice message"><Mic size={18} /></button>
            )}
            <input
              value={body}
              onChange={(e) => onBodyChange(e.target.value)}
              onKeyDown={(e) => { if (e.key === 'Enter' && !e.shiftKey) { e.preventDefault(); send() } }}
              placeholder={placeholder}
              maxLength={2000}
              disabled={recording}
              className="input-field flex-1"
            />
            <button onClick={() => send()} disabled={sending || recording || !body.trim()} className={`${accentBg} text-white rounded-xl px-4 flex items-center justify-center disabled:opacity-50 cursor-pointer`}>
              <Send size={16} />
            </button>
          </div>
        </>
      )}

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
