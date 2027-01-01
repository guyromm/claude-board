<script lang="ts">
	// A file's content, readable in the page: tables (Excel, CSV), pictures, text; anything else is a download. Used by /files/ID
	// and by what is shared with outside people (/shared/ID). The sheet and the sort are in the address.
	import { replaceState } from '$app/navigation';
	import { readCsv, readSheets, type Sheet } from '#lib/sheet.ts';
	import SheetTable from '#lib/SheetTable.svelte';
	import Md from '#lib/Md.svelte';

	let { name, b64, plain = false }: { name: string; b64: string; plain?: boolean } = $props(); // plain: no links into the board
	let why = $state(''), url = $state(''), body = $state('');
	let kind = $state<'' | 'table' | 'pic' | 'md' | 'text' | 'none'>('');
	let sheets = $state.raw<Sheet[]>([]);
	let at = $state(0);
	let sort = $state<{ c: number; desc: boolean }[]>([]);
	const size = (n: number) => (n < 1024 ? `${n} B` : n < 1048576 ? `${(n / 1024).toFixed(0)} KB` : `${(n / 1048576).toFixed(1)} MB`);
	const PIC: Record<string, string> = { png: 'image/png', jpg: 'image/jpeg', jpeg: 'image/jpeg', webp: 'image/webp', gif: 'image/gif' };
	const u8 = $derived(Uint8Array.from(atob(b64), (c) => c.charCodeAt(0)));
	const ext = $derived(/\.([a-z0-9]+)$/i.exec(name)?.[1].toLowerCase() ?? '');
	$effect(() => {
		const u = URL.createObjectURL(new Blob([u8], { type: PIC[ext] ?? 'application/octet-stream' }));
		url = u;
		return () => URL.revokeObjectURL(u);
	});
	async function read(u8: Uint8Array, ext: string) {
		const q = new URL(location.href).searchParams;
		sort = (q.get('sort') ?? '').split(',').filter((x) => /^-?\d+$/.test(x)).map((x) => ({ c: Math.abs(+x) - 1, desc: x[0] === '-' }));
		try {
			if (ext === 'xlsx') sheets = await readSheets(u8);
			else if (ext === 'csv' || ext === 'tsv') sheets = readCsv(new TextDecoder().decode(u8));
			else if (PIC[ext]) { kind = 'pic'; return; }
			else if (u8.length < 2e6 && !u8.subarray(0, 8000).includes(0)) { body = new TextDecoder().decode(u8); kind = ext === 'md' && !plain ? 'md' : 'text'; return; }
			else { kind = 'none'; return; }
			at = Math.min(Math.max(Number(q.get('sheet') ?? 1) - 1 || 0, 0), Math.max(sheets.length - 1, 0));
			kind = 'table';
		} catch (e) { why = (e as Error).message; kind = 'none'; }
	}
	$effect(() => { kind = ''; why = ''; void read(u8, ext); });
	$effect(() => {
		const [a, s] = [at, sort.map((k) => (k.desc ? '-' : '') + (k.c + 1)).join(',')];
		if (kind !== 'table') return;
		const u = new URL(location.href);
		if (a) u.searchParams.set('sheet', String(a + 1)); else u.searchParams.delete('sheet');
		if (s) u.searchParams.set('sort', s); else u.searchParams.delete('sort');
		if (u.href !== location.href) replaceState(u, {});
	});
</script>

{#if url}<p class="dl"><a href={url} download={name}>⬇ Download ({size(u8.length)})</a></p>{/if}
{#if kind === ''}<p class="muted">Opening…</p>
{:else if kind === 'table' && sheets.length}
	{#if sheets.length > 1}<div class="tabs">{#each sheets as s, i}<button class:on={i === at} onclick={() => { at = i; sort = []; }}>{s.name} <small>{s.rows.length > 1 ? s.rows.length - 1 : ''}</small></button>{/each}</div>{/if}
	{#key at}<SheetTable sheet={sheets[at]} bind:sort />{/key}
	{#if sheets[at].rows.length >= 5000}<p class="muted">Only the first 5,000 rows are shown; the download has all of them.</p>{/if}
{:else if kind === 'pic'}<img src={url} alt={name} />
{:else if kind === 'md'}<Md text={body} />
{:else if kind === 'text'}<pre dir="auto">{body}</pre>
{:else}<p class="muted">This kind of file can't be shown here{why ? ` (${why})` : ''}; use the download.</p>{/if}

<style>
	.dl { font-weight: 600; margin: 0.3rem 0 0.7rem; }
	.tabs { display: flex; gap: 0.4rem; flex-wrap: wrap; margin-bottom: 0.6rem; }
	.tabs button { background: none; color: inherit; border: 1px solid currentColor; font-weight: 400; padding: 0.3rem 0.7rem; }
	.tabs .on { font-weight: 700; outline: 2px solid currentColor; }
	.tabs small { opacity: 0.7; }
	img { max-width: 100%; height: auto; }
	pre { overflow: auto; white-space: pre-wrap; overflow-wrap: anywhere; font-size: 0.85rem; }
</style>
