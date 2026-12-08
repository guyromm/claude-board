<script lang="ts">
	// Reviews grouped by task, as a table (guy 12-08: "the graph is a little hard to navigate, so can we make a per-task
	// grouped reviews tabular view?"). Same groups as the graph and the pre-reviews (primary(): the first task a review
	// names, #119/N only when it names no other; a review with no task stands alone), heaviest group first. Each group
	// header shows board's pre-review state and links to walk the group's reviews in succession.
	import { api, ago, fmtTime } from '#lib/api.svelte.ts';
	import { primary, type GR } from '#lib/reviewGraph.ts';
	import Md from '#lib/Md.svelte';

	type Row = GR & { agent: string; adds: number; dels: number; files: number; open_comments: number; updated_at: string; repo_name: string; needed_by?: number[] };
	let openKeys = $state<Record<string, boolean>>({});
	let { rows }: { rows: Row[] } = $props();

	type P = { review_id: number; grp: string; verdict: string; note: string; summary: string | null; saved_at: string; stale: boolean };
	let pre = $state<Record<number, P>>({});
	$effect(() => {
		api<P[]>('/review_prereviews?select=review_id,grp,verdict,note,summary,saved_at,stale')
			.then((r) => (pre = Object.fromEntries(r.data.map((x) => [x.review_id, x])))).catch(() => {});
	});
	let titles = $state<Record<string, string>>({});
	$effect(() => {
		const paths = [...new Set(rows.map(primary).filter((p): p is string => !!p))].filter((p) => !(p in titles));
		if (!paths.length) return;
		api<{ path: string; title: string }[]>(`/tasks?select=path,title&path=in.(${encodeURIComponent(paths.map((p) => `"${p}"`).join(','))})`)
			.then((r) => { const t = { ...titles }; for (const x of r.data) t[x.path] = x.title; for (const p of paths) t[p] ??= ''; titles = t; })
			.catch(() => {});
	});

	type G = { key: string; path: string | null; rs: Row[]; open: Row[]; vol: number; adds: number; dels: number; files: number;
		repos: string[]; agents: string[]; tasks: string[]; deps: number[]; neededBy: number[]; updated: string;
		state: 'done' | 'stale' | 'none' | 'closed'; summary: string | null };
	const uniq = <T,>(xs: T[]) => [...new Set(xs)];
	const groups = $derived.by(() => {
		const m = new Map<string, Row[]>();
		for (const r of rows) { const p = primary(r); const k = p ?? '!' + r.id; m.set(k, [...(m.get(k) ?? []), r]); }
		const out: G[] = [];
		for (const [key, rs] of m) {
			rs.sort((a, b) => a.id - b.id);
			const open = rs.filter((r) => r.status === 'open');
			const marks = open.map((r) => pre[r.id]);
			const state = !open.length ? 'closed' : marks.every((x) => !x) ? 'none' : marks.some((x) => !x || x.stale) ? 'stale' : 'done';
			const summary = rs.map((r) => pre[r.id]?.summary).find((s) => s) ?? null;
			const ids = new Set(rs.map((r) => r.id));
			const path = key.startsWith('!') ? null : key;
			out.push({ key, path, rs, open, state, summary,
				adds: rs.reduce((n, r) => n + r.adds, 0), dels: rs.reduce((n, r) => n + r.dels, 0), files: rs.reduce((n, r) => n + r.files, 0),
				vol: rs.reduce((n, r) => n + r.adds + r.dels, 0),
				repos: uniq(rs.map((r) => r.repo_name)).sort(), agents: uniq(rs.map((r) => r.agent)).sort(),
				// every other task the group's reviews name, and the reviews outside the group they build on / are needed by
				tasks: uniq(rs.flatMap((r) => [...(r.task_path ? [r.task_path] : []), ...r.task_paths])).filter((t) => t !== path)
					.sort((a, b) => a.localeCompare(b, undefined, { numeric: true })),
				deps: uniq(rs.flatMap((r) => r.depends_on)).filter((d) => !ids.has(d)).sort((a, b) => a - b),
				neededBy: uniq(rs.flatMap((r) => r.needed_by ?? [])).filter((d) => !ids.has(d)).sort((a, b) => a - b),
				updated: rs.map((r) => r.updated_at).sort().at(-1) ?? '' });
		}
		return out;
	});
	// sortable columns (guy 12-08); default heaviest first
	type K = 'task' | 'walk' | 'open' | 'pre' | 'adds' | 'dels' | 'files' | 'repos' | 'agents' | 'tasks' | 'deps' | 'needed' | 'updated' | 'vol';
	// multi-column sort (guy 12-08: "pre-reviewed desc, lines added desc"): a click on a new column ADDS it as the next key,
	// a click on a key already in the list flips its direction; Reset goes back to heaviest first.
	type S = { k: K; desc: boolean };
	// default (guy 12-08): board's pre-reviewed groups first, then the most lines added
	const DEFAULT: S[] = [{ k: 'pre', desc: true }, { k: 'adds', desc: true }];
	let sorts = $state<S[]>(DEFAULT);
	let touched = $state(false);
	const preRank = { none: 0, stale: 1, done: 2, closed: -1 };
	const val = (g: G, k: K): number | string => k === 'task' ? g.key : k === 'open' || k === 'walk' ? g.open.length : k === 'pre' ? preRank[g.state]
		: k === 'adds' ? g.adds : k === 'dels' ? g.dels : k === 'files' ? g.files : k === 'repos' ? g.repos.join(',') : k === 'agents' ? g.agents.join(',')
		: k === 'tasks' ? g.tasks.length : k === 'deps' ? g.deps.length : k === 'needed' ? g.neededBy.length : k === 'updated' ? g.updated : g.vol;
	const sorted = $derived([...groups].sort((a, b) => {
		for (const { k, desc } of sorts) {
			const x = val(a, k), y = val(b, k);
			const c = typeof x === 'number' && typeof y === 'number' ? x - y : String(x).localeCompare(String(y), undefined, { numeric: true });
			if (c) return desc ? -c : c;
		}
		return b.vol - a.vol;
	}));
	const natural = (k: K) => !(k === 'task' || k === 'repos' || k === 'agents');
	function sortBy(k: K) {
		const i = sorts.findIndex((x) => x.k === k);
		if (!touched) { sorts = [{ k, desc: natural(k) }]; touched = true; }
		else if (i >= 0) sorts = sorts.map((x) => (x.k === k ? { ...x, desc: !x.desc } : x));
		else sorts = [...sorts, { k, desc: natural(k) }];
	}
	function preset(list: S[]) { sorts = list; touched = true; }
	function reset() { sorts = DEFAULT; touched = false; }
	const mark = (k: K) => { const i = sorts.findIndex((x) => x.k === k); return i < 0 ? '' : ` ${sorts.length > 1 ? i + 1 : ''}${sorts[i].desc ? '▾' : '▴'}`; };
	const names: Record<K, string> = { task: 'task', walk: 'open', open: 'open', pre: 'pre-review', adds: '+ lines', dels: '− lines', files: 'files', repos: 'repos',
		agents: 'agents', tasks: 'also tasks', deps: 'depends on', needed: 'needed by', updated: 'updated', vol: 'lines' };
	// every open review, task by task in the current order: one walk through all of them
	const allOpen = $derived(sorted.flatMap((g) => g.open));
	// board's recommendation for the group: the verdicts on its open reviews, counted (guy 12-08: "where's your recommendation?")
	const vOrder = ['reject', 'changes', 'wait', 'approve'];
	const vIcon: Record<string, string> = { approve: '✓ approve', changes: '✎ changes', reject: '✗ reject', wait: '… wait' };
	const verdicts = (g: G) => vOrder.map((v) => ({ v, rs: g.open.filter((r) => pre[r.id]?.verdict === v) })).filter((x) => x.rs.length);
	const stateLabel = { done: '✓ pre-reviewed', stale: '⟳ out of date', none: '○ not yet', closed: 'nothing open' };
	const walk = (rs: Row[]) => `/reviews/batch?repo=*&ids=${rs.map((r) => r.id).join(',')}`;
