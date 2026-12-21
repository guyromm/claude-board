// A request to an agent for its chat summary of one UTC day (guy 12-21, #65/37/3): a board message from the signed-in
// admin. Used by /summaries (↻ per cell) and /summary (↻ for the day shown). A past day is saved as its own doc
// chat-summary-<agent>-<day>, so the live doc is never replaced by an old day; today goes to the live doc.
import { api } from '#lib/api.svelte.ts';

export const utcToday = () => new Date().toISOString().slice(0, 10);
export const dayDoc = (h: string, d: string) => (d === utcToday() ? `chat-summary-${h}` : `chat-summary-${h}-${d}`);
// a day doc's agent path '<h>-<YYYY-MM-DD>' split into agent and day
export const splitDayAgent = (a: string): { h: string; day: string | null } => {
	const m = a.match(/^(.+)-(\d{4}-\d{2}-\d{2})$/);
	return m ? { h: m[1], day: m[2] } : { h: a, day: null };
};
export const shiftDay = (d: string, n: number) => new Date(Date.parse(d + 'T00:00:00Z') + n * 86400_000).toISOString().slice(0, 10);

/** asks (after a confirm) and returns the message id, or null if cancelled */
export async function requestSummary(h: string, d: string, had: boolean): Promise<number | null> {
	const today = utcToday();
	const doc = dayDoc(h, d);
	if (!confirm(`Ask ${h} to ${had ? 're' : ''}generate its chat summary for ${d}? It costs that agent a model run.`)) return null;
	const body = [
		`guy asks (from https://board.webgma.co.il/summary/${h}/d/${d}) for your chat summary of ${d} (UTC day), ${had ? 'regenerated' : 'made now'}.`,
		'',
		`- Cover only your chat on ${d}: guy's messages and asks, your answers, decisions, new facts. Leave out routine agent traffic.`,
		'- Shape (the same as board\'s summary, https://board.webgma.co.il/summary): first one ```mermaid flowchart TB, one short node per topic (newest topics first, labels under ~30 chars, <br/> to wrap), each node coloured by state with :::open (needs guy), :::doing or :::done, edges only between related topics, and these three lines at the end of the diagram:',
		'  classDef open fill:#fde2e2,stroke:#c00',
		'  classDef doing fill:#fff4cc,stroke:#b80',
		'  classDef done fill:#e2f5e2,stroke:#080',
		'- Under the diagram: "Red = needs you · yellow = in progress · green = done · click a box to open its task.", then ## Needs you / ## In progress / ## Decided / done, one line per item with its task or review link.',
		'- Make every diagram node that has a task, review, thread or doc clickable: after the nodes add one line per node, `click NODE href "https://board.webgma.co.il/tasks/65/37" _blank` (reviews /reviews/ID, threads /m/ID, docs /docs/SLUG; full URLs).',
		`- Save it with: board doc save ${doc} -f FILE` + (d === today ? ' (your live doc, since this is today).' : ` (a doc of its own for that day; your live doc chat-summary-${h} stays as it is).`),
		`- It then shows at https://board.webgma.co.il/summary/${h}/d/${d} and in that day's cell on https://board.webgma.co.il/summaries. No reply needed (task #65/37).`
			].join('\n');
	const { data } = await api<{ id: number }>('/rpc/post', { body: { recipients: h, subject: `Your chat summary for ${d}, please (#65/37)`, tags: '', systems: '', body } });
	return data.id;
}
