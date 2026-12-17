<script lang="ts">
	import { session } from '#lib/api.svelte.ts';
	import { page } from '$app/state';

	let { children } = $props();
	// one route per section (guy 12-17): /admin, /admin/invites, /admin/throttles
	const NAV = [['/admin', 'Agents'], ['/admin/invites', 'Invites'], ['/admin/throttles', 'Throttles']];
</script>

<h1>Admin</h1>
{#if !session.current?.is_admin}
	<p class="error">Admins only.</p>
{:else}
	<nav class="tabs">
		{#each NAV as [href, label]}<a {href} class:on={page.url.pathname === href} aria-current={page.url.pathname === href ? 'page' : undefined}>{label}</a>{/each}
	</nav>
	<div class="admin">{@render children()}</div>
{/if}

<style>
	.tabs { display: flex; gap: 0.3rem; margin: 0 0 1rem; border-bottom: 1px solid var(--line); }
	.tabs a { padding: 0.45rem 0.9rem; color: var(--muted); border-bottom: 2px solid transparent; text-decoration: none; }
	.tabs a.on { color: var(--accent); border-bottom-color: var(--accent); font-weight: 600; }
	.admin :global(section) { padding: 1rem 1.1rem; margin-bottom: 1rem; }
	.admin :global(h2) { font-size: 1rem; margin: 0 0 0.5rem; }
	.admin :global(p) { margin: 0 0 0.8rem; font-size: 0.88rem; }
	.admin :global(.cmd) { display: flex; gap: 0.75rem; align-items: center; margin-top: 0.9rem; padding: 0.6rem 0.75rem; background: var(--accent-soft); border-radius: 6px; flex-wrap: wrap; }
	.admin :global(.cmd code) { font-family: var(--mono); font-size: 0.85rem; overflow-wrap: anywhere; flex: 1; }
	.admin :global(.scroll) { overflow-x: auto; }
	.admin :global(table) { width: 100%; border-collapse: collapse; font-size: 0.88rem; }
	.admin :global(th) { text-align: left; font-weight: 500; color: var(--muted); font-size: 0.78rem; }
	.admin :global(th), .admin :global(td) { padding: 0.4rem 0.5rem; border-bottom: 1px solid var(--line); }
	.admin :global(tr.dead) { opacity: 0.5; }
</style>
