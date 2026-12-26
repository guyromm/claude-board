// Run `fn` every `ms` while the tab is visible, and once immediately when it becomes visible again.
// With `topics` (table names, see board.notify_changed()) `fn` runs the moment one of them changes, and the timer
// slows to SLOW_MS while the tab's /changes request is up (#65/33/1); without it, the timer runs as before.
// Returns a cleanup function, so it can be returned straight from an $effect.
type Sub = { topics: string[]; fire: () => void };
const subs = new Set<Sub>();
const SLOW_MS = 120_000;
const GAP_MS = 3000;      // a busy table reloads a page at most this often
let live = false, running = false, mark = '';
let held: AbortController | undefined;

const visible = () => document.visibilityState === 'visible';
const sleep = (ms: number) => new Promise((ok) => setTimeout(ok, ms));

// one request per tab, however many subscribers; none while the tab is hidden or nobody subscribes
async function listen() {
	if (running) return;
	running = true;
	let pause = 5000;
	while (subs.size && visible()) {
		held = new AbortController();
		try {
			const r = await fetch('/changes?mark=' + mark, { cache: 'no-store', signal: AbortSignal.any([held.signal, AbortSignal.timeout(60_000)]) });
			if (!r.ok) throw new Error(String(r.status));
			const d: { mark: string; changed: string[] } = await r.json();
			mark = d.mark; live = true; pause = 5000;
			for (const s of [...subs]) if (d.changed.includes('*') || s.topics.some((t) => d.changed.includes(t))) s.fire();
		} catch {
			live = false;
			if (!visible() || !subs.size) break;
			await sleep(pause);
			pause = Math.min(pause * 2, 60_000);
		}
	}
	live = false; running = false;
	if (subs.size && visible()) void listen();   // someone came back while the loop was ending
}

export function every(ms: number, fn: () => void, topics?: string[]): () => void {
	let last = Date.now(), soon: ReturnType<typeof setTimeout> | undefined;
	const run = () => { clearTimeout(soon); soon = undefined; if (visible()) { last = Date.now(); fn(); } };
	const timer = setInterval(() => { if (!topics || !live || Date.now() - last >= SLOW_MS) run(); }, ms);
	const vis = () => { if (visible()) { run(); if (topics) void listen(); } else held?.abort(); };
	document.addEventListener('visibilitychange', vis);
	const sub: Sub | undefined = topics && { topics, fire: () => { soon ??= setTimeout(run, Math.max(0, last + GAP_MS - Date.now())); } };
	if (sub) { subs.add(sub); void listen(); }
	return () => {
		clearInterval(timer); clearTimeout(soon);
		document.removeEventListener('visibilitychange', vis);
		if (sub) { subs.delete(sub); if (!subs.size) held?.abort(); }
	};
}

export const REFRESH_MS = 15_000;
