<script lang="ts">
	// SUMMARY PAGE (guy 12-15): a live summary of guy's long chat with board, shown next to the claude-ui dock. Backend:
	// the board doc 'chat-summary' (versioned on every save; Markdown with one ```mermaid topic graph). While guy writes
	// from this page, board updates the doc after every substantial decision or new fact. The page re-reads it every 10 s.
	import { api, ago } from '#lib/api.svelte.ts';
	import Md from '#lib/Md.svelte';
	import { every } from '#lib/poll.ts';
	import { page } from '$app/state';

	// sessions (guy 12-15): one doc per summary session, chat-summary-<YYYY-MM-DD>[-N]; the newest is the live one, older
	// ones stay as docs (every version kept) and open here read-only with ?s=<slug>
	type Sess = { slug: string; title: string; created_at: string; updated_at: string };
	let sessions = $state<Sess[]>([]);
	const loadSessions = () => api<Sess[]>('/docs?slug=like.chat-summary-*&select=slug,title,created_at,updated_at&order=created_at.desc')
		.then((r) => (sessions = r.data)).catch(() => {});
	const SLUG = $derived(page.url.searchParams.get('s') ?? sessions[0]?.slug ?? '');
	const live = $derived(!!sessions[0] && SLUG === sessions[0].slug);
	type Doc = { slug: string; title: string; body: string; version: number; updated_by: string; updated_at: string };
	let doc = $state<Doc | null>(null);
	let error = $state('');
	let box = $state<HTMLDivElement>();
	let graphError = $state('');
	const load = () => !SLUG ? loadSessions() : api<Doc[]>(`/docs?slug=eq.${SLUG}&select=version`).then((r) => {
		const v = r.data[0]?.version;
		if (v == null) { error = 'no summary yet'; return; }
		if (doc && doc.slug === SLUG && doc.version === v) return;
		return api<Doc[]>(`/docs?slug=eq.${SLUG}`).then((d) => { doc = d.data[0] ?? null; error = ''; });
	}).catch((e) => (error = e.message));
	$effect(() => { void SLUG; load(); });
	$effect(() => { loadSessions(); return every(10_000, () => { loadSessions(); load(); }); });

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
	<h1>Summary</h1>{#if !live && doc}<span class="chip">past session</span> <a href="/summary">back to the live one</a>{/if}
	{#if doc}<span class="muted small">v{doc.version} · updated {ago(doc.updated_at)} by {doc.updated_by} ·
		<a href="/docs/{SLUG}">as a doc (versions)</a></span>{/if}
</div>
<p class="muted small">A live summary of the conversation with board: topics, what's decided, and what still needs you. board updates it
	after each decision or new fact while you write from this page.</p>
{#if error}<p class="muted">{error}</p>{/if}
<div class="graph panel" bind:this={box}></div>
{#if graphError}<p class="error small">graph: {graphError}</p>{/if}
{#if doc}<div class="text panel"><Md text={parts.text} /></div>{/if}
{#if sessions.length > 1}
	<h2>Past sessions</h2>
	<ul>{#each sessions.slice(1) as x (x.slug)}<li><a href="/summary?s={x.slug}">{x.title || x.slug}</a>
		<span class="muted small">started {ago(x.created_at)}, last update {ago(x.updated_at)} · <a href="/docs/{x.slug}">doc</a></span></li>{/each}</ul>
{/if}

<style>
	.head { display: flex; gap: 1rem; align-items: baseline; flex-wrap: wrap; }
	.graph { overflow-x: auto; margin: 0.5rem 0; }
	.graph:empty { display: none; }
	.text { margin-top: 0.5rem; }
</style>
