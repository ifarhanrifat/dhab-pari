'use client'

import { useState, useRef } from 'react'
import Image from 'next/image'
import { createClient } from '@/lib/supabase/client'
import { Paperclip, Camera, UploadCloud, X, FileText, Loader2 } from 'lucide-react'
import { toast } from 'sonner'
import { useLocale } from '@/lib/i18n/LocaleProvider'

interface FileAttachmentProps {
  onUpload: (url: string) => void
  currentUrl?: string | null
  label?: string
  // Every existing caller leaves these unset and keeps the original plain-
  // label/paperclip look. Added for the Expense voucher's reference-design
  // reskin, which wants the label itself as a colored pill badge and a
  // camera icon (plus a second helper line) on the empty-state button —
  // opt-in rather than forked, so one component still backs every call site.
  pillLabel?: boolean
  icon?: 'paperclip' | 'camera' | 'upload'
  helperText?: string
  // Dec 30 fix order F5/B2: callers used to bake "(optional)" into the
  // label string itself; this renders a small secondary tag instead so
  // the translated label text can stay just the field's name.
  optional?: boolean
}

const MAX_SIZE = 10 * 1024 * 1024
const ACCEPTED = ['image/jpeg', 'image/png', 'image/webp', 'application/pdf']

// A receipt photo or scanned document attached to a bill or purchase — unlike
// ImageUpload (gallery/news content), this also accepts PDFs and lives in its
// own "attachments" bucket, kept separate from public site image content.
export function FileAttachment({ onUpload, currentUrl, label = 'Attachment', pillLabel, icon = 'paperclip', helperText, optional }: FileAttachmentProps) {
  const { t } = useLocale()
  const [uploading, setUploading] = useState(false)
  const [fileUrl, setFileUrl] = useState<string | null>(currentUrl ?? null)
  const [fileName, setFileName] = useState<string | null>(currentUrl ? currentUrl.split('/').pop() ?? null : null)
  const inputRef = useRef<HTMLInputElement>(null)
  const supabase = createClient()

  const isImage = (url: string) => /\.(jpe?g|png|webp|gif)$/i.test(url)

  const handleFile = async (file: File) => {
    if (!ACCEPTED.includes(file.type)) {
      toast.error('Invalid file type. Use JPG, PNG, WebP, or PDF.')
      return
    }
    if (file.size > MAX_SIZE) {
      toast.error('File too large. Maximum 10MB.')
      return
    }
    setUploading(true)
    const path = `${Date.now()}_${file.name.replace(/\s+/g, '_')}`
    const { data, error } = await supabase.storage.from('attachments').upload(path, file)
    if (error) {
      toast.error(`Upload failed: ${error.message}`)
      setUploading(false)
      return
    }
    const { data: urlData } = supabase.storage.from('attachments').getPublicUrl(data.path)
    onUpload(urlData.publicUrl)
    setFileUrl(urlData.publicUrl)
    setFileName(file.name)
    setUploading(false)
    toast.success('Attachment uploaded')
  }

  const onInputChange = (e: React.ChangeEvent<HTMLInputElement>) => {
    const file = e.target.files?.[0]
    if (file) handleFile(file)
  }

  const clear = () => {
    setFileUrl(null)
    setFileName(null)
    onUpload('')
    if (inputRef.current) inputRef.current.value = ''
  }

  const EmptyIcon = icon === 'camera' ? Camera : icon === 'upload' ? UploadCloud : Paperclip

  return (
    <div>
      {pillLabel ? (
        <div className="flex justify-center mb-2">
          <span className="inline-flex items-center gap-2 bg-dp-tertiary-container/70 text-dp-primary rounded-full px-4 py-2 font-sans text-[12px] font-bold">
            <Paperclip size={14} /> {label}{optional && <span className="t-help ms-1">{t('action.optional')}</span>}
          </span>
        </div>
      ) : (
        <label className="block font-sans text-[13px] font-semibold text-dp-on-surface-variant mb-1.5">{label}{optional && <span className="t-help ms-1">{t('action.optional')}</span>}</label>
      )}
      {fileUrl ? (
        <div className="flex items-center gap-2 px-3 py-2.5 border border-dp-outline-variant rounded-lg bg-dp-surface-container-low/40">
          {isImage(fileUrl) ? (
            <Image src={fileUrl} alt="Attachment" width={36} height={36} className="w-9 h-9 rounded object-cover shrink-0" />
          ) : (
            <FileText size={20} className="text-dp-on-surface-variant shrink-0" />
          )}
          <a href={fileUrl} target="_blank" rel="noopener noreferrer" className="flex-1 min-w-0 font-sans text-[13.5px] text-dp-secondary hover:underline truncate">
            {fileName ?? 'View attachment'}
          </a>
          {uploading && <Loader2 size={16} className="animate-spin text-dp-on-surface-variant shrink-0" />}
          <button type="button" onClick={clear} className="p-1 text-dp-on-surface-variant hover:text-dp-error cursor-pointer shrink-0"><X size={15} /></button>
        </div>
      ) : (
        <button
          type="button"
          onClick={() => inputRef.current?.click()}
          disabled={uploading}
          className={`w-full flex flex-col items-center justify-center gap-1 px-3 border-2 border-dashed border-dp-outline-variant rounded-lg font-sans text-dp-on-surface-variant hover:border-dp-secondary hover:bg-dp-surface-container-low transition-all cursor-pointer disabled:opacity-50 ${helperText ? 'py-4' : 'py-2.5'}`}
        >
          <span className="flex items-center gap-2 text-[13.5px]">
            {uploading ? <Loader2 size={16} className="animate-spin" /> : <EmptyIcon size={15} />}
            {uploading ? 'Uploading...' : (helperText ?? 'Attach receipt / photo / PDF')}
          </span>
        </button>
      )}
      <input ref={inputRef} type="file" accept={ACCEPTED.join(',')} onChange={onInputChange} className="hidden" />
    </div>
  )
}
