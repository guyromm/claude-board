<script lang="ts">
	// Compaction (guy 12-15/12-17): its own route, per agent: what compaction saved (measured) and would save (projected)
	import CompactionTable from '#lib/CompactionTable.svelte';
</script>

<svelte:head><title>Compaction · board</title></svelte:head>
<div class="head"><h1>Agents</h1><span class="views"><a href="/agents">Cards</a> · <b>Compaction</b> · <a href="/agents/models">Models</a> · <a href="/agents/updates">Code updates</a></span></div>
<CompactionTable />

<style>
	.head { display: flex; gap: 1rem; align-items: baseline; flex-wrap: wrap; margin-bottom: 0.6rem; }
	h1 { margin: 0; }
</style>
