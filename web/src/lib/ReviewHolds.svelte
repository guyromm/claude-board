<script lang="ts">
	// why a review counts as holding something up: the systems that lack it, the tasks that wait
	import { holds, HOLDS, HOLDS_HELP, type Holds } from '#lib/reviewFacts.ts';
	let { r }: { r: Holds } = $props();
	const h = $derived(holds(r));
</script>

{#if h < 4}<span class="holds h{h}" title={HOLDS_HELP[h]}>{HOLDS[h]}</span>
	{#if r.missing_at?.length}<span class="small" title={r.missing_at.join(', ')}>{r.missing_at.length > 6 ? `${r.missing_at.length} systems` : r.missing_at.join(', ')}</span>{/if}
	{#if r.waiting_tasks?.length}<span class="small">waiting: {#each r.waiting_tasks as t, i}{#if i}, {/if}<a href="/tasks/{t}">#{t}</a>{/each}</span>{/if}{/if}

<style>
	.holds { padding: 0.05rem 0.45rem; border-radius: 999px; font-size: 0.72rem; border: 1px solid var(--line); white-space: nowrap; cursor: help; }
	.h0 { background: #ffebe9; color: #a40e26; font-weight: 600; } .h1 { background: #fff4d6; color: #7a5200; font-weight: 600; } .h2 { background: #ddf4ff; color: #0550ae; } .h3 { background: #eaeef2; color: #57606a; }
	.small { font-size: 0.78rem; }
</style>
