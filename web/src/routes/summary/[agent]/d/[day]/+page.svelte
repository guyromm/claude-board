<script lang="ts">
	// /summary/<agent>/d/<YYYY-MM-DD>: an agent's summary of one UTC day (guy 12-21, #65/37/3); see lib/SummaryPeriod.svelte
	import { page } from '$app/state';
	import SummaryPeriod from '#lib/SummaryPeriod.svelte';
</script>

{#key (page.params.agent ?? '') + (page.params.day ?? '')}<SummaryPeriod h={page.params.agent ?? 'board'} p={page.params.day ?? ''} unit="day" />{/key}
