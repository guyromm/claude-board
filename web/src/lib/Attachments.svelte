<script lang="ts" module>
	export type Attachment = { id: number; file_id: string; name: string; mime: string; size: number; message_id: number | null; doc_slug: string | null };
	const shown = new Map<string, Promise<string>>(); // pictures already fetched in this tab, as blob addresses
</script>

<script lang="ts">
	// Files attached to a message or a doc (#712): a chip per file; click downloads it (bytes come from Postgres).
	// A picture shows right there (guy 12-31), fetched when it comes near the screen; a click opens it full size in a new tab.
	import { api } from '#lib/api.svelte.ts';

	let { items }: { items: Attachment[] } = $props();
	let busy = $state('');
	let error = $state('');

	const fmtSize = (n: number) => (n < 1024 ? `${n} B` : n < 1048576 ? `${(n / 1024).toFixed(0)} KB` : `${(n / 1048576).toFixed(1)} MB`);

	const isPic = (a: Attachment) => /^image\/(png|jpe?g|webp|gif)$/.test(a.mime) && a.size < 6e6;
	let pics = $state<Record<string, string>>({});
	async function blobUrl(id: string) {
		const r = await api<{ b64: string; mime: string; name: string }>('/rpc/file_get', { body: { id } });
		return { name: r.data.name, url: URL.createObjectURL(new Blob([Uint8Array.from(atob(r.data.b64), (c) => c.charCodeAt(0))], { type: r.data.mime })) };
	}
	function near(el: HTMLElement, a: Attachment) {
		const io = new IntersectionObserver(async (es) => {
			if (!es.some((e) => e.isIntersecting)) return;
			io.disconnect();
			if (!shown.has(a.file_id)) shown.set(a.file_id, blobUrl(a.file_id).then((x) => x.url));
			try { pics[a.file_id] = await shown.get(a.file_id)!; } catch (e) { shown.delete(a.file_id); error = (e as Error).message; }
		}, { root: el.closest('.list'), rootMargin: '300px' });
		io.observe(el);
		return { destroy: () => io.disconnect() };
	}

	async function download(a: Attachment) {
		busy = a.file_id; error = '';
		try {
			const { url, name } = await blobUrl(a.file_id);
			const el = document.createElement('a');
			el.href = url; el.download = name; el.click();
			setTimeout(() => URL.revokeObjectURL(url), 60_000);
		} catch (e) { error = (e as Error).message; }
		busy = '';
	}
</script>

{#if items.length}
	<div class="att">
		{#each items.filter(isPic) as a (a.id)}
			<a class="pic" href={pics[a.file_id]} target="_blank" rel="noopener" title="{a.name}, full size" use:near={a}>
				{#if pics[a.file_id]}<img src={pics[a.file_id]} alt={a.name} />{:else}<span class="muted">🖼 {a.name} …</span>{/if}
			</a>
		{/each}
		{#each items as a (a.id)}
			<button type="button" class="chip" onclick={() => download(a)} disabled={busy === a.file_id} title={`${a.mime}, download`}>
				📎 {a.name} <span class="muted">{fmtSize(a.size)}</span>{busy === a.file_id ? ' …' : ''}
			</button>
		{/each}
		{#if error}<span class="err">{error}</span>{/if}
	</div>
{/if}

<style>
	.att { display: flex; flex-wrap: wrap; gap: 0.4rem; margin: 0.5rem 0 0.2rem; align-items: center; }
	.pic { flex-basis: 100%; min-height: 9rem; }
	.pic img { display: block; max-width: min(100%, 40rem); max-height: 60vh; border-radius: 8px; }
	.chip { font: inherit; font-size: 0.85rem; padding: 0.2rem 0.6rem; border: 1px solid var(--border, #ccc); border-radius: 999px;
		background: var(--bg-soft, transparent); color: inherit; cursor: pointer; max-width: 100%; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
	.chip:hover { border-color: var(--accent, #48f); }
	.muted { opacity: 0.65; }
	.err { color: var(--danger, #c33); font-size: 0.85rem; }
</style>
