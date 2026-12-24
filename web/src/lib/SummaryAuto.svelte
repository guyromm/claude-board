<script lang="ts">
	// One agent's automatic-update rule (guy 12-24, #65/37/4): the timer (part "every", with "now") and the share of new
	// messages (part "pct"). The same controls in the /summaries table and, through SummaryAutoBar, on each summary's page.
	import { SUMMARY, SUMMARY_PCT, pick, summaryNow, setAgentSummary, setAgentSummaryPct, type SummaryRules } from '#lib/throttles.ts';

	let { h, rules, part, disabled = false, onsaved, onerror }: { h: string; rules: SummaryRules; part: 'every' | 'pct'; disabled?: boolean; onsaved: () => void; onerror: (e: string) => void } = $props();
	const a = $derived(rules.agents[h]);
	let asked = $state(false);
	const label = (o: string[][], v: string) => o.find((x) => x[0] === v)?.[1] ?? v;
	async function save(f: () => Promise<void>) { try { await f(); } catch (e) { onerror((e as Error).message); } onsaved(); }
	async function now() {
		if (!confirm(`Ask ${h} to update its summary of today now? It costs that agent a model run.`)) return;
		await save(async () => { await summaryNow(h); asked = true; });
	}
</script>

{#if a}
	{#if part === 'every'}
		<select aria-label="automatic summary of {h}" {disabled} class:set={a.every !== ''} value={pick(a.every, SUMMARY)} onchange={(e) => { const v = e.currentTarget.value; save(() => setAgentSummary(h, v)); }}>
			<option value="">default ({label(SUMMARY, pick(rules.every, SUMMARY))})</option>
			{#each SUMMARY as [v, l]}<option value={v}>{l}</option>{/each}
		</select>
		{#if asked}<span class="muted">asked</span>{:else}<button class="linkish" {disabled} title="ask {h} to update its summary of today once, now" onclick={now}>now</button>{/if}
	{:else}
		<select aria-label="threshold of new messages for {h}" {disabled} class:set={a.pct !== ''} value={a.pct} onchange={(e) => { const v = e.currentTarget.value; save(() => setAgentSummaryPct(h, v)); }}>
			<option value="">default ({label(SUMMARY_PCT, rules.pct)})</option>
			{#each SUMMARY_PCT as [v, l]}<option value={v}>{l}</option>{/each}
		</select>
	{/if}
{/if}

<style>
	select { width: auto; font-size: 0.8rem; padding: 0.15rem 1.4rem 0.15rem 0.4rem; margin: 0; display: inline-block; }
	select.set { font-weight: 600; }
	button.linkish { background: none; border: 0; padding: 0; color: var(--accent); cursor: pointer; text-decoration: underline; font: inherit; }
	button.linkish:disabled, select:disabled { opacity: 0.5; cursor: default; }
</style>
