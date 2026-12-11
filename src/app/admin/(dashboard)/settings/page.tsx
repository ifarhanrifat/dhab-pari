'use client'
import { useEffect, useState } from 'react'
import { createClient } from '@/lib/supabase/client'
import { Save, PlusCircle, Trash2, Pencil, X, Check, Bell, MessageCircle, ShieldCheck, MessageSquareWarning, AlertTriangle, Copy, MessageSquareText, Building2, Wallet, FileText, MapPin, Heart, HandHeart, HelpCircle, ClipboardList, Award, ChevronDown, ChevronRight, ChevronLeft, Languages, Printer } from 'lucide-react'
import { toast } from 'sonner'
import { friendlyError } from '@/lib/errors'
import { ImageUpload } from '@/components/admin/ImageUpload'
import { ConfirmDialog } from '@/components/admin/ConfirmDialog'
import type { ManagementContact } from '@/lib/branding'
import { TEMPLATE_KEYS } from '@/lib/messageTemplates'
import { useSite } from '@/components/layout/SiteProvider'
import { useSystemAccess } from '@/hooks/useSystemAccess'
import { MODULES } from '@/lib/constants'
import { LanguageSettings } from '@/components/admin/LanguageSettings'
import { useLocale } from '@/lib/i18n/LocaleProvider'
import { WELFARE_CARD_KEYS, WELFARE_CARD_FIELDS } from '@/lib/welfareCardContent'
import { POOL_GUIDE_ITEMS, POOL_GUIDE_INTRO_KEYS, poolItemFields, ZAKAT_GUIDE_KEYS } from '@/lib/portalGuideContent'
import { ADMIN_GUIDE_SECTIONS, adminGuideKeys } from '@/lib/adminGuideContent'

const fieldsFor = (card: string) => WELFARE_CARD_FIELDS.map((f) => `${card}_${f}`)
// The multi-line fields among the welfare-card keys — tab/cta/stat labels
// are short enough for a single-line input, the rest read better as a
// textarea.
const WELFARE_LONG_FIELDS = WELFARE_CARD_KEYS.flatMap((card) =>
  ['headline_ur', 'motto_en', 'motto_ur', 'body_en', 'body_ur', 'how_en', 'how_ur'].map((f) => `${card}_${f}`))
// Same idea for the portal guide keys — every field except the two
// question-title fields is a sentence or more.
const PORTAL_GUIDE_LONG_FIELDS = [
  'pool_promise_urdu_line', 'pool_promise_en', 'pool_promise_ur',
  ...POOL_GUIDE_ITEMS.flatMap((item) => [`pool_how_${item}_urdu_line`, `pool_how_${item}_answer_en`, `pool_how_${item}_answer_ur`]),
  'pzk_blurb_en', 'pzk_blurb_ur', 'pzk_why_urdu_line', 'pzk_why_english_line',
]
// The admin-side Kafalat/Wazifa/Esal-e-Sawab guides — only the body fields
// are long; toggle labels and section titles are one short line each.
const ADMIN_GUIDE_LONG_FIELDS = (Object.keys(ADMIN_GUIDE_SECTIONS) as (keyof typeof ADMIN_GUIDE_SECTIONS)[])
  .flatMap((mod) => ADMIN_GUIDE_SECTIONS[mod].flatMap((s) => [`${mod}_guide_${s}_body_en`, `${mod}_guide_${s}_body_ur`]))

interface Setting { id: string; key: string; value: string | null; description: string | null }
interface Sector { id: string; name: string; display_order: number }
interface NotificationPref { event_type: string; label: string; whatsapp_enabled: boolean; popup_enabled: boolean }
interface MessageTemplate { key: string; label: string; body: string }
interface EligibleApprover { id: string; full_name: string }
interface ApproverStat { admin_user_id: string; full_name: string; pending_count: number; approved_count: number; rejected_count: number; overridden_count: number }

const approvalSystems: { key: 'water_supply' | 'donors_projects'; label: string }[] = [
  { key: 'water_supply', label: 'Water Supply' },
  { key: 'donors_projects', label: 'Donors & Projects' },
]

const approvalTypes: { key: 'expense' | 'withdrawal' | 'purchase'; label: string }[] = [
  { key: 'expense', label: 'Expenses (incl. salary)' },
  { key: 'withdrawal', label: 'Cash Withdrawals' },
  { key: 'purchase', label: 'Purchases' },
]

// Values are i18n keys — resolved via tr() at render time (module scope has
// no useLocale()).
const invoiceTemplates: { id: string; labelKey: string; blurbKey: string }[] = [
  { id: 'universal', labelKey: 'st.tpl.universal.label', blurbKey: 'st.tpl.universal.blurb' },
  { id: 'classic', labelKey: 'st.tpl.classic.label', blurbKey: 'st.tpl.classic.blurb' },
  { id: 'modern', labelKey: 'st.tpl.modern.label', blurbKey: 'st.tpl.modern.blurb' },
  { id: 'minimal', labelKey: 'st.tpl.minimal.label', blurbKey: 'st.tpl.minimal.blurb' },
  { id: 'detailed', labelKey: 'st.tpl.detailed.label', blurbKey: 'st.tpl.detailed.blurb' },
  { id: 'compact', labelKey: 'st.tpl.compact.label', blurbKey: 'st.tpl.compact.blurb' },
  { id: 'ledger', labelKey: 'st.tpl.ledger.label', blurbKey: 'st.tpl.ledger.blurb' },
  { id: 'cardSections', labelKey: 'st.tpl.cardSections.label', blurbKey: 'st.tpl.cardSections.blurb' },
  { id: 'boldBand', labelKey: 'st.tpl.boldBand.label', blurbKey: 'st.tpl.boldBand.blurb' },
  { id: 'twoColumn', labelKey: 'st.tpl.twoColumn.label', blurbKey: 'st.tpl.twoColumn.blurb' },
  { id: 'statement', labelKey: 'st.tpl.statement.label', blurbKey: 'st.tpl.statement.blurb' },
]

type SettingsCategory = 'general' | 'payments' | 'language' | 'printing' | 'documents' | 'donorTemplates' | 'welfareCards' | 'portalGuides' | 'adminGuides' | 'donorBadges' | 'connections' | 'approvals' | 'danger'

// Grouped by which part of the system each one belongs to, so a village that
// runs only water supply — or only donations — sees a settings screen with
// nothing in it belonging to a module they do not have. The `system` field is
// what does that filtering; `group` is only the heading it sits under.
// label/blurb/group are i18n keys — resolved via tr() at render time (module
// scope has no useLocale()). group doubles as a dedup key for the section
// headings, which works the same whether it holds a literal string or a key.
const CATEGORIES: {
  id: SettingsCategory
  labelKey: string
  icon: typeof Building2
  groupKey: string
  blurbKey: string
  system?: 'water_supply' | 'donors_projects'
}[] = [
  { id: 'general', labelKey: 'st.cat.general.label', icon: Building2, groupKey: 'st.group.committee',
    blurbKey: 'st.cat.general.blurb' },
  { id: 'payments', labelKey: 'st.cat.payments.label', icon: Wallet, groupKey: 'st.group.committee',
    blurbKey: 'st.cat.payments.blurb' },
  { id: 'language', labelKey: 'st.cat.language.label', icon: Languages, groupKey: 'st.group.committee',
    blurbKey: 'st.cat.language.blurb' },
  // Type sizes and label language are one setting for both systems, so they
  // belong under Committee rather than inside either system's own tab. They
  // used to sit in the water supply's Documents tab alongside the donor
  // print-format control, which is why nobody could find either one.
  { id: 'printing', labelKey: 'st.cat.printing.label', icon: Printer, groupKey: 'st.group.committee',
    blurbKey: 'st.cat.printing.blurb' },

  { id: 'connections', labelKey: 'st.cat.connections.label', icon: MapPin, groupKey: 'st.group.waterSupply', system: 'water_supply',
    blurbKey: 'st.cat.connections.blurb' },
  { id: 'documents', labelKey: 'st.cat.documents.label', icon: FileText, groupKey: 'st.group.waterSupply', system: 'water_supply',
    blurbKey: 'st.cat.documents.blurb' },

  { id: 'donorTemplates', labelKey: 'st.cat.donorTemplates.label', icon: Heart, groupKey: 'st.group.donorsProjects', system: 'donors_projects',
    blurbKey: 'st.cat.donorTemplates.blurb' },
  { id: 'welfareCards', labelKey: 'st.cat.welfareCards.label', icon: HandHeart, groupKey: 'st.group.donorsProjects', system: 'donors_projects',
    blurbKey: 'st.cat.welfareCards.blurb' },
  { id: 'portalGuides', labelKey: 'st.cat.portalGuides.label', icon: HelpCircle, groupKey: 'st.group.donorsProjects', system: 'donors_projects',
    blurbKey: 'st.cat.portalGuides.blurb' },
  { id: 'adminGuides', labelKey: 'st.cat.adminGuides.label', icon: ClipboardList, groupKey: 'st.group.donorsProjects', system: 'donors_projects',
    blurbKey: 'st.cat.adminGuides.blurb' },
  { id: 'donorBadges', labelKey: 'st.cat.donorBadges.label', icon: Award, groupKey: 'st.group.donorsProjects', system: 'donors_projects',
    blurbKey: 'st.cat.donorBadges.blurb' },

  { id: 'approvals', labelKey: 'st.cat.approvals.label', icon: ShieldCheck, groupKey: 'st.group.system',
    blurbKey: 'st.cat.approvals.blurb' },
  { id: 'danger', labelKey: 'st.cat.danger.label', icon: AlertTriangle, groupKey: 'st.group.system',
    blurbKey: 'st.cat.danger.blurb' },
]

// The 10 belt-fx-* classes in globals.css, plus 'none' -- shared by all
// four belt_style_* keys below rather than repeated per select.
const BELT_STYLE_OPTIONS: { value: string; labelKey: string }[] = [
  { value: 'none', labelKey: 'st.belt.none' },
  { value: 'pulse', labelKey: 'st.belt.pulse' },
  { value: 'blink', labelKey: 'st.belt.blink' },
  { value: 'glow', labelKey: 'st.belt.glow' },
  { value: 'shimmer', labelKey: 'st.belt.shimmer' },
  { value: 'gradient', labelKey: 'st.belt.gradient' },
  { value: 'flash', labelKey: 'st.belt.flash' },
  { value: 'glitch', labelKey: 'st.belt.glitch' },
  { value: 'bounce', labelKey: 'st.belt.bounce' },
  { value: 'fire', labelKey: 'st.belt.fire' },
  { value: 'underline', labelKey: 'st.belt.underline' },
]

