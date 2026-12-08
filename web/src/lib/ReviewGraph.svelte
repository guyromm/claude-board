<script lang="ts">
	// Review graph (guy 12-07): the reviews shown on /reviews as a mermaid flowchart. Boxes = tasks (nested under
	// their nearest parent task that also has reviews), nodes = reviews (any repo), arrows = "builds on" (!N named in
	// a review's text: depends_on). A review that depends on one outside the current filter gets a dashed stub node.
	// Click a review to select it, a box title to select the whole box; "show in table" hands the ids back to the
	// page, which shows only those in the table (guy 12-07). securityLevel strict: no HTML from agents' titles runs;
	// clicks are wired here after rendering instead of mermaid's `click` directive.
	import { api } from '#lib/api.svelte.ts';
	import { reviewGraph, primary, type GR } from '#lib/reviewGraph.ts';

	let { rows, onshow }: { rows: GR[]; onshow: (ids: number[]) => void } = $props();
	let picked = $state<number[]>([]);
	const toggle = (ids: number[]) => {
		const all = ids.every((i) => picked.includes(i));
		picked = all ? picked.filter((i) => !ids.includes(i)) : [...new Set([...picked, ...ids])];
	};
	let nodes = new Map<number, SVGGElement>();
	// hover text (guy 12-07): the full title, which the boxes cut short. An SVG <title> is the native tooltip.
	function tip(el: Element, text: string) {
		const t = document.createElementNS('http://www.w3.org/2000/svg', 'title');
		t.textContent = text;
		el.prepend(t);
		// htmlLabels put the text in a foreignObject (HTML), where the SVG <title> may not show: title= there too
		for (const d of el.querySelectorAll('foreignObject > div')) (d as HTMLElement).title = text;
	}
	// mark the selected nodes in the SVG (re-run on every selection change and after each redraw)
	let drawn = $state(0);
	$effect(() => {
		void drawn;
		for (const [id, el] of nodes) el.classList.toggle('picked', picked.includes(id));
	});

	let box = $state<HTMLDivElement>();
	let error = $state('');
	let busy = $state(true);
	let titles = $state<Record<string, string>>({});

	// task titles for the box headers (one request for every path on screen)
	$effect(() => {
		const paths = [...new Set(rows.map(primary).filter((p): p is string => !!p))].filter((p) => !(p in titles));
		if (!paths.length) return;
		const list = paths.map((p) => `"${p}"`).join(',');
		api<{ path: string; title: string }[]>(`/tasks?select=path,title&path=in.(${encodeURIComponent(list)})`)
			.then((r) => { const t = { ...titles }; for (const x of r.data) t[x.path] = x.title; for (const p of paths) t[p] ??= ''; titles = t; })
			.catch(() => { const t = { ...titles }; for (const p of paths) t[p] = ''; titles = t; });
	});

	// board's pre-reviews, shown on each review node and box title (guy 12-08)
	let pre = $state<Record<number, { verdict: string; stale: boolean }>>({});
	$effect(() => {
		api<{ review_id: number; verdict: string; stale: boolean }[]>('/review_prereviews?select=review_id,verdict,stale')
			.then((r) => (pre = Object.fromEntries(r.data.map((x) => [x.review_id, { verdict: x.verdict, stale: x.stale }])))).catch(() => {});
	});
	let singles = $state(false);
	const g = $derived(reviewGraph(rows, titles, singles, pre));

	let n = 0;
	$effect(() => {
		const src = g.code;
		const me = ++n;
		busy = true; error = '';
		(async () => {
			const mermaid = (await import('mermaid')).default;
			mermaid.initialize({ startOnLoad: false, securityLevel: 'strict', maxTextSize: 500000, maxEdges: 5000,
				flowchart: { useMaxWidth: false, htmlLabels: true, nodeSpacing: 18, rankSpacing: 40 } });
			const { svg } = await mermaid.render(`review-graph-${me}`, src);
			if (me !== n) return; // a newer filter won
			if (!box) return;
			box.innerHTML = svg;
			nodes = new Map();
			for (const el of box!.querySelectorAll<SVGGElement>('g.node')) {
				const m = el.id.match(/(?:^|-)r(\d+)(?:-|$)/);
				if (!m) continue;
				const id = Number(m[1]);
				nodes.set(id, el);
				const r = rows.find((x) => x.id === id);
				tip(el, r ? `!${r.id} ${r.repo_name} (${r.status}${r.deploy_state === 'pending' ? ', not live yet' : ''})\n${r.title}`
					+ (r.task_paths.length ? `\ntasks: ${r.task_paths.map((t) => '#' + t).join(', ')}` : '') : `!${id} (outside the filter)`);
				el.style.cursor = 'pointer';
				el.addEventListener('click', () => toggle([id]));
			}
			for (const el of box!.querySelectorAll<SVGGElement>('g.cluster')) {
				const m = el.id.match(/(?:^|-)(t_[\d_]+|t_none)(?:-|$)/);
				const label = el.querySelector<SVGGElement>('.cluster-label');
				if (!m || !label) continue;
				const ids = g.boxes[m[1]] ?? [];
				const path = m[1] === 't_none' ? null : m[1].slice(2).replaceAll('_', '/');
				tip(label, path ? `#${path}${titles[path] ? ' · ' + titles[path] : ''}\n${ids.length} review${ids.length === 1 ? '' : 's'}: click to select them all` : 'reviews that name no task');
				label.style.cursor = 'pointer';
				label.addEventListener('click', () => toggle(ids));
			}
			drawn++;
		})().catch((e) => { if (me === n) error = String(e?.message ?? e); }).finally(() => { if (me === n) busy = false; });
	});
