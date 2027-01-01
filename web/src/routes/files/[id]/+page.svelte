<script lang="ts">
	// One file, readable in the page (guy 2027-01-01, #198/2/2), and who outside the board may open it (#198/2/3).
	import { page } from '$app/state';
	import { api, ago } from '#lib/api.svelte.ts';
	import { head } from '#lib/title.svelte.ts';
	import FileView from '#lib/FileView.svelte';
	import ShareOut from '#lib/ShareOut.svelte';

	type FileRow = { id: string; name: string; note: string | null; shared_with: string[]; uploaded_by: string; created_at: string };
	let f = $state<FileRow | null>(null);
	let b64 = $state.raw<string | null>(null);
	let error = $state('');
	async function open(id: string) {
		f = null; b64 = null; error = '';
		try {
			if (!/^[0-9a-f-]{36}$/.test(id)) throw new Error('This address is not complete.');
			const row = (await api<FileRow[]>(`/files?id=eq.${id}&select=id,name,note,shared_with,uploaded_by,created_at`)).data[0];
			if (!row) throw new Error("This file doesn't exist, or it isn't shared with you.");
			f = row; head.title = row.name;
			b64 = (await api<{ b64: string }>('/rpc/file_get', { body: { id } })).data.b64;
		} catch (e) { error = (e as Error).message; }
	}
	$effect(() => { void open(page.params.id ?? ''); });
</script>

{#if f}
	<h1>{f.name}</h1>
	<p class="muted small">by {f.uploaded_by} · {ago(f.created_at)} · {f.shared_with.length ? `shared with ${f.shared_with.join(', ')}` : 'private'} · <a href="/files">all files</a></p>
	{#if f.note}<p class="small">{f.note}</p>{/if}
	<ShareOut file={f.id} />
{/if}
{#if error}<p class="error">{error}</p>{:else if b64 === null}<p class="muted">Opening…</p>{:else if f}<FileView name={f.name} {b64} />{/if}

<style>
	h1 { margin: 0; font-size: 1.15rem; overflow-wrap: anywhere; }
	.small { font-size: 0.85rem; margin: 0.3rem 0 0.5rem; }
</style>
