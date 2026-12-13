import { client } from './client';

export type SuperagentPermissionMode = 'default' | 'accept_edits' | 'explore' | 'bypass' | 'dont_ask';

export interface SuperagentConfig {
	enabled: boolean;
	repo: string;
	repo_path: string;
	agent_id: string;
	chat_model_config: unknown;
	handle: string;
	allowlist: string[];
	permission_mode: SuperagentPermissionMode;
	poll_seconds: number;
	max_active: number;
	reply_language: 'zh' | 'en';
}

export interface SuperagentStatus {
	config: SuperagentConfig;
	running: boolean;
	last_poll_at: string | null;
	last_error: string | null;
	since: string | null;
	active: number;
}

export type SuperagentTicketStatus = 'queued' | 'running' | 'needs_person' | 'waiting' | 'failed' | 'done' | 'stopped';

export interface SuperagentTicket {
	id: string;
	thread: { number: number; pull: boolean; url: string; title: string };
	request: { author: string; body: string; url: string; at: string };
	branch: string;
	worktree: string;
	worktree_removed?: boolean;
	session_id: string | null;
	pull: { number: number; url: string; state: string } | null;
	status: SuperagentTicketStatus;
	error: string | null;
	created_at: string;
	updated_at: string;
	ended_at: string | null;
	outcome: string | null;
}

export interface SuperagentDecision {
	at: string;
	author: string;
	thread: number;
	url: string;
	action: 'new' | 'followup' | 'stop' | 'ignore';
	reason: string;
	ticket_id: string | null;
}

export const LIVE_TICKET_STATUSES: ReadonlySet<SuperagentTicketStatus> = new Set(['queued', 'running', 'needs_person', 'waiting', 'failed']);

export const superagentApi = {
	status: () => client.get<SuperagentStatus>('/admin/superagent', undefined, { silent: true }),
	update: (patch: Partial<SuperagentConfig>) => client.patch<{ config: SuperagentConfig }>('/admin/superagent', patch, undefined, { silent: true }),
	poll: () => client.post<unknown>('/admin/superagent/poll', undefined, undefined, { silent: true }),
	github: () => client.get<{ ok: boolean; login?: string; error?: string }>('/admin/superagent/github', undefined, { silent: true }),
	tickets: () => client.get<{ tickets: SuperagentTicket[]; total: number }>('/admin/superagent/tickets', undefined, { silent: true }),
	decisions: () => client.get<{ decisions: SuperagentDecision[]; total: number }>('/admin/superagent/decisions', undefined, { silent: true }),
	act: (id: string, action: 'stop' | 'retry' | 'cleanup') =>
		client.post<SuperagentTicket>(`/admin/superagent/tickets/${encodeURIComponent(id)}/${action}`, undefined, undefined, { silent: true }),
};
