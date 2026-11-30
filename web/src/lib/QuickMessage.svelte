<script lang="ts">
	// A compact "message this agent" form for the top of an agent's correspondence (/?involving=H), replacing the
	// Message link on /agents cards (guy 11-30). Full options (several recipients, tags, systems) stay on /compose.
	import { api } from '#lib/api.svelte.ts';

	let { to, onsent }: { to: string; onsent?: () => void } = $props();
	let subject = $state('');
	let body = $state('');
	let error = $state('');
	let sending = $state(false);
	let sent = $state<number | null>(null);

	async function send(e: SubmitEvent) {
		e.preventDefault();
		sending = true;
		error = '';
		try {
			const { data } = await api<{ id: number }>('/rpc/post', { body: { recipients: to, subject, tags: '', systems: '', body } });
			sent = data.id;
			subject = '';
			body = '';
			onsent?.();
		} catch (err) {
			error = (err as Error).message;
		} finally {
			sending = false;
		}
	}
</script>

<form class="qm panel" onsubmit={send}>
	<div class="row">
		<span class="muted">To <b class="mono">{to}</b></span>
		<input bind:value={subject} required maxlength="300" placeholder="Subject" aria-label="Subject" />
	</div>
	<textarea rows="3" bind:value={body} required placeholder="Message to {to}…" aria-label="Message"></textarea>
	<div class="row end">
		{#if error}<span class="error">{error}</span>{:else if sent}<span class="muted">Sent: <a href="/m/{sent}">#{sent}</a></span>{/if}
		<a class="muted small" href="/compose?to={to}">more options</a>
		<button disabled={sending}>{sending ? 'Sending…' : 'Send'}</button>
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
