'use client'

import { useEffect, useState, useMemo } from 'react'
import { createPortal } from 'react-dom'
import { useRouter } from 'next/navigation'
import { createClient } from '@/lib/supabase/client'
import { PlusCircle, X, Pencil, Save, Droplets, Heart, Store, Search, MoreVertical, ChevronDown, ChevronUp, SlidersHorizontal, Eye, Power } from 'lucide-react'
import { toast } from 'sonner'
import { friendlyError } from '@/lib/errors'
import { useSystemAccess } from '@/hooks/useSystemAccess'
import { useLocale } from '@/lib/i18n/LocaleProvider'

interface Account {
  id: string
  code: string
  name: string
  name_ur: string | null
  type: string
  system: string
  description: string | null
  opening_balance: number
  is_active: boolean
  consumer_id: string | null
  donor_key: string | null
  parent_account_id: string | null
  // Donor profile columns (migration 502) -- these were only ever writable
  // from AddDonorModal at creation time. This edit form never picked them
  // up, so there was no way to fix a donor's phone/WhatsApp/country after
  // the fact once they had an account.
  phone: string | null
  whatsapp_number: string | null
  donor_type: string | null
  donor_location: string | null
  father_husband_name: string | null
}

interface AccountHeader {
  id: string
  system: string
  code: string
  label: string
  label_ur: string | null
  code_prefix: string
  display_order: number
  is_system: boolean
}

interface ConsumerInfo {
  consumer_id: string
  mobile: string
  address: string | null
  connections: number
  monthly_rate: number
  status: string
}

type SystemTab = 'water_supply' | 'donors_projects' | 'marketplace'
type Lang = 'en' | 'ur'

const emptyAccount = {
  name: '',
  name_ur: '',
  headerId: '',
  system: 'water_supply' as SystemTab,
  description: '',
  opening_balance: 0,
  is_active: true,
  phone: '',
  whatsapp_number: '',
  father_husband_name: '',
  donor_type: 'villager',
  donor_location: '',
}

const emptyHeaderForm = { label: '', label_ur: '', code: '', code_prefix: '' }

function fmtAmount(n: number) {
  return Number(n).toLocaleString(undefined, { minimumFractionDigits: 0, maximumFractionDigits: 2 })
}