</script>

<p class="muted small">Boxes are tasks: the first task a review names (the #119/N code-review subtasks only when it names no other), nested under a parent task that also has reviews. Arrows point from a review to the ones that
	build on it, dashed stubs are reviews outside the current filter, a thick dashed border means not live yet.
	Click reviews to select them (a box title selects the whole box), then show them in the table or
	<b>review them in succession</b>: each review there opens with board's pre-review above its description.
	A box title says whether its open reviews are pre-reviewed (✓), out of date (⟳) or not yet (○).</p>
<div class="pick small">
	{#if picked.length}
		<b>{picked.length} selected</b>
		<!-- a real link (guy 12-07): Ctrl/Cmd/Shift/middle click open it in a new tab; a plain click switches in place -->
		<a class="btn" href="/reviews?ids={[...picked].sort((a, b) => a - b).join(',')}"
			onclick={(e) => { if (e.button !== 0 || e.ctrlKey || e.metaKey || e.shiftKey || e.altKey) return; e.preventDefault(); onshow(picked); }}>Show in table</a>
		<!-- straight to the batch reviewer from the graph (guy 12-08) -->
		<a class="btn" href="/reviews/batch?repo=*&ids={[...picked].sort((a, b) => a - b).join(',')}">Review {picked.length} in succession</a>
		<button class="plain" onclick={() => (picked = [])}>Clear</button>
		<span class="muted mono">{picked.map((i) => '!' + i).join(' ')}</span>
	{:else}<span class="muted">Nothing selected yet.</span>{/if}
</div>
<p class="small"><label><input type="checkbox" bind:checked={singles} /> show single reviews</label>
	{#if !singles && g.hidden}<span class="muted">({g.hidden} with no arrow and alone in their task are hidden; they are in the table)</span>{/if}</p>
{#if error}<p class="error">Graph failed: {error}</p>{/if}
{#if busy}<p class="muted small">Drawing…</p>{/if}
<div class="graph panel" bind:this={box}></div>

<style>
	.pick { position: sticky; top: 0; z-index: 2; display: flex; flex-wrap: wrap; gap: 0.3rem 0.6rem; align-items: center;
		padding: 0.3rem 0.5rem; margin: 0.3rem 0; background: var(--bg, #fff); border: 1px solid var(--line); border-radius: 6px; }
	.pick .btn { padding: 0.15rem 0.6rem; border: 1px solid var(--line); border-radius: 6px; text-decoration: none; background: color-mix(in srgb, #0969da 12%, transparent); }
	.pick .plain { background: none; border: none; text-decoration: underline; cursor: pointer; }
	.graph :global(g.node.picked rect), .graph :global(g.node.picked polygon) { stroke: #0969da !important; stroke-width: 4px !important; stroke-dasharray: none !important; }
	.graph :global(.rp) { font-size: 1.15em; font-weight: 700; letter-spacing: 0.01em; }
	.graph :global(.pv) { font-size: 0.85em; padding: 0 0.3em; border-radius: 4px; }
	.graph :global(.pv-approve) { background: #dafbe1; color: #1a7f37; } .graph :global(.pv-changes) { background: #fff4d6; color: #7a5200; }
	.graph :global(.pv-reject) { background: #ffebe9; color: #a40e26; } .graph :global(.pv-wait), .graph :global(.pv-none) { background: #eaeef2; color: #57606a; }
	.graph { overflow: auto; padding: 0.5rem; max-height: 80vh; background: #fff; }
	.small { font-size: 0.8rem; }
</style>
