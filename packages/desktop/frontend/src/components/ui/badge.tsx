import * as React from 'react';
import { cva, type VariantProps } from 'class-variance-authority';
import { Slot } from 'radix-ui';

import { cn } from '@/lib/utils';

const badgeVariants = cva(
	'group/badge inline-flex h-5 w-fit shrink-0 items-center justify-center gap-1 overflow-hidden rounded-md border border-transparent px-1.5 py-0.5 text-[11px] font-medium whitespace-nowrap transition-all focus-visible:border-ring focus-visible:ring-[3px] focus-visible:ring-ring has-data-[icon=inline-end]:pr-1.5 has-data-[icon=inline-start]:pl-1.5 aria-invalid:border-destructive aria-invalid:ring-destructive dark:aria-invalid:ring-destructive [&>svg]:pointer-events-none [&>svg]:size-3!',
	{
		variants: {
			variant: {
				default: 'bg-foreground text-background [a]:hover:bg-foreground/85',
				secondary: 'bg-muted text-muted-foreground [a]:hover:bg-accent',
destructive:
				'bg-destructive-soft text-destructive focus-visible:ring-destructive dark:bg-destructive-soft dark:focus-visible:ring-destructive [a]:hover:bg-destructive-soft',
			glass:
				'border border-border bg-card text-muted-foreground [a]:hover:bg-card [a]:hover:text-foreground',
			outline:
				'border-border text-muted-foreground [a]:hover:bg-accent',
				ghost: 'hover:bg-muted hover:text-muted-foreground dark:hover:bg-muted',
				link: 'text-primary underline-offset-4 hover:underline',
			},
		},
		defaultVariants: {
			variant: 'default',
		},
	},
);

function Badge({
	className,
	variant = 'default',
	asChild = false,
	...props
}: React.ComponentProps<'span'> & VariantProps<typeof badgeVariants> & { asChild?: boolean }) {
	const Comp = asChild ? Slot.Root : 'span';

	return (
		<Comp
			data-slot="badge"
			data-variant={variant}
			className={cn(badgeVariants({ variant }), className)}
			{...props}
		/>
	);
}

export { Badge, badgeVariants };
