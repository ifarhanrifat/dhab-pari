'use client'

import { useCallback, useState } from 'react'
import type { RefObject } from 'react'

// Design order D1.2 (docs/design-order-dec28.md, section 2.5): "never
// grey out the main action of a form. Keep it brand colour; on tap,
// scroll to and outline the first missing field with its message."
// So the primary button stays enabled/brand-colored always -- call
// validateAndFocus() from its onClick instead of disabling the button
// itself. Returns the field actually flagged (or null if everything's
// valid, meaning the caller should go ahead and submit).
export interface ValidationField {
  ref: RefObject<HTMLElement | null>
  valid: boolean
  message: string
}

export function useFormValidationFocus() {
  const [flaggedMessage, setFlaggedMessage] = useState<string | null>(null)

  const validateAndFocus = useCallback((fields: ValidationField[]): boolean => {
    const firstInvalid = fields.find((f) => !f.valid)
    if (!firstInvalid) {
      setFlaggedMessage(null)
      return true
    }
    setFlaggedMessage(firstInvalid.message)
    firstInvalid.ref.current?.scrollIntoView({ behavior: 'smooth', block: 'center' })
    firstInvalid.ref.current?.focus?.()
    return false
  }, [])

  const clearFlag = useCallback(() => setFlaggedMessage(null), [])

  return { flaggedMessage, validateAndFocus, clearFlag }
}
