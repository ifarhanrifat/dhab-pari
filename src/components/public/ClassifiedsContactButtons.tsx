'use client'

import { useState } from 'react'
import { Phone, MessageCircle, ShieldAlert, X } from 'lucide-react'
import { useLocale } from '@/lib/i18n/LocaleProvider'

const CONTACT_ACK_KEY = 'dp-classifieds-contact-ack'

function normalizePakPhone(raw: string) {
  const digits = raw.replace(/\D/g, '')
  return digits.startsWith('0') ? `92${digits.slice(1)}` : digits.startsWith('92') ? digits : `92${digits}`
}

// Shared by the classifieds list card and the listing detail page — same
// "seen once per session before the first call/WhatsApp tap" disclaimer
// gate (real ask, 2026-09-30: the committee only hosts the listing, isn't
// a party to the sale), pulled out of the list page so the detail page
// doesn't have to duplicate the sessionStorage/confirm-dialog logic.
export function ClassifiedsContactButtons({
  contactMobile, contactWhatsapp, size = 'sm',
}: { contactMobile: string; contactWhatsapp: string | null; size?: 'sm' | 'lg' }) {
  const { t, isUrdu } = useLocale()
  const [pendingContact, setPendingContact] = useState<string | null>(null)

  const requestContact = (e: React.MouseEvent, url: string) => {
    if (typeof window !== 'undefined' && sessionStorage.getItem(CONTACT_ACK_KEY)) return
    e.preventDefault()
    setPendingContact(url)
  }
  const confirmContact = () => {
    if (pendingContact) {
      sessionStorage.setItem(CONTACT_ACK_KEY, '1')
      window.open(pendingContact, pendingContact.startsWith('tel:') ? '_self' : '_blank')
    }
    setPendingContact(null)
  }

  const sizeClasses = size === 'lg' ? 'px-4 py-3 text-[14.5px] gap-2' : 'px-2 py-1.5 text-[11.5px] gap-1'
  const iconSize = size === 'lg' ? 17 : 11

  return (
    <>
      <div className="flex gap-1.5">
        <a
          href={`tel:${contactMobile}`}
          onClick={(e) => requestContact(e, `tel:${contactMobile}`)}
          className={`flex-1 flex items-center justify-center border border-dp2-primary text-dp2-primary rounded-lg font-sans font-semibold hover:bg-dp2-primary hover:text-white transition-all ${sizeClasses}`}
        >
          <Phone size={iconSize} /> {t('x.call')}
        </a>
        {contactWhatsapp && (
          <a
            href={`https://wa.me/${normalizePakPhone(contactWhatsapp)}`}
            onClick={(e) => requestContact(e, `https://wa.me/${normalizePakPhone(contactWhatsapp)}`)}
            target="_blank" rel="noopener noreferrer"
            className={`flex-1 flex items-center justify-center bg-dp2-primary-dark text-white rounded-lg font-sans font-semibold hover:bg-dp2-primary transition-all ${sizeClasses}`}
          >
            <MessageCircle size={iconSize} /> {t('w.whatsapp')}
          </a>
        )}
      </div>

      {pendingContact && (
        <div className="fixed inset-0 bg-black/50 z-[100] flex items-center justify-center p-4" onClick={() => setPendingContact(null)}>
          <div className="bg-white rounded-2xl p-6 w-full max-w-sm shadow-xl" onClick={(e) => e.stopPropagation()} dir={isUrdu ? 'rtl' : 'ltr'} style={isUrdu ? { fontFamily: 'var(--font-urdu-ui)' } : undefined}>
            <div className="flex items-start justify-between mb-3">
              <ShieldAlert size={24} className="text-amber-600" />
              <button onClick={() => setPendingContact(null)} className="cursor-pointer text-slate-500"><X size={18} /></button>
            </div>
            <p className="font-sans text-[14.5px] text-slate-800 leading-relaxed mb-5">{t('cl.disclaimer')}</p>
            <div className="flex gap-2">
              <button onClick={() => setPendingContact(null)} className="flex-1 border border-dp2-card-border text-slate-500 py-2.5 rounded-xl font-sans text-[14px] font-semibold cursor-pointer hover:bg-dp2-surface">{t('cl.cancelBtn')}</button>
              <button onClick={confirmContact} className="flex-1 bg-dp2-primary-dark text-white py-2.5 rounded-xl font-sans text-[14px] font-semibold cursor-pointer hover:bg-dp2-primary">{t('cl.continueBtn')}</button>
            </div>
          </div>
        </div>
      )}
    </>
  )
}
