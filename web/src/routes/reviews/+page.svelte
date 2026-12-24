<script lang="ts">
	import { api, apiAll, ago, fmtTime } from '#lib/api.svelte.ts';
	import { page } from '$app/state';
	import { replaceState } from '$app/navigation';
	import ReviewGraph from '#lib/ReviewGraph.svelte';
	import ReviewTaskTable from '#lib/ReviewTaskTable.svelte';
	import ReviewGroupTable from '#lib/ReviewGroupTable.svelte';
	import { RISK_HELP, factTitle, holds, isBlocking } from '#lib/reviewFacts.ts';
	import ReviewHolds from '#lib/ReviewHolds.svelte';

	type R = { id: number; agent: string; repo: string; repo_name: string; branch: string; base: string; title: string; status: string;
		rev: number; adds: number; dels: number; files: number; open_comments: number; created_at: string; updated_at: string;
		rev_at: string; task_path: string | null; decided_by: string | null;
		deploy_state: string; deploy_env: string | null; deployed_at: string | null;
		task_paths: string[]; depends_on: number[]; needed_by: number[];
		facts: string[] | null; risk: string | null; superseded_by: number[] | null; superseded_share: number | null; missing_at: string[] | null; waiting_tasks: string[] };
	let rows = $state<R[]>([]);
	type P = { review_id: number; grp: string; verdict: string; note: string; saved_at: string; stale: boolean };
	let pre = $state<Record<number, P>>({});
	const preOrder: Record<string, number> = { reject: 0, changes: 1, wait: 2, approve: 3 };
	let error = $state('');
	// sort, direction, filter and the merged/closed toggle live in the URL (?sort=files&dir=desc&q=...&closed=1),
	// so a view can be bookmarked and shared, and survives reloads (guy, 11-13)
	const sp = page.url.searchParams;
	let showClosed = $state(sp.get('closed') === '1');
	let q = $state(sp.get('q') ?? '');
	// hide reviews later live reviews replaced (guy 12-15, #1011): ?hs=1
	let hideSup = $state(sp.get('hs') === '1');
	const isSup = (r: R) => (r.superseded_by?.length ?? 0) > 0;
	// only the reviews that hold something up (guy 12-24): ?blocking=1, a page address of its own; opens grouped by why, then task
	const BLOCK_BY = ['holds', 'task'], BLOCK_SORT = [{ k: 'f:holds', desc: false }, { k: 'lines', desc: true }];
	let blocking = $state(sp.get('blocking') === '1');
	const blockN = $derived(rows.filter(isBlocking).length);
	const supN = $derived(rows.filter(isSup).length);
	// graph view (guy 12-07): the same filtered reviews as a tree, grouped by task, arrows = depends on (?view=graph)
	let graph = $state(sp.get('view') === 'graph');
	// per-task view (guy 12-08): one aggregate row per task group, its reviews on click. The DEFAULT since guy 12-08
	// ("open by default in by task"); the flat table is ?view=table, and picked ?ids= or an old ?sort= link open the table
	const v0 = sp.get('view');
	let byTask = $state(v0 === 'tasks');
	// grouped view (guy 12-10, #747): group by fields the reader picks (?by=...), the DEFAULT since 12-10; default fields pre-review + task (guy 12-12, #836)
	let grouped = $state(v0 === 'group' || (!v0 && !sp.has('ids') && !sp.has('sort')));
	const BY0 = ['task', 'risk', 'sup', 'kind']; // guy 12-15 (#1011): task, risk, superseded, main kind; pre-reviews stopped 12-15
	let by = $state<string[]>(sp.get('by') ? sp.get('by')!.split(',').filter(Boolean) : sp.get('blocking') === '1' ? ['holds', 'task'] : BY0);
	// its column sort (?gsort=lines.d,f:repo.a): every column sorts, multi-key (guy 12-10)
	let gsort = $state<{ k: string; desc: boolean }[]>((sp.get('gsort') ?? (sp.get('blocking') === '1' ? 'f:holds.a,lines.d' : '')).split(',').filter(Boolean)
		.map((x) => ({ k: x.replace(/\.[ad]$/, ''), desc: !x.endsWith('.a') })));
	// picked reviews (guy 12-07: select in the graph, then see just those in the table): ?ids=1,2,3, any status
	let ids = $state<number[]>((sp.get('ids') ?? '').split(',').map(Number).filter((n) => n > 0));
	// the batch links keep the picked set (guy 12-07: "all 3 on one screen" opened all 144)
	function showPicked(p: number[]) { ids = [...p].sort((a, b) => a - b); graph = false; byTask = false; grouped = false; q = ''; }
	$effect(() => {
		const f = ids.length ? `&id=in.(${ids.join(',')})` : showClosed ? '' : '&status=in.(open,approved,changes)';
		apiAll<R>(`/reviews?select=id,agent,repo,repo_name,branch,base,title,status,rev,adds,dels,files,open_comments,created_at,updated_at,rev_at,task_path,decided_by,deploy_state,deploy_env,deployed_at,task_paths,depends_on,needed_by,facts,risk,superseded_by,superseded_share,missing_at,waiting_tasks${f}&order=id`)
			.then((r) => (rows = r.data)).catch((e) => (error = e.message));
		// board's pre-reviews (guy 12-08): its verdict + note per review, for the Pre-review column
		apiAll<P>('/review_prereviews?select=review_id,grp,verdict,note,saved_at,stale&order=review_id')
			.then((r) => (pre = Object.fromEntries(r.data.map((x) => [x.review_id, x])))).catch(() => {});
	});

	// sortable columns (click a header; again = reverse). Remembered per browser.
	type Key = keyof R | 'size' | 'pre' | 'sup' | 'holds';
	const cols: { key: Key; label: string; num?: boolean; title?: string }[] = [
		{ key: 'id', label: '#', num: true },
		{ key: 'title', label: 'Title' },
		{ key: 'status', label: 'Status' },
		{ key: 'holds', label: 'Holds up', title: 'what waits for it: not live, shared code other systems lack, a blocked task' },
		{ key: 'risk', label: 'Risk', title: 'rule-based (#1011): high = destructive SQL/rm, secrets, permissions, agent client; low = front end, docs, tests or generated only, < 400 lines' },
		{ key: 'facts', label: 'Facts', title: 'what the diff touches, read by rules from the paths and added lines' },
		{ key: 'sup', label: 'Superseded', title: 'share of its added lines replaced or removed by later live reviews of the same repo; ≥90% = superseded' },
		{ key: 'pre', label: 'Pre-review', title: "board's pre-review verdict (hover for its note); reject and changes sort first" },
		{ key: 'deploy_state', label: 'Deploy', title: 'deployment state: pending (not live yet) sorts first' },
		{ key: 'files', label: 'Files', num: true },
		{ key: 'adds', label: '+', num: true, title: 'lines added' },
		{ key: 'dels', label: '−', num: true, title: 'lines removed' },
		{ key: 'size', label: 'Size', num: true, title: 'lines added + removed' },
		{ key: 'open_comments', label: '💬', num: true, title: 'open comments' },
		{ key: 'agent', label: 'Agent' },
		{ key: 'repo_name', label: 'Project' },
		{ key: 'branch', label: 'Branch' },
		{ key: 'task_paths', label: 'Tasks', title: 'every task the review belongs to (from --task and #N in its text)' },
		{ key: 'depends_on', label: 'Depends on', title: 'earlier reviews this one builds on (named as !N in its text)' },
		{ key: 'needed_by', label: 'Needed by', title: 'later reviews that build on this one: sort to read the blocking ones first' },
		{ key: 'rev', label: 'Rev', num: true, title: 'revisions submitted' },
		{ key: 'created_at', label: 'Created' },
		{ key: 'rev_at', label: 'Pushed', title: 'last revision submitted' },
		{ key: 'updated_at', label: 'Updated' },
	];
	const sortParam = sp.get('sort') as Key | null;
	let sortKey = $state<Key>(sortParam && cols.some((c) => c.key === sortParam) ? sortParam : 'updated_at');
	let desc = $state(sp.get('dir') !== 'asc');
	// keep the URL in step (replaceState: no history entry per click or keystroke)
	$effect(() => {
		const u = new URLSearchParams();
		if (sortKey !== 'updated_at') u.set('sort', String(sortKey));
		if (blocking) u.set('blocking', '1');
		if (hideSup) u.set('hs', '1');
		if (!desc) u.set('dir', 'asc');
		if (q.trim()) u.set('q', q.trim());
		if (showClosed) u.set('closed', '1');
		if (graph) u.set('view', 'graph');
		else if (grouped) { if (ids.length || sortKey !== 'updated_at' || !desc) u.set('view', 'group'); if (by.join(',') !== (blocking ? BLOCK_BY : BY0).join(',')) u.set('by', by.join(',')); if (gsort.length) u.set('gsort', gsort.map((x) => `${x.k}.${x.desc ? 'd' : 'a'}`).join(',')); }
		else if (byTask) u.set('view', 'tasks');
		else if (!ids.length && sortKey === 'updated_at' && desc) u.set('view', 'table');
		if (ids.length) u.set('ids', ids.join(','));
		const next = u.toString() ? `?${u}` : '';
		// shallow: updates the address bar only (no navigation, so the filter box keeps focus while typing)
		if (next !== location.search) replaceState(`/reviews${next}`, {});
	});
	function sortBy(k: Key) {
		if (sortKey === k) desc = !desc; else { sortKey = k; desc = cols.find((c) => c.key === k)?.num || /_at$/.test(String(k)) ? true : false; }
	}
	const order: Record<string, number> = { open: 0, changes: 1, approved: 2, merged: 3, closed: 4 };
	// deployment state (guy 12-02): pending = not live yet, which may block an agent, so it sorts first
	const deployOrder: Record<string, number> = { pending: 0, live: 1, not_deployed: 2 };
	const deployLabel = (r: R) => r.deploy_state === 'live' ? `Live${r.deploy_env && r.deploy_env !== 'prod' ? ` (${r.deploy_env})` : ''}`
		: r.deploy_state === 'pending' ? 'Pending' : 'Not deployed';
	const riskOrder: Record<string, number> = { high: 0, medium: 1, low: 2 };
	const val = (r: R, k: Key): string | number =>
		k === 'holds' ? holds(r) :
		k === 'risk' ? riskOrder[r.risk ?? ''] ?? 3 : k === 'facts' ? (r.facts ?? []).join(' ') : k === 'sup' ? r.superseded_share ?? 0 :
		k === 'size' ? r.adds + r.dels : k === 'pre' ? (pre[r.id] ? preOrder[pre[r.id].verdict] ?? 8 : 9) : k === 'status' ? order[r.status] ?? 9 : k === 'deploy_state' ? deployOrder[r.deploy_state] ?? 9 : k === 'task_paths' ? (r.task_paths[0] ?? '') : k === 'depends_on' || k === 'needed_by' ? r[k].length : (r[k] as string | number) ?? '';
	const shown = $derived.by(() => {
		const needle = q.trim().toLowerCase();
		const base = rows.filter((r) => (!hideSup || !isSup(r)) && (!blocking || isBlocking(r)));
		const f = needle ? base.filter((r) => [r.title, r.agent, r.repo, r.repo_name, r.branch, ...r.task_paths.map((t) => '#' + t), String(r.id), r.status, r.deploy_state].join(' ').toLowerCase().includes(needle)) : base;
		return [...f].sort((a, b) => {
			const x = val(a, sortKey), y = val(b, sortKey);
			const c = typeof x === 'number' && typeof y === 'number' ? x - y : String(x).localeCompare(String(y), undefined, { numeric: true });
			return desc ? -c : c;
		});
	});
	const label: Record<string, string> = { open: 'to review', approved: 'approved', changes: 'changes', merged: 'merged', closed: 'closed' };
	const pendingN = $derived(rows.filter((r) => r.deploy_state === 'pending').length);
	// the Grouped view (the default) sorts groups, not rows: there 'not live yet' groups by deploy first and sorts that
	// field ascending (pending first), remounting the group table so it takes the new order (guy 12-20, #1159)
	let gkey = $state(0);
	function pendingFirst() {
		sortKey = 'deploy_state'; desc = false;
		if (grouped) {
			by = ['deploy', ...by.filter((k) => k !== 'deploy')];
			gsort = [{ k: 'f:deploy', desc: false }, ...gsort.filter((s) => s.k !== 'f:deploy')];
			gkey++;
		}
	}
	function setBlocking(on: boolean) {
		blocking = on;
		by = on ? BLOCK_BY : BY0; gsort = on ? BLOCK_SORT : [];
		if (on) { grouped = true; byTask = false; graph = false; }
		gkey++;
	}
	const totals = $derived({ n: shown.length, files: shown.reduce((s, r) => s + r.files, 0), adds: shown.reduce((s, r) => s + r.adds, 0),
		dels: shown.reduce((s, r) => s + r.dels, 0) });
