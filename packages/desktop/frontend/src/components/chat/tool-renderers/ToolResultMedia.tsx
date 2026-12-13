import type { DataBlock, ToolResultBlock } from '@agentscope-ai/agentscope/message';
import { FileIcon, X } from 'lucide-react';
import * as mime from 'mime-types';
import { Dialog as DialogPrimitive } from 'radix-ui';
import { useState } from 'react';

import { useTranslation } from '@/i18n/useI18n';

/** Non-text outputs of a tool result (screenshots, audio, files). */
export function resultMedia(result?: ToolResultBlock): DataBlock[] {
	if (!result || typeof result.output === 'string' || !Array.isArray(result.output)) return [];
	return result.output.filter((block): block is DataBlock => block.type === 'data' && !!block.source?.media_type);
}

function sourceUrl(block: DataBlock): string | null {
	const { source } = block;
	if (source.type === 'base64') return /^[A-Za-z0-9+/=\s]+$/.test(source.data) ? `data:${source.media_type};base64,${source.data}` : null;
	// Only links the renderer can show without leaving the app's trust boundary.
	return /^(https?:|data:|blob:)/i.test(source.url) ? source.url : null;
}

function ImageThumb({ block, src }: { block: DataBlock; src: string }) {
	const { t } = useTranslation();
	const [open, setOpen] = useState(false);
	const label = block.name || t('tool.media.image');
	return (
		<>
			<button type="button" onClick={() => setOpen(true)} aria-label={t('tool.media.enlarge', { name: label })}
				className="group/media relative block overflow-hidden rounded-lg border border-border bg-muted/40 focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-ring">
				<img src={src} alt={label} loading="lazy" draggable={false}
					className="block max-h-56 w-auto max-w-[min(420px,100%)] object-contain transition-opacity group-hover/media:opacity-90" />
			</button>
			<DialogPrimitive.Root open={open} onOpenChange={setOpen}>
				<DialogPrimitive.Portal>
					<DialogPrimitive.Overlay className="app-no-drag fixed inset-0 z-50 bg-black/75 data-open:animate-in data-open:fade-in-0 data-closed:animate-out data-closed:fade-out-0" />
					<DialogPrimitive.Content aria-describedby={undefined} className="app-no-drag fixed inset-0 z-50 flex items-center justify-center p-10 outline-none" onClick={() => setOpen(false)}>
						<DialogPrimitive.Title className="sr-only">{label}</DialogPrimitive.Title>
						<img src={src} alt={label} className="max-h-full max-w-full rounded-lg object-contain shadow-2xl" onClick={event => event.stopPropagation()} />
						<DialogPrimitive.Close className="absolute top-4 right-4 flex size-8 items-center justify-center rounded-full bg-white/10 text-white hover:bg-white/20" aria-label={t('common.close')}>
							<X className="size-4" />
						</DialogPrimitive.Close>
					</DialogPrimitive.Content>
				</DialogPrimitive.Portal>
			</DialogPrimitive.Root>
		</>
	);
}

/** Shown under the tool row, outside the collapsible body, so a screenshot is visible at a glance. */
export function ToolResultMedia({ blocks }: { blocks: DataBlock[] }) {
	const { t } = useTranslation();
	if (!blocks.length) return null;
	return (
		<div className="mt-1.5 mb-1 flex flex-wrap items-start gap-2 ps-0.5" data-testid="tool-result-media">
			{blocks.map(block => {
				const src = sourceUrl(block);
				const kind = block.source.media_type.split('/')[0];
				if (src && kind === 'image') return <ImageThumb key={block.id} block={block} src={src} />;
				if (src && kind === 'audio') return <audio key={block.id} src={src} controls preload="metadata" className="h-9 max-w-full" />;
				if (src && kind === 'video') return <video key={block.id} src={src} controls preload="metadata" className="max-h-56 max-w-[min(420px,100%)] rounded-lg border border-border" />;
				const ext = (mime.extension(block.source.media_type) || 'bin').toUpperCase();
				return (
					<span key={block.id} className="inline-flex h-8 items-center gap-1.5 rounded-lg border border-border px-2.5 text-xs text-muted-foreground">
						<FileIcon className="size-3.5" />{block.name || t('tool.media.file')} · {ext}
					</span>
				);
			})}
		</div>
	);
}
