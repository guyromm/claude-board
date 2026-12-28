<script lang="ts">
	// Code updates (guy 12-25, #65/51): which newer shared code, libraries and security fixes each agent isn't using yet.
	// The watcher (v68) runs client/board-updates.sh once a week, without Claude, and pushes the list; api.code_updates().
	import UpdatesTable from '#lib/UpdatesTable.svelte';
</script>

<svelte:head><title>Code updates · board</title></svelte:head>
<div class="head"><h1>Agents</h1><span class="views"><a href="/agents">Cards</a> · <a href="/agents/compaction">Compaction</a> · <a href="/agents/models">Models</a> · <b>Code updates</b></span></div>
<UpdatesTable />

<style>
	.head { display: flex; gap: 1rem; align-items: baseline; flex-wrap: wrap; margin-bottom: 0.6rem; }
	h1 { margin: 0; }
</style>