</script>

<h1>Code reviews</h1>
<nav class="tabs">
	<a href="/reviews" class:on={grouped} onclick={(e) => { e.preventDefault(); grouped = true; byTask = false; graph = false; }}
		title="group by the fields you pick (repo, pre-review, size, task, agent, ...), each group walkable and approvable together">Grouped</a>
	<a href="/reviews?view=table" class:on={!graph && !byTask && !grouped} onclick={(e) => { e.preventDefault(); graph = false; byTask = false; grouped = false; }}>Table</a>
	<a href="/reviews?view=tasks" class:on={byTask} onclick={(e) => { e.preventDefault(); byTask = true; graph = false; grouped = false; }}
		title="one row per task: the totals of its reviews, board's pre-review state, and a link to walk them">By task</a>
	<a href="/reviews?view=graph" class:on={graph} onclick={(e) => { e.preventDefault(); graph = true; byTask = false; grouped = false; }}
		title="the reviews as a tree: grouped by task, arrows show which review builds on which">Graph by task</a>
</nav>
<p class="muted small">Deploy first, review after: agents put a change live, then submit it with <code>board review submit</code>.
	Click a review to read the diff, comment on lines, and approve (closes it) or request changes (the agent fixes forward).
	<b>Deploy</b> shows where a change runs: <i>Live</i>, or <i>Pending</i> (not live yet, may be blocking an agent). Click a column header to sort.</p>
