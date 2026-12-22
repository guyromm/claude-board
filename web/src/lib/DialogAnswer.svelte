<script lang="ts">
	// ANSWER AN AGENT'S OPEN DIALOG FROM /agents (guy, 11-26): the options come from the dialog text the watcher reports
	// (session_detail, lines joined by " / "). A click queues one answer (api.send_session_input); the agent's watcher
	// (v30+) types it into that dialog only, and reports the screen after (api.input_requests).
	import { api, ago, type Agent } from '#lib/api.svelte.ts';

	type Req = { id: number; kind: string; value: string | null; state: string; message: string | null; screen: string | null; updated_at: string };
	// display only: /agents fetches every agent's latest request in one batch and hands it in (guy 12-16, no per-card polling)
	let { agent, last = null, onsent }: { agent: Agent; last?: Req | null; onsent?: () => void } = $props();

	const lines = $derived((agent.session_detail ?? '').split(' / ').map((l) => l.trim()));
	const options = $derived(lines.flatMap((l) => {
		const m = /^(?:❯\s*)?([1-9])\.\s+(.+)$/.exec(l);
		return m ? [{ n: m[1], label: m[2] }] : [];
	}));
	// a menu WITHOUT numbers (guy 12-22, whatsapp's "Trust this folder?": "❯ No, exit / Yes, I trust this folder / enter to
	// confirm"): the ❯ line and the lines after it, up to the footer, are its options; picked by text (watcher v64+)
	const plain = $derived.by(() => {
		if (options.length) return [];
		const f = lines.findIndex((l) => /^enter to (select|confirm)\b/i.test(l));
		const c = lines.findIndex((l) => /^❯\s*\S/.test(l));
		if (f < 0 || c < 0 || c > f) return [];
		return lines.slice(c, f).map((l) => l.replace(/^❯\s*/, '').trim()).filter((l) => l && l.length <= 200);
	});
	const v64 = $derived((agent.watcher_version ?? 0) >= 65);
	const freeOpt = $derived(options.find((o) => /^(Type something|Other)\b/i.test(o.label)));
	const choices = $derived(options.filter((o) => o !== freeOpt && !/^Chat about this/i.test(o.label)));

	let text = $state(''), busy = $state(false), err = $state('');
	// v35 (guy 12-06, degoogle): a prompt with no numbered options (a text field, /stats, "press Enter") gets a line
	// typed straight into it + Enter, or Enter alone; older watchers only answer numbered dialogs
	const v35 = $derived((agent.watcher_version ?? 0) >= 35);
	async function send(kind: 'choice' | 'pick' | 'text' | 'type' | 'enter' | 'escape', value?: string) {
		busy = true; err = '';
		try { await api('/rpc/send_session_input', { body: { handle: agent.handle, kind, value: value ?? null } }); if (kind === 'text' || kind === 'type') text = ''; onsent?.(); }
		catch (e) { err = (e as Error).message; } finally { busy = false; }
	}
	const fresh = $derived(!!last && Date.now() - new Date(last.updated_at).getTime() < 15 * 60_000);
</script>

<div class="answer">
	<div class="small"><b>Answer it here:</b> the agent's watcher types your answer into this dialog only.</div>
	{#if choices.length}
		<div class="row">
			{#each choices as o}
				<button onclick={() => send('choice', o.n)} disabled={busy || last?.state === 'queued'} title="press {o.n}">{o.n}. {o.label}</button>
			{/each}
		</div>
	{/if}
	{#if plain.length && v64}
		<div class="row">
			{#each plain as o}
				<button onclick={() => send('pick', o)} disabled={busy || last?.state === 'queued'} title="move to “{o}” and press Enter">{o}</button>
			{/each}
		</div>
	{/if}
	{#if freeOpt}
		<form class="row" onsubmit={(e) => { e.preventDefault(); if (text.trim()) send('text', text.trim()); }}>
			<input bind:value={text} maxlength="2000" placeholder="Type an answer (picks “{freeOpt.label}”, one line)" />
			<button disabled={busy || !text.trim() || last?.state === 'queued'}>Send</button>
		</form>
	{:else if !choices.length && !(plain.length && v64) && v35}
		<form class="row" onsubmit={(e) => { e.preventDefault(); if (text.trim()) send('type', text.trim()); }}>
			<input bind:value={text} maxlength="2000" placeholder="Type into the prompt (one line, then Enter)" />
			<button disabled={busy || !text.trim() || last?.state === 'queued'}>Send</button>
		</form>
	{/if}
	<div class="row">
		{#if !choices.length && !(plain.length && v64) && v35}<button onclick={() => send('enter')} disabled={busy || last?.state === 'queued'} title="press Enter in the prompt">Enter</button>{/if}
		<button class="link" onclick={() => send('escape')} disabled={busy || last?.state === 'queued'} title="Esc: cancel the dialog / close the screen">Esc (cancel / close)</button>
		{#if !options.length && !(plain.length && v64)}<span class="muted small">No numbered options read from the screen{v35 ? ': type into it, press Enter or Esc.' : ` (watcher v${agent.watcher_version ?? '?'}: needs v35 to type into it).`}</span>{/if}
	</div>
	{#if err}<p class="error small">{err}</p>{/if}
	{#if last && fresh}
		<div class="status small" class:bad={last.state === 'failed'}>
			{last.kind}{last.value ? ` “${last.value}”` : ''}: <b>{last.state === 'queued' ? 'waiting for the watcher…' : last.state}</b>{last.message ? ` — ${last.message}` : ''} · {ago(last.updated_at)}
			{#if last.screen && last.state !== 'queued'}<details><summary>screen after</summary><pre class="mono">{last.screen}</pre></details>{/if}
		</div>
	{/if}
</div>

<style>
	.answer { margin-top: 0.5rem; padding-top: 0.4rem; border-top: 1px dashed var(--line); display: flex; flex-direction: column; gap: 0.35rem; }
	.row { display: flex; flex-wrap: wrap; gap: 0.35rem; align-items: center; }
	.row button { font-size: 0.8rem; text-align: left; white-space: normal; }
	.row input { flex: 1 1 14rem; min-width: 0; font: inherit; font-size: 0.85rem; }
	.small { font-size: 0.8rem; }
	.status { padding: 0.3rem 0.5rem; border-radius: 6px; background: color-mix(in srgb, #1a7f37 10%, transparent); }
	.status.bad { background: color-mix(in srgb, #cf222e 12%, transparent); }
	pre { white-space: pre-wrap; font-size: 0.72rem; max-height: 14rem; overflow: auto; margin: 0.3rem 0 0; }
</style>
