<script lang="ts">
	// /summary/<agent>/d/<YYYY-MM-DD> and /summary/<agent>/w/<YYYY-Www> (guy 12-21, #65/37/3): an agent's summary of one UTC
	// day or one ISO week (Monday..Sunday), the target of the ◀ ▶ links. It resolves to a real summary path: the period's
	// own doc chat-summary-<agent>-<period> (made on request) if there is one; for a day of an agent whose live window is one
	// day (board), the live doc as saved that day. Otherwise it says so and offers ↻. Another agent's live doc covers its
	// last 7 days, so it never stands in for a day (guy 12-21).
	import { api, session } from '#lib/api.svelte.ts';
	import SummaryAutoBar from '#lib/SummaryAutoBar.svelte';
	import { goto } from '$app/navigation';
	import { every } from '#lib/poll.ts';
	import { requestSummary, periodDoc, periodAgent, shiftDay, shiftWeek, utcToday, thisWeek, periodLabel } from '#lib/summaryRequest.ts';

	let { h, p, unit }: { h: string; p: string; unit: 'day' | 'week' } = $props();
	const base = (a: string) => (a === 'board' ? '/summary' : `/summary/${a}`);
	let phase = $state<'looking' | 'none' | 'error'>('looking');
	let error = $state('');
	let sent = $state<number | null>(null);
	let busy = $state(false);
	const prev = $derived(unit === 'day' ? shiftDay(p, -1) : shiftWeek(p, -1));
	const next = $derived(unit === 'day' ? shiftDay(p, 1) : shiftWeek(p, 1));
	const last = $derived(unit === 'day' ? utcToday() : thisWeek());
	const ok = $derived(unit === 'day' ? /^\d{4}-\d{2}-\d{2}$/.test(p) : /^\d{4}-W\d{2}$/.test(p));

	$effect(() => {
		const a = h, d = p, u = unit; phase = 'looking'; sent = null;
		if (!ok) { phase = 'error'; error = `not a ${u}: ${d}`; return; }
		(async () => {
			try {
				const keep = location.search;
				const own = await api<{ version: number }[]>(`/docs?slug=eq.${periodDoc(a, d)}&select=version`);
				if (own.data.length) { await goto(`/summary/${periodAgent(a, d)}${keep}`, { replaceState: true }); return; }
				if (u === 'day') {
					const w = await api<{ summary_days: number }[]>(`/summary_settings?handle=eq.${encodeURIComponent(a)}&select=summary_days`);
					if (w.data[0]?.summary_days === 1) {
						const nx = shiftDay(d, 1);
						const [cur, old] = await Promise.all([
							api<{ version: number; updated_at: string }[]>(`/docs?slug=eq.chat-summary-${a}&select=version,updated_at`),
							api<{ version: number }[]>(`/doc_versions?slug=eq.chat-summary-${a}&saved_at=gte.${d}T00:00:00Z&saved_at=lt.${nx}T00:00:00Z&select=version&order=version.desc&limit=1`)
						]);
						const c = cur.data[0];
						if (c && new Date(c.updated_at).toISOString().slice(0, 10) === d) { await goto(`${base(a)}${keep}`, { replaceState: true }); return; }
						if (old.data.length) { await goto(`/summary/${a}/v/${old.data[0].version}${keep}`, { replaceState: true }); return; }
					}
				}
				phase = 'none';
			} catch (e) { phase = 'error'; error = (e as Error).message; }
		})();
	});
	// a page without a summary opens it by itself once it is saved (guy 12-23)
	$effect(() => {
		if (phase !== 'none') return;
		const a = h, d = p;
		let on = true;
		const stop = every(10_000, () => {
			api<{ version: number }[]>(`/docs?slug=eq.${periodDoc(a, d)}&select=version`)
				.then((x) => { if (on && x.data.length) goto(`/summary/${periodAgent(a, d)}${location.search}`, { replaceState: true }); }).catch(() => {});
		});
		return () => { on = false; stop(); };
	});
	async function regen() {
		busy = true;
		try { sent = await requestSummary(h, p, false); } catch (e) { error = (e as Error).message; }
		busy = false;
	}
	const seg = $derived(unit === 'day' ? 'd' : 'w');
	const short = (x: string) => x.slice(5);
</script>

<div class="head">
	<h1>Summary: {h}, {periodLabel(p)}</h1> <a class="small" href={unit === 'day' ? '/summaries' : '/summaries/weeks'}>all agents by {unit}</a>
	<span class="nav">
		<a href="/summary/{h}/{seg}/{prev}" title="the {unit} before">◀ {short(prev)}</a>
		<b>{p}</b>
		{#if p < last}<a href="/summary/{h}/{seg}/{next}" title="the {unit} after">{short(next)} ▶</a>{/if}
	</span>
	{#if session.current?.is_admin}<SummaryAutoBar {h} {unit} current={p === last} />{/if}
	{#if h === 'board'}<a class="small" href={base(h)}>board's live summary</a>{/if}
</div>
{#if phase === 'looking'}<p class="muted">looking for {h}'s summary of {p}…</p>
{:else if phase === 'error'}<p class="error">{error}</p>
{:else}
	<p>{h} has no summary of {unit === 'week' ? 'the week ' : ''}{periodLabel(p)}.</p>
	{#if sent}<p>Asked {h} for it: <a href="/m/{sent}">the request</a>. This page opens it by itself once {h} saves it.</p>
	{:else}<p><button onclick={regen} disabled={busy}>↻ ask {h} to make it</button> <span class="muted small">costs {h} a model run</span></p>{/if}
	{#if error}<p class="error">{error}</p>{/if}
{/if}

<style>
	.head { display: flex; flex-wrap: wrap; gap: 0.6rem; align-items: baseline; }
	.nav { display: inline-flex; gap: 0.5rem; align-items: baseline; }
</style>
