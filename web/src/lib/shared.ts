// An outside person's calls (#198/2/3): their sign-in has no identity on the board, so it isn't a board session (api.svelte.ts);
// the token is fetched per call and kept nowhere. An admin opening the same page gets a preview.
import { API } from '#lib/api.svelte.ts';
export class NotSignedIn extends Error {}
export async function shared<T>(fn: 'shared_list' | 'shared_item' | 'shared_file', body: object = {}): Promise<T> {
	const token = (await (await fetch('/auth/token', { cache: 'no-store' })).json()).token;
	if (!token) throw new NotSignedIn();
	const r = await fetch(`${API}/rpc/${fn}`, { method: 'POST', headers: { Accept: 'application/json', 'Content-Type': 'application/json', Authorization: `Bearer ${token}` }, body: JSON.stringify(body) });
	const d = await r.json().catch(() => null);
	if (!r.ok) throw new Error(d?.message ?? 'The board did not answer, please try again.');
	return d;
}
export const signInHref = () => `/auth/login?next=${encodeURIComponent(location.pathname + location.search)}`;
