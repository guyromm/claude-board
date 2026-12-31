// GET /chat-frame?handle=H : may agent H's own chat page (claude_ui_url) be shown inside a board page? (quick menu's "chat here")
// Yes only for https sites under the board's own parent domain (elsewhere the browser withholds the sign-in cookies in a frame)
// whose headers don't forbid framing. Reads the agent with the CALLER's token; answers a yes/no only.
import { json } from '@sveltejs/kit';
import type { RequestHandler } from './$types';

const PGRST = process.env.PGRST_LOCAL || 'http://127.0.0.1:3070';
const headers = { 'Cache-Control': 'no-store' };
const known = new Map<string, { ok: boolean; at: number }>();
const KEEP_MS = 10 * 60_000;

const forbids = (h: Headers, board: string) => {
	const fa = /(?:^|[;,])\s*frame-ancestors\s+([^;,]*)/i.exec(h.get('content-security-policy') ?? '')?.[1];
	if (fa !== undefined) return !fa.split(/\s+/).some((s) => s === '*' || s === board || s === `https://${board}`); // it overrides x-frame-options
	return h.has('x-frame-options');
};

async function allowed(url: string, board: string): Promise<boolean> {
	const host = new URL(url).host;
	for (let hop = 0; hop < 4; hop++) {
		const r = await fetch(url, { redirect: 'manual', signal: AbortSignal.timeout(6000) });
		void r.body?.cancel();
		if (forbids(r.headers, board)) return false;
		const next = r.status >= 300 && r.status < 400 ? r.headers.get('location') : null;
		if (!next) return r.ok;
		const to = new URL(next, url);
		if (to.host !== host || to.protocol !== 'https:') return true; // off to the shared sign-in, which comes back here
		url = to.href;
	}
	return true;
}

export const GET: RequestHandler = async ({ request, url }) => {
	const auth = request.headers.get('authorization');
	if (!auth) return json({ error: 'not signed in' }, { status: 401, headers });
	const q = await fetch(`${PGRST}/agents?select=claude_ui_url&handle=eq.${encodeURIComponent(url.searchParams.get('handle') ?? '')}`, { headers: { authorization: auth } });
	if (!q.ok) return json({ error: 'not signed in' }, { status: q.status, headers });
	const chat: string | null = (await q.json())[0]?.claude_ui_url ?? null;
	const board = new URL(process.env.PUBLIC_ORIGIN || url.origin).host;
	const parent = board.split('.').slice(1).join('.');
	let u: URL | null = null;
	try { u = chat ? new URL(chat) : null; } catch { /* not a URL */ }
	if (!u || u.protocol !== 'https:' || u.port || !parent.includes('.') || !u.hostname.endsWith('.' + parent)) return json({ ok: false }, { headers });
	const had = known.get(u.href);
	if (had && Date.now() - had.at < KEEP_MS) return json({ ok: had.ok }, { headers });
	const ok = await allowed(u.href, board).catch(() => false);
	known.set(u.href, { ok, at: Date.now() });
	return json({ ok }, { headers });
};