// labelKey is an i18n key — resolved via tr() at render time (module scope
// has no useLocale()).
const settingGroups: { labelKey: string; description?: string; keys: string[]; category: SettingsCategory }[] = [
  { labelKey: 'st.grp.displayLanguage', keys: ['display_language'], category: 'general' },
  { labelKey: 'st.grp.whatsapp', keys: ['whatsapp_number', 'whatsapp_link'], category: 'payments' },
  {
    labelKey: 'st.grp.donorPaymentAccounts', keys: [
      'donor_enable_bank', 'donor_enable_cash',
      'donor_jazzcash_number', 'donor_jazzcash_name', 'donor_easypaisa_number', 'donor_easypaisa_name',
      'donor_bank_name', 'donor_bank_account_title', 'donor_bank_account_number', 'donor_bank_iban',
      'donor_bank_branch', 'donor_bank_branch_code',
    ], category: 'payments',
  },
  {
    labelKey: 'st.grp.waterPaymentAccounts', keys: [
      'water_enable_jazzcash', 'water_enable_easypaisa', 'water_enable_bank', 'water_enable_cash',
      'water_jazzcash_number', 'water_jazzcash_name', 'water_easypaisa_number', 'water_easypaisa_name',
      'water_bank_name', 'water_bank_account_title', 'water_bank_account_number', 'water_bank_iban',
      'water_bank_branch', 'water_bank_branch_code',
    ], category: 'payments',
  },
  { labelKey: 'st.grp.office', keys: ['office_hours', 'contact_email', 'water_walkin_info_en', 'water_walkin_info_ur'], category: 'general' },
  {
    labelKey: 'st.grp.beltStyles', description: 'st.grp.beltStyles.desc', keys: [
      'belt_style_weather', 'belt_style_emergency', 'belt_style_ilan', 'belt_style_paid_ilan',
    ], category: 'general',
  },
  // One group per audience, in the tab that audience actually lives in.
  // These were a single "Universal Slip" group inside the water supply's
  // Documents tab — so the DONOR print format was set from a water supply
  // screen, and the shared type sizes looked like water supply settings.
  {
    labelKey: 'st.grp.slipShared', description: 'st.grp.slipShared.desc', keys: [
      'slip_display_mode', 'slip_font_heading', 'slip_font_body', 'slip_font_footer',
    ],
    category: 'printing',
  },
  {
    labelKey: 'st.grp.waterPrinter', description: 'st.grp.waterPrinter.desc', keys: [
      'slip_format_water', 'slip_thermal_width_water',
    ],
    category: 'documents',
  },
  {
    labelKey: 'st.grp.donorPrinter', description: 'st.grp.donorPrinter.desc', keys: [
      'slip_format_donor', 'slip_thermal_width_donor',
    ],
    category: 'donorTemplates',
  },
  {
    labelKey: 'st.grp.invoiceFooter', description: 'st.grp.invoiceFooter.desc', keys: [
      'helpline_numbers', 'helpline_label_en', 'helpline_label_ur',
      'footer_complaint_number', 'complaint_label_en', 'complaint_label_ur',
      'invoice_instructions', 'receipt_fund_note',
      'footer_facebook_link', 'footer_whatsapp_group_link', 'footer_whatsapp_chat',
      'footer_projects_link', 'footer_donation_link', 'footer_website_link',
      'footer_suggestions_link', 'footer_complaints_link',
    ],
    category: 'documents',
  },
  {
    labelKey: 'st.grp.donorInvoiceFooter', description: 'st.grp.donorInvoiceFooter.desc', keys: [
      'donor_helpline_numbers', 'donor_helpline_label_en', 'donor_helpline_label_ur',
      'donor_footer_complaint_number', 'donor_complaint_label_en', 'donor_complaint_label_ur',
      'donor_invoice_instructions', 'donor_receipt_fund_note',
      'donor_footer_facebook_link', 'donor_footer_whatsapp_group_link', 'donor_footer_projects_link', 'donor_footer_donation_link',
      'donor_footer_website_link', 'donor_footer_whatsapp_chat',
      'donor_footer_suggestions_link', 'donor_footer_complaints_link',
    ],
    category: 'donorTemplates',
  },
  {
    labelKey: 'st.grp.recurringPolicy', keys: [
      'recurring_policy_ur', 'recurring_policy_en',
    ],
    category: 'donorTemplates',
  },
  {
    labelKey: 'st.grp.publisherRules', keys: [
      'publisher_guidelines_version', 'publisher_guidelines_ur', 'publisher_guidelines_en',
    ],
    category: 'documents',
  },
  // Real report, 2026-09-25: the public About page's history paragraphs got
  // real Urdu translations, but about_text/vision/mission never had an _ur
  // counterpart at all -- so a site set to Urdu still showed these three in
  // plain English, with the trailing English punctuation visibly
  // bidi-reordered inside the page's RTL paragraph context (a stray "."
  // appearing before the sentence instead of after it).
  { labelKey: 'st.grp.about', keys: ['about_text', 'about_text_ur', 'vision', 'vision_ur', 'mission', 'mission_ur', 'village_history_p1', 'village_history_p1_ur', 'village_history_p2', 'village_history_p2_ur'], category: 'general' },
  // Migration 307 — every word on the four homepage welfare cards. One
  // group per card so each opens/collapses on its own rather than one
  // 60-field wall; fieldsFor(card) keeps the four in the same order the
  // card itself renders them in (see WelfareCards.tsx).
  { labelKey: 'st.grp.zakatCard', keys: fieldsFor('zakat'), category: 'welfareCards' },
  { labelKey: 'st.grp.kafalatCard', keys: fieldsFor('kafalat'), category: 'welfareCards' },
  { labelKey: 'st.grp.wazifaCard', keys: fieldsFor('wazifa'), category: 'welfareCards' },
  { labelKey: 'st.grp.esalCard', keys: fieldsFor('esal'), category: 'welfareCards' },
  // Migration 308 — the sponsorship-pool guide shared by the Kafalat,
  // Wazifa and Esal-e-Sawab portal pages (one group per question, so this
  // isn't a single 30-field wall), plus the Zakat portal page's own guide.
  { labelKey: 'st.grp.poolGuideIntro', keys: POOL_GUIDE_INTRO_KEYS, category: 'portalGuides' },
  { labelKey: 'st.grp.poolGuideWhat', keys: poolItemFields('what'), category: 'portalGuides' },
  { labelKey: 'st.grp.poolGuideAmount', keys: poolItemFields('amount'), category: 'portalGuides' },
  { labelKey: 'st.grp.poolGuideWhen', keys: poolItemFields('when'), category: 'portalGuides' },
  { labelKey: 'st.grp.poolGuideStop', keys: poolItemFields('stop'), category: 'portalGuides' },
  { labelKey: 'st.grp.poolGuideShort', keys: poolItemFields('short'), category: 'portalGuides' },
  { labelKey: 'st.grp.poolGuidePrivacy', keys: poolItemFields('privacy'), category: 'portalGuides' },
  { labelKey: 'st.grp.zakatGuide', keys: ZAKAT_GUIDE_KEYS, category: 'portalGuides' },
  // Migration 309 — each module's own "How this works" admin panel, one
  // group per module (unlike the portal's shared pool guide, these three
  // don't repeat each other).
  { labelKey: 'st.grp.kfAdminGuide', keys: adminGuideKeys('kf'), category: 'adminGuides' },
  { labelKey: 'st.grp.wzAdminGuide', keys: adminGuideKeys('wz'), category: 'adminGuides' },
  { labelKey: 'st.grp.esAdminGuide', keys: adminGuideKeys('es'), category: 'adminGuides' },
  // Migration 310 — the 4 earned badge tiers' PKR thresholds. The 5th tier,
  // Sarchashma (Wellspring), is never amount-based — granted by hand from
  // /admin/donor-badges instead.
  { labelKey: 'st.grp.donorBadgeThresholds', keys: ['badge_tier1_amount', 'badge_tier2_amount', 'badge_tier3_amount', 'badge_tier4_amount', 'project_early_access_hours'], category: 'donorBadges' },
  { labelKey: 'st.grp.reminders', keys: ['defaulter_restore_fee'], category: 'connections' },
  { labelKey: 'st.grp.newConnectionCharges', keys: ['connection_plumber_charge', 'connection_digging_charge', 'connection_security_deposit'], category: 'connections' },
]

// Every field on this page used to be titled by its own database key,
// shouted — DONOR_RECEIPT_FUND_NOTE. That is fine for a developer and
// useless to the committee member who has a misprinted receipt in his hand
// and is hunting for the thing that produced it. These are the receipt and
// printer fields, named the way the person changing them would describe
// them; everything else still falls back to the key.
const FIELD_LABELS: Record<string, string> = {
  village_history_p1: 'Village History — paragraph 1 (English)',
  village_history_p1_ur: 'Village History — paragraph 1 (Urdu)',
  village_history_p2: 'Village History — paragraph 2 (English)',
  village_history_p2_ur: 'Village History — paragraph 2 (Urdu)',
  belt_style_weather: 'Weather alert badge style',
  belt_style_emergency: 'Emergency badge style',
  belt_style_ilan: 'Committee notice badge style',
  belt_style_paid_ilan: 'Sponsored/paid ad badge style',
  contact_email: 'Contact email — public water bill page',
  project_early_access_hours: 'Gold+ donor early access (hours) — newly-upcoming projects stay visible only to Gold/Platinum/Diamond/Royal Patron donors for this long before everyone else can see them',
  donor_enable_bank: 'Bank Transfer — offer to donors',
  donor_enable_cash: 'Cash — offer to donors',
  water_enable_jazzcash: 'JazzCash — offer to water consumers',
  water_enable_easypaisa: 'Easypaisa — offer to water consumers',
  water_enable_bank: 'Bank Transfer — offer to water consumers',
  water_enable_cash: 'Cash — offer to water consumers',
  water_walkin_info_en: 'Walk-in payment address & hours (English) — public water bill page',
  water_walkin_info_ur: 'Walk-in payment address & hours (Urdu) — public water bill page',
  about_text: 'About paragraph (English) — public About page',
  about_text_ur: 'About paragraph (Urdu) — public About page',
  vision: 'Vision statement (English)',
  vision_ur: 'Vision statement (Urdu)',
  mission: 'Mission statement (English)',
  mission_ur: 'Mission statement (Urdu)',

  slip_display_mode: 'Label language on receipts',
  slip_font_heading: 'Heading size',
  slip_font_body: 'Body size',
  slip_font_footer: 'Footer size',
  slip_format_water: 'Default print target — water supply',
  slip_format_donor: 'Default print target — donor receipts',
  slip_thermal_width_water: 'Thermal roll width — water supply',
  slip_thermal_width_donor: 'Thermal roll width — donor receipts',

  helpline_numbers: 'Helpline number(s) — water supply receipts',
  helpline_label_en: 'Helpline wording (English) — water supply',
  helpline_label_ur: 'Helpline wording (Urdu) — water supply',
  footer_complaint_number: 'Complaint number — water supply receipts',
  complaint_label_en: 'Complaint wording (English) — water supply',
  complaint_label_ur: 'Complaint wording (Urdu) — water supply',
  invoice_instructions: 'Instructions paragraph — water supply receipts',
  receipt_fund_note: 'Fund note — water supply receipts',

  donor_helpline_numbers: 'Helpline number(s) — donor receipts',
  donor_helpline_label_en: 'Helpline wording (English) — donor receipts',
  donor_helpline_label_ur: 'Helpline wording (Urdu) — donor receipts',
  donor_footer_complaint_number: 'Complaint number — donor receipts',
  donor_complaint_label_en: 'Complaint wording (English) — donor receipts',
  donor_complaint_label_ur: 'Complaint wording (Urdu) — donor receipts',
  donor_invoice_instructions: 'Instructions paragraph — donor receipts',
  donor_receipt_fund_note: 'Fund note — donor receipts',
}

// Migration 171 seeded this wording and it has since been cleared in
// production, so donor receipts print no fund note at all. It is offered as a
// one-click restore rather than written back by a migration: the field is
// admin-editable, and quietly re-filling prose somebody may have deleted on
// purpose is not a fix, it is a second bug.
const FUND_NOTE_SUGGESTION = 'اگر آپ کے ریکارڈ کے مطابق رقم اس رسید یا کل فنڈ سے مطابقت نہیں رکھتی تو براہ کرم ہماری ہیلپ لائن پر کال یا واٹس ایپ کریں۔'

