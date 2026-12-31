<script lang="ts">
	// Chat with any agent without leaving the board (guy 12-31, #1746; opened from the quick menu). Two tabs:
	//   its own chat: the agent's claude-ui page in a frame, when its site can be framed (/chat-frame)
	//   board messages: the messages between you and the agent as a conversation; works for every agent
	// The board agent's own chat is the dock at the bottom right; this panel sits at the bottom left, full screen on a phone.
	import { api, ago, fmtTime, session, chatUrls, loadChatUrls, pgEl } from '#lib/api.svelte.ts';
	import { every, REFRESH_MS } from '#lib/poll.ts';
	import Md from '#lib/Md.svelte';

	let { handle, onclose }: { handle: string; onclose: () => void } = $props();
	type Msg = { id: number; sender: string; subject: string; body: string; thread_id: number; created_at: string; to_me: boolean; my_read_at: string | null };

	loadChatUrls();
	const url = $derived(chatUrls.map.get(handle) ?? null);
	const host = $derived(url ? new URL(url).host : '');
	let frame = $state<boolean | null>(null);   // null = being checked
	let tab = $state<'own' | 'board'>('board');
	let msgs = $state<Msg[]>([]);
	let loading = $state(true);
	let error = $state('');
	let draft = $state('');
	let fresh = $state(false);                   // "new topic" instead of a reply in the last thread
	let sending = $state(false);
	let list = $state<HTMLElement>();
	let box = $state<HTMLTextAreaElement>();

	$effect(() => {
		const h = handle;
		frame = null; tab = 'board';
		fetch(`/chat-frame?handle=${encodeURIComponent(h)}`, { headers: { Authorization: `Bearer ${session.current?.token}` } })
			.then((r) => (r.ok ? r.json() : { ok: false })).catch(() => ({ ok: false }))
			.then((r: { ok?: boolean }) => { if (h !== handle) return; frame = !!r.ok; if (frame && !draft) tab = 'own'; });
	});

	async function load(h: string) {
		const me = session.current?.handle ?? '';
		try {
			const { data } = await api<Msg[]>(`/messages?select=id,sender,subject,body,thread_id,created_at,to_me,my_read_at&order=id.desc&limit=40&or=${encodeURIComponent(
				`(and(sender.eq.${h},recipients.cs.{${pgEl(me)}}),and(sender.eq.${me},recipients.cs.{${pgEl(h)}}))`)}`);
			if (h !== handle) return;
			const grew = data[0]?.id !== msgs.at(-1)?.id;
			msgs = data.reverse(); error = '';
			if (grew) requestAnimationFrame(() => list?.scrollTo({ top: list.scrollHeight }));
			const unread = data.filter((m) => m.to_me && !m.my_read_at).map((m) => m.id);
			if (unread.length && tab === 'board') api('/rpc/mark_read', { body: { ids: unread } }).catch(() => {});
		} catch (e) { error = (e as Error).message; }
		loading = false;
	}
	$effect(() => {
		const h = handle;
		msgs = []; loading = true; fresh = false;
		void load(h);
		return every(REFRESH_MS, () => void load(h), ['message', 'recipient']);
	});
	$effect(() => { if (tab === 'board' && frame !== null) { box?.focus(); list?.scrollTo({ top: list.scrollHeight }); } });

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

<aside class="chat" aria-label="Chat with {handle}">
	<header>
		<b class="mono">{handle}</b>
		{#if frame}
			<span class="tabs">
				<button class:on={tab === 'own'} onclick={() => (tab = 'own')}>its chat</button>
				<button class:on={tab === 'board'} onclick={() => (tab = 'board')}>board messages</button>
			</span>
		{:else}<span class="muted small">board messages</span>{/if}
		<span class="end">
			{#if url}<a class="small" href={url} target="_blank" rel="noopener" title="{handle}'s own chat, in a new tab">own chat ↗</a>{/if}
			<button class="x" onclick={onclose} aria-label="Close" title="Close">×</button>
		</span>
	</header>
	{#if frame && tab === 'own'}
		<p class="note muted">Empty, or it asks you to sign in? <a href={url} target="_blank" rel="noopener">Sign in at {host} ↗</a>, then reopen this.</p>
		<iframe src={url} title="{handle}'s chat" allow="microphone; clipboard-write; autoplay"></iframe>
	{:else}
		<div class="list" bind:this={list}>
			{#if loading}<p class="muted">Loading…</p>
			{:else if !msgs.length}<p class="muted">No messages between you and {handle} yet.</p>{/if}
			{#each msgs as m, i (m.id)}
				{#if m.thread_id !== msgs[i - 1]?.thread_id}<a class="topic" href="/m/{m.thread_id}" dir="auto">{m.subject}</a>{/if}
				<div class="msg" class:mine={m.sender !== handle} dir="auto">
					<Md text={m.body} literal />
					<a class="when" href="/m/{m.id}" title={fmtTime(m.created_at)}>{ago(m.created_at)}</a>
				</div>
			{/each}
		</div>
		<form onsubmit={(e) => { e.preventDefault(); void send(); }}>
			<textarea bind:this={box} bind:value={draft} rows="3" dir="auto" onkeydown={key} placeholder="Message {handle}… (Ctrl+Enter sends)" aria-label="Message {handle}"></textarea>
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
	@media (max-width: 600px) { .chat { inset: 0; width: auto; height: auto; border-radius: 0; border: 0; z-index: 1001; } }
</style>
