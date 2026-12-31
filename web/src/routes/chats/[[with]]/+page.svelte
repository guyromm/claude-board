<script lang="ts">
	// /chats/board,flights (guy 12-31, #1750): several chats on one screen, each with its own agent picker. On a phone two, one above
	// the other; while its keyboard is open only the chat being typed in shows, in all the room that is left; the line between them
	// drags. On a wide screen up to MAX side by side (+ adds, × closes). Covers the whole window: ← goes back to the board.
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
	const WITH = 'board.chats.with', SHARE = 'board.chats.share', MAX = 8;

	let agents = $state<string[]>([]);
	api<{ handle: string }[]>('/agents?select=handle&active=is.true&kind=eq.agent&order=handle')
		.then((r) => (agents = r.data.map((a) => a.handle).filter((h) => h !== session.current?.handle))).catch(() => {});

	// the open chats are the address: 'board,flights'; '' = nobody chosen yet; plain /chats = the last ones
	const saved = store(WITH) || 'board,';
	const all = $derived([...new Set((page.params.with ?? saved).split(','))].slice(0, MAX));
	// ... and where each one is scrolled to: ?at=board:m205158,flights:17066 (m = a message of the agent's own chat, a bare number = a
	// board message, 'messages' = its board messages). Nothing for a chat at its newest message.
	const at = new Map((page.url.searchParams.get('at') ?? '').split(',').map((x) => x.split(':')).filter((x) => /^(m?\d+|messages)$/.test(x[1] ?? '')) as [string, string][]);
	let jump = $state(1);                        // up = every chat goes to its place in `at` again
	const address = (l: string[]) => {
		const w = l.filter((h) => at.get(h)).map((h) => `${encodeURIComponent(h)}:${at.get(h)}`).join(',');
		return `/chats/${l.map(encodeURIComponent).join(',')}${w ? '?at=' + w : ''}`;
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
		const before = [...all], there = shown.includes(o.agent), l = wide ? [...all] : [...shown, ...all.slice(2)];
		const i = there ? l.indexOf(o.agent) : wide && l.length < MAX && !l.includes('') ? -1 : l.includes('') ? l.indexOf('') : l[1] === 'board' ? 0 : wide ? l.length - 1 : 1;
		const now = i < 0 ? '' : l[i];
		if (!asked && now && (typing === i || drafts.get(now)?.trim())) return say(`board suggests ${o.agent}`, 'open', () => open(o, true));
		const was = at.get(o.agent);
		if (o.at) at.set(o.agent, o.at);
		if (!there) { const k = l.indexOf(o.agent); if (k >= 0) l.splice(k, 1); if (i < 0) l.splice(1, 0, o.agent); else l[Math.min(i, l.length)] = o.agent; go(l); }
		else keep();
		jump++;
		say(`board opened ${o.agent}${o.at ? ' at a message' : ''}`, there ? 'back' : now ? `back to ${now}` : 'close it', () => { if (was) at.set(o.agent, was); else at.delete(o.agent); go(before); jump++; });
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
	$effect(() => { store(WITH, all.join(',')); untrack(keep); head.title = all.filter(Boolean).join(' + '); });
	const roomy = matchMedia('(min-width: 900px)');
	let wide = $state(roomy.matches);
	$effect(() => { const f = () => (wide = roomy.matches); f(); roomy.addEventListener('change', f); return () => roomy.removeEventListener('change', f); });
	const shown = $derived(wide ? all : all.length > 1 ? all.slice(0, 2) : [all[0], '']);
	const free = $derived(!all.includes('') && all.length < MAX);
	// an agent that is open in another place changes places with this one
	const pick = (i: number, h: string) => { const l = wide ? [...all] : [...shown, ...all.slice(2)], j = l.indexOf(h); if (j >= 0) l[j] = l[i]; l[i] = h; go(l); };
	// swipe left = the next agent in the picker's order, right = the one before; agents open in another place are skipped. The browser
	// keeps touches inside a framed chat to itself: there the bar with the picker takes the swipe.
	let from: { x: number; y: number; t: number } | null = null;
	function touch(e: TouchEvent) {
		let n = e.target as HTMLElement | null;
		from = null;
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
	const close = (i: number) => go(all.filter((_, k) => k !== i));

	// the visible part of the window: phone browsers lay the keyboard over the page, only visualViewport tells
	let box = $state<HTMLElement>();
	let top = $state(0), height = $state(window.innerHeight);
	let typing = $state(-1);                     // the chat being typed in while the keyboard is open
	let share = $state(Math.min(0.8, Math.max(0.2, Number(store(SHARE)) || 0.5)));  // the top chat's part of the height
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

	let dragging = $state(false);
	function grab(e: PointerEvent) { dragging = true; (e.currentTarget as HTMLElement).setPointerCapture(e.pointerId); e.preventDefault(); }
	function drag(e: PointerEvent) {
		if (!dragging || !box) return;
		const r = box.getBoundingClientRect();
		share = Math.min(0.8, Math.max(0.2, (e.clientY - r.top) / r.height));
	}
	function drop() { if (dragging) { dragging = false; store(SHARE, share.toFixed(3)); } }
	function nudge(e: KeyboardEvent) {
		const d = e.key === 'ArrowUp' ? -0.05 : e.key === 'ArrowDown' ? 0.05 : 0;
		if (d) { e.preventDefault(); share = Math.min(0.8, Math.max(0.2, share + d)); store(SHARE, share.toFixed(3)); }
	}
	const leave = () => { if (history.length > 1) history.back(); else void goto('/'); };
</script>

{#if !session.current?.is_admin}
	<p class="muted">Only board admins can use this page.</p>
{:else}
	<div class="chats" class:wide class:dragging class:typing={typing >= 0} bind:this={box} style:top="{top}px" style:height="{height}px" style:--share={share}>
		{#each shown as h, i (h)}
			{#snippet left()}
				{#if i === 0}<button class="ic" onclick={leave} title="Back to the board" aria-label="Back to the board">←</button>{/if}
				<AgentPick value={h} {agents} onpick={(x) => pick(i, x)} />
				{#if wide && i === shown.length - 1 && free}<button class="ic" onclick={() => go([...all, ''])} title="One more chat" aria-label="One more chat">+</button>{/if}
				{#if wide && all.length > 1}<button class="ic" onclick={() => close(i)} title="Close this chat" aria-label="Close this chat">×</button>{/if}
			{/snippet}
			<section class:off={typing >= 0 && typing !== i} style:order={i * 2} style:flex-grow={typing >= 0 ? 1 : i ? 1 - share : share} ontouchstart={touch} ontouchend={(e) => swipe(e, i)} aria-label="Chat with {h || 'an agent'}">
				{#if h === 'board'}
					<div class="own">
						<div class="left">{@render left()}</div>
						<ClaudePage bind:this={own[i]} onPlace={(id) => place('board', id ? `m${id}` : '')} context={() => PAGE_MARK + '\n' + location.href} hideContext foldInput={!wide} permalinkBase="/claude" pgrst={API}
							getToken={() => session.current?.token ?? null} refreshToken={async () => { await syncAuth(); return session.current?.token ?? null; }}
							isAdmin={() => !!session.current?.is_admin} loginUrl="/login?next=" summaryUrl="/summary" renderers={boardRenderers} title={null} />
					</div>
				{:else}<AgentChat docked fold={!wide} handle={h} at={at.get(h) ?? ''} {jump} onat={(a) => place(h, a)} {left} />{/if}
			</section>
		{/each}
		{#if bar}<div class="bar" role="status"><span>{bar.text}</span><button class="link" onclick={bar.act}>{bar.label}</button><button class="ic" onclick={() => (bar = null)} aria-label="Hide">×</button></div>{/if}
		{#if !wide}
			<!-- svelte-ignore a11y_no_noninteractive_tabindex, a11y_no_noninteractive_element_interactions -->
			<div class="grip" role="separator" aria-orientation="horizontal" aria-label="Move the line between the two chats" aria-valuenow={Math.round(share * 100)}
				tabindex="0" onpointerdown={grab} onpointermove={drag} onpointerup={drop} onpointercancel={drop} onkeydown={nudge}></div>
		{/if}
	</div>
{/if}

<style>
	.chats { position: fixed; left: 0; right: 0; z-index: 1001; display: flex; flex-direction: column; background: var(--line); overflow: hidden;
		/* one look for every chat here: claude-ui's, which is light also when the phone is in dark mode (guy 12-31: black field, dark text) */
		--bg: #f7f9fa; --panel: #ffffff; --ink: #1c2733; --muted: #5b6570; --line: #dfe4e8; --accent: #1e8f4e; --accent-ink: #ffffff; --accent-soft: #eaf6ef; --warn: #c0392b;
		color: var(--ink); color-scheme: light; font-family: system-ui, sans-serif; }
	section { flex: 1 1 0; min-height: 0; min-width: 0; display: flex; flex-direction: column; overflow: hidden; background: var(--panel); }
	.own { position: relative; flex: 1; min-height: 0; display: flex; flex-direction: column; }
	/* ClaudePage sizes itself to the window; here it fills its part, under the picker at the left of its header */
	.own :global(.wrap) { height: 100%; max-width: none; flex: 1; min-height: 0; }
	.own :global(.wrap > header) { padding: 0.2rem 0.3rem; min-height: 2.2rem; justify-content: flex-end; }
	.left { position: absolute; top: 0.25rem; left: 0.4rem; z-index: 2; display: flex; gap: 0.25rem; align-items: center; }
	.ic { background: none; color: inherit; font-size: 1.1rem; line-height: 1; padding: 0.3rem 0.35rem; }
	.bar { position: absolute; left: 50%; top: 2.7rem; transform: translateX(-50%); z-index: 10; display: flex; gap: 0.7rem; align-items: center; white-space: nowrap;
		padding: 0.25rem 0.4rem 0.25rem 0.8rem; border-radius: 999px; background: #1c2733; color: #fff; font-size: 0.85rem; box-shadow: 0 2px 10px rgba(0, 0, 0, 0.3); }
	.bar .link { color: #8fe0ae; }
	.grip { order: 1; flex: none; height: 14px; cursor: row-resize; touch-action: none; display: grid; place-items: center; }
	.grip::after { content: ''; width: 3rem; height: 4px; border-radius: 2px; background: var(--muted); }
	.dragging :global(iframe) { pointer-events: none; }
	/* hidden, not unmounted: the other chat keeps its place and its draft */
	section.off, .typing .grip { display: none; }
	.wide { display: grid; gap: 1px; grid-template-columns: repeat(auto-fit, minmax(min(340px, 100%), 1fr)); grid-auto-rows: minmax(0, 1fr); }
</style>
