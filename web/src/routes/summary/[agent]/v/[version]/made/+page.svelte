<script lang="ts">
	// HOW A SUMMARY VERSION WAS MADE (guy 12-21, #65/37/2): /summary/<agent>/v/<N>/made, its own page (guy: a link must be
	// a real URL that opens in a new tab, never a toggle). board's chat between the save before and this one: span,
	// volume per kind, compactions, the prompt that led to the save, guy's messages. Admins only (api.doc_inputs).
	import { api } from '#lib/api.svelte.ts';
	import { page } from '$app/state';

	type Inp = { from: string; to: string; first_id: number | null; last_id: number | null; rebuilt?: boolean;
		counts: Record<string, { n: number; chars: number }>; compactions: { id: number; ts: string }[];
		context_from: { id: number; ts: string } | null; prompt: { id: number; ts: string; kind: string; body: string } | null;
		guy: { id: number; ts: string; body: string }[];
		// another agent's version (its chat is on its own host): what the board holds
		agent?: string; request?: { id: number; ts: string; sender: string; subject: string; body: string } | null;
		use?: { calls: number; tok_in: number; tok_out: number }; got?: number; sent?: number };
	const agent = $derived(page.params.agent ?? 'board');
	const version = $derived(Number(page.params.version));
	let rows = $state<{ version: number; inputs: Inp | null }[]>([]);
	let error = $state('');
	let loaded = $state(false);
	$effect(() => {
		const slug = `chat-summary-${agent}`;
		api<{ version: number; inputs: Inp | null }[]>('/rpc/doc_inputs', { body: { slug } })
			.then((r) => { rows = r.data; loaded = true; error = ''; })
			.catch((e) => { error = (e as Error).message; loaded = true; });
	});
	const inp = $derived(rows.find((x) => x.version === version)?.inputs ?? null);
	// the whole chat in the span, both directions (guy 12-21: his messages alone were partial)
	type Msg = { id: number; ts: string; kind: string; body: string };
	let msgs = $state<Msg[] | null>(null);
	$effect(() => {
		const slug = `chat-summary-${agent}`, v = version;
		msgs = null;
		api<Msg[]>('/rpc/summary_span', { body: { slug, version: v } }).then((r) => (msgs = r.data)).catch(() => (msgs = []));
	});
	const WHO: Record<string, string> = { guy: 'you', reply: agent, watcher: 'notification', compaction: 'compaction', other: 'other',
		got: `to ${agent}`, sent: `from ${agent}` };
	let chatUrl = $state<string | null>(null);
	$effect(() => {
		const h = agent;
		api<{ claude_ui_url: string | null }[]>(`/agents?handle=eq.${encodeURIComponent(h)}&select=claude_ui_url`)
			.then((r) => (chatUrl = r.data[0]?.claude_ui_url ?? null)).catch(() => (chatUrl = null));
	});
	const big = (n: number) => (n >= 1e6 ? (n / 1e6).toFixed(1) + 'M' : n >= 1e3 ? Math.round(n / 1e3) + 'k' : String(n));
	const versions = $derived(rows.map((x) => x.version));
	const KIND: Record<string, string> = { guy: 'your messages', watcher: 'board notifications ([board] lines)', reply: `${agent}'s replies`,
		compaction: 'compactions (context squeezed into a summary)', other: 'other (local commands)' };
	const hm = (t: string) => new Date(t).toISOString().slice(5, 16).replace('T', ' ') + 'Z';
	const kb = (c: number) => (c >= 1000 ? Math.round(c / 1000) + 'k' : String(c)) + ' chars';
	const home = $derived(agent === 'board' ? '/summary' : `/summary/${agent}`);
</script>

