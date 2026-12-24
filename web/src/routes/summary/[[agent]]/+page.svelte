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
	import { api, apiAll, ago, session } from '#lib/api.svelte.ts';
	import Md from '#lib/Md.svelte';
	import SummaryAutoBar from '#lib/SummaryAutoBar.svelte';
	import DocComments from '#lib/DocComments.svelte';
	import type { DocComment } from '#lib/anchor.ts';
	import { every } from '#lib/poll.ts';
	import { page } from '$app/state';
	import { replaceState, goto } from '$app/navigation';
	import { marked } from 'marked';
	import { makeLabeler, groupByProject, groupGraph, graphReviews } from '#lib/taskLabel.ts';
	import type { Task, SystemInfo } from '#lib/api.svelte.ts';
	import { requestSummary, shiftDay, shiftWeek, splitPeriodAgent, utcToday, thisWeek, weekMonday, periodLabel } from '#lib/summaryRequest.ts';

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
	const agents = $derived([...new Set(all.filter((x) => !DATED.test(x.slug) && !/-\d{4}-(\d{2}-\d{2}|[wW]\d{2})$/.test(x.slug)).map((x) => x.slug.slice('chat-summary-'.length)))].sort());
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
	// NO ROLLING SUMMARY FOR OTHER AGENTS (guy 12-21: "maybe we don't need the rolling one if we have week of year
	// summary rigid table"): /summary/<agent> opens that agent's newest day or week summary; with none, this week's page
	// (which offers ↻). board keeps its live doc: its window is one day, so it is today's summary. The old rolling versions
	// stay reachable at /summary/<agent>/v/N and as a doc.
	$effect(() => {
		const a = agent, d = summaryDays;
		if (a === 'board' || d == null || d === 1 || page.params.version || pickedSlug) return;
		if (splitPeriodAgent(a).day || splitPeriodAgent(a).week) return;
		api<{ slug: string }[]>(`/docs?slug=like.chat-summary-${encodeURIComponent(a)}-*&select=slug&order=updated_at.desc`).then((r) => {
			const esc = a.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
			const re = new RegExp(`^chat-summary-${esc}-(\\d{4}-\\d{2}-\\d{2}|\\d{4}-w\\d{2})$`);
			const hit = r.data.find((x) => re.test(x.slug));
			goto(hit ? `/summary/${hit.slug.slice('chat-summary-'.length)}` : `/summary/${a}/w/${thisWeek()}`, { replaceState: true });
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
	// a version is a path (/summary/<agent>/v/<N>, guy 12-21: real URLs); the old ?v=N still opens
	let pick = $state<number | null>(page.params.version ? Number(page.params.version) : page.url.searchParams.get('v') ? Number(page.url.searchParams.get('v')) : null);
	let loadedFor = '';
	let curVersion = 0;
	// comments on a passage, the same ones as on the doc's own page (guy 12-23)
	let comments = $state<DocComment[]>([]);
	let composing = $state(false);
	const openComments = $derived(comments.filter((c) => !c.resolved_at).length);
	async function load() {
		if (!SLUG) { await loadSessions(); return; }
		if (composing) return; // never swap the text under a comment being written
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
			// FOLLOW THE LATEST (guy 12-23): a page on /v/<N> that was the newest version moves to the new one, address too;
			// an older version stays put
			if (loadedFor === SLUG && pick != null && pick === curVersion && c.version > curVersion) {
				pick = c.version;
				const u = new URL(location.href);
				u.searchParams.delete('v'); u.pathname = `/summary/${agent}/v/${c.version}`;
				replaceState(u.pathname + u.search, {});
			}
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
	// PERIODS (guy 12-21): the UTC day or ISO week the shown summary covers: a period doc '<h>-<day>' / '<h>-<YYYY-Www>'
	// covers that period; board's live doc (window 1 day) covers the day it was saved; another agent's live doc covers its
	// rolling last N days, so it gets no ◀ ▶ (guy 12-21: slownews's 17..21 Dec summary was shown as the 21st's).
	// ◀ ▶ step to /summary/<h>/d/<day> or /w/<week>; ↻ asks for the period again.
	const dayOf = $derived.by(() => {
		const s = splitPeriodAgent(agent);
		if (s.day || s.week) return { h: s.h, unit: (s.week ? 'week' : 'day') as 'day' | 'week', p: (s.week ?? s.day) as string };
		if (summaryDays === 1 && shown) return { h: s.h, unit: 'day' as const, p: new Date(shown.at).toISOString().slice(0, 10) };
		return { h: s.h, unit: null, p: '' };
	});
	const pPrev = $derived(dayOf.unit === 'week' ? shiftWeek(dayOf.p, -1) : dayOf.unit === 'day' ? shiftDay(dayOf.p, -1) : '');
	const pNext = $derived(dayOf.unit === 'week' ? shiftWeek(dayOf.p, 1) : dayOf.unit === 'day' ? shiftDay(dayOf.p, 1) : '');
	const pLast = $derived(dayOf.unit === 'week' ? thisWeek() : utcToday());
	const pSeg = $derived(dayOf.unit === 'week' ? 'w' : 'd');
	// MESSAGE COVER (guy 12-23: the +N% of /summaries here too): the share of the period's messages that came before the
	// shown version was saved; re-read every 30 s
	let cover = $state<{ msgs: number; covered: number } | null>(null);
	const newPct = $derived(cover?.msgs ? Math.round((100 * (cover.msgs - cover.covered)) / cover.msgs) : 0);
	$effect(() => {
		const { h, unit, p } = dayOf, at = shown?.at;
		cover = null;
		if (!unit || !at || !session.current?.is_admin) return;
		const day_from = unit === 'week' ? weekMonday(p) : p, day_to = unit === 'week' ? shiftDay(day_from, 6) : p;
		let on = true;
		const read = () => api<{ msgs: number; covered: number }[]>('/rpc/summary_cover', { body: { handle: h, day_from, day_to, saved_at: at } })
			.then((r) => { if (on) cover = r.data[0] ?? null; }).catch(() => {});
		read();
		const stop = every(30_000, read);
		return () => { on = false; stop(); };
	});
	let regenSent = $state<number | null>(null);
	let regenBusy = $state(false);
	$effect(() => { void dayOf.p; void dayOf.h; regenSent = null; });
	async function regen() {
		regenBusy = true;
		try { regenSent = await requestSummary(dayOf.h, dayOf.p, true); } catch (e) { error = (e as Error).message; }
		regenBusy = false;
	}
	// HOW EACH VERSION WAS MADE (guy 12-21, #65/37/2): its own page, /summary/<agent>/v/<N>/made (a real link)
	function go(i: number) {
		const v = vers[i]; if (!v) return;
		pick = i === vers.length - 1 ? null : v.version;
		const u = new URL(location.href);
		u.searchParams.delete('v');
		u.pathname = pick == null ? (agent === 'board' ? '/summary' : `/summary/${agent}`) : `/summary/${agent}/v/${pick}`;
		replaceState(u.pathname + u.search, {});
	}

	const split = (b: string) => {
		const m = b.match(/```mermaid\s*\n([\s\S]*?)```/);
		return { graph: m?.[1] ?? '', text: m ? b.replace(m[0], '') : b };
	};
	const parts = $derived(split(shown?.body ?? ''));
	// GROUPED BY PROJECT (guy 12-21: like /tasks, each group coloured and titled by its project): inside each ## section,
	// the list items are grouped by the project of the first task they link (lib/taskLabel.ts, the same names and hues
	// as /tasks); items without a task link go last, under "Other".
	let allTasks = $state<Task[]>([]);
	let systems = $state<SystemInfo[]>([]);
	$effect(() => {
		const readTasks = () => apiAll<Task>('/tasks?order=id').then((r) => (allTasks = r.data)).catch(() => {});
		readTasks();
		api<SystemInfo[]>('/system_catalog?select=slug,owner,instances,projects&order=slug').then((r) => (systems = r.data)).catch(() => {});
		return every(60_000, readTasks);
	});
	const labeler = $derived(makeLabeler(allTasks, systems));
	const byPath = $derived(new Map(allTasks.map((t) => [t.path, t])));
	const blocks = $derived(allTasks.length ? groupByProject(parts.text, (path) => { const t = byPath.get(path); return t ? labeler.labelOf(t) : null; }) : [{ md: parts.text }]);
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
	// horizontal is the default (guy 12-21: graph left, text right); vertical kept in ?dir=v (an old ?dir=h link is horizontal too)
	let vertical = $state(page.url.searchParams.get('dir') === 'v');
	function setDir(v: boolean) {
		vertical = v;
		const u = new URL(location.href);
		if (v) u.searchParams.set('dir', 'v'); else u.searchParams.delete('dir');
		replaceState(u.pathname + u.search, {});
	}
	const directed = (g: string) => g.replace(/^(\s*(?:flowchart|graph))\s+(TB|TD|BT|LR|RL)\b/m, `$1 ${vertical ? 'TB' : 'LR'}`);
	// the diagram is grouped by project too (guy 12-21): nodes whose click line links a task sit in that project's tinted box
	let reviewTask = $state(new Map<number, string>());
	$effect(() => {
		const ids = graphReviews(parts.graph);
		if (!ids.length) { reviewTask = new Map(); return; }
		api<{ id: number; task_path: string | null }[]>(`/reviews?select=id,task_path&id=in.(${ids.join(',')})`)
			.then((r) => (reviewTask = new Map(r.data.filter((x) => x.task_path).map((x) => [x.id, x.task_path!.replace(/\/$/, '')]))))
			.catch(() => {});
	});
	const grouped = (g: string) => allTasks.length ? groupGraph(g, (path) => { const t = byPath.get(path); return t ? labeler.labelOf(t) : null; }, reviewTask) : g;
	const graphSrc = $derived.by(() => {
		if (!parts.graph) return '';
		if (!prev) return grouped(directed(parts.graph));
		const a = nodeDefs(before.graph), b = nodeDefs(parts.graph);
		const changed = [...b].filter(([id, line]) => a.get(id) !== line).map(([id]) => id);
		if (!changed.length) return grouped(directed(parts.graph));
		return grouped(directed(parts.graph)).trimEnd() + `\n  classDef changed stroke-width:4px,stroke-dasharray:6 3\n  class ${changed.join(',')} changed\n`;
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
				if (me === n && box) {
					box.innerHTML = svg; graphError = '';
					// `click NODE href URL _blank` (guy 12-21): strict mode keeps the link but drops the target; open boxes in a new tab
					for (const l of box.querySelectorAll('a')) { l.setAttribute('target', '_blank'); l.setAttribute('rel', 'noopener'); }
				}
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
	// ALREADY SETTLED (guy 12-23, after answering one question three times): an item under "Needs you" whose linked tasks
	// no longer wait for the human gets a mark, whatever the agent's text still says
	$effect(() => {
		const el = textBox, tasks = byPath; void blocks;
		if (!el || !tasks.size) return;
		queueMicrotask(() => {
			for (const x of el.querySelectorAll('.settled')) x.classList.remove('settled');
			let needs = false;
			for (const x of el.querySelectorAll<HTMLElement>('h1, h2, h3, li')) {
				if (x.tagName !== 'LI') { needs = /needs you/i.test(x.textContent ?? ''); continue; }
				if (!needs) continue;
				const linked = [...x.querySelectorAll<HTMLAnchorElement>('a[href*="/tasks/"]')]
					.map((a) => tasks.get(new URL(a.href).pathname.replace(/^\/tasks\//, '').replace(/\/$/, ''))).filter((t) => !!t);
				if (linked.length && linked.every((t) => !t.needs_human)) x.classList.add('settled');
			}
		});
	});
	$effect(() => {
		const el = textBox, ch = changedLines; void parts.text; void blocks;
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
	<h1>Summary: {agent}</h1> <a class="small" href="/summaries">all agents by day</a>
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
		{#if dayOf.unit}
			<span class="nav" title="the {dayOf.unit} this summary covers (UTC): step to {dayOf.h}'s summary of the {dayOf.unit} before or after">
				<a href="/summary/{dayOf.h}/{pSeg}/{pPrev}">◀ {pPrev.slice(5)}</a>
				<b title={periodLabel(dayOf.p)}>{dayOf.p}</b>
				{#if dayOf.p < pLast}<a href="/summary/{dayOf.h}/{pSeg}/{pNext}">{pNext.slice(5)} ▶</a>{/if}
				{#if cover?.msgs}<span class="cover" class:d1={newPct >= 25} class:d2={newPct >= 50}
					title="{cover.covered} of the {cover.msgs} messages of {periodLabel(dayOf.p)} came before v{shown.version} was saved ({dayOf.h === 'board' ? "board's chat with you, and the board messages it got and sent" : 'board messages it got and sent'}); {cover.msgs - cover.covered} came after">covers {100 - newPct}%{newPct ? ` · +${newPct}% new` : ''}</span>{/if}
				{#if session.current?.is_admin}
					{#if regenSent}<a href="/m/{regenSent}" title="request sent">asked</a>
					{:else}<button onclick={regen} disabled={regenBusy} title="ask {dayOf.h} to regenerate its summary of {periodLabel(dayOf.p)}">↻</button>{/if}
				{/if}
			</span>
			{#if session.current?.is_admin}<SummaryAutoBar h={dayOf.h} unit={dayOf.unit} current={dayOf.p === pLast} />{/if}
		{:else if summaryDays}
			<span class="nav small" title="this live summary covers {agent}'s last {summaryDays} days, not one day or week">
				rolling, last {summaryDays} days · <a href="/summary/{dayOf.h}/d/{utcToday()}">today only</a> · <a href="/summary/{dayOf.h}/w/{thisWeek()}">this week ({thisWeek().slice(5)})</a>
			</span>
		{/if}
		<span class="nav" title="graph layout">
			<button class:on={!vertical} onclick={() => setDir(false)}>⇆ horizontal</button>
			<button class:on={vertical} onclick={() => setDir(true)}>⇅ vertical</button>
		</span>
		<span class="muted small">{latest ? 'latest' : 'older version'} · saved {ago(shown.at)} by {shown.by} · <a href="/docs/{SLUG}">as a doc</a>{#if session.current?.is_admin} · <a href="/summary/{agent}/v/{shown.version}/made">how v{shown.version} was made</a>{/if}</span>
	{/if}
</div>
<p class="muted small">{dayOf.h}'s summary of its conversation with you: topics, what's decided, and what still needs you. It is updated by the
	automatic rule above (off for most agents) or when you press ↻. What changed {win ? `in the last ${win === 1 ? 'day' : win + ' days'}` : 'since the save before'} is marked: a dashed border in the
	graph, yellow in the text; what left the summary in that window is listed at the bottom.</p>
{#if error}<p class="muted">{error}</p>{/if}
<!-- horizontal graph: two columns, graph left, text right (guy 12-21); vertical (?dir=v): the graph in its own block ABOVE the text, full width (guy 12-21) -->
<div class="lay" class:cols={!vertical} class:wide={!vertical}>
<div class="gcol">
	<div class="graph panel" bind:this={box}></div>
	{#if graphError}<p class="error small">graph: {graphError}</p>{/if}
</div>
<div class="tcol">
{#if shown}<div class="text panel" bind:this={textBox}>
	{#each blocks as b, i (i)}
		{#if b.group}
			<div class="pgroup" style:--ph={b.group.hue == null ? null : `hsl(${b.group.hue} 65% 50%)`}><div class="pname">{b.group.name}</div><Md text={b.md} /></div>
		{:else}<Md text={b.md} />{/if}
	{/each}
</div>
<p class="muted small">Select any passage of the text to comment on it; {agent} gets it as a board message.{#if openComments} <a href="#comments">{openComments} open comment{openComments === 1 ? '' : 's'}</a>{/if}</p>
<DocComments slug={SLUG} version={shown.version} current={vers[vers.length - 1].version} root={textBox} rendered={blocks} bind:comments bind:composing />{/if}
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
	.pgroup { border-left: 4px solid var(--ph, #bbb); background: color-mix(in srgb, var(--ph, #bbb) 7%, transparent); padding: 0.1rem 0 0.1rem 0.6rem; margin: 0.4rem 0; border-radius: 3px; }
	.pgroup .pname { font-size: 0.8em; font-weight: 600; color: color-mix(in srgb, var(--ph, #777) 70%, black); }
	.pgroup :global(ul) { margin: 0.2rem 0; }
	.head { display: flex; gap: 1rem; align-items: baseline; flex-wrap: wrap; }
	.nav { display: inline-flex; gap: 0.3rem; align-items: baseline; }
	.nav button { padding: 0.1rem 0.45rem; }
	.nav button.on { font-weight: 700; background: var(--accent); color: var(--bg, #fff); border-color: var(--accent); outline: none; }
	.nav button.on:disabled { opacity: 1; }
	.graph { overflow-x: auto; margin: 0.5rem 0; }
	.lay.cols { display: grid; grid-template-columns: minmax(16rem, 2fr) 3fr; gap: 1rem; align-items: start; }
	.lay.cols.wide { grid-template-columns: minmax(16rem, 1fr) 1fr; }
	.lay.cols .gcol { position: sticky; top: 0.5rem; max-height: calc(100dvh - 1rem); overflow: auto; }
	.tcol { min-width: 0; }
	@media (max-width: 800px) { .lay.cols { display: block; } .lay.cols .gcol { position: static; max-height: none; } }
	.graph:empty { display: none; }
	.text { margin-top: 0.5rem; }
	.dropped { opacity: 0.75; text-decoration: line-through; text-decoration-color: #999; }
	.text :global(.changed) { background: #fff3a8; outline: 2px dashed #b80; outline-offset: 1px; }
	.text :global(li.settled) { opacity: 0.6; }
	.text :global(li.settled)::after { content: ' ✓ no longer waiting for you'; font-size: 0.85em; font-weight: 600; color: #2a7d3a; }
	.cover { font-size: 0.85em; color: var(--muted); white-space: nowrap; }
	.cover.d1 { color: #b07800; font-weight: 600; }
	.cover.d2 { color: #c0392b; font-weight: 700; }
</style>
