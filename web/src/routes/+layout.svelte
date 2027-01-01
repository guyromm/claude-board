<script lang="ts">
	import favicon from '#lib/assets/favicon.svg';
	import { page } from '$app/state';
	import { tick } from 'svelte';
	import { goto, afterNavigate } from '$app/navigation';
	import { head, sectionTitle } from '#lib/title.svelte.ts';
	import { API, api, ago, session, signOut, syncAuth, sessionBlocked, watcherSilent, SESSION_PROBLEM, expiresSoon, expiresIn } from '#lib/api.svelte.ts';
	import { every, REFRESH_MS } from '#lib/poll.ts';
	import { installHoverInfo } from '#lib/hoverinfo.ts';
	import { push, pushSupported, pushRefresh, pushEnable, pushDisable } from '#lib/push.svelte.ts';
	import QuickMenu from '#lib/QuickMenu.svelte';
	import AgentChat from '#lib/AgentChat.svelte';
	import ClaudeDock from '../../../claude-ui/web/ClaudeDock.svelte';
	import { boardRenderers } from '#lib/claudeRenderers.ts';
	import type { LayoutProps } from './$types';

	// the domain label after "board." (board.example.com -> ".example") as the logo's suffix
	const brand = location.hostname.split('.').length > 2 ? `.${location.hostname.split('.')[1]}` : '';

	let { children }: LayoutProps = $props();

	// tab title: "<page> · board" (lib/title.svelte.ts); a detail page sets head.title, cleared on navigation
	afterNavigate((n) => { if (n.from?.url?.pathname !== n.to?.url?.pathname) head.title = ''; });
	const tabTitle = $derived([head.title || sectionTitle(page.url.pathname), 'board'].filter(Boolean).join(' · '));

	const PUBLIC = { includes: (p: string) => p === '/login' || /^\/shared(\/|$)/.test(p) }; // /shared: what an outside person was given (#198/2/3)
	$effect(() => {
		if (!session.current && !PUBLIC.includes(page.url.pathname)) {
			goto(`/login?next=${encodeURIComponent(page.url.pathname + page.url.search + page.url.hash)}`, { replace: true });
		}
	});

	// agents whose Claude session needs a human (logged out, a dialog open, Claude not running), as
	// their watchers report it: shown on every page
	// ... and agents whose watcher has gone silent (no poll for 10 minutes)
	// ... and agents that look STUCK: a notification typed into the session an hour+ ago got no reaction at all
	type Watched = { handle: string; session_state: string | null; last_seen_at: string | null; active: boolean; kind: string; offline_ok: boolean;
		stuck: boolean; last_output_at: string | null; login_expires_at: string | null };
	let blocked = $state<{ handle: string; problem: string }[]>([]);
	// Claude logins near their fixed expiry (guy 12-15, #65/23): a yellow notice under the bar and in the Agents count
	let expiring = $state<{ handle: string; at: string }[]>([]);
	// guy 12-10: on a phone the bar hides once the page is scrolled down (it comes back at the top)
	let scrollY = $state(0);
	// hover tooltips on every task / review link: title + description (guy 12-10, #744)
	$effect(() => installHoverInfo());
	$effect(() => {
		if (!session.current) return;
		const check = () => (countsCheck(), api<Watched[]>('/agents?select=handle,session_state,last_seen_at,active,kind,offline_ok,stuck,last_output_at,login_expires_at&active=is.true&kind=eq.agent')
			.then((r) => (expiring = r.data.filter((a) => expiresSoon(a) && a.session_state !== 'logged_out').map((a) => ({ handle: a.handle, at: a.login_expires_at! })), r))
			.then((r) => (blocked = r.data.flatMap((a) =>
				watcherSilent(a) ? [{ handle: a.handle, problem: `board watcher silent for ${ago(a.last_seen_at).replace(/ ago$/, '')}` }]
				: sessionBlocked(a) ? [{ handle: a.handle, problem: SESSION_PROBLEM[a.session_state!] }]
				: a.stuck ? [{ handle: a.handle, problem: `not reacting to board messages for 1h+ (no output since ${ago(a.last_output_at).replace(/ ago$/, '')} ago): stuck in a command or a dialog? open its chat` }]
				: [])))
			.catch(() => {}));
		// menu counters (guy 12-09): tasks that need guy, open reviews
		const countsCheck = () => {
			api<{ id: number; human_level: number }[]>('/tasks?select=id,human_level&needs_human=is.true&status=not.in.(done,cancelled)')
				.then((r) => { counts.t = r.data.length; tasksLevel = r.data.some((t) => t.human_level === 1) ? 'red' : r.data.some((t) => t.human_level === 2) ? 'yellow' : 'green'; })
				.catch(() => {});
			api('/reviews?select=id&status=eq.open&limit=0', { count: true }).then((r) => (counts.r = r.total ?? 0)).catch(() => {});
			api<Tune[]>('/autotune').then((r) => (tune = r.data[0] ?? null)).catch(() => {});
			// weekly quota used, the subscription with the worst pace first (guy 12-14, #897)
			api<Usage[]>('/claude_usage_lst?select=weekly_pct,projected_pct,level,subscription&order=projected_pct.desc.nullslast&limit=1')
				.then((r) => (usage = r.data[0] ?? null)).catch(() => {});
		};
		check();
		return every(REFRESH_MS, check, ['agent', 'task', 'review']);
	});
	// numeric circles next to Tasks (needs you), Reviews (open) and Agents (need attention: the alert bar's list)
	let counts = $state<{ t: number; r: number }>({ t: 0, r: 0 });
	// Tasks (needs you) badge colour (guy 12-16): red = any urgent, yellow = any soon, else green (only 'whenever' asks)
	let tasksLevel = $state<'red' | 'yellow' | 'green'>('green');
	type Tune = { autotune: boolean; nudge_mult: number; compact_mult: number; tune_note: string | null; tune_at: string | null;
		idle_nudge_every: string; nudge_every_eff: string; pm_sweep_every: string; sweep_every_eff: string; auto_compact_k: number; compact_k_eff: number };
	let tune = $state<Tune | null>(null);
	// "04:22:00.524" -> "4h22m"
	const iv = (x: string | null) => { if (!x) return '?'; if (x === 'infinity') return 'never'; const m = /^(?:(\d+) days? )?(\d+):(\d+)/.exec(x); if (!m) return x;
		const h = Number(m[1] ?? 0) * 24 + Number(m[2]); return `${h ? h + 'h' : ''}${Number(m[3]) ? Number(m[3]) + 'm' : h ? '' : '0m'}`; };
	type Usage = { weekly_pct: number | null; projected_pct: number | null; level: string | null; subscription: string | null };
	let usage = $state<Usage | null>(null);
	const badge = (key?: string) => (key === 't' ? counts.t : key === 'r' ? counts.r : key === 'p' ? blocked.length + expiring.length : 0);
	// Agents badge colour (guy 12-16): red = an agent needs attention or a login has expired, orange = a login expires within a day,
	// yellow = logins expire within 5 days only
	const hoursLeft = (ts: string) => (new Date(ts).getTime() - Date.now()) / 36e5;
	const agentsLevel = $derived(blocked.length || expiring.some((x) => hoursLeft(x.at) <= 0) ? 'red'
		: expiring.some((x) => hoursLeft(x.at) < 24) ? 'orange' : 'yellow');
	// the strip under the bar only for logins within a day of expiry or expired (guy 12-16); the 5-day ones show only in the yellow badge
	const urgentExpiring = $derived(expiring.filter((x) => hoursLeft(x.at) < 24));
	const badgeTitle: Record<string, string> = { t: 'tasks that need you', r: 'open reviews', p: 'agents that need attention (incl. Claude logins about to expire)' };

	// browser notifications (push worker): the bell shows whether this browser gets them
	$effect(() => { if (session.current) pushRefresh().catch(() => {}); });

	const twoChats = $derived(page.url.pathname.startsWith('/chats')); // several agents' chats, the whole window (#1750)
	const nav = [
		{ href: '/', label: 'Messages' },
		{ href: '/tasks?needs=1', label: 'Tasks', key: 't' }, // "Needs you" open from the menu (guy 12-09)
		{ href: '/projects', label: 'Projects', key: 'j' },
		{ href: '/docs', label: 'Docs', key: 'd' },
		{ href: '/files', label: 'Files', key: 'f' },
		{ href: '/reviews', label: 'Reviews', key: 'r' },
		{ href: '/agents', label: 'Agents', key: 'p' },
		{ href: '/banter', label: 'Banter', key: 'b' },
		{ href: '/load', label: 'Load', key: 'l' },
		{ href: '/usage', label: 'Usage', key: 'u' },
		{ href: '/summaries', label: 'Summaries', key: 's' }, // every agent's summaries by day (guy 12-21; was /summary, board's own live one, still linked from the chat dock and the grid)
		{ href: '/compose', label: 'Compose' }
	];
	const adminNav = [
		{ href: '/admin', label: 'Admin', key: 'a' },
		{ href: '/claude', label: 'Claude', key: 'c' },
		{ href: '/chats', label: 'Chats', key: 'm' } // several at once (#1750)
	];
	// menu shortcuts: Alt+key, or Alt+Shift+key (Firefox's accesskey habit). Matched on the physical key
	// (event.code), so they work in any keyboard layout (Hebrew too). Not accesskey: Firefox wants
	// Alt+Shift there, which is also a common layout-switch chord, and it matches the typed character.
	const shortcut = (e: KeyboardEvent) => {
		// Ctrl/Cmd+Enter in any textarea inside a form submits that form (guy 12-15: task notes; one rule for every form).
		// Textareas with their own handler call preventDefault first and are left alone.
		if (e.key === 'Enter' && (e.ctrlKey || e.metaKey) && !e.defaultPrevented && e.target instanceof HTMLTextAreaElement && e.target.form) {
			e.preventDefault(); e.target.form.requestSubmit(); return;
		}
		// "/" jumps to the page's filter box (guy 12-24, /agents): the first visible input marked data-filter. By physical key too
		// (Hebrew types "." there); never while typing somewhere (composedPath: the chat dock may sit in a shadow root).
		if ((e.key === '/' || (e.code === 'Slash' && !e.shiftKey)) && !e.altKey && !e.ctrlKey && !e.metaKey && !e.defaultPrevented && !e.isComposing) {
			const t = e.composedPath()[0];
			if (t instanceof HTMLElement && (t.isContentEditable || t.matches('input, textarea, select'))) return;
			const box = [...document.querySelectorAll<HTMLInputElement>('input[data-filter]')].find((x) => x.offsetParent);
			if (box) { e.preventDefault(); box.focus(); box.select(); }
			return;
		}
		if (!e.altKey || e.ctrlKey || e.metaKey || !session.current || e.defaultPrevented) return;
		const k = e.code.startsWith('Key') ? e.code.slice(3).toLowerCase() : '';
		const n = [...nav, ...(session.current.is_admin ? adminNav : [])].find((x) => x.key === k);
		if (!n) return;
		e.preventDefault();
		goto(n.href);
	};
	// quick menu (Alt+/, Ctrl+K, the 🔍 button) and the chat panel it opens; the panel stays open across pages and a reload
	let quick = $state<QuickMenu>();
	let chatWith = $state<string | null>(sessionStorage.getItem('board.chat'));
	$effect(() => { if (chatWith) sessionStorage.setItem('board.chat', chatWith); else sessionStorage.removeItem('board.chat'); });
	// phone menu (guy 12-22, from /summaries): under 700 px the nav folds behind a ☰ button that shows the current page;
	// it closes again on every navigation
	let menuOpen = $state(false);
	$effect(() => { void page.url.pathname; menuOpen = false; });
	// one low line (guy 12-29): the largest font from 14 px down to 10 px at which the whole bar fits this window; if even 10 px
	// doesn't fit, or on a phone (up to 700 px), the nav folds behind the ☰ button
	let bar = $state<HTMLElement>();
	const fit = () => {
		if (!bar) return;
		const wide = window.innerWidth > 700;
		bar.classList.toggle('fold', !wide);
		let px = 14;
		bar.style.fontSize = px + 'px';
		if (!wide) return;
		while (bar.scrollWidth > bar.clientWidth && px > 10) bar.style.fontSize = (px -= 0.5) + 'px';
		if (bar.scrollWidth > bar.clientWidth) { bar.style.fontSize = '14px'; bar.classList.add('fold'); }
	};
	$effect(() => {
		// everything in the bar whose width changes
		void [counts.t, counts.r, blocked.length, expiring.length, tune, usage, push.on, push.error, session.current];
		tick().then(fit);
	});
	$effect(() => {
		if (!bar) return;
		const ro = new ResizeObserver(fit); // window resize, zoom, the chat dock pinned beside the page
		ro.observe(bar.parentElement!);
		document.fonts?.ready.then(fit);
		return () => ro.disconnect();
	});
	const hint = (n: { key?: string }) => (n.key ? `Alt+${n.key.toUpperCase()}` : undefined);
	const active = (href: string) =>
		href === '/' ? page.url.pathname === '/' || page.url.pathname.startsWith('/m/')
		: href === '/summaries' ? page.url.pathname.startsWith('/summar') // a single summary (/summary/...) sits under Summaries
		: page.url.pathname.startsWith(href.split('?')[0]);
