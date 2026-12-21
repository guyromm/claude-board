// A request to an agent for its chat summary of one PERIOD (guy 12-21, #65/37/3): a UTC day 'YYYY-MM-DD' or an ISO week
// 'YYYY-Www' (Monday to Sunday, UTC; guy 12-21: weeks of the year, so they fit a table, not 'the last 7 days'). A board
// message from the signed-in admin, used by /summaries, /summaries/weeks and /summary (↻). Every period is saved as its
// own doc chat-summary-<agent>-<period>, today and this week too: the agent's live doc (chat-summary-<agent>) is its own
// rolling summary over its window (agent.summary_days: 7 for most) and never stands in for one day or one week.
import { api } from '#lib/api.svelte.ts';

const DAY = 86400_000;
export const utcToday = () => new Date().toISOString().slice(0, 10);
export const isWeek = (p: string) => /^\d{4}-W\d{2}$/.test(p);
// doc slugs are lower case: a week doc is chat-summary-<h>-<yyyy>-w<ww>
export const periodDoc = (h: string, p: string) => `chat-summary-${h}-${p.toLowerCase()}`;
export const periodAgent = (h: string, p: string) => `${h}-${p.toLowerCase()}`;
// a period doc's agent path '<h>-<YYYY-MM-DD>' or '<h>-<YYYY-Www>' split into agent and period
export const splitPeriodAgent = (a: string): { h: string; day: string | null; week: string | null } => {
	const m = a.match(/^(.+)-(\d{4}-\d{2}-\d{2})$/);
	if (m) return { h: m[1], day: m[2], week: null };
	const w = a.match(/^(.+)-(\d{4}-[wW]\d{2})$/);
	return w ? { h: w[1], day: null, week: w[2].toUpperCase() } : { h: a, day: null, week: null };
};
export const splitDayAgent = splitPeriodAgent;
export const shiftDay = (d: string, n: number) => new Date(Date.parse(d + 'T00:00:00Z') + n * DAY).toISOString().slice(0, 10);
// ISO week of a day: the week (Mon..Sun) whose Thursday falls in the ISO year
export function isoWeek(d: string): string {
	const t = new Date(d + 'T00:00:00Z');
	const dow = (t.getUTCDay() + 6) % 7; // Mon = 0
	const thu = new Date(t.getTime() + (3 - dow) * DAY);
	const y = thu.getUTCFullYear();
	const jan4 = new Date(Date.UTC(y, 0, 4));
	const wk1 = new Date(jan4.getTime() - ((jan4.getUTCDay() + 6) % 7) * DAY);
	const n = Math.floor((t.getTime() - dow * DAY - wk1.getTime()) / (7 * DAY)) + 1;
	return `${y}-W${String(n).padStart(2, '0')}`;
}
// the Monday of an ISO week 'YYYY-Www'
export function weekMonday(w: string): string {
	const [y, n] = [Number(w.slice(0, 4)), Number(w.slice(6))];
	const jan4 = new Date(Date.UTC(y, 0, 4));
	const wk1 = jan4.getTime() - ((jan4.getUTCDay() + 6) % 7) * DAY;
	return new Date(wk1 + (n - 1) * 7 * DAY).toISOString().slice(0, 10);
}
export const shiftWeek = (w: string, n: number) => isoWeek(shiftDay(weekMonday(w), 7 * n));
export const thisWeek = () => isoWeek(utcToday());
export const periodLabel = (p: string) => (isWeek(p) ? `${p} (${weekMonday(p).slice(5)} – ${shiftDay(weekMonday(p), 6).slice(5)})` : p);
export const periodPath = (h: string, p: string) => `/summary/${h}/${isWeek(p) ? 'w' : 'd'}/${p}`;

/** asks (after a confirm) and returns the message id, or null if cancelled */
export async function requestSummary(h: string, p: string, had: boolean): Promise<number | null> {
	const wk = isWeek(p);
	const span = wk ? `the week ${p}, Monday ${weekMonday(p)} to Sunday ${shiftDay(weekMonday(p), 6)} (UTC)` : `${p} (UTC day)`;
	const doc = periodDoc(h, p);
	if (!confirm(`Ask ${h} to ${had ? 're' : ''}generate its chat summary for ${wk ? 'week ' : ''}${p}? It costs that agent a model run.`)) return null;
	const body = [
		`guy asks (from https://board.webgma.co.il${periodPath(h, p)}) for your chat summary of ${span}, ${had ? 'regenerated' : 'made now'}.`,
		'',
		`- Cover only your chat in ${wk ? 'that week' : 'that day'}: guy's messages and asks, your answers, decisions, new facts. Nothing from before or after it, even if your live summary still carries it. Leave out routine agent traffic.`,
		'- Shape (the same as board\'s summary, https://board.webgma.co.il/summary): first one ```mermaid flowchart TB, one short node per topic (newest topics first, labels under ~30 chars, <br/> to wrap), each node coloured by state with :::open (needs guy), :::doing or :::done, edges only between related topics, and these three lines at the end of the diagram:',
		'  classDef open fill:#fde2e2,stroke:#c00',
		'  classDef doing fill:#fff4cc,stroke:#b80',
		'  classDef done fill:#e2f5e2,stroke:#080',
		'- Under the diagram: "Red = needs you · yellow = in progress · green = done · click a box to open its task.", then ## Needs you / ## In progress / ## Decided / done, one line per item with its task or review link.',
		'- Make every diagram node that has a task, review, thread or doc clickable: after the nodes add one line per node, `click NODE href "https://board.webgma.co.il/tasks/65/37" _blank` (reviews /reviews/ID, threads /m/ID, docs /docs/SLUG; full URLs).',
		`- Save it with: board doc save ${doc} -f FILE (a doc of its own for that ${wk ? 'week' : 'day'}; your live doc chat-summary-${h} stays as it is).`,
		`- It then shows at https://board.webgma.co.il${periodPath(h, p)} and on https://board.webgma.co.il/summaries${wk ? '/weeks' : ''}. No reply needed (task #65/37).`
	].join('\n');
	const { data } = await api<{ id: number }>('/rpc/post', { body: { recipients: h, subject: `Your chat summary for ${wk ? 'week ' : ''}${p}, please (#65/37)`, tags: '', systems: '', body } });
	return data.id;
}