</script>

{#if allOpen.length}<p><a class="walk big" href={walk(allOpen)}>▶ Review all {allOpen.length} open in succession, task by task</a>
	<span class="muted small">(in the table's order; each review shows board's pre-review above its description)</span></p>{/if}
<p class="small sortbar">Sorted by <b>{sorts.map((x) => names[x.k] + (x.desc ? ' ↓' : ' ↑')).join(', then ')}</b>
	· <button class="linkish" onclick={() => preset([{ k: 'pre', desc: true }, { k: 'adds', desc: true }])}>pre-reviewed first, most lines added</button>
	· <button class="linkish" onclick={() => preset([{ k: 'vol', desc: true }])}>heaviest first</button>
	{#if touched}· <button class="linkish" onclick={reset}>reset</button>{/if}</p>
<p class="muted small">One row per task (the same groups as the graph and board's pre-reviews), with the totals of its reviews.
	Click a column header to sort; clicking more headers adds them as the next sort keys (click again to flip one); a row to list its reviews; <b>▶ Review N open</b> walks just that task's reviews.</p>
<div class="wrap panel">
<table>
	<thead><tr><th class=""><button class="sort" onclick={() => sortBy('task')}>Task{mark('task')}</button></th><th class=""><button class="sort" onclick={() => sortBy('pre')}>Pre-review: board recommends{mark('pre')}</button></th><th class=""><button class="sort" onclick={() => sortBy('walk')}>Review in succession{mark('walk')}</button></th><th class="num"><button class="sort" onclick={() => sortBy('open')}>Open / all{mark('open')}</button></th><th class="num"><button class="sort" onclick={() => sortBy('adds')}>+{mark('adds')}</button></th><th class="num"><button class="sort" onclick={() => sortBy('dels')}>−{mark('dels')}</button></th><th class="num"><button class="sort" onclick={() => sortBy('files')}>Files{mark('files')}</button></th><th class=""><button class="sort" onclick={() => sortBy('repos')}>Repos{mark('repos')}</button></th><th class=""><button class="sort" onclick={() => sortBy('agents')}>Agents{mark('agents')}</button></th><th class=""><button class="sort" onclick={() => sortBy('tasks')}>Also tasks{mark('tasks')}</button></th><th class=""><button class="sort" onclick={() => sortBy('deps')}>Depends on{mark('deps')}</button></th><th class=""><button class="sort" onclick={() => sortBy('needed')}>Needed by{mark('needed')}</button></th><th class=""><button class="sort" onclick={() => sortBy('updated')}>Updated{mark('updated')}</button></th><th class="num"><button class="sort" onclick={() => sortBy('vol')}>Lines{mark('vol')}</button></th></tr></thead>
	{#each sorted as g (g.key)}
		<tbody>
			<tr class="gh" onclick={(e) => { if (!(e.target as HTMLElement).closest('a')) openKeys[g.key] = !openKeys[g.key]; }}>
				<td class="task"><span class="tw">{openKeys[g.key] ? '▾' : '▸'}</span>
					<b>{#if g.path}<a href="/tasks/{g.path}">#{g.path}</a>{:else}<a href="/reviews/{g.rs[0].id}">!{g.rs[0].id}</a> (no task){/if}</b>
					{#if g.path && titles[g.path]}<span class="small"> {titles[g.path]}</span>{/if}</td>
				<td class="rec">{#each verdicts(g) as x}<a class="badge pv-{x.v}" href="/reviews/{x.rs[0].id}#prereview"
						title={x.rs.map((r) => `!${r.id}: ${pre[r.id].note}`).join('\n\n')}>{vIcon[x.v]}{g.open.length > 1 ? ' ' + x.rs.length : ''}</a> {/each}
					{#if g.state !== 'done'}<span class="st st-{g.state} small">{stateLabel[g.state]}</span>{/if}</td>
				<td class="nowrap">{#if g.open.length}<a class="walk" href={walk(g.open)}>▶ Review {g.open.length} open</a>{/if}
					{#if g.rs.length > g.open.length}<a class="small" href={walk(g.rs)}>all {g.rs.length}</a>{/if}</td>
				<td class="num">{g.open.length} / {g.rs.length}</td>
				<td class="num plus">+{g.adds.toLocaleString('en')}</td>
				<td class="num minus">−{g.dels.toLocaleString('en')}</td>
				<td class="num">{g.files}</td>
				<td class="mono small">{g.repos.join(', ')}</td>
				<td class="small">{g.agents.join(', ')}</td>
				<td class="small">{#each g.tasks as t, i}{#if i}, {/if}<a href="/tasks/{t}">#{t}</a>{/each}</td>
				<td class="small">{#each g.deps as d, i}{#if i}, {/if}<a href="/reviews/{d}">!{d}</a>{/each}</td>
				<td class="small">{#each g.neededBy as d, i}{#if i}, {/if}<a href="/reviews/{d}">!{d}</a>{/each}</td>
				<td class="small" title={fmtTime(g.updated)}>{ago(g.updated)}</td>
				<td class="num">{g.vol.toLocaleString('en')}</td>
			</tr>
			{#if openKeys[g.key]}
				{#if g.summary}<tr class="sub"><td colspan="14"><details open class="small"><summary>board's pre-review of the group</summary><Md text={g.summary} /></details></td></tr>{/if}
				{#each g.rs as r (r.id)}
					<tr class="sub">
						<td class="title"><a href="/reviews/{r.id}">!{r.id}</a> <a href="/reviews/{r.id}">{r.title}</a> <span class="badge s-{r.status}">{r.status}</span></td>
						<td>{#if pre[r.id]}<a class="badge pv-{pre[r.id].verdict}" class:stale={pre[r.id].stale} href="/reviews/{r.id}#prereview"
							title={pre[r.id].note}>{pre[r.id].verdict}{pre[r.id].stale ? ' ⟳' : ''}</a>{:else if r.status === 'open'}<span class="muted small">—</span>{/if}</td>
						<td colspan="2"></td>
						<td class="num plus">+{r.adds}</td>
						<td class="num minus">−{r.dels}</td>
						<td class="num">{r.files}</td>
						<td class="mono small">{r.repo_name}</td>
						<td class="small">{r.agent}</td>
						<td class="small">{#each r.task_paths.filter((t) => t !== g.path) as t, i}{#if i}, {/if}<a href="/tasks/{t}">#{t}</a>{/each}</td>
						<td class="small">{#each r.depends_on as d, i}{#if i}, {/if}<a href="/reviews/{d}">!{d}</a>{/each}</td>
						<td class="small">{#each r.needed_by ?? [] as d, i}{#if i}, {/if}<a href="/reviews/{d}">!{d}</a>{/each}</td>
						<td class="small" title={fmtTime(r.updated_at)}>{ago(r.updated_at)}</td>
						<td class="num">{(r.adds + r.dels).toLocaleString('en')}</td>
					</tr>
				{/each}
			{/if}
		</tbody>
	{:else}
		<tbody><tr><td colspan="14" class="muted">No reviews.</td></tr></tbody>
	{/each}
</table>
</div>

<style>
	.wrap { overflow-x: auto; }
	.linkish { all: unset; cursor: pointer; color: #0969da; text-decoration: underline; }
	.sort { all: unset; cursor: pointer; font-weight: 600; white-space: nowrap; }
	.walk { display: inline-block; padding: 0.15rem 0.55rem; border-radius: 6px; background: #0969da; color: #fff !important; text-decoration: none; font-weight: 600; font-size: 0.82rem; margin-right: 0.3rem; }
	.walk.big { font-size: 0.95rem; padding: 0.35rem 0.8rem; }
	table { border-collapse: collapse; width: 100%; font-size: 0.88rem; }
	th, td { padding: 0.25rem 0.45rem; text-align: left; vertical-align: top; border-bottom: 1px solid var(--line); }
	th { font-weight: 600; }
	.num { text-align: right; }
	tr.gh { cursor: pointer; } .tw { display: inline-block; width: 1em; color: #57606a; } .task { min-width: 16rem; } .nowrap { white-space: nowrap; }
	tr.sub td { background: var(--bg, #fff); font-size: 0.85rem; } tr.sub td:first-child { padding-left: 1.6rem; }
	tr.gh td { background: color-mix(in srgb, var(--line) 35%, var(--bg, #fff)); border-top: 2px solid var(--line); padding-top: 0.45rem; }
	.title { min-width: 18rem; }
	.plus { color: #1a7f37; } .minus { color: #cf222e; }
	.badge { padding: 0.05rem 0.45rem; border-radius: 999px; font-size: 0.75rem; border: 1px solid var(--line); text-decoration: none; }
	.s-open { background: #fff4d6; color: #7a5200; } .s-approved { background: #dafbe1; color: #1a7f37; }
	.s-changes { background: #ffebe9; color: #a40e26; } .s-merged { background: #ece4ff; color: #5a32a3; } .s-closed { background: #eaeef2; color: #57606a; }
	.pv-approve { background: #dafbe1; color: #1a7f37; } .pv-changes { background: #fff4d6; color: #7a5200; }
	.pv-reject { background: #ffebe9; color: #a40e26; } .pv-wait { background: #eaeef2; color: #57606a; }
	.stale { opacity: 0.6; } .rec { white-space: nowrap; } .rec .badge { font-weight: 600; }
	.st-done { color: #1a7f37; } .st-stale { color: #7a5200; } .st-none { color: #57606a; }
	details { margin-top: 0.3rem; }
</style>
