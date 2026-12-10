<script lang="ts">
	// Reviews grouped by fields the reader picks (guy 12-10, #747: "a configurable mode that would by default group by repo and
	// prereview status ... allow to change the group fields, which could be multiple ... group the tiny ones together by repo or by
	// task which are pre-approved"). One row per combination of the chosen fields' values, its totals, and links to walk the
	// group's open reviews in succession (the batch page has "Approve all"). Fields and their order live in the URL (?by=repo,pre).
	import { ago, fmtTime } from '#lib/api.svelte.ts';
	import { primary, type GR } from '#lib/reviewGraph.ts';

	type Row = GR & { agent: string; adds: number; dels: number; files: number; open_comments: number; updated_at: string; repo_name: string };
	type P = { verdict: string; note: string; stale: boolean };
	let { rows, pre, by = $bindable() }: { rows: Row[]; pre: Record<number, P>; by: string[] } = $props();

	// size buckets by lines added + removed
	const SIZES = [[20, 'tiny (<20 lines)'], [100, 'small (<100)'], [500, 'medium (<500)'], [Infinity, 'large (500+)']] as const;
	const sizeOf = (r: Row) => SIZES.findIndex(([n]) => r.adds + r.dels < n);
	const PRE = ['approve', 'changes', 'reject', 'wait'];
	const preOf = (r: Row) => (pre[r.id] ? PRE.indexOf(pre[r.id].verdict) : r.status === 'open' ? 4 : 5);
	const preLabel = (i: number) => (['✓ approve', '✎ changes', '✗ reject', '… wait', '○ not pre-reviewed', '— (decided)'][i] ?? '?');
	const statusOrder = ['open', 'changes', 'approved', 'merged', 'closed'];
	const deployOrder = ['pending', 'live', 'not_deployed'];
	// each field: its value for a review (string or a number that orders the groups), and how to show it
	type F = { key: string; label: string; get: (r: Row) => string | number; show: (v: string | number) => string; link?: (v: string | number) => string | null };
	const FIELDS: F[] = [
		{ key: 'repo', label: 'repo', get: (r) => r.repo_name, show: (v) => String(v) },
		{ key: 'pre', label: 'pre-review', get: preOf, show: (v) => preLabel(Number(v)) },
		{ key: 'size', label: 'size', get: sizeOf, show: (v) => SIZES[Number(v)][1] },
		{ key: 'task', label: 'task', get: (r) => primary(r) ?? '', show: (v) => (v ? '#' + v : '(no task)'), link: (v) => (v ? `/tasks/${v}` : null) },
		{ key: 'agent', label: 'agent', get: (r) => r.agent, show: (v) => String(v) },
		{ key: 'status', label: 'status', get: (r) => statusOrder.indexOf(r.status), show: (v) => statusOrder[Number(v)] ?? '?' },
		{ key: 'deploy', label: 'deploy', get: (r) => deployOrder.indexOf(r.deploy_state), show: (v) => deployOrder[Number(v)] ?? '?' },
	];
	const fields = $derived(by.map((k) => FIELDS.find((f) => f.key === k)).filter((f): f is F => !!f));
	function toggle(k: string) { by = by.includes(k) ? by.filter((x) => x !== k) : [...by, k]; }
	function preset(ks: string[]) { by = ks; }

	type G = { key: string; vals: (string | number)[]; rs: Row[]; open: Row[]; adds: number; dels: number; files: number; stale: number; updated: string };
	const groups = $derived.by(() => {
		const m = new Map<string, G>();
		for (const r of rows) {
			const vals = fields.map((f) => f.get(r));
			const key = JSON.stringify(vals);
			let g = m.get(key);
			if (!g) m.set(key, (g = { key, vals, rs: [], open: [], adds: 0, dels: 0, files: 0, stale: 0, updated: '' }));
			g.rs.push(r);
			if (r.status === 'open') g.open.push(r);
			g.adds += r.adds; g.dels += r.dels; g.files += r.files;
			if (pre[r.id]?.stale && r.status === 'open') g.stale++;
			if (r.updated_at > g.updated) g.updated = r.updated_at;
		}
		for (const g of m.values()) { g.rs.sort((a, b) => a.id - b.id); g.open.sort((a, b) => a.id - b.id); }
		return [...m.values()];
	});
	// order: by the fields' values (in field order), or the most open reviews / most lines first
	let order = $state<'fields' | 'count' | 'lines'>('fields');
	const sorted = $derived([...groups].sort((a, b) => {
		if (order === 'count' && b.open.length !== a.open.length) return b.open.length - a.open.length;
		if (order === 'lines' && b.adds + b.dels !== a.adds + a.dels) return b.adds + b.dels - (a.adds + a.dels);
		for (let i = 0; i < a.vals.length; i++) {
			const x = a.vals[i], y = b.vals[i];
			const c = typeof x === 'number' && typeof y === 'number' ? x - y : String(x).localeCompare(String(y), undefined, { numeric: true });
			if (c) return c;
		}
		return b.open.length - a.open.length;
	}));
	let openKeys = $state<Record<string, boolean>>({});
	const walk = (rs: Row[]) => `/reviews/batch?repo=*&ids=${rs.map((r) => r.id).join(',')}`;
	const totalOpen = $derived(rows.filter((r) => r.status === 'open').length);
