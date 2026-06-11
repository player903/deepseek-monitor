import * as React from 'react'
import { cva, type VariantProps } from 'class-variance-authority'
import { cn } from '../../lib/utils'

const buttonVariants = cva(
  'inline-flex items-center justify-center gap-2 whitespace-nowrap rounded-full text-sm font-semibold transition-all focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-white/50 disabled:pointer-events-none disabled:opacity-55',
  {
    variants: {
      variant: {
        default: 'bg-white/16 text-white shadow-[inset_0_1px_0_rgba(255,255,255,0.22)] ring-1 ring-white/18 hover:bg-white/22',
        primary: 'bg-sky-400 text-slate-950 shadow-[0_0_22px_rgba(56,189,248,0.36)] hover:bg-cyan-300',
        ghost: 'bg-transparent text-white/80 hover:bg-white/12 hover:text-white',
        danger: 'bg-red-500/18 text-red-100 ring-1 ring-red-300/24 hover:bg-red-500/26',
      },
      size: {
        default: 'h-10 px-4',
        sm: 'h-8 px-3 text-xs',
        icon: 'h-9 w-9 p-0',
        iconLg: 'h-10 w-10 p-0',
      },
    },
    defaultVariants: {
      variant: 'default',
      size: 'default',
    },
  },
)

export type ButtonProps = React.ButtonHTMLAttributes<HTMLButtonElement> &
  VariantProps<typeof buttonVariants>

export const Button = React.forwardRef<HTMLButtonElement, ButtonProps>(
  ({ className, variant, size, ...props }, ref) => (
    <button className={cn(buttonVariants({ variant, size }), className)} ref={ref} {...props} />
  ),
)

Button.displayName = 'Button'