const emptyContact: ManagementContact = { name: '', designation: '', whatsapp: '' }

// Every settings section used to be an always-open card, so a category like
// "Documents & Templates" was one long unbroken scroll and finding anything
// meant hunting. Each section is now a collapsible card with a chevron; the
// first section of a category opens by default so the page never looks empty.
function SettingsSection({
  title, icon: Icon, description, defaultOpen = false, children,
}: {
  title: string
  icon?: typeof Building2
  description?: string
  defaultOpen?: boolean
  children: React.ReactNode
}) {
  const [open, setOpen] = useState(defaultOpen)
  return (
    <div className="bg-white border border-dp-outline-variant rounded-lg overflow-hidden">
      <button
        onClick={() => setOpen((o) => !o)}
        aria-expanded={open}
        className="w-full flex items-center justify-between gap-3 px-5 sm:px-6 py-4 text-start cursor-pointer hover:bg-dp-surface-container-low/60 transition-colors"
      >
        <span className="flex items-center gap-2.5 min-w-0">
          {Icon && <Icon size={17} className="text-dp-secondary shrink-0" />}
          <span className="font-sans text-[16px] sm:text-[17px] font-semibold text-dp-primary truncate">{title}</span>
        </span>
        <ChevronDown size={18} className={`shrink-0 text-dp-on-surface-variant transition-transform ${open ? 'rotate-180' : ''}`} />
      </button>
      {open && (
        <div className="px-5 sm:px-6 pb-6 pt-1 border-t border-dp-outline-variant">
          {description && <p className="font-sans text-[12.5px] text-dp-on-surface-variant mb-4 mt-3">{description}</p>}
          <div className={description ? '' : 'mt-4'}>{children}</div>
        </div>
      )}
    </div>
  )
}

