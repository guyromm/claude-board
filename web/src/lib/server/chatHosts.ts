// The hosts of the agents' chat APIs in use (board.chat_api, #1753), for the pages' content policy. Read from the table once a minute
// at most, so one row turns an agent's chat on or off without a restart.
import pg from 'pg';

const KEEP_MS = 60_000;
let hosts = '', read = 0, busy: Promise<void> | null = null;

async function load() {
	const c = new pg.Client({ host: process.env.PGHOST || '/var/run/postgresql', database: process.env.PGDATABASE || 'board', application_name: 'board-ui chat hosts', connectionTimeoutMillis: 3000 });
	c.on('error', () => {});
	try {
		await c.connect();
		const r = await c.query('SELECT url FROM board.chat_api WHERE live');
		hosts = [...new Set(r.rows.map((x) => new URL(x.url).origin))].join(' ');
	} catch (e) { console.error('chat hosts:', (e as Error).message); }   // the last known ones stay
	read = Date.now();
	await c.end().catch(() => {});
}
export async function chatHosts(): Promise<string> {
	if (Date.now() - read > KEEP_MS) busy ??= load().finally(() => (busy = null));
	if (!read) await busy;
	return hosts;
}
