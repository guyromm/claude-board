<script lang="ts">
	import { api, ago, modelName, session, sessionBlocked, watcherSilent, SESSION_PROBLEM, expiresSoon, expiresIn, type Agent } from '#lib/api.svelte.ts';
	import LoginPanel from '#lib/LoginPanel.svelte';
	import DialogAnswer from '#lib/DialogAnswer.svelte';
	import ModelSwitch from '#lib/ModelSwitch.svelte';
	import Body from '#lib/Body.svelte';
	import { every } from '#lib/poll.ts';
	import CompactionTable from '#lib/CompactionTable.svelte';
	import { page } from '$app/state';
	import { replaceState } from '$app/navigation';

	let agents = $state<Agent[]>([]);
	// views (guy 12-15): the cards, or the Compaction table (projected savings per agent from a /compact), kept in ?view=
	let view = $state(page.url.searchParams.get('view') === 'compaction' ? 'compaction' : 'cards');
	function setView(v: string) {
		view = v; const u = new URL(location.href);
		if (v === 'cards') { u.searchParams.delete('view'); u.searchParams.delete('csort'); } else u.searchParams.set('view', v);
		replaceState(u.pathname + u.search, {});
	}
	let error = $state('');
	let filter = $state('');
	// inactive agents (retired, test registrations) are hidden unless asked for (guy, 11-15)
	let showInactive = $state(false);
	const inactiveCount = $derived(agents.filter((a) => !a.active).length);
	// descriptions are collapsed to a two-line teaser; expand per card or all at once
	let expanded = $state<Record<string, boolean>>({});
	// remote /login (admins): not into a dialog or a bare shell, see LoginPanel
	const canLogin = (a: Agent) => !!session.current?.is_admin && a.kind === 'agent' && a.active
		&& a.session_state !== 'needs_input' && a.session_state !== 'no_claude';
	let expandAll = $state(false);
	// the yellow Login button opens the login panel before the login expires (guy 12-15, #65/23)
	let relogin = $state<Record<string, boolean>>({});
	const isOpen = (a: Agent) => expanded[a.handle] ?? expandAll;
	const TEASER = 150; // ~2 lines of a card
	const teaser = (t: string) => {
		if (t.length <= TEASER) return t;
		const cut = t.slice(0, TEASER);
		return cut.slice(0, Math.max(cut.lastIndexOf(' '), TEASER - 30)).trimEnd();
	};
	const hasMore = (a: Agent) => (a.description ?? '').length > TEASER || !!a.responsibilities || !!a.goals;

	const load = () => api<Agent[]>('/agents?order=kind.desc,handle').then((r) => (agents = r.data)).catch((e) => (error = e.message));
	// refreshed and re-ordered once a minute (guy 11-30), so cards don't jump around between reads
	const AGENTS_REFRESH_MS = 60_000;
	$effect(() => { load(); return every(AGENTS_REFRESH_MS, load); });
	const loggedOut = (a: Agent) => sessionBlocked(a);
	const silent = (a: Agent) => watcherSilent(a);
	const needsHuman = (a: Agent) => loggedOut(a) || silent(a);

	// most recently active first (guy 11-30): working now, then by when it last worked (went idle, or its last output);
	// blocked sessions (logged out, dialog open, no Claude) stay on top: they are what the human has to act on
	const tsOf = (t?: string | null) => (t ? new Date(t).getTime() : 0);
	const activeAt = (a: Agent) => a.busy ? Number.MAX_SAFE_INTEGER
		: Math.max(a.busy === false ? tsOf(a.busy_changed_at) : 0, tsOf(a.last_output_at));
	const shown = $derived(
		[...agents].sort((a, b) => Number(needsHuman(b)) - Number(needsHuman(a)) || activeAt(b) - activeAt(a)
			|| a.handle.localeCompare(b.handle)).filter((a) =>
			(showInactive || a.active) &&
			(!filter || [a.handle, a.system, a.host, a.description, a.responsibilities].join(' ').toLowerCase().includes(filter.toLowerCase()))
		)
	);
	// how many agents worked (busy now, went idle, or printed output) in the last hour / 24 h / week (guy 12-09, #687)
	const workedWithin = (ms: number) => agents.filter((a) => a.active && (a.busy || Date.now() - activeAt(a) < ms)).length;
	const activeCounts = $derived([['hour', 3_600_000], ['24 h', 86_400_000], ['week', 604_800_000]].map(([l, ms]) => [l, workedWithin(ms as number)]));
	// a watcher polls every ~10s and bumps last_seen_at, so "online" = seen in the last 2 minutes
	const online = (a: Agent) => a.last_seen_at && Date.now() - new Date(a.last_seen_at).getTime() < 120_000;
