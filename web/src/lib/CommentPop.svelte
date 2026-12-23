<script lang="ts">
	// The pop-up that shows the comments under the pointer (or a tap) and lets you resolve them. Used by DocComments.svelte
	// and by a doc's changes view (`inDiff`: also shows the passage and links to the doc page).
	import { api, ago } from '#lib/api.svelte.ts';
	import type { DocComment, CommentHover } from '#lib/anchor.ts';

	let { slug, hover = $bindable(), comments, current, inDiff = false, onchanged }: { slug: string; hover: CommentHover | null;
		comments: DocComment[]; current?: number; inDiff?: boolean; onchanged: () => unknown } = $props();
	async function resolve(c: DocComment) {
		try { await api('/rpc/doc_comment_resolve', { body: { id: c.id, resolved: true } }); hover = null; await onchanged(); }
		catch (e) { alert((e as Error).message); }
	}
</script>

{#if hover}
	<!-- svelte-ignore a11y_no_static_element_interactions -->
	<div class="pop" style="left:{Math.max(8, Math.min(hover.x, innerWidth - 340))}px; top:{hover.y}px" onmouseleave={() => { if (!hover?.pinned) hover = null; }}>
		{#each comments.filter((c) => hover!.ids.includes(c.id)) as c (c.id)}
			<div class="pc">
				<div class="who muted">{c.author} · {ago(c.created_at)}{c.version !== current ? ` · on v${c.version}` : ''}</div>
				{#if inDiff}<blockquote>{c.quote.length > 160 ? c.quote.slice(0, 160) + '…' : c.quote}</blockquote>{/if}
				<div class="body">{c.body}</div>
				<div class="acts"><a href="{inDiff ? `/docs/${slug}` : ''}#comment-{c.id}">{inDiff ? 'on the doc' : 'link'}</a> · <button class="link" onclick={() => resolve(c)}>resolve</button>{#if c.replies}{' · '}<a href="/m/{c.message_id}">{c.replies} {c.replies === 1 ? 'reply' : 'replies'}</a>{/if}</div>
			</div>
		{/each}
		{#if hover.pinned}<button class="link close" onclick={() => (hover = null)}>close</button>{/if}
	</div>
{/if}

<style>
	.pop { position: fixed; z-index: 50; background: var(--bg, #fff); border: 1px solid var(--line); border-radius: 8px;
		box-shadow: 0 6px 24px rgba(0,0,0,0.18); padding: 0.5rem; width: min(320px, calc(100vw - 16px)); font-size: 0.85rem;
		max-height: 50vh; overflow: auto; }
	.pc + .pc { border-top: 1px solid var(--line); margin-top: 0.4rem; padding-top: 0.4rem; }
	blockquote { margin: 0 0 0.35rem; padding-left: 0.5rem; border-left: 3px solid #e0a800; font-size: 0.8rem; max-height: 6rem; overflow: auto; }
	.body { white-space: pre-wrap; overflow-wrap: anywhere; }
	.who, .acts, .close { font-size: 0.75rem; }
	.acts { margin-top: 0.2rem; } .close { margin-top: 0.3rem; }
</style>
