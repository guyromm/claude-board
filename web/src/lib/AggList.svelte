<script lang="ts">
	// An aggregate cell's list (guy 12-15): the first 10 items, then "(and N more)" to expand. The rest open AFTER the
	// toggle, so the toggle stays under the cursor and a second click folds them back.
	type It = { label: string; href?: string; title?: string };
	let { items, max = 10, cls = '' }: { items: It[]; max?: number; cls?: string } = $props();
	let open = $state(false);
</script>

{#snippet one(it: It)}{#if it.href}<a href={it.href} title={it.title} class={cls}>{it.label}</a>{:else}<span title={it.title} class={cls}>{it.label}</span>{/if}{/snippet}
{#each items.slice(0, max) as it, i (it.label)}{#if i}, {/if}{@render one(it)}{/each}{#if items.length > max}
	<button class="more" onclick={(e) => { e.stopPropagation(); open = !open; }} title={open ? 'fold back' : 'show all'}>{open ? '(fold)' : `(and ${items.length - max} more)`}</button>{#if open}{#each items.slice(max) as it (it.label)}{' '}{@render one(it)},{/each}{/if}{/if}

<style>
	.more { all: unset; cursor: pointer; color: var(--accent, #0969da); white-space: nowrap; }
	.fact { text-decoration: underline dotted; text-underline-offset: 2px; cursor: help; }
	.more:hover { text-decoration: underline; }
</style>
