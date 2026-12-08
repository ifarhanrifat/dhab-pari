'use client'

// Shared by /admin/news, /admin/poetry and /admin/blog — all three write the
// same news_posts table (migration 181: "Editorial and Poetry are articles",
// migration 303 folds Blog into that same idea) and only really differ in
// which category they're scoped to and who may write it. RLS is what
// actually enforces that scoping (current_admin_can_publish_category(),
// migration 303) — fixedCategory/excludeCategoryKeys here are just the UI
// staying out of the way of a form nobody could successfully submit anyway.

import { useEffect, useState } from 'react'
import { createClient } from '@/lib/supabase/client'
import { PlusCircle, X, Pencil, Trash2, Eye, EyeOff, Star, Clock, CheckCircle2, XCircle } from 'lucide-react'
import { toast } from 'sonner'
import { friendlyError } from '@/lib/errors'
import { ImageUpload } from '@/components/admin/ImageUpload'
import { BeltTextField } from '@/components/admin/BeltTextField'
import { BulkActionsBar } from '@/components/admin/BulkActionsBar'
import { ConfirmDialog } from '@/components/admin/ConfirmDialog'
import { useLocale } from '@/lib/i18n/LocaleProvider'
import { LoadingDots } from '@/components/shared/LoadingDots'

interface Post { id: string; title: string; title_ur: string | null; content: string; content_ur: string | null; category: string | null; cover_image_url: string | null; author: string; is_published: boolean; is_featured: boolean; views: number; published_at: string | null; moderation_status: string; submitted_by_portal_user_id: string | null }
interface PostCategory { key: string; label_en: string; label_ur: string; icon: string | null }

interface PostsManagerProps {
  titleKey: string
  newPostKey: string
  /** Fixed for /admin/poetry and /admin/blog — the category field never shows. */
  fixedCategory?: string
  /** Hidden from the picker on /admin/news — Poetry/Blog have their own pages/permission now. */
  excludeCategoryKeys?: string[]
}

