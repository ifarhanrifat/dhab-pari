'use client'

import { forwardRef, useId, useState } from 'react'
import type { InputHTMLAttributes, TextareaHTMLAttributes } from 'react'
import { CircleAlert, Search, X } from 'lucide-react'

// Design order D1.3 (docs/design-order-dec28.md, section 2.5): one input
// shape (label above, 48px field, radius 12, tr-surface-2 fill, error
// state with a red border + circle-alert + Urdu message) used by every
// text/phone/numeric/search field in the app, instead of each page
// hand-rolling its own. tr-* tokens stand in for the brief's generic
// --ink-2/--surface-2 names, per the Stage 0 decision (src/lib/status.ts)
// to extend the existing token system rather than invent new names.

interface BaseFieldProps {
  label?: string
  error?: string
  helper?: string
  wrapperClassName?: string
}

export type InputProps = BaseFieldProps & InputHTMLAttributes<HTMLInputElement>

function FieldChrome({ label, error, helper, htmlFor, wrapperClassName = '', children }: BaseFieldProps & { htmlFor: string; children: React.ReactNode }) {
  return (
    <div className={`flex flex-col gap-1.5 ${wrapperClassName}`}>
      {label && <label htmlFor={htmlFor} className="font-sans text-[13px] font-semibold" style={{ color: 'var(--color-tr-text-muted)' }}>{label}</label>}
      {children}
      {error ? (
        <span className="flex items-center gap-1 font-sans text-[13px]" style={{ color: '#B91C1C' }}>
          <CircleAlert size={14} strokeWidth={2} />
          {error}
        </span>
      ) : helper ? (
        <span className="font-sans text-[13px]" style={{ color: 'var(--color-tr-text-muted)' }}>{helper}</span>
      ) : null}
    </div>
  )
}

const fieldClass = 'h-12 w-full rounded-xl border px-3.5 font-sans text-[15px] outline-none transition-colors placeholder:text-[var(--color-tr-text-faint)] disabled:opacity-60'

const fieldStyle = (hasError: boolean): React.CSSProperties => ({
  background: 'var(--color-tr-surface-2)',
  borderColor: hasError ? '#B91C1C' : 'var(--color-tr-border)',
  color: 'var(--color-tr-text)',
})

export const Input = forwardRef<HTMLInputElement, InputProps>(function Input(
  { label, error, helper, wrapperClassName, id, className = '', ...rest },
  ref
) {
  const autoId = useId()
  const fieldId = id ?? autoId
  return (
    <FieldChrome label={label} error={error} helper={helper} htmlFor={fieldId} wrapperClassName={wrapperClassName}>
      <input ref={ref} id={fieldId} className={`${fieldClass} ${className}`} style={fieldStyle(!!error)} {...rest} />
    </FieldChrome>
  )
})

export type TextareaProps = BaseFieldProps & TextareaHTMLAttributes<HTMLTextAreaElement>

export const Textarea = forwardRef<HTMLTextAreaElement, TextareaProps>(function Textarea(
  { label, error, helper, wrapperClassName, id, className = '', rows = 3, ...rest },
  ref
) {
  const autoId = useId()
  const fieldId = id ?? autoId
  return (
    <FieldChrome label={label} error={error} helper={helper} htmlFor={fieldId} wrapperClassName={wrapperClassName}>
      <textarea
        ref={ref}
        id={fieldId}
        rows={rows}
        className={`w-full rounded-xl border px-3.5 py-2.5 font-sans text-[15px] outline-none transition-colors placeholder:text-[var(--color-tr-text-faint)] disabled:opacity-60 resize-none ${className}`}
        style={fieldStyle(!!error)}
        {...rest}
      />
    </FieldChrome>
  )
})

// Live-formats to "03XX XXXXXXX" (space after the first 4 digits) as the
// user types, capped at 11 digits -- a *display* formatter. Storage/
// sharing already has its own normalizer (normalizePakPhone in
// src/lib/receiptExport.ts, which produces a 92-prefixed international
// string) that this doesn't touch or replace.
export function formatPakPhoneDisplay(raw: string): string {
  const digits = raw.replace(/\D/g, '').slice(0, 11)
  return digits.length > 4 ? `${digits.slice(0, 4)} ${digits.slice(4)}` : digits
}

export type PhoneInputProps = Omit<InputProps, 'inputMode' | 'dir' | 'onChange' | 'value' | 'type'> & {
  value: string
  onChange: (digitsOnly: string) => void
}

export const PhoneInput = forwardRef<HTMLInputElement, PhoneInputProps>(function PhoneInput(
  { value, onChange, placeholder = '03XX XXXXXXX', className = '', ...rest },
  ref
) {
  return (
    <Input
      ref={ref}
      type="tel"
      inputMode="numeric"
      dir="ltr"
      value={formatPakPhoneDisplay(value)}
      onChange={(e) => onChange(e.target.value.replace(/\D/g, '').slice(0, 11))}
      placeholder={placeholder}
      className={`ltr-num tabular-nums ${className}`}
      {...rest}
    />
  )
})

export type NumericInputProps = Omit<InputProps, 'inputMode' | 'dir' | 'type'>

export const NumericInput = forwardRef<HTMLInputElement, NumericInputProps>(function NumericInput(
  { className = '', ...rest },
  ref
) {
  return <Input ref={ref} type="text" inputMode="numeric" dir="ltr" className={`ltr-num tabular-nums ${className}`} {...rest} />
})

interface SearchFieldProps extends Omit<InputHTMLAttributes<HTMLInputElement>, 'value' | 'onChange'> {
  value: string
  onChange: (value: string) => void
}

export function SearchField({ value, onChange, placeholder, className = '', ...rest }: SearchFieldProps) {
  const [focused, setFocused] = useState(false)
  return (
    <div
      className={`flex items-center gap-2 h-11 rounded-xl border px-3 transition-colors ${className}`}
      style={{ background: 'var(--color-tr-surface-2)', borderColor: focused ? 'var(--color-tr-accent)' : 'var(--color-tr-border)' }}
    >
      <Search size={18} strokeWidth={1.75} className="shrink-0" style={{ color: 'var(--color-tr-text-muted)' }} />
      <input
        value={value}
        onChange={(e) => onChange(e.target.value)}
        onFocus={() => setFocused(true)}
        onBlur={() => setFocused(false)}
        placeholder={placeholder}
        className="flex-1 min-w-0 bg-transparent outline-none font-sans text-[15px] placeholder:text-[var(--color-tr-text-faint)]"
        style={{ color: 'var(--color-tr-text)' }}
        {...rest}
      />
      {value && (
        <button
          type="button"
          onClick={() => onChange('')}
          aria-label="صاف کریں"
          className="shrink-0 w-6 h-6 rounded-full flex items-center justify-center cursor-pointer"
          style={{ color: 'var(--color-tr-text-muted)' }}
        >
          <X size={14} strokeWidth={2} />
        </button>
      )}
    </div>
  )
}
