// GET: [{email, name}] of the people known at auth, for an admin's sharing form (#198/2/3). Nothing is stored here.
import { json } from '@sveltejs/kit';
import { knownPeople } from '#lib/server/auth.js';
import type { RequestHandler } from './$types';

export const GET: RequestHandler = async ({ locals }) => {
	const r = await knownPeople(locals.auth);
	return json(r.status === 200 ? (r.body.people ?? []) : { error: 'not available' }, { status: r.status === 200 ? 200 : r.status || 503, headers: { 'Cache-Control': 'no-store' } });
};
