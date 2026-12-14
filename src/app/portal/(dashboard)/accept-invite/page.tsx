'use client'
import { Suspense, useEffect, useState } from 'react'
import { useSearchParams } from 'next/navigation'
import Link from 'next/link'
import { createClient } from '@/lib/supabase/client'
import { CheckCircle2, XCircle } from 'lucide-react'
import { friendlyError } from '@/lib/errors'
import { LoadingDots } from '@/components/shared/LoadingDots'

function AcceptInviteInner() {
  const params = useSearchParams()
  const token = params.get('token')
  const supabase = createClient()
  const [status, setStatus] = useState<'checking' | 'done' | 'error'>('checking')
  const [message, setMessage] = useState('')

  useEffect(() => {
    if (!token) { setStatus('error'); setMessage('This invite link is missing its token.'); return }
    supabase.rpc('accept_committee_invite', { p_token: token }).then(({ error }) => {
      if (error) { setStatus('error'); setMessage(friendlyError(error)); return }
      setStatus('done')
    })
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [token])

  return (
    <div className="max-w-md mx-auto py-16 text-center">
      {status === 'checking' && <div className="text-slate-500"><LoadingDots /><p className="mt-2 font-sans text-[14px]">Linking your account…</p></div>}
      {status === 'done' && (
        <>
          <CheckCircle2 size={48} className="mx-auto text-emerald-500 mb-3" />
          <h1 className="font-heading text-[18px] font-bold text-slate-800 mb-2">You're linked to the committee workspace</h1>
          <p className="font-sans text-[14px] text-slate-500 mb-6">Your committee permissions are set up separately by an admin — this just connected your identity.</p>
          <Link href="/portal/committee-chat" className="inline-block bg-dp2-primary text-white px-5 py-2.5 rounded-xl font-sans text-[14px] font-semibold">Go to Committee Chat</Link>
        </>
      )}
      {status === 'error' && (
        <>
          <XCircle size={48} className="mx-auto text-red-500 mb-3" />
          <h1 className="font-heading text-[18px] font-bold text-slate-800 mb-2">Couldn't link your account</h1>
          <p className="font-sans text-[14px] text-slate-500">{message}</p>
        </>
      )}
    </div>
  )
}

export default function AcceptInvitePage() {
  return (
    <Suspense fallback={<div className="text-center py-16 text-slate-500"><LoadingDots /></div>}>
      <AcceptInviteInner />
    </Suspense>
  )
}
