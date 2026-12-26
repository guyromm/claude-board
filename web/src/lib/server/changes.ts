// One LISTEN connection for the whole server (#65/33/1). board.notify_changed() sends the name of a changed table;
// each open tab holds one request on /changes, answered with the names that changed since the tab's last answer.
// Names only, never content: the tab then re-fetches through the API with its own rights.
import pg from 'pg';

const HOLD_MS = 45_000;    // below nginx's 60 s read timeout
const GATHER_MS = 300;     // one action touches several tables: answer once
const MAX_WAITING = 500;

const boot = Date.now().toString(36);   // a restart starts a new count
let seq = 0;
const at = new Map<string, number>();
const waiting = new Set<() => void>();
let up = false, started = false, stopping = false, client: pg.Client | undefined, gather: ReturnType<typeof setTimeout> | undefined;

function release() {
	gather = undefined;
	for (const w of [...waiting]) w();
}
// A stop must not wait for us: held requests (the server gives open ones up to 30 s) and the open connection would
// keep the old process alive, and the restart loop starts the new one only when it's gone.
function stop() {
	stopping = true; up = false;
	release();
	client?.end().catch(() => {});
}
async function connect() {
	if (stopping) return;
	const c = client = new pg.Client({
		host: process.env.PGHOST || '/var/run/postgresql', database: process.env.PGDATABASE || 'board',
		application_name: 'board-ui changes', keepAlive: true
	});
	let over = false;
	const retry = (e?: Error) => {
		if (over) return;
		over = true; up = false;
		if (stopping) return;
		console.error('changes: connection lost, retry in 5 s', e?.message ?? '');
		c.end().catch(() => {});
		release();                     // the tabs go back to their timers meanwhile
		setTimeout(connect, 5000);
	};
	c.on('error', retry);
	c.on('end', () => retry());
	c.on('notification', (n) => {
		at.set(n.payload ?? '', ++seq);
		gather ??= setTimeout(release, GATHER_MS);
	});
	try { await c.connect(); await c.query('LISTEN board_changed'); }
	catch (e) { return retry(e as Error); }
	at.set('*', ++seq);              // anything may have changed while nobody listened
	up = true;
}

const since = (n: number) => [...at].filter(([, v]) => v > n).map(([k]) => k);

/** null = no live connection (or too many tabs): the tab uses its timers. */
export async function changes(mark: string | null, signal: AbortSignal): Promise<{ mark: string; changed: string[] } | null> {
	if (!started) {
		started = true;
		process.once('SIGTERM', stop); process.once('SIGINT', stop);
		await connect();
	}
	const [b, n] = (mark ?? '').split('.');
	if (!up || waiting.size >= MAX_WAITING) return null;
	const now = () => `${boot}.${seq}`;
	if (!mark) return { mark: now(), changed: [] };
	if (b !== boot) return { mark: now(), changed: ['*'] };
	const from = Number(n) || 0;
	if (!since(from).length)
		await new Promise<void>((ok) => {
			const done = () => { clearTimeout(t); waiting.delete(done); signal.removeEventListener('abort', done); ok(); };
			const t = setTimeout(done, HOLD_MS);
			waiting.add(done);
			signal.addEventListener('abort', done);
			if (signal.aborted) done();
		});
	return up ? { mark: now(), changed: since(from) } : null;
}