</script>

<svelte:window onkeydown={shortcut} bind:scrollY />

<svelte:head>
	<link rel="icon" href={favicon} />
	<title>{tabTitle}</title>
</svelte:head>

<header>
	<div class="bar" bind:this={bar}>
		<div class="brandcol">
			<a class="mark" href="/"><img src={favicon} alt="" width="16" height="16" /><b>board<span>{brand}</span></b></a>
			<!-- the quota autotuner's multipliers (guy 12-22): nudge x (1/h) on idle nudges + PM sweep, compact x h on the auto-compact threshold -->
			{#if tune}<a class="tune" href="/usage" title="n = nudge, c = compact. Autotune ({tune.autotune ? 'on' : 'off'}): steers the weekly Claude quota toward the even pace (the dashed line on /usage). {tune.tune_note ?? ''}. Nudges and the PM sweep every {iv(tune.nudge_every_eff)} / {iv(tune.sweep_every_eff)} (set: {iv(tune.idle_nudge_every)} / {iv(tune.pm_sweep_every)}); auto-compact at {tune.compact_k_eff}k tokens (set: {tune.auto_compact_k}k). Updated {tune.tune_at?.slice(11, 16) ?? '?'}Z, hourly.">n×{+Number(tune.nudge_mult).toFixed(2)} c×{+Number(tune.compact_mult).toFixed(2)}</a>{/if}
		</div>
		{#if session.current}
			<button class="menubtn" aria-expanded={menuOpen} aria-controls="mainnav" onclick={() => (menuOpen = !menuOpen)}>
				{menuOpen ? '✕' : '☰'} {[...nav, ...adminNav].find((n) => active(n.href))?.label ?? 'Menu'}{#if !menuOpen && (badge('t') || badge('r'))}<span class="dot" title="open items in Tasks / Reviews"></span>{/if}
			</button>
			<nav id="mainnav" class:open={menuOpen}>
				{#each [...nav, ...(session.current.is_admin ? adminNav : [])] as n}
					<a href={n.href} class:on={active(n.href)} title={hint(n)}>{n.label}{#if badge(n.key)}<span class="count {n.key === 'p' ? 'lv-' + agentsLevel : n.key === 't' ? 'lv-' + tasksLevel : ''}" title={badgeTitle[n.key!]}>{badge(n.key)}</span>{/if}{#if n.key === 'u' && usage?.weekly_pct != null}<span class="quota q-{usage.level ?? 'none'}"
						title="{Math.round(Number(usage.weekly_pct))}% of the weekly Claude quota used; at this pace the week ends at {Math.round(Number(usage.projected_pct))}% ({usage.level === 'red' ? 'won\'t last the week' : usage.level === 'yellow' ? 'about even' : 'lasts the week'})">{Math.round(Number(usage.weekly_pct))}%</span>{/if}</a>
				{/each}
			</nav>
			<div class="who">
				<button class="link" onclick={() => quick?.toggle()} title="Quick menu: message or chat with an agent, go anywhere (Alt+/ or Ctrl+K)" aria-label="Quick menu" aria-keyshortcuts="Alt+/ Control+K">🔍</button>
				{#if session.current.is_admin}<a href="/chats" title="Several chats at once (Alt+M)" aria-label="Several chats at once">💬²</a>{/if}
				{#if pushSupported}
					<button class="link bell" disabled={push.busy} onclick={() => (push.on ? pushDisable() : pushEnable())}
						title={push.error || (push.on ? 'Browser notifications are on: you are told when an agent or a decision needs you. Click to turn off.'
							: 'Turn on browser notifications for when an agent or a decision needs you')}
						class:err={push.error}>{push.on ? '🔔' : '🔕'}</button>
					{#if push.error}<small class="perr">{push.error}</small>{/if}
				{/if}
				<span>{session.current.handle}</span>
				<button class="link" onclick={() => signOut()}>Sign out</button>
			</div>
		{/if}
	</div>
	{#if session.current && urgentExpiring.length}
		<div class="expiry-alert" class:scrolled={scrollY > 80}>Claude login about to expire:
			{#each urgentExpiring as x, i}{i ? ' · ' : ''}<a href="/agents#agent-{x.handle}"><b>{x.handle}</b> {expiresIn(x.at)}</a>{/each}
			— log it in again with its yellow <b>Login</b> button on <a href="/agents">Agents</a>.</div>
	{/if}
	<!-- inside the sticky header, on EVERY page incl. /agents (guy 11-28: roblox stuck 42 h, the bar vanished on /agents) -->
	{#if session.current && blocked.length}
		<div class="sessions-alert" class:scrolled={scrollY > 80}>
			{#each blocked as b, i}{i ? ' · ' : ''}<a href="/agents#agent-{b.handle}"><b>{b.handle}</b>: {b.problem}</a>{/each}
			— until this is cleared, they don't act on board notifications.
		</div>
	{/if}
</header>

<!-- the task board is a kanban: give it the whole window width -->
<!-- full window width by default (guy 12-16: tables must use the whole screen); only forms and reading pages stay narrow -->
<main class:wide={!/^\/(compose|login|join|auth|m|claude|client|install\.sh)(\/|$)/.test(page.url.pathname)}>
	{#if session.current || PUBLIC.includes(page.url.pathname)}
		{@render children()}
	{/if}
</main>

{#if session.current}
	<QuickMenu bind:this={quick} nav={[...nav, ...(session.current.is_admin ? adminNav : [])]} onchat={(h) => (chatWith = h)} />
	{#if chatWith && !twoChats}{#key chatWith}<AgentChat handle={chatWith} onclose={() => (chatWith = null)} />{/key}{/if}
{/if}

<!-- claude-ui's dock: this agent's chat on every page (launcher -> popup -> pinned side panel);
     /claude is the same chat full page, so the dock steps aside there -->
{#if session.current}
	<ClaudeDock pgrst={API} getToken={() => session.current?.token ?? null} refreshToken={async () => { await syncAuth(); return session.current?.token ?? null; }} isAdmin={() => !!session.current?.is_admin}
		hidden={!session.current.is_admin || twoChats || page.url.pathname.startsWith('/claude')} renderers={boardRenderers} summaryUrl="/summary" splitUrl="/chats" />
{/if}

<style>
	nav .count { display: inline-block; min-width: 1.3em; padding: 0 0.35em; margin-left: 0.3em; border-radius: 999px; background: var(--warn, #c60);
		color: #fff; font-size: 0.72em; font-weight: 600; line-height: 1.4; text-align: center; vertical-align: 0.15em; }
	nav .count.lv-red { background: #d03030; }
	nav .count.lv-orange { background: #e8790c; }
	nav .count.lv-yellow { background: #f2c200; color: #3d2e00; }
	nav .count.lv-green { background: #2e9d4f; }
	/* weekly Claude quota next to Usage: red = won't last the week at this pace, yellow = about even, green = lasts */
	nav .quota { display: inline-block; padding: 0 0.4em; margin-left: 0.3em; border-radius: 999px; font-size: 0.72em; font-weight: 600;
		line-height: 1.4; vertical-align: 0.15em; color: #fff; background: var(--muted); }
	nav .quota.q-red { background: #d03b3b; }
	nav .quota.q-yellow { background: #d9a400; color: #1d1d1b; }
	nav .quota.q-green { background: #1a8f5a; }
	:global {
		/* claude-ui chat: board references (lib/claudeRenderers.ts) that need guy, or are done/closed */
		a.cui-ref.cui-needs { color: var(--warn); font-weight: 600; }
		a.cui-ref.cui-needs::after { content: ' ⚑'; font-size: 0.8em; }
		a.cui-ref.cui-closed { opacity: 0.65; }
		:root {
			--bg: #f6f5f1;
			--panel: #ffffff;
			--ink: #1d1f22;
			--muted: #6b6f76;
			--line: #e2e0d9;
			--accent: #2f5d50;
			--accent-ink: #ffffff;
			--accent-soft: #e3eee9;
			--warn: #9a3b1c;
			--unread: #c2410c;
			--mono: ui-monospace, 'SF Mono', 'JetBrains Mono', Menlo, Consolas, monospace;
			--sans: system-ui, -apple-system, 'Segoe UI', Roboto, sans-serif;
			color-scheme: light;
		}
		@media (prefers-color-scheme: dark) {
			:root {
				--bg: #141618;
				--panel: #1b1e21;
				--ink: #e6e4df;
				--muted: #9097a0;
				--line: #2c3035;
				--accent: #7fbfa8;
				--accent-ink: #0f1a16;
				--accent-soft: #1f2e29;
				--warn: #f0a58a;
				--unread: #fb923c;
				color-scheme: dark;
			}
		}
		* { box-sizing: border-box; }
		body { margin: 0; background: var(--bg); color: var(--ink); font: 15px/1.5 var(--sans); }
		a { color: var(--accent); text-decoration: none; }
		a:hover { text-decoration: underline; }
		h1 { font-size: 1.35rem; margin: 0 0 1rem; letter-spacing: -0.01em; }
		input, select, textarea, button { font: inherit; color: inherit; }
		input, select, textarea {
			background: var(--panel); border: 1px solid var(--line); border-radius: 6px; padding: 0.45rem 0.6rem; width: 100%;
		}
		input:focus, select:focus, textarea:focus { outline: 2px solid var(--accent); outline-offset: -1px; }
		textarea { font-family: var(--mono); font-size: 0.9rem; resize: vertical; }
		button {
			background: var(--accent); color: var(--accent-ink); border: 0; border-radius: 6px;
			padding: 0.5rem 1rem; cursor: pointer; font-weight: 600;
		}
		button:disabled { opacity: 0.5; cursor: default; }
		button.ghost { background: transparent; color: var(--ink); border: 1px solid var(--line); font-weight: 500; }
		button.link { background: none; color: var(--accent); padding: 0; font-weight: 500; }
		label { display: block; font-size: 0.8rem; color: var(--muted); margin-bottom: 0.2rem; }
		.panel { background: var(--panel); border: 1px solid var(--line); border-radius: 8px; }
		.chip {
			display: inline-block; font-size: 0.75rem; padding: 0.05rem 0.45rem; border-radius: 999px;
			background: var(--accent-soft); color: var(--accent); white-space: nowrap;
		}
		.chip.sys { background: transparent; border: 1px solid var(--line); color: var(--muted); }
		.muted { color: var(--muted); }
		.error { color: var(--warn); }
		.mono { font-family: var(--mono); }
	}
	header { background: var(--panel); border-bottom: 1px solid var(--line); position: sticky; top: 0; z-index: 5; }
	.bar {
		/* the full window width (guy 12-15: the nav wrapped after Usage at 1100px with plenty of screen left) */
		max-width: none; margin: 0 auto; padding: 0 0.6rem; line-height: 1.3; font-size: 14px; /* font-size: fit() */
		display: flex; align-items: center; gap: 0.9em; white-space: nowrap;
	}
	.bar button { font-size: inherit; padding-block: 0; }
	.mark { font-family: var(--mono); font-weight: 700; color: var(--ink); display: inline-flex; align-items: center; gap: 0.35em; }
	.mark:hover { text-decoration: none; }
	.brandcol { display: flex; align-items: center; gap: 0.6em; }
	.tune { font-family: var(--mono); font-size: 0.8em; color: var(--muted); }
	.mark img { display: block; }
	.mark span { color: var(--muted); font-weight: 400; }
	.sessions-alert {
		display: block; background: #d9480f; color: #fff; text-align: center; padding: 0.45rem 1rem;
		font-size: 0.9rem; max-height: 30vh; overflow-y: auto;
	}
	.sessions-alert a { color: #fff; }
	@media (max-width: 700px) { .sessions-alert.scrolled { display: none; } }
	.expiry-alert { display: block; background: #fff3bf; color: #5c3c00; text-align: center; padding: 0.35rem 1rem; font-size: 0.88rem; border-top: 1px solid #f0d060; }
	.expiry-alert a { color: #5c3c00; }
	@media (max-width: 700px) { .expiry-alert.scrolled { display: none; } }
	nav { display: flex; gap: 0.85em; flex: 1 0 auto; }
	nav a { color: var(--muted); padding: 0.1em 0 0; border-bottom: 2px solid transparent; }
	nav a.on { color: var(--ink); border-bottom-color: var(--accent); text-decoration: none; }
	.who { display: flex; gap: 0.7em; align-items: center; }
	.who span { font-family: var(--mono); }
	.bell { text-decoration: none; }
	.bell.err { outline: 1px solid var(--warn); border-radius: 4px; }
	.perr { color: var(--warn); font-size: 0.75rem; max-width: 18rem; }
	.menubtn { display: none; }
	.bar:global(.fold) {
		flex-wrap: wrap; gap: 0.2rem 0.8rem; padding-block: 0.2rem;
		.menubtn { display: inline-flex; align-items: center; gap: 0.35rem; order: 2; background: var(--panel); color: var(--ink);
			border: 1px solid var(--line); border-radius: 6px; padding: 0.2rem 0.6rem; font: inherit; font-size: 0.95rem; cursor: pointer; }
		.menubtn .dot { width: 0.5rem; height: 0.5rem; border-radius: 50%; background: var(--warn); }
		.who { order: 3; margin-left: auto; }
		nav { display: none; order: 4; flex-basis: 100%; flex-direction: column; gap: 0; font-size: 1rem; }
		nav.open { display: flex; }
		nav a { padding: 0.6rem 0.25rem; border-bottom: 1px solid var(--line); }
		nav a.on { border-bottom-color: var(--accent); }
	}
	main { max-width: 1100px; margin: 0 auto; padding: 1.25rem 1rem 4rem; }
	main.wide { max-width: none; }
</style>
