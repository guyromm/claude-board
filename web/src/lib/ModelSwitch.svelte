<script lang="ts">
	// SWITCH AN AGENT'S MODEL FROM /agents (guy 12-11): queues kind 'model' (api.send_session_input); the agent's watcher
	// (v45+) types "/model <id>" into its idle input line and reports back (api.input_requests). The chip shows the new
	// model after the session's next reply.
	import { api, modelName, type Agent } from '#lib/api.svelte.ts';

	type Req = { id: number; kind: string; value: string | null; state: string; message: string | null };
	// display only: /agents fetches every agent's latest request in one batch and hands it in (guy 12-16, no per-card polling)
	let { agent, last = null, onsent }: { agent: Agent; last?: Req | null; onsent?: () => void } = $props();

	// The models THIS agent's Claude Code offers (guy 12-22): its watcher (v62+) reads the session's own /model menu
	// once per Claude Code version (↻ re-reads it) and the board keeps the names; "Opus 5.6" -> claude-opus-5-6,
	// "(1M context)" -> [1m]. Until a list is read, a fallback list is shown. "other…" takes any Claude model id.
	const FALLBACK = ['Opus 5.5', 'Fable 5.2', 'Sonnet 5.5', 'Haiku 5.5'];
	// older Claude Code versions list bare names ("Opus", "Opus (1M context)"): those switch by alias (opus, opus[1m])
	const toId = (n: string) => {
		const m = /^([A-Za-z]+)(?: ([0-9.]+))?( \(1M context\))?$/.exec(n.trim());
		if (!m) return '';
		const f = m[1].toLowerCase();
		return (m[2] ? `claude-${f}-${m[2].replace('.', '-')}` : f) + (m[3] ? '[1m]' : '');
	};
	const FAM = ['opus', 'fable', 'sonnet', 'haiku'];
	const rank = (id: string) => { const f = FAM.findIndex((x) => id.startsWith(`claude-${x}-`) || id.startsWith(x)); return f < 0 ? 9 : f; };
	const ver = (id: string) => Number((/-(\d+)(?:-(\d+))?(?:\[1m\])?$/.exec(id) ?? []).slice(1).filter(Boolean).join('.') || 0);
	const read = $derived(!!agent.claude_models?.length);
	const OTHER = '__other';
	const MODELS = $derived.by(() => {
		const names = read ? agent.claude_models! : FALLBACK;
		const list = names.map((n) => ({ id: toId(n), label: n })).filter((m) => m.id);
		if (agent.claude_model && !list.some((m) => m.id === agent.claude_model)) list.push({ id: agent.claude_model, label: modelName(agent.claude_model) });
		// newest first within each family, families in a fixed order
		return list.sort((x, y) => rank(x.id) - rank(y.id) || ver(y.id) - ver(x.id) || x.id.localeCompare(y.id));
	});
	let pick = $state(agent.claude_model || 'claude-opus-5-5'), custom = $state(''), busy = $state(false), err = $state('');
	const value = $derived(pick === OTHER ? custom.trim() : pick);
	const listNote = $derived(read
		? `the models Claude Code ${agent.claude_models_version ?? ''} offers (${agent.claude_models_via ? `${agent.claude_models_via}'s /model menu, same version; ${agent.handle}'s own is read when it's idle` : `${agent.handle}'s /model menu`}, read ${agent.claude_models_at?.slice(0, 16).replace('T', ' ') ?? ''}Z)`
		: `a fallback list: ${agent.handle}'s own model list isn't read yet (needs watcher v62; it reads it once per Claude Code version)`);
	let reading = $state(false);
	async function reread() {
		reading = true; err = '';
		try { await api('/rpc/send_session_input', { body: { handle: agent.handle, kind: 'models' } }); onsent?.(); }
		catch (e) { err = e instanceof Error ? e.message : String(e); }
		reading = false;
	}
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
		<!-- one row: picker, switch, ↻, short status; only a failure's reason gets a line of its own (guy 12-23) -->
		<span class="row">
			<select bind:value={pick} disabled={busy} aria-label="Model" title={listNote}>
				{#each MODELS as m}<option value={m.id}>{m.label}</option>{/each}
				<option value={OTHER}>other…</option>
			</select>
			{#if pick === OTHER}<input class="mid" bind:value={custom} placeholder="claude-…" aria-label="Model id" />{/if}
			<button onclick={send} disabled={busy || !value}>switch</button>
			{#if (agent.watcher_version ?? 0) >= 62}<button onclick={reread} disabled={reading} title="re-read the model list from {agent.handle}'s /model menu">↻</button>{/if}
			{#if last}<span class="st" title="{last.value ?? last.kind}: {last.state}{last.message ? ` (${last.message})` : ''}">{last.value ? modelName(last.value) || last.value : last.kind}: {last.state}</span>
			{:else if !read}<span class="st" title={listNote}>(fallback list)</span>{/if}
		</span>
		{#if last?.state === 'failed' && last.message}<span class="why">{last.message}</span>{/if}
		{#if err}<span class="err small">{err}</span>{/if}
	{/if}
</span>

<style>
	.ms { display: block; flex: 1 1 100%; min-width: 0; }
	.row { display: flex; gap: 0.35rem; align-items: center; min-width: 0; }
	.row select { font-size: 0.8rem; padding: 0 0.2rem; flex: 0 1 auto; min-width: 0; width: auto; }
	.row button { font-size: 0.78rem; padding: 0.05rem 0.5rem; line-height: 1.5; flex: none; }
	.row .mid { font-size: 0.8rem; flex: 1 1 5rem; min-width: 0; }
	.st { flex: 1 1 0; min-width: 0; font-size: 0.75rem; white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }
	.why { display: block; font-size: 0.75rem; line-height: 1.3; }
	.err { color: #c62828; }
</style>
