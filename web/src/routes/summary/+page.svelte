<script lang="ts">
	// SUMMARY PAGE (guy 12-15, #872/1): a live summary of guy's long chat with board, shown next to the claude-ui dock.
	// Backend: one board doc per session, chat-summary-<YYYY-MM-DD>[-N] (versioned on every save; Markdown with one
	// ```mermaid topic graph). The newest session is live; older ones open read-only with ?s=<slug>. While guy writes from
	// this page, board updates the live doc after every decision or new fact; the page re-reads it every 10 s.
	// Versions (guy 12-15): ◀ ▶ step through the doc's saved versions (?v=N); what changed against the version before is
	// highlighted: changed graph nodes get a thick dashed border, changed lines of the text a yellow mark.
	import { api, ago } from '#lib/api.svelte.ts';
	import Md from '#lib/Md.svelte';
	import { every } from '#lib/poll.ts';
	import { page } from '$app/state';
	import { replaceState } from '$app/navigation';
	import { marked } from 'marked';

	type Sess = { slug: string; title: string; created_at: string; updated_at: string };
	type Ver = { version: number; body: string; at: string; by: string };
	let sessions = $state<Sess[]>([]);
	const loadSessions = () => api<Sess[]>('/docs?slug=like.chat-summary-*&select=slug,title,created_at,updated_at&order=created_at.desc')
		.then((r) => (sessions = r.data)).catch(() => {});
	let pickedSlug = $state(page.url.searchParams.get('s'));
	const SLUG = $derived(pickedSlug ?? sessions[0]?.slug ?? '');
	const live = $derived(!!sessions[0] && SLUG === sessions[0].slug);

	// every version of the session: the current doc plus doc_versions (older ones), oldest first
	let vers = $state<Ver[]>([]);
	let error = $state('');
	let pick = $state<number | null>(page.url.searchParams.get('v') ? Number(page.url.searchParams.get('v')) : null);
	let loadedFor = '';
	let curVersion = 0;
	async function load() {
		if (!SLUG) { await loadSessions(); return; }
		try {
			const head = await api<{ version: number }[]>(`/docs?slug=eq.${SLUG}&select=version`);
			const v = head.data[0]?.version;
			if (v == null) { error = 'no summary yet'; return; }
			if (loadedFor === SLUG && v === curVersion) return;
			const [cur, old] = await Promise.all([
				api<{ version: number; body: string; updated_at: string; updated_by: string }[]>(`/docs?slug=eq.${SLUG}&select=version,body,updated_at,updated_by`),
				api<{ version: number; body: string; saved_at: string; saved_by: string }[]>(`/doc_versions?slug=eq.${SLUG}&select=version,body,saved_at,saved_by&order=version`)
			]);
			const c = cur.data[0];
			vers = [...old.data.map((x) => ({ version: x.version, body: x.body, at: x.saved_at, by: x.saved_by })),
				{ version: c.version, body: c.body, at: c.updated_at, by: c.updated_by }];
			loadedFor = SLUG; curVersion = c.version; error = '';
		} catch (e) { error = (e as Error).message; }
	}
	$effect(() => { void SLUG; load(); });
	$effect(() => { loadSessions(); return every(10_000, () => { loadSessions(); load(); }); });

	const idx = $derived(pick == null ? vers.length - 1 : Math.max(0, vers.findIndex((x) => x.version === pick)));
	const shown = $derived(vers[idx]);
	const prev = $derived(idx > 0 ? vers[idx - 1] : null);
	const latest = $derived(idx === vers.length - 1);
	function go(i: number) {
		const v = vers[i]; if (!v) return;
		pick = i === vers.length - 1 ? null : v.version;
		const u = new URL(location.href);
		if (pick == null) u.searchParams.delete('v'); else u.searchParams.set('v', String(pick));
		replaceState(u.pathname + u.search, {});
	}

	const split = (b: string) => {
		const m = b.match(/```mermaid\s*\n([\s\S]*?)```/);
		return { graph: m?.[1] ?? '', text: m ? b.replace(m[0], '') : b };
	};
	const parts = $derived(split(shown?.body ?? ''));
	const before = $derived(split(prev?.body ?? ''));

	// graph: a node whose definition line is new or changed gets the 'changed' class
	const nodeDefs = (g: string) => {
		const m = new Map<string, string>();
		for (const line of g.split('\n')) {
			const x = line.trim().match(/^([A-Za-z][\w]*)\s*[\[\(\{]/);
			if (x && !/-->|---|==>/.test(line)) m.set(x[1], line.trim());
		}
		return m;
	};
	// layout switch (guy 12-15): vertical (TB, default) or horizontal (LR); horizontal kept in ?dir=h
	let vertical = $state(page.url.searchParams.get('dir') !== 'h');
	function setDir(v: boolean) {
		vertical = v;
		const u = new URL(location.href);
		if (v) u.searchParams.delete('dir'); else u.searchParams.set('dir', 'h');
		replaceState(u.pathname + u.search, {});
	}
	const directed = (g: string) => g.replace(/^(\s*(?:flowchart|graph))\s+(TB|TD|BT|LR|RL)\b/m, `$1 ${vertical ? 'TB' : 'LR'}`);
	const graphSrc = $derived.by(() => {
		if (!parts.graph) return '';
		if (!prev) return directed(parts.graph);
		const a = nodeDefs(before.graph), b = nodeDefs(parts.graph);
		const changed = [...b].filter(([id, line]) => a.get(id) !== line).map(([id]) => id);
		if (!changed.length) return directed(parts.graph);
		return directed(parts.graph).trimEnd() + `\n  classDef changed stroke-width:4px,stroke-dasharray:6 3\n  class ${changed.join(',')} changed\n`;
	});
	let box = $state<HTMLDivElement>();
	let graphError = $state('');
	let n = 0;
	$effect(() => {
		const src = graphSrc; const me = ++n;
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

	// text: lines new against the version before, as plain text, marked after the Markdown renders
	const plain = (line: string) => {
		const s = line.replace(/^\s*(#+|[-*]|\d+\.)\s+/, '');
		const d = document.createElement('div'); d.innerHTML = String(marked.parseInline(s));
		return (d.textContent ?? '').replace(/\s+/g, ' ').trim();
	};
	const changedLines = $derived.by(() => {
		if (!prev || typeof document === 'undefined') return new Set<string>();
		const old = new Set(before.text.split('\n').map((l) => l.trim()));
		return new Set(parts.text.split('\n').map((l) => l.trim()).filter((l) => l && !old.has(l)).map(plain).filter(Boolean));
	});
	let textBox = $state<HTMLDivElement>();
	$effect(() => {
		const el = textBox, ch = changedLines; void parts.text;
		if (!el) return;
		queueMicrotask(() => {
			for (const x of el.querySelectorAll('.changed')) x.classList.remove('changed');
			if (!ch.size) return;
			for (const x of el.querySelectorAll<HTMLElement>('li, p, h1, h2, h3')) {
				const t = (x.textContent ?? '').replace(/\s+/g, ' ').trim();
				if (ch.has(t)) x.classList.add('changed');
			}
		});
	});
</script>

<div class="head">
	<h1>Summary</h1>{#if !live && sessions.length}<span class="chip">past session</span> <a href="/summary" onclick={() => { pickedSlug = null; pick = null; }}>back to the live one</a>{/if}
	{#if shown}
		<span class="nav">
			<button onclick={() => go(0)} disabled={idx === 0} title="first version">⏮</button>
			<button onclick={() => go(idx - 1)} disabled={idx === 0} title="previous version">◀</button>
			<b>v{shown.version}</b> <span class="muted">of {vers.length}</span>
			<button onclick={() => go(idx + 1)} disabled={latest} title="next version">▶</button>
			<button onclick={() => go(vers.length - 1)} disabled={latest} title="latest version">⏭</button>
		</span>
		<span class="nav" title="graph layout">
			<button class:on={!vertical} onclick={() => setDir(false)}>⇆ horizontal</button>
			<button class:on={vertical} onclick={() => setDir(true)}>⇅ vertical</button>
		</span>
		<span class="muted small">{latest ? 'latest' : 'older version'} · saved {ago(shown.at)} by {shown.by} · <a href="/docs/{SLUG}">as a doc</a></span>
	{/if}
</div>
<p class="muted small">A live summary of the conversation with board: topics, what's decided, and what still needs you. board updates it
	after each decision or new fact while you write from this page. What changed in the version shown is marked: a dashed border in the
	graph, yellow in the text.</p>
{#if error}<p class="muted">{error}</p>{/if}
<div class="graph panel" bind:this={box}></div>
{#if graphError}<p class="error small">graph: {graphError}</p>{/if}
{#if shown}<div class="text panel" bind:this={textBox}><Md text={parts.text} /></div>{/if}
{#if sessions.length > 1}
	<h2>Past sessions</h2>
	<ul>{#each sessions.slice(1) as x (x.slug)}<li><a href="/summary?s={x.slug}" onclick={() => { pickedSlug = x.slug; pick = null; }}>{x.title || x.slug}</a>
		<span class="muted small">started {ago(x.created_at)}, last update {ago(x.updated_at)} · <a href="/docs/{x.slug}">doc</a></span></li>{/each}</ul>
{/if}

<style>
	.head { display: flex; gap: 1rem; align-items: baseline; flex-wrap: wrap; }
	.nav { display: inline-flex; gap: 0.3rem; align-items: baseline; }
	.nav button { padding: 0.1rem 0.45rem; }
	.nav button.on { font-weight: 600; outline: 2px solid currentColor; }
	.graph { overflow-x: auto; margin: 0.5rem 0; }
	.graph:empty { display: none; }
	.text { margin-top: 0.5rem; }
	.text :global(.changed) { background: #fff3a8; outline: 2px dashed #b80; outline-offset: 1px; }
</style>
