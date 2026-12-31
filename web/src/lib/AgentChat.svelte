<script module lang="ts">
	export const drafts = new Map<string, string>(); // unsent text per agent, while the tab is open
</script>

<script lang="ts">
	// Chat with any agent without leaving the board (guy 12-31, #1746; opened from the quick menu). Two tabs:
	//   its own chat: the agent's claude-ui page in a frame, when its site can be framed (/chat-frame)
	//   board messages: the messages between you and the agent as a conversation; works for every agent
	// docked: one of the chats on /chats (#1750); left = its picker and buttons, in the header.
	// The board agent's own chat is the dock at the bottom right; this panel sits at the bottom left, full screen on a phone.
	import { api, ago, fmtTime, session, chatUrls, loadChatUrls, pgEl } from '#lib/api.svelte.ts';
	import { every, REFRESH_MS } from '#lib/poll.ts';
	import type { Snippet } from 'svelte';
	import { untrack } from 'svelte';
	import Attachments, { type Attachment } from '#lib/Attachments.svelte';
	import Md from '#lib/Md.svelte';

	let { handle, onclose, docked = false, fold = false, at = '', jump = 0, onat, left }: { handle: string; onclose?: () => void; docked?: boolean; fold?: boolean;
		/** where to open it (/chats keeps this in its URL): m123 = a message of its own chat, 123 = a board message, messages = the board messages; a new jump number goes there again */
		at?: string; jump?: number; onat?: (at: string) => void; left?: Snippet } = $props();
	const NOTE = 'board.chat.note';
	let note = $state(!localStorage.getItem(NOTE));
	const hideNote = () => { note = false; localStorage.setItem(NOTE, '1'); };
	type Msg = { id: number; sender: string; subject: string; body: string; thread_id: number; created_at: string; to_me: boolean; my_read_at: string | null };

	loadChatUrls();
	const url = $derived(chatUrls.map.get(handle) ?? null);
	const host = $derived(url ? new URL(url).host : '');
	let frame = $state<boolean | null>(null);   // null = being checked
	let tab = $state<'own' | 'board'>('board');
	let msgs = $state<Msg[]>([]);
	let files = $state<Attachment[]>([]);
	let loading = $state(true);
	let error = $state('');
	// svelte-ignore state_referenced_locally
	let draft = $state(drafts.get(handle) ?? '');
	$effect(() => { drafts.set(handle, draft); });
	let fresh = $state(false);                   // "new topic" instead of a reply in the last thread
	let sending = $state(false);
	let list = $state<HTMLElement>();
	let box = $state<HTMLTextAreaElement>();

	$effect(() => {
		const h = handle;
		frame = null; tab = 'board';
		if (!h) return;
		fetch(`/chat-frame?handle=${encodeURIComponent(h)}`, { headers: { Authorization: `Bearer ${session.current?.token}` } })
			.then((r) => (r.ok ? r.json() : { ok: false })).catch(() => ({ ok: false }))
			.then((r: { ok?: boolean }) => { if (h !== handle) return; frame = !!r.ok; if (frame && !draft && !/^(\d+|messages)$/.test(untrack(() => at))) tab = 'own'; });
	});

	// WHERE THE READER IS, for the page's URL, and going to a given place
	let src = $state<string | null>(null);       // the frame's address: only a jump changes it, never the reader's scrolling
	let frameEl = $state<HTMLIFrameElement>();
	let ownAt = '';
	let extra = $state(0);                       // the board message to show: also one that isn't between the two, and everything after it
	let goal = 0;
	$effect(() => {
		void jump; const u = url;
		untrack(() => {
			if (/^\d+$/.test(at)) { goal = extra = Number(at); tab = 'board'; void load(handle); }
			else { extra = 0; if (at === 'messages') tab = 'board'; else if (at && frame) tab = 'own'; }
			src = u && (/^m\d+$/.test(at) ? `${u}#${at}` : src ?? u);
			if (/^m\d+$/.test(at)) ownAt = at;
		});
	});
	const plain = () => (frame ? 'messages' : '');
	function told(e: MessageEvent) {             // claude-ui in the frame says which message is at the top
		if (!frameEl || e.source !== frameEl.contentWindow || !url || e.origin !== new URL(url).origin || e.data?.cui !== 'place') return;
		ownAt = Number.isInteger(e.data.id) ? `m${e.data.id}` : '';
		if (tab === 'own') onat?.(ownAt);
	}
	let placeT: ReturnType<typeof setTimeout> | undefined;
	let atEnd = true;                            // a picture that loads below must not push the newest message out of view
	function scrolled() {
		if (list) atEnd = list.scrollHeight - list.scrollTop - list.clientHeight < 80;
		clearTimeout(placeT);
		placeT = setTimeout(() => {
			if (!list || loading || goal) return;
			const y = list.getBoundingClientRect().top;
			const top = list.scrollHeight - list.scrollTop - list.clientHeight < 80 ? null : [...list.querySelectorAll<HTMLElement>('.msg')].find((x) => x.getBoundingClientRect().bottom > y + 4);
			const asked = extra ? list.querySelector(`[data-id="${extra}"]`)?.getBoundingClientRect() : null; // at the end, but the one it was opened at is still in view
			onat?.(top?.dataset.id ?? (asked && asked.bottom > y ? String(extra) : plain()));
		}, 250);
	}
	function show(t: 'own' | 'board') { tab = t; onat?.(t === 'own' ? ownAt : plain()); }

	async function load(h: string) {
		const me = session.current?.handle ?? '';
		try {
			const { data } = await api<Msg[]>(`/messages?select=id,sender,subject,body,thread_id,created_at,to_me,my_read_at&order=id.desc&limit=${extra ? 400 : 40}${extra ? `&id=gte.${extra}` : ''}&or=${encodeURIComponent(
				`(${extra ? `id.eq.${extra},` : ''}and(sender.eq.${h},recipients.cs.{${pgEl(me)}}),and(sender.eq.${me},recipients.cs.{${pgEl(h)}}))`)}`);
			if (h !== handle) return;
			const had = msgs.length;
			const grew = data[0]?.id !== msgs.at(-1)?.id;
			msgs = data.reverse(); error = '';
			if (grew && data.length) api<Attachment[]>(`/attachments?message_id=in.(${data.map((m) => m.id)})&order=id`).then((r) => { if (h === handle) files = r.data; }).catch(() => {});
			const low = !list || !had || list.scrollHeight - list.scrollTop - list.clientHeight < 80; // someone reading further up stays there
			if (goal || (grew && low)) requestAnimationFrame(() => {
				const el = goal ? list?.querySelector(`[data-id="${goal}"]`) : null;
				if (el && list) list.scrollTop += el.getBoundingClientRect().top - list.getBoundingClientRect().top - 4; else list?.scrollTo({ top: list.scrollHeight });
				goal = 0;
			});
			const unread = data.filter((m) => m.to_me && !m.my_read_at).map((m) => m.id);
			if (unread.length && tab === 'board') api('/rpc/mark_read', { body: { ids: unread } }).catch(() => {});
		} catch (e) { error = (e as Error).message; }
		loading = false;
	}
	$effect(() => {
		const h = handle;
		msgs = []; loading = !!h; fresh = false;
		if (!h) return;
		void load(h);
		return every(REFRESH_MS, () => void load(h), ['message', 'recipient']);
	});
	$effect(() => { if (tab === 'board' && frame !== null) { if (!docked) box?.focus(); if (!untrack(() => goal || extra)) list?.scrollTo({ top: list.scrollHeight }); } });

	// fold (a phone with two chats): the input shows only while it is used, else a round ✎ button over the messages
	let writing = $state(false);
	let form = $state<HTMLFormElement>();
	const folded = $derived(fold && !writing && !sending && !error);
	function unfold() { writing = true; form?.classList.remove('folded'); box?.focus({ preventScroll: true }); } // within the tap, or iOS keeps the keyboard shut
	const maybeFold = () => setTimeout(() => { if (!form?.contains(document.activeElement)) writing = false; }, 250);
	$effect(() => {
		if (!list) return;
		let h = list.clientHeight;
		const ro = new ResizeObserver(() => { if (!list) return; const low = list.scrollHeight - list.scrollTop - h < 80; h = list.clientHeight; if (low) list.scrollTop = list.scrollHeight; });
		ro.observe(list);
		return () => ro.disconnect();
	});

	const last = $derived(msgs.at(-1));
	// a reply when the last exchange is less than a day old, else a new thread
	const replies = $derived(!fresh && !!last && Date.now() - new Date(last.created_at).getTime() < 864e5);

	async function send() {
		const body = draft.trim();
		if (!body || sending) return;
		sending = true; error = '';
		try {
			const line = body.split('\n')[0];
			await api('/rpc/post', { body: replies ? { reply_to: last!.id, body, recipients: handle, tags: '', systems: '' }
				: { subject: line.length > 90 ? line.slice(0, 88) + ' …' : line, body, recipients: handle, tags: '', systems: '' } });
			draft = ''; fresh = false;
			await load(handle);
		} catch (e) { error = (e as Error).message; }
		sending = false;
	}
	const key = (e: KeyboardEvent) => { if (e.key === 'Enter' && (e.ctrlKey || e.metaKey)) { e.preventDefault(); void send(); } };
