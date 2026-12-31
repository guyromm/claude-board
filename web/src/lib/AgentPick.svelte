<script lang="ts">
	// which agent a chat is with (/chats, #1750)
	let { value, agents, onpick }: { value: string; agents: string[]; onpick: (h: string) => void } = $props();
	const list = $derived(value && !agents.includes(value) ? [value, ...agents] : agents);
</script>

<select {value} onchange={(e) => onpick(e.currentTarget.value)} aria-label="Chat with">
	{#if !value}<option value="">choose an agent…</option>{/if}
	{#each list as a (a)}<option value={a}>{a}</option>{/each}
</select>

<style>
	select { width: auto; min-width: 0; max-width: 9.5rem; padding: 0.15rem 0.3rem; font-family: var(--mono); font-weight: 600; font-size: 0.9rem; }
</style>
