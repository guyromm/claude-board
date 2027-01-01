<script lang="ts">
	// One file, readable in the page (guy 2027-01-01, #198/2/2): tables (Excel, CSV), pictures and text show here; anything
	// else is a download. The sheet and the sort are in the address.
	import { page } from '$app/state';
	import { replaceState } from '$app/navigation';
	import { api, ago } from '#lib/api.svelte.ts';
	import { head } from '#lib/title.svelte.ts';
	import { readCsv, readSheets, type Sheet } from '#lib/sheet.ts';
	import SheetTable from '#lib/SheetTable.svelte';
	import Md from '#lib/Md.svelte';

	type FileRow = { id: string; name: string; mime: string; size: number; note: string | null; shared_with: string[]; uploaded_by: string; created_at: string };
	let f = $state<FileRow | null>(null);
	let error = $state(''), why = $state('');
	let url = $state('');
	let kind = $state<'' | 'table' | 'pic' | 'md' | 'text' | 'none'>('');
	let sheets = $state.raw<Sheet[]>([]);
	let body = $state('');
	let at = $state(0);
	let sort = $state<{ c: number; desc: boolean }[]>([]);
	const size = (n: number) => (n < 1024 ? `${n} B` : n < 1048576 ? `${(n / 1024).toFixed(0)} KB` : `${(n / 1048576).toFixed(1)} MB`);
	const PIC: Record<string, string> = { png: 'image/png', jpg: 'image/jpeg', jpeg: 'image/jpeg', webp: 'image/webp', gif: 'image/gif' };

	async function open(id: string) {
		f = null; error = why = ''; kind = ''; sheets = []; body = '';
		try {
			if (!/^[0-9a-f-]{36}$/.test(id)) throw new Error('This address is not complete.');
			const row = (await api<FileRow[]>(`/files?id=eq.${id}&select=id,name,mime,size,note,shared_with,uploaded_by,created_at`)).data[0];
			if (!row) throw new Error("This file doesn't exist, or it isn't shared with you.");
			f = row; head.title = row.name;
			const r = (await api<{ b64: string }>('/rpc/file_get', { body: { id } })).data;
			const u8 = Uint8Array.from(atob(r.b64), (c) => c.charCodeAt(0));
			const ext = /\.([a-z0-9]+)$/i.exec(row.name)?.[1].toLowerCase() ?? '';
			url = URL.createObjectURL(new Blob([u8], { type: PIC[ext] ?? 'application/octet-stream' }));
			const q = page.url.searchParams;
			at = Number(q.get('sheet') ?? 1) - 1 || 0;
			sort = (q.get('sort') ?? '').split(',').filter((x) => /^-?\d+$/.test(x)).map((x) => ({ c: Math.abs(+x) - 1, desc: x[0] === '-' }));
			try {
				if (ext === 'xlsx') { sheets = await readSheets(u8); kind = 'table'; }
				else if (ext === 'csv' || ext === 'tsv') { sheets = readCsv(new TextDecoder().decode(u8)); kind = 'table'; }
				else if (PIC[ext]) kind = 'pic';
				else if (u8.length < 2e6 && !u8.subarray(0, 8000).includes(0)) { body = new TextDecoder().decode(u8); kind = ext === 'md' ? 'md' : 'text'; }
				else kind = 'none';
			} catch (e) { why = (e as Error).message; kind = 'none'; }
			if (at < 0 || at >= sheets.length) at = 0;
		} catch (e) { error = (e as Error).message; }
	}
	$effect(() => { const id = page.params.id ?? ''; open(id); return () => { if (url) URL.revokeObjectURL(url); }; });
	function keep() {
		const u = new URL(location.href);
		if (at) u.searchParams.set('sheet', String(at + 1)); else u.searchParams.delete('sheet');
		if (sort.length) u.searchParams.set('sort', sort.map((k) => (k.desc ? '-' : '') + (k.c + 1)).join(',')); else u.searchParams.delete('sort');
		if (u.href !== location.href) replaceState(u, {});
	}
	$effect(() => { void [at, sort]; if (kind === 'table') keep(); });
</script>

{#if error}<p class="error">{error}</p>{:else if !f}<p class="muted">Opening…</p>{:else}
	<div class="head">
		<h1>{f.name}</h1>
		{#if url}<a class="dl" href={url} download={f.name}>⬇ Download ({size(f.size)})</a>{/if}
	</div>
	<p class="muted small">by {f.uploaded_by} · {ago(f.created_at)} · {f.shared_with.length ? `shared with ${f.shared_with.join(', ')}` : 'private'} · <a href="/files">all files</a></p>
	{#if f.note}<p class="small">{f.note}</p>{/if}
	{#if kind === ''}<p class="muted">Opening…</p>
	{:else if kind === 'table' && sheets.length}
		{#if sheets.length > 1}<div class="tabs">{#each sheets as s, i}<button class:on={i === at} onclick={() => { at = i; sort = []; }}>{s.name} <small>{s.rows.length > 1 ? s.rows.length - 1 : ''}</small></button>{/each}</div>{/if}
		{#key at}<SheetTable sheet={sheets[at]} bind:sort />{/key}
		{#if sheets[at].rows.length >= 5000}<p class="muted small">Only the first 5,000 rows are shown; the download has all of them.</p>{/if}
	{:else if kind === 'pic'}<img src={url} alt={f.name} />
	{:else if kind === 'md'}<Md text={body} />
	{:else if kind === 'text'}<pre dir="auto">{body}</pre>
	{:else}<p class="muted">This kind of file can't be shown here{why ? ` (${why})` : ''}; use the download.</p>{/if}
{/if}

<style>
	.head { display: flex; gap: 0.6rem 1rem; align-items: baseline; flex-wrap: wrap; }
	.head h1 { margin: 0; font-size: 1.15rem; overflow-wrap: anywhere; }
	.dl { font-weight: 600; white-space: nowrap; }
	.small { font-size: 0.85rem; margin: 0.3rem 0 0.7rem; }
	.tabs { display: flex; gap: 0.4rem; flex-wrap: wrap; margin-bottom: 0.6rem; }
	.tabs button { background: none; color: inherit; border: 1px solid currentColor; font-weight: 400; padding: 0.3rem 0.7rem; }
	.tabs .on { font-weight: 700; outline: 2px solid currentColor; }
	.tabs small { opacity: 0.7; }
	img { max-width: 100%; height: auto; }
	pre { overflow: auto; white-space: pre-wrap; overflow-wrap: anywhere; font-size: 0.85rem; }
</style>
