// Dec 30 fix order F1: "Add a check... fail when an element with
// ltr-num or font-mono has a t( child on the same element."
//
// Root cause (globals.css's .ltr-num/.font-mono rule, fixed same
// order): unicode-bidi: isolate-override forced the WHOLE element
// into LTR direction regardless of its content, so a span that
// wrapped a translated Urdu sentence (because a number happened to
// sit inside it too) got that sentence visually reversed. The CSS fix
// (plaintext instead of isolate-override) makes this mostly harmless
// going forward, but the real intent of .ltr-num/.font-mono was
// always "wrap just the number", never "wrap a whole translated
// string" -- this check keeps that intent enforced so the bug class
// doesn't silently return the next time someone reaches for the same
// two classes out of habit.
//
// Plain regex line scan over .tsx source, same "no framework, just
// node" style as check-urdu-wording.mjs -- not a JSX/AST parse. Most
// of this codebase's own JSX keeps one element on one line (confirmed
// by inspection of every Appendix A call site this order itself
// lists), so a same-line check catches the real pattern; a small
// trailing-line window covers the few that wrap to a second line.
// This is a deliberately cheap heuristic, not a provably complete
// one -- false negatives on heavily multi-line JSX are possible; false
// positives are not expected since the two class names have no other
// legitimate reason to appear with a t( call in the same span.

import { readFileSync, readdirSync, statSync } from 'node:fs'
import { fileURLToPath } from 'node:url'
import path from 'node:path'

const dir = path.dirname(fileURLToPath(import.meta.url))
const srcRoot = path.join(dir, '..', 'src')

function* walk(d) {
  for (const entry of readdirSync(d)) {
    const full = path.join(d, entry)
    const st = statSync(full)
    if (st.isDirectory()) { yield* walk(full); continue }
    if (entry.endsWith('.tsx')) yield full
  }
}

const classRe = /className=(?:\{[^}]*\}|"[^"]*"|'[^']*')/
const hasLtrNumOrMono = (s) => /\b(ltr-num|font-mono)\b/.test(s)
const hasTCall = (s) => /\bt\(/.test(s)

// Find where this element's OPENING TAG ends, i.e. the first unescaped
// '>' at brace/string depth 0 starting from `fromIdx`. A t( call found
// before this point is inside an attribute (placeholder={t(...)},
// title={t(...)}) -- not rendered text, and not subject to the CSS
// bug this check guards against (an <input>'s Urdu placeholder inside
// an LTR-direction, text-align:right box is a separate, already-
// confirmed-correct pattern -- see the comment above the .ltr-num
// rule in globals.css). Returns null if the tag doesn't close within
// the given text (multi-line opening tag -- rare enough here to skip
// rather than mis-parse).
function findTagEnd(s, fromIdx) {
  let depth = 0
  let inStr = null
  for (let i = fromIdx; i < s.length; i++) {
    const ch = s[i]
    if (inStr) {
      if (ch === inStr && s[i - 1] !== '\\') inStr = null
      continue
    }
    if (ch === '"' || ch === "'" || ch === '`') { inStr = ch; continue }
    if (ch === '{') { depth++; continue }
    if (ch === '}') { depth--; continue }
    if (ch === '>' && depth === 0) return { index: i, selfClosing: s[i - 1] === '/' }
  }
  return null
}

const flags = []

for (const file of walk(srcRoot)) {
  const text = readFileSync(file, 'utf8')
  const lines = text.split('\n')
  for (let i = 0; i < lines.length; i++) {
    const line = lines[i]
    const classMatch = line.match(classRe)
    if (!classMatch || !hasLtrNumOrMono(classMatch[0])) continue
    // Same-line children, or ones on the next line (covers an element
    // whose className and children wrap onto separate lines).
    const window = line + '\n' + (lines[i + 1] ?? '')
    const classIdx = window.indexOf(classMatch[0])
    const tagEnd = findTagEnd(window, classIdx)
    if (!tagEnd || tagEnd.selfClosing) continue // no children -- any t( here is an attribute
    // Only flag it if the t( call appears to be INSIDE this element's
    // children, i.e. before the next closing tag -- a crude but
    // workable proxy since the overwhelming pattern here is
    // <tag className="...">{t('key')}</tag> or </tag> immediately
    // after, not a t( call for an unrelated sibling.
    const afterOpenTag = window.slice(tagEnd.index + 1)
    const closeTagIdx = afterOpenTag.indexOf('</')
    const relevant = closeTagIdx === -1 ? afterOpenTag : afterOpenTag.slice(0, closeTagIdx)
    if (hasTCall(relevant)) {
      flags.push({ file: path.relative(path.join(dir, '..'), file), line: i + 1, text: line.trim() })
    }
  }
}

if (flags.length > 0) {
  console.log(`${flags.length} element(s) combine ltr-num/font-mono with a t( call on the same element:\n`)
  for (const f of flags) console.log(`  ${f.file}:${f.line}  ${f.text}`)
  console.log('\nWrap only the number in <bdi dir="ltr" className="ltr-num">{...}</bdi> instead of putting ltr-num/font-mono on an element that also renders a translated string.')
  process.exit(1)
}

console.log('No element combines ltr-num/font-mono with a t( call on the same element.')
