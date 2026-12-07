<script lang="ts">
	// Review graph (guy 12-07): the reviews shown on /reviews as a mermaid flowchart. Boxes = tasks (nested under
	// their nearest parent task that also has reviews), nodes = reviews (any repo), arrows = "builds on" (!N named in
	// a review's text: depends_on). A review that depends on one outside the current filter gets a dashed stub node.
	// Click a node -> the review, a box title -> the task. securityLevel strict: no HTML from agents' titles runs;
	// clicks are wired here after rendering instead of mermaid's `click` directive.
	import { api } from '#lib/api.svelte.ts';
	import { goto } from '$app/navigation';
	import { reviewGraph, primary, type GR } from '#lib/reviewGraph.ts';

	let { rows }: { rows: GR[] } = $props();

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

	let singles = $state(false);
	const g = $derived(reviewGraph(rows, titles, singles));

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
			for (const g of box!.querySelectorAll<SVGGElement>('g.node')) {
				const m = g.id.match(/(?:^|-)r(\d+)(?:-|$)/);
				if (!m) continue;
				g.style.cursor = 'pointer';
				g.addEventListener('click', () => goto(`/reviews/${m[1]}`));
			}
			for (const g of box!.querySelectorAll<SVGGElement>('g.cluster')) {
				const m = g.id.match(/(?:^|-)t_([\d_]+)(?:-|$)/);
				const label = g.querySelector<SVGGElement>('.cluster-label');
				if (!m || !label) continue;
				label.style.cursor = 'pointer';
				label.addEventListener('click', () => goto(`/tasks/${m[1].replaceAll('_', '/')}`));
			}
		})().catch((e) => { if (me === n) error = String(e?.message ?? e); }).finally(() => { if (me === n) busy = false; });
	});
</script>

<p class="muted small">Boxes are tasks: the first task a review names (the #119/N code-review subtasks only when it names no other), nested under a parent task that also has reviews. Arrows point from a review to the ones that
	build on it, dashed stubs are reviews outside the current filter, a thick dashed border means not live yet.
	Click a review to open it, a box title to open the task.</p>
<p class="small"><label><input type="checkbox" bind:checked={singles} /> show single reviews</label>
	{#if !singles && g.hidden}<span class="muted">({g.hidden} with no arrow and alone in their task are hidden; they are in the table)</span>{/if}</p>
{#if error}<p class="error">Graph failed: {error}</p>{/if}
{#if busy}<p class="muted small">Drawing…</p>{/if}
<div class="graph panel" bind:this={box}></div>

<style>
	.graph { overflow: auto; padding: 0.5rem; max-height: 80vh; background: #fff; }
	.small { font-size: 0.8rem; }
</style>
