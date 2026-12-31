<script lang="ts">
	// QUICK MENU (guy 12-31, #1746), like the tool finder in Google Docs: Alt+/ or Ctrl+K anywhere, or the button in the bar.
	// Type part of an agent's name: message it, chat with it here, open its own chat. Also what fits the open page (task, message,
	// review, doc), every page, "#162/3" or a number to jump, and a search. Keys are matched by position, so a Hebrew layout works.
	import { goto } from '$app/navigation';
	import { page } from '$app/state';
	import { tick } from 'svelte';
	import { api, session } from '#lib/api.svelte.ts';
	import QuickMessage from '#lib/QuickMessage.svelte';

	let { nav, onchat }: { nav: { href: string; label: string; key?: string }[]; onchat: (handle: string) => void } = $props();

	type Who = { handle: string; kind: string; claude_ui_url: string | null; busy: boolean | null };
	type About = { subject: string; task?: number };
	type Item = { id: string; group: string; label: string; note?: string; words: string; name?: string; href?: string; out?: boolean; run?: () => void };

	let dlg = $state<HTMLDialogElement>();
	let input = $state<HTMLInputElement>();
	let open = $state(false);
	let q = $state('');
	let sel = $state(0);
	let agents = $state<Who[]>([]);
	let msg = $state<{ to: string; text: string; about: About | null } | null>(null);
	let sent = $state<number | null>(null);
	let here = $state<Item[]>([]);               // actions for the open page
	let error = $state('');

	const RECENT = 'board.quick.recent';
	const recent = (): string[] => { try { return JSON.parse(localStorage.getItem(RECENT) ?? '[]'); } catch { return []; } };
	const used = (h: string) => { try { localStorage.setItem(RECENT, JSON.stringify([h, ...recent().filter((x) => x !== h)].slice(0, 6))); } catch { /* private mode */ } };

	export function toggle() { if (open) close(); else void show(); }
	async function show() {
		q = ''; sel = 0; msg = null; sent = null; error = ''; open = true;
		await tick();
		if (!dlg?.open) dlg?.showModal();
		input?.focus();
		void context();
		api<Who[]>('/agents?select=handle,kind,claude_ui_url,busy&active=is.true&order=handle')
			.then((r) => (agents = r.data.filter((a) => a.handle !== session.current?.handle))).catch((e) => (error = e.message));
	}
	function close() { open = false; dlg?.close(); }

	function message(to: string, text = '', about: About | null = null) { used(to); sent = null; msg = { to, text, about }; }
	function chat(h: string) {
		used(h); close();
		const own = agents.find((a) => a.handle === h)?.claude_ui_url;
		// the board's own agent lives in the dock: open that (or go to its full page when there is no dock)
		if (own && new URL(own).origin === location.origin) {
			const b = document.querySelector<HTMLElement>('.cui-launch');
			if (b) b.click(); else if (!document.querySelector('.cui-dock')) void goto('/claude');
			return;
		}
		onchat(h);
	}

	// /chats with this agent: added to the chats open there (on a phone it takes the second place), else next to board's
	function beside(h: string): [string, string] {
		const now = page.url.pathname.startsWith('/chats/') ? decodeURIComponent(page.url.pathname.slice(7)).split(',').filter((x) => x && x !== h) : [];
		if (now.length) return [`Add ${h} to these chats`, `/chats/${[...(window.innerWidth >= 900 ? now : now.slice(0, 1)), h].join(',')}`];
		return h === 'board' ? ['Several chats at once', '/chats'] : [`Chat with board and ${h} side by side`, `/chats/board,${h}`];
	}

	// one agent's rows, for its name typed or for the open page (about = what the message is about)
	function rows(h: string, group: string, about: About | null = null, text = ''): Item[] {
		const a = agents.find((x) => x.handle === h), on = about ? ` about ${about.subject.split(':')[0]}` : '';
		const w = (verbs: string) => `${h} ${h.replace(/[-_.]/g, ' ')} ${verbs}`;
		return [
			{ id: `${group}m-${h}`, group, name: h, label: `Message ${h}${on}`, note: text ? `“${text}”` : undefined, words: w('message send write msg'), run: () => message(h, text, about) },
			{ id: `${group}c-${h}`, group, name: h, label: `Chat with ${h} here`, note: a?.busy ? 'working now' : undefined, words: w('chat talk here'), run: () => chat(h) },
			...(session.current?.is_admin ? [{ id: `${group}t-${h}`, group, name: h, label: beside(h)[0], words: w('add side by side both two chats chat'), href: beside(h)[1] }] : []),
			...(a?.claude_ui_url ? [{ id: `${group}o-${h}`, group, name: h, label: `Open ${h}${h.endsWith('s') ? '’' : '’s'} own chat`, note: 'new tab', words: w('open chat tab session claude'), href: a.claude_ui_url, out: true }] : []),
			{ id: `${group}h-${h}`, group, name: h, label: `Correspondence with ${h}`, words: w('correspondence messages history threads'), href: `/?involving=${h}` }
		];
	}

	async function context() {
		const path = page.url.pathname, out: Item[] = [], G = 'This page';
		const focus = (css: string) => () => { close(); const el = [...document.querySelectorAll<HTMLElement>(css)].find((x) => x.offsetParent); el?.scrollIntoView({ block: 'center' }); el?.focus(); };
		const about = (h: string | null | undefined, a: About) => { if (h && h !== session.current?.handle) out.push(...rows(h, G, a).slice(0, 2)); };
		const at = (re: RegExp) => re.exec(path)?.[1];
		let x: string | undefined;
		try {
			if ((x = at(/^\/tasks\/(\d.*?)\/?$/))) {
				const id = Number((await api('/rpc/task_id', { body: { ref: x } })).data);
				const t = (await api<{ assignee: string | null; title: string; path: string }[]>(`/tasks?id=eq.${id}&select=assignee,title,path`)).data[0];
				if (t) { out.push({ id: 'note', group: G, label: 'Add a note to this task', words: 'add note comment task answer', run: focus('main textarea') }); about(t.assignee, { subject: `#${t.path}: ${t.title}`.slice(0, 250), task: id }); }
			} else if ((x = at(/^\/m\/(\d+)/))) {
				const m = (await api<{ sender: string; subject: string }[]>(`/messages?id=eq.${x}&select=sender,subject`)).data[0];
				out.push({ id: 'reply', group: G, label: 'Reply in this thread', words: 'reply answer thread', run: focus('#reply') });
				if (m) about(m.sender, { subject: `#${x}: ${m.subject.replace(/^(Re: )+/, '')}`.slice(0, 250) });
			} else if ((x = at(/^\/reviews\/(\d+)/))) {
				const r = (await api<{ agent: string; title: string }[]>(`/reviews?id=eq.${x}&select=agent,title`)).data[0];
				if (r) about(r.agent, { subject: `review ${x}: ${r.title}`.slice(0, 250) });
			} else {
				const h = page.url.searchParams.get('involving') || page.url.searchParams.get('from') || at(/^\/summary\/([^/]+)/);
				if (h && h !== session.current?.handle) out.push(...rows(h, G).slice(0, 3));
			}
		} catch { /* the page's own error is on the page */ }
		if ([...document.querySelectorAll<HTMLElement>('input[data-filter]')].some((e) => e.offsetParent)) out.push({ id: 'filter', group: G, label: 'Filter this page', note: '/', words: 'filter find page', run: focus('input[data-filter]') });
		out.push({ id: 'copy', group: G, label: 'Copy this page’s link', words: 'copy link url share', run: () => { void navigator.clipboard?.writeText(location.href); close(); } });
		if (path === page.url.pathname) here = out;
	}

	const pages = $derived(nav.map((n): Item => ({ id: 'p' + n.href, group: 'Go to', label: n.label, note: n.key ? `Alt+${n.key.toUpperCase()}` : undefined,
		words: `go ${n.label} ${n.href === '/compose' ? 'new message write' : ''}`, href: n.href })));

	// a Hebrew layout left on: the same keys read as Latin letters
	const HE: Record<string, string> = Object.fromEntries([...'קראטוןםפשדגכעיחלךףזסבהנמצתץ'].map((c, i) => [c, 'ertyuiopasdfghjkl;zxcvbnm,.'[i]]));
	const latin = (s: string) => (/[א-ת]/.test(s) ? [...s].map((c) => HE[c] ?? (c === "'" ? 'w' : c)).join('') : s);
	const score = (it: Item, toks: string[]) => {
		const ws = it.words.toLowerCase().split(/\s+/);
		let s = 0;
		for (const t of toks) {
			const best = Math.min(...ws.map((w) => (w === t ? 0 : w.startsWith(t) ? 1 : w.includes(t) ? 3 : 99)));
			if (best === 99) return -1;
			s += best;
		}
		return s;
	};

	const items = $derived.by((): Item[] => {
		const raw = q.trim();
		if (!raw) return [...here, ...recent().filter((h) => agents.some((a) => a.handle === h)).slice(0, 3).flatMap((h) => rows(h, 'Recent').slice(0, 2)), ...pages];
		// "flights: text" = a message to flights with that text
		const direct = /^@?([\w.-]+)\s*:\s*(\S[\s\S]*)$/.exec(raw);
		if (direct) {
			const h = direct[1].toLowerCase(), hit = agents.find((a) => a.handle === h) ?? agents.find((a) => a.handle.startsWith(h));
			if (hit) return rows(hit.handle, 'Agents', null, direct[2]).slice(0, 1);
		}
		const out: Item[] = [];
		const num = /^[#!]?(\d+(?:\/\d+)*)\/?$/.exec(raw)?.[1];
		if (num) {
			out.push({ id: 'jt', group: 'Jump', label: `Task #${num}`, words: '', href: `/tasks/${num}` });
			if (!num.includes('/')) out.push({ id: 'jm', group: 'Jump', label: `Message #${num}`, words: '', href: `/m/${num}` }, { id: 'jr', group: 'Jump', label: `Review ${num}`, words: '', href: `/reviews/${num}` });
			if (raw.startsWith('!')) out.unshift(out.pop()!);
		}
		const toks = latin(raw).toLowerCase().replace(/^@/, '').split(/\s+/).filter(Boolean);
		const hits = [...here, ...agents.flatMap((a) => rows(a.handle, 'Agents')), ...pages].map((it, i) => ({ it, i, s: score(it, toks) })).filter((x) => x.s >= 0);
		hits.sort((a, b) => a.s - b.s || a.i - b.i);
		out.push(...hits.slice(0, 24).map((x) => x.it));
		out.push({ id: 'search', group: 'Search', label: `Search messages for “${raw}”`, words: '', href: `/?q=${encodeURIComponent(raw)}` });
		return out;
	});
	$effect(() => { void q; sel = 0; });
	$effect(() => { if (open && !msg) document.getElementById(`qm-${sel}`)?.scrollIntoView({ block: 'nearest' }); });

	function pick(it: Item | undefined, tab = false) {
		if (!it) return;
		if (it.run) return it.run();
		if (it.name) used(it.name);
		close();
		if (it.out || tab) window.open(it.href, '_blank', 'noopener'); else void goto(it.href!);
	}
	function click(e: MouseEvent, it: Item) {
		if (it.href && (e.ctrlKey || e.metaKey || e.shiftKey || e.button)) return; // the browser's own new tab
		e.preventDefault(); pick(it);
	}
	function listKey(e: KeyboardEvent) {
		const n = items.length;
		if (e.key === 'ArrowDown' || (e.key === 'Tab' && !e.shiftKey)) { e.preventDefault(); sel = (sel + 1) % n; }
		else if (e.key === 'ArrowUp' || e.key === 'Tab') { e.preventDefault(); sel = (sel - 1 + n) % n; }
		else if (e.key === 'Enter' && !e.isComposing) { e.preventDefault(); pick(items[sel], e.ctrlKey || e.metaKey); }
	}
	function windowKey(e: KeyboardEvent) {
		if (!session.current || e.shiftKey || !((e.code === 'Slash' && e.altKey && !e.ctrlKey && !e.metaKey) || (e.code === 'KeyK' && (e.ctrlKey || e.metaKey) && !e.altKey))) return;
		e.preventDefault(); e.stopPropagation(); toggle();
	}
	async function back() { msg = null; sent = null; await tick(); input?.focus(); }
</script>

<svelte:window onkeydowncapture={windowKey} />

<!-- Esc closes; from the message form it goes back to the list first -->
<dialog bind:this={dlg} aria-label="Quick menu" onclose={() => (open = false)} oncancel={(e) => { if (msg) { e.preventDefault(); void back(); } }}
	onclick={(e) => { if (e.target === dlg) close(); }}>
	{#if open}
		<div class="in">
			{#if msg}
				<div class="top"><button class="link" onclick={back}>← menu</button>{#if sent}<span class="muted">Sent as <a href="/m/{sent}" onclick={close}>#{sent}</a></span>
					<button class="link" onclick={() => chat(msg!.to)}>chat with {msg.to} here</button>{/if}</div>
				<QuickMessage quick to={msg.to} text={msg.text} about={msg.about} onsent={(id) => (sent = id)} />
			{:else}
				<input bind:this={input} bind:value={q} onkeydown={listKey} placeholder="Agent, page, #task…  e.g. flights" aria-label="Quick menu" role="combobox"
					aria-expanded="true" aria-controls="qm-list" aria-activedescendant="qm-{sel}" autocomplete="off" spellcheck="false" dir="auto" />
				{#if error}<p class="error">{error}</p>{/if}
				<div class="list" id="qm-list" role="listbox">
					{#each items as it, i (it.id)}
						{#if it.group !== items[i - 1]?.group}<div class="group">{it.group}</div>{/if}
						<!-- svelte-ignore a11y_no_static_element_interactions -->
						<svelte:element this={it.href ? 'a' : 'button'} id="qm-{i}" class="it" class:on={i === sel} role="option" aria-selected={i === sel} tabindex="-1"
							href={it.href} target={it.out ? '_blank' : undefined} rel={it.out ? 'noopener' : undefined}
							onclick={(e: MouseEvent) => click(e, it)} onmousemove={() => (sel = i)}>
							<span class="lb">{it.label}{it.out ? ' ↗' : ''}</span>{#if it.note}<span class="nt" dir="auto">{it.note}</span>{/if}
						</svelte:element>
					{/each}
				</div>
				<p class="foot muted">↑ ↓ choose · Enter opens · Ctrl+Enter in a new tab · <b>flights: text</b> writes to flights · Esc closes</p>
			{/if}
		</div>
	{/if}
</dialog>

<style>
	dialog { width: min(620px, calc(100vw - 1.2rem)); max-width: none; margin: 9vh auto auto; padding: 0; border: 1px solid var(--line); border-radius: 12px;
		background: var(--panel); color: var(--ink); box-shadow: 0 12px 44px rgba(0, 0, 0, 0.35); }
	dialog::backdrop { background: rgba(0, 0, 0, 0.28); }
	.in { padding: 0.6rem; }
	.in > input { font-size: 1.05rem; }
	.list { max-height: min(56vh, 30rem); overflow-y: auto; margin-top: 0.4rem; }
	.group { font-size: 0.7rem; color: var(--muted); padding: 0.45rem 0.6rem 0.1rem; }
	.it { display: flex; width: 100%; justify-content: space-between; align-items: baseline; gap: 1rem; padding: 0.4rem 0.6rem; border-radius: 6px; background: none;
		color: var(--ink); font-weight: 500; text-align: left; text-decoration: none; }
	.it.on { background: var(--accent-soft); }
	.lb { overflow-wrap: anywhere; }
	.nt { color: var(--muted); font-size: 0.78rem; font-weight: 400; max-width: 50%; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
	.foot { margin: 0.45rem 0.6rem 0; font-size: 0.72rem; }
	.top { display: flex; gap: 1rem; padding: 0 0.2rem 0.5rem; }
	.error { margin: 0.4rem 0.6rem 0; }
	@media (max-width: 600px) { dialog { margin-top: 0.6rem; } .it { padding-block: 0.6rem; } .foot { display: none; } }
</style>
