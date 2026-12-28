<script lang="ts">
	// Per agent, what the weekly code check found (#65/51). Every column sorts, multi-key, kept in the URL (?usort=); a row
	// opens to its findings (?open=handle, so an open row can be linked).
	import { page } from '$app/state';
	import { replaceState } from '$app/navigation';
	import { api, ago } from '#lib/api.svelte.ts';
	import { every } from '#lib/poll.ts';

	type Item = { kind: string; place: string; item: string; value: string; detail: string; since: string };
	type Row = { handle: string; host: string | null; watcher_version: number | null; ran_at: string | null; root: string | null; told_at: string | null;
		security: number; security_since: string | null; commits: number; commits_since: string | null; major: number; minor: number;
		offers: number; errors: number; items: Item[] };
	let rows = $state<Row[]>([]);
	let loaded = $state(false);
	let error = $state('');
	const load = () => api<Row[]>('/rpc/code_updates').then((r) => { rows = r.data; loaded = true; }).catch((e) => (error = e.message));
	$effect(() => { load(); return every(300_000, load); });

	type K = 'handle' | 'host' | 'security' | 'security_since' | 'commits' | 'commits_since' | 'major' | 'minor' | 'offers' | 'errors' | 'ran_at' | 'told_at';
	const cols: [K, string, boolean][] = [['handle', 'Agent', false], ['host', 'Host', false], ['security', 'Security holes', true], ['security_since', 'Known since', false],
		['commits', 'Shared commits missing', true], ['commits_since', 'Missing since', false], ['major', 'Libraries, major', true], ['minor', 'Libraries, minor', true],
		['offers', 'Own commits to offer', true], ['errors', 'Not checked', true], ['ran_at', 'Last check', false], ['told_at', 'Agent last told', false]];
	const KEYS = new Set<string>(cols.map((c) => c[0]));
	type S = { k: K; desc: boolean };
	const DEFAULT: S[] = [{ k: 'security', desc: true }, { k: 'commits', desc: true }, { k: 'major', desc: true }];
	const parse = (v: string | null): S[] | null => {
		const out = (v ?? '').split(',').map((x) => x.split('.')).filter(([k]) => KEYS.has(k)).map(([k, d]) => ({ k: k as K, desc: d !== 'a' }));
		return out.length ? out : null;
	};
	let sorts = $state<S[]>(parse(page.url.searchParams.get('usort')) ?? DEFAULT);
	let touched = $state(!!page.url.searchParams.get('usort'));
	let open = $state<string[]>((page.url.searchParams.get('open') ?? '').split(',').filter(Boolean));
	$effect(() => {
		const u = new URL(location.href);
		if (touched) u.searchParams.set('usort', sorts.map((s) => `${s.k}.${s.desc ? 'd' : 'a'}`).join(',')); else u.searchParams.delete('usort');
		if (open.length) u.searchParams.set('open', open.join(',')); else u.searchParams.delete('open');
		if (u.search !== location.search) replaceState(u.pathname + u.search, {});
	});
	const text = new Set<K>(['handle', 'host']);
	const val = (r: Row, k: K) => (r.ran_at || text.has(k) ? r[k] : null); // no report yet = unknown, not 0
	const sorted = $derived([...rows].sort((a, b) => {
		for (const { k, desc } of sorts) {
			const x = val(a, k), y = val(b, k);
			if ((x ?? '') === '' || (y ?? '') === '') { if ((x ?? '') !== (y ?? '')) return (x ?? '') === '' ? 1 : -1; continue; } // empty last, either way
			const c = typeof x === 'number' && typeof y === 'number' ? x - y : String(x).localeCompare(String(y), undefined, { numeric: true });
			if (c) return desc ? -c : c;
		}
		return a.handle.localeCompare(b.handle);
	}));
	function sortBy(k: K) {
		if (!touched) { sorts = [{ k, desc: !text.has(k) }]; touched = true; }
		else if (sorts.some((x) => x.k === k)) sorts = sorts.map((x) => (x.k === k ? { ...x, desc: !x.desc } : x));
		else sorts = [...sorts, { k, desc: !text.has(k) }];
	}
	function reset() { sorts = DEFAULT; touched = false; }
	const mark = (k: K) => { const i = sorts.findIndex((x) => x.k === k); return i < 0 ? '' : ` ${sorts.length > 1 ? i + 1 : ''}${sorts[i].desc ? '▾' : '▴'}`; };
	const toggle = (h: string) => (open = open.includes(h) ? open.filter((x) => x !== h) : [...open, h]);
	const KIND: Record<string, string> = { audit: 'security', git: 'commits missing', offer: 'own commits', npm: 'library', pip: 'library', error: 'not checked' };
	const ORDER = ['audit', 'git', 'error', 'npm', 'pip', 'offer'];
	const items = (r: Row) => [...r.items].sort((a, b) => ORDER.indexOf(a.kind) - ORDER.indexOf(b.kind));
	const reported = $derived(rows.filter((r) => r.ran_at).length);
	const holes = $derived(rows.filter((r) => r.security > 0).length);
	const behind = $derived(rows.filter((r) => r.commits > 0).length);
