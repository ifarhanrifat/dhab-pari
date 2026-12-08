'use client'
import { useEffect, useState } from 'react'
import { createClient } from '@/lib/supabase/client'
import { PlusCircle, X, Trash2, Image as ImageIcon, ArrowLeft, Clock, CheckCircle2, XCircle, Pencil } from 'lucide-react'
import { toast } from 'sonner'
import { friendlyError } from '@/lib/errors'
import { ImageUpload } from '@/components/admin/ImageUpload'
import { MultiImageUpload } from '@/components/admin/MultiImageUpload'
import { BeltTextField } from '@/components/admin/BeltTextField'
import { BulkActionsBar } from '@/components/admin/BulkActionsBar'
import { ConfirmDialog } from '@/components/admin/ConfirmDialog'
import { useLocale } from '@/lib/i18n/LocaleProvider'

interface Album { id: string; title: string; title_ur: string | null; category: string | null; display_order: number; moderation_status: string; is_published: boolean }
interface Item { id: string; album_id: string; url: string; caption: string | null; display_order: number }
const albumCategories = ['projects', 'sports', 'kids', 'events', 'weddings', 'interviews']

export default function AdminGalleryPage() {
  const { t, isUrdu } = useLocale()
  const [albums, setAlbums] = useState<Album[]>([])
  const [items, setItems] = useState<Item[]>([])
  const [loading, setLoading] = useState(true)
  const [selectedAlbum, setSelectedAlbum] = useState<string | null>(null)
  const [showAlbumForm, setShowAlbumForm] = useState(false)
  const [showItemForm, setShowItemForm] = useState(false)
  const [albumForm, setAlbumForm] = useState({ title: '', title_ur: '', category: 'events', beltText: '' })
  const [itemForm, setItemForm] = useState<{ url: string; caption: string; _multiUrls?: string[] }>({ url: '', caption: '' })
  const [selectedItems, setSelectedItems] = useState<Set<string>>(new Set())
  const [confirmDeleteItems, setConfirmDeleteItems] = useState(false)
  const [busyId, setBusyId] = useState<string | null>(null)
  const supabase = createClient()
  const pendingAlbums = albums.filter((a) => a.moderation_status === 'pending')
  const visibleAlbums = albums.filter((a) => a.moderation_status !== 'pending')

  const loadAlbums = async () => { const { data } = await supabase.from('gallery_albums').select('*').order('display_order'); setAlbums(data ?? []); setLoading(false) }
  const loadItems = async (albumId: string) => { const { data } = await supabase.from('gallery_items').select('*').eq('album_id', albumId).order('display_order'); setItems(data ?? []) }
  useEffect(() => { loadAlbums() }, [])

  const openAlbum = (id: string) => { setSelectedAlbum(id); setSelectedItems(new Set()); loadItems(id) }

  const toggleSelectItem = (id: string) => {
    setSelectedItems((prev) => {
      const next = new Set(prev)
      if (next.has(id)) next.delete(id)
      else next.add(id)
      return next
    })
  }

  const toggleSelectAllItems = () => {
    if (selectedItems.size === items.length) setSelectedItems(new Set())
    else setSelectedItems(new Set(items.map((i) => i.id)))
  }

  const bulkDeleteItems = async () => {
    if (!selectedAlbum) return
    const ids = Array.from(selectedItems)
    const { error } = await supabase.from('gallery_items').delete().in('id', ids)
    if (error) { toast.error(t('gl.failedDeleteItems')); return }
    toast.success(`${ids.length} ${t('gl.itemsDeletedSuffix')}`)
    setSelectedItems(new Set())
    setConfirmDeleteItems(false)
    loadItems(selectedAlbum)
  }

  const saveAlbum = async () => {
    if (!albumForm.title.trim()) { toast.error(t('gl.titleRequired')); return }
    const { beltText, ...rest } = albumForm
    const { data, error } = await supabase.from('gallery_albums').insert(rest).select('id').single()
    if (error) { toast.error(friendlyError(error)); return }
    if (beltText.trim()) {
      const { error: beltError } = await supabase.rpc('post_to_news_belt', { p_content_type: 'gallery', p_content_id: data.id, p_text_ur: beltText.trim() })
      if (beltError) toast.error(friendlyError(beltError))
    }
    toast.success(t('gl.albumCreated')); setShowAlbumForm(false); setAlbumForm({ title: '', title_ur: '', category: 'events', beltText: '' }); loadAlbums()
  }

  const deleteAlbum = async (id: string) => { if (!confirm(t('gl.confirmDeleteAlbum'))) return; await supabase.from('gallery_albums').delete().eq('id', id); toast.success(t('gl.deleted')); loadAlbums() }
  const reviewAlbum = async (id: string, approve: boolean) => {
    setBusyId(id)
    const { error } = await supabase.rpc('approve_gallery_album', { p_id: id, p_approve: approve })
    setBusyId(null)
    if (error) { toast.error(friendlyError(error)); return }
    toast.success(approve ? t('pa.approve') : t('pa.reject'))
    loadAlbums()
  }

  const addItem = async () => {
    if (!itemForm.url.trim() || !selectedAlbum) { toast.error(t('gl.urlRequired')); return }
    const { error } = await supabase.from('gallery_items').insert({ album_id: selectedAlbum, url: itemForm.url, caption: itemForm.caption || null, display_order: items.length })
    if (error) { toast.error(friendlyError(error)); return }
    toast.success(t('gl.itemAdded')); setShowItemForm(false); setItemForm({ url: '', caption: '' }); loadItems(selectedAlbum)
  }

  const addMultiItems = async () => {
    const urls = itemForm._multiUrls ?? (itemForm.url ? [itemForm.url] : [])
    if (urls.length === 0 || !selectedAlbum) { toast.error(t('gl.uploadAtLeastOne')); return }
    const inserts = urls.map((url, i) => ({ album_id: selectedAlbum, url, caption: itemForm.caption || null, display_order: items.length + i }))
    const { error } = await supabase.from('gallery_items').insert(inserts)
    if (error) { toast.error(friendlyError(error)); return }
    toast.success(`${urls.length} ${t('gl.photosAddedSuffix')}`); setShowItemForm(false); setItemForm({ url: '', caption: '' }); loadItems(selectedAlbum)
  }

  const deleteItem = async (id: string) => { if (!selectedAlbum) return; await supabase.from('gallery_items').delete().eq('id', id); toast.success(t('gl.removed')); loadItems(selectedAlbum) }

  const selectedAlbumData = albums.find((a) => a.id === selectedAlbum)

  return (
    <div dir={isUrdu ? 'rtl' : 'ltr'}>
      {!selectedAlbum ? (
        <>
          <div className="flex items-center justify-between gap-3 flex-wrap mb-6">
            <h1 className="font-heading text-[14px] font-bold text-dp-primary">{t('z.galleryAlbums')}</h1>
            <button onClick={() => setShowAlbumForm(true)} className="flex items-center gap-2 px-4 py-2 bg-dp-secondary text-white rounded-lg font-sans text-[11px] font-semibold cursor-pointer hover:bg-dp-primary transition-all"><PlusCircle size={16} /> {t('z.newAlbum')}</button>
          </div>
          {!loading && pendingAlbums.length > 0 && (
            <div className="mb-6">
              <h2 className="font-sans text-[13px] font-bold text-amber-700 uppercase tracking-wide mb-2 flex items-center gap-1.5"><Clock size={14} /> {t('ts.pendingReview')} ({pendingAlbums.length})</h2>
              <div className="space-y-2.5">
                {pendingAlbums.map((a) => (
                  <div key={a.id} className="bg-amber-50 border border-amber-200 rounded-lg p-4 flex items-center justify-between gap-3">
                    <h3 className="font-sans text-[14px] font-bold text-dp-on-surface truncate">{a.title}</h3>
                    <div className="flex items-center gap-2 shrink-0">
                      <button onClick={() => reviewAlbum(a.id, true)} disabled={busyId === a.id} className="flex items-center gap-1 text-[11px] font-sans font-bold text-emerald-700 hover:underline cursor-pointer disabled:opacity-50"><CheckCircle2 size={13} /> {t('pa.approve')}</button>
                      <button onClick={() => reviewAlbum(a.id, false)} disabled={busyId === a.id} className="flex items-center gap-1 text-[11px] font-sans font-bold text-dp-error hover:underline cursor-pointer disabled:opacity-50"><XCircle size={13} /> {t('pa.reject')}</button>
                    </div>
                  </div>
                ))}
              </div>
            </div>
          )}
          <div className="grid grid-cols-1 md:grid-cols-3 gap-6">
            {loading && [1,2,3].map((i) => <div key={i} className="aspect-[4/3] bg-dp-surface-container rounded-lg animate-pulse" />)}
            {!loading && visibleAlbums.map((a) => (
              <div key={a.id} className="bg-white border border-dp-outline-variant rounded-lg overflow-hidden hover:border-dp-secondary transition-all group">
                <button onClick={() => openAlbum(a.id)} className="w-full aspect-[4/3] bg-gradient-to-br from-dp-primary-container to-dp-tertiary-container flex items-center justify-center cursor-pointer">
                  <ImageIcon size={36} className="text-white/40" />
                </button>
                <div className="p-4 flex items-center justify-between">
                  <div>
                    <h3 className="font-sans text-[14px] font-bold text-dp-on-surface">{a.title}</h3>
                    <span className="text-[12px] font-sans text-dp-on-surface-variant">{a.category}</span>
                    {a.moderation_status === 'rejected' && <span className="ms-2 text-[10px] font-bold font-sans text-dp-error bg-dp-error/10 rounded-full px-2 py-0.5">{t('sb.statusRejected')}</span>}
                  </div>
                  <button onClick={() => deleteAlbum(a.id)} className="p-1 text-dp-error hover:bg-dp-error/10 rounded cursor-pointer"><Trash2 size={14} /></button>
                </div>
              </div>
            ))}
          </div>
        </>
      ) : (
        <>
          <div className="flex items-center gap-4 mb-6">
            <button onClick={() => { setSelectedAlbum(null); setItems([]) }} className="flex items-center gap-2 text-dp-secondary font-sans text-[11px] font-semibold hover:underline cursor-pointer"><ArrowLeft size={16} className={isUrdu ? 'rotate-180' : ''} /> {t('z.albums')}</button>
            <h1 className="font-heading text-[14px] font-bold text-dp-primary">{selectedAlbumData?.title}</h1>
            <button onClick={() => setShowItemForm(true)} className="ms-auto flex items-center gap-2 px-4 py-2 bg-dp-secondary text-white rounded-lg font-sans text-[11px] font-semibold cursor-pointer hover:bg-dp-primary transition-all"><PlusCircle size={16} /> {t('z.addPhoto')}</button>
          </div>
          <BulkActionsBar
            count={selectedItems.size}
            onClear={() => setSelectedItems(new Set())}
            actions={[
              { label: t('gl.deleteSelected'), onClick: () => setConfirmDeleteItems(true), variant: 'danger' },
            ]}
          />

          {items.length > 0 && (
            <label className="flex items-center gap-2 mb-3 cursor-pointer w-fit">
              <input type="checkbox" checked={selectedItems.size === items.length} onChange={toggleSelectAllItems} className="accent-dp-secondary cursor-pointer" />
              <span className="font-sans text-[14px] text-dp-on-surface-variant">{t('g.selectAll')}</span>
            </label>
          )}

          <div className="grid grid-cols-2 md:grid-cols-4 gap-4">
            {items.map((item) => (
              <div key={item.id} className={`bg-white border rounded-lg overflow-hidden group relative ${selectedItems.has(item.id) ? 'border-dp-secondary ring-2 ring-dp-secondary/20' : 'border-dp-outline-variant'}`}>
                <input
                  type="checkbox"
                  checked={selectedItems.has(item.id)}
                  onChange={() => toggleSelectItem(item.id)}
                  className="absolute top-2 left-2 z-10 accent-dp-secondary cursor-pointer w-4 h-4"
                />
                <div className="aspect-square bg-gradient-to-br from-dp-surface-container-high to-dp-surface-container flex items-center justify-center"><ImageIcon size={24} className="text-dp-on-surface-variant/30" /></div>
                {item.caption && <p className="p-2 text-[12px] font-sans text-dp-on-surface-variant">{item.caption}</p>}
                <button onClick={() => deleteItem(item.id)} className="absolute top-2 right-2 bg-black/50 text-white p-1 rounded opacity-0 group-hover:opacity-100 transition-opacity cursor-pointer"><Trash2 size={14} /></button>
              </div>
            ))}
            {items.length === 0 && <div className="col-span-4 text-center py-12 text-dp-on-surface-variant font-sans">{t('z.noItemsAddPhotos')}</div>}
          </div>

          <ConfirmDialog
            open={confirmDeleteItems}
            title={t('gl.deletePhotosTitle')}
            message={t('gl.deletePhotosMessage').replace('{n}', String(selectedItems.size))}
            onConfirm={bulkDeleteItems}
            onCancel={() => setConfirmDeleteItems(false)}
          />
        </>
      )}

      {showAlbumForm && (
        <div className="fixed inset-0 bg-black/50 z-[100] flex items-center justify-center p-4" onClick={() => setShowAlbumForm(false)}>
          <div className="bg-white rounded-lg p-6 w-full max-w-lg shadow-xl" onClick={(e) => e.stopPropagation()}>
            <div className="flex items-center justify-between mb-6"><h2 className="font-heading text-[14px] font-bold text-dp-primary">{t('z.newAlbum')}</h2><button onClick={() => setShowAlbumForm(false)} className="cursor-pointer"><X size={20} /></button></div>
            <div className="space-y-4">
              <div><label className="block font-sans text-[14px] font-semibold tracking-[0.05em] text-dp-on-surface-variant mb-2">{t('z.title')}</label><input value={albumForm.title} onChange={(e) => setAlbumForm({ ...albumForm, title: e.target.value })} className="input-field" /></div>
              <div><label className="block font-sans text-[14px] font-semibold tracking-[0.05em] text-dp-on-surface-variant mb-2">{t('a.titleUr')}</label><input value={albumForm.title_ur} onChange={(e) => setAlbumForm({ ...albumForm, title_ur: e.target.value })} className="input-field" style={{ fontFamily: 'var(--font-urdu-ui)', direction: 'rtl' }} /></div>
              <div><label className="block font-sans text-[14px] font-semibold tracking-[0.05em] text-dp-on-surface-variant mb-2">{t('w.category')}</label><select value={albumForm.category} onChange={(e) => setAlbumForm({ ...albumForm, category: e.target.value })} className="input-field">{albumCategories.map((c) => <option key={c} value={c}>{c}</option>)}</select></div>
              <BeltTextField value={albumForm.beltText} onChange={(v) => setAlbumForm({ ...albumForm, beltText: v })} />
              <button onClick={saveAlbum} className="w-full bg-dp-secondary text-white py-3 rounded-lg font-sans text-[11px] font-semibold cursor-pointer hover:bg-dp-primary transition-all">{t('z.createAlbum')}</button>
            </div>
          </div>
        </div>
      )}

      {showItemForm && (
        <div className="fixed inset-0 bg-black/50 z-[100] flex items-center justify-center p-4" onClick={() => setShowItemForm(false)}>
          <div className="bg-white rounded-lg p-6 w-full max-w-lg" onClick={(e) => e.stopPropagation()}>
            <div className="flex items-center justify-between mb-6"><h2 className="font-heading text-[14px] font-bold text-dp-primary">{t('z.addPhoto')}</h2><button onClick={() => setShowItemForm(false)} className="cursor-pointer"><X size={20} /></button></div>
            <div className="space-y-4">
              <MultiImageUpload bucket="images" currentUrls={[]} onUpload={(urls) => setItemForm({ ...itemForm, url: urls[urls.length - 1] ?? '', _multiUrls: urls })} label={t('gl.photosSelectMultiple')} max={20} />
              <div><label className="block font-sans text-[14px] font-semibold tracking-[0.05em] text-dp-on-surface-variant mb-2">{t('z.captionAll')}</label><input value={itemForm.caption} onChange={(e) => setItemForm({ ...itemForm, caption: e.target.value })} className="input-field" /></div>
              <button onClick={addMultiItems} className="w-full bg-dp-secondary text-white py-3 rounded-lg font-sans text-[11px] font-semibold cursor-pointer hover:bg-dp-primary transition-all">{t('z.addPhotos')}</button>
            </div>
          </div>
        </div>
      )}
    </div>
  )
}
