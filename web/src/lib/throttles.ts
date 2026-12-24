// Throttles (guy 12-17, #65/41): how often the board wakes agents; set on /admin/throttles, per agent on /admin.
import { api } from '#lib/api.svelte.ts';

export type Throttles = { idle_nudge_every: string; pm_sweep_every: string; summary_delay: string; summary_every: string; summary_pct: number; pm_notify_hourly: number; auto_compact_k: number; agents: Record<string, string> };
export const EVERY = [['30 minutes', '30 min'], ['01:00:00', '1 h'], ['01:30:00', '1.5 h'], ['02:00:00', '2 h'], ['06:00:00', '6 h'], ['12:00:00', '12 h'], ['1 day', '24 h'], ['infinity', 'never']];
export const COMPACT = [['0', 'off'], ['150', '150k'], ['200', '200k'], ['250', '250k'], ['300', '300k'], ['400', '400k']];
// automatic chat summaries (guy 12-24), set on /summaries
export const SUMMARY = [['infinity', 'off'], ['01:00:00', 'every hour'], ['03:00:00', 'every 3 h'], ['06:00:00', 'every 6 h'], ['12:00:00', 'every 12 h'], ['1 day', 'every day'], ['3 days', 'every 3 days'], ['7 days', 'every week']];
export const SUMMARY_PCT = [['0', 'off'], ['10', '10% new'], ['25', '25% new'], ['50', '50% new'], ['75', '75% new'], ['90', '90% new']];
export const DELAY = [['00:01:00', '1 min'], ['00:10:00', '10 min'], ['00:30:00', '30 min'], ['01:00:00', '1 h']];

// Postgres prints intervals as 01:00:00 / 1 day / 00:30:00: compare by seconds so any spelling matches an option
export function secs(v: string): number {
	if (v === 'infinity') return Infinity;
	let n = 0; const d = /(\d+) days?/.exec(v); if (d) n += +d[1] * 86400;
	const m = /(\d+) minutes?/.exec(v); if (m) n += +m[1] * 60;
	const t = /(\d+):(\d+):(\d+)/.exec(v); if (t) n += +t[1] * 3600 + +t[2] * 60 + +t[3];
	return n;
}
export const pick = (v: string | undefined, opts: string[][]) => (v ? (opts.find((o) => secs(o[0]) === secs(v))?.[0] ?? v) : '');

export const getThrottles = async () => (await api<Throttles>('/rpc/throttles', { body: {} })).data;
export const setThrottle = async (name: string, value: string) => (await api<Throttles>('/rpc/set_throttle', { body: { name, value } })).data;
export const setAgentNudge = async (handle: string, every: string) => (await api<Throttles>('/rpc/set_agent_nudge', { body: { handle, every } })).data;
export const setAgentSummary = async (handle: string, every: string) => { await api('/rpc/set_agent_summary', { body: { handle, every } }); };
export const summaryNow = async (handle: string) => { await api('/rpc/summary_now', { body: { handle } }); };
export const setAgentSummaryPct = async (handle: string, pct: string) => { await api('/rpc/set_agent_summary_pct', { body: { handle, pct } }); };
// every agent's automatic-summary rule ('' = the default) and how much is new since its last summary
export type SummaryRules = { every: string; pct: string; agents: Record<string, { every: string; pct: string; total: number; fresh: number }> };
export async function loadSummaryRules(): Promise<SummaryRules> {
	const [s, t, n] = await Promise.all([
		api<{ handle: string; summary_every: string | null; summary_pct: number | null }[]>('/summary_settings?select=handle,summary_every,summary_pct'), getThrottles(),
		api<{ handle: string; total: number; fresh: number }[]>('/rpc/summary_new', { body: {} })]);
	const by = new Map(n.data.map((x) => [x.handle, x]));
	return { every: t.summary_every, pct: String(t.summary_pct), agents: Object.fromEntries(s.data.map((x) => [x.handle, {
		every: x.summary_every ?? '', pct: x.summary_pct == null ? '' : String(x.summary_pct), total: by.get(x.handle)?.total ?? 0, fresh: by.get(x.handle)?.fresh ?? 0 }])) };
}
