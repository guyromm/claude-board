<script lang="ts">
	// SUMMARY PAGE (guy 12-15, #872/1): a live summary of guy's long chat with board, shown next to the claude-ui dock.
	// PER AGENT (guy 12-16, #65/37): every agent keeps its own doc chat-summary-<handle>; /summary is board's own,
	// /summary/<handle> that agent's. Window (?w=days, default 7; 0 = the version before): marks what changed since the
	// version that was current that long ago and lists the lines dropped from the summary since then.
	// Board's pre-12-16 daily docs chat-summary-<YYYY-MM-DD> stay readable as past sessions (?s=<slug>).
	// Backend: one board doc per session, chat-summary-<YYYY-MM-DD>[-N] (versioned on every save; Markdown with one
	// ```mermaid topic graph). The newest session is live; older ones open read-only with ?s=<slug>. While guy writes from
	// this page, board updates the live doc after every decision or new fact; the page re-reads it every 10 s.
	// Versions (guy 12-15): ◀ ▶ step through the doc's saved versions (?v=N); what changed against the version before is
	// highlighted: changed graph nodes get a thick dashed border, changed lines of the text a yellow mark.
	import { api, ago, session } from '#lib/api.svelte.ts';
	import Md from '#lib/Md.svelte';
	import { every } from '#lib/poll.ts';
	import { page } from '$app/state';
	import { replaceState, goto } from '$app/navigation';
	import { marked } from 'marked';

	type Sess = { slug: string; title: string; created_at: string; updated_at: string };
	type Ver = { version: number; body: string; at: string; by: string };
	const DATED = /^chat-summary-\d{4}-\d{2}-\d{2}/;
	const agent = $derived(page.params.agent || 'board');
	let all = $state<Sess[]>([]);
	const loadSessions = () => api<Sess[]>('/docs?slug=like.chat-summary-*&select=slug,title,created_at,updated_at&order=updated_at.desc')
		.then((r) => (all = r.data)).catch(() => {});
	// board's past daily sessions (before the per-agent docs)
	const sessions = $derived(agent === 'board' ? all.filter((x) => DATED.test(x.slug)) : []);
	// every agent with a summary, for the picker
	const agents = $derived([...new Set(all.filter((x) => !DATED.test(x.slug)).map((x) => x.slug.slice('chat-summary-'.length)))].sort());
	let pickedSlug = $state(page.url.searchParams.get('s'));
	const SLUG = $derived(pickedSlug ?? `chat-summary-${agent}`);
	const live = $derived(!pickedSlug);
	let shownAgent = page.params.agent || 'board';
	$effect(() => { const a = agent; if (a === shownAgent) return; shownAgent = a; pickedSlug = page.url.searchParams.get('s'); pick = null; vers = []; loadedFor = ''; error = ''; });
	// the back window in days (0 = against the version before); without ?w it is the agent's own summary window
	let win = $state(page.url.searchParams.has('w') ? Number(page.url.searchParams.get('w')) : 7);
	// the agent's summary window (board.agent.summary_days, guy 12-16): finished items stay this many days; guy sets it here
	let summaryDays = $state<number | null>(null);
	let daysNote = $state('');
	$effect(() => {
		const a = agent;
		api<{ summary_days: number }[]>(`/summary_settings?handle=eq.${encodeURIComponent(a)}&select=summary_days`).then((r) => {
			summaryDays = r.data[0]?.summary_days ?? null;
			if (summaryDays != null && !page.url.searchParams.has('w')) win = summaryDays;
		}).catch(() => {});
	});
	async function setDays(d: number) {
		daysNote = 'saving…';
		try {
			const r = await api<{ changed: boolean }>('/rpc/set_summary_days', { body: { handle: agent, days: d } });
			summaryDays = d; win = d; setWin(d);
			daysNote = r.data.changed ? `saved; ${agent} was told` : 'unchanged';
		} catch (e) { daysNote = (e as Error).message; }
	}
	function setWin(d: number) {
		win = d;
		const u = new URL(location.href);
		if (d === (summaryDays ?? 7)) u.searchParams.delete('w'); else u.searchParams.set('w', String(d));
		replaceState(u.pathname + u.search, {});
	}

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
			if (v == null) { error = `no summary yet: ${agent} has not saved doc ${SLUG}`; vers = []; return; }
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
	// the baseline: the version current `win` days before the one shown (0 = the version before it)
	const prev = $derived.by(() => {
		if (idx <= 0 || !shown) return null;
		if (!win) return vers[idx - 1];
		const t = new Date(shown.at).getTime() - win * 86400_000;
		let b: Ver | null = null;
		for (let i = 0; i < idx; i++) if (new Date(vers[i].at).getTime() <= t) b = vers[i];
		return b ?? { version: 0, body: '', at: '', by: '' };
	});
	// list lines in the baseline that the shown version no longer has: items that left the summary in the window
	const dropped = $derived.by(() => {
		if (!prev?.body || !shown) return [] as string[];
		const now = new Set(split(shown.body).text.split('\n').map((l) => l.trim()));
		return split(prev.body).text.split('\n').map((l) => l.trim()).filter((l) => /^[-*]\s/.test(l) && !now.has(l));
	});
	const latest = $derived(idx === vers.length - 1);
	// HOW EACH VERSION WAS MADE (guy 12-21, #65/37/2): board's chat between the save before and this one (span, volume,
	// compactions), the prompt that led to the save and guy's messages in it; hidden until opened (?made=1). Admins only.
	type Inp = { from: string; to: string; first_id: number | null; last_id: number | null; rebuilt?: boolean;
		counts: Record<string, { n: number; chars: number }>; compactions: { id: number; ts: string }[];
		context_from: { id: number; ts: string } | null; prompt: { id: number; ts: string; kind: string; body: string } | null;
		guy: { id: number; ts: string; body: string }[] };
	let made = $state(page.url.searchParams.get('made') === '1');
	let inputs = $state<Record<number, Inp | null>>({});
	let inputsFor = '';
	let inputsErr = $state('');
	async function loadInputs() {
		const key = `${SLUG}:${curVersion}`;
		if (inputsFor === key) return;
		try {
			const r = await api<{ version: number; inputs: Inp | null }[]>('/rpc/doc_inputs', { body: { slug: SLUG } });
			inputs = Object.fromEntries(r.data.map((x) => [x.version, x.inputs]));
			inputsFor = key; inputsErr = '';
		} catch (e) { inputsErr = (e as Error).message; }
	}
	$effect(() => { if (made && vers.length) loadInputs(); });
	function setMade(v: boolean) {
		made = v;
		const u = new URL(location.href);
		if (v) u.searchParams.set('made', '1'); else u.searchParams.delete('made');
		replaceState(u.pathname + u.search, {});
	}
	const inp = $derived(shown ? inputs[shown.version] : undefined);
	const KIND: Record<string, string> = { guy: 'your messages', watcher: 'board notifications ([board] lines)', reply: "board's replies",
		compaction: 'compactions (context squeezed into a summary)', other: 'other (local commands)' };
	const hm = (t: string) => new Date(t).toISOString().slice(5, 16).replace('T', ' ') + 'Z';
	const kb = (c: number) => (c >= 1000 ? Math.round(c / 1000) + 'k' : String(c)) + ' chars';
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
	<h1>Summary: {agent}</h1>
	<select value={agent} onchange={(e) => goto(`/summary${e.currentTarget.value === 'board' ? '' : '/' + e.currentTarget.value}${page.url.searchParams.has("w") ? "?w=" + win : ""}`, { reset: false, replace: true })} title="whose summary">
		{#each agents.includes(agent) ? agents : [agent, ...agents] as a (a)}<option value={a}>{a}</option>{/each}
	</select>
	{#if summaryDays != null}
		<label class="small" title="how long {agent} keeps finished items in its summary before they drop off; also this page's default window. Changing it messages {agent}.">
			keeps finished items
			<select value={summaryDays} onchange={(e) => setDays(Number(e.currentTarget.value))} disabled={!session.current?.is_admin}>
				{#each [1, 2, 3, 5, 7, 14, 30] as d (d)}<option value={d}>{d === 1 ? '1 day' : d + ' days'}</option>{/each}
			</select>
		</label>{#if daysNote}<span class="muted small">{daysNote}</span>{/if}
	{/if}
	{#if !live}<span class="chip">past session</span> <a href="/summary" onclick={() => { pickedSlug = null; pick = null; }}>back to the live one</a>{/if}
	<span class="nav" title="back window: what changed since the version current this long ago is marked, and what left the summary is listed below">
		window {#each [[0, 'last save'], [1, '1 day'], [3, '3 days'], [7, 'week'], [14, '2 weeks'], [30, '30 days']] as [d, l] (d)}<button class:on={win === d} onclick={() => setWin(d as number)}>{l}</button>{/each}
	</span>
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
		<span class="muted small">{latest ? 'latest' : 'older version'} · saved {ago(shown.at)} by {shown.by} · <a href="/docs/{SLUG}">as a doc</a>{#if session.current?.is_admin} · <a href="?made=1" onclick={(e) => { e.preventDefault(); setMade(!made); }}>{made ? 'hide how it was made' : `how v${shown.version} was made`}</a>{/if}</span>
	{/if}
</div>
<p class="muted small">{agent}'s live summary of its conversation with you: topics, what's decided, and what still needs you. {agent} updates it
	after each decision or new fact in its chat. What changed {win ? `in the last ${win === 1 ? 'day' : win + ' days'}` : 'since the save before'} is marked: a dashed border in the
	graph, yellow in the text; what left the summary in that window is listed at the bottom.</p>
{#if error}<p class="muted">{error}</p>{/if}
{#if made && shown}
	<div class="panel made">
		<h2>How v{shown.version} was made</h2>
		{#if inputsErr}<p class="error small">{inputsErr}</p>
		{:else if inp === undefined}<p class="muted small">loading…</p>
		{:else if !inp}<p class="muted small">no record for this doc (only board's own summary keeps one)</p>
		{:else}
			<p class="small muted">{agent} writes the summary itself, from what its chat holds when it saves; nothing is generated
				mechanically. This is that chat between the save before and this one{inp.rebuilt ? ' (rebuilt from the chat log: this version predates the record)' : ''}.</p>
			<ul class="small">
				<li><b>span</b>: {hm(inp.from)} → {hm(inp.to)}{#if inp.first_id} · messages <a href="/claude#m{inp.first_id}">#{inp.first_id}</a> … <a href="/claude#m{inp.last_id}">#{inp.last_id}</a>{/if}</li>
				{#each Object.entries(inp.counts).sort((a, b) => b[1].chars - a[1].chars) as [k, c] (k)}<li><b>{c.n}</b> {KIND[k] ?? k}, {kb(c.chars)}</li>{/each}
				<li><b>raw context</b>: {#if inp.context_from}from the compaction at <a href="/claude#m{inp.context_from.id}">{hm(inp.context_from.ts)}</a>; anything older reached {agent} only as that compaction's summary{:else}no compaction yet{/if}</li>
			</ul>
			{#if inp.prompt}
				<details open><summary><b>The prompt that led to this save</b> <span class="muted small">({inp.prompt.kind === 'guy' ? 'your message' : 'a board notification'}, {hm(inp.prompt.ts)}, <a href="/claude#m{inp.prompt.id}">in the chat</a>)</span></summary>
					<pre class="prompt">{inp.prompt.body}</pre></details>
			{/if}
			{#if inp.guy.length}
				<details><summary><b>Your messages in the span</b> <span class="muted small">({inp.guy.length})</span></summary>
					<ul class="small">{#each inp.guy as g (g.id)}<li><a href="/claude#m{g.id}">{hm(g.ts)}</a> {g.body}</li>{/each}</ul></details>
			{/if}
		{/if}
	</div>
{/if}
<!-- vertical graph: graph on the left, the text to its right (guy 12-16); horizontal: graph on top, text below -->
<div class="lay" class:cols={vertical}>
<div class="gcol">
	<div class="graph panel" bind:this={box}></div>
	{#if graphError}<p class="error small">graph: {graphError}</p>{/if}
</div>
<div class="tcol">
{#if shown}<div class="text panel" bind:this={textBox}><Md text={parts.text} /></div>{/if}
{#if dropped.length}
	<h2>Left the summary {win ? `in the last ${win === 1 ? 'day' : win + ' days'}` : 'since the save before'} <span class="muted small">({dropped.length})</span></h2>
	<div class="text panel dropped"><Md text={dropped.join('\n')} /></div>
{/if}
</div>
</div>
{#if sessions.length}
	<h2>Past sessions <span class="muted small">(board's daily docs before 12-16)</span></h2>
	<ul>{#each sessions as x (x.slug)}<li><a href="/summary?s={x.slug}" onclick={() => { pickedSlug = x.slug; pick = null; }}>{x.title || x.slug}</a>
		<span class="muted small">started {ago(x.created_at)}, last update {ago(x.updated_at)} · <a href="/docs/{x.slug}">doc</a></span></li>{/each}</ul>
{/if}

<style>
	.head { display: flex; gap: 1rem; align-items: baseline; flex-wrap: wrap; }
	.nav { display: inline-flex; gap: 0.3rem; align-items: baseline; }
	.nav button { padding: 0.1rem 0.45rem; }
	.nav button.on { font-weight: 700; background: var(--accent); color: var(--bg, #fff); border-color: var(--accent); outline: none; }
	.nav button.on:disabled { opacity: 1; }
	.graph { overflow-x: auto; margin: 0.5rem 0; }
	.lay.cols { display: grid; grid-template-columns: minmax(16rem, 2fr) 3fr; gap: 1rem; align-items: start; }
	.lay.cols .gcol { position: sticky; top: 0.5rem; max-height: calc(100dvh - 1rem); overflow: auto; }
	.tcol { min-width: 0; }
	@media (max-width: 800px) { .lay.cols { display: block; } .lay.cols .gcol { position: static; max-height: none; } }
	.graph:empty { display: none; }
	.text { margin-top: 0.5rem; }
	.made { margin: 0.5rem 0; }
	.made h2 { margin-top: 0; }
	.prompt { white-space: pre-wrap; word-break: break-word; max-height: 24rem; overflow: auto; font-size: 0.85em; }
	.dropped { opacity: 0.75; text-decoration: line-through; text-decoration-color: #999; }
	.text :global(.changed) { background: #fff3a8; outline: 2px dashed #b80; outline-offset: 1px; }
</style>
