'use client'

import { useEffect, useState, useCallback, useMemo, useRef, Suspense } from 'react'
import Link from 'next/link'
import { useSearchParams } from 'next/navigation'
import { createClient } from '@/lib/supabase/client'
import { toast } from 'sonner'
import { Printer, ExternalLink } from 'lucide-react'
import { printNodeInPopup } from '@/lib/receiptExport'
import { DocumentHeader } from '@/components/admin/DocumentHeader'
import { DocumentFooter } from '@/components/admin/DocumentFooter'
import { dt, type Lang, type DocStringKey } from '@/lib/docTranslations'
import { translateParticular } from '@/lib/ledgerParticular'
import { useSystemAccess } from '@/hooks/useSystemAccess'
import { useLocale } from '@/lib/i18n/LocaleProvider'
import { LoadingDots } from '@/components/shared/LoadingDots'

type SystemTab = 'water_supply' | 'donors_projects' | 'marketplace'
type ReportType = 'trial_balance' | 'balance_sheet' | 'income_expense' | 'consumer_outstanding' | 'donor_report' | 'account_statement'

const systemLabels: Record<SystemTab, string> = { water_supply: 'Water Supply System', donors_projects: 'Donors & Projects', marketplace: 'Marketplace' }
const systemLabelKeys: Record<SystemTab, DocStringKey> = { water_supply: 'waterSupplySystem', donors_projects: 'donorsProjects', marketplace: 'marketplaceSystem' }
const reportTypeLabels: Record<ReportType, string> = {
  trial_balance: 'Trial Balance',
  balance_sheet: 'Balance Sheet',
  income_expense: 'Profit & Loss Statement',
  consumer_outstanding: 'Consumer Outstanding Report',
  donor_report: 'Donor Report',
  account_statement: 'Account Statement Lookup',
}
const reportTypeDocKeys: Record<ReportType, DocStringKey> = {
  trial_balance: 'reportTrialBalance',
  balance_sheet: 'reportBalanceSheet',
  income_expense: 'reportIncomeExpense',
  consumer_outstanding: 'reportConsumerOutstanding',
  donor_report: 'reportDonorReport',
  account_statement: 'reportAccountStatement',
}

// COGS and Discount Given are both type='expense' in the chart of accounts (so
// they show correctly on the Trial Balance), but a proper P&L needs them pulled
// out of "Operating Expenses" — COGS to compute Gross Profit, Discount to reduce
// Revenue — rather than sitting flat next to office supplies and salaries.
// Marketplace's chart of accounts has no COGS/discount-type header at all
// (it's cash/bank/income/liability/shop/vehicle_owner, not the WS/DP
// numeric-code layout) -- these placeholder codes deliberately never
// match a real account, so incomeExpense's .find() below just resolves
// to null and the P&L renders without a COGS/discount split, correctly.
const cogsCode: Record<SystemTab, string> = { water_supply: 'WS-3007', donors_projects: 'DP-3004', marketplace: 'MP-NONE' }
const discountCode: Record<SystemTab, string> = { water_supply: 'WS-3008', donors_projects: 'DP-3005', marketplace: 'MP-NONE' }

interface Account { id: string; code: string; name: string; name_ur: string | null; type: string; system: string; opening_balance: number; consumer_id: string | null }
interface AccountHeader { system: string; code: string; label: string }
interface LedgerAgg { account_id: string; debit: number; credit: number }
interface Consumer { consumer_id: string; name: string; mobile: string; sector: string | null }
interface Donation { id: string; name: string; amount_pkr: number; date: string; donor_type: string | null; project_id: string | null; payment_method: string | null; voucher_no: string | null }
interface Project { id: string; title: string }
interface LedgerRow { id: string; entry_date: string; particular: string; bill_number: string | null; receipt_no: string | null; reference_type: string | null; reference_id: string | null; debit: number; credit: number; donor_name?: string | null; donor_name_ur?: string | null }

const today = () => new Date().toISOString().slice(0, 10)
const monthStart = () => { const d = new Date(); d.setDate(1); return d.toISOString().slice(0, 10) }

function fmtAmount(n: number) {
  return Number(n).toLocaleString(undefined, { minimumFractionDigits: 0, maximumFractionDigits: 2 })
}
const creditNormal = (type: string) => type === 'donor' || type === 'income' || type === 'liability'
// A donation posts a donor leg AND a project leg for the same amount (one
// real double-entry pair — donor/cash — plus a memo leg tracking which
// project it belongs to); an expense posts the mirror. Kafalat/Wazifa
// similarly mirror onto 'restricted_fund'/'student'/'institution'. None of
// these four represent independent money — they duplicate a leg already
// counted via a real asset/liability/income/expense/donor account, so a
// report that sums every account (Trial Balance, Balance Sheet) must
// exclude them or it disagrees with itself by exactly their net activity.
const SUBSIDIARY_LEDGER_TYPES = ['project', 'restricted_fund', 'student', 'institution']

export default function ReportsPage() {
  const { t } = useLocale()
  return (
    <Suspense fallback={<div className="text-center py-12 text-dp-on-surface-variant font-sans"><LoadingDots /></div>}>
      <ReportsPageInner />
    </Suspense>
  )
}

