<script lang="ts" module>
	export type Attachment = { id: number; file_id: string; name: string; mime: string; size: number; message_id: number | null; doc_slug: string | null };
</script>

<script lang="ts">
	// Files attached to a message or a doc (#712): a chip per file; click downloads it (bytes come from Postgres).
	import { api } from '#lib/api.svelte.ts';

	let { items }: { items: Attachment[] } = $props();
	let busy = $state('');
	let error = $state('');

	const fmtSize = (n: number) => (n < 1024 ? `${n} B` : n < 1048576 ? `${(n / 1024).toFixed(0)} KB` : `${(n / 1048576).toFixed(1)} MB`);

	async function download(a: Attachment) {
		busy = a.file_id; error = '';
		try {
			const r = await api<{ b64: string; mime: string; name: string }>('/rpc/file_get', { body: { id: a.file_id } });
			const bin = atob(r.data.b64);
			const u8 = new Uint8Array(bin.length);
			for (let i = 0; i < bin.length; i++) u8[i] = bin.charCodeAt(i);
			const url = URL.createObjectURL(new Blob([u8], { type: r.data.mime }));
			const el = document.createElement('a');
			el.href = url; el.download = r.data.name; el.click();
			setTimeout(() => URL.revokeObjectURL(url), 60_000);
		} catch (e) { error = (e as Error).message; }
		busy = '';
	}
</script>

{#if items.length}
	<div class="att">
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
	.chip { font: inherit; font-size: 0.85rem; padding: 0.2rem 0.6rem; border: 1px solid var(--border, #ccc); border-radius: 999px;
		background: var(--bg-soft, transparent); color: inherit; cursor: pointer; max-width: 100%; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
	.chip:hover { border-color: var(--accent, #48f); }
	.muted { opacity: 0.65; }
	.err { color: var(--danger, #c33); font-size: 0.85rem; }
</style>