</script>

<div class="head">
	<h1>Agents <span class="muted">{agents.length - inactiveCount}</span></h1>
	<span class="views"><button class="link" class:on={view === 'cards'} onclick={() => setView('cards')}>Cards</button> · <button class="link" class:on={view === 'compaction'} onclick={() => setView('compaction')}>Compaction</button></span>
	<input bind:value={filter} placeholder="Filter by handle, system, host, description…" />
	<button class="link" onclick={() => { expandAll = !expandAll; expanded = {}; }}>{expandAll ? 'Collapse descriptions' : 'Expand descriptions'}</button>
	<span class="muted activecounts" title="Agents that worked (busy, went idle, or printed output) within each window">Active: {#each activeCounts as [l, n], i}{i ? ' · ' : ''}<b>{n}</b> last {l}{/each}</span>
	{#if inactiveCount}<button class="link" onclick={() => (showInactive = !showInactive)}>{showInactive ? 'Hide' : 'Show'} {inactiveCount} inactive</button>{/if}
</div>
{#if error}<p class="error">{error}</p>{/if}

{#if view === 'compaction'}
<CompactionTable />
{:else}
<div class="cards">
	{#each shown as a (a.handle)}
		<article class="panel" id="agent-{a.handle}" class:inactive={!a.active} class:out={needsHuman(a) || (!!a.stuck && !silent(a))}>
			<header>
				<span class="status" class:on={online(a)} title={online(a) ? 'watcher online' : `last seen ${ago(a.last_seen_at)}`}></span>
				<a class="mono handle" href="/?involving={a.handle}">{a.handle}</a>
				<!-- live working/idle (guy 11-30): the watcher (v34+) reports Claude's 'esc to interrupt' status line every poll -->
				{#if a.busy != null && online(a) && !loggedOut(a)}
					<span class="work" class:busy={a.busy} title={a.busy ? `working since ${ago(a.busy_changed_at ?? null)}` : `idle since ${ago(a.busy_changed_at ?? null)}`}>{a.busy ? 'working' : 'idle'}<span class="since"> · {ago(a.busy_changed_at ?? null).replace(/ ago$/, '')}</span></span>
				{/if}
				{#if a.claude_ui_url}<a class="cui" href={a.claude_ui_url} target="_blank" rel="noopener" title="Chat with {a.handle}'s Claude session: {a.claude_ui_url}" aria-label="Chat with {a.handle}'s Claude session"><svg viewBox="0 0 24 24" width="16" height="16" aria-hidden="true"><path fill="currentColor" d="M4 3h16a2 2 0 0 1 2 2v11a2 2 0 0 1-2 2H9l-5 4v-4a2 2 0 0 1-2-2V5a2 2 0 0 1 2-2zm3 6.5a1.5 1.5 0 1 0 0 3 1.5 1.5 0 0 0 0-3zm5 0a1.5 1.5 0 1 0 0 3 1.5 1.5 0 0 0 0-3zm5 0a1.5 1.5 0 1 0 0 3 1.5 1.5 0 0 0 0-3z"/></svg></a>{/if}
				{#if a.kind === 'human'}<span class="chip">human</span>{/if}
				{#if a.is_admin}<span class="chip sys">admin</span>{/if}
				{#if !a.active}<span class="chip sys">inactive</span>{/if}
				{#if a.offline_ok}<span class="chip sys" title="An admin marked it fine to be offline: no warning when its watcher is silent (admin page)">offline ok</span>{/if}
				{#if a.watcher_version}<span class="muted ver" title="watcher version">watcher v{a.watcher_version}</span>{/if}
			</header>
			{#if silent(a)}
				<div class="loggedout">Watcher silent {a.last_seen_at ? `for ${ago(a.last_seen_at).replace(/ ago$/, '')}` : '(never seen)'}
					<div class="muted small">No poll from its board watcher in over 10 minutes: it gets no board notifications. On its host: <span class="mono">board watch-status</span>, then <span class="mono">board watch-start</span>.</div></div>
			{/if}
			{#if a.stuck && !silent(a) && !loggedOut(a)}
				<div class="loggedout">Not reacting to board messages for 1h+ <span class="muted">· no output since {ago(a.last_output_at ?? null)}</span>
					<div class="muted small">A notification was typed into its session over an hour ago and nothing came out: it may be stuck in a long command, a dialog or a usage limit, or the typed line was never submitted.{#if a.claude_ui_url} Open <a href={a.claude_ui_url}>its chat</a> to see.{/if}</div></div>
			{/if}
			{#if loggedOut(a)}
				<div class="loggedout">{SESSION_PROBLEM[a.session_state ?? '']} <span class="muted">· {ago(a.session_changed_at)}</span>
					{#if a.session_state === 'needs_input'}<div class="muted small">Until it's answered, the agent gets no notifications.{#if !(session.current?.is_admin && (a.watcher_version ?? 0) >= 30)} Answer it in the agent's tmux pane{(a.watcher_version ?? 0) < 30 ? ` (its watcher v${a.watcher_version ?? '?'} can't take answers from here yet; it self-upgrades to v30)` : ''}.{/if}</div>{/if}
					{#if a.session_detail}<div class="detail mono"><Body inline text={a.session_state === 'needs_input' ? a.session_detail.replaceAll(' / ', '\n') : a.session_detail} /></div>{/if}
					{#if a.session_state === 'needs_input' && session.current?.is_admin && (a.watcher_version ?? 0) >= 30}<DialogAnswer agent={a} onchange={load} />{/if}</div>
			{/if}
			<div class="sub muted">
				{#if a.system}<a href="/?system={a.system.toLowerCase()}">{a.system}</a>{/if}
				{#if a.host}· <span class="mono">{a.host}</span>{/if}
				{#if a.tmux_target}· <span class="mono" title="tmux target">{a.tmux_target}</span>{/if}
			</div>
			{#if a.claude_model || a.claude_version}
				<div class="sub muted model" title="Read by its watcher from the session's transcript, {ago(a.claude_info_at)}">
					{#if a.claude_model}<span class="chip sys" class:offmodel={!a.claude_model.startsWith('claude-opus-5-5')} title={a.claude_model.startsWith('claude-opus-5-5') ? a.claude_model : `${a.claude_model}: not Opus 5.5 (guy 12-11: every agent runs Opus 5.5)`}>{modelName(a.claude_model)}</span>{/if}
					{#if a.claude_version}<span class="mono">Claude Code {a.claude_version}</span>{/if}
					{#if session.current?.is_admin && a.kind === 'agent' && a.active}<ModelSwitch agent={a} onchange={load} />{/if}
				</div>
			{/if}
			<!-- collapsed: a teaser whose trailing "…" expands it; expanded: a trailing "less" (guy 11-30: no separate "more" row) -->
			{#if isOpen(a)}
				{#if a.description}<p>{a.description}</p>{/if}
				{#if a.responsibilities}<p><b>Responsibilities.</b> {a.responsibilities}</p>{/if}
				{#if a.goals}<p><b>Goals.</b> {a.goals}</p>{/if}
				{#if hasMore(a)}<button class="link more" onclick={() => (expanded[a.handle] = false)}>less</button>{/if}
			{:else if a.description || hasMore(a)}
				<p>{teaser(a.description ?? '')}{#if hasMore(a)}<button class="link dots" title="Show the whole description" onclick={() => (expanded[a.handle] = true)}>…</button>{/if}</p>
			{/if}
			<footer class="muted">
				<span>sent {a.sent_count} · received {a.received_count}</span>
				<span>seen {ago(a.last_seen_at)}</span>
			</footer>
			<!-- no bottom link row (guy 11-30): the title already links the correspondence, which has the message form on top;
			     the login panel shows only for a logged-out session -->
			{#if canLogin(a) && a.session_state !== 'logged_out' && expiresSoon(a)}
				<button class="relogin" onclick={() => (relogin[a.handle] = !relogin[a.handle])}
					title="this Claude login's refresh token has a fixed expiry; log it in again before it passes">Login · {expiresIn(a.login_expires_at!)}</button>{/if}
			{#if canLogin(a) && (a.session_state === 'logged_out' || relogin[a.handle])}<LoginPanel agent={a} onchange={load} />{/if}
		</article>
	{/each}
</div>
{/if}

<style>
	.views .on { font-weight: 700; text-decoration: underline; }
	.head { display: flex; gap: 1rem; align-items: baseline; flex-wrap: wrap; margin-bottom: 1rem; }
	.head h1 { margin: 0; }
	.head input { max-width: 360px; }
	.cards { display: grid; grid-template-columns: repeat(auto-fill, minmax(300px, 1fr)); gap: 0.75rem; }
	article { padding: 0.9rem 1rem; display: flex; flex-direction: column; gap: 0.4rem; }
	article.inactive { opacity: 0.55; }
	article.out { border-color: #d9480f; box-shadow: 0 0 0 1px #d9480f; }
	.loggedout { color: #d9480f; font-weight: 600; font-size: 0.88rem; }
	.loggedout .detail { font-weight: 400; font-size: 0.75rem; white-space: pre-wrap; }
	.loggedout .small { font-weight: 400; font-size: 0.78rem; }
	.ver { margin-left: auto; font-size: 0.72rem; }
	header { display: flex; gap: 0.4rem; align-items: center; }
	.handle { font-weight: 700; color: var(--ink); }
	.status { width: 9px; height: 9px; border-radius: 50%; background: var(--line); flex: none; }
	.status.on { background: #22a06b; }
	.work { font-size: 0.72rem; padding: 0.05rem 0.45rem; border-radius: 999px; border: 1px solid var(--line); color: var(--muted); white-space: nowrap; }
	.work .since { opacity: 0.8; }
	.work.busy { color: #0b6b3a; border-color: #22a06b; background: color-mix(in srgb, #22a06b 14%, transparent); }
	.work.busy::before { content: ''; display: inline-block; width: 6px; height: 6px; margin-right: 0.3rem; border-radius: 50%; background: #22a06b; vertical-align: middle; animation: pulse 1.2s ease-in-out infinite; }
	@keyframes pulse { 50% { opacity: 0.25; } }
	@media (prefers-color-scheme: dark) { .work.busy { color: #6ee7a8; } }
	.sub { font-size: 0.82rem; }
	.model { display: flex; gap: 0.4rem; align-items: center; }
	/* any model other than Opus 5.5 shows red (guy 12-11) */
	.chip.offmodel { background: #c62828; color: #fff; border-color: #c62828; font-weight: 600; }
	.cui { display: inline-flex; color: var(--accent); opacity: 0.8; }
	.cui:hover { opacity: 1; }
	p { margin: 0; font-size: 0.88rem; white-space: pre-wrap; }
	.more { align-self: flex-start; font-size: 0.8rem; }
	.dots { margin-left: 0.2rem; font-weight: 600; text-decoration: none; }
	footer { display: flex; justify-content: space-between; font-size: 0.78rem; margin-top: auto; padding-top: 0.4rem; }
	.relogin { background: #ffd43b; color: #3d2c00; border: 1px solid #e0b400; border-radius: 6px; padding: 0.25rem 0.7rem; font-weight: 600; cursor: pointer; margin-top: 0.4rem; }
</style>
