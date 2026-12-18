import { redirect } from '@sveltejs/kit';
// A link copied with trailing punctuation ("/reviews/3167)" from a markdown link, guy 12-18) reached the API as NaN:
// keep the leading digits and redirect to the clean URL.
export function load({ params, url }) {
	if (!/^\d+$/.test(params.id)) {
		const n = params.id.match(/^\d+/)?.[0];
		if (n) redirect(308, `/reviews/${n}${url.search}${url.hash}`);
	}
}
