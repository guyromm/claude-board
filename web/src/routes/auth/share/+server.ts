// POST {email, remove?}: an admin gives an outside person a sign-in for what was shared with them, or takes it back (#198/2/3).
// Which items they may open is board.share, checked by the database on every call.
import { json } from '@sveltejs/kit';
import { outsideAccess } from '#lib/server/auth.js';
import type { RequestHandler } from './$types';

export const POST: RequestHandler = async ({ locals, request }) => {
	if (!request.headers.get('content-type')?.startsWith('application/json')) return json({ error: 'JSON only' }, { status: 415 });
	const b = await request.json().catch(() => ({}));
	if (typeof b.email !== 'string') return json({ error: 'email is missing' }, { status: 400 });
	const r = await outsideAccess(locals.auth, b.email, b.remove === true);
	return r.status === 200 ? json({ result: r.body?.result }) : json({ error: r.body?.message || r.body?.error || 'the sign-in service did not answer' }, { status: r.status || 503 });
};
