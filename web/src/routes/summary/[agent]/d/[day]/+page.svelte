<script lang="ts">
	// /summary/<agent>/d/<YYYY-MM-DD> (guy 12-21, #65/37/3): an agent's summary of one UTC day, the target of the summary
	// page's ◀ ▶ day links. It resolves to a real summary path: the day's own doc chat-summary-<agent>-<day> (made on
	// request) if there is one, else the last version of the live doc saved that day; with neither, it says so and offers ↻.
	import { api } from '#lib/api.svelte.ts';
	import { page } from '$app/state';
	import { goto } from '$app/navigation';
	import { requestSummary, shiftDay, utcToday } from '#lib/summaryRequest.ts';

	const h = $derived(page.params.agent ?? 'board');
	const day = $derived(page.params.day ?? '');
	const base = (a: string) => (a === 'board' ? '/summary' : `/summary/${a}`);
	let phase = $state<'looking' | 'none' | 'error'>('looking');
	let error = $state('');
	let sent = $state<number | null>(null);
	let busy = $state(false);

	$effect(() => {
		const a = h, d = day; phase = 'looking'; sent = null;
		if (!/^\d{4}-\d{2}-\d{2}$/.test(d)) { phase = 'error'; error = `not a day: ${d}`; return; }
		(async () => {
			try {
				const keep = location.search;
				const own = await api<{ version: number }[]>(`/docs?slug=eq.chat-summary-${a}-${d}&select=version`);
				if (own.data.length) { await goto(`/summary/${a}-${d}${keep}`, { replaceState: true }); return; }
				const next = shiftDay(d, 1);
				const [cur, old] = await Promise.all([
					api<{ version: number; updated_at: string }[]>(`/docs?slug=eq.chat-summary-${a}&select=version,updated_at`),
					api<{ version: number }[]>(`/doc_versions?slug=eq.chat-summary-${a}&saved_at=gte.${d}T00:00:00Z&saved_at=lt.${next}T00:00:00Z&select=version&order=version.desc&limit=1`)
				]);
				const c = cur.data[0];
				if (c && new Date(c.updated_at).toISOString().slice(0, 10) === d) {
					await goto(`${base(a)}${keep}`, { replaceState: true }); return;
				}
				if (old.data.length) { await goto(`/summary/${a}/v/${old.data[0].version}${keep}`, { replaceState: true }); return; }
				phase = 'none';
			} catch (e) { phase = 'error'; error = (e as Error).message; }
		})();
	});
	async function regen() {
		busy = true;
		try { sent = await requestSummary(h, day, false); } catch (e) { error = (e as Error).message; }
		busy = false;
	}
</script>

<div class="head">
	<h1>Summary: {h}, {day}</h1> <a class="small" href="/summaries">all agents by day</a>
	<span class="nav">
		<a href="/summary/{h}/d/{shiftDay(day, -1)}" title="the day before">◀ {shiftDay(day, -1).slice(5)}</a>
		<b>{day}</b>
		{#if day < utcToday()}<a href="/summary/{h}/d/{shiftDay(day, 1)}" title="the day after">{shiftDay(day, 1).slice(5)} ▶</a>{/if}
	</span>
</div>
{#if phase === 'looking'}<p class="muted">looking for {h}'s summary of {day}…</p>
{:else if phase === 'error'}<p class="error">{error}</p>
{:else}
	<p>{h} has no summary of {day}.</p>
	{#if sent}<p>Asked {h} for it: <a href="/m/{sent}">the request</a>. This page shows it once {h} saves it (reload).</p>
	{:else}<p><button onclick={regen} disabled={busy}>↻ ask {h} to make it</button> <span class="muted small">costs {h} a model run</span></p>{/if}
	{#if error}<p class="error">{error}</p>{/if}
{/if}

<style>
	.head { display: flex; flex-wrap: wrap; gap: 0.6rem; align-items: baseline; }
	.nav { display: inline-flex; gap: 0.5rem; align-items: baseline; }
</style>