</script>

<svelte:window onmessage={told} />

<aside class="chat" class:docked aria-label="Chat with {handle}">
	<header>
		{#if left}{@render left()}{:else}<b class="mono">{handle}</b>{/if}
		{#if frame}
			<span class="tabs">
				<button class:on={tab === 'own'} onclick={() => show('own')}>{docked ? 'chat' : 'its chat'}</button>
				<button class:on={tab === 'board'} onclick={() => show('board')}>{docked ? 'messages' : 'board messages'}</button>
			</span>
		{:else}<span class="muted small">board messages</span>{/if}
		<span class="end">
			{#if url}<a class="small" href={url} target="_blank" rel="noopener" title="{handle}'s own chat, in a new tab">{docked ? '↗' : 'own chat ↗'}</a>{/if}
			{#if !docked}<a class="small" href="/chats/board,{handle}" title="This chat next to board's, on one screen">side by side</a>{/if}
			{#if onclose}<button class="x" onclick={onclose} aria-label="Close" title="Close">×</button>{/if}
		</span>
	</header>
	{#if frame && tab === 'own'}
		{#if note}<p class="note muted">Empty, or it asks you to sign in? <a href={url} target="_blank" rel="noopener">Sign in at {host} ↗</a>, then reopen this. <button class="link" onclick={hideNote}>Hide this</button></p>{/if}
		<iframe bind:this={frameEl} {src} title="{handle}'s chat" allow="microphone; clipboard-write; autoplay"></iframe>
	{:else}
		<div class="list" bind:this={list} onscroll={scrolled} onloadcapture={() => { if (atEnd && list) list.scrollTop = list.scrollHeight; }}>
			{#if !handle}<p class="muted">Choose an agent above.</p>
			{:else if loading}<p class="muted">Loading…</p>
			{:else if !msgs.length}<p class="muted">No messages between you and {handle} yet.</p>{/if}
			{#each msgs as m, i (m.id)}
				{#if m.thread_id !== msgs[i - 1]?.thread_id}<a class="topic" href="/m/{m.thread_id}" dir="auto">{m.subject}</a>{/if}
				<div class="msg" class:mine={m.sender === session.current?.handle} data-id={m.id} dir="auto">
					{#if m.sender !== handle && m.sender !== session.current?.handle}<b class="small">{m.sender}</b>{/if}
					<Md text={m.body} literal />
					<Attachments items={files.filter((f) => f.message_id === m.id)} />
					<a class="when" href="/m/{m.id}" title={fmtTime(m.created_at)}>{ago(m.created_at)}</a>
				</div>
			{/each}
		</div>
		{#if folded && handle}<button class="write" class:has={!!draft} onclick={unfold} title="Write to {handle}" aria-label="Write to {handle}">✎</button>{/if}
		<form class:folded bind:this={form} onfocusin={() => (writing = true)} onfocusout={maybeFold} onsubmit={(e) => { e.preventDefault(); void send(); }}>
			<textarea bind:this={box} bind:value={draft} rows={docked ? 1 : 3} disabled={!handle} dir="auto" onkeydown={key} placeholder="Message {handle}… (Ctrl+Enter sends)" aria-label="Message {handle}"></textarea>
			<div class="row">
				{#if error}<span class="error">{error}</span>
				{:else if last && replies}<span class="muted small">reply in <a href="/m/{last.thread_id}">#{last.thread_id}</a> · <button type="button" class="link" onclick={() => (fresh = true)}>new topic</button></span>
				{:else}<span class="muted small">starts a new thread</span>{/if}
				<button disabled={sending || !draft.trim()}>{sending ? 'Sending…' : 'Send'}</button>
			</div>
		</form>
	{/if}
</aside>

<style>
	.chat { position: fixed; left: 1.1rem; bottom: 1.1rem; z-index: 999; width: min(460px, calc(100vw - 2.2rem)); height: min(700px, calc(100dvh - 5rem));
		display: flex; flex-direction: column; background: var(--panel); border: 1px solid var(--line); border-radius: 12px; overflow: hidden;
		box-shadow: 0 8px 30px rgba(0, 0, 0, 0.28); }
	header { display: flex; align-items: center; gap: 0.6rem; padding: 0.4rem 0.6rem; border-bottom: 1px solid var(--line); white-space: nowrap; }
	header b { overflow: hidden; text-overflow: ellipsis; }
	.end { margin-left: auto; display: flex; gap: 0.6rem; align-items: center; }
	.tabs { display: flex; gap: 0.2rem; }
	.tabs button { background: none; color: var(--muted); font-size: 0.8rem; font-weight: 500; padding: 0.15rem 0.45rem; }
	.tabs button.on { background: var(--accent-soft); color: var(--accent); }
	.x { background: none; color: var(--muted); font-size: 1.3rem; line-height: 1; padding: 0.1rem 0.4rem; }
	.small { font-size: 0.8rem; }
	.note { margin: 0; padding: 0.2rem 0.6rem; font-size: 0.72rem; border-bottom: 1px solid var(--line); }
	iframe { flex: 1; width: 100%; border: 0; background: #fff; }
	.list { flex: 1; overflow-y: auto; padding: 0.6rem; display: flex; flex-direction: column; gap: 0.4rem; }
	.topic { align-self: center; max-width: 95%; font-size: 0.75rem; color: var(--muted); text-align: center; margin-top: 0.4rem; }
	.msg { align-self: flex-start; flex: none; max-width: 90%; background: var(--bg); border: 1px solid var(--line); border-radius: 10px; padding: 0.35rem 0.6rem;
		font-size: 0.88rem; overflow-wrap: anywhere; }
	.msg.mine { align-self: flex-end; background: var(--accent-soft); }
	.when { display: block; font-size: 0.68rem; color: var(--muted); text-align: right; }
	form { border-top: 1px solid var(--line); padding: 0.5rem; display: grid; gap: 0.35rem; }
	form textarea { font-family: var(--sans); }
	.row { display: flex; align-items: center; justify-content: space-between; gap: 0.6rem; }
	.row button:not(.link) { padding: 0.3rem 0.9rem; }
	.chat.docked { position: relative; inset: auto; width: auto; height: auto; flex: 1; min-height: 0; border: 0; border-radius: 0; box-shadow: none; }
	form.folded { display: none; }
	.write { position: absolute; right: 0.6rem; bottom: 0.6rem; z-index: 5; width: 2.7rem; height: 2.7rem; border-radius: 50%; padding: 0;
		background: #1e8f4e; color: #fff; font-size: 1.25rem; line-height: 1; box-shadow: 0 2px 8px rgba(0, 0, 0, 0.3); }
	.write.has::after { content: ''; position: absolute; top: 0.1rem; right: 0.1rem; width: 0.6rem; height: 0.6rem; border-radius: 50%; background: #e0a800; }
	/* the same look as claude-ui's chat beside it */
	.docked .list { background: var(--bg); gap: 0.5rem; }
	.docked .msg { max-width: 100%; background: var(--panel); border-radius: 14px; border-top-left-radius: 4px; padding: 0.5rem 0.65rem; font-size: 0.95rem; line-height: 1.45; }
	.docked .msg.mine { max-width: 88%; background: #1e8f4e; border-color: #1e8f4e; color: #fff; border-radius: 14px; border-top-right-radius: 4px; }
	.docked .msg.mine .when, .docked .msg.mine :global(a) { color: #e3f4ea; }
	.docked textarea { border-radius: 16px; padding: 0.5rem 0.9rem; resize: none; background: #fff; color: #1c2733; }
	.docked .row button:not(.link) { border-radius: 999px; }
	.docked header { padding: 0.2rem 0.5rem; gap: 0.4rem; }
	.docked form { padding: 0.3rem 0.5rem; }
	.docked textarea { font-size: 1rem; field-sizing: content; max-height: 30dvh; } /* 16 px: iOS zooms into smaller fields */
	.note .link { font-size: inherit; }
	@media (max-width: 600px) { .chat:not(.docked) { inset: 0; width: auto; height: auto; border-radius: 0; border: 0; z-index: 1001; } }
</style>