export function PostsManager({ titleKey, newPostKey, fixedCategory, excludeCategoryKeys = [] }: PostsManagerProps) {
  const { t, isUrdu } = useLocale()
  const empty = { title: '', title_ur: '', content: '', content_ur: '', category: fixedCategory ?? 'announcement', author: 'Committee', is_published: false, is_featured: false, cover_image_url: '', beltText: '' }
  const [posts, setPosts] = useState<Post[]>([])
  const [categories, setCategories] = useState<PostCategory[]>([])
  const [loading, setLoading] = useState(true)
  const [showForm, setShowForm] = useState(false)
  const [editing, setEditing] = useState<string | null>(null)
  const [form, setForm] = useState(empty)
  const [selected, setSelected] = useState<Set<string>>(new Set())
  const [confirmDelete, setConfirmDelete] = useState(false)
  const [busyId, setBusyId] = useState<string | null>(null)
  const supabase = createClient()

  const load = async () => {
    const [{ data }, { data: cats }] = await Promise.all([
      fixedCategory
        ? supabase.from('news_posts').select('*').eq('category', fixedCategory).order('created_at', { ascending: false })
        : supabase.from('news_posts').select('*').order('created_at', { ascending: false }),
      supabase.from('post_categories').select('key, label_en, label_ur, icon').eq('is_active', true).order('display_order'),
    ])
    // A News-scoped page still only shows News rows even if a stray row from
    // before Poetry/Blog had their own pages carries one of those categories.
    setPosts(fixedCategory ? (data ?? []) : (data ?? []).filter((p) => !excludeCategoryKeys.includes(p.category ?? '')))
    setCategories((cats ?? []).filter((c) => !excludeCategoryKeys.includes(c.key)))
    setLoading(false)
  }
  useEffect(() => { load() }, []) // eslint-disable-line react-hooks/exhaustive-deps

  const toggleSelect = (id: string) => {
    setSelected((prev) => {
      const next = new Set(prev)
      if (next.has(id)) next.delete(id)
      else next.add(id)
      return next
    })
  }

  const toggleSelectAll = () => {
    const selectable = posts.filter((p) => p.moderation_status !== 'pending' || p.submitted_by_portal_user_id)
    if (selected.size === selectable.length) setSelected(new Set())
    else setSelected(new Set(selectable.map((p) => p.id)))
  }

  const bulkPublish = async (publish: boolean) => {
    const ids = Array.from(selected)
    const { error } = await supabase.from('news_posts').update({ is_published: publish, published_at: publish ? new Date().toISOString() : null }).in('id', ids)
    if (error) { toast.error(t('nw.failedUpdate')); return }
    toast.success(`${ids.length} ${publish ? t('nw.published') : t('nw.unpublished')}`)
    setSelected(new Set())
    load()
  }

  const bulkDelete = async () => {
    const ids = Array.from(selected)
    const { error } = await supabase.from('news_posts').delete().in('id', ids)
    if (error) { toast.error(t('nw.failedDelete')); return }
    toast.success(`${ids.length} ${t('nw.postsDeletedSuffix')}`)
    setSelected(new Set())
    setConfirmDelete(false)
    load()
  }

  // Poetry is Urdu-only (no English version at all) — the Urdu fields are
  // what's required and shown; on save they're mirrored into the plain
  // title/content columns too (still NOT NULL in the schema, shared with
  // News/Blog) so every other place that reads .title/.content raw — the
  // public listing, the detail page, RSS if it's ever added — just works
  // without needing its own poetry-aware branch.
  const isPoetry = fixedCategory === 'poetry'
  // Real ask, 2026-10-01: "remove the compulsory english from... blogs" —
  // Blog still shows the English fields (unlike Poetry, which hides them
  // entirely), but English is no longer required: Urdu is, and a blank
  // English field falls back to the Urdu text, same mirroring trick
  // Poetry already relies on for the shared NOT NULL title/content
  // columns.
  const isBlog = fixedCategory === 'blog'

  const save = async () => {
    if (isPoetry || isBlog) {
      if (!form.title_ur.trim() || !form.content_ur.trim()) { toast.error(t('nw.titleContentRequired')); return }
    } else if (!form.title.trim() || !form.content.trim()) { toast.error(t('nw.titleContentRequired')); return }
    const payload = {
      ...form,
      title: isPoetry ? form.title_ur : (form.title.trim() || form.title_ur),
      content: isPoetry ? form.content_ur : (form.content.trim() || form.content_ur),
      published_at: form.is_published ? new Date().toISOString() : null,
    }
    let postId = editing
    if (editing) {
      const { error } = await supabase.from('news_posts').update(payload).eq('id', editing)
      if (error) { toast.error(friendlyError(error)); return }
      toast.success(t('nw.postUpdated'))
    } else {
      const { data, error } = await supabase.from('news_posts').insert(payload).select('id').single()
      if (error) { toast.error(friendlyError(error)); return }
      postId = data.id
      toast.success(t('nw.postCreated'))
    }
    if (postId && form.beltText.trim() && form.is_published) {
      const { error: beltError } = await supabase.rpc('post_to_news_belt', { p_content_type: 'news', p_content_id: postId, p_text_ur: form.beltText.trim() })
      if (beltError) toast.error(friendlyError(beltError))
    }
    setShowForm(false); setEditing(null); setForm(empty); load()
  }

  const togglePublish = async (id: string, current: boolean) => {
    await supabase.from('news_posts').update({ is_published: !current, published_at: !current ? new Date().toISOString() : null }).eq('id', id)
    toast.success(current ? t('nw.unpublished') : t('nw.published'))
    load()
  }

  // Cascades to the post's own linked belt row in one transaction
  // (migration 1003) -- same review(id, approve) pattern talent_showcases
  // already uses.
  const review = async (id: string, approve: boolean) => {
    setBusyId(id)
    const { error } = await supabase.rpc('approve_news_post', { p_id: id, p_approve: approve })
    setBusyId(null)
    if (error) { toast.error(friendlyError(error)); return }
    toast.success(approve ? t('pa.approve') : t('pa.reject'))
    load()
  }

  const edit = (p: Post) => { setForm({ title: p.title, title_ur: p.title_ur ?? '', content: p.content, content_ur: p.content_ur ?? '', category: p.category ?? (fixedCategory ?? 'announcement'), author: p.author, is_published: p.is_published, is_featured: p.is_featured, cover_image_url: p.cover_image_url ?? '', beltText: '' }); setEditing(p.id); setShowForm(true) }
  const remove = async (id: string) => { if (!confirm(t('nw.confirmDeletePost'))) return; await supabase.from('news_posts').delete().eq('id', id); toast.success(t('nw.deletedToast')); load() }

  // Migration 312's DonorBlogSubmissions already runs its own separate
  // pending-review panel above /admin/blog for a donor's own submission
  // (submitted_by_portal_user_id set) -- this one is only for a staff
  // publisher's pending post (migration 1003), so the same row never
  // shows up twice on the same page under two different review flows.
  const pending = posts.filter((p) => p.moderation_status === 'pending' && !p.submitted_by_portal_user_id)
  const visiblePosts = posts.filter((p) => p.moderation_status !== 'pending' || p.submitted_by_portal_user_id)

  return (
    <div dir={isUrdu ? 'rtl' : 'ltr'}>
      <div className="flex items-center justify-between gap-3 flex-wrap mb-6">
        <h1 className="font-heading text-[14px] font-bold text-dp-primary">{t(titleKey)}</h1>
        <button onClick={() => { setForm(empty); setEditing(null); setShowForm(true) }} className="flex items-center gap-2 px-4 py-2 bg-dp-secondary text-white rounded-lg font-sans text-[11px] font-semibold cursor-pointer hover:bg-dp-primary transition-all"><PlusCircle size={16} /> {t(newPostKey)}</button>
      </div>

      <BulkActionsBar
        count={selected.size}
        onClear={() => setSelected(new Set())}
        actions={[
          { label: t('nw.publishSelected'), onClick: () => bulkPublish(true), variant: 'primary' },
          { label: t('nw.unpublishSelected'), onClick: () => bulkPublish(false), variant: 'outline' },
          { label: t('nw.deleteSelected'), onClick: () => setConfirmDelete(true), variant: 'danger' },
        ]}
      />

      {!loading && pending.length > 0 && (
        <div className="mb-6">
          <h2 className="font-sans text-[13px] font-bold text-amber-700 uppercase tracking-wide mb-2 flex items-center gap-1.5"><Clock size={14} /> {t('ts.pendingReview')} ({pending.length})</h2>
          <div className="space-y-2.5">
            {pending.map((p) => (
              <div key={p.id} className="bg-amber-50 border border-amber-200 rounded-lg p-4 flex items-start justify-between gap-3">
                <div className="min-w-0">
                  <h3 className="font-sans text-[14px] font-bold text-dp-on-surface">{p.title}</h3>
                  <p className="font-sans text-[13px] text-dp-on-surface-variant mt-1 truncate">{p.content.slice(0, 120)}</p>
                </div>
                <div className="flex items-center gap-2 shrink-0">
                  <button onClick={() => review(p.id, true)} disabled={busyId === p.id} className="flex items-center gap-1 text-[11px] font-sans font-bold text-emerald-700 hover:underline cursor-pointer disabled:opacity-50"><CheckCircle2 size={13} /> {t('pa.approve')}</button>
                  <button onClick={() => review(p.id, false)} disabled={busyId === p.id} className="flex items-center gap-1 text-[11px] font-sans font-bold text-dp-error hover:underline cursor-pointer disabled:opacity-50"><XCircle size={13} /> {t('pa.reject')}</button>
                  <button onClick={() => edit(p)} className="p-1.5 text-dp-on-surface-variant hover:text-dp-secondary cursor-pointer"><Pencil size={14} /></button>
                </div>
              </div>
            ))}
          </div>
        </div>
      )}

      {!loading && visiblePosts.length > 0 && (
        <label className="flex items-center gap-2 mb-3 cursor-pointer w-fit">
          <input type="checkbox" checked={selected.size === visiblePosts.length} onChange={toggleSelectAll} className="accent-dp-secondary cursor-pointer" />
          <span className="font-sans text-[14px] text-dp-on-surface-variant">{t('g.selectAll')}</span>
        </label>
      )}

      <div className="space-y-4">
        {loading && <div className="text-center py-12 text-dp-on-surface-variant"><LoadingDots /></div>}
        {!loading && visiblePosts.map((p) => (
          <div key={p.id} className={`bg-white border rounded-lg p-5 flex flex-col md:flex-row md:items-center justify-between gap-4 hover:border-dp-secondary transition-all ${selected.has(p.id) ? 'border-dp-secondary bg-dp-secondary-container/10' : 'border-dp-outline-variant'}`}>
            <div className="flex items-start gap-3 flex-1 min-w-0">
              <input type="checkbox" checked={selected.has(p.id)} onChange={() => toggleSelect(p.id)} className="accent-dp-secondary cursor-pointer mt-1.5 shrink-0" />
              <div className="flex-1 min-w-0">
                <div className="flex items-center gap-2 mb-1">
                  {!fixedCategory && <span className="bg-dp-surface-container-high px-2 py-0.5 rounded text-[10px] font-bold uppercase font-sans">{p.category}</span>}
                  {p.moderation_status === 'rejected' ? (
                    <span className="text-dp-error text-[10px] font-bold font-sans bg-dp-error/10 rounded-full px-2 py-0.5">{t('sb.statusRejected')}</span>
                  ) : p.is_published ? <span className="text-dp-secondary text-[10px] font-bold font-sans flex items-center gap-1"><Eye size={12} />{t('g.published')}</span> : <span className="text-dp-on-surface-variant text-[10px] font-bold font-sans flex items-center gap-1"><EyeOff size={12} />{t('y.draft')}</span>}
                  {p.is_featured && <span className="text-amber-600 text-[10px] font-bold font-sans flex items-center gap-1"><Star size={12} fill="currentColor" />{t('y.featured')}</span>}
                </div>
                <h3 className="font-sans text-[18px] font-bold text-dp-on-surface truncate">{p.title}</h3>
                <p className="font-sans text-[14px] text-dp-on-surface-variant truncate">{p.content.slice(0, 80)}...</p>
              </div>
            </div>
            <div className="flex items-center gap-2 shrink-0">
              <button onClick={() => togglePublish(p.id, p.is_published)} className={`px-3 py-1 rounded text-[11px] font-sans font-semibold cursor-pointer transition-all ${p.is_published ? 'border border-dp-outline-variant text-dp-on-surface-variant hover:bg-dp-surface-container' : 'bg-dp-secondary text-white hover:bg-dp-primary'}`}>{p.is_published ? t('nw.unpublishBtn') : t('nw.publishBtn')}</button>
              <button onClick={() => edit(p)} className="p-2 text-dp-primary hover:bg-dp-primary/10 rounded-lg cursor-pointer"><Pencil size={16} /></button>
              <button onClick={() => remove(p.id)} className="p-2 text-dp-error hover:bg-dp-error/10 rounded-lg cursor-pointer"><Trash2 size={16} /></button>
            </div>
          </div>
        ))}
      </div>

      <ConfirmDialog
        open={confirmDelete}
        title={t('nw.deletePostsTitle')}
        message={t('nw.deletePostsMessage').replace('{n}', String(selected.size))}
        onConfirm={bulkDelete}
        onCancel={() => setConfirmDelete(false)}
      />

      {showForm && (
        <div className="fixed inset-0 bg-black/50 z-[100] flex items-center justify-center p-4" onClick={() => setShowForm(false)}>
          <div className="bg-white rounded-lg p-6 w-full max-w-2xl max-h-[90vh] overflow-y-auto shadow-xl" onClick={(e) => e.stopPropagation()}>
            <div className="flex items-center justify-between mb-6"><h2 className="font-heading text-[24px] font-bold text-dp-primary">{editing ? t('nw.editPostTitle') : t(newPostKey)}</h2><button onClick={() => setShowForm(false)} className="cursor-pointer"><X size={20} /></button></div>
            <div className="space-y-4">
              {!isPoetry && (
                <div><label className="block font-sans text-[14px] font-semibold tracking-[0.05em] text-dp-on-surface-variant mb-2">{t('a.titleEn')}{isBlog ? ` (${t('y.optional')})` : ''}</label><input value={form.title} onChange={(e) => setForm({ ...form, title: e.target.value })} className="input-field" /></div>
              )}
              <div><label className="block font-sans text-[14px] font-semibold tracking-[0.05em] text-dp-on-surface-variant mb-2">{isPoetry ? t('y.poemTitle') : t('a.titleUr')}</label><input value={form.title_ur} onChange={(e) => setForm({ ...form, title_ur: e.target.value })} className="input-field" style={{ fontFamily: 'var(--font-urdu-ui)', direction: 'rtl' }} /></div>
              {!isPoetry && (
                <div><label className="block font-sans text-[14px] font-semibold tracking-[0.05em] text-dp-on-surface-variant mb-2">{t('y.contentEn')}{isBlog ? ` (${t('y.optional')})` : ''}</label><textarea value={form.content} onChange={(e) => setForm({ ...form, content: e.target.value })} rows={6} className="input-field resize-none" /></div>
              )}
              <div><label className="block font-sans text-[14px] font-semibold tracking-[0.05em] text-dp-on-surface-variant mb-2">{isPoetry ? t('y.poemContent') : t('y.contentUr')}</label><textarea value={form.content_ur} onChange={(e) => setForm({ ...form, content_ur: e.target.value })} rows={4} className="input-field resize-none" style={{ fontFamily: 'var(--font-urdu-ui)', direction: 'rtl' }} /></div>
              <ImageUpload bucket="images" currentUrl={form.cover_image_url} onUpload={(url) => setForm({ ...form, cover_image_url: url })} label={t('nw.coverImage')} />
              <div className="grid grid-cols-2 gap-4">
                {!fixedCategory && (
                  <div><label className="block font-sans text-[14px] font-semibold tracking-[0.05em] text-dp-on-surface-variant mb-2">{t('w.category')}</label><select value={form.category} onChange={(e) => setForm({ ...form, category: e.target.value })} className="input-field">{categories.map((c) => <option key={c.key} value={c.key}>{c.icon ? `${c.icon} ` : ''}{c.label_en} — {c.label_ur}</option>)}</select></div>
                )}
                <div><label className="block font-sans text-[14px] font-semibold tracking-[0.05em] text-dp-on-surface-variant mb-2">{t('y.author')}</label><input value={form.author} onChange={(e) => setForm({ ...form, author: e.target.value })} className="input-field" /></div>
              </div>
              <div className="flex items-center gap-6">
                <label className="flex items-center gap-2 cursor-pointer"><input type="checkbox" checked={form.is_published} onChange={(e) => setForm({ ...form, is_published: e.target.checked })} className="accent-dp-secondary" /><span className="font-sans text-[14px]">{t('y.publishNow')}</span></label>
                <label className="flex items-center gap-2 cursor-pointer" title={t('y.featuredHint')}><input type="checkbox" checked={form.is_featured} onChange={(e) => setForm({ ...form, is_featured: e.target.checked })} className="accent-amber-500" /><span className="font-sans text-[14px] flex items-center gap-1"><Star size={14} className="text-amber-600" />{t('y.featured')}</span></label>
              </div>
              <BeltTextField value={form.beltText} onChange={(v) => setForm({ ...form, beltText: v })} />
              <button onClick={save} className="w-full bg-dp-secondary text-white py-3 rounded-lg font-sans text-[11px] font-semibold cursor-pointer hover:bg-dp-primary transition-all">{editing ? t('nw.updatePostBtn') : t('nw.createPostBtn')}</button>
            </div>
          </div>
        </div>
      )}
    </div>
  )
}
