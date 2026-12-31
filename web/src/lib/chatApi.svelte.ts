// THE AGENTS' CHATS WITHOUT A SECOND SIGN-IN (guy 12-31, #1753). The board runs claude-ui itself and talks to the agent's own API.
// auth gives THIS BROWSER, with guy's sign-in there, a 15-minute token per system (doc:design-auth, section 6). It is kept in this
// module's memory only: never in storage, a URL, a log or the board's server.
import { api } from '#lib/api.svelte.ts';

const ASK = 'https://auth.webgma.co.il/api/page_token', RENEW_MS = 11 * 60_000;
type Chat = { agent: string; url: string; system: string };
type Token = { value: string; at: number };

let list: Promise<Map<string, Chat>> | null = null;
/** The agent's chat API, or null when the board can't run its chat (yet). */
export async function chatApi(agent: string): Promise<Chat | null> {
	list ??= api<Chat[]>('/chat_api?select=agent,url,system').then((r) => new Map(r.data.map((c) => [c.agent, c])));
	try { return (await list).get(agent) ?? null; } catch { list = null; return null; }
}

const tokens = new Map<string, Token>(), asking = new Map<string, Promise<string | null>>();
export const refusal = new Map<string, string>();   // system -> auth's reason, for the reader

export function renew(system: string): Promise<string | null> {
	let p = asking.get(system);
	if (!p) {
		p = (async () => {
			try {
				const r = await fetch(ASK, { method: 'POST', credentials: 'include', headers: { 'content-type': 'application/json' }, body: JSON.stringify({ system }), signal: AbortSignal.timeout(10_000) });
				const j = await r.json().catch(() => ({}));
				if (r.ok && j.access_token) { tokens.set(system, { value: j.access_token, at: Date.now() }); refusal.delete(system); return j.access_token as string; }
				if (r.status === 401 || r.status === 403) tokens.delete(system);
				refusal.set(system, String(j.error ?? r.status));
			} catch { refusal.set(system, 'no answer'); }
			return tokens.get(system)?.value ?? null;
		})().finally(() => setTimeout(() => asking.delete(system), 5000));   // several calls that fail together ask once
		asking.set(system, p);
	}
	return p;
}
/** The token now; one that nears its end is renewed on the side. Only an open chat calls this, so only open chats renew. */
export function tokenFor(system: string): string | null {
	const t = tokens.get(system);
	if (!t || Date.now() - t.at > RENEW_MS) void renew(system);
	return t?.value ?? null;
}
