<script lang="ts">
	import { page } from '$app/state';
	import ReviewView from '#lib/ReviewView.svelte';
	const id = $derived(Number(page.params.id));
</script>

{#key id}<ReviewView {id} />{/key}