<div class="bar">
	<input data-filter title="/" type="search" placeholder="filter: title, agent, project, branch, task…" bind:value={q} />
	<label class="small"><input type="checkbox" bind:checked={showClosed} /> include merged / closed</label>
	{#if supN}<label class="small" title="reviews whose added lines (≥90%) were replaced or removed by later live reviews of the same repo"><input type="checkbox" bind:checked={hideSup} /> hide {supN} superseded</label>{/if}
	<a class="small linkish hold" class:on={blocking} href={blocking ? '/reviews' : '/reviews?blocking=1'} onclick={(e) => { if (e.ctrlKey || e.metaKey || e.shiftKey) return; e.preventDefault(); setBlocking(!blocking); }}
		title="not live yet, shared code other systems don't have, or a blocked task behind it">{blocking ? `only the ${blockN} that hold something up ✕` : `${blockN} hold something up`}</a>
	{#if pendingN}<button class="small linkish" onclick={pendingFirst} title="sort by deployment state, not-live first">{pendingN} not live yet ↑</button>{/if}
	<span class="muted small">{totals.n} review{totals.n === 1 ? '' : 's'} · {totals.files} files · <span class="plus">+{totals.adds}</span> <span class="minus">−{totals.dels}</span></span>
</div>
{#if ids.length}
	<p class="small picked">Showing only the {ids.length} picked review{ids.length === 1 ? '' : 's'} (any status):
		<span class="mono">{ids.map((i) => '!' + i).join(' ')}</span> ·
		<a class="go" href="/reviews/batch?repo=*&ids={ids.join(',')}"><b>Review all {ids.length} in succession</b></a> ·
		<button class="small linkish" onclick={() => (ids = [])}>show all</button></p>
{/if}
{#if error}<p class="error">{error}</p>{/if}
{#if graph}
	<ReviewGraph rows={shown} onshow={showPicked} />
{:else if byTask}
	<ReviewTaskTable rows={shown} />
{:else if grouped}
	{#key gkey}<ReviewGroupTable rows={shown} {pre} bind:by bind:gsort />{/key}
{:else}
<div class="wrap panel">
	<table>
		<thead>
			<tr>
				{#each cols as c}
					<th class:num={c.num} title={c.title ?? `sort by ${c.label}`} onclick={() => sortBy(c.key)}
						aria-sort={sortKey === c.key ? (desc ? 'descending' : 'ascending') : 'none'}>
						{c.label}{#if sortKey === c.key}<span class="arrow">{desc ? ' ▼' : ' ▲'}</span>{/if}
					</th>
				{/each}
			</tr>
		</thead>
		<tbody>
			{#each shown as r (r.id)}
				<tr>
					<td class="num"><a href="/reviews/{r.id}">{r.id}</a></td>
					<td class="title"><a href="/reviews/{r.id}">{r.title}</a></td>
					<td><span class="badge s-{r.status}">{label[r.status]}</span></td>
					<td class="wrapc"><ReviewHolds {r} /></td>
					<td>{#if r.risk}<span class="badge r-{r.risk}" title={RISK_HELP[r.risk]}>{r.risk}</span>{/if}</td>
					<td class="wrapc small">{#each r.facts ?? [] as fa, i}{#if i}, {/if}<span class="fact" title={factTitle(fa)}>{fa}</span>{/each}</td>
					<td class="num" title={isSup(r) ? 'replaced by ' + (r.superseded_by ?? []).map((x) => '!' + x).join(' ') : ''}>{#if isSup(r)}{#each r.superseded_by ?? [] as x, i}{#if i} {/if}<a href="/reviews/{x}">!{x}</a>{/each}{:else if (r.superseded_share ?? 0) > 0}{Math.round((r.superseded_share ?? 0) * 100)}%{/if}</td>
					<td>{#if pre[r.id]}<a class="badge pv-{pre[r.id].verdict}" class:stale={pre[r.id].stale} href="/reviews/{r.id}#prereview"
						title="{pre[r.id].note}{pre[r.id].stale ? '\n\n(the group changed since: a new pre-review is due)' : ''}">{pre[r.id].verdict}{pre[r.id].stale ? ' ⟳' : ''}</a>{/if}</td>
					<td><span class="badge d-{r.deploy_state}" title={r.deployed_at ? `deployed ${fmtTime(r.deployed_at)}${r.deploy_env ? ` to ${r.deploy_env}` : ''}` : r.deploy_state === 'pending' ? 'not live yet' : 'closed without going live'}>{deployLabel(r)}</span></td>
					<td class="num">{r.files}</td>
					<td class="num plus">+{r.adds}</td>
					<td class="num minus">−{r.dels}</td>
					<td class="num">{r.adds + r.dels}</td>
					<td class="num">{r.open_comments || ''}</td>
					<td>{r.agent}</td>
					<td class="mono wrapc" title={r.repo !== r.repo_name ? `submitted from ${r.repo}` : undefined}>{r.repo_name}</td>
					<td class="mono wrapc">{r.branch} → {r.base}</td>
					<td class="wrapc">{#each r.task_paths as tp, i}{#if i}, {/if}<a href="/tasks/{tp}">#{tp}</a>{/each}</td>
					<td class="wrapc">{#each r.depends_on as d, i}{#if i}, {/if}<a href="/reviews/{d}">!{d}</a>{/each}</td>
					<td class="wrapc">{#each r.needed_by as d, i}{#if i}, {/if}<a href="/reviews/{d}">!{d}</a>{/each}</td>
					<td class="num">{r.rev}</td>
					<td title={fmtTime(r.created_at)}>{ago(r.created_at)}</td>
					<td title={fmtTime(r.rev_at)}>{ago(r.rev_at)}</td>
					<td title={fmtTime(r.updated_at)}>{ago(r.updated_at)}</td>
				</tr>
			{:else}
				<tr><td colspan={cols.length} class="muted">No reviews{q ? ' match the filter' : showClosed ? '' : ' waiting'}.</td></tr>
			{/each}
		</tbody>
	</table>
</div>
{/if}

<style>
	.small { font-size: 0.8rem; }
	.d-live { background: #dafbe1; color: #116329; } .d-pending { background: #fff8c5; color: #7d4e00; font-weight: 600; }
	.linkish { background: none; border: 1px solid var(--border, #d0d7de); border-radius: 1em; padding: 0.1rem 0.6rem; cursor: pointer; color: #7d4e00; }
	.hold { text-decoration: none; } .hold.on { background: #0969da; border-color: #0969da; color: #fff; }
	.d-not_deployed { background: #eaeef2; color: #57606a; }
	.tabs { display: flex; gap: 0.3rem; margin: 0.2rem 0 0.5rem; }
	.tabs a { padding: 0.25rem 0.8rem; border: 1px solid var(--line); border-radius: 6px 6px 0 0; text-decoration: none; font-size: 0.85rem; }
	.tabs a.on { font-weight: 600; background: color-mix(in srgb, var(--line) 40%, var(--bg, #fff)); }
	.picked .go { padding: 0.15rem 0.6rem; border-radius: 6px; background: #0969da; color: #fff; text-decoration: none; }
	.picked { margin: 0.2rem 0 0.5rem; padding: 0.3rem 0.5rem; border-left: 3px solid #0969da; }
	.bar { display: flex; flex-wrap: wrap; gap: 0.6rem 1rem; align-items: center; margin: 0.6rem 0; }
	.bar input[type='search'] { flex: 1 1 16rem; max-width: 28rem; }
	.wrap { overflow-x: auto; padding: 0; }
	table { border-collapse: collapse; width: 100%; font-size: 0.82rem; }
	th, td { padding: 0.3rem 0.4rem; border-bottom: 1px solid var(--line); text-align: left; vertical-align: top; white-space: nowrap; }
	th { cursor: pointer; user-select: none; position: sticky; top: 0; background: color-mix(in srgb, var(--line) 40%, var(--bg, #fff)); }
	th:hover { text-decoration: underline; }
	.num { text-align: right; font-variant-numeric: tabular-nums; }
	td.title { white-space: normal; min-width: 12rem; }
	td.wrapc { white-space: normal; overflow-wrap: anywhere; min-width: 6rem; }
	th, td { font-size: 0.8rem; }
	.arrow { font-size: 0.7em; }
	tbody tr:hover td { background: color-mix(in srgb, var(--line) 25%, transparent); }
	.plus { color: #1a7f37; } .minus { color: #cf222e; }
	.pv-approve { background: #dafbe1; color: #1a7f37; } .pv-changes { background: #fff4d6; color: #7a5200; }
	.pv-reject { background: #ffebe9; color: #a40e26; } .pv-wait { background: #eaeef2; color: #57606a; }
	a.badge { text-decoration: none; } .stale { opacity: 0.6; }
	.badge { padding: 0.05rem 0.45rem; border-radius: 999px; font-size: 0.72rem; border: 1px solid var(--line); }
	.r-high { background: #ffebe9; color: #a40e26; font-weight: 600; } .r-medium { background: #fff4d6; color: #7a5200; } .r-low { background: #dafbe1; color: #1a7f37; }
	.s-open { background: #fff4d6; color: #7a5200; } .s-approved { background: #dafbe1; color: #1a7f37; }
	.s-changes { background: #ffebe9; color: #a40e26; } .s-merged { background: #ece4ff; color: #5a32a3; }
	.fact { text-decoration: underline dotted; text-underline-offset: 2px; cursor: help; }
</style>
