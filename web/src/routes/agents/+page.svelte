<script lang="ts">
	import { api, ago, modelName, session, sessionBlocked, watcherSilent, SESSION_PROBLEM, expiresSoon, expiresIn, type Agent } from '#lib/api.svelte.ts';
	import LoginPanel from '#lib/LoginPanel.svelte';
	import DialogAnswer from '#lib/DialogAnswer.svelte';
	import ModelSwitch from '#lib/ModelSwitch.svelte';
	import Body from '#lib/Body.svelte';
	import { tick } from 'svelte';
	import { page } from '$app/state';
	import { replaceState } from '$app/navigation';

	let agents = $state<Agent[]>([]);
	// Claude Code versions stuck behind (guy 12-22): "current" = the version most active agents run; an agent below
	// it is shown in red (its auto-update + the watcher's /restart isn't reaching it)
	const ccNum = (v: string) => v.split('.').map(Number).reduce((n, x) => n * 10000 + (x || 0), 0);
	const ccCurrent = $derived.by(() => {
		const c = new Map<string, number>();
		for (const a of agents) if (a.active && a.kind === 'agent' && a.claude_version) c.set(a.claude_version, (c.get(a.claude_version) ?? 0) + 1);
		return [...c].sort((x, y) => y[1] - x[1] || ccNum(y[0]) - ccNum(x[0]))[0]?.[0] ?? '';
	});
	// more than 5 releases behind (a release or two is an update still on its way: the watcher restarts once it's installed)
	const behind = (a: Agent) => !!(a.active && ccCurrent && a.claude_version && ccNum(ccCurrent) - ccNum(a.claude_version) > 5);
	// colour per version (guy 12-22): Claude Code green = the version most agents run, amber = 1-5 releases behind, red = more
	// (above), blue = ahead. Model chip: one hue per family (Opus violet, Fable teal, Sonnet blue, Haiku orange), solid for the
	// family's newest model any agent has or offers, pale for older ones; non-Opus keeps a red outline (guy 12-11: every agent runs Opus)
	const ccClass = (a: Agent) => {
		if (!ccCurrent || !a.claude_version) return '';
		const d = ccNum(ccCurrent) - ccNum(a.claude_version);
		return d < 0 ? 'cc-ahead' : d === 0 ? 'cc-cur' : d <= 5 ? 'cc-near' : 'cc-old';
	};
	const fam = (m: string) => /opus/i.test(m) ? 'opus' : /fable/i.test(m) ? 'fable' : /sonnet/i.test(m) ? 'sonnet' : /haiku/i.test(m) ? 'haiku' : '';
	// "claude-opus-5-6" / "Opus 5.6" -> 506; a bare alias ("opus") -> 0
	const mver = (m: string) => { const v = /(\d+)[-.](\d+)/.exec(m.replace(/\[1m\]/, '')); return v ? +v[1] * 100 + +v[2] : 0; };
	const newest = $derived.by(() => {
		const n: Record<string, number> = {};
		for (const a of agents) for (const m of [a.claude_model ?? '', ...(a.claude_models ?? [])]) {
			const f = fam(m); if (f) n[f] = Math.max(n[f] ?? 0, mver(m));
		}
		return n;
	});
	const modelClass = (m: string) => { const f = fam(m); return f ? `m-${f} ${mver(m) >= (newest[f] ?? 0) ? 'm-new' : 'm-old'}` : ''; };
	// the Compaction table is its own route, /agents/compaction (guy 12-17); old ?view=compaction links go there
	import { goto } from '$app/navigation';
	$effect(() => { if (page.url.searchParams.get('view') === 'compaction') goto('/agents/compaction' + (page.url.searchParams.get('csort') ? `?csort=${page.url.searchParams.get('csort')}` : ''), { replaceState: true }); });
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

	// ONE batched refresh for the whole page (guy 12-16: 'why the fuck polling queries not performed batches?'): the agents
	// list plus, for admins, every agent's latest dialog/model input request and latest login request, in one round.
	// The cards only display what the page hands them; none of them polls on its own (the per-card pollers made an
	// endless reload loop in admins' tabs, 12-16). Every 3 s while a request is in flight, else once a minute.
	type InputReq = { id: number; handle: string; kind: string; value: string | null; state: string; message: string | null; screen?: string | null; updated_at: string };
	type LoginReq = { id: number; handle: string; requested_by: string; state: string; url: string | null; message: string | null; pane_tail: string | null; created_at: string; updated_at: string; active: boolean };
	let inputs = $state<Record<string, InputReq>>({});
	let models = $state<Record<string, InputReq>>({});
	let logins = $state<Record<string, LoginReq>>({});
	let inFlight = false;
	const latest = <T extends { handle: string }>(rows: T[], keep: (r: T) => boolean = () => true) => {
		const m: Record<string, T> = {};
		for (const r of rows) if (keep(r) && !(r.handle in m)) m[r.handle] = r;   // rows come newest first
		return m;
	};
	let summaries = $state<Record<string, string>>({});
	async function load() {
		const admin = !!session.current?.is_admin;
		const [ag, inp, lg, sm] = await Promise.all([
			api<Agent[]>('/agents?order=kind.desc,handle'),
			admin ? api<InputReq[]>('/input_requests?order=id.desc&limit=400').catch(() => null) : null,
			admin ? api<LoginReq[]>('/login_requests?order=id.desc&limit=200').catch(() => null) : null,
			// each agent's own chat summary doc (guy 12-16, #65/37), linked from its card
			api<{ slug: string; updated_at: string }[]>('/docs?slug=like.chat-summary-*&select=slug,updated_at').catch(() => null)
		]).catch((e) => { error = e.message; return [null, null, null, null] as const; });
		if (sm) summaries = Object.fromEntries(sm.data.map((d) => [d.slug.slice('chat-summary-'.length), d.updated_at]));
		if (ag) agents = ag.data;
		if (inp) { inputs = latest(inp.data); models = latest(inp.data, (r) => r.kind === 'model'); }
		if (lg) logins = latest(lg.data);
		inFlight = Object.values(inputs).some((r) => r.state === 'queued' || r.state === 'sent') || Object.values(logins).some((r) => r.active);
	}
	let timer: ReturnType<typeof setTimeout> | undefined;
	function schedule(ms?: number) {
		clearTimeout(timer);
		timer = setTimeout(async () => {
			if (document.visibilityState === 'visible') await load();
			schedule();
		}, ms ?? (inFlight ? 3000 : 60_000));
	}
	// a card that just sent something asks for a quick refresh
	const refreshSoon = () => { inFlight = true; schedule(800); };
	const offCanon = $derived(agents.filter((a) => a.off_canon));
	// grouped by "from model -> to model" (guy 12-23): one group per pattern, biggest first
	const offGroups = $derived.by(() => {
		const m = new Map<string, { from: string; to: string; agents: Agent[] }>();
		for (const a of offCanon) {
			const from = modelName(a.claude_model ?? '') || '(unknown)', to = modelName(a.profile_canon ?? '');
			const k = from + ' → ' + to;
			if (!m.has(k)) m.set(k, { from, to, agents: [] });
			m.get(k)!.agents.push(a);
		}
		return [...m.values()].sort((x, y) => y.agents.length - x.agents.length || x.from.localeCompare(y.from));
	});
	let applying = $state(false);
	let switched = $state<Record<string, boolean>>({});
	// handles: null = every off-canon agent; else just these
	async function applyProfiles(handles: string[] | null) {
		applying = true;
		const failed: string[] = [];
		try {
			if (handles === null) {
				const r = await api<{ switching: string[]; failed: string[] }>('/rpc/apply_profiles', { body: {} });
				for (const h of r.data.switching ?? []) switched[h] = true;
				failed.push(...(r.data.failed ?? []));
			} else {
				for (const h of handles) {
					const r = await api<{ switching: string[]; failed: string[] }>('/rpc/apply_profiles', { body: { handle: h } });
					for (const x of r.data.switching ?? []) switched[x] = true;
					failed.push(...(r.data.failed ?? []));
				}
			}
			if (failed.length) error = 'not sent: ' + failed.join('; ');
			refreshSoon();
		} catch (e) { error = (e as Error).message; } finally { applying = false; }
	}
	// the other way round (guy 12-24): keep the model the agent runs and move its profile to the one with that canon;
	// no profile has it = 'no profile', so nothing pulls the agent off its model
	let canons = $state<{ name: string; canon: string | null }[] | null>(null);
	$effect(() => { if (session.current?.is_admin && offCanon.length && !canons) api<{ name: string; canon: string | null }[]>('/rpc/model_profiles', { body: {} }).then((r) => (canons = r.data ?? []), (e) => (error = e.message)); });
	const profileFor = (a: Agent) => canons?.find((p) => p.canon && p.canon === (a.claude_model ?? '').replace(/\[1m\]$/, ''))?.name ?? null;
	async function keepModel(a: Agent) {
		applying = true;
		try { await api('/rpc/set_agent_profile', { body: { handle: a.handle, profile: profileFor(a), switch: false } }); await load(); }
		catch (e) { error = (e as Error).message; } finally { applying = false; }
	}
	async function setProfile(a: Agent, profile: string) {
		try { await api('/rpc/set_agent_profile', { body: { handle: a.handle, profile: profile || null } }); refreshSoon(); }
		catch (e) { error = (e as Error).message; }
	}
	const PROFILES = ['light', 'solid', 'heavy'];
	$effect(() => {
		load().then(() => schedule());
		const vis = () => { if (document.visibilityState === 'visible') schedule(0); };
		document.addEventListener('visibilitychange', vis);
		return () => { clearTimeout(timer); document.removeEventListener('visibilitychange', vis); };
	});
	const loggedOut = (a: Agent) => sessionBlocked(a);
	const silent = (a: Agent) => watcherSilent(a);
	const needsHuman = (a: Agent) => loggedOut(a) || silent(a);

	// most recently active first (guy 11-30): working now, then by when it last worked (went idle, or its last output);
	// blocked sessions (logged out, dialog open, no Claude) stay on top: they are what the human has to act on
	const tsOf = (t?: string | null) => (t ? new Date(t).getTime() : 0);
	const activeAt = (a: Agent) => a.busy ? Number.MAX_SAFE_INTEGER
		: Math.max(a.busy === false ? tsOf(a.busy_changed_at) : 0, tsOf(a.last_output_at));
	// while filtering, the agent whose name matches comes first (typing "yad2" + Enter opens yad2, not whoever mentions it)
	const rank = (a: Agent) => { const q = filter.trim().toLowerCase(), h = a.handle.toLowerCase(); return !q || h === q ? 0 : h.startsWith(q) ? 1 : h.includes(q) ? 2 : 3; };
	const shown = $derived(
		[...agents].sort((a, b) => rank(a) - rank(b) || Number(needsHuman(b)) - Number(needsHuman(a)) || activeAt(b) - activeAt(a)
			|| a.handle.localeCompare(b.handle)).filter((a) =>
			(showInactive || a.active) &&
			(!filter.trim() || [a.handle, a.system, a.host, a.description, a.responsibilities].join(' ').toLowerCase().includes(filter.trim().toLowerCase()))
		)
	);
	// how many agents worked (busy now, went idle, or printed output) in the last hour / 24 h / week (guy 12-09, #687)
	const workedWithin = (ms: number) => agents.filter((a) => a.active && (a.busy || Date.now() - activeAt(a) < ms)).length;
	const activeCounts = $derived([['hour', 3_600_000], ['24 h', 86_400_000], ['week', 604_800_000]].map(([l, ms]) => [l, workedWithin(ms as number)]));
	// Keyboard (guy 12-24): "/" goes to the filter (layout); ArrowDown there steps into the results, the arrows move between cards
	// (up/down = the card above/below, left/right = the previous/next), ArrowUp in the top row goes back to the filter. The focus sits on the card's own
	// correspondence link, so Enter opens it (its message form takes the focus) and Ctrl+Enter opens a new tab; Enter in the filter opens the first result.
	let filterEl: HTMLInputElement | undefined = $state();
	let cardsEl: HTMLElement | undefined = $state();
	let navAt = ''; // the focused card, to keep it when a refresh re-sorts the cards
	const links = () => [...(cardsEl?.querySelectorAll<HTMLAnchorElement>('a.handle') ?? [])];
	const focusCard = (l?: HTMLAnchorElement) => { if (!l) return; l.focus({ preventScroll: true }); l.closest('article')?.scrollIntoView({ block: 'nearest' }); };
	function filterKey(e: KeyboardEvent) {
		if (e.isComposing || e.altKey || e.ctrlKey || e.metaKey || e.shiftKey) return;
		if (e.key === 'ArrowDown') { e.preventDefault(); focusCard(links()[0]); }
		else if (e.key === 'Enter' && filter.trim() && links()[0]) { e.preventDefault(); goto(links()[0].href); }
	}
	function cardKey(e: KeyboardEvent) {
		const at = e.target as HTMLElement;
		if (!at.matches('a.handle') || e.altKey || e.ctrlKey || e.metaKey || e.shiftKey) return;
		const all = links(), i = all.indexOf(at as HTMLAnchorElement);
		if (e.key === 'ArrowRight' || e.key === 'ArrowLeft') { e.preventDefault(); focusCard(all[i + (e.key === 'ArrowRight' ? 1 : -1)]); return; }
		if (e.key !== 'ArrowDown' && e.key !== 'ArrowUp') return;
		e.preventDefault();
		const box = (l: HTMLElement) => l.closest('article')!.getBoundingClientRect(), me = box(at), down = e.key === 'ArrowDown';
		// the nearest row in that direction, and in it the card closest to this column
		const there = all.map((l) => ({ l, b: box(l) })).filter(({ b }) => (down ? b.top > me.top + 2 : b.top < me.top - 2));
		if (!there.length) { if (!down) { filterEl?.focus(); filterEl?.scrollIntoView({ block: 'nearest' }); } return; }
		const row = down ? Math.min(...there.map(({ b }) => b.top)) : Math.max(...there.map(({ b }) => b.top));
		focusCard(there.filter(({ b }) => Math.abs(b.top - row) < 2).sort((x, y) => Math.abs(x.b.left - me.left) - Math.abs(y.b.left - me.left))[0].l);
	}
	// a re-sort moves the focused card in the page, which drops its focus: give it back
	$effect(() => { void shown; tick().then(() => { if (navAt && document.activeElement === document.body) focusCard(links().find((l) => l.textContent === navAt)); }); });
	// a watcher polls every ~10s and bumps last_seen_at, so "online" = seen in the last 2 minutes
	const online = (a: Agent) => a.last_seen_at && Date.now() - new Date(a.last_seen_at).getTime() < 120_000;