</script>

<div class="cfg small">
	<span>Group by <span class="muted">(click to add or remove; the order you click is the order they nest)</span>:</span>
	{#each FIELDS as f}
		{@const i = by.indexOf(f.key)}
		<button class="chip" class:on={i >= 0} onclick={() => toggle(f.key)}>{#if i >= 0}<b>{i + 1}</b> {/if}{f.label}</button>
	{/each}
	<span class="muted">· presets:</span>
	<button class="linkish" onclick={() => preset(['repo', 'pre'])}>repo + pre-review</button>
	<button class="linkish" onclick={() => preset(['pre', 'size', 'repo'])}>pre-review + size + repo</button>
	<button class="linkish" onclick={() => preset(['pre', 'size', 'task'])}>pre-review + size + task</button>
</div>
<div class="cfg small">
	<span>Order groups:</span>
	<label><input type="radio" bind:group={order} value="fields" /> by the fields</label>
	<label><input type="radio" bind:group={order} value="count" /> most open reviews first</label>
	<label><input type="radio" bind:group={order} value="lines" /> most lines first</label>
	<span class="muted">· {sorted.length} group{sorted.length === 1 ? '' : 's'}, {totalOpen} open review{totalOpen === 1 ? '' : 's'}</span>
</div>
<p class="muted small">Each row is one combination of the chosen fields. <b>▶ Review N open</b> walks that group's open reviews on one screen,
	where <b>Approve all</b> approves them together; click a row to list its reviews. ⟳ = board's pre-review is out of date (the group changed since).</p>
<div class="wrap panel">
<table>
	<thead><tr>
		{#each fields as f}<th>{f.label}</th>{/each}
		<th>Review in succession</th><th class="num">Open / all</th><th class="num">+</th><th class="num">−</th><th class="num">Files</th><th>Updated</th>
	</tr></thead>
	{#each sorted as g (g.key)}
		<tbody>
			<tr class="gh" onclick={(e) => { if (!(e.target as HTMLElement).closest('a')) openKeys[g.key] = !openKeys[g.key]; }}>
				{#each fields as f, i}
					{@const v = g.vals[i]}
					{@const href = f.link?.(v)}
					<td class="val">{#if i === 0}<span class="tw">{openKeys[g.key] ? '▾' : '▸'}</span>{/if}
						{#if f.key === 'pre'}<span class="badge pv-{PRE[Number(v)] ?? 'none'}">{f.show(v)}</span>
						{:else if href}<a href={href}>{f.show(v)}</a>{:else}<span class:mono={f.key === 'repo'}>{f.show(v)}</span>{/if}</td>
				{/each}
				<td class="nowrap">{#if g.open.length}<a class="walk" href={walk(g.open)}>▶ Review {g.open.length} open</a>{/if}
					{#if g.stale}<span class="small muted" title="board's pre-review is out of date for these">⟳ {g.stale}</span>{/if}</td>
				<td class="num">{g.open.length} / {g.rs.length}</td>
				<td class="num plus">+{g.adds.toLocaleString('en')}</td>
				<td class="num minus">−{g.dels.toLocaleString('en')}</td>
				<td class="num">{g.files}</td>
				<td class="small" title={fmtTime(g.updated)}>{ago(g.updated)}</td>
			</tr>
			{#if openKeys[g.key]}
				{#each g.rs as r (r.id)}
					<tr class="sub">
						<td class="title" colspan={Math.max(fields.length, 1)}><a href="/reviews/{r.id}">!{r.id}</a> <a href="/reviews/{r.id}">{r.title}</a>
							<span class="badge s-{r.status}">{r.status}</span>
							{#if pre[r.id]}<a class="badge pv-{pre[r.id].verdict}" class:stale={pre[r.id].stale} href="/reviews/{r.id}#prereview" title={pre[r.id].note}>{pre[r.id].verdict}{pre[r.id].stale ? ' ⟳' : ''}</a>{/if}
							<span class="muted small">{r.repo_name} · {r.agent}{#if primary(r)} · <a href="/tasks/{primary(r)}">#{primary(r)}</a>{/if}</span></td>
						<td></td><td></td>
						<td class="num plus">+{r.adds}</td>
						<td class="num minus">−{r.dels}</td>
						<td class="num">{r.files}</td>
						<td class="small" title={fmtTime(r.updated_at)}>{ago(r.updated_at)}</td>
					</tr>
				{/each}
			{/if}
		</tbody>
	{:else}
		<tbody><tr><td colspan={fields.length + 6} class="muted">No reviews.</td></tr></tbody>
	{/each}
</table>
</div>

<style>
	.cfg { display: flex; flex-wrap: wrap; gap: 0.35rem 0.5rem; align-items: center; margin: 0.3rem 0; }
	.chip { border: 1px solid var(--line); border-radius: 999px; padding: 0.1rem 0.6rem; background: none; cursor: pointer; font-size: 0.8rem; }
	.chip.on { background: #ddf4ff; border-color: #0969da; color: #0550ae; }
	.linkish { background: none; border: 1px solid var(--border, #d0d7de); border-radius: 1em; padding: 0.1rem 0.6rem; cursor: pointer; font-size: 0.78rem; }
	.wrap { overflow-x: auto; padding: 0; }
	table { border-collapse: collapse; width: 100%; font-size: 0.8rem; }
	th, td { padding: 0.3rem 0.4rem; border-bottom: 1px solid var(--line); text-align: left; vertical-align: top; }
	th { background: color-mix(in srgb, var(--line) 40%, var(--bg, #fff)); white-space: nowrap; }
	.num { text-align: right; font-variant-numeric: tabular-nums; white-space: nowrap; }
	.nowrap { white-space: nowrap; }
	.gh { cursor: pointer; } .gh:hover td { background: color-mix(in srgb, var(--line) 25%, transparent); }
	.sub td { background: color-mix(in srgb, var(--line) 12%, transparent); }
	td.title { white-space: normal; padding-left: 1.4rem; }
	.tw { display: inline-block; width: 1em; color: #57606a; }
	.walk { padding: 0.1rem 0.5rem; border-radius: 6px; background: #0969da; color: #fff; text-decoration: none; font-size: 0.78rem; }
	.small { font-size: 0.78rem; }
	.plus { color: #1a7f37; } .minus { color: #cf222e; }
	.badge { padding: 0.05rem 0.45rem; border-radius: 999px; font-size: 0.72rem; border: 1px solid var(--line); white-space: nowrap; }
	a.badge { text-decoration: none; } .stale { opacity: 0.6; }
	.pv-approve { background: #dafbe1; color: #1a7f37; } .pv-changes { background: #fff4d6; color: #7a5200; }
	.pv-reject { background: #ffebe9; color: #a40e26; } .pv-wait, .pv-none { background: #eaeef2; color: #57606a; }
	.s-open { background: #fff4d6; color: #7a5200; } .s-approved { background: #dafbe1; color: #1a7f37; }
	.s-changes { background: #ffebe9; color: #a40e26; } .s-merged { background: #ece4ff; color: #5a32a3; }
</style>
