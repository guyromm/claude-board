<script lang="ts">
	// BATCH REVIEW (guy, 11-26): the open reviews of one repo under a size threshold (lines added + removed < max, default 500)
	// one at a time (guy 12-02: chips and Alt+N / Alt+P move between them), each with its description, notes, comments and diff. Each review keeps its own Approve /
	// Request changes; keys act on the review at the top of the screen, and "Approve all" approves every one still open.
	// URL: /reviews/batch?repo=<repo>&max=500 (no repo: the repos that have 2+ such reviews).
	// TABS (guy, 11-26): Pending / Approved / Changes requested. A decided review moves from Pending to its tab, so the
	// next one is first in line; Alt+A / Alt+J act on the first review of the open tab that is on screen.
	import { page } from '$app/state';
	import { replaceState } from '$app/navigation';
	import { tick } from 'svelte';
	import { api, session } from '#lib/api.svelte.ts';
	import { head } from '#lib/title.svelte.ts';
	import ReviewView from '#lib/ReviewView.svelte';

	type Row = { id: number; agent: string; repo: string; repo_name: string; title: string; status: string; adds: number; dels: number; files: number; open_comments: number };
	type View = { decide: (d: 'approve' | 'changes') => Promise<boolean>; status: () => string | null };

	const sp = page.url.searchParams;
	let repo = $state(sp.get('repo') ?? '');
	let max = $state(Number(sp.get('max')) > 0 ? Number(sp.get('max')) : 500);
	// ?ids=1,2,3 (guy 12-07): only those reviews, as picked on /reviews (graph -> table -> "all N on one screen")
	const ids = (sp.get('ids') ?? '').split(',').map(Number).filter((n) => n > 0);
	let rows = $state<Row[]>([]);
	let error = $state('');
	let loaded = $state(false);
	$effect(() => {
		api<Row[]>(`/reviews?select=id,agent,repo,repo_name,title,status,adds,dels,files,open_comments&order=id${ids.length ? `&id=in.(${ids.join(',')})` : '&status=eq.open'}`)
			.then((r) => {
				rows = r.data; loaded = true;
				// picked reviews come in any status: start each in its own tab (approved, changes) instead of Pending
				if (ids.length) decided = Object.fromEntries(r.data.filter((x) => x.status !== 'open').map((x) => [x.id, x.status]));
			}).catch((e) => (error = e.message));
	});
	$effect(() => {
		const u = new URLSearchParams();
		if (repo) u.set('repo', repo);
		if (max !== 500) u.set('max', String(max));
		if (ids.length) u.set('ids', ids.join(','));
		const next = u.toString() ? `?${u}` : '';
		if (next !== location.search) replaceState(`/reviews/batch${next}`, {});
	});
	$effect(() => { head.title = repo ? `Batch review: ${repo === '*' ? 'all repos' : repo}` : 'Batch review'; });

	// picked reviews (?ids=) are shown whatever their size
	const small = $derived(ids.length ? rows : rows.filter((r) => r.adds + r.dels < max));
	const repos = $derived.by(() => {
		const m = new Map<string, Row[]>();
		// by repo_name (from the git remote), not repo (the submitting directory's name: a worktree such as 'wg-night' or
		// 'wt-batch' split one repo into many, guy 11-26)
		for (const r of small) m.set(r.repo_name, [...(m.get(r.repo_name) ?? []), r]);
		return [...m.entries()].map(([name, rs]) => ({ name, rs, adds: rs.reduce((s, r) => s + r.adds, 0), dels: rs.reduce((s, r) => s + r.dels, 0) }))
			.sort((a, b) => b.rs.length - a.rs.length || a.name.localeCompare(b.name));
	});
	// the batch is fixed once loaded: a review stays on screen after it is decided (its badge changes), so nothing jumps
	// repo '*' = every repo (guy 11-26: most repos have one open review at a time, so per-repo batches stay empty);
	// the repo is shown on each review
	const ALL = '*';
	// always chronological, oldest first (guy 12-15: "reviews in succession ... should be chronological"; review ids are given
	// in submission order, so a shared-code review comes before the apps rebuilt from it). Replaces 12-08's given-order rule.
	const batch = $derived((repo === ALL ? [...small] : small.filter((r) => r.repo_name === repo)).sort((a, b) => a.id - b.id));
	const repoLabel = $derived(repo === ALL ? 'all repos' : repo);
	let decided = $state<Record<number, string>>({});
	const views: Record<number, View> = {};
	const stillOpen = $derived(batch.filter((r) => (decided[r.id] ?? 'open') === 'open'));
	const stOf = (r: Row) => decided[r.id] ?? 'open';
	// All (guy 12-08): every review in batch order, decided ones stay in place, so ‹ › go back to change a verdict or note
	const tabs = [{ key: 'all', label: 'All' }, { key: 'open', label: 'Pending' }, { key: 'approved', label: 'Approved' }, { key: 'changes', label: 'Changes requested' }] as const;
	let tab = $state<string>('all');
	// merged / closed (an agent acted meanwhile) count as approved / changes for the tabs
	const tabOf = (st: string) => (st === 'merged' ? 'approved' : st === 'closed' ? 'changes' : st);
	const inTab = $derived(tab === 'all' ? batch : batch.filter((r) => tabOf(stOf(r)) === tab));
	const count = (k: string) => (k === 'all' ? batch.length : batch.filter((r) => tabOf(stOf(r)) === k).length);
	const isAdmin = $derived(!!session.current?.is_admin);

	// ONE REVIEW ON SCREEN (guy 12-02): the batch shows only the selected review; the chips and Alt+N / Alt+P move between
	// them. sel = the selected id; if it left the tab (decided), the review that took its place in line is shown.
	let sel = $state<number | null>(null);
	let selIdx = $state(0);
	const curId = $derived(inTab.find((r) => r.id === sel)?.id ?? inTab[Math.min(selIdx, inTab.length - 1)]?.id ?? null);
	function current(): number | null { return curId; }
	async function jump(id: number | undefined) {
		if (id === undefined) return;
		sel = id; selIdx = Math.max(0, inTab.findIndex((r) => r.id === id));
		await tick();
		window.scrollTo({ top: 0 });
	}
	// a decided review leaves Pending; the next one in line takes its place
	async function decideCurrent(d: 'approve' | 'changes') {
		const id = current(); if (id === null) return;
		const i = inTab.findIndex((r) => r.id === id);
		if (!(await views[id]?.decide(d))) return;
		if (tab === 'open') { sel = null; selIdx = i; await tick(); window.scrollTo({ top: 0 }); }
		// All: the decided review stays in its place; move on to the next still-open one after it (wrapping), if any
		else if (tab === 'all') {
			const nxt = [...inTab.slice(i + 1), ...inTab.slice(0, i)].find((r) => stOf(r) === 'open');
			if (nxt) jump(nxt.id);
		}
	}
	let all = $state<{ done: number; n: number; failed: number[] } | null>(null);
	async function approveAll() {
		const ids = stillOpen.map((r) => r.id);
		if (!ids.length || !confirm(`Approve all ${ids.length} open reviews of ${repoLabel}? Each agent gets its approval and merges.`)) return;
		all = { done: 0, n: ids.length, failed: [] };
		for (const id of ids) {
			try { await api('/rpc/review_decide', { body: { id, decision: 'approve', note: null } }); all.done++; decided = { ...decided, [id]: 'approved' }; }
			catch { all.failed.push(id); }
		}
	}

	// keys (capture phase, like the single review page): Alt+A approve and Alt+J request changes on the review at the top,
	// then on to the next open one; Alt+N / Alt+P next / previous review
	$effect(() => {
		const onKey = (e: KeyboardEvent) => {
			if (!e.altKey || e.ctrlKey || e.metaKey || !repo || !inTab.length) return;
			const k = e.code.startsWith('Key') ? e.code.slice(3).toLowerCase() : '';
			if (!['a', 'j', 'n', 'p'].includes(k)) return;
			e.preventDefault();
			if (k === 'a' && isAdmin) decideCurrent('approve');
			else if (k === 'j' && isAdmin) decideCurrent('changes');
			else {
				const id = current(); const i = inTab.findIndex((r) => r.id === id);
				jump(inTab[Math.max(0, Math.min(inTab.length - 1, i + (k === 'n' ? 1 : -1)))]?.id);
			}
		};
		window.addEventListener('keydown', onKey, true);
		return () => window.removeEventListener('keydown', onKey, true);
	});
	const label: Record<string, string> = { open: 'to review', approved: 'approved', changes: 'changes', merged: 'merged', closed: 'closed' };
