<script lang="ts">
	// /chats/board,flights (guy 12-31, #1750): several chats on one screen, each with its own agent picker. On a phone a deck
	// (guy 12-31: "like a deck in a catalog"): every chat is a title bar; pull one down, or tap it, and its messages show; swipe it left and it's out; + at the top adds. While the
	// keyboard is open only the chat being typed in shows. On a wide screen up to SIDE side by side (+ adds, × closes). Covers the whole window: ← goes back to the board.
	import { untrack } from 'svelte';
	import { goto, replaceState } from '$app/navigation';
	import { page } from '$app/state';
	import ClaudePage, { PAGE_MARK } from '../../../../../claude-ui/web/ClaudePage.svelte';
	import AgentChat, { drafts } from '#lib/AgentChat.svelte';
	import AgentPick from '#lib/AgentPick.svelte';
	import { API, api, session, syncAuth } from '#lib/api.svelte.ts';
	import { boardRenderers } from '#lib/claudeRenderers.ts';
	import { every, REFRESH_MS } from '#lib/poll.ts';
	import { head } from '#lib/title.svelte.ts';

	const store = (k: string, v?: string) => { try { if (v === undefined) return localStorage.getItem(k); localStorage.setItem(k, v); } catch { /* private mode */ } return null; };
	const WITH = 'board.chats.with', SIZES = 'board.chats.open', SIDE = 8, MAX = 12;

	let agents = $state<string[]>([]);
	let busy = $state<string[]>([]);
	const who = () => api<{ handle: string; busy: boolean | null }[]>('/agents?select=handle,busy&active=is.true&kind=eq.agent&order=handle')
		.then((r) => { agents = r.data.map((a) => a.handle).filter((h) => h !== session.current?.handle); busy = r.data.filter((a) => a.busy).map((a) => a.handle); }).catch(() => {});
	$effect(() => { void who(); return every(60_000, who); });

	// the open chats are the address: 'board,flights'; '' = nobody chosen yet; plain /chats = the last ones
	const saved = store(WITH) || 'board';
	const all = $derived([...new Set((page.params.with ?? saved).split(','))].slice(0, MAX));
	// ... and where each one is scrolled to: ?at=board:m205158,flights:17066 (m = a message of the agent's own chat, a bare number = a
	// board message, 'messages' = its board messages). Nothing for a chat at its newest message.
	const at = new Map((page.url.searchParams.get('at') ?? '').split(',').map((x) => x.split(':')).filter((x) => /^(m?\d+|messages)$/.test(x[1] ?? '')) as [string, string][]);
	let jump = $state(1);                        // up = every chat goes to its place in `at` again
	// the deck: how much of the room each chat has, 0..1 (missing or 0 = only its title); in the address as &open=board:60,flights:40
	const readSizes = (x: string | null) => Object.fromEntries((x ?? '').split(',').map((y) => y.split(':')).filter((y) => /^\d+$/.test(y[1] ?? '')).map((y) => [y[0], Math.min(1, Number(y[1]) / 100)]));
	const saying = page.url.searchParams.get('open');
	let size = $state<Record<string, number>>(readSizes(saying ?? (page.params.with ? null : store(SIZES))));
	const sz = (h: string) => size[h] ?? 0;
	untrack(() => {
		const sum = all.reduce((a, h) => a + sz(h), 0);
		if (sum > 1) for (const h of all) size[h] = sz(h) / sum;
		if (!sum && saying === null) { const o = all.filter(Boolean).slice(0, all.length > 2 ? 1 : 2); for (const h of o) size[h] = 1 / o.length; }  // two chats share the screen; of more, the first is open
	});
	const sizes = (l: string[]) => l.filter((h) => h && sz(h) > 0).map((h) => `${encodeURIComponent(h)}:${Math.round(sz(h) * 100)}`).join(',');
	const address = (l: string[]) => {
		const w = l.filter((h) => at.get(h)).map((h) => `${encodeURIComponent(h)}:${at.get(h)}`).join(',');
		return `/chats/${l.map(encodeURIComponent).join(',')}${[w && 'at=' + w, !wide && 'open=' + sizes(l)].filter(Boolean).join('&').replace(/^/, '?').replace(/^\?$/, '')}`;
	};
	const go = (l: string[]) => void goto(address(l), { replace: true, keepFocus: true });
	const place = (h: string, a: string) => { if (a) at.set(h, a); else at.delete(h); keep(); };
	const keep = () => { const u = address(all); if (u !== location.pathname + location.search) void replaceState(u, {}); };
	let own = $state<{ show: (id: string, block?: ScrollLogicalPosition) => void }[]>([]);
	$effect(() => { const c = own.find(Boolean), a = untrack(() => at.get('board')); if (c && a) c.show(a.slice(1), 'start'); });

	// THE BOARD AGENT OPENS A CHAT for what it is answering (./open-chat.sh, table chat_open): beside its own when there is room, else
	// in the other place. Never under someone's hands: while that chat is typed in or holds an unsent text it only offers.
	type Open = { id: number; agent: string; at: string };
	let seen = -1;
	let bar = $state<{ text: string; label: string; act: () => void } | null>(null);
	let barT: ReturnType<typeof setTimeout> | undefined;
	const say = (text: string, label: string, act: () => void) => { clearTimeout(barT); bar = { text, label, act: () => { bar = null; act(); } }; barT = setTimeout(() => (bar = null), 20_000); };
	function open(o: Open, asked = false) {
		const before = [...all], there = shown.includes(o.agent), l = [...all];
		const i = there ? l.indexOf(o.agent) : l.includes('') ? l.indexOf('') : l.length < (wide ? SIDE : MAX) ? -1 : (wide ? SIDE : l.length) - 1;
		const now = i < 0 ? '' : l[i];
		if (!asked && (typing >= 0 || (now && !there && drafts.get(now)?.trim()))) return say(`board suggests ${o.agent}`, 'open', () => open(o, true));
		const was = at.get(o.agent), had = { ...size };
		if (o.at) at.set(o.agent, o.at);
		if (!there) { const k = l.indexOf(o.agent); if (k >= 0) l.splice(k, 1); if (i < 0) l.splice(1, 0, o.agent); else { if (now) delete size[now]; l[Math.min(i, l.length)] = o.agent; } }
		if (sz(o.agent) < 0.25) unroll(o.agent, l);
		if (there) keep(); else go(l);
		jump++;
		say(`board opened ${o.agent}${o.at ? ' at a message' : ''}`, there ? 'back' : now ? `back to ${now}` : 'close it', () => { if (was) at.set(o.agent, was); else at.delete(o.agent); size = had; go(before); jump++; });
	}
	$effect(() => {
		const look = async () => {
			const r = (await api<Open[]>('/chat_open?select=id,agent,at&order=id.desc&limit=1').catch(() => null))?.data;
			if (!r) return;
			const o = r[0];
			if (seen >= 0 && o && o.id > seen) open(o);
			seen = Math.max(seen, o?.id ?? 0);
		};
		untrack(() => void look());
		return every(REFRESH_MS, () => void look(), ['chat_open']);
	});
	$effect(() => { store(WITH, all.join(',')); void wide; untrack(keep); head.title = all.filter(Boolean).join(' + '); });
	const roomy = matchMedia('(min-width: 900px)');
	let wide = $state(roomy.matches);
	$effect(() => { const f = () => (wide = roomy.matches); f(); roomy.addEventListener('change', f); return () => roomy.removeEventListener('change', f); });
	const shown = $derived(wide ? all.slice(0, SIDE) : all);
	// an agent that is open in another place changes places with this one
	const pick = (i: number, h: string) => { const l = [...all], j = l.indexOf(h), was = l[i]; if (j >= 0) l[j] = was; l[i] = h; [size[h], size[was]] = [sz(was), sz(h)]; if (!was) unroll(h, l); go(l); };
	// swipe left = the next agent in the picker's order, right = the one before; agents open in another place are skipped. The browser
	// keeps touches inside a framed chat to itself: there the bar with the picker takes the swipe.
	let from: { x: number; y: number; t: number } | null = null;
	function touch(e: TouchEvent) {
		let n = e.target as HTMLElement | null;
		from = null;
		if (!wide && e.touches[0].clientY - (e.currentTarget as HTMLElement).getBoundingClientRect().top < TITLE) return; // the title is pulled or swiped out
		if (e.touches.length !== 1 || n?.closest('textarea, input, .grip')) return;
		for (; n && n.tagName !== 'SECTION'; n = n.parentElement) if (n.scrollWidth > n.clientWidth + 2 && /auto|scroll/.test(getComputedStyle(n).overflowX) && n.clientWidth) return; // a wide table scrolls
		from = { x: e.touches[0].clientX, y: e.touches[0].clientY, t: Date.now() };
	}
	function swipe(e: TouchEvent, i: number) {
		const s = from; from = null;
		if (!s || !agents.length || getSelection()?.toString()) return;
		const dx = e.changedTouches[0].clientX - s.x, dy = e.changedTouches[0].clientY - s.y;
		if (Math.abs(dx) < 60 || Math.abs(dx) < 2 * Math.abs(dy) || Date.now() - s.t > 700) return;
		const list = agents.filter((a) => a === shown[i] || !all.includes(a)), at = list.indexOf(shown[i]), n = list.length;
		pick(i, list[dx < 0 ? (at + 1) % n : (Math.max(at, 0) - 1 + n) % n]);
	}
	function close(i: number) {
		const h = all[i], before = [...all], had = { ...size };
		if (all.length < 2) return;
		if (!wide) put(i, 0);
		delete size[h];
		go(all.filter((_, k) => k !== i));
		if (h) say(`${h} is out`, 'undo', () => { size = had; go(before); });
	}
	// + : every agent as a button, those in the deck ticked; a tap adds or takes out. Added ones come as a title only
	let choosing = $state(false);
	const cap = $derived(wide ? SIDE : MAX);
	function choose(h: string) {
		const i = all.indexOf(h), l = all.filter(Boolean);
		if (i >= 0) { if (l.length > 1) { if (!wide) put(i, 0); delete size[h]; go(l.filter((x) => x !== h)); } }
		else if (l.length < cap) { known.add(h); go([...l, h]); }
	}

	// THE DECK. put: chat k gets this much room; it comes from the unused room, then from the chats below it, nearest first, then from
	// those above; room given up goes to the nearest open chat below, else above.
	function put(k: number, want: number, was = all.map(sz)) {
		const v = [...was], near = [...v.keys()].filter((j) => j > k).concat([...v.keys()].filter((j) => j < k).reverse());
		want = Math.min(1, Math.max(0, want));
		let d = want - v[k];
		v[k] = want;
		if (d > 0) { d -= Math.min(d, 1 - was.reduce((a, x) => a + x, 0)); for (const j of near) { const t = Math.min(v[j], Math.max(0, d)); v[j] -= t; d -= t; } }
		else { const j = near.find((x) => was[x] > 0); if (j !== undefined) v[j] -= d; }
		all.forEach((h, j) => (size[h] = v[j] < 0.005 ? 0 : v[j]));
	}
	/** open it with an equal part, or all the unused room when that is more */
	function unroll(h: string, l = all) {
		const others = l.filter((x) => x !== h && sz(x) > 0), sum = others.reduce((a, x) => a + sz(x), 0);
		const mine = Math.max(1 - sum, 1 / (others.length + 1));
		for (const x of others) size[x] = (sz(x) * (1 - mine)) / sum;
		size[h] = mine;
	}
	// an agent that came by the address (the quick menu's "Add X to these chats") opens; one added closed stays closed
	const known = new Set(untrack(() => all));
	$effect(() => { for (const h of all) if (h && !known.has(h)) { known.add(h); untrack(() => { if (!sz(h)) { unroll(h); keep(); } }); } });
	const unused = $derived(Math.max(0, 1 - all.reduce((a, h) => a + sz(h), 0)));
	// pulling: from anywhere on a title bar, or the line under an open chat. The bar pulled stays in the page until the finger lifts.
	let pull = $state<{ i: number; was: number[]; moving: boolean; dx: number | null } | null>(null);   // dx: being swiped out
	function grab(e: PointerEvent, i: number, line = false) {
		if (wide || typing >= 0 || pull || e.button || !box) return;
		const on = e.target as HTMLElement, s = (e.currentTarget as HTMLElement).getBoundingClientRect();
		const control = !!on.closest('button, select, a, input, textarea');
		if (!line && (e.clientY - s.top > TITLE || (control && e.pointerType === 'mouse'))) return;
		const y = e.clientY, x = e.clientX, id = e.pointerId, room = Math.max(80, box.clientHeight - 34 - all.length * TITLE);
		pull = { i, was: all.map(sz), moving: line, dx: null };
		const move = (m: PointerEvent) => {
			if (m.pointerId !== id || !pull) return;
			const dy = m.clientY - y, dx = m.clientX - x;
			if (pull.dx !== null) { pull.dx = Math.min(0, dx); return; }
			if (!pull.moving) { if (Math.abs(dy) < 8 && Math.abs(dx) < 8) return; if (Math.abs(dy) <= Math.abs(dx)) { if (dx > 0 || all.length < 2) return end(); pull.dx = dx; return; } pull.moving = true; }
			put(i, pull.was[i] + dy / room, pull.was);
		};
		const up = (m: PointerEvent) => {
			if (m.pointerId !== id) return;
			const out = m.type === 'pointerup' && (pull?.dx ?? 0) < -80;
			const tap = pull && !pull.moving && pull.dx === null && m.type === 'pointerup' && !control;
			end();
			if (out) close(i); else if (tap) toggle(i);
		};
		const end = () => {
			for (const [n, f] of [['pointermove', move], ['pointerup', up], ['pointercancel', up]] as const) window.removeEventListener(n, f);
			if (pull?.moving) all.forEach((h, k) => { if (sz(h) > 0 && sz(h) < 0.08) put(k, 0); });   // a sliver closes
			pull = null; keep(); store(SIZES, sizes(all));
		};
		for (const [n, f] of [['pointermove', move], ['pointerup', up], ['pointercancel', up]] as const) window.addEventListener(n, f);
		if (line) e.preventDefault();
	}
	function toggle(i: number) { if (sz(all[i]) > 0) put(i, 0); else unroll(all[i]); keep(); store(SIZES, sizes(all)); }
	const TITLE = 40;

	// the visible part of the window: phone browsers lay the keyboard over the page, only visualViewport tells
	let box = $state<HTMLElement>();
	let top = $state(0), height = $state(window.innerHeight);
	let typing = $state(-1);                     // the chat being typed in while the keyboard is open
	$effect(() => {
		const vv = window.visualViewport;
		const touch = matchMedia('(pointer: coarse)');
		let full = 0, width = 0;
		const size = () => {
			if (vv && Math.abs(vv.scale - 1) > 0.01) return;             // pinch zoom, not a keyboard
			const h = vv?.height ?? window.innerHeight, w = window.innerWidth;
			if (w !== width) { width = w; full = 0; }                    // turned round
			full = Math.max(full, h, window.innerHeight);
			top = vv?.offsetTop ?? 0; height = h;
			const at = document.activeElement;
			const field = at instanceof HTMLIFrameElement || at instanceof HTMLTextAreaElement || at instanceof HTMLInputElement;
			const was = typing;
			typing = !wide && touch.matches && field && full - h > 150 ? [...(box?.querySelectorAll('section') ?? [])].findIndex((x) => x.contains(at)) : -1;
			// the keyboard was closed with the phone's own button: the field still has the focus; let go, so its input folds away
			if (was >= 0 && typing < 0 && field && full - h <= 150) (at as HTMLElement).blur();
		};
		// moving from one field to the other keeps the keyboard; a tap into the framed chat only shows as this window losing focus
		const later = () => setTimeout(size, 60);
		size(); later();
		vv?.addEventListener('resize', size); vv?.addEventListener('scroll', size);
		window.addEventListener('resize', size); window.addEventListener('blur', later);
		document.addEventListener('focusin', later);
		return () => {
			vv?.removeEventListener('resize', size); vv?.removeEventListener('scroll', size);
			window.removeEventListener('resize', size); window.removeEventListener('blur', later);
			document.removeEventListener('focusin', later);
		};
	});

	function nudge(e: KeyboardEvent, i: number) {
		const d = e.key === 'ArrowUp' ? -0.05 : e.key === 'ArrowDown' ? 0.05 : 0;
		if (d) { e.preventDefault(); put(i, sz(all[i]) + d); keep(); }
	}
	const leave = () => { if (history.length > 1) history.back(); else void goto('/'); };
