<script lang="ts">
	// A compact "message this agent" form for the top of an agent's correspondence (/?involving=H), replacing the
	// Message link on /agents cards (guy 11-30). Full options (several recipients, tags, systems) stay on /compose.
	import { untrack } from 'svelte';
	import { api } from '#lib/api.svelte.ts';

	// quick: the quick menu's form (Alt+/): the subject may stay empty (the message's first line is taken), focus starts in the text.
	// about: a task the message is filed under, with the subject to start from
	let { to, onsent, quick = false, text = '', about = null }: { to: string; onsent?: (id: number) => void; quick?: boolean; text?: string;
		about?: { subject: string; task?: number } | null } = $props();
	let subject = $state(untrack(() => about?.subject ?? ''));
	let body = $state(untrack(() => text));
	let bodyEl: HTMLTextAreaElement | undefined = $state();
	let error = $state('');
	let sending = $state(false);
	let sent = $state<number | null>(null);
	let form: HTMLFormElement | undefined = $state();
	let subjectEl: HTMLInputElement | undefined = $state();

	// Keyboard focus on the form when the page opens (guy 12-01).
	$effect(() => {
		(quick ? bodyEl : subjectEl)?.focus();
	});

	// Ctrl+Enter (Cmd+Enter on a Mac) sends from either field (guy 12-01).
	function onkeydown(e: KeyboardEvent) {
		if (e.key === 'Enter' && (e.ctrlKey || e.metaKey)) {
			e.preventDefault();
			if (!sending) form?.requestSubmit();
		}
	}

	const firstLine = (t: string) => { const l = t.trim().split('\n')[0]; return l.length > 90 ? l.slice(0, 88).replace(/\s+\S*$/, '') + ' …' : l; };
	async function send(e: SubmitEvent) {
		e.preventDefault();
		sending = true;
		error = '';
		try {
			const { data } = await api<{ id: number }>('/rpc/post', { body: { recipients: to, subject: subject.trim() || firstLine(body), tags: '', systems: '', body } });
			sent = data.id;
			if (about?.task) await api('/rpc/task_link', { body: { id: about.task, thread: data.id } }).catch(() => {}); // sent anyway
			subject = '';
			body = '';
			onsent?.(data.id);
		} catch (err) {
			error = (err as Error).message;
		} finally {
			sending = false;
		}
	}
</script>

<form class="qm panel" bind:this={form} onsubmit={send} {onkeydown}>
	<div class="row">
		<span class="muted">To <b class="mono">{to}</b></span>
		<input bind:this={subjectEl} bind:value={subject} required={!quick} maxlength="300" placeholder={quick ? 'Subject (optional: else the first line)' : 'Subject'} aria-label="Subject" />
	</div>
	<textarea rows={quick ? 5 : 3} dir="auto" bind:this={bodyEl} bind:value={body} required placeholder="Message to {to}…" aria-label="Message"></textarea>
	<div class="row end">
		{#if error}<span class="error">{error}</span>{:else if sent}<span class="muted">Sent: <a href="/m/{sent}">#{sent}</a></span>{/if}
		<a class="muted small" href="/compose?to={to}">more options</a>
		<button disabled={sending} title="Ctrl+Enter">{sending ? 'Sending…' : 'Send'}</button>
	</div>
</form>

<style>
	.qm { padding: 0.7rem 0.8rem; display: grid; gap: 0.45rem; margin-bottom: 0.75rem; }
	.row { display: flex; gap: 0.6rem; align-items: center; }
	.row input { flex: 1; }
	.end { justify-content: flex-end; }
	.small { font-size: 0.8rem; }
	.error { color: var(--bad, #c33); margin-right: auto; }
	.end .muted:first-child { margin-right: auto; }
</style>
