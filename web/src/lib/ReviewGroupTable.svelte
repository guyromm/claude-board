<script lang="ts">
	// Reviews grouped by fields the reader picks (guy 12-10, #747: "a configurable mode that would by default group by repo and
	// prereview status ... allow to change the group fields, which could be multiple ... group the tiny ones together by repo or by
	// task which are pre-approved"). One row per combination of the chosen fields' values, its totals, and links to walk the
	// group's open reviews in succession (the batch page has "Approve all"). Fields and their order live in the URL (?by=repo,pre).
	import { api, ago, fmtTime } from '#lib/api.svelte.ts';
	import { primary, type GR } from '#lib/reviewGraph.ts';
	import { FACT_HELP, RISK_HELP, factTitle, holds, HOLDS, HOLDS_HELP } from '#lib/reviewFacts.ts';
	import ReviewHolds from '#lib/ReviewHolds.svelte';
	import AggList from '#lib/AggList.svelte';

	type Row = GR & { agent: string; adds: number; dels: number; files: number; open_comments: number; updated_at: string; repo_name: string;
		facts?: string[] | null; risk?: string | null; superseded_by?: number[] | null; superseded_share?: number | null; missing_at?: string[] | null; waiting_tasks?: string[] | null };
	type P = { verdict: string; note: string; stale: boolean };
	type S0 = { k: string; desc: boolean };
	let { rows, pre, by = $bindable(), gsort = $bindable([]) }: { rows: Row[]; pre: Record<number, P>; by: string[]; gsort?: S0[] } = $props();

	// size buckets by lines added + removed
	const SIZES = [[20, 'tiny (<20 lines)'], [100, 'small (<100)'], [500, 'medium (<500)'], [Infinity, 'large (500+)']] as const;
	const sizeOf = (r: Row) => SIZES.findIndex(([n]) => r.adds + r.dels < n);
	const PRE = ['approve', 'changes', 'reject', 'wait'];
	const preOf = (r: Row) => (pre[r.id] ? PRE.indexOf(pre[r.id].verdict) : r.status === 'open' ? 4 : 5);
	const preLabel = (i: number) => (['✓ approve', '✎ changes', '✗ reject', '… wait', '○ not pre-reviewed', '— (decided)'][i] ?? '?');
	const statusOrder = ['open', 'changes', 'approved', 'merged', 'closed'];
	const deployOrder = ['pending', 'live', 'not_deployed'];
	// review triage (guy 12-15, #1011): facts and risk from the rule-based classifier; superseded by later live reviews
	const RISK = ['high', 'medium', 'low'];
	const riskOf = (r: Row) => (r.risk ? RISK.indexOf(r.risk) : 3);
	// current first (guy 12-15: "order /reviews by current first, then by volume of changed lines")
	const supOf = (r: Row) => ((r.superseded_by?.length ?? 0) > 0 ? 2 : (r.superseded_share ?? 0) >= 0.5 ? 1 : 0);
	const SUP = ['current', 'mostly rewritten later (50-90%)', 'superseded (≥90% replaced later)'];
	// the main kind: the first fact in this order (the riskiest first)
	const KINDS = ['destructive', 'secrets', 'permissions', 'agent-client', 'migration', 'schema', 'config', 'api', 'worker', 'extension', 'code',
		'frontend', 'deps', 'tests', 'instructions', 'docs', 'generated'];
	const kindOf = (r: Row) => { const i = KINDS.findIndex((k) => r.facts?.includes(k)); return i < 0 ? KINDS.length : i; };
	const FACTS = ['schema', 'migration', 'config', 'api', 'frontend', 'worker', 'agent-client', 'extension', 'code', 'tests', 'instructions', 'docs',
		'generated', 'deps', 'destructive', 'secrets', 'permissions'];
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
		{ key: 'holds', label: 'holds up', get: holds, show: (v) => HOLDS[Number(v)] ?? '?' },
		{ key: 'risk', label: 'risk', get: riskOf, show: (v) => RISK[Number(v)] ?? '(not classified)' },
		{ key: 'sup', label: 'superseded', get: supOf, show: (v) => SUP[Number(v)] },
		{ key: 'kind', label: 'main kind', get: kindOf, show: (v) => KINDS[Number(v)] ?? '(none)' },
		...FACTS.map((fa): F => ({ key: 'x:' + fa, label: fa, get: (r) => (r.facts?.includes(fa) ? 0 : 1), show: (v) => (Number(v) === 0 ? fa : 'no ' + fa) })),
	];
	// "Other facts" (guy 12-15): every fact present in the group's reviews, minus the facts already grouped by (x:fact) and
	// the group's main kind when kind is a group field; FACTS order
	const groupedFacts = $derived(new Set(by.filter((k) => k.startsWith('x:')).map((k) => k.slice(2))));
	const kindIdx = $derived(by.indexOf('kind'));
	const otherFacts = (rs: Row[], vals?: (string | number)[]) => {
		const have = new Set(rs.flatMap((r) => r.facts ?? []));
		const kind = vals && kindIdx >= 0 ? KINDS[Number(vals[kindIdx])] : undefined;
		return FACTS.filter((f) => have.has(f) && !groupedFacts.has(f) && f !== kind);
	};
	// when not grouped by task / repo, the group's distinct tasks / repos as a column (guy 12-15)
	const aggTasks = (rs: Row[]) => [...new Set(rs.map((r) => primary(r)).filter((p): p is string => !!p))].sort((a, b) => a.localeCompare(b, undefined, { numeric: true }));
	const aggRepos = (rs: Row[]) => [...new Set(rs.map((r) => r.repo_name))].sort();
	// hover legend for a group value (guy 12-15): facts, main kind, risk
	const vtitle = (k: string, v: string | number) => k === 'kind' ? (KINDS[Number(v)] ? factTitle(KINDS[Number(v)]) : '')
		: k === 'holds' ? HOLDS_HELP[Number(v)] ?? '' : k.startsWith('x:') ? factTitle(k.slice(2)) : k === 'risk' ? RISK_HELP[RISK[Number(v)]] ?? '' : '';
	const fields = $derived(by.map((k) => FIELDS.find((f) => f.key === k)).filter((f): f is F => !!f));
	// grouping by task shows the task's title in its own column right after the id (guy 12-12, #836)
	let titles = $state<Record<string, string>>({});
	const hasTask = $derived(by.includes('task'));
	$effect(() => {
		if (!hasTask) return;
		const paths = [...new Set(rows.map(primary).filter((p): p is string => !!p))].filter((p) => !(p in titles));
		if (!paths.length) return;
		// in chunks: with every review listed (?gsort=all) there are hundreds of tasks, and one request with all their
		// paths was too long for the server, so every title stayed empty (guy 12-14)
		const chunks: string[][] = [];
		for (let i = 0; i < paths.length; i += 60) chunks.push(paths.slice(i, i + 60));
		Promise.all(chunks.map((c) => api<{ path: string; title: string }[]>(`/tasks?select=path,title&path=in.(${encodeURIComponent(c.map((p) => `"${p}"`).join(','))})`)
			.then((r) => r.data).catch(() => [] as { path: string; title: string }[])))
			.then((rs) => { const t = { ...titles }; for (const x of rs.flat()) t[x.path] = x.title; for (const p of paths) t[p] ??= ''; titles = t; });
	});
	const taskTitle = (g: { vals: (string | number)[] }) => { const i = fields.findIndex((f) => f.key === 'task'); const v = i < 0 ? '' : String(g.vals[i] ?? ''); return v ? titles[v] ?? '' : ''; };
	function toggle(k: string) { by = by.includes(k) ? by.filter((x) => x !== k) : [...by, k]; }
	function preset(ks: string[]) { by = ks; }

	type G = { key: string; vals: (string | number)[]; rs: Row[]; open: Row[]; adds: number; dels: number; files: number; stale: number; appr: number; updated: string };
	const groups = $derived.by(() => {
		const m = new Map<string, G>();
		for (const r of rows) {
			const vals = fields.map((f) => f.get(r));
			const key = JSON.stringify(vals);
			let g = m.get(key);
			if (!g) m.set(key, (g = { key, vals, rs: [], open: [], adds: 0, dels: 0, files: 0, stale: 0, appr: 0, updated: '' }));
			g.rs.push(r);
			if (r.status === 'open') g.open.push(r);
			g.adds += r.adds; g.dels += r.dels; g.files += r.files;
			if (pre[r.id]?.stale && r.status === 'open') g.stale++;
			if (pre[r.id]?.verdict === 'approve' && r.status === 'open') g.appr++;
			if (r.updated_at > g.updated) g.updated = r.updated_at;
		}
		for (const g of m.values()) { g.rs.sort((a, b) => a.id - b.id); g.open.sort((a, b) => a.id - b.id); }
		return [...m.values()];
	});
	// EVERY COLUMN SORTS (guy 12-10). Multi-column like By task: the first header click sorts by it, more clicks add the next
	// keys, a click on a key already in the list flips it; reset = by the group fields in their order. In the URL (?gsort=).
	type K = string; // 'f:<field>' | 'open' | 'all' | 'adds' | 'dels' | 'files' | 'updated' | 'lines'
	type S = { k: K; desc: boolean };
	// default (guy 12-10): pre-approved groups first, then the most lines
	// default (guy 12-15): current reviews first, then the most changed lines (was: pre-approved first; pre-reviews stopped 12-15)
	const DEFAULT: S[] = [{ k: 'f:sup', desc: false }, { k: 'lines', desc: true }];
	let sorts = $state<S[]>(gsort?.length ? gsort : DEFAULT);
	// the default is only a starting order: the first header click REPLACES it (as ReviewTaskTable does); later clicks add
	// keys. Appending to the default made a click look dead, since 'lines' already orders nearly every row (guy 12-13).
	let touched = $state(!!gsort?.length && JSON.stringify(gsort) !== JSON.stringify(DEFAULT));
	$effect(() => { gsort = sorts; });
	const gval = (g: G, k: K): string | number => k === 'tt' ? taskTitle(g) : k.startsWith('f:') ? g.vals[fields.findIndex((f) => f.key === k.slice(2))] ?? ''
		: k === 'open' ? g.open.length : k === 'all' ? g.rs.length : k === 'adds' ? g.adds : k === 'dels' ? g.dels : k === 'files' ? g.files
		: k === 'updated' ? g.updated : k === 'facts' ? otherFacts(g.rs, g.vals).join(' ') : k === 'tasks' ? aggTasks(g.rs).join(' ') : k === 'repos' ? aggRepos(g.rs).join(' ') : k === 'appr' ? (g.open.length ? g.appr / g.open.length : -1) : g.adds + g.dels;
	const cmp = (x: string | number, y: string | number) => typeof x === 'number' && typeof y === 'number' ? x - y
		: String(x).localeCompare(String(y), undefined, { numeric: true });
	const sorted = $derived([...groups].sort((a, b) => {
		for (const { k, desc } of sorts) { const c = cmp(gval(a, k), gval(b, k)); if (c) return desc ? -c : c; }
		for (let i = 0; i < a.vals.length; i++) { const c = cmp(a.vals[i], b.vals[i]); if (c) return c; }
		return b.open.length - a.open.length;
	}));
	const natural = (k: K) => k !== 'tt' && (!k.startsWith('f:') || k === 'f:size');
	function sortBy(k: K) {
		const i = sorts.findIndex((x) => x.k === k);
		if (!touched) { sorts = [{ k, desc: natural(k) }]; touched = true; }
		else if (i >= 0) sorts = sorts.map((x) => (x.k === k ? { ...x, desc: !x.desc } : x));
		else sorts = [...sorts, { k, desc: natural(k) }];
	}
	const mark = (k: K) => { const i = sorts.findIndex((x) => x.k === k); return i < 0 ? '' : ` ${sorts.length > 1 ? i + 1 : ''}${sorts[i].desc ? '▾' : '▴'}`; };
	const colName = (k: K) => k.startsWith('f:') ? FIELDS.find((f) => f.key === k.slice(2))?.label ?? k
		: ({ tt: 'task title', facts: 'other facts', tasks: 'tasks', repos: 'repos', appr: 'pre-approved share', open: 'open', all: 'reviews', adds: '+ lines', dels: '− lines', files: 'files', updated: 'updated', lines: 'lines' } as Record<string, string>)[k] ?? k;
	let openKeys = $state<Record<string, boolean>>({});
	const walk = (rs: Row[]) => `/reviews/batch?repo=*&ids=${rs.map((r) => r.id).join(',')}`;
	const totalOpen = $derived(rows.filter((r) => r.status === 'open').length);