</script>

{#if !session.current?.is_admin}
	<p class="muted">Only board admins can use this page.</p>
{:else}
	<div class="chats" class:wide class:deck={!wide} class:dragging={!!pull?.moving} class:typing={typing >= 0} bind:this={box} style:top="{top}px" style:height="{height}px" style:--title="{TITLE}px">
		{#if !wide}
			<div class="head">
				<button class="ic" onclick={leave} title="Back to the board" aria-label="Back to the board">←</button>
				<button class="add" onclick={() => { choosing = true; bar = null; }}>+ Add a chat</button>
			</div>
		{/if}
		{#each shown as h, i (h)}
			{#snippet left()}
				{#if wide && i === 0}<button class="ic" onclick={leave} title="Back to the board" aria-label="Back to the board">←</button>{/if}
				<AgentPick value={h} {agents} onpick={(x) => pick(i, x)} />
				{#if wide && i === shown.length - 1}<button class="ic" onclick={() => { choosing = true; bar = null; }} title="Add chats" aria-label="Add chats">+</button>{/if}
				{#if wide && all.length > 1}<button class="ic" onclick={() => close(i)} title="Close this chat" aria-label="Close this chat">×</button>{/if}
			{/snippet}
			<section class:off={typing >= 0 && typing !== i} style:order={i * 2} style:flex-grow={wide || typing >= 0 ? 1 : sz(h)} style:transform={pull?.i === i && pull.dx ? `translateX(${pull.dx}px)` : null} style:opacity={pull?.i === i && (pull.dx ?? 0) < -80 ? 0.5 : null} ontouchstart={touch} ontouchend={(e) => swipe(e, i)} onpointerdown={(e) => grab(e, i)} aria-label="Chat with {h || 'an agent'}">
				{#if !wide && (pull ? !pull.was[i] : !sz(h))}
					<div class="title">
						{@render left()}
						{#if busy.includes(h)}<span class="now">working…</span>{/if}
						<span class="room"></span>
						{#if all.length > 1}<button class="ic" onclick={() => close(i)} title="Take it out of the deck" aria-label="Take {h || 'this chat'} out of the deck">×</button>{/if}
						<button class="ic" onclick={() => toggle(i)} aria-expanded="false" aria-label="Show the chat with {h || 'an agent'}">▾</button>
					</div>
				{/if}
				{#if !wide && !sz(h) && !(pull && (pull.was[i] || pull.i === i))}<!-- only its title: nothing loads -->
				{:else if h === 'board'}
					<div class="own">
						<div class="left">{@render left()}</div>
						<ClaudePage bind:this={own[i]} onPlace={(id) => place('board', id ? `m${id}` : '')} context={() => PAGE_MARK + '\n' + location.href} hideContext foldInput={!wide} permalinkBase="/claude" pgrst={API}
							getToken={() => session.current?.token ?? null} refreshToken={async () => { await syncAuth(); return session.current?.token ?? null; }}
							isAdmin={() => !!session.current?.is_admin} loginUrl="/login?next=" summaryUrl="/summary" renderers={boardRenderers} title={null} />
					</div>
				{:else}<AgentChat docked fold={!wide} handle={h} at={at.get(h) ?? ''} {jump} onat={(a) => place(h, a)} {left} />{/if}
			</section>
		{/each}
		{#if choosing}
			<div class="choose" role="dialog" aria-label="Which chats are in">
				<p><b>Which chats are in</b> <span class="muted">{all.filter(Boolean).length} of at most {cap}</span> <button onclick={() => (choosing = false)}>Done</button></p>
				<div class="who">{#each ['board', ...agents.filter((a) => a !== 'board')] as a (a)}
					<button class="pick" aria-pressed={all.includes(a)} disabled={!all.includes(a) && all.filter(Boolean).length >= cap} onclick={() => choose(a)}>{all.includes(a) ? '✓ ' : ''}{a}</button>
				{/each}</div>
			</div>
		{/if}
		{#if bar}<div class="bar" role="status"><span>{bar.text}</span><button class="link" onclick={bar.act}>{bar.label}</button><button class="ic" onclick={() => (bar = null)} aria-label="Hide">×</button></div>{/if}
		{#if !wide}
			{#each shown as h, i (h)}
				{#if sz(h) > 0 && (i < shown.length - 1 || unused > 0.01)}
					<!-- svelte-ignore a11y_no_noninteractive_tabindex, a11y_no_noninteractive_element_interactions -->
					<div class="grip" style:order={i * 2 + 1} role="separator" aria-orientation="horizontal" aria-label="How much of the chat with {h} shows" aria-valuenow={Math.round(sz(h) * 100)}
						tabindex="0" onpointerdown={(e) => grab(e, i, true)} onkeydown={(e) => nudge(e, i)}></div>
				{/if}
			{/each}
			{#if unused > 0.01}<div class="rest" style:flex-grow={unused}>{#if unused > 0.3}Pull a title down, or tap it, to read that chat{/if}</div>{/if}
		{/if}
	</div>
{/if}

<style>
	.chats { position: fixed; left: 0; right: 0; z-index: 1001; display: flex; flex-direction: column; background: var(--line); overflow: hidden;
		/* one look for every chat here: claude-ui's, which is light also when the phone is in dark mode (guy 12-31: black field, dark text) */
		--bg: #f7f9fa; --panel: #ffffff; --ink: #1c2733; --muted: #5b6570; --line: #dfe4e8; --accent: #1e8f4e; --accent-ink: #ffffff; --accent-soft: #eaf6ef; --warn: #c0392b;
		color: var(--ink); color-scheme: light; font-family: system-ui, sans-serif; }
	section { flex: 1 1 0; min-height: 0; min-width: 0; display: flex; flex-direction: column; overflow: hidden; background: var(--panel); }
	.deck section { flex-basis: var(--title); flex-shrink: 0; position: relative; }
	.deck section + section { box-shadow: 0 -1px 0 var(--line); }
	.title { position: absolute; inset: 0 0 auto; z-index: 1000; height: var(--title); box-sizing: border-box; display: flex; align-items: center; gap: 0.25rem; padding: 0 0.4rem;
		background: var(--panel); border-bottom: 1px solid var(--line); cursor: grab; user-select: none; -webkit-user-select: none; }
	.room { flex: 1; align-self: stretch; }
	.now { font-size: 0.78rem; color: var(--accent); white-space: nowrap; }
	.rest { order: 99; flex: 0 0 0; min-height: 0; overflow: hidden; display: grid; place-items: center; color: var(--muted); font-size: 0.9rem; text-align: center; padding: 0 1rem; background: var(--bg); }
	/* the title bars are for pulling: the browser must not take the finger for a scroll */
	.title, .deck .left, .deck :global(.chat.docked > header), .deck :global(.cui .wrap > header), .deck .own :global(.wrap > header) { touch-action: none; }
	.deck :global(.chat.docked > header), .deck .own :global(.wrap > header) { height: var(--title); min-height: 0; box-sizing: border-box; flex: none; }
	.deck :global(select) { max-width: 7.8rem; }
	.own { position: relative; flex: 1; min-height: 0; display: flex; flex-direction: column; }
	/* ClaudePage sizes itself to the window; here it fills its part, under the picker at the left of its header */
	.own :global(.wrap) { height: 100%; max-width: none; flex: 1; min-height: 0; }
	.own :global(.wrap > header) { padding: 0.2rem 0.3rem; min-height: 2.2rem; justify-content: flex-end; }
	.left { position: absolute; top: 0.25rem; left: 0.4rem; z-index: 2; display: flex; gap: 0.25rem; align-items: center; }
	.ic { background: none; color: inherit; font-size: 1.1rem; line-height: 1; padding: 0.3rem 0.35rem; }
	.head { order: -1; flex: none; height: 34px; box-sizing: border-box; display: flex; align-items: center; justify-content: space-between; padding: 0 0.4rem; background: var(--panel); border-bottom: 1px solid var(--line); }
	.add { background: var(--accent); color: #fff; border-radius: 999px; padding: 0.2rem 0.9rem; font-size: 0.88rem; font-weight: 600; }
	.deck .own :global(.wrap > header > b) { display: none; }
	.choose { position: absolute; inset: 0 0 auto; z-index: 1002; max-height: 100%; overflow-y: auto; box-sizing: border-box; padding: 0.6rem; background: var(--panel); border-bottom: 1px solid var(--line); box-shadow: 0 6px 24px rgba(0, 0, 0, 0.25); }
	.choose p { display: flex; align-items: center; gap: 0.6rem; margin: 0 0 0.6rem; }
	.choose p button { margin-left: auto; }
	.who { display: flex; flex-wrap: wrap; gap: 0.45rem; }
	.pick { background: var(--bg); color: var(--ink); border: 1px solid var(--line); border-radius: 999px; padding: 0.45rem 0.8rem; font-size: 0.95rem; }
	.pick[aria-pressed='true'] { background: var(--accent); border-color: var(--accent); color: #fff; }
	.bar { position: absolute; left: 50%; top: 2.7rem; transform: translateX(-50%); z-index: 1003; display: flex; gap: 0.7rem; align-items: center; white-space: nowrap;
		padding: 0.25rem 0.4rem 0.25rem 0.8rem; border-radius: 999px; background: #1c2733; color: #fff; font-size: 0.85rem; box-shadow: 0 2px 10px rgba(0, 0, 0, 0.3); }
	.bar .link { color: #8fe0ae; }
	.grip { flex: none; height: 14px; cursor: row-resize; touch-action: none; display: grid; place-items: center; }
	.grip::after { content: ''; width: 3rem; height: 4px; border-radius: 2px; background: var(--muted); }
	.dragging :global(iframe) { pointer-events: none; }
	/* hidden, not unmounted: the other chat keeps its place and its draft */
	section.off, .typing .head, .typing .grip, .typing .rest { display: none; }
	.wide { display: grid; gap: 1px; grid-template-columns: repeat(auto-fit, minmax(min(340px, 100%), 1fr)); grid-auto-rows: minmax(0, 1fr); }
</style>
