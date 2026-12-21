<script lang="ts">
	// /summary/<agent>/w/<YYYY-Www>: an agent's summary of one ISO week, Monday..Sunday UTC (guy 12-21, #65/37/3)
	import { page } from '$app/state';
	import SummaryPeriod from '#lib/SummaryPeriod.svelte';
</script>

{#key (page.params.agent ?? '') + ((page.params as Record<string, string>).week ?? '')}<SummaryPeriod h={page.params.agent ?? 'board'} p={(page.params as Record<string, string>).week ?? ''} unit="week" />{/key}