</script>

<div class="bar">
	<label class="small">repo
		<select bind:value={repo}>
			<option value="">choose…</option>
			<option value="*">all repos ({small.length})</option>
			{#each repos as g}<option value={g.name}>{g.name} ({g.rs.length})</option>{/each}
			{#if repo && repo !== '*' && !repos.some((g) => g.name === repo)}<option value={repo}>{repo} (0)</option>{/if}
		</select>
	</label>
	<label class="small">under <input type="number" min="1" step="50" bind:value={max} class="num" /> lines (+ and −)</label>
</div>
{#if error}<p class="error">{error}</p>{/if}

{#if !repo}
	{#if loaded}
		<p class="muted small">Open reviews under {max} changed lines, by repo. Pick one to read them all on one screen.</p>
		<ul class="groups">
			{#if small.length > 1}<li><a href="/reviews/batch?repo=*{max !== 500 ? `&max=${max}` : ''}" onclick={(e) => { e.preventDefault(); repo = '*'; }}><b>all repos</b></a> · {small.length} reviews</li>{/if}
			{#each repos as g}
				<li><a href="/reviews/batch?repo={encodeURIComponent(g.name)}{max !== 500 ? `&max=${max}` : ''}" onclick={(e) => { e.preventDefault(); repo = g.name; }}>
					<span class="mono">{g.name}</span></a> · {g.rs.length} review{g.rs.length === 1 ? '' : 's'} ·
					<span class="plus">+{g.adds}</span> <span class="minus">−{g.dels}</span>
					<span class="muted">({g.rs.map((r) => r.agent).filter((a, i, xs) => xs.indexOf(a) === i).join(', ')})</span></li>
			{:else}<li class="muted">No open reviews under {max} lines.</li>{/each}
		</ul>
	{/if}
{:else}
	<div class="sticky panel">
		<span class="mono"><b>{repoLabel}</b></span>
		<span class="small">{batch.length} review{batch.length === 1 ? '' : 's'} · {stillOpen.length} still open ·
			<span class="plus">+{batch.reduce((s, r) => s + r.adds, 0)}</span> <span class="minus">−{batch.reduce((s, r) => s + r.dels, 0)}</span></span>
		<nav class="tabs" role="tablist" title="Keys: Alt+A approve · Alt+J request changes (the review at the top; in Pending it moves to its tab and the next comes up) · Alt+N / Alt+P next / previous">
			{#each tabs as t}
				<button role="tab" aria-selected={tab === t.key} class:on={tab === t.key} onclick={() => { tab = t.key; sel = null; selIdx = 0; window.scrollTo({ top: 0 }); }}>{t.label} ({count(t.key)})</button>
			{/each}
		</nav>
		<span class="pn"><button class="small" title="previous (Alt+P)" disabled={inTab.findIndex((x) => x.id === curId) <= 0} onclick={() => jump(inTab[inTab.findIndex((x) => x.id === curId) - 1]?.id)}>‹</button><span class="small">{inTab.findIndex((x) => x.id === curId) + 1}/{inTab.length}</span><button class="small" title="next (Alt+N)" disabled={inTab.findIndex((x) => x.id === curId) >= inTab.length - 1} onclick={() => jump(inTab[inTab.findIndex((x) => x.id === curId) + 1]?.id)}>›</button></span>
		<nav class="chips">
			{#each inTab as r (r.id)}
				<button class="chip s-{decided[r.id] ?? 'open'}" class:cur={r.id === curId} title="{r.agent}: {r.title} (+{r.adds} −{r.dels})" onclick={() => jump(r.id)}>!{r.id}</button>
			{/each}
		</nav>
		{#if isAdmin && stillOpen.length && (tab === 'open' || tab === 'all')}
			<button class="ok" onclick={approveAll} disabled={!!all && all.done + all.failed.length < all.n}>✓ Approve all {stillOpen.length}</button>
		{/if}
		{#if all}<span class="small">{all.done} of {all.n} approved{#if all.failed.length} · failed: {all.failed.map((x) => `!${x}`).join(', ')}{/if}</span>{/if}
	</div>
	{#if loaded && !batch.length}<p class="muted">No open reviews of {repoLabel} under {max} lines.</p>{/if}
	{#if loaded && batch.length && !inTab.length}<p class="muted">{tab === 'open' ? 'Nothing pending: all reviewed.' : 'None here yet.'}</p>{/if}
	{#each inTab.filter((x) => x.id === curId) as r (r.id)}
		<article class="rv" id="rv{r.id}">
			<div class="rvhead small"><span class="mono">!{r.id}</span> · {r.agent}{#if repo === '*'} · <span class="mono">{r.repo_name}</span>{/if} · <span class="badge s-{decided[r.id] ?? 'open'}">{label[decided[r.id] ?? 'open'] ?? decided[r.id]}</span></div>
			<ReviewView id={r.id} group bind:this={views[r.id]} ondecided={(id, s) => (decided = { ...decided, [id]: s })} />
		</article>
	{/each}
{/if}

<style>
	.small { font-size: 0.8rem; }
	.bar { display: flex; flex-wrap: wrap; gap: 0.5rem 1.2rem; align-items: center; margin: 0.2rem 0 0.4rem; }
	.bar select { width: auto; }
	input.num { width: 5.5rem; }
	.groups { line-height: 1.8; font-size: 0.9rem; }
	/* one row (guy 12-02): the review chips scroll sideways instead of taking a line of their own */
	.sticky { position: sticky; top: 0; z-index: 5; display: flex; flex-wrap: nowrap; gap: 0.4rem 0.9rem; align-items: center;
		padding: 0.45rem 0.7rem; background: var(--bg, #fff); }
	.tabs { display: inline-flex; }
	.tabs button { font-size: 0.8rem; padding: 0.2rem 0.65rem; border-radius: 0; }
	.tabs button:first-child { border-radius: 6px 0 0 6px; } .tabs button:last-child { border-radius: 0 6px 6px 0; }
	.tabs button.on { font-weight: 700; background: color-mix(in srgb, #0969da 14%, transparent); }
	.chips { display: flex; flex-wrap: nowrap; gap: 0.25rem; flex: 1 1 auto; min-width: 0; overflow-x: auto; scrollbar-width: thin; }
	.chip { flex: 0 0 auto; }
	.chip.cur { outline: 2px solid #0969da; font-weight: 700; }
	.pn { display: inline-flex; align-items: center; gap: 0.3rem; } .pn button { padding: 0.05rem 0.5rem; }
	.sticky > * { flex-shrink: 0; } .sticky > .chips { flex-shrink: 1; }
	.chip { font-size: 0.72rem; padding: 0.05rem 0.45rem; border-radius: 999px; border: 1px solid var(--line); font-family: var(--mono); }
	.rv { margin: 1.4rem 0 2rem; padding-top: 0.6rem; border-top: 3px solid var(--line); scroll-margin-top: 7.5rem; }
	.rvhead { margin-bottom: 0.2rem; }
	button.ok { background: #1a7f37; color: #fff; border-color: #1a7f37; }
	.plus { color: #1a7f37; } .minus { color: #cf222e; }
	.badge { padding: 0.05rem 0.45rem; border-radius: 999px; font-size: 0.72rem; border: 1px solid var(--line); }
	.s-open { background: #fff4d6; color: #7a5200; } .s-approved { background: #dafbe1; color: #1a7f37; }
	.s-changes { background: #ffebe9; color: #a40e26; } .s-merged { background: #ece4ff; color: #5a32a3; }
	@media (prefers-color-scheme: dark) {
		:global(:root:not([data-theme='light'])) .s-open { background: #3d2e00; color: #f5c542; }
	}
</style>
