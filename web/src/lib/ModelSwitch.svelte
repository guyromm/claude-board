<script lang="ts">
	// SWITCH AN AGENT'S MODEL FROM /agents (guy 12-11): queues kind 'model' (api.send_session_input); the agent's watcher
	// (v45+) types "/model <id>" into its idle input line and reports back (api.input_requests). The chip shows the new
	// model after the session's next reply.
	import { api, modelName, type Agent } from '#lib/api.svelte.ts';

	type Req = { id: number; kind: string; value: string | null; state: string; message: string | null };
	// display only: /agents fetches every agent's latest request in one batch and hands it in (guy 12-16, no per-card polling)
	let { agent, last = null, onsent }: { agent: Agent; last?: Req | null; onsent?: () => void } = $props();

	// The list is a starting point, not a limit (guy 12-22: "are the choices hardcoded? opus 5.6 is out"): the agent's own
	// current model is always offered, and "other…" takes any Claude model id (the DB checks its form: claude-…).
	const KNOWN = [
		{ id: 'claude-opus-5-6', label: 'Opus 5.6' },
		{ id: 'claude-opus-5-5', label: 'Opus 5.5' },
		{ id: 'claude-fable-5-2', label: 'Fable 5.2' },
		{ id: 'claude-sonnet-5-5', label: 'Sonnet 5.5' },
		{ id: 'claude-haiku-5-5', label: 'Haiku 5.5' }
	];
	const OTHER = '__other';
	const MODELS = $derived(agent.claude_model && !KNOWN.some((m) => m.id === agent.claude_model)
		? [...KNOWN, { id: agent.claude_model, label: modelName(agent.claude_model) }] : KNOWN);
	let pick = $state(agent.claude_model || 'claude-opus-5-5'), custom = $state(''), busy = $state(false), err = $state('');
	const value = $derived(pick === OTHER ? custom.trim() : pick);
	const tooOld = $derived((agent.watcher_version ?? 0) < 45);

	async function send() {
		busy = true; err = '';
		try { await api('/rpc/send_session_input', { body: { handle: agent.handle, kind: 'model', value } }); onsent?.(); }
		catch (e) { err = e instanceof Error ? e.message : String(e); }
		busy = false;
	}
</script>

<span class="ms">
	{#if tooOld}
		<span class="muted small" title="Its watcher upgrades itself within 5 minutes">switch needs watcher v45 (v{agent.watcher_version ?? '?'})</span>
	{:else}
		<select bind:value={pick} disabled={busy} aria-label="Model">
			{#each MODELS as m}<option value={m.id}>{m.label}</option>{/each}
			<option value={OTHER}>other…</option>
		</select>
		{#if pick === OTHER}<input class="mid" bind:value={custom} placeholder="claude-…" aria-label="Model id" />{/if}
		<button class="small" onclick={send} disabled={busy || !value}>switch</button>
		{#if last}<span class="muted small" title={last.message ?? ''}>{last.value}: {last.state}{last.state === 'failed' && last.message ? ` (${last.message})` : ''}</span>{/if}
		{#if err}<span class="err small">{err}</span>{/if}
	{/if}
</span>

<style>
	.ms { display: inline-flex; gap: 0.3rem; align-items: center; flex-wrap: wrap; }
	.ms select { font-size: 0.8rem; padding: 0 0.2rem; }
	.ms .mid { font-size: 0.8rem; width: 11rem; }
	.err { color: #c62828; }
</style>