export default function AdminSettingsPage() {
  const { t: tr, isUrdu } = useLocale()
  const site = useSite()
  const [settings, setSettings] = useState<Setting[]>([])
  const [loading, setLoading] = useState(true)
  const [saving, setSaving] = useState(false)
  const [values, setValues] = useState<Record<string, string>>({})
  const [sectors, setSectors] = useState<Sector[]>([])
  const [newSectorName, setNewSectorName] = useState('')
  const [editingSector, setEditingSector] = useState<string | null>(null)
  const [editingSectorName, setEditingSectorName] = useState('')
  const [confirmDeleteSector, setConfirmDeleteSector] = useState<string | null>(null)
  const [notifPrefs, setNotifPrefs] = useState<NotificationPref[]>([])
  const [eligibleApprovers, setEligibleApprovers] = useState<Record<string, EligibleApprover[]>>({})
  const [activeApproverIds, setActiveApproverIds] = useState<Record<string, Set<string>>>({})
  const [approverStats, setApproverStats] = useState<Record<string, ApproverStat[]>>({})
  const [typeSettings, setTypeSettings] = useState<Record<string, Record<string, boolean>>>({})
  const [eligibleHandlers, setEligibleHandlers] = useState<Record<string, EligibleApprover[]>>({})
  const [activeHandlerIds, setActiveHandlerIds] = useState<Record<string, Set<string>>>({})
  const [managementContacts, setManagementContacts] = useState<ManagementContact[]>([])
  const [newContact, setNewContact] = useState<ManagementContact>(emptyContact)
  const [editingContactIdx, setEditingContactIdx] = useState<number | null>(null)
  const [editingContact, setEditingContact] = useState<ManagementContact>(emptyContact)
  // Donor Templates' own Management Contacts list — separate from the
  // shared one above, same shape/handlers, shown only on donor receipts.
  const [donorManagementContacts, setDonorManagementContacts] = useState<ManagementContact[]>([])
  const [newDonorContact, setNewDonorContact] = useState<ManagementContact>(emptyContact)
  const [editingDonorContactIdx, setEditingDonorContactIdx] = useState<number | null>(null)
  const [editingDonorContact, setEditingDonorContact] = useState<ManagementContact>(emptyContact)
  const [resetSystem, setResetSystem] = useState<'water_supply' | 'donors_projects' | null>(null)
  const [resetConfirmText, setResetConfirmText] = useState('')
  const [resetting, setResetting] = useState(false)
  // Migration 313 — the companion reset for everything reset_accounting_system
  // doesn't touch: projects, Kafalat/Wazifa/Zakat/Esal-e-Sawab data, the
  // needs register, and shared-pool pledges. Separate confirm-text state
  // since it isn't system-scoped like the two above.
  const [welfareResetOpen, setWelfareResetOpen] = useState(false)
  const [welfareResetConfirmText, setWelfareResetConfirmText] = useState('')
  const [welfareResetting, setWelfareResetting] = useState(false)
  // Migration 318 — everything neither reset above touches: Meetings &
  // Agenda, reminders, employees, suggestions, complaints, the news
  // ticker, appeals, notifications, blood donors, job listings, monthly
  // closing reports, and the audit log.
  const [opsResetOpen, setOpsResetOpen] = useState(false)
  const [opsResetConfirmText, setOpsResetConfirmText] = useState('')
  const [opsResetting, setOpsResetting] = useState(false)
  const [templates, setTemplates] = useState<MessageTemplate[]>([])
  const [savingTemplate, setSavingTemplate] = useState<string | null>(null)
  const [activeCategory, setActiveCategory] = useState<SettingsCategory>('general')
  // On a phone the category list is the whole screen until one is picked, the
  // way a settings app works — the old horizontal strip of seven tabs meant
  // the later ones were permanently off-screen and never found.
  const [mobileMenuOpen, setMobileMenuOpen] = useState(true)
  const access = useSystemAccess()

  const visibleCategories = CATEGORIES.filter((c) => {
    if (c.system === 'water_supply') return MODULES.waterSupply && (access.loading || access.canWaterSupply)
    if (c.system === 'donors_projects') return MODULES.donors && (access.loading || access.canDonorsProjects)
    return true
  })

  // If the open category belongs to a module this user cannot see, fall back
  // rather than rendering a panel they should not be looking at.
  useEffect(() => {
    if (access.loading) return
    if (!visibleCategories.some((c) => c.id === activeCategory)) setActiveCategory('general')
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [access.loading, access.canWaterSupply, access.canDonorsProjects])
  const supabase = createClient()

  const resetLabel = (sys: 'water_supply' | 'donors_projects') => (sys === 'water_supply' ? 'WATER SUPPLY' : 'DONORS PROJECTS')

  const handleReset = async (system: 'water_supply' | 'donors_projects') => {
    setResetting(true)
    const { error } = await supabase.rpc('reset_accounting_system', { p_system: system })
    setResetting(false)
    if (error) { toast.error(friendlyError(error)); return }
    toast.success(`${system === 'water_supply' ? tr('a.waterSupply') : tr('a.donorsProjects')} ${tr('st.accountingReset')}`)
    setResetSystem(null)
    setResetConfirmText('')
  }

  const handleWelfareReset = async () => {
    setWelfareResetting(true)
    const { error } = await supabase.rpc('reset_welfare_and_projects_data')
    setWelfareResetting(false)
    if (error) { toast.error(friendlyError(error)); return }
    toast.success(tr('st.welfareResetDone'))
    setWelfareResetOpen(false)
    setWelfareResetConfirmText('')
  }

  const handleOpsReset = async () => {
    setOpsResetting(true)
    const { error } = await supabase.rpc('reset_operational_data')
    setOpsResetting(false)
    if (error) { toast.error(friendlyError(error)); return }
    toast.success(tr('st.opsResetDone'))
    setOpsResetOpen(false)
    setOpsResetConfirmText('')
  }

  const loadSectors = async () => {
    const { data } = await supabase.from('sectors').select('*').order('display_order').order('name')
    setSectors(data ?? [])
  }

  const loadNotifPrefs = async () => {
    const { data } = await supabase.from('notification_preferences').select('*').order('event_type')
    setNotifPrefs(data ?? [])
  }

  const loadTemplates = async () => {
    const { data } = await supabase.from('message_templates').select('*').order('key')
    setTemplates(data ?? [])
  }

  const saveTemplate = async (key: string) => {
    const t = templates.find((x) => x.key === key)
    if (!t) return
    setSavingTemplate(key)
    const { error } = await supabase.from('message_templates').update({ body: t.body, updated_at: new Date().toISOString() }).eq('key', key)
    setSavingTemplate(null)
    if (error) { toast.error(friendlyError(error)); return }
    toast.success(tr('st.templateSaved'))
  }

  const copyToken = (token: string) => {
    navigator.clipboard.writeText(token)
    toast.success(`${tr('st.copiedPrefix')} ${token}`)
  }

  const loadApprovers = async () => {
    const eligible: Record<string, EligibleApprover[]> = {}
    const active: Record<string, Set<string>> = {}
    const stats: Record<string, ApproverStat[]> = {}
    for (const s of approvalSystems) {
      const [{ data: roster }, { data: current }, { data: approverStatsRes }] = await Promise.all([
        supabase.rpc('get_approvers_roster', { p_system: s.key }),
        supabase.from('approval_approvers').select('admin_user_id').eq('system', s.key).eq('is_active', true),
        supabase.rpc('get_approver_stats', { p_system: s.key }),
      ])
      eligible[s.key] = roster ?? []
      active[s.key] = new Set((current ?? []).map((c) => c.admin_user_id))
      stats[s.key] = approverStatsRes ?? []
    }
    setEligibleApprovers(eligible)
    setActiveApproverIds(active)
    setApproverStats(stats)
  }

  const loadTypeSettings = async () => {
    const { data } = await supabase.from('approval_type_settings').select('*')
    const grouped: Record<string, Record<string, boolean>> = {}
    for (const row of data ?? []) {
      (grouped[row.system] ??= {})[row.transaction_type] = row.requires_approval
    }
    setTypeSettings(grouped)
  }

  const toggleApprover = async (system: string, adminUserId: string, isActive: boolean) => {
    const next = new Set(activeApproverIds[system] ?? [])
    if (isActive) next.delete(adminUserId); else next.add(adminUserId)
    setActiveApproverIds({ ...activeApproverIds, [system]: next })

    if (isActive) {
      const { error } = await supabase.from('approval_approvers').update({ is_active: false }).eq('system', system).eq('admin_user_id', adminUserId)
      if (error) { toast.error(friendlyError(error)); loadApprovers(); return }
    } else {
      const { error } = await supabase.from('approval_approvers').upsert(
        { system, admin_user_id: adminUserId, is_active: true },
        { onConflict: 'system,admin_user_id' }
      )
      if (error) { toast.error(friendlyError(error)); loadApprovers(); return }
    }
    toast.success(isActive ? tr('st.approverRemoved') : tr('st.approverAdded'))
    loadApprovers()
  }

  const toggleTypeRequirement = async (system: string, type: string, current: boolean) => {
    setTypeSettings({ ...typeSettings, [system]: { ...typeSettings[system], [type]: !current } })
    const { error } = await supabase.from('approval_type_settings').update({ requires_approval: !current, updated_at: new Date().toISOString() }).eq('system', system).eq('transaction_type', type)
    if (error) { toast.error(friendlyError(error)); loadTypeSettings(); return }
  }

  const loadHandlers = async () => {
    const eligible: Record<string, EligibleApprover[]> = {}
    const active: Record<string, Set<string>> = {}
    for (const s of approvalSystems) {
      const [{ data: roster }, { data: current }] = await Promise.all([
        supabase.rpc('get_approvers_roster', { p_system: s.key }),
        supabase.from('complaint_handlers').select('admin_user_id').eq('system', s.key).eq('is_active', true),
      ])
      eligible[s.key] = roster ?? []
      active[s.key] = new Set((current ?? []).map((c) => c.admin_user_id))
    }
    setEligibleHandlers(eligible)
    setActiveHandlerIds(active)
  }

  const toggleHandler = async (system: string, adminUserId: string, isActive: boolean) => {
    const next = new Set(activeHandlerIds[system] ?? [])
    if (isActive) next.delete(adminUserId); else next.add(adminUserId)
    setActiveHandlerIds({ ...activeHandlerIds, [system]: next })

    if (isActive) {
      const { error } = await supabase.from('complaint_handlers').update({ is_active: false }).eq('system', system).eq('admin_user_id', adminUserId)
      if (error) { toast.error(friendlyError(error)); loadHandlers(); return }
    } else {
      const { error } = await supabase.from('complaint_handlers').upsert(
        { system, admin_user_id: adminUserId, is_active: true },
        { onConflict: 'system,admin_user_id' }
      )
      if (error) { toast.error(friendlyError(error)); loadHandlers(); return }
    }
    toast.success(isActive ? tr('st.handlerRemoved') : tr('st.handlerAdded'))
  }

  const toggleNotifChannel = async (eventType: string, channel: 'whatsapp_enabled' | 'popup_enabled', current: boolean) => {
    setNotifPrefs((cur) => cur.map((p) => (p.event_type === eventType ? { ...p, [channel]: !current } : p)))
    const { error } = await supabase.from('notification_preferences').update({ [channel]: !current, updated_at: new Date().toISOString() }).eq('event_type', eventType)
    if (error) { toast.error(friendlyError(error)); loadNotifPrefs(); return }
  }

  useEffect(() => {
    supabase.from('site_settings').select('*').order('key').then(({ data }) => {
      const s = data ?? []
      setSettings(s)
      const v: Record<string, string> = {}
      s.forEach((setting) => { v[setting.key] = setting.value ?? '' })
      setValues(v)
      if (v.footer_management_contacts) {
        try { setManagementContacts(JSON.parse(v.footer_management_contacts)) } catch { setManagementContacts([]) }
      }
      if (v.donor_footer_management_contacts) {
        try { setDonorManagementContacts(JSON.parse(v.donor_footer_management_contacts)) } catch { setDonorManagementContacts([]) }
      }
      setLoading(false)
    })
    loadSectors()
    loadNotifPrefs()
    loadApprovers()
    loadTypeSettings()
    loadHandlers()
    loadTemplates()
  }, []) // eslint-disable-line react-hooks/exhaustive-deps

  const addSector = async () => {
    if (!newSectorName.trim()) { toast.error(tr('st.sectorNameRequired')); return }
    const { error } = await supabase.from('sectors').insert({ name: newSectorName.trim() })
    if (error) { toast.error(friendlyError(error)); return }
    toast.success(tr('st.sectorAdded'))
    setNewSectorName('')
    loadSectors()
  }

  const renameSector = async (id: string) => {
    if (!editingSectorName.trim()) { toast.error(tr('st.sectorNameRequired')); return }
    // Goes through the RPC, not a direct update — a sector is stored as a
    // plain matching string on 9 other tables (consumers, portal_users,
    // projects...), not a foreign key, so the rename has to cascade there
    // too or every existing record still carries the old name.
    const { error } = await supabase.rpc('rename_sector', { p_id: id, p_new_name: editingSectorName.trim() })
    if (error) { toast.error(friendlyError(error)); return }
    toast.success(tr('st.sectorRenamed'))
    setEditingSector(null)
    loadSectors()
  }

  const deleteSector = async () => {
    if (!confirmDeleteSector) return
    const { error } = await supabase.from('sectors').delete().eq('id', confirmDeleteSector)
    if (error) { toast.error(friendlyError(error)); setConfirmDeleteSector(null); return }
    toast.success(tr('st.sectorDeleted'))
    setConfirmDeleteSector(null)
    loadSectors()
  }

  const addContact = () => {
    if (!newContact.name.trim()) { toast.error(tr('st.contactNameRequired')); return }
    setManagementContacts([...managementContacts, { ...newContact }])
    setNewContact(emptyContact)
  }

  const removeContact = (idx: number) => {
    setManagementContacts(managementContacts.filter((_, i) => i !== idx))
  }

  const saveEditingContact = (idx: number) => {
    if (!editingContact.name.trim()) { toast.error(tr('st.contactNameRequired')); return }
    setManagementContacts(managementContacts.map((c, i) => (i === idx ? { ...editingContact } : c)))
    setEditingContactIdx(null)
  }

  const addDonorContact = () => {
    if (!newDonorContact.name.trim()) { toast.error(tr('st.contactNameRequired')); return }
    setDonorManagementContacts([...donorManagementContacts, { ...newDonorContact }])
    setNewDonorContact(emptyContact)
  }

  const removeDonorContact = (idx: number) => {
    setDonorManagementContacts(donorManagementContacts.filter((_, i) => i !== idx))
  }

  const saveEditingDonorContact = (idx: number) => {
    if (!editingDonorContact.name.trim()) { toast.error(tr('st.contactNameRequired')); return }
    setDonorManagementContacts(donorManagementContacts.map((c, i) => (i === idx ? { ...editingDonorContact } : c)))
    setEditingDonorContactIdx(null)
  }

  const saveAll = async () => {
    setSaving(true)
    const finalValues = {
      ...values,
      footer_management_contacts: JSON.stringify(managementContacts),
      donor_footer_management_contacts: JSON.stringify(donorManagementContacts),
    }
    const updates = Object.entries(finalValues).map(([key, value]) =>
      supabase.from('site_settings').update({ value, updated_at: new Date().toISOString() }).eq('key', key)
    )
    await Promise.all(updates)
    setValues(finalValues)
    toast.success(tr('st.settingsSaved'))
    setSaving(false)
  }

  if (loading) return <div className="text-center py-12 text-dp-on-surface-variant">{tr('st.loading')}</div>

  // Renders the generic key/value cards for whichever settingGroups belong to
  // a category — shared across every category tab that has any, instead of
  // repeating this block per tab.
  // Categories that render bespoke sections above their generic settingGroups
  // — there the first *visible* card is one of those, so the first generic
  // group shouldn't also auto-open (two open cards looks arbitrary).
  const hasBespokeSectionAbove = (category: SettingsCategory) =>
    category === 'general' || category === 'documents' || category === 'donorTemplates' || category === 'connections'

  const renderSettingGroups = (category: SettingsCategory) => (
    <>
      {settingGroups.filter((g) => g.category === category).map((group, groupIdx) => (
        <SettingsSection
          key={group.labelKey}
          title={tr(group.labelKey)}
          description={group.description ? tr(group.description) : undefined}
          defaultOpen={groupIdx === 0 && !hasBespokeSectionAbove(category)}
        >
          <div className="space-y-4">
            {group.keys.map((key) => {
              const setting = settings.find((s) => s.key === key)
              const isLong = ['about_text', 'about_text_ur', 'vision', 'vision_ur', 'mission', 'mission_ur', 'invoice_instructions', 'donor_invoice_instructions', 'receipt_fund_note', 'donor_receipt_fund_note', 'publisher_guidelines_ur', 'publisher_guidelines_en', 'recurring_policy_ur', 'recurring_policy_en', 'water_walkin_info_en', 'water_walkin_info_ur', 'village_history_p1', 'village_history_p1_ur', 'village_history_p2', 'village_history_p2_ur'].includes(key) || WELFARE_LONG_FIELDS.includes(key) || PORTAL_GUIDE_LONG_FIELDS.includes(key) || ADMIN_GUIDE_LONG_FIELDS.includes(key)
              return (
                <div key={key}>
                  <label className="block font-sans mb-2">
                    <span className="text-[14px] font-semibold text-dp-on-surface">
                      {FIELD_LABELS[key] ?? key.replace(/_/g, ' ').toUpperCase()}
                    </span>
                    {setting?.description && (
                      <span className="block font-normal text-[12px] text-dp-on-surface-variant mt-0.5">{setting.description}</span>
                    )}
                  </label>
                  {key.startsWith('belt_style_') ? (
                    <div className="flex items-center gap-3">
                      <select value={values[key] || 'none'} onChange={(e) => setValues({ ...values, [key]: e.target.value })} className="input-field flex-1">
                        {BELT_STYLE_OPTIONS.map((o) => <option key={o.value} value={o.value}>{tr(o.labelKey)}</option>)}
                      </select>
                      <span className={`shrink-0 inline-flex items-center px-3 py-1.5 rounded-full bg-dp-primary text-white text-[11px] font-black tracking-[0.06em] ${(values[key] && values[key] !== 'none') ? `belt-fx-${values[key]}` : ''}`}>
                        {tr('st.belt.preview')}
                      </span>
                    </div>
                  ) : key === 'slip_display_mode' ? (
                    <>
                      <select value={values[key] || 'both'} onChange={(e) => setValues({ ...values, [key]: e.target.value })} className="input-field">
                        <option value="both">{tr('st.bothLangs')}</option>
                        <option value="en">{tr('st.englishOnly')}</option>
                        <option value="ur">{tr('st.urduOnly')}</option>
                      </select>
                      <p className="font-sans text-[12px] text-dp-on-surface-variant mt-2">
                        Applies to the Universal Slip. &ldquo;Both&rdquo; prints each label in English and Urdu together (Donation Received / عطیہ وصولی) so neither language has to give up its slot. Names, amounts and anything typed in always print exactly as entered.
                      </p>
                    </>
                  ) : key === 'slip_format_water' || key === 'slip_format_donor' ? (
                    <>
                      <select value={values[key] || 'a4'} onChange={(e) => setValues({ ...values, [key]: e.target.value })} className="input-field">
                        <option value="a4">A4 printer / PDF</option>
                        <option value="thermal">{tr('st.thermal')}</option>
                      </select>
                      <p className="font-sans text-[12px] text-dp-on-surface-variant mt-2">
                        Which target is pre-selected when a {key === 'slip_format_donor' ? 'donor' : 'consumer'} slip is opened. Whoever is printing can still switch it on the slip itself.
                      </p>
                    </>
                  ) : key === 'slip_thermal_width_water' || key === 'slip_thermal_width_donor' ? (
                    <>
                      <select value={values[key] || '58'} onChange={(e) => setValues({ ...values, [key]: e.target.value })} className="input-field">
                        <option value="58">58 mm roll (small — the usual pocket printer)</option>
                        <option value="80">80 mm roll (wide)</option>
                      </select>
                      <p className="font-sans text-[12px] text-dp-on-surface-variant mt-2">
                        Set this to the paper your Bluetooth printer actually takes — it is printed on the roll or its box. The slip is built at the exact printable width of that roll, so if a printout comes out cramped, cut off at the right, or shrunk in the middle of the paper, this is the setting to change. Type size does not change with it; only how much fits on a line.
                      </p>
                    </>
                  ) : key.startsWith('slip_font_') ? (
                    <div className="flex items-center gap-3">
                      <input
                        type="number" min={8} max={48}
                        value={values[key] ?? ''}
                        onChange={(e) => setValues({ ...values, [key]: e.target.value })}
                        className="input-field max-w-[120px]"
                      />
                      <span className="font-sans text-[12px] text-dp-on-surface-variant">px</span>
                      <span
                        className="font-sans text-dp-on-surface truncate"
                        style={{ fontSize: Math.min(Math.max(Number(values[key]) || 14, 8), 48) }}
                      >
                        {tr('st.sample')}
                      </span>
                    </div>
                  ) : key === 'display_language' ? (
                    <>
                      <select
                        value={values[key] || 'en'}
                        onChange={(e) => setValues({ ...values, [key]: e.target.value })}
                        className="input-field"
                      >
                        <option value="en">{tr('st.english')}</option>
                        <option value="ur">{tr('st.urdu')}</option>
                      </select>
                      <p className="font-sans text-[12px] text-dp-on-surface-variant mt-2">
                        When set to Urdu, every bill, receipt, voucher, printable statement/register, and report switches to Urdu — labels, headings, and table columns. Company name/email and any name or note actually typed in (consumer names, particulars, etc.) always stay exactly as entered, in whichever script was used.
                      </p>
                    </>
                  ) : key.startsWith('water_enable_') || key.startsWith('donor_enable_') ? (
                    // Real ask, 2026-09-29: every payment method (JazzCash,
                    // Easypaisa, Bank, Cash) always showed as an option on
                    // every donor/water payment page, whether or not the
                    // committee actually wanted to offer it. Unset (no row
                    // yet, or blank) means enabled — matches how every
                    // method has always behaved, so nothing changes for
                    // anyone until a box is actually unchecked.
                    <label className="flex items-center gap-2 cursor-pointer">
                      <input
                        type="checkbox"
                        checked={values[key] !== 'false'}
                        onChange={(e) => setValues({ ...values, [key]: e.target.checked ? 'true' : 'false' })}
                        className="accent-dp-secondary"
                      />
                      <span className="font-sans text-[13.5px] text-dp-on-surface">{tr('st.offerThisMethod')}</span>
                    </label>
                  ) : isLong ? (
                    <>
                      <textarea
                        value={values[key] ?? ''}
                        onChange={(e) => setValues({ ...values, [key]: e.target.value })}
                        rows={key.startsWith('publisher_guidelines') || key.startsWith('recurring_policy') ? 14 : 3}
                        dir={key.endsWith('_ur') || /[\u0600-\u06FF]/.test(values[key] ?? '') ? 'rtl' : 'ltr'}
                        className="input-field resize-y"
                      />
                      {(key === 'receipt_fund_note' || key === 'donor_receipt_fund_note') && !values[key]?.trim() && (
                        <div className="mt-2 rounded-lg border border-dp-outline-variant bg-dp-surface-container-low/60 px-3 py-2.5">
                          <p className="font-sans text-[12px] text-dp-on-surface-variant">
                            Nothing prints here while this is empty. Suggested wording:
                          </p>
                          <p dir="rtl" className="font-urdu text-[13px] text-dp-on-surface mt-1.5 leading-loose">{FUND_NOTE_SUGGESTION}</p>
                          <button
                            type="button"
                            onClick={() => setValues({ ...values, [key]: FUND_NOTE_SUGGESTION })}
                            className="mt-2 px-3 py-1.5 rounded-md border border-dp-outline-variant font-sans text-[11px] font-semibold text-dp-secondary hover:bg-white cursor-pointer"
                          >
                            Use this wording
                          </button>
                        </div>
                      )}
                    </>
                  ) : (
                    <input
                      type="text"
                      value={values[key] ?? ''}
                      onChange={(e) => setValues({ ...values, [key]: e.target.value })}
                      className="input-field"
                    />
                  )}
                </div>
              )
            })}
          </div>
        </SettingsSection>
      ))}
    </>
  )

  return (
    // No root dir="rtl" here (unlike a couple of pages that were fully
    // converted to logical CSS properties and need the real mirror) — this
    // page still has plain ml-/pl-/text-left-style classes throughout, and
    // the category nav's flex-row order is one of them: under dir="rtl" the
    // browser mirrors flex-row automatically, so the nav silently jumped to
    // the right instead of staying put on the left. Soft fix like the rest
    // of the admin pages — translate the text, leave the layout alone.
    <div>
      <div dir={isUrdu ? 'rtl' : 'ltr'} className="flex items-center justify-between mb-6 flex-wrap gap-3">
        <div>
          <h1 className="font-heading text-[14px] font-bold text-dp-primary">{tr('st.title')}</h1>
          <p className="font-sans text-[13px] text-dp-on-surface-variant mt-0.5">{tr('st.saveBlurb')}</p>
        </div>
        <button onClick={saveAll} disabled={saving} className="flex items-center gap-2 px-6 py-2 bg-dp-secondary text-white rounded-lg font-sans text-[11px] font-semibold cursor-pointer hover:bg-dp-primary transition-all disabled:opacity-50 shrink-0">
          <Save size={16} /> {saving ? tr('action.saving') : tr('st.saveAll')}
        </button>
      </div>

      <div className="flex flex-col md:flex-row gap-6 items-start">
        {/* Category navigation.
            Desktop: a grouped sidebar, so "which module does this belong to" is
            visible at a glance.
            Mobile: the list IS the screen until something is picked, then it is
            replaced by that section with a back arrow — the previous horizontal
            strip pushed four of the seven tabs off the edge where nobody found
            them. */}
        <nav
          className={`w-full md:w-64 shrink-0 md:sticky md:top-6 ${mobileMenuOpen ? 'block' : 'hidden'} md:block`}
        >
          <div className="bg-white border border-dp-outline-variant rounded-lg p-2 space-y-1">
            {Array.from(new Set(visibleCategories.map((c) => c.groupKey))).map((groupKey) => (
              <div key={groupKey}>
                <p className="px-3 pt-3 pb-1.5 font-sans text-[11px] font-bold uppercase tracking-[0.08em] text-dp-outline">
                  {tr(groupKey)}
                </p>
                {visibleCategories.filter((c) => c.groupKey === groupKey).map((cat) => {
                  const Icon = cat.icon
                  const active = activeCategory === cat.id
                  const danger = cat.id === 'danger'
                  return (
                    <button
                      key={cat.id}
                      onClick={() => { setActiveCategory(cat.id); setMobileMenuOpen(false) }}
                      className={`w-full flex items-start gap-2.5 px-3.5 py-3 md:py-2.5 rounded-lg font-sans cursor-pointer transition-all text-start ${
                        active
                          ? danger ? 'bg-dp-error/10 text-dp-error' : 'bg-dp-secondary text-white'
                          : danger ? 'text-dp-error hover:bg-dp-error/5' : 'text-dp-on-surface-variant hover:bg-dp-surface-container-low'
                      }`}
                    >
                      <Icon size={17} className="shrink-0 mt-0.5" />
                      <span className="min-w-0">
                        <span className="block text-[14px] md:text-[13.5px] font-semibold">{tr(cat.labelKey)}</span>
                        {/* The blurb answers "is the thing I want in here?"
                            without opening every section to find out. */}
                        <span className={`block text-[11.5px] font-normal leading-snug mt-0.5 md:hidden ${active ? 'text-white/75' : 'text-dp-on-surface-variant/75'}`}>
                          {tr(cat.blurbKey)}
                        </span>
                      </span>
                      <ChevronRight size={16} className={`shrink-0 ms-auto mt-0.5 md:hidden ${active ? 'text-white/70' : 'text-dp-outline'}`} />
                    </button>
                  )
                })}
              </div>
            ))}
          </div>
        </nav>

        {/* Category content — dir flips here only, not on the page root, so
            the nav stays put on the left (its own flex position never
            mirrors) while the fields/labels inside this panel read RTL in
            Urdu. */}
        <div dir={isUrdu ? 'rtl' : 'ltr'} className={`flex-1 min-w-0 space-y-6 ${mobileMenuOpen ? 'hidden' : 'block'} md:block`}>
          <button
            onClick={() => setMobileMenuOpen(true)}
            className="md:hidden flex items-center gap-1.5 text-dp-secondary font-sans text-[11px] font-semibold cursor-pointer mb-1"
          >
            <ChevronLeft size={17} className={isUrdu ? 'rotate-180' : ''} /> {tr('st.allSettings')}
          </button>
          {activeCategory === 'general' && (
            <>
              <SettingsSection title={tr('st.sectionCompanyIdentity')} icon={Building2} defaultOpen>
                <div className="grid grid-cols-1 sm:grid-cols-2 gap-6">
                  <div>
                    <label className="block font-sans text-[14px] font-semibold tracking-[0.05em] text-dp-on-surface-variant mb-2">{tr('st.companyNameEn')}</label>
                    <input type="text" value={values.company_name_en ?? ''} onChange={(e) => setValues({ ...values, company_name_en: e.target.value })} className="input-field" />
                  </div>
                  <div>
                    <label className="block font-sans text-[14px] font-semibold tracking-[0.05em] text-dp-on-surface-variant mb-2">{tr('st.companyNameUr')}</label>
                    <input
                      type="text" dir="rtl" value={values.company_name_ur ?? ''}
                      onChange={(e) => setValues({ ...values, company_name_ur: e.target.value })}
                      style={{ fontFamily: 'var(--font-urdu-ui)', textAlign: 'right' }}
                      className="input-field"
                    />
                  </div>
                  <div>
                    <label className="block font-sans text-[14px] font-semibold tracking-[0.05em] text-dp-on-surface-variant mb-2">{tr('st.companyEmail')}</label>
                    <input type="email" value={values.company_email ?? ''} onChange={(e) => setValues({ ...values, company_email: e.target.value })} className="input-field" />
                  </div>
                </div>
                <p className="font-sans text-[12px] text-dp-on-surface-variant mt-3">{tr('st.companyIdentityNote')}</p>
              </SettingsSection>

              <SettingsSection title={tr('st.sectionBranding')} icon={FileText}>
                <div className="grid grid-cols-1 sm:grid-cols-2 gap-6">
                  <ImageUpload bucket="images" label={tr('st.committeeLogo')} currentUrl={values.invoice_logo_url} onUpload={(url) => setValues({ ...values, invoice_logo_url: url })} />
                  <ImageUpload bucket="images" label={tr('st.authorizedSignature')} currentUrl={values.invoice_signature_url} onUpload={(url) => setValues({ ...values, invoice_signature_url: url })} />
                </div>
                {values.invoice_logo_url && (
                  <div className="mt-6 pt-6 border-t border-dp-outline-variant">
                    <div className="grid grid-cols-1 sm:grid-cols-2 gap-6 mb-4">
                      <div>
                        <label className="block font-sans text-[14px] font-semibold tracking-[0.05em] text-dp-on-surface-variant mb-2">{tr('st.logoSize')}</label>
                        <input type="number" min={20} max={200} value={values.invoice_logo_width || '56'} onChange={(e) => setValues({ ...values, invoice_logo_width: e.target.value })} className="input-field" />
                      </div>
                      <div>
                        <label className="block font-sans text-[14px] font-semibold tracking-[0.05em] text-dp-on-surface-variant mb-2">{tr('st.verticalPos')}</label>
                        <input type="number" value={values.invoice_logo_offset_y || '0'} onChange={(e) => setValues({ ...values, invoice_logo_offset_y: e.target.value })} className="input-field" />
                      </div>
                    </div>
                    <p className="font-sans text-[12px] font-semibold text-dp-on-surface-variant mb-2">Preview — top-left corner, heading stays centered, on every generated bill, receipt, and voucher:</p>
                    <div dir="ltr" className="relative text-center bg-dp-surface-container-low/60 rounded-lg p-4">
                      <img
                        src={values.invoice_logo_url} alt="Logo preview"
                        style={{ width: +(values.invoice_logo_width || 56), height: +(values.invoice_logo_width || 56), marginTop: +(values.invoice_logo_offset_y || 0) }}
                        className="absolute left-4 top-4 object-contain"
                      />
                      {values.display_language === 'ur' && (
                        <p className="text-[16px] font-bold mb-1.5" style={{ fontFamily: 'var(--font-urdu-ui)' }}>واٹر اینڈ ویلفئیر کمیٹی</p>
                      )}
                      <p className="text-[13px] font-bold text-dp-on-surface-variant">{site.name}</p>
                    </div>
                  </div>
                )}
              </SettingsSection>

              {renderSettingGroups('general')}
            </>
          )}

          {activeCategory === 'payments' && renderSettingGroups('payments')}

          {activeCategory === 'language' && <LanguageSettings />}

          {activeCategory === 'printing' && renderSettingGroups('printing')}

          {activeCategory === 'documents' && (
            <>
              <SettingsSection title={tr('st.sectionMessageTemplates')} icon={MessageSquareText} defaultOpen>
                <p className="font-sans text-[12.5px] text-dp-on-surface-variant mb-4">
                  {tr('st.templatesBlurb')}
                </p>
                <div className="space-y-6">
                  {templates.map((t) => (
                    <div key={t.key} className="border border-dp-outline-variant rounded-lg p-4">
                      <p className="font-sans text-[14px] font-bold text-dp-on-surface mb-2">{t.label}</p>
                      <textarea
                        value={t.body}
                        onChange={(e) => setTemplates(templates.map((x) => (x.key === t.key ? { ...x, body: e.target.value } : x)))}
                        rows={4}
                        className="input-field resize-none"
                        style={{ direction: /[؀-ۿ]/.test(t.body) ? 'rtl' : 'ltr' }}
                      />
                      <div className="mt-2 bg-dp-surface-container-low/60 rounded-lg px-3 py-2.5">
                        <p className="font-sans text-[11px] font-semibold text-dp-on-surface-variant uppercase tracking-[0.05em] mb-1.5">
                          {tr('st.tagsYouCanUse')}
                        </p>
                        <div className="flex flex-wrap gap-1.5">
                          {(TEMPLATE_KEYS[t.key] ?? []).map((k) => (
                            <button
                              key={k.token}
                              onClick={() => copyToken(k.token)}
                              title={`Copy ${k.token}`}
                              className="flex items-center gap-1 px-2 py-1 bg-white border border-dp-outline-variant rounded font-mono text-[11.5px] text-dp-secondary hover:bg-dp-secondary/5 cursor-pointer transition-all"
                            >
                              {k.token} <Copy size={10} className="text-dp-on-surface-variant" />
                              <span className="font-sans text-dp-on-surface-variant">— {k.description}</span>
                            </button>
                          ))}
                        </div>
                      </div>
                      <button
                        disabled={savingTemplate === t.key}
                        onClick={() => saveTemplate(t.key)}
                        className="mt-3 flex items-center gap-2 px-4 py-2 bg-dp-secondary text-white rounded-lg font-sans text-[11px] font-semibold hover:bg-dp-primary transition-all cursor-pointer disabled:opacity-50"
                      >
                        <Save size={14} /> {savingTemplate === t.key ? tr('action.saving') : tr('st.saveTemplate')}
                      </button>
                    </div>
                  ))}
                </div>
              </SettingsSection>

              <SettingsSection title={tr('st.sectionInvoiceTemplate')}>
                <div className="grid grid-cols-1 sm:grid-cols-2 lg:grid-cols-5 gap-3">
                  {invoiceTemplates.map((t) => {
                    const selected = (values.invoice_template || 'classic') === t.id
                    return (
                      <button
                        key={t.id}
                        onClick={() => setValues({ ...values, invoice_template: t.id })}
                        className={`text-start p-4 rounded-lg border-2 cursor-pointer transition-all ${selected ? 'border-dp-secondary bg-dp-secondary/5' : 'border-dp-outline-variant hover:bg-dp-surface-container-low'}`}
                      >
                        <p className={`font-sans text-[14px] font-bold mb-1 ${selected ? 'text-dp-secondary' : 'text-dp-on-surface'}`}>{tr(t.labelKey)}</p>
                        <p className="font-sans text-[12px] text-dp-on-surface-variant">{tr(t.blurbKey)}</p>
                      </button>
                    )
                  })}
                </div>
              </SettingsSection>

              {renderSettingGroups('documents')}

              <SettingsSection title={tr('st.sectionManagementContacts')}>
                <p className="font-sans text-[12px] text-dp-on-surface-variant mb-4">Committee members shown in the invoice footer, with their WhatsApp number — helps consumers reach the right person about a bill.</p>
                <div className="space-y-2 mb-4">
                  {managementContacts.map((c, idx) => (
                    <div key={idx} className="flex flex-wrap items-center gap-2 bg-dp-surface-container-low/50 rounded-lg px-3 py-2">
                      {editingContactIdx === idx ? (
                        <div className="flex flex-col sm:flex-row gap-2 flex-1">
                          <input autoFocus placeholder={tr('st.contactNamePlaceholder')} value={editingContact.name} onChange={(e) => setEditingContact({ ...editingContact, name: e.target.value })} className="input-field !py-1.5 flex-1" />
                          <input placeholder={tr('st.contactDesignationPlaceholder')} value={editingContact.designation} onChange={(e) => setEditingContact({ ...editingContact, designation: e.target.value })} className="input-field !py-1.5 flex-1" />
                          <input placeholder={tr('st.contactWhatsappPlaceholder')} value={editingContact.whatsapp} onChange={(e) => setEditingContact({ ...editingContact, whatsapp: e.target.value })} className="input-field !py-1.5 flex-1" />
                        </div>
                      ) : (
                        <span className="font-sans text-[14px] flex-1">
                          {c.name}
                          {c.designation && <span className="text-dp-on-surface-variant"> — {c.designation}</span>}
                          {c.whatsapp && <span className="text-dp-on-surface-variant"> — {c.whatsapp}</span>}
                        </span>
                      )}
                      <div className="flex items-center gap-1 shrink-0">
                        {editingContactIdx === idx ? (
                          <>
                            <button onClick={() => saveEditingContact(idx)} className="p-1.5 text-emerald-600 hover:text-emerald-700 cursor-pointer"><Check size={15} /></button>
                            <button onClick={() => setEditingContactIdx(null)} className="p-1.5 text-dp-on-surface-variant cursor-pointer"><X size={15} /></button>
                          </>
                        ) : (
                          <>
                            <button onClick={() => { setEditingContactIdx(idx); setEditingContact(c) }} className="p-1.5 text-dp-on-surface-variant hover:text-dp-primary cursor-pointer"><Pencil size={14} /></button>
                            <button onClick={() => removeContact(idx)} className="p-1.5 text-dp-on-surface-variant hover:text-dp-error cursor-pointer"><Trash2 size={14} /></button>
                          </>
                        )}
                      </div>
                    </div>
                  ))}
                </div>
                <div className="flex flex-col sm:flex-row gap-2">
                  <input placeholder={tr('st.contactNamePlaceholder')} value={newContact.name} onChange={(e) => setNewContact({ ...newContact, name: e.target.value })} className="input-field flex-1" />
                  <input placeholder={tr('st.contactDesignationPlaceholder')} value={newContact.designation} onChange={(e) => setNewContact({ ...newContact, designation: e.target.value })} className="input-field flex-1" />
                  <input placeholder={tr('st.contactWhatsappPlaceholder')} value={newContact.whatsapp} onChange={(e) => setNewContact({ ...newContact, whatsapp: e.target.value })} className="input-field flex-1" />
                  <button onClick={addContact} className="flex items-center justify-center gap-2 px-4 py-2 bg-dp-secondary text-white rounded-lg font-sans text-[11px] font-semibold hover:bg-dp-primary transition-all cursor-pointer shrink-0"><PlusCircle size={15} /> Add</button>
                </div>
              </SettingsSection>
            </>
          )}

          {activeCategory === 'donorTemplates' && (
            <>
              <div className="bg-white border border-dp-outline-variant rounded-lg p-6">
                <p className="font-sans text-[12.5px] text-dp-on-surface-variant">
                  Everything here applies only to donation receipts — company name and logo stay shared with Water Supply (same organization), but the template style, help numbers, footer wording, and management contacts below can be set independently. Leave any of them blank to keep using the shared Water Supply version instead.
                </p>
              </div>

              <SettingsSection title={tr('st.sectionInvoiceTemplate')}>
                <div className="grid grid-cols-1 sm:grid-cols-2 lg:grid-cols-5 gap-3">
                  <button
                    onClick={() => setValues({ ...values, donor_invoice_template: '' })}
                    className={`text-start p-4 rounded-lg border-2 cursor-pointer transition-all ${!values.donor_invoice_template ? 'border-dp-secondary bg-dp-secondary/5' : 'border-dp-outline-variant hover:bg-dp-surface-container-low'}`}
                  >
                    <p className={`font-sans text-[14px] font-bold mb-1 ${!values.donor_invoice_template ? 'text-dp-secondary' : 'text-dp-on-surface'}`}>{tr('st.sameAsWater')}</p>
                    <p className="font-sans text-[12px] text-dp-on-surface-variant">Uses whichever template is picked under Documents &amp; Templates</p>
                  </button>
                  {invoiceTemplates.map((t) => {
                    const selected = values.donor_invoice_template === t.id
                    return (
                      <button
                        key={t.id}
                        onClick={() => setValues({ ...values, donor_invoice_template: t.id })}
                        className={`text-start p-4 rounded-lg border-2 cursor-pointer transition-all ${selected ? 'border-dp-secondary bg-dp-secondary/5' : 'border-dp-outline-variant hover:bg-dp-surface-container-low'}`}
                      >
                        <p className={`font-sans text-[14px] font-bold mb-1 ${selected ? 'text-dp-secondary' : 'text-dp-on-surface'}`}>{tr(t.labelKey)}</p>
                        <p className="font-sans text-[12px] text-dp-on-surface-variant">{tr(t.blurbKey)}</p>
                      </button>
                    )
                  })}
                </div>
              </SettingsSection>

              {renderSettingGroups('donorTemplates')}

              <SettingsSection title={tr('st.sectionManagementContacts')}>
                <p className="font-sans text-[12px] text-dp-on-surface-variant mb-4">Committee members shown in the footer of donation receipts specifically — leave empty to keep showing the shared Management Contacts instead.</p>
                <div className="space-y-2 mb-4">
                  {donorManagementContacts.map((c, idx) => (
                    <div key={idx} className="flex flex-wrap items-center gap-2 bg-dp-surface-container-low/50 rounded-lg px-3 py-2">
                      {editingDonorContactIdx === idx ? (
                        <div className="flex flex-col sm:flex-row gap-2 flex-1">
                          <input autoFocus placeholder={tr('st.contactNamePlaceholder')} value={editingDonorContact.name} onChange={(e) => setEditingDonorContact({ ...editingDonorContact, name: e.target.value })} className="input-field !py-1.5 flex-1" />
                          <input placeholder={tr('st.contactDesignationPlaceholder')} value={editingDonorContact.designation} onChange={(e) => setEditingDonorContact({ ...editingDonorContact, designation: e.target.value })} className="input-field !py-1.5 flex-1" />
                          <input placeholder={tr('st.contactWhatsappPlaceholder')} value={editingDonorContact.whatsapp} onChange={(e) => setEditingDonorContact({ ...editingDonorContact, whatsapp: e.target.value })} className="input-field !py-1.5 flex-1" />
                        </div>
                      ) : (
                        <span className="font-sans text-[14px] flex-1">
                          {c.name}
                          {c.designation && <span className="text-dp-on-surface-variant"> — {c.designation}</span>}
                          {c.whatsapp && <span className="text-dp-on-surface-variant"> — {c.whatsapp}</span>}
                        </span>
                      )}
                      <div className="flex items-center gap-1 shrink-0">
                        {editingDonorContactIdx === idx ? (
                          <>
                            <button onClick={() => saveEditingDonorContact(idx)} className="p-1.5 text-emerald-600 hover:text-emerald-700 cursor-pointer"><Check size={15} /></button>
                            <button onClick={() => setEditingDonorContactIdx(null)} className="p-1.5 text-dp-on-surface-variant cursor-pointer"><X size={15} /></button>
                          </>
                        ) : (
                          <>
                            <button onClick={() => { setEditingDonorContactIdx(idx); setEditingDonorContact(c) }} className="p-1.5 text-dp-on-surface-variant hover:text-dp-primary cursor-pointer"><Pencil size={14} /></button>
                            <button onClick={() => removeDonorContact(idx)} className="p-1.5 text-dp-on-surface-variant hover:text-dp-error cursor-pointer"><Trash2 size={14} /></button>
                          </>
                        )}
                      </div>
                    </div>
                  ))}
                </div>
                <div className="flex flex-col sm:flex-row gap-2">
                  <input placeholder={tr('st.contactNamePlaceholder')} value={newDonorContact.name} onChange={(e) => setNewDonorContact({ ...newDonorContact, name: e.target.value })} className="input-field flex-1" />
                  <input placeholder={tr('st.contactDesignationPlaceholder')} value={newDonorContact.designation} onChange={(e) => setNewDonorContact({ ...newDonorContact, designation: e.target.value })} className="input-field flex-1" />
                  <input placeholder={tr('st.contactWhatsappPlaceholder')} value={newDonorContact.whatsapp} onChange={(e) => setNewDonorContact({ ...newDonorContact, whatsapp: e.target.value })} className="input-field flex-1" />
                  <button onClick={addDonorContact} className="flex items-center justify-center gap-2 px-4 py-2 bg-dp-secondary text-white rounded-lg font-sans text-[11px] font-semibold hover:bg-dp-primary transition-all cursor-pointer shrink-0"><PlusCircle size={15} /> Add</button>
                </div>
              </SettingsSection>
            </>
          )}

          {activeCategory === 'welfareCards' && (
            <>
              <div className="bg-white border border-dp-outline-variant rounded-lg p-6">
                <p className="font-sans text-[12.5px] text-dp-on-surface-variant">
                  Every word on the four welfare cards on the homepage (migration 307) — nothing here is code anymore. The figures in the corners of each card stay live data and are not editable here. The &ldquo;headline (Urdu)&rdquo; field is always shown in Urdu regardless of which language a visitor has selected — that is by design, not a translation gap.
                </p>
              </div>
              {renderSettingGroups('welfareCards')}
            </>
          )}

          {activeCategory === 'portalGuides' && (
            <>
              <div className="bg-white border border-dp-outline-variant rounded-lg p-6">
                <p className="font-sans text-[12.5px] text-dp-on-surface-variant">
                  The &ldquo;how this works&rdquo; guidance shown on the portal (migration 308). The sponsorship-pool guide below is shared by the Kafalat, Wazifa and Esal-e-Sawab portal pages — editing it here changes it on all three at once, since it is one shared feature rather than three separate ones. The Zakat guide at the bottom is that page&rsquo;s own, separate text. Any &ldquo;Urdu line&rdquo; field is always shown in Urdu regardless of which language a visitor has selected — that is by design, not a translation gap.
                </p>
              </div>
              {renderSettingGroups('portalGuides')}
            </>
          )}

          {activeCategory === 'adminGuides' && (
            <>
              <div className="bg-white border border-dp-outline-variant rounded-lg p-6">
                <p className="font-sans text-[12.5px] text-dp-on-surface-variant">
                  The &ldquo;how this works&rdquo; panels on the Kafalat, Wazifa and Esal-e-Sawab admin pages themselves (migration 309) — the operational explanation for whoever is running that page, not the donor-facing text under Portal Guides above. Unlike the portal&rsquo;s pool guide, these three are separate from each other; editing one does not affect the others. Zakat&rsquo;s admin page has no such panel.
                </p>
              </div>
              {renderSettingGroups('adminGuides')}
            </>
          )}

          {activeCategory === 'donorBadges' && (
            <>
              <div className="bg-white border border-dp-outline-variant rounded-lg p-6">
                <p className="font-sans text-[12.5px] text-dp-on-surface-variant">
                  The minimum lifetime confirmed giving (PKR) for each of the 4 earned badge tiers — Silver, Gold, Platinum, Diamond (renamed from the original water-metaphor names — Spring/Stream/River/Ocean — by migration 310; those internal tier codes are unchanged). Platinum and Diamond also unlock fast-track project proposing and donor blog submissions. The 5th tier, Royal Patron (internal code: wellspring), is granted by hand to committee members from the Donor Badges page, not set here.
                </p>
              </div>
              {renderSettingGroups('donorBadges')}
            </>
          )}

          {activeCategory === 'connections' && (
            <>
              <SettingsSection title={tr('st.sectionSectors')} icon={MapPin} defaultOpen>
                <div className="space-y-2 mb-4">
                  {sectors.map((s) => (
                    <div key={s.id} className="flex items-center justify-between gap-2 bg-dp-surface-container-low/50 rounded-lg px-3 py-2 flex-wrap">
                      {editingSector === s.id ? (
                        <input autoFocus value={editingSectorName} onChange={(e) => setEditingSectorName(e.target.value)} className="input-field !py-1.5 flex-1" />
                      ) : (
                        <span className="font-sans text-[14px]">{s.name}</span>
                      )}
                      <div className="flex items-center gap-1 shrink-0">
                        {editingSector === s.id ? (
                          <>
                            <button onClick={() => renameSector(s.id)} className="p-1.5 text-emerald-600 hover:text-emerald-700 cursor-pointer"><Check size={15} /></button>
                            <button onClick={() => setEditingSector(null)} className="p-1.5 text-dp-on-surface-variant cursor-pointer"><X size={15} /></button>
                          </>
                        ) : (
                          <>
                            <button onClick={() => { setEditingSector(s.id); setEditingSectorName(s.name) }} className="p-1.5 text-dp-on-surface-variant hover:text-dp-primary cursor-pointer"><Pencil size={14} /></button>
                            <button onClick={() => setConfirmDeleteSector(s.id)} className="p-1.5 text-dp-on-surface-variant hover:text-dp-error cursor-pointer"><Trash2 size={14} /></button>
                          </>
                        )}
                      </div>
                    </div>
                  ))}
                </div>
                <div className="flex gap-2">
                  <input value={newSectorName} onChange={(e) => setNewSectorName(e.target.value)} placeholder={tr('st.newSectorNamePlaceholder')} className="input-field flex-1" />
                  <button onClick={addSector} className="flex items-center gap-2 px-4 py-2 bg-dp-secondary text-white rounded-lg font-sans text-[11px] font-semibold hover:bg-dp-primary transition-all cursor-pointer shrink-0"><PlusCircle size={15} /> Add</button>
                </div>
              </SettingsSection>

              {renderSettingGroups('connections')}
            </>
          )}

          {activeCategory === 'approvals' && (
            <>
              <SettingsSection title={tr('st.sectionApprovers')} icon={ShieldCheck} defaultOpen>
                <p className="font-sans text-[12.5px] text-dp-on-surface-variant mb-5">
                  Every person checked below must confirm a gated expense, withdrawal, or purchase (in their system) before it posts — or it auto-posts 24 hours after it was created regardless. Unchecking someone here immediately revokes their approver status; checking a different person allocates them instead — the roster is always exactly who&apos;s checked right now.
                </p>
                <div className="grid grid-cols-1 sm:grid-cols-2 gap-6 mb-6">
                  {approvalSystems.map((s) => (
                    <div key={s.key}>
                      <p className="font-sans text-[13px] font-bold text-dp-on-surface-variant uppercase tracking-[0.05em] mb-2">{s.label} — Requires Approval For</p>
                      <div className="space-y-1.5 mb-4">
                        {approvalTypes.map((t) => {
                          const isOn = (typeSettings[s.key] ?? {})[t.key] ?? true
                          return (
                            <label key={t.key} className="flex items-center gap-2 cursor-pointer bg-dp-surface-container-low/50 rounded-lg px-3 py-2">
                              <input type="checkbox" checked={isOn} onChange={() => toggleTypeRequirement(s.key, t.key, isOn)} className="accent-dp-secondary" />
                              <span className="font-sans text-[13.5px]">{t.label}</span>
                            </label>
                          )
                        })}
                      </div>

                      <p className="font-sans text-[13px] font-bold text-dp-on-surface-variant uppercase tracking-[0.05em] mb-2">{s.label} — Approver Roster</p>
                      {(eligibleApprovers[s.key] ?? []).length === 0 ? (
                        <p className="font-sans text-[12.5px] text-dp-on-surface-variant">{tr('st.noEligible')}</p>
                      ) : (
                        <div className="space-y-1.5">
                          {(eligibleApprovers[s.key] ?? []).map((u) => {
                            const isActive = (activeApproverIds[s.key] ?? new Set()).has(u.id)
                            const stat = (approverStats[s.key] ?? []).find((x) => x.admin_user_id === u.id)
                            return (
                              <label key={u.id} className="flex items-center justify-between gap-2 cursor-pointer bg-dp-surface-container-low/50 rounded-lg px-3 py-2 flex-wrap">
                                <span className="flex items-center gap-2 min-w-0">
                                  <input type="checkbox" checked={isActive} onChange={() => toggleApprover(s.key, u.id, isActive)} className="accent-dp-secondary shrink-0" />
                                  <span className="font-sans text-[13.5px] truncate">{u.full_name}</span>
                                </span>
                                {isActive && stat && (
                                  <span className="font-sans text-[11px] text-dp-on-surface-variant shrink-0" title={tr('st.approvalStatusLegend')}>
                                    {stat.pending_count} {tr('st.statPending')} · {stat.approved_count} {tr('st.statApproved')}
                                    {stat.rejected_count > 0 && ` · ${stat.rejected_count} ${tr('st.statRejected')}`}
                                    {stat.overridden_count > 0 && ` · ${stat.overridden_count} ${tr('st.statOverridden')}`}
                                  </span>
                                )}
                              </label>
                            )
                          })}
                        </div>
                      )}
                    </div>
                  ))}
                </div>
              </SettingsSection>

              <SettingsSection title={tr('st.sectionComplaintHandlers')} icon={MessageSquareWarning}>
                <p className="font-sans text-[12.5px] text-dp-on-surface-variant mb-4">
                  Everyone checked below is notified the moment a complaint is registered for that system, and can be assigned or assign themselves to it. Verification (final sign-off) is granted separately per-person from User Management, not here.
                </p>
                <div className="grid grid-cols-1 sm:grid-cols-2 gap-6">
                  {approvalSystems.map((s) => (
                    <div key={s.key}>
                      <p className="font-sans text-[13px] font-bold text-dp-on-surface-variant uppercase tracking-[0.05em] mb-2">{s.label}</p>
                      {(eligibleHandlers[s.key] ?? []).length === 0 ? (
                        <p className="font-sans text-[12.5px] text-dp-on-surface-variant">{tr('st.noEligible')}</p>
                      ) : (
                        <div className="space-y-1.5">
                          {(eligibleHandlers[s.key] ?? []).map((u) => {
                            const isActive = (activeHandlerIds[s.key] ?? new Set()).has(u.id)
                            return (
                              <label key={u.id} className="flex items-center gap-2 cursor-pointer bg-dp-surface-container-low/50 rounded-lg px-3 py-2">
                                <input type="checkbox" checked={isActive} onChange={() => toggleHandler(s.key, u.id, isActive)} className="accent-dp-secondary" />
                                <span className="font-sans text-[13.5px]">{u.full_name}</span>
                              </label>
                            )
                          })}
                        </div>
                      )}
                    </div>
                  ))}
                </div>
              </SettingsSection>

              <SettingsSection title={tr('st.sectionNotifPrefs')} icon={Bell}>
                <p className="font-sans text-[12.5px] text-dp-on-surface-variant mb-4">
                  Choose how each alert reaches people — an in-app popup (instant, only seen while logged in) and/or a WhatsApp message (opens a pre-filled chat someone taps to send, since no WhatsApp Business API is connected). Both can be on at once.
                </p>
                {notifPrefs.length === 0 ? (
                  <p className="font-sans text-[13px] text-dp-on-surface-variant">{tr('st.noNotifTypes')}</p>
                ) : (
                  <div className="space-y-2">
                    {notifPrefs.map((p) => (
                      <div key={p.event_type} className="flex items-center justify-between gap-3 bg-dp-surface-container-low/50 rounded-lg px-4 py-3 flex-wrap">
                        <span className="font-sans text-[13.5px] text-dp-on-surface">{p.label}</span>
                        <div className="flex items-center gap-4">
                          <label className="flex items-center gap-1.5 cursor-pointer">
                            <input type="checkbox" checked={p.popup_enabled} onChange={() => toggleNotifChannel(p.event_type, 'popup_enabled', p.popup_enabled)} className="accent-dp-secondary" />
                            <span className="font-sans text-[12.5px] text-dp-on-surface-variant flex items-center gap-1"><Bell size={12} /> {tr('st.popup')}</span>
                          </label>
                          <label className="flex items-center gap-1.5 cursor-pointer">
                            <input type="checkbox" checked={p.whatsapp_enabled} onChange={() => toggleNotifChannel(p.event_type, 'whatsapp_enabled', p.whatsapp_enabled)} className="accent-[#25d366]" />
                            <span className="font-sans text-[12.5px] text-dp-on-surface-variant flex items-center gap-1"><MessageCircle size={12} /> {tr('w.whatsapp')}</span>
                          </label>
                        </div>
                      </div>
                    ))}
                  </div>
                )}
              </SettingsSection>
            </>
          )}

          {activeCategory === 'danger' && (
            <div className="bg-white border-2 border-dp-error/40 rounded-lg p-6">
              <h2 className="font-sans text-[14px] font-semibold text-dp-error mb-1 flex items-center gap-2">
                <AlertTriangle size={15} /> {tr('st.dangerZone')}
              </h2>
              <p className="font-sans text-[12px] text-dp-on-surface-variant mb-4 pb-3 border-b border-dp-outline-variant">
                Resetting a system permanently clears its bills, payments, vouchers, purchases, inventory movement history, and recurring schedules — and, once that history is gone, the consumer/donor identity records themselves too (Water Supply: consumers; Donors &amp; Projects: the persistent per-donor accounts). Inventory stock levels and the chart of accounts headers are always kept exactly as they are, and a real portal login is never deleted — only unlinked. This cannot be undone.
              </p>
              <div className="space-y-3">
                {(['water_supply', 'donors_projects'] as const)
                  // Only offer to wipe books this user can actually reach, and
                  // only modules this village runs. Reset is SECURITY DEFINER
                  // and checks permission itself — this keeps the button from
                  // being there to mis-click in the first place.
                  .filter((sys) => sys === 'water_supply'
                    ? MODULES.waterSupply && access.canWaterSupply
                    : MODULES.donors && access.canDonorsProjects)
                  .map((sys) => (
                  <div key={sys} className="border border-dp-outline-variant rounded-lg p-4">
                    <div className="flex items-center justify-between gap-3 flex-wrap">
                      <span className="font-sans text-[14px] font-semibold text-dp-on-surface">{sys === 'water_supply' ? 'Water Supply' : 'Donors & Projects'}</span>
                      {resetSystem !== sys && (
                        <button onClick={() => { setResetSystem(sys); setResetConfirmText('') }} className="px-3 py-1.5 border border-dp-error text-dp-error rounded-lg font-sans text-[11px] font-semibold hover:bg-dp-error/5 transition-all cursor-pointer">{tr('st.reset')}</button>
                      )}
                    </div>
                    {resetSystem === sys && (
                      <div className="mt-3 space-y-2 bg-dp-error-container/30 rounded-lg p-3">
                        <p className="font-sans text-[12.5px] text-dp-on-surface">
                          {tr('a.type')} <span className="font-mono font-bold">{resetLabel(sys)}</span> {tr('st.toConfirmSuffix')}
                        </p>
                        <input
                          autoFocus value={resetConfirmText} onChange={(e) => setResetConfirmText(e.target.value)}
                          placeholder={tr('st.typeToConfirmPlaceholder')} className="input-field !py-2 text-[14px]"
                        />
                        <div className="flex gap-2">
                          <button onClick={() => setResetSystem(null)} className="flex-1 px-3 py-2 border border-dp-outline-variant rounded-lg font-sans text-[11px] font-semibold text-dp-on-surface-variant hover:bg-dp-surface-container-low transition-all cursor-pointer">{tr('action.cancel')}</button>
                          <button
                            disabled={resetConfirmText !== resetLabel(sys) || resetting}
                            onClick={() => handleReset(sys)}
                            className="flex-1 px-3 py-2 bg-dp-error text-white rounded-lg font-sans text-[11px] font-semibold hover:opacity-90 transition-all cursor-pointer disabled:opacity-40 disabled:cursor-not-allowed"
                          >
                            {resetting ? tr('st.resetting') : tr('st.confirmReset')}
                          </button>
                        </div>
                      </div>
                    )}
                  </div>
                ))}
              </div>

              {MODULES.donors && access.canDonorsProjects && (
                <div className="border border-dp-outline-variant rounded-lg p-4 mt-4">
                  <p className="font-sans text-[12px] text-dp-on-surface-variant mb-3 pb-3 border-b border-dp-outline-variant">
                    {tr('st.welfareResetBlurb')}
                  </p>
                  <div className="flex items-center justify-between gap-3 flex-wrap">
                    <span className="font-sans text-[14px] font-semibold text-dp-on-surface">{tr('st.welfareResetLabel')}</span>
                    {!welfareResetOpen && (
                      <button onClick={() => { setWelfareResetOpen(true); setWelfareResetConfirmText('') }} className="px-3 py-1.5 border border-dp-error text-dp-error rounded-lg font-sans text-[11px] font-semibold hover:bg-dp-error/5 transition-all cursor-pointer">{tr('st.reset')}</button>
                    )}
                  </div>
                  {welfareResetOpen && (
                    <div className="mt-3 space-y-2 bg-dp-error-container/30 rounded-lg p-3">
                      <p className="font-sans text-[12.5px] text-dp-on-surface">
                        {tr('a.type')} <span className="font-mono font-bold">RESET WELFARE DATA</span> {tr('st.toConfirmSuffix')}
                      </p>
                      <input
                        autoFocus value={welfareResetConfirmText} onChange={(e) => setWelfareResetConfirmText(e.target.value)}
                        placeholder={tr('st.typeToConfirmPlaceholder')} className="input-field !py-2 text-[14px]"
                      />
                      <div className="flex gap-2">
                        <button onClick={() => setWelfareResetOpen(false)} className="flex-1 px-3 py-2 border border-dp-outline-variant rounded-lg font-sans text-[11px] font-semibold text-dp-on-surface-variant hover:bg-dp-surface-container-low transition-all cursor-pointer">{tr('action.cancel')}</button>
                        <button
                          disabled={welfareResetConfirmText !== 'RESET WELFARE DATA' || welfareResetting}
                          onClick={handleWelfareReset}
                          className="flex-1 px-3 py-2 bg-dp-error text-white rounded-lg font-sans text-[11px] font-semibold hover:opacity-90 transition-all cursor-pointer disabled:opacity-40 disabled:cursor-not-allowed"
                        >
                          {welfareResetting ? tr('st.resetting') : tr('st.confirmReset')}
                        </button>
                      </div>
                    </div>
                  )}
                </div>
              )}

              <div className="border border-dp-outline-variant rounded-lg p-4 mt-4">
                <p className="font-sans text-[12px] text-dp-on-surface-variant mb-3 pb-3 border-b border-dp-outline-variant">
                  {tr('st.opsResetBlurb')}
                </p>
                <div className="flex items-center justify-between gap-3 flex-wrap">
                  <span className="font-sans text-[14px] font-semibold text-dp-on-surface">{tr('st.opsResetLabel')}</span>
                  {!opsResetOpen && (
                    <button onClick={() => { setOpsResetOpen(true); setOpsResetConfirmText('') }} className="px-3 py-1.5 border border-dp-error text-dp-error rounded-lg font-sans text-[11px] font-semibold hover:bg-dp-error/5 transition-all cursor-pointer">{tr('st.reset')}</button>
                  )}
                </div>
                {opsResetOpen && (
                  <div className="mt-3 space-y-2 bg-dp-error-container/30 rounded-lg p-3">
                    <p className="font-sans text-[12.5px] text-dp-on-surface">
                      {tr('a.type')} <span className="font-mono font-bold">RESET OPERATIONAL DATA</span> {tr('st.toConfirmSuffix')}
                    </p>
                    <input
                      autoFocus value={opsResetConfirmText} onChange={(e) => setOpsResetConfirmText(e.target.value)}
                      placeholder={tr('st.typeToConfirmPlaceholder')} className="input-field !py-2 text-[14px]"
                    />
                    <div className="flex gap-2">
                      <button onClick={() => setOpsResetOpen(false)} className="flex-1 px-3 py-2 border border-dp-outline-variant rounded-lg font-sans text-[11px] font-semibold text-dp-on-surface-variant hover:bg-dp-surface-container-low transition-all cursor-pointer">{tr('action.cancel')}</button>
                      <button
                        disabled={opsResetConfirmText !== 'RESET OPERATIONAL DATA' || opsResetting}
                        onClick={handleOpsReset}
                        className="flex-1 px-3 py-2 bg-dp-error text-white rounded-lg font-sans text-[11px] font-semibold hover:opacity-90 transition-all cursor-pointer disabled:opacity-40 disabled:cursor-not-allowed"
                      >
                        {opsResetting ? tr('st.resetting') : tr('st.confirmReset')}
                      </button>
                    </div>
                  </div>
                )}
              </div>
            </div>
          )}
        </div>
      </div>

      <ConfirmDialog
        open={!!confirmDeleteSector}
        title={tr('st.deleteSectorTitle')}
        message={tr('st.deleteSectorMessage')}
        onConfirm={deleteSector}
        onCancel={() => setConfirmDeleteSector(null)}
      />
    </div>
  )
}
