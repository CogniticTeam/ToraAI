import unidiff from 'unidiff';

import { defaultRenderBody } from './DefaultRenderer';
import { DiffPreview } from './DiffPreview';
import type { ToolCallWithResult, ToolRenderer } from './types';
import {
	countDiffStats,
	DiffStats,
	FramedFileBody,
	getResultDiff,
	getResultDiffStats,
	parseInput,
	toolArgClass,
	toolLabelClass,
	tryGetFileName,
	tryGetFilePath,
} from '@/components/chat/tool-renderers/_shared.tsx';
import { getToolDisplayName } from '@/lib/toolDisplayName';

/**
 * Count the real inserted / deleted lines between ``oldText`` and ``newText``
 * by computing a unified diff and tallying the leading ``+`` / ``-`` markers.
 * This is the per-occurrence diff size — for ``replace_all`` the backend
 * reports the totalled counts via ``result.metadata`` (see ``countDiffStats``).
 */
function countLineChanges(
	oldText: string,
	newText: string,
): { insertions: number; deletions: number } {
	const diffText = unidiff.diffAsText(oldText, newText, { context: 0 });
	return countDiffStats(diffText);
}

/**
 * Insert/delete counts for the header badge. Prefer the backend post-execution
 * diff (correct for ``replace_all`` and absolute line numbers); before it
 * arrives, fall back to a per-occurrence client-side estimate of
 * ``old_string`` / ``new_string``.
 */
function headerStats(pair: ToolCallWithResult) {
	const stats = getResultDiffStats(pair.result);
	if (stats) return stats;
	const input = parseInput(pair.call.input);
	if ('start_line' in input || 'end_line' in input) return undefined;
	const oldString = typeof input.old_string === 'string' ? input.old_string : '';
	const newString = typeof input.new_string === 'string' ? input.new_string : '';
	return countLineChanges(oldString, newString);
}

export const EditRenderer: ToolRenderer = {
	getDisplayName: (call, t) => getToolDisplayName(call.name, t),

	renderConfirmBody: (call) => {
		const { start_line, end_line } = parseInput(call.input);
		const range = typeof start_line === 'number' && typeof end_line === 'number'
			? `:${start_line}–${end_line}` : '';
		return (
			<div className="w-full max-w-full overflow-hidden break-words">
				<div className="text-secondary-foreground">{tryGetFilePath(call.input)}{range}</div>
			</div>
		);
	},

	renderHeader: (pair, t) => {
		// While the tool-call JSON is still streaming, ``call.input`` is a partial
		// dict and the file name / diff can't be trusted yet — show just the label.
		const fileName = tryGetFileName(pair.call.input);
		if (!fileName) return <span className={toolLabelClass}>{getToolDisplayName(pair.call.name, t)}</span>;
		const stats = headerStats(pair);
		return (
			<>
				<span className={toolLabelClass}>{getToolDisplayName(pair.call.name, t)}</span>
				<span className={toolArgClass}>{fileName}</span>
				{stats && <DiffStats {...stats} />}
			</>
		);
	},

	renderBody: (pair, t) => {
		// Until the call has actually run there's no file change to frame — the
		// input is still streaming in as partial JSON.
		if (!pair.result || pair.result.state === 'running') return undefined;
		if (pair.result.state === 'success') {
			// The backend Edit tool always attaches a unified diff (absolute line
			// numbers, one hunk per replaced occurrence). A client-side diff of
			// old_string/new_string would be misleading, so if it's missing we
			// fall through to the default result body rather than fabricate one.
			const diff = getResultDiff(pair.result);
			if (diff) {
				return (
					<FramedFileBody filePath={tryGetFilePath(pair.call.input)}>
						<DiffPreview unifiedDiff={diff} />
					</FramedFileBody>
				);
			}
		}
		// Errors / interruptions aren't file content, so drop the path frame.
		return defaultRenderBody(pair, t);
	},
};
