<script lang="ts">
	// What agents and guy write to each other (messages, task notes, descriptions, answers): rendered as Markdown when it
	// is written in Markdown, else as typed (guy 12-23). Tags like <handle> are shown as text, never dropped.
	import Body from '#lib/Body.svelte';
	import Md from '#lib/Md.svelte';
	import { looksMarkdown } from '#lib/markdown.ts';
	let { text, inline = false }: { text: string; inline?: boolean } = $props();
</script>

{#if looksMarkdown(text)}<Md {text} literal />{:else}<Body {text} {inline} />{/if}
