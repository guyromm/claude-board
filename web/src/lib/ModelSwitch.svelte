<script lang="ts">
	// SWITCH AN AGENT'S MODEL FROM /agents (guy 12-11): queues kind 'model' (api.send_session_input); the agent's watcher
	// (v45+) types "/model <id>" into its idle input line and reports back (api.input_requests). The chip shows the new
	// model after the session's next reply.
	import { api, type Agent } from '#lib/api.svelte.ts';

	type Req = { id: number; kind: string; value: string | null; state: string; message: string | null };
	let { agent, onchange }: { agent: Agent; onchange?: () => void } = $props();

	const MODELS = [
		{ id: 'claude-opus-5-5', label: 'Opus 5.5' },
		{ id: 'claude-fable-5-2', label: 'Fable 5.2' },
		{ id: 'claude-sonnet-5-5', label: 'Sonnet 5.5' },
		{ id: 'claude-haiku-5-5', label: 'Haiku 5.5' }
	];
	let pick = $state('claude-opus-5-5'), busy = $state(false), err = $state('');
	let last = $state<Req | null>(null);
	const tooOld = $derived((agent.watcher_version ?? 0) < 45);

	async function poll() {
		try {
			const r = await api<Req[]>(`/input_requests?handle=eq.${encodeURIComponent(agent.handle)}&kind=eq.model&order=id.desc&limit=1`);
			// reload the agents list only when a request CHANGES to done: firing on every poll that finds an old 'done'
			// made each reload re-poll every card, which reloaded again: an endless loop in admins' tabs (guy's Firefox, 12-16)
			const prev = last;
			last = r.data[0] ?? null;
			if (prev && last && prev.id === last.id && prev.state !== 'done' && last.state === 'done') onchange?.();
		} catch { /* not admin or offline */ }
	}
	$effect(() => {
		void agent.handle; poll();
		const t = setInterval(() => { if (last?.state === 'queued' || last?.state === 'sent') poll(); }, 3000);
		return () => clearInterval(t);
	});
	async function send() {
		busy = true; err = '';
		try { await api('/rpc/send_session_input', { body: { handle: agent.handle, kind: 'model', value: pick } }); await poll(); }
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
		</select>
		<button class="small" onclick={send} disabled={busy}>switch</button>
		{#if last}<span class="muted small" title={last.message ?? ''}>{last.value}: {last.state}{last.state === 'failed' && last.message ? ` (${last.message})` : ''}</span>{/if}
		{#if err}<span class="err small">{err}</span>{/if}
	{/if}
</span>

<style>
	.ms { display: inline-flex; gap: 0.3rem; align-items: center; flex-wrap: wrap; }
	.ms select { font-size: 0.8rem; padding: 0 0.2rem; }
	.err { color: #c62828; }
</style>
