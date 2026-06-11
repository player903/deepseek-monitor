import * as React from 'react'
import { X } from 'lucide-react'
import { cn } from '../../lib/utils'
import { Button } from './button'

type DialogProps = {
  open: boolean
  title: string
  children: React.ReactNode
  onOpenChange: (open: boolean) => void
}

export function Dialog({ open, title, children, onOpenChange }: DialogProps) {
  React.useEffect(() => {
    if (!open) return undefined

    function handleKeyDown(event: KeyboardEvent) {
      if (event.key === 'Escape') onOpenChange(false)
    }

    window.addEventListener('keydown', handleKeyDown)
    return () => window.removeEventListener('keydown', handleKeyDown)
  }, [onOpenChange, open])

  if (!open) return null

  return (
    <div className="fixed inset-0 z-50 grid place-items-center overflow-y-auto bg-slate-950/52 p-4 backdrop-blur-xl" role="presentation">
      <section
        aria-modal="true"
        className={cn(
          'glass-scroll max-h-[calc(100vh-32px)] w-full max-w-[390px] overflow-y-auto rounded-[26px] border border-white/22 bg-[#0e3b45]/86 p-5 text-white shadow-[0_24px_80px_rgba(0,0,0,0.36)]',
          'before:pointer-events-none before:absolute before:inset-0',
        )}
        role="dialog"
      >
        <div className="mb-4 flex items-center justify-between gap-3">
          <h2 className="text-lg font-bold tracking-normal">{title}</h2>
          <Button aria-label="关闭设置" onClick={() => onOpenChange(false)} size="icon" type="button" variant="ghost">
            <X className="h-5 w-5" />
          </Button>
        </div>
        {children}
      </section>
    </div>
  )
}