</script>

<div class="cfg small">
	<span>Group by <span class="muted">(click to add or remove; the order you click is the order they nest)</span>:</span>
	{#each FIELDS.filter((f) => !f.key.startsWith('x:')) as f}
		{@const i = by.indexOf(f.key)}
		<button class="chip" class:on={i >= 0} onclick={() => toggle(f.key)}>{#if i >= 0}<b>{i + 1}</b> {/if}{f.label}</button>
	{/each}
	<span class="muted">· presets:</span>
	<button class="linkish" onclick={() => preset(['task', 'risk', 'sup', 'kind'])} title="per task: read high risk closely, skim low, skip the superseded">task + risk + superseded + kind (default)</button>
	<button class="linkish" onclick={() => preset(['sup', 'risk', 'kind'])}>superseded + risk + kind</button>
	<button class="linkish" onclick={() => preset(['pre', 'task'])}>pre-review + task</button>
	<button class="linkish" onclick={() => preset(['repo', 'pre'])}>repo + pre-review</button>
	<button class="linkish" onclick={() => preset(['pre', 'size', 'repo'])}>pre-review + size + repo</button>
	<button class="linkish" onclick={() => preset(['pre', 'size', 'task'])}>pre-review + size + task</button>
</div>
<div class="cfg small">
	<span>Facts <span class="muted">(rule-based, from each diff; group by any of them)</span>:</span>
	{#each FIELDS.filter((f) => f.key.startsWith('x:')) as f}
		{@const i = by.indexOf(f.key)}
		<button class="chip" class:on={i >= 0} title={factTitle(f.key.slice(2))} onclick={() => toggle(f.key)}>{#if i >= 0}<b>{i + 1}</b> {/if}{f.label}</button>
	{/each}
	<!-- the same legend for phones, where there is no hover -->
	<details class="legend"><summary>legend</summary>
		<dl>{#each Object.entries(RISK_HELP) as [k, t]}<dt>risk {k}</dt><dd>{t}</dd>{/each}
			{#each Object.entries(FACT_HELP) as [k, t]}<dt>{k}</dt><dd>{t}</dd>{/each}</dl></details>
</div>
<div class="cfg small">
	<span>Sorted by <b>{sorts.length ? sorts.map((x) => colName(x.k) + (x.desc ? ' ↓' : ' ↑')).join(', then ') : 'the group fields'}</b></span>
	<button class="linkish" onclick={() => (sorts = [{ k: 'open', desc: true }])}>most open first</button>
	<button class="linkish" onclick={() => { sorts = [{ k: 'lines', desc: true }]; touched = true; }}>most lines first</button>
	<button class="linkish" onclick={() => { sorts = DEFAULT; touched = false; }}>current first, most lines (default)</button>
	<button class="linkish" onclick={() => (sorts = [])}>by the group fields</button>
	<span class="muted">· {sorted.length} group{sorted.length === 1 ? '' : 's'}, {totalOpen} open review{totalOpen === 1 ? '' : 's'}</span>
</div>
<p class="muted small">Click any column header to sort; more clicks add the next sort keys (click one again to flip it). Each row is one combination of the chosen fields. <b>▶ Review N open</b> walks that group's open reviews on one screen,
	where <b>Approve all</b> approves them together; click a row to list its reviews. ⟳ = board's pre-review is out of date (the group changed since).</p>
<div class="wrap panel">
<table>
	<thead><tr>
		{#each fields as f}<th><button class="sort" onclick={() => sortBy('f:' + f.key)}>{f.label}{mark('f:' + f.key)}</button></th>
			{#if f.key === 'task'}<th><button class="sort" onclick={() => sortBy('tt')}>task title{mark('tt')}</button></th>{/if}{/each}
		{#if !by.includes('task')}<th><button class="sort" onclick={() => sortBy('tasks')} title="the tasks of the group's reviews">Tasks{mark('tasks')}</button></th>{/if}
		{#if !by.includes('repo')}<th><button class="sort" onclick={() => sortBy('repos')} title="the repos of the group's reviews">Repos{mark('repos')}</button></th>{/if}
		<th><button class="sort" onclick={() => sortBy('facts')} title="every fact in the group's reviews, except the ones grouped by">Other facts{mark('facts')}</button></th>
		<th><button class="sort" onclick={() => sortBy('appr')} title="share of the group's open reviews board's pre-review approves">Pre-approved{mark('appr')}</button></th>
		<th><button class="sort" onclick={() => sortBy('open')}>Review in succession{mark('open')}</button></th>
		<th class="num"><button class="sort" onclick={() => sortBy('open')} title="open reviews in the group">Open{mark('open')}</button></th>
		<th class="num"><button class="sort" onclick={() => sortBy('all')} title="all reviews in the group, any status (guy 12-13)">Reviews{mark('all')}</button></th>
		<th class="num"><button class="sort" onclick={() => sortBy('adds')}>+{mark('adds')}</button></th>
		<th class="num"><button class="sort" onclick={() => sortBy('dels')}>−{mark('dels')}</button></th>
		<th class="num"><button class="sort" onclick={() => sortBy('files')}>Files{mark('files')}</button></th>
		<th><button class="sort" onclick={() => sortBy('updated')}>Updated{mark('updated')}</button></th>
		<th class="num"><button class="sort" onclick={() => sortBy('lines')}>Lines{mark('lines')}</button></th>
	</tr></thead>
	{#each sorted as g (g.key)}
		<tbody>
			<tr class="gh" onclick={(e) => { if (!(e.target as HTMLElement).closest('a')) openKeys[g.key] = !openKeys[g.key]; }}>
				{#each fields as f, i}
					{@const v = g.vals[i]}
					{@const href = f.link?.(v)}
					<td class="val">{#if i === 0}<span class="tw">{openKeys[g.key] ? '▾' : '▸'}</span>{/if}
						{#if f.key === 'pre'}<span class="badge pv-{PRE[Number(v)] ?? 'none'}">{f.show(v)}</span>
						{:else if href}<a href={href}>{f.show(v)}</a>{:else}<span class:mono={f.key === 'repo'} class:fact={vtitle(f.key, v) !== ''} title={vtitle(f.key, v)}>{f.show(v)}</span>{/if}</td>
					{#if f.key === 'task'}<td class="ttl">{#if href}<a href={href}>{titles[String(v)] ?? ''}</a>{/if}</td>{/if}
				{/each}
				{#if !by.includes('task')}<td class="facts small"><AggList items={aggTasks(g.rs).map((t) => ({ label: '#' + t, href: `/tasks/${t}`, title: titles[t] ?? '' }))} /></td>{/if}
				{#if !by.includes('repo')}<td class="facts small mono"><AggList items={aggRepos(g.rs).map((r) => ({ label: r }))} /></td>{/if}
				<td class="facts small"><AggList cls="fact" items={otherFacts(g.rs, g.vals).map((fa) => ({ label: fa, title: factTitle(fa) }))} /></td>
				<td class="num">{g.open.length ? `${g.appr} / ${g.open.length}` : ''}</td>
				<td class="nowrap">{#if g.open.length}<a class="walk" href={walk(g.open)}>▶ Review {g.open.length} open</a>{/if}
					{#if g.stale}<span class="small muted" title="board's pre-review is out of date for these">⟳ {g.stale}</span>{/if}</td>
				<td class="num">{g.open.length}</td>
				<td class="num">{g.rs.length}</td>
				<td class="num plus">+{g.adds.toLocaleString('en')}</td>
				<td class="num minus">−{g.dels.toLocaleString('en')}</td>
				<td class="num">{g.files}</td>
				<td class="small" title={fmtTime(g.updated)}>{ago(g.updated)}</td>
				<td class="num">{(g.adds + g.dels).toLocaleString('en')}</td>
			</tr>
			{#if openKeys[g.key]}
				{#each g.rs as r (r.id)}
					<tr class="sub">
						<td class="title" colspan={Math.max(fields.length + (hasTask ? 1 : 0), 1)}><a href="/reviews/{r.id}">!{r.id}</a> <a href="/reviews/{r.id}">{r.title}</a>
							<span class="badge s-{r.status}">{r.status}</span> <ReviewHolds {r} />
							{#if pre[r.id]}<a class="badge pv-{pre[r.id].verdict}" class:stale={pre[r.id].stale} href="/reviews/{r.id}#prereview" title={pre[r.id].note}>{pre[r.id].verdict}{pre[r.id].stale ? ' ⟳' : ''}</a>{/if}
							<span class="muted small">{r.repo_name} · {r.agent}{#if primary(r)} · <a href="/tasks/{primary(r)}">#{primary(r)}</a>{/if}</span></td>
						{#if !by.includes('task')}<td class="small">{#if primary(r)}<a href="/tasks/{primary(r)}">#{primary(r)}</a>{/if}</td>{/if}
						{#if !by.includes('repo')}<td class="small mono">{r.repo_name}</td>{/if}
						<td class="facts small">{#each otherFacts([r], g.vals) as fa, i}{#if i}, {/if}<span class="fact" title={factTitle(fa)}>{fa}</span>{/each}</td>
						<td></td><td></td><td></td><td></td>
						<td class="num plus">+{r.adds}</td>
						<td class="num minus">−{r.dels}</td>
						<td class="num">{r.files}</td>
						<td class="small" title={fmtTime(r.updated_at)}>{ago(r.updated_at)}</td>
						<td class="num">{r.adds + r.dels}</td>
					</tr>
				{/each}
			{/if}
		</tbody>
	{:else}
		<tbody><tr><td colspan={fields.length + (hasTask ? 1 : 0) + 9} class="muted">No reviews.</td></tr></tbody>
	{/each}
</table>
</div>

<style>
	.sort { background: none; border: 0; padding: 0; font: inherit; font-weight: 600; cursor: pointer; color: inherit; text-align: inherit; }
	.sort:hover { text-decoration: underline; }
	.ttl { min-width: 12rem; max-width: 28rem; }
	.cfg { display: flex; flex-wrap: wrap; gap: 0.35rem 0.5rem; align-items: center; margin: 0.3rem 0; }
	.chip { border: 1px solid var(--line); border-radius: 999px; padding: 0.1rem 0.6rem; background: none; cursor: pointer; font-size: 0.8rem; }
	.chip.on { background: #ddf4ff; border-color: #0969da; color: #0550ae; }
	.linkish { background: none; border: 1px solid var(--border, #d0d7de); border-radius: 1em; padding: 0.1rem 0.6rem; cursor: pointer; font-size: 0.78rem; color: var(--accent); }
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
	.facts { white-space: normal; min-width: 8rem; }
	.fact { text-decoration: underline dotted; text-underline-offset: 2px; cursor: help; }
	.legend dl { display: grid; grid-template-columns: max-content 1fr; gap: 0.1rem 0.6rem; margin: 0.3rem 0; }
	.legend dt { font-weight: 600; } .legend dd { margin: 0; }
</style>
