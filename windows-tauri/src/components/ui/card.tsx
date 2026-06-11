import * as React from 'react'
import { cn } from '../../lib/utils'

export const Card = React.forwardRef<HTMLDivElement, React.HTMLAttributes<HTMLDivElement>>(
  ({ className, ...props }, ref) => (
    <section
      ref={ref}
      className={cn(
        'rounded-[22px] border border-white/18 bg-white/12 shadow-[0_18px_40px_rgba(0,0,0,0.16)] backdrop-blur-2xl',
        className,
      )}
      {...props}
    />
  ),
)

Card.displayName = 'Card'
