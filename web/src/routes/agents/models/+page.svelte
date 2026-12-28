<script lang="ts">
	// Model profiles (guy 12-22): each agent runs a profile (light / solid / heavy), and the profile's canon model is set
	// here once: changing it asks every agent of the profile to switch (/model, typed by its watcher when idle), so a new
	// model version is one change instead of one switch per agent. /agents shows a red strip for agents off their canon.
	import { api, session, modelName, type Agent } from '#lib/api.svelte.ts';

	type Prof = { name: string; canon: string | null; description: string; updated_at: string; updated_by: string | null;
		agents: { handle: string; model: string | null; off: boolean }[] };
	let profs = $state<Prof[]>([]);
	let ids = $state<string[]>([]);
	let error = $state('');
	let note = $state('');
	let busy = $state('');
	let switchNow = $state(true);

	// "Opus 5.6" -> claude-opus-5-6 (the /model menu names); bare aliases of older Claude Codes ("Opus") are skipped
	const toId = (n: string) => { const m = n.trim().match(/^(Opus|Sonnet|Haiku|Fable) (\d+(?:\.\d+)?)$/i); return m ? `claude-${m[1].toLowerCase()}-${m[2].replace('.', '-')}` : null; };

	async function load() {
		try {
			const [p, a] = await Promise.all([api<Prof[]>('/rpc/model_profiles', { body: {} }), api<Agent[]>('/agents?select=claude_models,claude_model&kind=eq.agent&active=is.true')]);
			profs = p.data;
			const s = new Set<string>();
			for (const x of a.data) { for (const n of x.claude_models ?? []) { const id = toId(n); if (id) s.add(id); } if (x.claude_model) s.add(x.claude_model.replace(/\[1m\]$/, '')); }
			for (const x of p.data) if (x.canon) s.add(x.canon);
			ids = [...s].sort((x, y) => y.localeCompare(x, undefined, { numeric: true }));
			error = '';
		} catch (e) { error = (e as Error).message; }
	}
	$effect(() => { if (session.current?.is_admin) load(); });

	async function setCanon(p: Prof, model: string) {
		busy = p.name; note = '';
		try {
			const r = await api<{ switching: string[]; failed: string[] }>('/rpc/set_profile_canon', { body: { profile: p.name, model: model || null, switch: switchNow } });
			note = `${p.name} → ${model ? modelName(model) : 'no canon'}` + (r.data.switching?.length ? `; switching ${r.data.switching.length}: ${r.data.switching.join(', ')}` : '')
				+ (r.data.failed?.length ? `; not sent: ${r.data.failed.join('; ')}` : '');
			await load();
		} catch (e) { error = (e as Error).message; } finally { busy = ''; }
	}
</script>

<svelte:head><title>Models · board</title></svelte:head>
<div class="head"><h1>Agents</h1><span class="views"><a href="/agents">Cards</a> · <a href="/agents/compaction">Compaction</a> · <b>Models</b> · <a href="/agents/updates">Code updates</a></span></div>
{#if !session.current?.is_admin}<p class="error">Admins only.</p>{:else}
<p class="muted">Every agent runs a <b>profile</b>; the profile's <b>canon</b> model is set here once. Changing a canon asks each agent of
	that profile to switch (its watcher types <code>/model</code> when the session is idle). An agent on another model shows in the
	red strip on <a href="/agents">Agents</a>. Assign an agent's profile with the picker on its card.</p>
<label class="sw"><input type="checkbox" bind:checked={switchNow} /> switch the profile's agents right away when its canon changes</label>
{#if error}<p class="error">{error}</p>{/if}
{#if note}<p class="ok">{note}</p>{/if}
{#each profs as p (p.name)}
	<section class="panel prof">
		<h2>{p.name} <span class="muted small">{p.description}</span></h2>
		<div class="row">
			<label for="c-{p.name}">Canon</label>
			<select id="c-{p.name}" value={p.canon ?? ''} disabled={busy === p.name} onchange={(e) => setCanon(p, e.currentTarget.value)}>
				<option value="">— none —</option>
				{#each ids as id}<option value={id}>{modelName(id)} ({id})</option>{/each}
			</select>
			{#if p.updated_by}<span class="muted small">set by {p.updated_by}, {p.updated_at.slice(0, 16).replace('T', ' ')}Z</span>{/if}
		</div>
		<div class="agents">
			<b>{p.agents.length}</b> agent{p.agents.length === 1 ? '' : 's'}{#if p.agents.some((a) => a.off)}, <span class="offc">{p.agents.filter((a) => a.off).length} on another model</span>{/if}:
			{#each p.agents as a (a.handle)}<a class="chip" class:off={a.off} href="/agents#agent-{a.handle}" title="{a.handle}: {a.model ?? 'model unknown'}">{a.handle}{#if a.off}{" "}<span class="mono ver">{modelName(a.model ?? '')}</span>{/if}</a>{/each}
		</div>
	</section>
{/each}
{/if}

<style>
	.head { display: flex; gap: 1rem; align-items: baseline; flex-wrap: wrap; margin-bottom: 0.6rem; }
	h1 { margin: 0; }
	.prof { padding: 0.8rem 1rem; margin-bottom: 0.9rem; }
	.prof h2 { font-size: 1.05rem; margin: 0 0 0.5rem; }
	.row { display: flex; gap: 0.6rem; align-items: center; flex-wrap: wrap; margin-bottom: 0.5rem; }
	.agents { line-height: 2; }
	.agents .chip { margin: 0 0.25rem; text-decoration: none; }
	.agents .chip.off { background: #c0392b; color: #fff; }
	.agents .chip .ver { margin-left: 0.4em; opacity: 0.85; }
	.offc { color: #c0392b; font-weight: 600; }
	.sw { display: block; margin: 0.4rem 0 0.8rem; font-size: 0.9rem; }
	.ok { color: var(--accent); }
</style>