</script>

{#if error}<p class="error">{error}</p>{/if}
<p class="small"><b>{reported} of {rows.length}</b> agents have reported; <b>{holes}</b> have a library with a known security hole, <b>{behind}</b> lack commits of shared code.
	{#if touched}<button class="linkish" onclick={reset}>reset the sorting</button>{/if}</p>
<p class="muted small">Each agent's watcher looks once a week, without Claude, and changes nothing. It types one line into the session only when something new needs the
	agent. What to do with a finding: <a href="/docs/code-updates" target="_blank" rel="noopener">the rules</a>. Click a row for its findings, a header to sort; more headers add sort keys.</p>
<div class="wrap panel">
<table>
	<thead><tr>{#each cols as [k, label, num] (k)}<th class:num><button class="sort" onclick={() => sortBy(k)}>{label}{mark(k)}</button></th>{/each}</tr></thead>
	<tbody>
	{#each sorted as r (r.handle)}
		<tr class:never={!r.ran_at}>
			<td class="mono"><button class="sort" aria-expanded={open.includes(r.handle)} disabled={!r.items.length} onclick={() => toggle(r.handle)}>{r.items.length ? (open.includes(r.handle) ? '▾ ' : '▸ ') : ''}{r.handle}</button></td>
			<td class="small">{r.host ?? ''}</td>
			{#if r.ran_at}
				<td class="num" class:bad={r.security > 0}>{r.security || ''}</td>
				<td class="small">{r.security_since ? ago(r.security_since) : ''}</td>
				<td class="num">{r.commits || ''}</td>
				<td class="small">{r.commits_since ? ago(r.commits_since) : ''}</td>
				<td class="num">{r.major || ''}</td>
				<td class="num">{r.minor || ''}</td>
				<td class="num">{r.offers || ''}</td>
				<td class="num">{r.errors || ''}</td>
				<td class="small" title={r.root ?? ''}>{ago(r.ran_at)}</td>
				<td class="small">{r.told_at ? ago(r.told_at) : ''}</td>
			{:else}
				<td colspan="10" class="small muted">not reported yet{(r.watcher_version ?? 0) < 68 ? ` (watcher v${r.watcher_version ?? '?'})` : ''}</td>
			{/if}
		</tr>
		{#if open.includes(r.handle)}
			<tr class="detail"><td colspan={cols.length}>
				<ul>{#each items(r) as i (i.kind + i.place + i.item)}
					<li><b>{KIND[i.kind] ?? i.kind}</b> <span class="mono">{i.place}</span> {i.item} {i.value}{i.kind === 'git' || i.kind === 'offer' ? ` commit${i.value === '1' ? '' : 's'}: ` : ' '}<span class="muted">{i.detail}</span></li>
				{/each}</ul>
			</td></tr>
		{/if}
	{:else}
		<tr><td colspan={cols.length} class="muted">{loaded ? 'No agents.' : 'Loading…'}</td></tr>
	{/each}
	</tbody>
</table>
</div>

<style>
	.wrap { overflow-x: auto; }
	table { border-collapse: collapse; width: 100%; }
	th, td { padding: 0.3rem 0.5rem; border-bottom: 1px solid var(--border, #ddd); text-align: left; white-space: nowrap; }
	.num { text-align: right; }
	.sort { background: none; border: 0; padding: 0; font: inherit; color: inherit; cursor: pointer; }
	.sort:disabled { cursor: default; opacity: 1; }
	.bad { color: #c00; font-weight: 600; }
	.detail td { white-space: normal; overflow-wrap: anywhere; }
	.detail ul { margin: 0.2rem 0; padding-left: 1.2rem; }
</style>