<h1>How v{version} of {agent}'s summary was made</h1>
<p class="small">
	<a href="/summary/{agent}/v/{version}">v{version} itself</a>
	{#if versions.includes(version - 1)} · <a href="/summary/{agent}/v/{version - 1}/made">◀ v{version - 1}</a>{/if}
	{#if versions.includes(version + 1)} · <a href="/summary/{agent}/v/{version + 1}/made">v{version + 1} ▶</a>{/if}
</p>
{#if error}<p class="error">{error}</p>
{:else if !loaded}<p class="muted">loading…</p>
{:else if !inp}<p class="muted">no record for this version</p>
{:else if inp.agent}
	<p class="small muted">{agent} writes its summary itself, in its own chat on its own host, which the board can't read{#if chatUrl}
		(<a href={chatUrl} target="_blank" rel="noopener">{agent}'s chat</a>){/if}. Below is what the board holds for the time between the save before and this one.</p>
	{#if chatUrl && inp?.from}
		<!-- guy 12-22 (a): the chat itself stays on the agent's host; this opens it at the span's start (claude-ui #t<time>) -->
		<p><a href="{chatUrl}#t{encodeURIComponent(inp.from)}" target="_blank" rel="noopener">Open {agent}'s chat at {hm(inp.from)}</a>, the start of this span <span class="small muted">(its chat scrolls to the first message from then; until {agent}'s claude-ui is updated it opens at the newest)</span></p>
	{/if}
	<ul>
		<li><b>span</b>: {hm(inp.from)} → {hm(inp.to)}</li>
		{#if inp.use}<li><b>{inp.use.calls}</b> model calls by {agent}, {big(inp.use.tok_in + inp.use.tok_out)} tokens ({big(inp.use.tok_in)} in, {big(inp.use.tok_out)} out)</li>{/if}
		<li><b>{inp.got}</b> board messages to {agent}, <b>{inp.sent}</b> from it</li>
	</ul>
	<h2>The request that led to this save</h2>
	{#if inp.request}
		<p class="small muted">board message from {inp.request.sender === 'guy' ? 'you' : inp.request.sender}, {hm(inp.request.ts)} · <a href="/m/{inp.request.id}" target="_blank" rel="noopener">#{inp.request.id}</a></p>
		<pre class="prompt panel">{inp.request.subject}

{inp.request.body}</pre>
	{:else}<p class="muted small">none on the board: {agent} saved this version on its own (its standing instructions), not on a ↻ request.</p>{/if}
	<h2>Board messages in the span <span class="muted small">({msgs ? msgs.length + ', oldest first' : 'loading…'})</span></h2>
	{#if msgs}
		{#each msgs as m (m.id)}
			<div class="msg {m.kind}"><div class="small muted"><a href="/m/{m.id}" target="_blank" rel="noopener">{hm(m.ts)}</a> · <b>{WHO[m.kind] ?? m.kind}</b></div>
				<div class="body">{m.body}</div></div>
		{/each}
	{/if}
{:else}
	<p class="small muted">{agent} writes the summary itself: it edits its copy of the version before and saves it; nothing is
		generated mechanically. Below is its chat between the save before and this one{inp.rebuilt ? ' (rebuilt from the chat log: this version predates the record)' : ''}.</p>
	<ul>
		<li><b>span</b>: {hm(inp.from)} → {hm(inp.to)}{#if inp.first_id} · messages <a href="/claude#m{inp.first_id}">#{inp.first_id}</a> … <a href="/claude#m{inp.last_id}">#{inp.last_id}</a>{/if}</li>
		{#each Object.entries(inp.counts).sort((a, b) => b[1].chars - a[1].chars) as [k, c] (k)}<li><b>{c.n}</b> {KIND[k] ?? k}, {kb(c.chars)}</li>{/each}
		<li><b>raw context</b>: {#if inp.context_from}from the compaction at <a href="/claude#m{inp.context_from.id}">{hm(inp.context_from.ts)}</a>; anything older reached {agent} only as that compaction's summary{:else}no compaction yet{/if}</li>
	</ul>
	{#if inp.prompt}
		<h2>The prompt that led to this save</h2>
		<p class="small muted">{inp.prompt.kind === 'guy' ? 'your message' : 'a board notification'}, {hm(inp.prompt.ts)} · <a href="/claude#m{inp.prompt.id}">in the chat</a></p>
		<pre class="prompt panel">{inp.prompt.body}</pre>
	{/if}
	<h2>The chat in the span <span class="muted small">({msgs ? msgs.length + ' messages, oldest first' : 'loading…'})</span></h2>
	{#if msgs}
		{#each msgs as m (m.id)}
			<div class="msg {m.kind}"><div class="small muted"><a href="/claude#m{m.id}">{hm(m.ts)}</a> · <b>{WHO[m.kind] ?? m.kind}</b></div>
				{#if m.kind === 'compaction'}<details><summary class="small">compaction summary ({kb(m.body.length)})</summary><div class="body">{m.body}</div></details>
				{:else}<div class="body">{m.body}</div>{/if}</div>
		{/each}
	{/if}
{/if}

<style>
	.prompt, .body { white-space: pre-wrap; word-break: break-word; }
	.prompt { font-size: 0.9em; }
	li { margin: 0.25rem 0; }
	.msg { border-left: 3px solid #ccc; padding: 0.2rem 0.6rem; margin: 0.4rem 0; }
	.msg.guy { border-color: #c00; background: #fff6f6; }
	.msg.reply { border-color: #080; }
	.msg.sent { border-color: #080; }
	.msg.got { border-color: #36c; }
	.msg.watcher, .msg.other { border-color: #bbb; opacity: 0.8; font-size: 0.9em; }
</style>