function ReportsPageInner() {
  const { t, isUrdu } = useLocale()
  const searchParams = useSearchParams()
  const access = useSystemAccess()
  const initialReport = (searchParams.get('report') as ReportType) || 'trial_balance'
  const initialSystem = (searchParams.get('system') as SystemTab) || 'water_supply'
  const [system, setSystem] = useState<SystemTab>(initialSystem)
  const [reportType, setReportType] = useState<ReportType>(initialReport)

  // A water_accountant could previously pick "Donors & Projects" here and get
  // an empty report (RLS returned nothing), which reads as a broken page
  // rather than a permission boundary. Snap to whichever system they can
  // actually see; the <select> below only offers those too. Same treatment
  // /admin/transactions already had — Reports just never got it.
  useEffect(() => {
    if (access.loading) return
    if (system === 'water_supply' && !access.canWaterSupply) setSystem(access.defaultSystem)
    if (system === 'donors_projects' && !access.canDonorsProjects) setSystem(access.defaultSystem)
    if (system === 'marketplace' && !access.canMarketplace) setSystem(access.defaultSystem)
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [access.loading, access.canWaterSupply, access.canDonorsProjects, access.canMarketplace, system])
  const [from, setFrom] = useState(monthStart())
  const [to, setTo] = useState(today())
  const [loading, setLoading] = useState(false)

  const [accounts, setAccounts] = useState<Account[]>([])
  const [headers, setHeaders] = useState<AccountHeader[]>([])
  const [balances, setBalances] = useState<Record<string, LedgerAgg>>({})
  const [consumers, setConsumers] = useState<Record<string, Consumer>>({})
  const [donations, setDonations] = useState<Donation[]>([])
  const [projects, setProjects] = useState<Record<string, string>>({})
  const [projectFilter, setProjectFilter] = useState('')
  const [sectorFilter, setSectorFilter] = useState('')

  const [selectedAccountId, setSelectedAccountId] = useState('')
  const [statementRows, setStatementRows] = useState<LedgerRow[]>([])
  const [statementOpening, setStatementOpening] = useState(0)

  // An internal report -- follows the admin's own chosen language rather
  // than the site's public-document branding default.
  const lang: Lang = isUrdu ? 'ur' : 'en'
  const printRef = useRef<HTMLDivElement>(null)
  const supabase = createClient()

  const load = useCallback(async () => {
    setLoading(true)
    const [accountsRes, headersRes, ledgerRes, consumersRes] = await Promise.all([
      supabase.from('accounts').select('id, code, name, name_ur, type, system, opening_balance, consumer_id').eq('system', system).order('code'),
      supabase.from('account_headers').select('system, code, label').eq('system', system),
      // Aggregated in Postgres (migration 351), not fetched raw and summed
      // client-side — an unbounded select on ledger_entries silently
      // truncates at PostgREST's 1000-row default once the ledger grows
      // past that, with no error, just quietly wrong report totals.
      supabase.from('ledger_account_balances').select('account_id, total_debit, total_credit'),
      supabase.from('consumers').select('consumer_id, name, mobile, sector'),
    ])
    setAccounts(accountsRes.data ?? [])
    setHeaders(headersRes.data ?? [])
    const bMap: Record<string, LedgerAgg> = {}
    ;(ledgerRes.data ?? []).forEach((l: { account_id: string; total_debit: number; total_credit: number }) => {
      bMap[l.account_id] = { account_id: l.account_id, debit: Number(l.total_debit), credit: Number(l.total_credit) }
    })
    setBalances(bMap)
    const cMap: Record<string, Consumer> = {}
    ;(consumersRes.data ?? []).forEach((c) => { cMap[c.consumer_id] = c })
    setConsumers(cMap)

    if (system === 'donors_projects') {
      const [{ data: donationsData }, { data: projectsData }] = await Promise.all([
        // Verified-only — an unconfirmed donation hasn't actually posted to
        // ledger_entries yet (trg_donor_ledger), so counting it here would
        // disagree with the Trial Balance/Balance Sheet on this same page,
        // both of which are ledger-derived. Matches homepage_stats()'s
        // precedent. (Recent Transactions on the finance page deliberately
        // still shows pending ones too, with a Pending badge — that's the
        // operational queue, this is a financial summary.)
        supabase.from('donors').select('id, name, amount_pkr, date, donor_type, project_id, payment_method, voucher_no').eq('is_verified', true).order('date', { ascending: false }),
        supabase.from('projects').select('id, title'),
      ])
      setDonations(donationsData ?? [])
      setProjects(Object.fromEntries((projectsData ?? []).map((p: Project) => [p.id, p.title])))
    }
    setLoading(false)
  }, [system, supabase])

  useEffect(() => { load() }, [load])

  const balanceOf = (a: Account) => {
    const b = balances[a.id]
    const net = b ? b.debit - b.credit : 0
    return creditNormal(a.type) ? a.opening_balance - net : a.opening_balance + net
  }

  const headerLabel = (type: string) => headers.find((h) => h.code === type)?.label ?? type

  const trialBalanceRows = useMemo(() => {
    // A donation posts 3 legs (donor, cash, project), an expense posts 2-3
    // (expense, cash, project again if project-tagged) — 'project' (and
    // 'restricted_fund'/'student'/'institution', the same subsidiary shape
    // elsewhere) is a MEMO leg duplicating money already counted via the
    // real donor/cash or expense/cash pair, not an independent double-entry
    // account. Including it here made the Trial Balance disagree with
    // itself by exactly the net project activity — the Balance Sheet
    // already excludes these same types for the same reason (see its own
    // comment below); the Trial Balance never had the matching exclusion.
    return accounts.filter((a) => !SUBSIDIARY_LEDGER_TYPES.includes(a.type)).map((a) => {
      const bal = balanceOf(a)
      const isDebitNormal = !creditNormal(a.type)
      return {
        account: a,
        debitCol: isDebitNormal && bal > 0 ? bal : (!isDebitNormal && bal < 0 ? -bal : 0),
        creditCol: !isDebitNormal && bal > 0 ? bal : (isDebitNormal && bal < 0 ? -bal : 0),
      }
    })
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [accounts, balances])

  const totalDebitCol = trialBalanceRows.reduce((s, r) => s + r.debitCol, 0)
  const totalCreditCol = trialBalanceRows.reduce((s, r) => s + r.creditCol, 0)

  // As-of-now snapshot (same balanceOf() the Trial Balance already uses — a
  // Balance Sheet is a point-in-time statement, not a date-range one). Consumer
  // receivables are genuine assets (unpaid bills owed to the committee); donor
  // accounts are a subsidiary/memo record of contributions received, not a
  // balance-sheet item, so they're excluded here. Fund Balance is a computed
  // residual (Assets − Liabilities) rather than its own account — the standard
  // simple approach for a non-profit committee instead of a stock-company "equity."
  const balanceSheetData = useMemo(() => {
    // 'collector' = cash currently held by a field collector, awaiting
    // settlement into real Cash-in-Hand/Bank (migration 056) — a genuine
    // asset in the meantime, and was missing from this list, which would have
    // silently understated Total Assets (and the Fund Balance residual) by
    // whatever any collector was currently holding uncleared.
    const assetTypes = ['cash', 'bank', 'asset', 'consumer', 'collector']
    // 'student', 'institution', 'project' and 'restricted_fund' are subsidiary
    // ledgers, deliberately excluded — the expense, receivable and cash
    // accounts already carry the same money once.
    const assets = accounts.filter((a) => assetTypes.includes(a.type)).map((a) => ({ account: a, balance: balanceOf(a) }))
    const liabilities = accounts.filter((a) => a.type === 'liability').map((a) => ({ account: a, balance: balanceOf(a) }))
    const totalAssets = assets.reduce((s, r) => s + r.balance, 0)
    const totalLiabilities = liabilities.reduce((s, r) => s + r.balance, 0)

    // Every project account is a promise: money donors gave FOR that project
    // specifically, sitting inside the Cash figure above but not free to
    // spend on anything else — a positive balance is unspent committed
    // funds, a negative one means the project was spent past what it was
    // ever specifically donated (funded from elsewhere, in effect a loan
    // FROM the general pool TO that project). Cash-in-hand alone made every
    // rupee of it look like free surplus; this is the piece that was
    // missing to tell the two apart. credit-normal here regardless of the
    // shared creditNormal() list above (which governs Trial Balance
    // inclusion, not this) — a project increases on a donation credit,
    // decreases on an expense debit, the same direction as a liability.
    const restrictedFunds = accounts.filter((a) => a.type === 'project').map((a) => {
      const b = balances[a.id]
      const balance = Number(a.opening_balance) + (b ? b.credit - b.debit : 0)
      return { account: a, balance }
    }).sort((a, b) => b.balance - a.balance)
    const totalRestrictedFunds = restrictedFunds.reduce((s, r) => s + r.balance, 0)
    const heldForProjects = restrictedFunds.filter((r) => r.balance > 0).reduce((s, r) => s + r.balance, 0)
    const overspentProjects = restrictedFunds.filter((r) => r.balance < 0).reduce((s, r) => s + r.balance, 0)

    return {
      assets, liabilities, totalAssets, totalLiabilities,
      restrictedFunds, totalRestrictedFunds, heldForProjects, overspentProjects,
      // The real freely-available amount — what "Fund Balance" was silently
      // claiming to be before this existed.
      fundBalance: totalAssets - totalLiabilities - totalRestrictedFunds,
    }
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [accounts, balances])

  const sectors = useMemo(() => {
    const s = new Set(Object.values(consumers).map((c) => c.sector).filter(Boolean) as string[])
    return Array.from(s).sort()
  }, [consumers])

  const consumerOutstanding = useMemo(() => {
    return accounts
      .filter((a) => a.type === 'consumer')
      .map((a) => ({ account: a, balance: balanceOf(a), info: a.consumer_id ? consumers[a.consumer_id] : undefined }))
      .filter((r) => r.balance > 0)
      .filter((r) => !sectorFilter || r.info?.sector === sectorFilter)
      .sort((a, b) => b.balance - a.balance)
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [accounts, balances, consumers, sectorFilter])

  const filteredDonations = useMemo(() => {
    return donations.filter((d) => {
      if (d.date < from || d.date > to) return false
      if (projectFilter && d.project_id !== projectFilter) return false
      return true
    })
  }, [donations, from, to, projectFilter])

  const incomeExpense = useMemo(() => {
    const incomeAccounts = accounts.filter((a) => a.type === 'income')
    const cogsAccount = accounts.find((a) => a.code === cogsCode[system]) ?? null
    const discountAccount = accounts.find((a) => a.code === discountCode[system]) ?? null
    const expenseAccounts = accounts.filter((a) => a.type === 'expense' && a.id !== cogsAccount?.id && a.id !== discountAccount?.id)
    return { incomeAccounts, expenseAccounts, cogsAccount, discountAccount }
  }, [accounts, system])

  const [rangeLedger, setRangeLedger] = useState<Record<string, LedgerAgg>>({})
  useEffect(() => {
    if (reportType !== 'income_expense') return
    (async () => {
      const ids = accounts.filter((a) => a.type === 'income' || a.type === 'expense').map((a) => a.id)
      if (ids.length === 0) { setRangeLedger({}); return }
      const { data } = await supabase.from('ledger_entries').select('account_id, debit, credit').in('account_id', ids).gte('entry_date', from).lte('entry_date', to)
      const m: Record<string, LedgerAgg> = {}
      ;(data ?? []).forEach((l: { account_id: string; debit: number; credit: number }) => {
        const cur = m[l.account_id] ?? { account_id: l.account_id, debit: 0, credit: 0 }
        cur.debit += Number(l.debit); cur.credit += Number(l.credit)
        m[l.account_id] = cur
      })
      setRangeLedger(m)
    })()
  }, [reportType, accounts, from, to, supabase])

  const netCredit = (a: Account) => (rangeLedger[a.id]?.credit ?? 0) - (rangeLedger[a.id]?.debit ?? 0)
  const netDebit = (a: Account) => (rangeLedger[a.id]?.debit ?? 0) - (rangeLedger[a.id]?.credit ?? 0)

  // A donation posts to the donor's own account (type='donor'), never to
  // any 'income'-type account — the "Donations Income" line below was
  // always Rs. 0 and Revenue never reflected real donations at all, so
  // Net Surplus showed nothing but a straight loss every period regardless
  // of how much actually came in. Date-only filtered (not the donor_report
  // tab's own project filter, a control this tab doesn't show).
  const donationsInRange = useMemo(() => donations.filter((d) => d.date >= from && d.date <= to), [donations, from, to])
  const donationsRevenue = donationsInRange.reduce((s, d) => s + Number(d.amount_pkr), 0)

  const grossRevenue = donationsRevenue + incomeExpense.incomeAccounts.reduce((s, a) => s + netCredit(a), 0)
  const discountTotal = incomeExpense.discountAccount ? netDebit(incomeExpense.discountAccount) : 0
  const netRevenue = grossRevenue - discountTotal
  const cogsTotal = incomeExpense.cogsAccount ? netDebit(incomeExpense.cogsAccount) : 0
  const grossProfit = netRevenue - cogsTotal
  const totalExpenseInRange = incomeExpense.expenseAccounts.reduce((s, a) => s + netDebit(a), 0)
  const netSurplus = grossProfit - totalExpenseInRange

  useEffect(() => {
    if (reportType !== 'account_statement' || !selectedAccountId) { setStatementRows([]); return }
    (async () => {
      const acc = accounts.find((a) => a.id === selectedAccountId)
      if (!acc) return
      const [{ data: prior }, { data: range }] = await Promise.all([
        supabase.from('ledger_entries').select('debit, credit').eq('account_id', selectedAccountId).lt('entry_date', from),
        supabase.from('ledger_entries').select('id, entry_date, particular, bill_number, receipt_no, reference_type, reference_id, debit, credit').eq('account_id', selectedAccountId).gte('entry_date', from).lte('entry_date', to).order('entry_date').order('created_at'),
      ])
      const priorNet = (prior ?? []).reduce((s, e) => s + Number(e.debit) - Number(e.credit), 0)
      const isCredit = creditNormal(acc.type)
      setStatementOpening(isCredit ? acc.opening_balance - priorNet : acc.opening_balance + priorNet)

      // A voucher-sourced row (Expense/Income/Transfer/Contra/Withdrawal/Deposit,
      // project_transfer, advance settlement...) only gets a bill_number column
      // on ledger_entries when it's tied to a real bill_id (post_voucher_ledger_
      // legs_base() looks that up once per voucher and copies it onto every leg,
      // migration 264) -- an ordinary voucher with no bill leaves it NULL. Its
      // real, serially-numbered document reference (e.g. DP-EXP-V-0249) lives on
      // the vouchers table's own voucher_no, never on the ledger row directly,
      // which is why "some payments, exp, transfer bill numbers" showed a bare
      // "—" here -- most real vouchers have no bill_id. Same join the account
      // detail page (/admin/accounts/[id]) already does.
      const voucherIds = Array.from(new Set((range ?? [])
        .filter((e) => e.reference_type === 'voucher' && e.reference_id)
        .map((e) => e.reference_id as string)))
      let voucherNoById: Record<string, string | null> = {}
      if (voucherIds.length > 0) {
        const { data: vouchersData } = await supabase.from('vouchers').select('id, voucher_no').in('id', voucherIds)
        voucherNoById = Object.fromEntries((vouchersData ?? []).map((v) => [v.id, v.voucher_no]))
      }

      // A donation ledger row stores reference_type='donation' with reference_id
      // pointing at the donors row, not a vouchers row — its real document number
      // (confirm_donation()'s voucher_no) lives there, never on the ledger row's
      // own bill_number column, which is why every donation showed a bare "—"
      // here. Same gap already fixed on the account detail page (/admin/accounts/[id]).
      const donationIds = Array.from(new Set((range ?? [])
        .filter((e) => e.reference_type === 'donation' && e.reference_id)
        .map((e) => e.reference_id as string)))
      let donationById: Record<string, { voucher_no: string | null; name: string | null; name_ur: string | null }> = {}
      if (donationIds.length > 0) {
        const { data: donationsData } = await supabase.from('donors').select('id, voucher_no, name, name_ur').in('id', donationIds)
        donationById = Object.fromEntries((donationsData ?? []).map((d) => [d.id, { voucher_no: d.voucher_no, name: d.name, name_ur: d.name_ur }]))
      }
      // Same gap as above, same fix as /admin/accounts/[id]: a donation row's
      // particular is a generic "Donation [- Project]" string with no donor
      // name on it anywhere -- only this account_statement report's own
      // donor-only account shows the name in context (its own header), so
      // every other account (the bank, a project, a restricted fund) showed
      // no trace of who actually gave the money. Only worth showing here when
      // the account being viewed ISN'T the donor itself.
      const isDonorAccount = acc.type === 'donor'
      setStatementRows((range ?? []).map((r) => {
        const d = r.reference_id ? donationById[r.reference_id] : undefined
        const v = r.reference_id ? voucherNoById[r.reference_id] : undefined
        return {
          ...r, bill_number: r.bill_number ?? v ?? d?.voucher_no ?? null,
          donor_name: !isDonorAccount ? d?.name ?? null : null,
          donor_name_ur: !isDonorAccount ? d?.name_ur ?? null : null,
        }
      }))
    })()
  }, [reportType, selectedAccountId, from, to, accounts, supabase])

  const selectedAccount = accounts.find((a) => a.id === selectedAccountId)

  // Shared running-balance pass for the account-statement report — both the
  // mobile card list and the desktop table need the exact same per-row
  // running balance and the same closing totals, so it's computed once here
  // instead of twice (which previously meant two separate IIFEs re-deriving
  // isCredit/running from scratch inside the two render paths).
  const statementCalc = useMemo(() => {
    const acc = accounts.find((a) => a.id === selectedAccountId)
    const isCredit = acc ? creditNormal(acc.type) : false
    let running = statementOpening
    const rows = statementRows.map((r) => {
      running += isCredit ? Number(r.credit) - Number(r.debit) : Number(r.debit) - Number(r.credit)
      return { ...r, running }
    })
    const totalDebit = statementRows.reduce((s, r) => s + Number(r.debit), 0)
    const totalCredit = statementRows.reduce((s, r) => s + Number(r.credit), 0)
    const closingBalance = statementOpening + (isCredit ? totalCredit - totalDebit : totalDebit - totalCredit)
    return { rows, totalDebit, totalCredit, closingBalance }
  }, [statementRows, selectedAccountId, accounts, statementOpening])

  const handlePrint = () => {
    if (!printRef.current) return
    // A report table's own wrapper is overflow-x-auto so it can scroll on
    // screen without breaking the page layout -- cloned as-is into the print
    // iframe (a fixed-size static document, no live scrollbar to drag), any
    // column past the visible width was simply clipped off the printed page.
    // Same fix already shipped on the account detail page's own print button.
    const scrollers = Array.from(printRef.current.querySelectorAll<HTMLElement>('.overflow-x-auto'))
    const prevOverflow = scrollers.map((el) => el.style.overflow)
    scrollers.forEach((el) => { el.style.overflow = 'visible' })
    try {
      // An account statement is a statement OF one specific account --
      // labelling it with the whole system ("Donors & Projects") instead of
      // which account it actually is reads as if United Bank's own
      // statement were somehow a donor/project report. Name the account
      // itself here instead, same as the printed heading below.
      const label = reportType === 'account_statement' && selectedAccount
        ? `${reportTypeLabels[reportType]} - ${selectedAccount.name}`
        : `${reportTypeLabels[reportType]} - ${systemLabels[system]}`
      const ok = printNodeInPopup(printRef.current, label)
      if (!ok) toast.error('Please allow pop-ups to print this report')
    } finally {
      scrollers.forEach((el, i) => { el.style.overflow = prevOverflow[i] })
    }
  }

  return (
    <div dir={isUrdu ? 'rtl' : 'ltr'}>
      <div className="flex items-center justify-between gap-3 flex-wrap mb-6 print:hidden">
        <h1 className="font-heading text-[14px] font-bold sm: text-dp-primary">{t('rp.title')}</h1>
        <button onClick={handlePrint} className="filter-btn border border-dp-outline-variant text-dp-on-surface hover:bg-dp-surface-container-low shrink-0">
          <Printer size={15} /> {t('a.print')}
        </button>
      </div>

      {/* Each control gets flex-1 with a sensible minimum so the row fills the
          width on desktop and wraps into clean full-width rows on a phone,
          instead of shrinking to content and stair-stepping. */}
      <div className="bg-white rounded-lg border border-dp-outline-variant p-4 mb-4 flex flex-wrap items-end gap-3 print:hidden">
        <div className="flex-1 min-w-[160px]">
          <label className="block font-sans text-[13px] font-semibold text-dp-on-surface-variant mb-1.5">{t('ac.system')}</label>
          <select value={system} onChange={(e) => setSystem(e.target.value as SystemTab)} className="filter-field">
            {access.canWaterSupply && <option value="water_supply">{t('a.waterSupplySystem')}</option>}
            {access.canDonorsProjects && <option value="donors_projects">{t('a.donorsProjects')}</option>}
            {access.canMarketplace && <option value="marketplace">{t('a.marketplaceSystem')}</option>}
          </select>
        </div>
        <div className="flex-1 min-w-[190px]">
          <label className="block font-sans text-[13px] font-semibold text-dp-on-surface-variant mb-1.5">{t('rp.report')}</label>
          <select value={reportType} onChange={(e) => setReportType(e.target.value as ReportType)} className="filter-field">
            <option value="trial_balance">{t('rp.trialBalance')}</option>
            <option value="balance_sheet">{t('rp.balanceSheet')}</option>
            <option value="income_expense">{t('rp.profitLoss')}</option>
            {system === 'water_supply' && <option value="consumer_outstanding">{t('rp.consumerOutstanding')}</option>}
            {system === 'donors_projects' && <option value="donor_report">{t('rp.donorReport')}</option>}
            <option value="account_statement">{t('rp.statementLookup')}</option>
          </select>
        </div>
        {(reportType === 'income_expense' || reportType === 'donor_report' || reportType === 'account_statement') && (
          <>
            <div className="flex-1 min-w-[140px]">
              <label className="block font-sans text-[13px] font-semibold text-dp-on-surface-variant mb-1.5">{t('a.from')}</label>
              <input type="date" value={from} onChange={(e) => setFrom(e.target.value)} className="filter-field" />
            </div>
            <div className="flex-1 min-w-[140px]">
              <label className="block font-sans text-[13px] font-semibold text-dp-on-surface-variant mb-1.5">{t('rp.to')}</label>
              <input type="date" value={to} onChange={(e) => setTo(e.target.value)} className="filter-field" />
            </div>
          </>
        )}
        {reportType === 'donor_report' && (
          <div className="flex-1 min-w-[170px]">
            <label className="block font-sans text-[13px] font-semibold text-dp-on-surface-variant mb-1.5">{t('w.project')}</label>
            <select value={projectFilter} onChange={(e) => setProjectFilter(e.target.value)} className="filter-field">
              <option value="">{t('rp.allProjects')}</option>
              {Object.entries(projects).map(([id, title]) => <option key={id} value={id}>{title}</option>)}
            </select>
          </div>
        )}
        {reportType === 'consumer_outstanding' && (
          <div className="flex-1 min-w-[150px]">
            <label className="block font-sans text-[13px] font-semibold text-dp-on-surface-variant mb-1.5">{t('w.sector')}</label>
            <select value={sectorFilter} onChange={(e) => setSectorFilter(e.target.value)} className="filter-field">
              <option value="">{t('rp.allSectors')}</option>
              {sectors.map((s) => <option key={s} value={s}>{s}</option>)}
            </select>
          </div>
        )}
        {reportType === 'account_statement' && (
          <div className="flex-1 min-w-[200px]">
            <label className="block font-sans text-[13px] font-semibold text-dp-on-surface-variant mb-1.5">{t('rp.account')}</label>
            <select value={selectedAccountId} onChange={(e) => setSelectedAccountId(e.target.value)} className="filter-field">
              <option value="">{t('rp.selectAccount')}</option>
              {accounts.map((a) => <option key={a.id} value={a.id}>{a.name}</option>)}
            </select>
          </div>
        )}
      </div>

      {loading ? (
        <div className="bg-white rounded-lg border border-dp-outline-variant p-12 text-center text-dp-on-surface-variant font-sans"><LoadingDots /></div>
      ) : (
        <div ref={printRef} dir={lang === 'ur' ? 'rtl' : 'ltr'} style={lang === 'ur' ? { fontFamily: 'var(--font-urdu-ui)' } : undefined}>
          {/* An account statement is a statement OF one specific account --
              every other report type here is genuinely system-wide (Trial
              Balance, P&L...), so the system name belongs in that heading,
              but labelling United Bank's own statement "Donors & Projects"
              said nothing about which account this actually was. Name the
              account instead, once one's picked. */}
          <DocumentHeader
            title={reportType === 'account_statement' && selectedAccount
              ? `${dt(lang, reportTypeDocKeys[reportType])} — ${lang === 'ur' && selectedAccount.name_ur ? selectedAccount.name_ur : selectedAccount.name}`
              : `${dt(lang, reportTypeDocKeys[reportType])} — ${dt(lang, systemLabelKeys[system])}`}
            className="hidden print:block" lang={lang}
          />

          {reportType === 'trial_balance' && (
            <div className="bg-white rounded-lg border border-dp-outline-variant overflow-hidden">
              <div className="overflow-x-auto">
                <table className="w-full text-start min-w-[600px]">
                  <thead>
                    <tr className="text-dp-on-surface-variant text-[12px] font-sans font-bold tracking-[0.05em] border-b border-dp-outline-variant bg-dp-surface-container-low/60">
                      <th className="px-4 py-2.5">{dt(lang, 'account')}</th>
                      <th className="px-4 py-2.5">{dt(lang, 'header')}</th>
                      <th className="px-4 py-2.5 text-end">{dt(lang, 'debit')}</th>
                      <th className="px-4 py-2.5 text-end">{dt(lang, 'credit')}</th>
                    </tr>
                  </thead>
                  <tbody>
                    {trialBalanceRows.map(({ account, debitCol, creditCol }) => (
                      <tr key={account.id} className="font-sans text-[13.5px] border-b border-dp-outline-variant last:border-b-0">
                        <td className="px-4 py-3 font-semibold">{account.name}</td>
                        <td className="px-4 py-3 text-dp-on-surface-variant">{headerLabel(account.type)}</td>
                        <td className="px-4 py-3 text-end">{debitCol > 0 ? fmtAmount(debitCol) : '—'}</td>
                        <td className="px-4 py-3 text-end">{creditCol > 0 ? fmtAmount(creditCol) : '—'}</td>
                      </tr>
                    ))}
                  </tbody>
                  <tfoot>
                    <tr className="font-sans text-[13.5px] font-bold bg-dp-surface-container-low/60 border-t-2 border-dp-outline-variant">
                      <td className="px-4 py-3" colSpan={2}>{dt(lang, 'total')}</td>
                      <td className="px-4 py-3 text-end">{fmtAmount(totalDebitCol)}</td>
                      <td className="px-4 py-3 text-end">{fmtAmount(totalCreditCol)}</td>
                    </tr>
                  </tfoot>
                </table>
              </div>
            </div>
          )}

          {reportType === 'balance_sheet' && (
            <div className="grid grid-cols-1 md:grid-cols-2 gap-5">
              <div className="bg-white rounded-lg border border-dp-outline-variant overflow-hidden">
                <div className="px-4 py-3 bg-dp-surface-container-low/60 border-b border-dp-outline-variant font-sans text-[14px] font-bold">{dt(lang, 'assets')}</div>
                {balanceSheetData.assets.map(({ account, balance }) => (
                  <div key={account.id} className="flex justify-between px-4 py-2.5 border-t border-dp-outline-variant font-sans text-[13.5px]"><span>{account.name}</span><span className="font-semibold">{fmtAmount(balance)}</span></div>
                ))}
                <div className="flex justify-between px-4 py-3 border-t-2 border-dp-outline-variant font-sans text-[14px] font-bold bg-dp-surface-container-low/40"><span>{dt(lang, 'totalAssets')}</span><span>{fmtAmount(balanceSheetData.totalAssets)}</span></div>
              </div>
              <div className="bg-white rounded-lg border border-dp-outline-variant overflow-hidden">
                <div className="px-4 py-3 bg-dp-surface-container-low/60 border-b border-dp-outline-variant font-sans text-[14px] font-bold">{dt(lang, 'liabilities')}</div>
                {balanceSheetData.liabilities.map(({ account, balance }) => (
                  <div key={account.id} className="flex justify-between px-4 py-2.5 border-t border-dp-outline-variant font-sans text-[13.5px]"><span>{account.name}</span><span className="font-semibold">{fmtAmount(balance)}</span></div>
                ))}
                <div className="flex justify-between px-4 py-3 border-t-2 border-dp-outline-variant font-sans text-[14px] font-bold bg-dp-surface-container-low/40"><span>{dt(lang, 'totalLiabilities')}</span><span>{fmtAmount(balanceSheetData.totalLiabilities)}</span></div>
                <div className="flex justify-between px-4 py-3 border-t border-dp-outline-variant font-sans text-[13.5px]"><span className="font-semibold">{dt(lang, 'fundBalance')}</span><span className="font-bold">{fmtAmount(balanceSheetData.fundBalance)}</span></div>
              </div>

              {system === 'donors_projects' && balanceSheetData.restrictedFunds.length > 0 && (
                <div className="md:col-span-2 bg-white rounded-lg border border-dp-outline-variant overflow-hidden">
                  <div className="px-4 py-3 bg-dp-surface-container-low/60 border-b border-dp-outline-variant font-sans text-[14px] font-bold">{dt(lang, 'restrictedProjectFunds')}</div>
                  {balanceSheetData.restrictedFunds.map(({ account, balance }) => (
                    <div key={account.id} className="flex justify-between px-4 py-2.5 border-t border-dp-outline-variant font-sans text-[13.5px]">
                      <span>{account.name}</span>
                      <span className={`font-semibold ${balance < 0 ? 'text-dp-error' : ''}`}>{fmtAmount(balance)}</span>
                    </div>
                  ))}
                  <div className="flex justify-between px-4 py-2.5 border-t border-dp-outline-variant font-sans text-[13.5px] text-dp-on-surface-variant">
                    <span>{dt(lang, 'heldForProjects')}</span><span>{fmtAmount(balanceSheetData.heldForProjects)}</span>
                  </div>
                  <div className="flex justify-between px-4 py-2.5 border-t border-dp-outline-variant font-sans text-[13.5px] text-dp-error">
                    <span>{dt(lang, 'overspentProjects')}</span><span>{fmtAmount(balanceSheetData.overspentProjects)}</span>
                  </div>
                  <div className="flex justify-between px-4 py-3 border-t-2 border-dp-outline-variant font-sans text-[14px] font-bold bg-dp-surface-container-low/40">
                    <span>{dt(lang, 'totalRestrictedFunds')}</span><span>{fmtAmount(balanceSheetData.totalRestrictedFunds)}</span>
                  </div>
                  <p className="px-4 py-2.5 border-t border-dp-outline-variant font-sans text-[12px] text-dp-on-surface-variant">{dt(lang, 'restrictedProjectFundsFootnote')}</p>
                </div>
              )}

              <p className="md:col-span-2 font-sans text-[12px] text-dp-on-surface-variant px-1">{dt(lang, 'fundBalanceFootnote')}</p>
            </div>
          )}

          {reportType === 'income_expense' && (
            <div className="max-w-2xl mx-auto">
              <div className="bg-white rounded-lg border border-dp-outline-variant overflow-hidden">
                <div className="px-4 py-3 bg-dp-surface-container-low/60 border-b border-dp-outline-variant font-sans text-[14px] font-bold">{dt(lang, 'revenue')}</div>
                {system === 'donors_projects' && (
                  <div className="flex justify-between px-4 py-2.5 border-t border-dp-outline-variant font-sans text-[13.5px]"><span>{dt(lang, 'donationsReceived')}</span><span className="font-semibold">{fmtAmount(donationsRevenue)}</span></div>
                )}
                {incomeExpense.incomeAccounts.map((a) => (
                  <div key={a.id} className="flex justify-between px-4 py-2.5 border-t border-dp-outline-variant font-sans text-[13.5px]"><span>{a.name}</span><span className="font-semibold">{fmtAmount(netCredit(a))}</span></div>
                ))}
                <div className="flex justify-between px-4 py-2.5 border-t border-dp-outline-variant font-sans text-[13.5px]"><span>{dt(lang, 'grossRevenue')}</span><span className="font-semibold">{fmtAmount(grossRevenue)}</span></div>
                {discountTotal > 0 && (
                  <div className="flex justify-between px-4 py-2.5 border-t border-dp-outline-variant font-sans text-[13.5px] text-emerald-700"><span>{dt(lang, 'lessDiscountGiven')}</span><span>− {fmtAmount(discountTotal)}</span></div>
                )}
                <div className="flex justify-between px-4 py-3 border-t-2 border-dp-outline-variant font-sans text-[14px] font-bold bg-dp-surface-container-low/40"><span>{dt(lang, 'netRevenue')}</span><span>{fmtAmount(netRevenue)}</span></div>

                {incomeExpense.cogsAccount && (
                  <>
                    <div className="flex justify-between px-4 py-2.5 border-t border-dp-outline-variant font-sans text-[13.5px]"><span>{dt(lang, 'lessCogs')}</span><span>− {fmtAmount(cogsTotal)}</span></div>
                    <div className="flex justify-between px-4 py-3 border-t-2 border-dp-outline-variant font-sans text-[14px] font-bold bg-dp-surface-container-low/40"><span>{dt(lang, 'grossProfit')}</span><span>{fmtAmount(grossProfit)}</span></div>
                  </>
                )}

                <div className="px-4 py-3 bg-dp-surface-container-low/60 border-y border-dp-outline-variant font-sans text-[14px] font-bold">{dt(lang, 'operatingExpenses')}</div>
                {incomeExpense.expenseAccounts.map((a) => (
                  <div key={a.id} className="flex justify-between px-4 py-2.5 border-t border-dp-outline-variant font-sans text-[13.5px]"><span>{a.name}</span><span className="font-semibold">{fmtAmount(netDebit(a))}</span></div>
                ))}
                <div className="flex justify-between px-4 py-3 border-t-2 border-dp-outline-variant font-sans text-[14px] font-bold bg-dp-surface-container-low/40"><span>{dt(lang, 'totalOperatingExpenses')}</span><span>{fmtAmount(totalExpenseInRange)}</span></div>

                <div className="flex justify-between items-center px-4 py-5 border-t-2 border-dp-outline-variant">
                  <span className="font-sans text-[15px] font-bold text-dp-on-surface">{dt(lang, 'netSurplusDeficit')}</span>
                  <span className={`font-heading text-[24px] font-bold ${netSurplus >= 0 ? 'text-dp-primary' : 'text-dp-error'}`}>{fmtAmount(netSurplus)}</span>
                </div>
              </div>
            </div>
          )}

          {reportType === 'consumer_outstanding' && (
            <div className="bg-white rounded-lg border border-dp-outline-variant overflow-hidden">
              <div className="overflow-x-auto">
                <table className="w-full text-start min-w-[500px]">
                  <thead>
                    <tr className="text-dp-on-surface-variant text-[12px] font-sans font-bold tracking-[0.05em] border-b border-dp-outline-variant bg-dp-surface-container-low/60">
                      <th className="px-4 py-2.5">{dt(lang, 'consumer')}</th>
                      <th className="px-4 py-2.5">{dt(lang, 'sector')}</th>
                      <th className="px-4 py-2.5">{dt(lang, 'mobile')}</th>
                      <th className="px-4 py-2.5 text-end">{dt(lang, 'outstanding')}</th>
                      <th className="px-4 py-2.5 text-end print:hidden">{dt(lang, 'statement')}</th>
                    </tr>
                  </thead>
                  <tbody>
                    {consumerOutstanding.length === 0 && <tr><td colSpan={5} className="px-4 py-8 text-center text-dp-on-surface-variant font-sans">{dt(lang, 'noOutstandingBalances')}</td></tr>}
                    {consumerOutstanding.map(({ account, balance, info }) => (
                      <tr key={account.id} className="font-sans text-[13.5px] border-b border-dp-outline-variant last:border-b-0">
                        <td className="px-4 py-3 font-semibold">{account.name}</td>
                        <td className="px-4 py-3 text-dp-on-surface-variant">{info?.sector ?? '—'}</td>
                        <td className="px-4 py-3 text-dp-on-surface-variant">{info?.mobile ?? '—'}</td>
                        <td className="px-4 py-3 text-end font-bold text-dp-error">{fmtAmount(balance)}</td>
                        <td className="px-4 py-3 text-end print:hidden">
                          <Link href={`/admin/accounts/${account.id}`} className="inline-flex items-center gap-1 text-dp-secondary font-semibold hover:underline">
                            <ExternalLink size={13} /> {dt(lang, 'view')}
                          </Link>
                        </td>
                      </tr>
                    ))}
                  </tbody>
                  {consumerOutstanding.length > 0 && (
                    <tfoot>
                      <tr className="font-sans text-[13.5px] font-bold bg-dp-surface-container-low/60 border-t-2 border-dp-outline-variant">
                        <td className="px-4 py-3" colSpan={3}>{dt(lang, 'totalOutstanding')}</td>
                        <td className="px-4 py-3 text-end">{fmtAmount(consumerOutstanding.reduce((s, r) => s + r.balance, 0))}</td>
                        <td className="px-4 py-3 print:hidden"></td>
                      </tr>
                    </tfoot>
                  )}
                </table>
              </div>
            </div>
          )}

          {reportType === 'donor_report' && (
            <div className="bg-white rounded-lg border border-dp-outline-variant overflow-hidden">
              <div className="overflow-x-auto">
                <table className="w-full text-start min-w-[650px]">
                  <thead>
                    <tr className="text-dp-on-surface-variant text-[12px] font-sans font-bold tracking-[0.05em] border-b border-dp-outline-variant bg-dp-surface-container-low/60">
                      <th className="px-4 py-2.5 w-[85px]">{dt(lang, 'date')}</th>
                      <th className="px-4 py-2.5 w-[95px]">{dt(lang, 'receiptHash')}</th>
                      <th className="px-4 py-2.5">{dt(lang, 'donor')}</th>
                      <th className="px-4 py-2.5">{dt(lang, 'project')}</th>
                      <th className="px-4 py-2.5 w-[90px]">{dt(lang, 'method')}</th>
                      <th className="px-4 py-2.5 text-end w-[110px]">{dt(lang, 'amount')}</th>
                    </tr>
                  </thead>
                  <tbody>
                    {filteredDonations.length === 0 && <tr><td colSpan={6} className="px-4 py-8 text-center text-dp-on-surface-variant font-sans">{dt(lang, 'noDonationsInPeriod')}</td></tr>}
                    {filteredDonations.map((d) => (
                      <tr key={d.id} className="font-sans text-[13.5px] border-b border-dp-outline-variant last:border-b-0">
                        <td className="px-4 py-3 whitespace-nowrap">{new Date(d.date).toLocaleDateString('en-GB')}</td>
                        <td className="px-4 py-3 whitespace-nowrap text-dp-on-surface-variant">{d.voucher_no ?? '—'}</td>
                        <td className="px-4 py-3 font-semibold">{d.name}</td>
                        <td className="px-4 py-3 text-dp-on-surface-variant">{d.project_id ? projects[d.project_id] ?? '—' : '—'}</td>
                        <td className="px-4 py-3 text-dp-on-surface-variant">{d.payment_method ?? '—'}</td>
                        <td className="px-4 py-3 text-end font-bold">{fmtAmount(d.amount_pkr)}</td>
                      </tr>
                    ))}
                  </tbody>
                  {filteredDonations.length > 0 && (
                    <tfoot>
                      <tr className="font-sans text-[13.5px] font-bold bg-dp-surface-container-low/60 border-t-2 border-dp-outline-variant">
                        <td className="px-4 py-3" colSpan={5}>{dt(lang, 'total')}</td>
                        <td className="px-4 py-3 text-end">{fmtAmount(filteredDonations.reduce((s, d) => s + Number(d.amount_pkr), 0))}</td>
                      </tr>
                    </tfoot>
                  )}
                </table>
              </div>
            </div>
          )}

          {reportType === 'account_statement' && (
            <div className="bg-white rounded-lg border border-dp-outline-variant overflow-hidden">
              {!selectedAccountId ? (
                <div className="px-4 py-12 text-center text-dp-on-surface-variant font-sans">{dt(lang, 'selectAccountToView')}</div>
              ) : (
                <>
                  {/* Moved out of the filter bar's own cramped flex row, where it
                      shared space with 4 other filters and the account select
                      itself -- it kept wrapping onto its own line under the
                      select at ordinary widths (worse under Urdu's RTL flip),
                      reading as if the select had jumped position. It only
                      makes sense once an account is actually picked, so it
                      belongs with the statement it opens, not the picker. */}
                  <div className="flex justify-end px-4 py-2.5 border-b border-dp-outline-variant bg-dp-surface-container-low/40 print:hidden">
                    <Link href={`/admin/accounts/${selectedAccountId}`} className="flex items-center gap-1.5 font-sans text-[12px] font-semibold text-dp-secondary hover:underline">
                      <ExternalLink size={13} /> {t('rp.openInChart')}
                    </Link>
                  </div>
                  {/* Mobile card list — this report's only layout used to be the
                      desktop table below wrapped in overflow-x-auto, which on a
                      phone showed just the first ~2 columns (date, particular)
                      with Bill#/Debit/Credit/Balance scrolled off to the right
                      with no visible scrollbar hint — reading as if this "bank
                      statement" had no amounts at all. Same per-row card pattern
                      the Chart of Accounts statement page already uses. */}
                  <div className="md:hidden print:hidden divide-y divide-dp-outline-variant">
                    <div className="p-4 bg-dp-surface-container-low/30">
                      <p className="font-sans text-[12px] text-dp-on-surface-variant">{dt(lang, 'openingBalance')}</p>
                      <p className="font-sans text-[15px] font-bold text-dp-on-surface mt-0.5 ltr-num">{fmtAmount(statementOpening)}</p>
                    </div>
                    {/* Real report, 2026-12-07: dense single-block-per-row shape
                        matching the Chart of Accounts statement's own mobile
                        row (px-4 py-2.5, no extra line-spacing between the
                        date/amount header and the narration below it). */}
                    {statementCalc.rows.map((r) => (
                      <div key={r.id} className="px-4 py-2.5">
                        <div className="flex items-start justify-between gap-3">
                          <p className="font-sans text-[12px] text-dp-on-surface-variant ltr-num">{new Date(r.entry_date).toLocaleDateString('en-GB')}</p>
                          <div className="text-end shrink-0">
                            {(() => {
                              // Same debit/credit-normal split used for the running balance
                              // (statementCalc above) -- without this, a deposit and a
                              // withdrawal rendered as the same flat black number, which is
                              // exactly the "doesn't look like a bank statement" gap.
                              const moneyIn = selectedAccount && creditNormal(selectedAccount.type) ? r.credit > 0 : r.debit > 0
                              const amt = r.debit > 0 ? r.debit : r.credit > 0 ? r.credit : 0
                              return (
                                <p className={`font-sans text-[15px] font-bold whitespace-nowrap ${amt === 0 ? 'text-dp-on-surface' : moneyIn ? 'text-emerald-600' : 'text-dp-error'}`}>
                                  {/* ltr-num on the inner span, not this <p> -- .ltr-num is
                                      display:inline-block (globals.css), which turned this and
                                      the balance <p> below it into adjacent inline-block
                                      siblings that flowed onto the same line instead of
                                      stacking, exactly like two words in a sentence. A real
                                      report, 2026-12-07: looked like the two numbers got
                                      smashed together on one row. */}
                                  <span className="ltr-num">{amt === 0 ? '—' : `${moneyIn ? '+' : '-'}${fmtAmount(amt)}`}</span>
                                </p>
                              )
                            })()}
                            <p className="font-sans text-[11.5px] text-dp-on-surface-variant whitespace-nowrap mt-0.5">{dt(lang, 'balance')}: <span className="ltr-num">{fmtAmount(r.running)}</span></p>
                          </div>
                        </div>
                        <p className="font-sans text-[13.5px] text-dp-on-surface mt-1" style={{ unicodeBidi: 'isolate' }}>
                          {translateParticular(r.particular, t, isUrdu)}
                          {r.donor_name && (
                            <span className="block text-[12px] text-dp-on-surface-variant mt-0.5">{isUrdu && r.donor_name_ur ? r.donor_name_ur : r.donor_name}</span>
                          )}
                        </p>
                        <p className="font-mono text-[11.5px] text-dp-on-surface-variant mt-0.5 ltr-num">
                          {r.bill_number ?? '—'}
                          {r.receipt_no && <span className="ms-1">· {dt(lang, 'receiptHash')}{r.receipt_no}</span>}
                        </p>
                      </div>
                    ))}
                    {statementRows.length === 0 && (
                      <div className="p-8 text-center text-dp-on-surface-variant font-sans text-[14px]">{dt(lang, 'noTransactionsInPeriod')}</div>
                    )}
                    {statementRows.length > 0 && (
                      <div className="p-4 bg-dp-surface-container-low/60 border-t-2 border-dp-outline-variant">
                        <p className="font-sans text-[12px] font-bold text-dp-on-surface">{dt(lang, 'total')} / {dt(lang, 'closingBalance')}</p>
                        <div className="flex items-center justify-between mt-1">
                          <p className="font-sans text-[12px] text-dp-on-surface-variant ltr-num">{dt(lang, 'debit')}: <span className="font-bold text-dp-on-surface">{fmtAmount(statementCalc.totalDebit)}</span></p>
                          <p className="font-sans text-[12px] text-dp-on-surface-variant ltr-num">{dt(lang, 'credit')}: <span className="font-bold text-dp-on-surface">{fmtAmount(statementCalc.totalCredit)}</span></p>
                        </div>
                        <p className="font-sans text-[14px] font-bold text-dp-primary mt-1.5 ltr-num">{dt(lang, 'balance')}: {fmtAmount(statementCalc.closingBalance)}</p>
                      </div>
                    )}
                  </div>

                  <div className="hidden md:block print:block overflow-x-auto">
                  {/* Fixed layout via <colgroup> (not just <th> widths) --
                      more reliable across engines, including the Android
                      WebView this app also runs in, than relying on the
                      first-row cells alone. Real report, 2026-09-28: once
                      donation rows actually carry a voucher number (see the
                      reference_type='donation' lookup above), "DP-INC-V-0123"
                      at 12px mono needs ~125px to sit on one line -- the old
                      110px column forced it onto one nowrap line wider than
                      its box, which bled into the neighbouring columns and
                      made the whole row look like particular had shrunk.
                      Bumped to 150px and dropped whitespace-nowrap so an
                      unusually long number wraps instead of overflowing. */}
                  {/* Real report, 2026-09-28 (round 2): even after the previous
                      widening pass, particular was still only left ~155px
                      (700 total minus the other five columns) -- nowhere near
                      enough for a donation particular with an embedded Urdu
                      project title, which wrapped across 3+ lines and read as
                      "not displaying correctly." The numeric columns don't
                      need anywhere near 100px for real amounts on this
                      committee's books; trimmed those and gave nearly all of
                      it back to particular (now ~270px at the 760px floor,
                      more on an actual printed page). */}
                  {/* Round 3: table-layout:fixed means the global print
                      min-width rule (globals.css) can't rescue these columns
                      the way it does for auto-layout tables elsewhere --
                      widened debit/credit/balance directly so a real 8-figure
                      balance (Rs. 10,000,000+) still fits on one line, and
                      bumped the floor to 900px so particular keeps well over
                      double any single amount column's width. */}
                  {/* Round 4, real report 2026-12-06: px widths above were
                      fine at the 925px screen floor but meant nothing once
                      print forced this table down to a real page's ~750px --
                      fixed layout holds every px column to its exact value
                      regardless of the table's actual resolved width, so
                      particular (the only unconstrained column) got squeezed
                      to almost nothing and wrapped one word per line. % widths
                      scale WITH the table instead of fighting it. Kept the
                      exact same ratio the 110/150/120/120/135px floor above
                      already proved out on screen (just expressed as a % of
                      that same 925px) rather than inventing a new split --
                      same columns, same relative room, whether the table
                      ends up 925px on screen or ~750px on a printed page. */}
                  <table className="w-full text-start min-w-[925px] [table-layout:fixed]">
                    <colgroup>
                      <col className="w-[12%]" />
                      <col />
                      <col className="w-[16%]" />
                      <col className="w-[13%]" />
                      <col className="w-[13%]" />
                      <col className="w-[15%]" />
                    </colgroup>
                    <thead>
                      <tr className="text-dp-on-surface-variant text-[12px] font-sans font-bold tracking-[0.05em] border-b border-dp-outline-variant bg-dp-surface-container-low/60">
                        <th className="px-4 py-2.5">{dt(lang, 'date')}</th>
                        <th className="px-4 py-2.5">{dt(lang, 'particular')}</th>
                        <th className="px-4 py-2.5">{dt(lang, 'billHash')}</th>
                        <th className="px-4 py-2.5 text-end">{dt(lang, 'debit')}</th>
                        <th className="px-4 py-2.5 text-end">{dt(lang, 'credit')}</th>
                        <th className="px-4 py-2.5 text-end">{dt(lang, 'balance')}</th>
                      </tr>
                    </thead>
                    <tbody>
                      <tr className="font-sans text-[13.5px] bg-dp-surface-container-low/30">
                        <td className="px-4 py-2.5" colSpan={5}>{dt(lang, 'openingBalance')}</td>
                        <td className="px-4 py-2.5 text-end font-bold">{fmtAmount(statementOpening)}</td>
                      </tr>
                      {statementCalc.rows.map((r) => {
                          return (
                            <tr key={r.id} className="font-sans text-[13.5px] border-b border-dp-outline-variant last:border-b-0">
                              <td className="ps-4 pe-6 py-3 whitespace-nowrap">{new Date(r.entry_date).toLocaleDateString('en-GB')}</td>
                              {/* ps-6 (not px-4) on this cell -- a real report, 2026-09-28: an Urdu
                                  particular that wraps onto a second line was reading as if it sat
                                  almost under the date column, with barely any visible gap between
                                  them in English mode. Extra start-padding here, matching the pe-6
                                  added to the date cell above, so the two columns are unmistakably
                                  separated regardless of how a wrapped RTL line happens to lay out.
                                  unicode-bidi:isolate (no dir="auto") -- a project title is very often
                                  typed in Urdu even while the admin is in English mode, and since the
                                  "Donation - " prefix no longer stands in front of it (stripped in
                                  translateParticular), this cell can now start directly with an Urdu
                                  character. dir="auto" was resolving the WHOLE cell to RTL off that
                                  first character -- right-aligning Urdu-titled rows even in an
                                  English-mode, dir="ltr" table (real report, 2026-09-28). Fixed dir
                                  (inherited from the table, so start=left in English mode, right in
                                  Urdu mode, matching every other column) keeps alignment correct;
                                  isolate still keeps the Urdu run's own internal word order from being
                                  affected by that surrounding direction once it wraps across lines. */}
                              <td className="ps-6 pe-4 py-3" style={{ unicodeBidi: 'isolate' }}>
                                {translateParticular(r.particular, t, isUrdu)}
                                {r.donor_name && (
                                  <span className="block text-[11.5px] text-dp-on-surface-variant mt-0.5">{isUrdu && r.donor_name_ur ? r.donor_name_ur : r.donor_name}</span>
                                )}
                              </td>
                              <td className="px-4 py-3 font-mono text-[12px] text-dp-on-surface-variant">
                                {r.bill_number ?? '—'}
                                {r.receipt_no && <span className="block text-dp-secondary">{dt(lang, 'receiptHash')}{r.receipt_no}</span>}
                              </td>
                              <td className="px-4 py-3 text-end">{r.debit > 0 ? fmtAmount(r.debit) : '—'}</td>
                              <td className="px-4 py-3 text-end">{r.credit > 0 ? fmtAmount(r.credit) : '—'}</td>
                              <td className="px-4 py-3 text-end font-bold">{fmtAmount(r.running)}</td>
                            </tr>
                          )
                        })}
                      {statementRows.length === 0 && <tr><td colSpan={6} className="px-4 py-8 text-center text-dp-on-surface-variant font-sans">{dt(lang, 'noTransactionsInPeriod')}</td></tr>}
                    </tbody>
                    {statementRows.length > 0 && (
                      <tfoot>
                        <tr className="font-sans text-[13.5px] font-bold bg-dp-surface-container-low/60 border-t-2 border-dp-outline-variant">
                          <td className="px-4 py-3" colSpan={3}>{dt(lang, 'total')} / {dt(lang, 'closingBalance')}</td>
                          <td className="px-4 py-3 text-end">{fmtAmount(statementCalc.totalDebit)}</td>
                          <td className="px-4 py-3 text-end">{fmtAmount(statementCalc.totalCredit)}</td>
                          <td className="px-4 py-3 text-end">{fmtAmount(statementCalc.closingBalance)}</td>
                        </tr>
                      </tfoot>
                    )}
                  </table>
                  </div>
                </>
              )}
            </div>
          )}

          <DocumentFooter lang={lang} />
        </div>
      )}
    </div>
  )
}
