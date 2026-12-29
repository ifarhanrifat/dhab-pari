// Part F, Dec 29 fix order: "Add a test that fails if a Urdu-mode
// string in transport pages contains Latin letters other than codes,
// plates and brand names, or contains '(یں)' style bracket plurals."
//
// Plain regex scan over messages.ts's text, not an import -- the file
// is TypeScript, not JSON, and this avoids needing a transpile step
// for a standalone script (same "no framework, just node" style as
// check-closed-by-default.mjs). The ur: {...} block is a flat run of
// 'key': 'value', pairs (confirmed by inspection, no multi-line
// template-literal values anywhere in it), so one line-oriented regex
// is enough.
//
// Bracket-style plurals ("نشست(یں)") are checked across EVERY Urdu
// string in the file -- there's no domain where that's good Urdu.
// Latin letters are only checked on transport/fleet/driver-prefixed
// keys (below) to avoid flagging unrelated domains (donations, shop,
// community) this pass never audited; extend the list if another
// transport-area prefix shows up missing.

import { readFileSync } from 'node:fs'
import { fileURLToPath } from 'node:url'
import path from 'node:path'

const dir = path.dirname(fileURLToPath(import.meta.url))
const messagesPath = path.join(dir, '..', 'src', 'lib', 'i18n', 'messages.ts')
const src = readFileSync(messagesPath, 'utf8')

const urStart = src.indexOf('\n  ur: {')
if (urStart === -1) { console.error('Could not find the ur: {...} block in messages.ts'); process.exit(2) }
const urBlock = src.slice(urStart)

// Every quoted 'key': 'value' pair in the ur block (values never
// contain a raw, unescaped single quote in this file -- they use \'
// where needed, same pattern this regex expects).
const pairRe = /'([a-zA-Z0-9_.\-]+)':\s*'((?:[^'\\]|\\.)*)'/g

const TRANSPORT_PREFIXES = [
  'mv.', 'dr.', 'pa.', 'bd.', 'fn.', 'bus.', 'dp.', 'fp.', 'mb.', 'rp.', 'rq.', 'rr.', 'rw.', 'vp.', 'vr.', 'dock.', 'cpx.',
]
const isTransportKey = (key) => TRANSPORT_PREFIXES.some((p) => key.startsWith(p))

// Placeholders like {time}, {n} are template syntax, not literal
// Latin text -- strip before scanning.
const stripPlaceholders = (s) => s.replace(/\{[a-zA-Z0-9_]+\}/g, '')

// Known-fine whole-word exceptions: route/service codes and plate-
// style tokens (ALL-CAPS with digits/hyphens, e.g. "QA-COA-03",
// "LEA-1234"), and short brand/tech abbreviations that have no Urdu
// equivalent anyone actually uses.
const CODE_LIKE = /^[A-Z]{2,}(?:[-][A-Z0-9]{1,})+$/
// CNIC-format placeholder digits, e.g. "xxxxx-xxxxxxx-x" -- a format
// template, not a word, same exception class as a route/plate code.
const PLACEHOLDER_DIGITS_LIKE = /^[x-]+$/
const BRAND_EXCEPTIONS = new Set([
  'WhatsApp', 'PDF', 'GPS', 'SMS', 'CNIC', 'NTN', 'OTP', 'QR', 'AC', 'TV', 'WiFi', 'Wi-Fi', 'km', 'PKR', 'JazzCash', 'EasyPaisa', 'Inter',
])
const latinWordRe = /[A-Za-z][A-Za-z-]*/g

function findStrayLatin(value) {
  const stripped = stripPlaceholders(value)
  const words = stripped.match(latinWordRe) ?? []
  return words.filter((w) => w.length >= 2 && !CODE_LIKE.test(w) && !BRAND_EXCEPTIONS.has(w) && !PLACEHOLDER_DIGITS_LIKE.test(w))
}

// A bracketed PLURAL SUFFIX attached to a noun ("نشست(یں)", "بل(وں)")
// -- not any parenthetical word (an ordinary "(اختیاری)"/"(روپے)"/
// "(اردو)" aside is fine Urdu and must not be flagged). Anchored so
// only these exact closed-set suffix tokens match, nothing else.
const bracketPluralRe = /\((یں|وں|ہوں|یاں)\)/

// Part F's own avoid/use glossary (docs/fix-order-dec29.md): formal or
// bureaucratic words a counter clerk would never say, swept out of
// every transport key in the same pass this script enforces. "یک
// طرفہ" is checked with a lookbehind so "ایک طرفہ" (the fix) doesn't
// self-flag -- "یک" is also the tail of "ایک".
const GLOSSARY_AVOID = [
  { label: 'یک طرفہ', re: /(?<!ا)یک طرفہ/ },
  { label: 'تصدیق شدہ', re: /تصدیق شدہ/ },
  { label: 'منسوخ شدہ', re: /منسوخ شدہ/ },
]
// Known exceptions where "تصدیق شدہ" means identity/account verified,
// not a booking/payment confirmed -- a different concept this
// glossary row was never about.
const GLOSSARY_EXCLUDE_KEYS = new Set(['mb.riderVerifiedLabel', 'mb.verifiedBadge'])

let bracketFlags = []
let latinFlags = []
let glossaryFlags = []
let total = 0

for (const m of urBlock.matchAll(pairRe)) {
  const [, key, rawValue] = m
  total++
  const value = rawValue.replace(/\\'/g, "'")

  if (bracketPluralRe.test(value)) bracketFlags.push({ key, value })
  if (isTransportKey(key)) {
    const stray = findStrayLatin(value)
    if (stray.length > 0) latinFlags.push({ key, value, stray })
    if (!GLOSSARY_EXCLUDE_KEYS.has(key)) {
      for (const { label, re } of GLOSSARY_AVOID) {
        if (re.test(value)) glossaryFlags.push({ key, value, label })
      }
    }
  }
}

console.log(`${total} Urdu string(s) scanned; ${latinFlags.length} with stray Latin letters (transport keys only), ${bracketFlags.length} with bracket-style plurals (all keys), ${glossaryFlags.length} using a Part F avoid-word (transport keys only).\n`)

if (bracketFlags.length > 0) {
  console.log('Bracket-style plurals:')
  for (const f of bracketFlags) console.log(`  ${f.key}: ${f.value}`)
  console.log('')
}
if (latinFlags.length > 0) {
  console.log('Stray Latin letters in transport-area strings (not a recognized code/plate/brand exception):')
  for (const f of latinFlags) console.log(`  ${f.key}: ${f.value}  [${f.stray.join(', ')}]`)
  console.log('')
}
if (glossaryFlags.length > 0) {
  console.log('Part F avoid-words still in use:')
  for (const f of glossaryFlags) console.log(`  ${f.key}: ${f.value}  [${f.label}]`)
  console.log('')
}

if (bracketFlags.length > 0 || latinFlags.length > 0 || glossaryFlags.length > 0) {
  console.log('Fix the wording above, or add a real brand/code/identity exception to this script if one was missed.')
  process.exit(1)
}

console.log('No bracket-style plurals, no unrecognized Latin letters, and no Part F avoid-words in transport-area Urdu strings.')
