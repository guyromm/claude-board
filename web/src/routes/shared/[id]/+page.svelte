<script lang="ts">
	// One file or doc shared with an outside person (#198/2/3). Nothing else of the board is reachable with their sign-in.
	import { page } from '$app/state';
	import { renderDoc } from '#lib/render.ts';
	import { head } from '#lib/title.svelte.ts';
	import { NotSignedIn, shared, signInHref } from '#lib/shared.ts';
	import FileView from '#lib/FileView.svelte';
	type FileItem = { kind: 'file'; name: string; size: number; b64: string };
	type DocItem = { kind: 'doc'; name: string; format: 'md' | 'org'; body: string; files: { id: string; name: string; size: number }[] };
	let item = $state.raw<FileItem | DocItem | null>(null);
	let html = $state(''), error = $state(''), out = $state(false), busy = $state('');
	$effect(() => {
		const id = page.params.id ?? '';
		shared<FileItem | DocItem>('shared_item', { id }).then(async (r) => {
			if (r.kind === 'doc') html = plain(await renderDoc(r.format, r.body));
			item = r; head.title = r.name;
		}).catch((e) => (e instanceof NotSignedIn ? (out = true) : (error = /uuid/.test(e.message) ? 'This address is not complete.' : e.message)));
	});
	// links into the board would only lead this person to a sign-in: shown as text; other links open in a new tab
	function plain(h: string) {
		const d = new DOMParser().parseFromString(h, 'text/html');
		for (const a of d.querySelectorAll('a')) {
			if (a.getAttribute('href')?.startsWith('#')) continue;
			if (a.hostname === location.hostname || !/^(https?|mailto):$/.test(a.protocol)) a.replaceWith(...a.childNodes);
			else { a.target = '_blank'; a.rel = 'noopener noreferrer'; }
		}
		return d.body.innerHTML;
	}
	async function download(f: { id: string; name: string }) {
		busy = f.id;
		try {
			const r = await shared<FileItem | null>('shared_file', { share: page.params.id, file: f.id });
			if (!r) throw new Error('This file is not shared any more.');
			const url = URL.createObjectURL(new Blob([Uint8Array.from(atob(r.b64), (c) => c.charCodeAt(0))]));
			Object.assign(document.createElement('a'), { href: url, download: r.name }).click();
			setTimeout(() => URL.revokeObjectURL(url), 60_000);
		} catch (e) { error = (e as Error).message; }
		busy = '';
	}
</script>

{#if out}
	<div class="in"><h1>A page was shared with you</h1><p>Sign in with Google, with the address it was shared with.</p><a class="sso" href={signInHref()} data-sveltekit-reload>Sign in</a></div>
{:else if error}<p class="error">{error}</p>
{:else if !item}<p class="muted">Opening…</p>
{:else if item.kind === 'file'}<h1>{item.name}</h1><FileView name={item.name} b64={item.b64} plain />
{:else}
	{#each item.files as f (f.id)}<p><button onclick={() => download(f)} disabled={busy === f.id}>⬇ {f.name} ({Math.ceil(f.size / 1024)} KB)</button></p>{/each}
	<article class="doc" dir="auto">{@html html}</article>
{/if}

<style>
	h1 { font-size: 1.2rem; margin: 0 0 0.4rem; overflow-wrap: anywhere; }
	.in { max-width: 380px; margin: 3rem auto; }
	.sso { display: block; text-align: center; padding: 0.6rem; border: 1px solid currentColor; border-radius: 6px; font-weight: 600; }
	.doc { overflow-x: auto; }
	.doc :global(table) { border-collapse: collapse; font-size: 0.85rem; }
	.doc :global(th), .doc :global(td) { border: 1px solid #8884; padding: 0.3rem 0.5rem; text-align: start; }
</style>