export default function AccountsPage() {
  const { t, locale, isUrdu } = useLocale()
  const router = useRouter()
  const [accounts, setAccounts] = useState<Account[]>([])
  const [headers, setHeaders] = useState<AccountHeader[]>([])
  const [consumers, setConsumers] = useState<Record<string, ConsumerInfo>>({})
  const [balances, setBalances] = useState<Record<string, number>>({})
  const [receiptsByConsumer, setReceiptsByConsumer] = useState<Record<string, string[]>>({})
  // Follows the reader, not the village default: selecting English must
  // actually show English account names.
  const lang: Lang = locale
  const [loading, setLoading] = useState(true)
  const [tab, setTab] = useState<SystemTab>('water_supply')
  const access = useSystemAccess()

  // Don't leave a role-restricted user sitting on a tab whose data RLS will
  // never return — that renders as an empty chart of accounts and reads like
  // a bug rather than a permission boundary. The tab buttons below are hidden
  // for the same reason.
  useEffect(() => {
    if (access.loading) return
    if (tab === 'water_supply' && !access.canWaterSupply) setTab(access.defaultSystem)
    if (tab === 'donors_projects' && !access.canDonorsProjects) setTab(access.defaultSystem)
    if (tab === 'marketplace' && !access.canMarketplace) setTab(access.defaultSystem)
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [access.loading, access.canWaterSupply, access.canDonorsProjects, access.canMarketplace, tab])
  const [showForm, setShowForm] = useState(false)
  const [editId, setEditId] = useState<string | null>(null)
  // Only 'donor' shows the profile fields below (phone/WhatsApp/type/
  // location/father-husband) -- every other account type (cash, expense,
  // income...) has no use for them, and this modal doubles as both the
  // generic add-account form and the donor edit form.
  const [editingType, setEditingType] = useState<string | null>(null)
  const [form, setForm] = useState({ ...emptyAccount, system: 'water_supply' as SystemTab })
  const [showHeaderForm, setShowHeaderForm] = useState(false)
  const [headerForm, setHeaderForm] = useState(emptyHeaderForm)
  const [search, setSearch] = useState('')
  const [sortByBalance, setSortByBalance] = useState(false)
  const [showZeroBalance, setShowZeroBalance] = useState(false)
  // Donors/Consumers default closed (that list is long and would otherwise
  // dominate the page) — every other header defaults open, matching how
  // the rest of the Chart of Accounts already behaved.
  const [collapsed, setCollapsed] = useState<Record<string, boolean>>({ consumer: true, donor: true })
  const [menuId, setMenuId] = useState<string | null>(null)
  // Fixed-position coords for the row menu, computed from the trigger
  // button's own bounding rect at open time — see the portal render near
  // the bottom of this component for why: a plain `absolute` dropdown
  // scoped to its row got trapped behind a later sibling section card in
  // paint order the moment it needed to extend past its own card's
  // bottom edge (the last row of Cash-in-Hand opening "under" Expenses
  // below it), which no amount of z-index or overflow-hidden removal on
  // the row's own ancestors could fix — those are two different section
  // cards, not a parent/child relationship, so nothing here could ever
  // out-stack the next card short of leaving normal document flow
  // entirely via a portal.
  const [menuPos, setMenuPos] = useState<{ top: number; left?: number; right?: number } | null>(null)
  const supabase = createClient()

  const load = async () => {
    const [accountsRes, headersRes, consumersRes, ledgerRes, paymentsRes] = await Promise.all([
      supabase.from('accounts').select('*').order('code'),
      supabase.from('account_headers').select('*').order('display_order'),
      supabase.from('consumers').select('consumer_id, mobile, address, connections, monthly_rate, status'),
      // Aggregated in Postgres (migration 351), not fetched raw and summed
      // client-side — an unbounded select on ledger_entries silently
      // truncates at PostgREST's 1000-row default once the ledger grows
      // past that, with no error, just quietly wrong balances.
      supabase.from('ledger_account_balances').select('account_id, total_debit, total_credit'),
      supabase.from('payments').select('consumer_id, receipt_no'),
    ])
    setAccounts(accountsRes.data ?? [])
    setHeaders(headersRes.data ?? [])
    const cMap: Record<string, ConsumerInfo> = {}
    ;(consumersRes.data ?? []).forEach((c) => { cMap[c.consumer_id] = c })
    setConsumers(cMap)
    const bMap: Record<string, number> = {}
    ;(ledgerRes.data ?? []).forEach((l: { account_id: string; total_debit: number; total_credit: number }) => {
      bMap[l.account_id] = Number(l.total_debit) - Number(l.total_credit)
    })
    setBalances(bMap)
    const rMap: Record<string, string[]> = {}
    ;(paymentsRes.data ?? []).forEach((p: { consumer_id: string; receipt_no: string | null }) => {
      if (!p.receipt_no) return
      ;(rMap[p.consumer_id] ??= []).push(p.receipt_no)
    })
    setReceiptsByConsumer(rMap)
    setLoading(false)
  }
  useEffect(() => { load() }, [])

  // The menu's position is captured once, at open time — close it on
  // scroll rather than trying to keep a fixed-position portal glued to a
  // row that just moved out from under it.
  //
  // Real bug found live, 2026-12-06: "the 3 dots disappear right after
  // click", on every row. Root cause was the capture:true here — scroll
  // events don't bubble, so capture was added to also catch a scrolling
  // *descendant*, not just the page itself. But the admin layout's
  // top ticker (AnnouncementBar) animates by writing to its own
  // container's scrollLeft every animation frame, which fires a native
  // 'scroll' event ~60x/second on that nested element. Capture-phase
  // caught every one of those too, closing the menu within a frame of it
  // opening. Dropping capture keeps the real intent (close on page
  // scroll, since the fixed-position portal would drift from the row)
  // without reacting to an unrelated element's own internal scrolling —
  // window's own scroll event targets window directly, no capture needed.
  useEffect(() => {
    if (!menuId) return
    const close = () => { setMenuId(null); setMenuPos(null) }
    window.addEventListener('scroll', close)
    window.addEventListener('resize', close)
    return () => { window.removeEventListener('scroll', close); window.removeEventListener('resize', close) }
  }, [menuId])

  const displayName = (name: string, name_ur: string | null) => (lang === 'ur' && name_ur) ? name_ur : name

  // Standard accounting normal-balance rule: cash/bank/asset/expense/consumer accounts
  // increase with a debit; income/liability/donor accounts increase with a credit
  // (income and liabilities are only ever credited in this app so far, but vouchers in
  // Phase 2 start posting real credits to them, so the sign must be correct now).
  const creditNormal = (type: string) => type === 'donor' || type === 'income' || type === 'liability' || type === 'employee' || type === 'project'
  const balanceOf = (a: Account) => creditNormal(a.type)
    ? a.opening_balance - (balances[a.id] ?? 0)
    : a.opening_balance + (balances[a.id] ?? 0)

  const bySystem = useMemo(() => {
    const q = search.trim().toLowerCase()
    return accounts.filter((a) => {
      if (a.system !== tab) return false
      // Real report, 2026-09-25: an account with a genuinely zero balance
      // was still showing up with "Show zero-balance accounts" unchecked.
      // balanceOf() is opening_balance plus/minus a running sum of every
      // ledger entry ever posted to that account -- floating-point
      // addition over enough real transactions can land on 0.0000000001 or
      // similar instead of a clean 0, which fails === 0 and slips through
      // the filter. A sub-paisa amount is effectively zero for a PKR
      // account regardless.
      if (!showZeroBalance && Math.abs(balanceOf(a)) < 0.01) return false
      if (!q) return true
      const receipts = a.consumer_id ? receiptsByConsumer[a.consumer_id] ?? [] : []
      return a.name.toLowerCase().includes(q)
        || (a.name_ur ?? '').toLowerCase().includes(q)
        || a.code.toLowerCase().includes(q)
        || receipts.some((r) => r.toLowerCase().includes(q))
    })
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [accounts, tab, search, receiptsByConsumer, showZeroBalance, balances])

  const partyType = tab === 'water_supply' ? 'consumer' : 'donor'
  const partyLabel = tab === 'water_supply' ? t('ac.consumersLabel') : t('ac.donorsLabel')

  const partyAccounts = useMemo(() => {
    return [...bySystem.filter((a) => a.type === partyType)].sort((a, b) =>
      sortByBalance ? balanceOf(b) - balanceOf(a) : a.name.localeCompare(b.name)
    )
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [bySystem, partyType, sortByBalance, balances])

  const headersForTab = useMemo(() => {
    return headers
      .filter((h) => h.system === tab && h.code !== partyType)
      .sort((a, b) => a.display_order - b.display_order)
  }, [headers, tab, partyType])

  const byHeader = useMemo(() => {
    const grouped: Record<string, Account[]> = {}
    headersForTab.forEach((h) => { grouped[h.code] = [] })
    bySystem.forEach((a) => {
      if (a.type === partyType) return
      // Accounts with a parent (e.g. every project account, nested under
      // Cash-in-Hand) render under their parent instead of their own
      // header group — see childrenByParent below.
      if (a.parent_account_id) return
      if (!grouped[a.type]) grouped[a.type] = []
      grouped[a.type].push(a)
    })
    Object.keys(grouped).forEach((code) => {
      grouped[code] = [...grouped[code]].sort((a, b) => sortByBalance ? balanceOf(b) - balanceOf(a) : a.name.localeCompare(b.name))
    })
    return grouped
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [bySystem, sortByBalance, balances, headersForTab, partyType])

  // Purely a display grouping (accounts.parent_account_id) — `type` still
  // does all the real work (voucher-picker filters, balance-sign rules), so
  // e.g. a project's memo balance never becomes pickable as real cash/bank
  // just because it's shown nested under Cash-in-Hand here.
  const childrenByParent = useMemo(() => {
    const map: Record<string, Account[]> = {}
    bySystem.forEach((a) => {
      if (a.parent_account_id) (map[a.parent_account_id] ??= []).push(a)
    })
    Object.keys(map).forEach((pid) => {
      map[pid] = [...map[pid]].sort((a, b) => sortByBalance ? balanceOf(b) - balanceOf(a) : a.name.localeCompare(b.name))
    })
    return map
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [bySystem, sortByBalance, balances])

  // Consolidated balance per header — shown in the header bar itself (not
  // just once expanded), so a collapsed section (e.g. Donors/Consumers)
  // still tells you the total at a glance.
  const headerTotals = useMemo(() => {
    const totals: Record<string, number> = {}
    Object.entries(byHeader).forEach(([code, accts]) => {
      totals[code] = accts.reduce((sum, a) => sum + balanceOf(a) + (childrenByParent[a.id] ?? []).reduce((s, c) => s + balanceOf(c), 0), 0)
    })
    return totals
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [byHeader, childrenByParent, balances])

  const partyTotal = useMemo(() => partyAccounts.reduce((sum, a) => sum + balanceOf(a), 0),
    // eslint-disable-next-line react-hooks/exhaustive-deps
    [partyAccounts, balances])

  const toggleGroup = (code: string) => setCollapsed((prev) => ({ ...prev, [code]: !prev[code] }))

  const openAdd = () => {
    setEditId(null)
    setEditingType(null)
    const firstHeader = headers.find((h) => h.system === tab && h.code !== partyType)
    setForm({ ...emptyAccount, system: tab, headerId: firstHeader?.id ?? '' })
    setShowForm(true)
  }

  const openEdit = (a: Account) => {
    setMenuId(null); setMenuPos(null)
    // Consumer accounts are edited from the Billing page now (Edit / Activate /
    // Deactivate / Permanent Disconnection) — this dialog only handles the
    // general chart-of-accounts case.
    const header = headers.find((h) => h.system === a.system && h.code === a.type)
    setEditId(a.id)
    setEditingType(a.type)
    setForm({
      name: a.name, name_ur: a.name_ur ?? '', headerId: header?.id ?? '', system: a.system as SystemTab,
      description: a.description ?? '', opening_balance: a.opening_balance, is_active: a.is_active,
      phone: a.phone ?? '', whatsapp_number: a.whatsapp_number ?? '', father_husband_name: a.father_husband_name ?? '',
      donor_type: a.donor_type ?? 'villager', donor_location: a.donor_location ?? '',
    })
    setShowForm(true)
  }

  const viewAccount = (a: Account) => {
    setMenuId(null); setMenuPos(null)
    router.push(`/admin/accounts/${a.id}`)
  }

  const save = async () => {
    if (!form.name.trim()) { toast.error(t('ac.nameRequired')); return }
    if (!form.headerId) { toast.error(t('ac.chooseHeader')); return }
    const header = headers.find((h) => h.id === form.headerId)
    if (!header) { toast.error(t('ac.invalidHeader')); return }

    if (editId) {
      const { error } = await supabase.from('accounts').update({
        name: form.name, name_ur: form.name_ur || null, type: header.code, system: form.system,
        description: form.description || null, opening_balance: form.opening_balance, is_active: form.is_active,
        // Only a donor account carries these -- writing them for any other
        // type would just be silently-unused noise, since nothing reads
        // phone/donor_type/etc. off a cash or expense account.
        ...(editingType === 'donor' ? {
          phone: form.phone || null,
          whatsapp_number: form.whatsapp_number || null,
          father_husband_name: form.father_husband_name || null,
          donor_type: form.donor_type || null,
          donor_location: form.donor_location || null,
        } : {}),
      }).eq('id', editId)
      if (error) { toast.error(friendlyError(error)); return }
      toast.success(t('ac.accountUpdated'))
    } else {
      const { data: code, error: codeError } = await supabase.rpc('next_account_code', { p_header_id: header.id })
      if (codeError) { toast.error(friendlyError(codeError)); return }
      const { error } = await supabase.from('accounts').insert({
        code, name: form.name, name_ur: form.name_ur || null, type: header.code, system: form.system,
        description: form.description || null, opening_balance: form.opening_balance, is_active: form.is_active,
      })
      if (error) { toast.error(friendlyError(error)); return }
      toast.success(`${t('ac.accountCreatedPrefix')} (${code})`)
    }
    setShowForm(false)
    setEditId(null)
    load()
  }

  const saveHeader = async () => {
    if (!headerForm.label.trim() || !headerForm.code.trim() || !headerForm.code_prefix.trim()) {
      toast.error(t('ac.headerFieldsRequired')); return
    }
    const code = headerForm.code.trim().toLowerCase().replace(/\s+/g, '_')
    const { data, error } = await supabase.from('account_headers').insert({
      system: form.system, code, label: headerForm.label, label_ur: headerForm.label_ur || null,
      code_prefix: headerForm.code_prefix.trim().toUpperCase(), display_order: headers.length + 1,
    }).select().single()
    if (error) { toast.error(friendlyError(error)); return }
    toast.success(t('ac.headerCreated'))
    setShowHeaderForm(false)
    setHeaderForm(emptyHeaderForm)
    await load()
    if (data) setForm((f) => ({ ...f, headerId: data.id }))
  }

  // Consumer active/inactive/disconnected status is managed from the Billing
  // page now — this toggle only ever runs for non-consumer accounts (the menu
  // item is hidden for type='consumer' rows).
  const toggleActive = async (a: Account) => {
    setMenuId(null); setMenuPos(null)
    await supabase.from('accounts').update({ is_active: !a.is_active }).eq('id', a.id)
    toast.success(a.is_active ? t('ac.accountDisabled') : t('ac.accountEnabled'))
    load()
  }

  const waterCount = accounts.filter((a) => a.system === 'water_supply').length
  const donorCount = accounts.filter((a) => a.system === 'donors_projects').length
  const marketplaceCount = accounts.filter((a) => a.system === 'marketplace').length

  const renderRow = (a: Account, indented = false) => {
    const bal = balanceOf(a)
    // One language at a time (Urdu when set and selected, else English) —
    // matches the single-language convention used everywhere else in this
    // app (e.g. /water/apply), rather than always showing both lines, which
    // used to misalign (Urdu line right-aligned, English line under it
    // left-aligned). The Urdu name replaces the English one in the exact
    // same spot/alignment/size — just the correct font-family for legible
    // Urdu glyphs — not re-anchored to the right, so rows don't jump
    // position depending on which account happens to have a translation.
    // The other name is always one click away via Edit.
    const primary = displayName(a.name, a.name_ur)
    const isUrduLine = lang === 'ur' && !!a.name_ur
    return (
      <div
        key={a.id}
        onClick={() => viewAccount(a)}
        className={`flex items-center justify-between gap-3 px-4 border-t border-dp-outline-variant hover:bg-dp-surface-container-low/50 cursor-pointer transition-colors ${isUrdu ? 'py-3.5' : 'py-2.5'} ${!a.is_active ? 'opacity-50' : ''} ${indented ? 'ps-10 bg-dp-surface-container-low/30' : ''}`}
      >
        {/* No dir override here — the row inherits the page's real dir
            (386), so under Urdu the browser's own RTL flex reversal is
            what correctly puts the name on the right and the balance on
            the left (and vice versa in English), matching normal reading
            order in both languages. What actually needed fixing: an
            *English* account name (no Urdu translation set) wasn't
            getting right-aligned under Urdu — Latin text default-aligns
            left within its own box, so it sat stranded mid-row instead of
            flush against the right edge like every Urdu name beside it.
            Aligning the whole name block to the page's direction (not the
            individual name's own script) fixes that regardless of which
            accounts happen to have a translation yet. */}
        <div className="min-w-0 flex-1" dir={isUrdu ? 'rtl' : 'ltr'}>
          <p className={`font-sans font-semibold leading-snug text-dp-on-surface ${isUrduLine ? 'text-[13px]' : 'text-[13.5px]'}`} style={isUrduLine ? { fontFamily: 'var(--font-urdu-ui)' } : undefined}>
            {indented && <span className="text-dp-on-surface-variant font-normal">↳ </span>}{primary}
          </p>
          {a.type === 'consumer' && a.consumer_id && consumers[a.consumer_id] && (
            <p className="text-[12px] text-dp-on-surface-variant">{consumers[a.consumer_id].mobile}</p>
          )}
        </div>
        {/* Fixed widths, not flex-sized: a header total and the balances under
            it have to sit in the same column, and a chevron is not the same
            width as a menu button. tabular-nums keeps the digits themselves in
            line so the decimal points stack. */}
        <div className="flex items-center gap-1 shrink-0">
          {a.type === 'consumer' && bal < 0 ? (
            <span className="font-sans text-[13.5px] font-bold text-emerald-600 w-24 sm:w-32 text-end tabular-nums ltr-num">-{fmtAmount(-bal)}</span>
          ) : (
            <span className={`font-sans text-[13.5px] font-bold w-24 sm:w-32 text-end tabular-nums ltr-num ${a.type === 'consumer' && bal > 0 ? 'text-dp-error' : 'text-dp-on-surface'}`}>
              {fmtAmount(bal)}
            </span>
          )}
          <div className="relative w-6 flex justify-center">
            <button
              onClick={(e) => {
                e.stopPropagation()
                if (menuId === a.id) { setMenuId(null); setMenuPos(null); return }
                const rect = e.currentTarget.getBoundingClientRect()
                setMenuPos(isUrdu ? { top: rect.bottom + 4, left: rect.left } : { top: rect.bottom + 4, right: window.innerWidth - rect.right })
                setMenuId(a.id)
              }}
              className="p-1 text-dp-on-surface-variant hover:text-dp-primary cursor-pointer"
            >
              <MoreVertical size={18} />
            </button>
          </div>
        </div>
      </div>
    )
  }

  return (
    <div dir={isUrdu ? 'rtl' : 'ltr'}>
      <div className={isUrdu ? 'mb-6' : 'mb-4'}>
        <h1 className="font-heading text-[14px] font-bold text-dp-primary">{t('ac.title')}</h1>
        <p className="font-sans text-[13.5px] text-dp-on-surface-variant mt-1">{t('ac.subtitle')}</p>
      </div>

      {/* Real ask, 2026-09-25: force these two onto one row instead of
          wrapping to two on a phone -- flex-1/min-w-0/truncate on each
          button, tighter padding and a smaller badge, so both always share
          one row's width evenly rather than the second one dropping below
          the first. */}
      <div className={`flex gap-2 ${isUrdu ? 'mb-6' : 'mb-4'}`}>
        {access.canWaterSupply && <button
          onClick={() => setTab('water_supply')}
          className={`flex-1 min-w-0 flex items-center justify-center gap-1 px-2 rounded-lg font-sans font-semibold transition-all cursor-pointer ${isUrdu ? 'text-[9.5px] py-2' : 'text-[12px] py-2'} ${tab === 'water_supply' ? 'bg-dp-primary text-white' : 'bg-white border border-dp-outline-variant text-dp-on-surface-variant hover:bg-dp-surface-container-low'}`}
        >
          <Droplets size={isUrdu ? 13 : 15} className="shrink-0" />
          <span className="truncate">{t('a.waterSupplySystem')}</span>
          <span className={`shrink-0 text-[10.5px] ${isUrdu ? 'px-1' : 'px-1.5'} py-0.5 rounded-full ${tab === 'water_supply' ? 'bg-white/20 text-white' : 'bg-dp-surface-container text-dp-on-surface-variant'}`}>{waterCount}</span>
        </button>}
        {access.canDonorsProjects && <button
          onClick={() => setTab('donors_projects')}
          className={`flex-1 min-w-0 flex items-center justify-center gap-1 px-2 rounded-lg font-sans font-semibold transition-all cursor-pointer ${isUrdu ? 'text-[9.5px] py-2' : 'text-[12px] py-2'} ${tab === 'donors_projects' ? 'bg-dp-primary text-white' : 'bg-white border border-dp-outline-variant text-dp-on-surface-variant hover:bg-dp-surface-container-low'}`}
        >
          <Heart size={isUrdu ? 13 : 15} className="shrink-0" />
          <span className="truncate">{t('a.donorsProjects')}</span>
          <span className={`shrink-0 text-[10.5px] ${isUrdu ? 'px-1' : 'px-1.5'} py-0.5 rounded-full ${tab === 'donors_projects' ? 'bg-white/20 text-white' : 'bg-dp-surface-container text-dp-on-surface-variant'}`}>{donorCount}</span>
        </button>}
        {access.canMarketplace && <button
          onClick={() => setTab('marketplace')}
          className={`flex-1 min-w-0 flex items-center justify-center gap-1 px-2 rounded-lg font-sans font-semibold transition-all cursor-pointer ${isUrdu ? 'text-[9.5px] py-2' : 'text-[12px] py-2'} ${tab === 'marketplace' ? 'bg-dp-primary text-white' : 'bg-white border border-dp-outline-variant text-dp-on-surface-variant hover:bg-dp-surface-container-low'}`}
        >
          <Store size={isUrdu ? 13 : 15} className="shrink-0" />
          <span className="truncate">{t('a.marketplaceSystem')}</span>
          <span className={`shrink-0 text-[10.5px] ${isUrdu ? 'px-1' : 'px-1.5'} py-0.5 rounded-full ${tab === 'marketplace' ? 'bg-white/20 text-white' : 'bg-dp-surface-container text-dp-on-surface-variant'}`}>{marketplaceCount}</span>
        </button>}
      </div>

      {/* Search used to share one row with the donor/consumer button, the
          sort toggle AND the zero-balance checkbox — four shrink-0-ish
          elements fighting one row's width on a phone left search (the
          only flex-1, growable element) squeezed down to a sliver, which
          is exactly what a real report ("search system is not working")
          turned out to be: not a broken filter, an unusable input box.
          Search now always gets its own full-width row; the other three
          controls share a second row that wraps freely if it doesn't fit. */}
      <div className={`bg-white rounded-lg border border-dp-outline-variant ${isUrdu ? 'p-3 mb-4 space-y-3' : 'p-2.5 mb-3 space-y-2'}`}>
        <div className="relative">
          <Search size={15} className="absolute start-3 top-1/2 -translate-y-1/2 text-dp-on-surface-variant pointer-events-none" />
          <input
            value={search}
            onChange={(e) => setSearch(e.target.value)}
            placeholder={t('ac.searchPlaceholder')}
            className={`w-full ps-9 pe-3 rounded-lg border border-dp-outline-variant font-sans focus:outline-none focus:border-dp-primary ${isUrdu ? 'text-[13.5px] py-2.5' : 'text-[12.5px] py-2'}`}
          />
        </div>
        <div className="flex items-center gap-2">
          <button
            onClick={() => router.push(tab === 'donors_projects' ? '/admin/donors' : '/admin/billing')}
            className={`shrink-0 px-4 rounded-lg bg-dp-surface-container-low text-dp-on-surface font-sans font-bold hover:bg-dp-surface-container transition-all cursor-pointer ${isUrdu ? 'text-[13.5px] py-2' : 'text-[12.5px] py-1.5'}`}
          >
            {tab === 'donors_projects' ? t('ac.donorBtn') : t('ac.consumerBtn')}
          </button>
          <button
            onClick={() => setSortByBalance((s) => !s)}
            title={sortByBalance ? t('ac.sortedByBalance') : t('ac.sortedByName')}
            className={`shrink-0 rounded-lg border border-dp-outline-variant cursor-pointer transition-all ${isUrdu ? 'p-2.5' : 'p-2'} ${sortByBalance ? 'bg-dp-secondary text-white border-dp-secondary' : 'text-dp-secondary hover:bg-dp-surface-container-low'}`}
          >
            <SlidersHorizontal size={16} />
          </button>
          <label className={`min-w-0 flex-1 flex items-center gap-1.5 px-3 rounded-lg border border-dp-outline-variant cursor-pointer select-none font-sans font-semibold text-dp-on-surface-variant hover:bg-dp-surface-container-low ${isUrdu ? 'py-2 text-[12.5px]' : 'py-1.5 text-[12px]'}`}>
            <input type="checkbox" checked={showZeroBalance} onChange={(e) => setShowZeroBalance(e.target.checked)} className="shrink-0 accent-dp-secondary" />
            <span className="truncate">{t('ac.showZeroBalance')}</span>
          </label>
        </div>
      </div>

      {loading ? (
        <div className="bg-white rounded-lg border border-dp-outline-variant p-12 text-center text-dp-on-surface-variant font-sans">{t('ac.loading')}</div>
      ) : (
        <div className={`pb-24 ${isUrdu ? 'space-y-4' : 'space-y-2.5'}`}>
          {partyAccounts.length > 0 && (
            <div className="bg-white rounded-lg border border-dp-outline-variant">
              <div className={`flex items-center justify-between px-4 bg-dp-surface-container-low/60 rounded-t-lg ${isUrdu ? 'py-3' : 'py-2.5'}`}>
                {/* Real ask, 2026-09-25: putting ms-auto directly on the
                    .ltr-num amount span looked right but silently broke
                    under RTL -- .ltr-num sets direction:ltr on that span
                    itself, and a logical property like margin-inline-start
                    resolves against the ELEMENT'S OWN direction, not its
                    RTL ancestor's. So ms-auto became margin-left:auto
                    instead of margin-right:auto and pushed the amount the
                    wrong way (confirmed by rendering the real compiled CSS
                    headless). Matching the other header groups' structure
                    below instead: justify-between at the button level, with
                    amount+chevron grouped in one normal-direction wrapper
                    so nothing needs its own auto margin. */}
                <button
                  onClick={() => toggleGroup(partyType)}
                  className="flex-1 flex items-center justify-between gap-2 cursor-pointer min-w-0"
                >
                  <span className="font-sans text-[13.5px] font-bold text-dp-on-surface truncate">{partyLabel}</span>
                  <span className="flex items-center gap-1 shrink-0">
                    <span className="font-sans text-[13.5px] font-bold text-dp-secondary w-24 sm:w-32 text-end tabular-nums ltr-num">{fmtAmount(partyTotal)}</span>
                    <span className="w-6 flex justify-center">
                      {collapsed[partyType] ? <ChevronDown size={16} className="text-dp-on-surface-variant" /> : <ChevronUp size={16} className="text-dp-on-surface-variant" />}
                    </span>
                  </span>
                </button>
                {partyType === 'consumer' && (
                  <button
                    onClick={() => router.push('/admin/reports?report=consumer_outstanding&system=water_supply')}
                    className="shrink-0 text-[12px] font-sans font-semibold text-dp-secondary hover:text-dp-primary cursor-pointer"
                  >
                    {t('ac.viewReceivable')}
                  </button>
                )}
              </div>
              {!collapsed[partyType] && <div>{partyAccounts.map((a) => renderRow(a))}</div>}
            </div>
          )}

          {headersForTab.map((h) => {
            const typeAccounts = byHeader[h.code] ?? []
            if (typeAccounts.length === 0) return null
            const isCollapsed = !!collapsed[h.code]
            return (
              <div key={h.code} className="bg-white rounded-lg border border-dp-outline-variant">
                <button
                  onClick={() => toggleGroup(h.code)}
                  className={`w-full flex items-center justify-between gap-3 px-4 bg-dp-surface-container-low/60 hover:bg-dp-surface-container-low cursor-pointer transition-colors rounded-t-lg ${isUrdu ? 'py-3' : 'py-2.5'}`}
                >
                  <span className="font-sans text-[13.5px] font-bold text-dp-on-surface" style={lang === 'ur' && h.label_ur ? { fontFamily: 'var(--font-urdu-ui)' } : undefined}>{displayName(h.label, h.label_ur)}</span>
                  <span className="flex items-center gap-1 shrink-0">
                    <span className="font-sans text-[13.5px] font-bold text-dp-secondary w-24 sm:w-32 text-end tabular-nums ltr-num">{fmtAmount(headerTotals[h.code] ?? 0)}</span>
                    <span className="w-6 flex justify-center">
                      {isCollapsed ? <ChevronDown size={16} className="text-dp-on-surface-variant" /> : <ChevronUp size={16} className="text-dp-on-surface-variant" />}
                    </span>
                  </span>
                </button>
                {!isCollapsed && (
                  <div>
                    {typeAccounts.map((a) => (
                      <div key={a.id}>
                        {renderRow(a)}
                        {(childrenByParent[a.id] ?? []).map((c) => renderRow(c, true))}
                      </div>
                    ))}
                  </div>
                )}
              </div>
            )
          })}

          {bySystem.length === 0 && (
            <div className="bg-white rounded-lg border border-dp-outline-variant p-12 text-center">
              <p className="font-sans text-[16px] text-dp-on-surface-variant mb-4">{search ? t('ac.noAccountsMatchSearch') : t('ac.noAccountsYet')}</p>
              {!search && (
                <button onClick={openAdd} className="flex items-center gap-2 px-5 py-2.5 bg-dp-secondary text-white rounded-lg font-sans font-semibold hover:bg-dp-primary transition-all cursor-pointer mx-auto">
                  <PlusCircle size={16} /> {t('ac.createFirst')}
                </button>
              )}
            </div>
          )}
        </div>
      )}

      {menuId && menuPos && typeof document !== 'undefined' && createPortal(
        <>
          <div className="fixed inset-0 z-40" onClick={() => { setMenuId(null); setMenuPos(null) }} />
          {(() => {
            const a = accounts.find((x) => x.id === menuId)
            if (!a) return null
            return (
              <div
                onClick={(e) => e.stopPropagation()}
                style={{ top: menuPos.top, left: menuPos.left, right: menuPos.right }}
                className="fixed z-50 w-44 bg-white rounded-lg shadow-lg border border-dp-outline-variant py-1"
              >
                <button onClick={() => viewAccount(a)} className="w-full flex items-center gap-2 px-3 py-2 text-[13.5px] font-sans text-dp-on-surface hover:bg-dp-surface-container-low cursor-pointer">
                  <Eye size={14} /> {t('ac.viewAccount')}
                </button>
                {a.type === 'consumer' ? (
                  <p className="px-3 py-2 text-[12px] font-sans text-dp-on-surface-variant">{t('ac.editFromBilling')}</p>
                ) : (
                  <>
                    <button onClick={() => openEdit(a)} className="w-full flex items-center gap-2 px-3 py-2 text-[13.5px] font-sans text-dp-on-surface hover:bg-dp-surface-container-low cursor-pointer">
                      <Pencil size={14} /> {t('ac.editAccount')}
                    </button>
                    <button onClick={() => toggleActive(a)} className="w-full flex items-center gap-2 px-3 py-2 text-[13.5px] font-sans text-dp-on-surface hover:bg-dp-surface-container-low cursor-pointer">
                      <Power size={14} /> {a.is_active ? t('ac.disableAccount') : t('ac.enableAccount')}
                    </button>
                  </>
                )}
              </div>
            )
          })()}
        </>,
        document.body
      )}

      <button
        onClick={openAdd}
        className="fixed bottom-8 end-8 z-30 flex items-center gap-2 px-5 py-3.5 bg-dp-secondary text-white rounded-full font-sans text-[11px] font-bold shadow-lg hover:bg-dp-primary transition-all cursor-pointer"
      >
        <PlusCircle size={18} /> {t('ac.addNew')}
      </button>

      {/* Add/Edit generic account Modal */}
      {showForm && (
        // items-start (not items-center) + overflow-y-auto on the backdrop,
        // and max-h-[calc(100vh-2rem)] on the card -- the same fix
        // AddDonorModal needed: a vertically-centred, non-scrolling card
        // taller than the visible viewport (phone keyboard open) puts the
        // title bar and Save button both off-screen. This modal grew a new
        // donor-fields section, making that cutoff more likely here too.
        <div className="fixed inset-0 bg-black/50 z-[100] flex items-start sm:items-center justify-center p-4 overflow-y-auto" onClick={() => setShowForm(false)}>
          <div className="bg-white rounded-lg p-6 w-full max-w-lg my-4 sm:my-0 max-h-[calc(100vh-2rem)] overflow-y-auto" onClick={(e) => e.stopPropagation()}>
            <div className="flex items-center justify-between mb-6">
              <h2 className="font-heading text-[14px] font-bold text-dp-primary">{editId ? t('ac.editAccountTitle') : t('ac.newAccountTitle')}</h2>
              <button onClick={() => setShowForm(false)} className="cursor-pointer text-dp-on-surface-variant"><X size={20} /></button>
            </div>
            <div className="space-y-4">
              {!editId && (
                <p className="text-[12.5px] font-sans text-dp-on-surface-variant bg-dp-surface-container-low rounded-lg px-3 py-2">
                  {t('ac.codeAutoGenNote')}
                </p>
              )}
              <div>
                <label className="block font-sans text-[14px] font-semibold tracking-[0.05em] text-dp-on-surface-variant mb-2">{t('ac.system')}</label>
                <select
                  value={form.system}
                  onChange={(e) => {
                    const system = e.target.value as SystemTab
                    const excludeCode = system === 'water_supply' ? 'consumer' : system === 'donors_projects' ? 'donor' : ''
                    const firstHeader = headers.find((h) => h.system === system && h.code !== excludeCode)
                    setForm({ ...form, system, headerId: firstHeader?.id ?? '' })
                  }}
                  className="input-field"
                  disabled={!!editId}
                >
                  <option value="water_supply">{t('a.waterSupplySystem')}</option>
                  <option value="donors_projects">{t('ac.donorsSystem')}</option>
                  {access.canMarketplace && <option value="marketplace">{t('a.marketplaceSystem')}</option>}
                </select>
              </div>
              <div>
                <div className="flex items-center justify-between mb-2">
                  <label className="block font-sans text-[14px] font-semibold tracking-[0.05em] text-dp-on-surface-variant">{t('ac.accountHeader')}</label>
                  <button onClick={() => setShowHeaderForm(true)} className="text-[12.5px] font-sans font-semibold text-dp-secondary hover:text-dp-primary cursor-pointer">{t('ac.newHeaderBtn')}</button>
                </div>
                <select value={form.headerId} onChange={(e) => setForm({ ...form, headerId: e.target.value })} className="input-field">
                  <option value="" disabled>{t('ac.selectHeader')}</option>
                  {headers.filter((h) => h.system === form.system && h.code !== (form.system === 'water_supply' ? 'consumer' : 'donor')).sort((a, b) => a.display_order - b.display_order).map((h) => (
                    <option key={h.id} value={h.id}>{h.label} ({h.code_prefix})</option>
                  ))}
                </select>
              </div>
              <div>
                <label className="block font-sans text-[14px] font-semibold tracking-[0.05em] text-dp-on-surface-variant mb-2">{t('ac.nameEn')}</label>
                <input value={form.name} onChange={(e) => setForm({ ...form, name: e.target.value })} className="input-field" />
              </div>
              <div>
                <label className="block font-sans text-[14px] font-semibold tracking-[0.05em] text-dp-on-surface-variant mb-2">{t('ac.nameUr')}</label>
                <input value={form.name_ur ?? ''} onChange={(e) => setForm({ ...form, name_ur: e.target.value })} placeholder="اردو میں نام" className="input-field" style={{ fontFamily: 'var(--font-urdu-ui)', direction: 'rtl' }} />
                {!form.name_ur?.trim() && (
                  <p className="text-[12px] font-sans text-amber-700 mt-1.5">{t('ac.noUrduNameNote')}</p>
                )}
              </div>
              {editingType === 'donor' && (
                <>
                  <div className="grid grid-cols-2 gap-4">
                    <div>
                      <label className="block font-sans text-[14px] font-semibold tracking-[0.05em] text-dp-on-surface-variant mb-2">{t('a.phone')}</label>
                      <input type="tel" value={form.phone} onChange={(e) => setForm({ ...form, phone: e.target.value })} placeholder="0300-1234567" className="input-field" />
                    </div>
                    <div>
                      <label className="block font-sans text-[14px] font-semibold tracking-[0.05em] text-dp-on-surface-variant mb-2">{t('w.whatsapp')}</label>
                      <input type="tel" value={form.whatsapp_number} onChange={(e) => setForm({ ...form, whatsapp_number: e.target.value })} placeholder="0300-1234567" className="input-field" />
                    </div>
                  </div>
                  <div>
                    <label className="block font-sans text-[14px] font-semibold tracking-[0.05em] text-dp-on-surface-variant mb-2">{t('w.fatherHusband')}</label>
                    <input value={form.father_husband_name} onChange={(e) => setForm({ ...form, father_husband_name: e.target.value })} className="input-field" />
                  </div>
                  <div className="grid grid-cols-2 gap-4">
                    <div>
                      <label className="block font-sans text-[14px] font-semibold tracking-[0.05em] text-dp-on-surface-variant mb-2">{t('f.donorType')}</label>
                      <select
                        value={form.donor_type}
                        onChange={(e) => setForm({ ...form, donor_type: e.target.value, donor_location: e.target.value === 'villager' ? '' : form.donor_location })}
                        className="input-field"
                      >
                        <option value="villager">{t('f.villager')}</option>
                        <option value="city">{t('dn.cityInPakistan')}</option>
                        <option value="overseas">{t('g.overseas')}</option>
                      </select>
                    </div>
                    {form.donor_type !== 'villager' && (
                      <div>
                        <label className="block font-sans text-[14px] font-semibold tracking-[0.05em] text-dp-on-surface-variant mb-2">
                          {form.donor_type === 'overseas' ? t('dn.country') : t('dn.city')}
                        </label>
                        <input
                          type="text" value={form.donor_location} onChange={(e) => setForm({ ...form, donor_location: e.target.value })}
                          placeholder={form.donor_type === 'overseas' ? t('dn.countryPlaceholder') : t('dn.cityPlaceholder')} className="input-field"
                        />
                      </div>
                    )}
                  </div>
                </>
              )}
              <div>
                <label className="block font-sans text-[14px] font-semibold tracking-[0.05em] text-dp-on-surface-variant mb-2">{t('ac.openingBalance')}</label>
                <input type="number" value={form.opening_balance || ''} onChange={(e) => setForm({ ...form, opening_balance: +e.target.value })} className="input-field" />
              </div>
              <div>
                <label className="block font-sans text-[14px] font-semibold tracking-[0.05em] text-dp-on-surface-variant mb-2">{t('a.description')}</label>
                <textarea value={form.description ?? ''} onChange={(e) => setForm({ ...form, description: e.target.value })} rows={2} className="input-field resize-none" />
              </div>
              <button onClick={save} className="w-full flex items-center justify-center gap-2 bg-dp-secondary text-white py-3 rounded-lg font-sans font-semibold hover:bg-dp-primary transition-all cursor-pointer">
                <Save size={16} /> {editId ? t('ac.saveChangesBtn') : t('ac.createAccountBtn')}
              </button>
            </div>
          </div>
        </div>
      )}

      {/* New Account Header Modal */}
      {showHeaderForm && (
        <div className="fixed inset-0 bg-black/50 z-[110] flex items-center justify-center p-4" onClick={() => setShowHeaderForm(false)}>
          <div className="bg-white rounded-lg p-6 w-full max-w-sm" onClick={(e) => e.stopPropagation()}>
            <div className="flex items-center justify-between mb-6">
              <h2 className="font-heading text-[14px] font-bold text-dp-primary">{t('ac.newHeader')}</h2>
              <button onClick={() => setShowHeaderForm(false)} className="cursor-pointer text-dp-on-surface-variant"><X size={20} /></button>
            </div>
            <div className="space-y-4">
              <div>
                <label className="block font-sans text-[13px] font-semibold text-dp-on-surface-variant mb-1.5">{t('ac.labelEn')}</label>
                <input value={headerForm.label} onChange={(e) => setHeaderForm({ ...headerForm, label: e.target.value })} placeholder={t('ac.headerLabelPlaceholder')} className="input-field" />
              </div>
              <div>
                <label className="block font-sans text-[13px] font-semibold text-dp-on-surface-variant mb-1.5">{t('ac.labelUr')}</label>
                <input value={headerForm.label_ur} onChange={(e) => setHeaderForm({ ...headerForm, label_ur: e.target.value })} className="input-field" style={{ fontFamily: 'var(--font-urdu-ui)', direction: 'rtl' }} />
              </div>
              <div>
                <label className="block font-sans text-[13px] font-semibold text-dp-on-surface-variant mb-1.5">{t('ac.shortCode')}</label>
                <input value={headerForm.code} onChange={(e) => setHeaderForm({ ...headerForm, code: e.target.value })} placeholder={t('ac.headerCodePlaceholder')} className="input-field" />
              </div>
              <div>
                <label className="block font-sans text-[13px] font-semibold text-dp-on-surface-variant mb-1.5">{t('ac.codePrefix')}</label>
                <input value={headerForm.code_prefix} onChange={(e) => setHeaderForm({ ...headerForm, code_prefix: e.target.value.toUpperCase() })} placeholder={`e.g. ${form.system === 'water_supply' ? 'WS' : form.system === 'donors_projects' ? 'DP' : 'MP'}-INV`} className="input-field" />
              </div>
              <button onClick={saveHeader} className="w-full flex items-center justify-center gap-2 bg-dp-secondary text-white py-2.5 rounded-lg font-sans font-semibold hover:bg-dp-primary transition-all cursor-pointer">
                <Save size={16} /> {t('ac.createHeader')}
              </button>
            </div>
          </div>
        </div>
      )}

    </div>
  )
}
