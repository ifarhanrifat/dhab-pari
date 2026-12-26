'use client'

import { useRef, useState } from 'react'
import { Camera, Star, Trash2, Upload } from 'lucide-react'
import { toast } from 'sonner'
import { createClient } from '@/lib/supabase/client'
import { useLocale } from '@/lib/i18n/LocaleProvider'

export interface BusPhoto { id: string; label: string; url: string; is_cover: boolean }

const LABELS = ['front', 'side', 'back', 'inside', 'seats', 'other'] as const
const MAX_SIZE = 5 * 1024 * 1024
const ACCEPTED = ['image/jpeg', 'image/png', 'image/webp']

export function BusPhotoManager({ vehicleId, photos, canEdit, onChange }: {
  vehicleId: string; photos: BusPhoto[]; canEdit: boolean; onChange: (photos: BusPhoto[]) => void
}) {
  const { t } = useLocale()
  const supabase = createClient()
  const [uploadingLabel, setUploadingLabel] = useState<string | null>(null)
  const inputRefs = useRef<Record<string, HTMLInputElement | null>>({})

  const byLabel = new Map(photos.map((p) => [p.label, p]))

  const refresh = async () => {
    const { data } = await supabase.rpc('vehicle_photos_list', { p_vehicle_id: vehicleId })
    onChange((data as BusPhoto[]) ?? [])
  }

  const handleUpload = async (label: string, file: File) => {
    if (!ACCEPTED.includes(file.type)) { toast.error('Only JPG, PNG or WebP images are allowed.'); return }
    if (file.size > MAX_SIZE) { toast.error('Image must be under 5MB.'); return }

    setUploadingLabel(label)
    try {
      const ext = file.name.split('.').pop() ?? 'jpg'
      const path = `vehicle-photos/${vehicleId}/${label}-${Date.now()}.${ext}`
      const { error: upErr } = await supabase.storage.from('images').upload(path, file, { upsert: true })
      if (upErr) { toast.error(upErr.message); return }
      const { data: pub } = supabase.storage.from('images').getPublicUrl(path)
      const { error: rpcErr } = await supabase.rpc('add_vehicle_photo', { p_vehicle_id: vehicleId, p_storage_path: pub.publicUrl, p_label: label })
      if (rpcErr) { toast.error(rpcErr.message); return }
      await refresh()
    } finally {
      setUploadingLabel(null)
    }
  }

  const handleRemove = async (photoId: string) => {
    const { error } = await supabase.rpc('remove_vehicle_photo', { p_photo_id: photoId })
    if (error) { toast.error(error.message); return }
    await refresh()
  }

  const handleSetCover = async (photoId: string) => {
    const { error } = await supabase.rpc('set_vehicle_cover_photo', { p_photo_id: photoId })
    if (error) { toast.error(error.message); return }
    await refresh()
  }

  if (!canEdit) {
    if (photos.length === 0) {
      return (
        <div className="bg-dp-surface-container-low border border-dp-outline-variant rounded-xl p-6 flex flex-col items-center justify-center gap-1.5 text-center">
          <Camera size={22} className="text-dp-on-surface-variant/50" />
          <p className="font-sans text-[12.5px] text-dp-on-surface-variant">{t('bd.noPhotosRider')}</p>
        </div>
      )
    }
    return (
      <div className="grid grid-cols-3 gap-2">
        {photos.map((p) => (
          <div key={p.id} className="relative aspect-square">
            <img src={p.url} alt={t('bd.photoLabel.' + p.label)} className="w-full h-full object-cover rounded-lg border border-dp-outline-variant" />
            {p.is_cover && <span className="absolute top-1 left-1 px-1.5 py-0.5 rounded-full bg-black/55 text-white font-sans text-[9px] font-bold">{t('bd.coverBadge')}</span>}
          </div>
        ))}
      </div>
    )
  }

  return (
    <div className="grid grid-cols-2 sm:grid-cols-3 gap-2.5">
      {LABELS.map((label) => {
        const photo = byLabel.get(label)
        const busy = uploadingLabel === label
        return (
          <div key={label} className="flex flex-col gap-1">
            <div className="relative aspect-square rounded-lg border border-dp-outline-variant overflow-hidden bg-dp-surface-container-low">
              {photo ? (
                <img src={photo.url} alt={t('bd.photoLabel.' + label)} className="w-full h-full object-cover" />
              ) : (
                <div className="w-full h-full flex items-center justify-center"><Camera size={18} className="text-dp-on-surface-variant/40" /></div>
              )}
              {photo?.is_cover && <span className="absolute top-1 left-1 px-1.5 py-0.5 rounded-full bg-black/55 text-white font-sans text-[9px] font-bold">{t('bd.coverBadge')}</span>}
              {busy && <div className="absolute inset-0 bg-white/70 flex items-center justify-center font-sans text-[11px] text-dp-on-surface-variant">{t('bd.uploadingPhoto')}</div>}
            </div>
            <p className="font-sans text-[11px] font-semibold text-dp-on-surface-variant text-center">{t('bd.photoLabel.' + label)}</p>
            <input
              ref={(el) => { inputRefs.current[label] = el }}
              type="file" accept="image/jpeg,image/png,image/webp" className="hidden"
              onChange={(e) => { const f = e.target.files?.[0]; if (f) handleUpload(label, f); e.target.value = '' }}
            />
            <div className="flex items-center justify-center gap-1.5">
              <button type="button" onClick={() => inputRefs.current[label]?.click()} disabled={busy}
                className="flex items-center gap-1 px-2 py-1 rounded-md bg-dp-secondary-container/50 text-dp-secondary font-sans text-[10.5px] font-semibold">
                <Upload size={11} /> {photo ? t('bd.replacePhotoBtn') : t('bd.addPhotoBtn')}
              </button>
              {photo && !photo.is_cover && (
                <button type="button" onClick={() => handleSetCover(photo.id)} title={t('bd.setCoverBtn')}
                  className="flex items-center justify-center w-6 h-6 rounded-md bg-dp-surface-container-low text-dp-on-surface-variant"><Star size={11} /></button>
              )}
              {photo && (
                <button type="button" onClick={() => handleRemove(photo.id)} title={t('bd.removePhotoBtn')}
                  className="flex items-center justify-center w-6 h-6 rounded-md bg-[#FEF2F2] text-[#b91c1c]"><Trash2 size={11} /></button>
              )}
            </div>
          </div>
        )
      })}
    </div>
  )
}
