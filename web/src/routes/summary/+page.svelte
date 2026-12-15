<script lang="ts">
	// SUMMARY PAGE (guy 12-15): a live summary of guy's long chat with board, shown next to the claude-ui dock. Backend:
	// the board doc 'chat-summary' (versioned on every save; Markdown with one ```mermaid topic graph). While guy writes
	// from this page, board updates the doc after every substantial decision or new fact. The page re-reads it every 10 s.
	import { api, ago } from '#lib/api.svelte.ts';
	import Md from '#lib/Md.svelte';
	import { every } from '#lib/poll.ts';

	const SLUG = 'chat-summary';
	type Doc = { slug: string; title: string; body: string; version: number; updated_by: string; updated_at: string };
	let doc = $state<Doc | null>(null);
	let error = $state('');
	let box = $state<HTMLDivElement>();
	let graphError = $state('');
	const load = () => api<Doc[]>(`/docs?slug=eq.${SLUG}&select=version`).then((r) => {
		const v = r.data[0]?.version;
		if (v == null) { error = 'no summary yet'; return; }
		if (doc && doc.version === v) return;
		return api<Doc[]>(`/docs?slug=eq.${SLUG}`).then((d) => { doc = d.data[0] ?? null; error = ''; });
	}).catch((e) => (error = e.message));
	$effect(() => { load(); return every(10_000, load); });

	// the first ```mermaid block is the topic graph; the rest is the Markdown text
	const parts = $derived.by(() => {
		const b = doc?.body ?? '';
		const m = b.match(/```mermaid\s*\n([\s\S]*?)```/);
		return { graph: m?.[1] ?? '', text: m ? b.replace(m[0], '') : b };
	});
	let n = 0;
	$effect(() => {
		const src = parts.graph; const me = ++n;
		if (!src) { if (box) box.innerHTML = ''; return; }
		(async () => {
			try {
				const mermaid = (await import('mermaid')).default;
				mermaid.initialize({ startOnLoad: false, securityLevel: 'strict', flowchart: { useMaxWidth: true, htmlLabels: true } });
				const { svg } = await mermaid.render(`chat-summary-${me}`, src);
				if (me === n && box) { box.innerHTML = svg; graphError = ''; }
			} catch (e) { graphError = (e as Error).message; }
		})();
	});
</script>

<div class="head">
	<h1>Summary</h1>
	{#if doc}<span class="muted small">v{doc.version} · updated {ago(doc.updated_at)} by {doc.updated_by} ·
		<a href="/docs/{SLUG}">as a doc (versions)</a></span>{/if}
</div>
<p class="muted small">A live summary of the conversation with board: topics, what's decided, and what still needs you. board updates it
	after each decision or new fact while you write from this page.</p>
{#if error}<p class="muted">{error}</p>{/if}
<div class="graph panel" bind:this={box}></div>
{#if graphError}<p class="error small">graph: {graphError}</p>{/if}
{#if doc}<div class="text panel"><Md text={parts.text} /></div>{/if}

<style>
	.head { display: flex; gap: 1rem; align-items: baseline; flex-wrap: wrap; }
	.graph { overflow-x: auto; margin: 0.5rem 0; }
	.graph:empty { display: none; }
	.text { margin-top: 0.5rem; }
</style>
