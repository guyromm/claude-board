<script lang="ts">
	// The automatic-update rule of one agent on its summary's page (guy 12-24, #65/37/4); usable only on the current day or week
	import { every } from '#lib/poll.ts';
	import SummaryAuto from '#lib/SummaryAuto.svelte';
	import { loadSummaryRules, type SummaryRules } from '#lib/throttles.ts';

	let { h, unit, current }: { h: string; unit: 'day' | 'week'; current: boolean } = $props();
	let rules = $state<SummaryRules | null>(null);
	let error = $state('');
	const load = () => loadSummaryRules().then((r) => (rules = r), (e) => (error = e.message));
	$effect(() => { load(); return every(60_000, load); });
	const props = $derived({ h, disabled: !current, onsaved: load, onerror: (e: string) => (error = e) });
</script>

{#if rules?.agents[h]}
	<span class="bar small" title={current ? `when ${h} updates its summary by itself; the same setting as on /summaries` : `can be changed only on the current ${unit}`}>
		automatic update <SummaryAuto {...props} {rules} part="every" /> or when <SummaryAuto {...props} {rules} part="pct" />
		<span class="muted">{#if !current}(change it on the current {unit}){:else if unit === 'week'}updates the day's summary; the week's is made with ↻{/if}</span>
		{#if error}<span class="error">{error}</span>{/if}
	</span>
{/if}

<style>
	.bar { display: inline-flex; flex-wrap: wrap; gap: 0.4rem; align-items: baseline; }
</style>
