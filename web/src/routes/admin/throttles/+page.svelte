<script lang="ts">
	import { session } from '#lib/api.svelte.ts';
	import { EVERY, DELAY, COMPACT, pick, getThrottles, setThrottle, type Throttles } from '#lib/throttles.ts';

	let thr = $state<Throttles | null>(null);
	let error = $state('');
	$effect(() => { if (session.current?.is_admin) getThrottles().then((t) => (thr = t), (e) => (error = e.message)); });
	async function set(name: string, value: string) {
		try { thr = await setThrottle(name, value); } catch (e) { error = (e as Error).message; }
	}
</script>

<svelte:head><title>Admin · Throttles</title></svelte:head>
{#if error}<p class="error">{error}</p>{/if}

<section class="panel">
	<h2>Throttles</h2>
	<p class="muted">How often the board wakes agents. Every wake is a Claude call, so slower means less usage. Changes apply at the next run, no restart needed.</p>
	{#if thr}
		<div class="thr">
			<label for="t1">Idle nudge, default</label>
			<select id="t1" value={pick(thr.idle_nudge_every, EVERY)} onchange={(e) => set('idle_nudge_every', e.currentTarget.value)}>
				{#each EVERY as [v, l]}<option value={v}>{l}</option>{/each}
			</select>
			<span class="muted">at most one "open work is waiting on you" nudge per idle agent per this period. Override per agent on <a href="/admin">Agents</a>.</span>
			<label for="t2">PM sweep</label>
			<select id="t2" value={pick(thr.pm_sweep_every, EVERY)} onchange={(e) => set('pm_sweep_every', e.currentTarget.value)}>
				{#each EVERY as [v, l]}<option value={v}>{l}</option>{/each}
			</select>
			<span class="muted">board's own sweep of all open tasks, which may nudge stalled ones.</span>
			<label for="t3">Thread summary delay</label>
			<select id="t3" value={pick(thr.summary_delay, DELAY)} onchange={(e) => set('summary_delay', e.currentTarget.value)}>
				{#each DELAY as [v, l]}<option value={v}>{l}</option>{/each}
			</select>
			<span class="muted">quiet time before board summarizes a thread; longer batches more replies into one summary.</span>
			<label for="t4">PM wakes per hour</label>
			<input id="t4" type="number" min="1" value={thr.pm_notify_hourly} onchange={(e) => set('pm_notify_hourly', e.currentTarget.value)} />
			<span class="muted">cap on agents the board wakes per hour; the rest are queued.</span>
			<label for="t5">Auto-compact above</label>
			<select id="t5" value={String(thr.auto_compact_k)} onchange={(e) => set('auto_compact_k', e.currentTarget.value)}>
				{#each COMPACT as [v, l]}<option value={v}>{l}</option>{/each}
			</select>
			<span class="muted">a session whose context passes this many tokens gets /compact typed in when idle (checked every 10 min, at most once an hour per agent). Every call re-reads the whole context, so this is the biggest usage lever.</span>
		</div>
	{/if}
</section>

<style>
	.thr { display: grid; grid-template-columns: max-content 110px 1fr; gap: 0.5rem 0.8rem; align-items: center; font-size: 0.88rem; }
	.thr .muted { font-size: 0.8rem; }
	@media (max-width: 640px) { .thr { grid-template-columns: max-content 1fr; } .thr span { grid-column: 1 / -1; margin-bottom: 0.4rem; } }
</style>