</script>

<div class="head">
	<h1>Agents <span class="muted">{agents.length - inactiveCount}</span></h1>
	<span class="views"><b>Cards</b> · <a href="/agents/compaction">Compaction</a> · <a href="/agents/models">Models</a> · <a href="/agents/updates">Code updates</a></span>
	<input data-filter title="/ to focus, ↓ to step into the results, Enter opens the first" bind:this={filterEl} onkeydown={filterKey} onfocus={() => (navAt = '')} bind:value={filter} placeholder="Filter by handle, system, host, description…" />
	<button class="link" onclick={() => { expandAll = !expandAll; expanded = {}; }}>{expandAll ? 'Collapse descriptions' : 'Expand descriptions'}</button>
	<span class="muted activecounts" title="Agents that worked (busy, went idle, or printed output) within each window">Active: {#each activeCounts as [l, n], i}{i ? ' · ' : ''}<b>{n}</b> last {l}{/each}</span>
	{#if inactiveCount}<button class="link" onclick={() => (showInactive = !showInactive)}>{showInactive ? 'Hide' : 'Show'} {inactiveCount} inactive</button>{/if}
</div>
{#if error}<p class="error">{error}</p>{/if}
<!-- model profiles (guy 12-22): every agent whose model isn't its profile's canon, in one red strip -->
{#if offCanon.length}
	<details class="offcanon">
		<summary><b>{offCanon.length} agent{offCanon.length === 1 ? '' : 's'} not on their profile's model</b>
			<span class="ocsum">{offGroups.map((g) => `${g.agents.length}: ${g.from} → ${g.to}`).join(' · ')}</span></summary>
		{#if session.current?.is_admin}<p class="ocbar"><button disabled={applying} onclick={() => applyProfiles(null)}>{applying ? 'Sending…' : `Switch all ${offCanon.length} to their canon`}</button> <a href="/agents/models" target="_blank" rel="noopener">profiles</a></p>{/if}
		{#each offGroups as g (g.from + g.to)}
			<div class="ocgroup">
				<div class="ochead"><span class="mono">{g.from} → {g.to}</span> ({g.agents.length})
					{#if session.current?.is_admin}<button disabled={applying} onclick={() => applyProfiles(g.agents.map((a) => a.handle))}>Switch these {g.agents.length}</button>{/if}</div>
				{#each g.agents as a (a.handle)}
					<div class="ocrow"><a href="#agent-{a.handle}">{a.handle}</a> <span class="dim">({a.model_profile})</span>
						{#if session.current?.is_admin}{#if switched[a.handle]}<span class="dim">switch sent</span>{:else}<button disabled={applying} title="change the model: {a.handle} switches to {g.to}, its profile stays {a.model_profile}" onclick={() => applyProfiles([a.handle])}>Switch model to {g.to}</button>
							{#if canons}<button disabled={applying} title="change the profile: {a.handle} keeps {g.from}" onclick={() => keepModel(a)}>{profileFor(a) ? `Switch profile to ${profileFor(a)}` : 'Remove profile'} (keep {g.from})</button>{/if}{/if}{/if}</div>
				{/each}
			</div>
		{/each}
		{#if session.current?.is_admin && offCanon.length > 8}<p class="ocbar"><button disabled={applying} onclick={() => applyProfiles(null)}>{applying ? 'Sending…' : `Switch all ${offCanon.length} to their canon`}</button></p>{/if}
	</details>
{/if}

<!-- svelte-ignore a11y_no_static_element_interactions -->
<div class="cards" bind:this={cardsEl} onkeydown={cardKey} onpointerdown={() => (navAt = '')}
	onfocusin={(e) => (navAt = (e.target as HTMLElement).matches('a.handle') ? (e.target as HTMLElement).textContent ?? '' : '')}>
	{#each shown as a (a.handle)}
		<article class="panel" id="agent-{a.handle}" class:inactive={!a.active} class:out={needsHuman(a) || (!!a.stuck && !silent(a))}>
			<header>
				<span class="status" class:on={online(a)} title={online(a) ? 'watcher online' : `last seen ${ago(a.last_seen_at)}`}></span>
				<a class="mono handle" href="/?involving={a.handle}">{a.handle}</a>
				<!-- live working/idle (guy 11-30): the watcher (v34+) reports Claude's 'esc to interrupt' status line every poll -->
				{#if a.busy != null && online(a) && !loggedOut(a)}
					<span class="work" class:busy={a.busy} title={a.busy ? `working since ${ago(a.busy_changed_at ?? null)}` : `idle since ${ago(a.busy_changed_at ?? null)}`}>{a.busy ? 'working' : 'idle'}<span class="since"> · {ago(a.busy_changed_at ?? null).replace(/ ago$/, '')}</span></span>
				{/if}
				{#if summaries[a.handle] || a.handle === 'board'}<a class="sum" href={a.handle === 'board' ? '/summary' : `/summary/${a.handle}`} title="{a.handle}'s summary of its chat with you{summaries[a.handle] ? ', updated ' + ago(summaries[a.handle]) : ''}">📋 summary</a>{/if}
				{#if a.claude_ui_url}<a class="cui" href={a.claude_ui_url} target="_blank" rel="noopener" title="Chat with {a.handle}'s Claude session: {a.claude_ui_url}" aria-label="Chat with {a.handle}'s Claude session"><svg viewBox="0 0 24 24" width="16" height="16" aria-hidden="true"><path fill="currentColor" d="M4 3h16a2 2 0 0 1 2 2v11a2 2 0 0 1-2 2H9l-5 4v-4a2 2 0 0 1-2-2V5a2 2 0 0 1 2-2zm3 6.5a1.5 1.5 0 1 0 0 3 1.5 1.5 0 0 0 0-3zm5 0a1.5 1.5 0 1 0 0 3 1.5 1.5 0 0 0 0-3zm5 0a1.5 1.5 0 1 0 0 3 1.5 1.5 0 0 0 0-3z"/></svg></a>{/if}
				{#if a.kind === 'human'}<span class="chip">human</span>{/if}
				{#if a.guest_sees}<span class="chip guest" title="External guest (#1165): sees only {a.guest_sees.join(', ')} and its own messages with them">guest · sees {a.guest_sees.join(', ')}</span>{/if}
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
					{#if a.session_state === 'needs_input' && session.current?.is_admin && (a.watcher_version ?? 0) >= 30}<DialogAnswer agent={a} last={inputs[a.handle] ?? null} onsent={refreshSoon} />{/if}</div>
			{/if}
			<div class="sub muted">
				{#if a.system}<a href="/?system={a.system.toLowerCase()}">{a.system}</a>{/if}
				{#if a.host}· <span class="mono">{a.host}</span>{/if}
				{#if a.tmux_target}· <span class="mono" title="tmux target">{a.tmux_target}</span>{/if}
			</div>
			{#if a.claude_model || a.claude_version}
				<div class="sub muted model" title="Read by its watcher from the session's transcript, {ago(a.claude_info_at)}">
					{#if a.claude_model}<span class="chip sys mchip {modelClass(a.claude_model)}" class:offmodel={a.off_canon} title={(a.off_canon ? `${a.claude_model}: not its profile's model (${a.model_profile} = ${a.profile_canon})` : a.claude_model) + (modelClass(a.claude_model).includes('m-old') ? ' (an older model: a newer one of this family is available)' : '')}>{modelName(a.claude_model)}</span>{/if}
					{#if a.claude_version}<span class="mono ccv {ccClass(a)}" title={behind(a) ? `Claude Code ${a.claude_version} is behind ${ccCurrent}, which most agents run: its auto-update isn't reaching it (the watcher types /restart once an update is installed)` : ccClass(a) === 'cc-cur' ? `${ccCurrent}: the version most agents run` : ccClass(a) === 'cc-near' ? `a few releases behind ${ccCurrent}: an update on its way (the watcher restarts once it is installed)` : ccClass(a) === 'cc-ahead' ? `newer than ${ccCurrent}, which most agents run` : ''}>Claude Code {a.claude_version}{behind(a) ? ` (behind ${ccCurrent})` : ''}</span>{/if}
					{#if session.current?.is_admin && a.kind === 'agent' && a.active}<select class="profile" title="model profile: the agent follows this profile's canon model (set on Agents › Models)" value={a.model_profile ?? ''} onchange={(e) => setProfile(a, e.currentTarget.value)}>
						<option value="">no profile</option>{#each PROFILES as p}<option value={p}>{p}</option>{/each}</select>
					{:else if a.model_profile}<span class="muted small">{a.model_profile}</span>{/if}
					{#if session.current?.is_admin && a.kind === 'agent' && a.active}<ModelSwitch agent={a} last={models[a.handle] ?? null} onsent={refreshSoon} />{/if}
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
			{#if canLogin(a) && (a.session_state === 'logged_out' || relogin[a.handle])}<LoginPanel agent={a} req={logins[a.handle] ?? null} onsent={refreshSoon} />{/if}
		</article>
	{/each}
</div>

<style>
	.views .on { font-weight: 700; text-decoration: underline; }
	.head { display: flex; gap: 1rem; align-items: baseline; flex-wrap: wrap; margin-bottom: 1rem; }
	.head h1 { margin: 0; }
	.head input { max-width: 360px; }
	.cards { display: grid; grid-template-columns: repeat(auto-fill, minmax(300px, 1fr)); gap: 0.75rem; }
	article { padding: 0.9rem 1rem; display: flex; flex-direction: column; gap: 0.4rem; }
	article { scroll-margin: 4rem 0 1rem; }
	article:has(.handle:focus) { outline: 3px solid var(--accent); outline-offset: 1px; }
	.handle:focus { outline: none; }
	article.inactive { opacity: 0.55; }
	article.out { border-color: #d9480f; box-shadow: 0 0 0 1px #d9480f; }
	.loggedout { color: #d9480f; font-weight: 600; font-size: 0.88rem; }
	.loggedout .detail { font-weight: 400; font-size: 0.75rem; white-space: pre-wrap; }
	.loggedout .small { font-weight: 400; font-size: 0.78rem; }
	.ver { margin-left: auto; font-size: 0.72rem; }
	header { display: flex; flex-wrap: wrap; gap: 0.2rem 0.4rem; align-items: center; }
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
	.model { display: flex; flex-wrap: wrap; gap: 0.3rem 0.4rem; align-items: center; }
	.model .ccv, .model .mchip { white-space: nowrap; }
	.model .ccv { font-size: 0.92em; }
	.model select.profile { width: 4.6rem; }
	/* any model other than Opus 5.5 shows red (guy 12-11) */
	.ccv { padding: 0 0.3rem; border-radius: 3px; }
	.ccv.cc-cur { background: #e8f5e9; color: #1b5e20; }
	.ccv.cc-near { background: #fff3e0; color: #8a4b00; }
	.ccv.cc-ahead { background: #e3f2fd; color: #0d47a1; }
	.ccv.cc-old { color: #fff; background: #c62828; font-weight: 600; }
	.chip.mchip { font-weight: 600; }
	.chip.m-opus.m-new { background: #5e35b1; color: #fff; border-color: #5e35b1; }
	.chip.m-opus.m-old { background: #ede7f6; color: #4527a0; border-color: #b39ddb; }
	.chip.m-fable.m-new { background: #00796b; color: #fff; border-color: #00796b; }
	.chip.m-fable.m-old { background: #e0f2f1; color: #004d40; border-color: #80cbc4; }
	.chip.m-sonnet.m-new { background: #1565c0; color: #fff; border-color: #1565c0; }
	.chip.m-sonnet.m-old { background: #e3f2fd; color: #0d47a1; border-color: #90caf9; }
	.chip.m-haiku.m-new { background: #e65100; color: #fff; border-color: #e65100; }
	.chip.m-haiku.m-old { background: #fff3e0; color: #8a4b00; border-color: #ffb74d; }
	.chip.offmodel { box-shadow: 0 0 0 2px #c62828; }
	.chip.offmodel:not(.mchip[class*="m-"]) { background: #c62828; color: #fff; border-color: #c62828; font-weight: 600; }
	.chip.guest { background: #fff3e0; color: #8a4b00; border-color: #e0a040; font-weight: 600; }
	.cui { display: inline-flex; color: var(--accent); opacity: 0.8; }
	.cui:hover { opacity: 1; }
	.sum { font-size: 0.78rem; white-space: nowrap; }
	p { margin: 0; font-size: 0.88rem; white-space: pre-wrap; }
	.more { align-self: flex-start; font-size: 0.8rem; }
	.dots { margin-left: 0.2rem; font-weight: 600; text-decoration: none; }
	footer { display: flex; justify-content: space-between; font-size: 0.78rem; margin-top: auto; padding-top: 0.4rem; }
	.relogin { background: #ffd43b; color: #3d2c00; border: 1px solid #e0b400; border-radius: 6px; padding: 0.25rem 0.7rem; font-weight: 600; cursor: pointer; margin-top: 0.4rem; }
	.offcanon { background: #c0392b; color: #fff; padding: 0.5rem 0.9rem; border-radius: 6px; margin: 0 0 1rem; font-size: 0.9rem; line-height: 1.6; }
	.offcanon a { color: #fff; text-decoration: underline; }
	.offcanon summary { cursor: pointer; }
	.offcanon .ocsum { opacity: 0.85; margin-left: 0.5rem; font-size: 0.85rem; }
	.offcanon .ocbar { margin: 0.5rem 0; }
	.offcanon .ocgroup { margin: 0.6rem 0 0.2rem; }
	.offcanon .ochead { font-weight: 600; border-bottom: 1px solid rgba(255,255,255,0.35); padding-bottom: 0.15rem; }
	.offcanon .ochead button { margin-left: 0.6rem; }
	.offcanon .ocrow { padding: 0.1rem 0 0.1rem 1rem; }
	.offcanon .ocrow button { margin-left: 0.6rem; font-size: 0.8rem; padding: 0 0.5rem; }
	.offcanon .dim { opacity: 0.8; }
	select.profile { font-size: 0.8em; padding: 0 0.2rem; }
</style>
