// GET /changes?mark=M : held until a table in board.notify_changed() changes, at most 45 s (#65/33/1).
import { json } from '@sveltejs/kit';
import { changes } from '#lib/server/changes.ts';
import { signedIn } from '#lib/server/auth.js';
import type { RequestHandler } from './$types';

const headers = { 'Cache-Control': 'no-store' };
export const GET: RequestHandler = async (event) => {
	if (!(await signedIn(event))) return json({ error: 'not signed in' }, { status: 401, headers });
	const r = await changes(event.url.searchParams.get('mark'), event.request.signal);
	return r ? json(r, { headers }) : json({ error: 'no live connection' }, { status: 503, headers });
};
