<script lang="ts">
	// The box that opens on a selected passage of a doc: a 💬 button, then the comment form. It saves the comment itself.
	// Used by DocComments.svelte (doc and summary pages) and by a doc's changes view.
	import { api } from '#lib/api.svelte.ts';
	import type { CommentSel } from '#lib/anchor.ts';

	let { slug, sel = $bindable(), composing = $bindable(false), label = '💬 Comment', onsaved }: {
		slug: string; sel: CommentSel | null; composing?: boolean; label?: string; onsaved: (id: number) => unknown } = $props();
	let draft = $state('');
	let saving = $state(false);
	let error = $state('');
	const cancel = () => { sel = null; composing = false; error = ''; };
	async function save() {
		if (!sel || !draft.trim()) return;
		saving = true; error = '';
		try {
			const { quote, prefix, suffix, version } = sel;
			const r = await api<{ id: number }>('/rpc/doc_comment', { body: { slug, quote, prefix, suffix, version, body: draft.trim() } });
			draft = ''; cancel(); window.getSelection()?.removeAllRanges();
			await onsaved(r.data?.id);
		} catch (e) { error = (e as Error).message; } finally { saving = false; }
	}
</script>

{#if sel}
	<div class="cbox" class:small={!composing} style="left:{Math.max(8, Math.min(sel.x - 160, innerWidth - 336))}px; top:{Math.max(8, Math.min(sel.y + 6, innerHeight - (composing ? 240 : 50)))}px">
		{#if !composing}
			<button onmousedown={(e) => e.preventDefault()} onclick={() => (composing = true)}>{label}</button>
		{:else}
			<blockquote>{sel.quote.length > 220 ? sel.quote.slice(0, 220) + '…' : sel.quote}</blockquote>
			<!-- svelte-ignore a11y_autofocus -->
			<textarea bind:value={draft} rows="4" placeholder="Your comment (Ctrl+Enter saves)" autofocus
				onkeydown={(e) => { if (e.key === 'Enter' && (e.metaKey || e.ctrlKey)) save(); if (e.key === 'Escape') cancel(); }}></textarea>
			{#if error}<p class="error">{error}</p>{/if}
			<div class="row">
				<button onclick={save} disabled={saving || !draft.trim()}>{saving ? 'Saving…' : 'Save'}</button>
				<button class="link" onclick={cancel}>cancel</button>
			</div>
		{/if}
	</div>
{/if}

<style>
	.cbox { position: fixed; z-index: 50; background: var(--bg, #fff); border: 1px solid var(--line); border-radius: 8px;
		box-shadow: 0 6px 24px rgba(0,0,0,0.18); padding: 0.5rem; width: min(320px, calc(100vw - 16px)); font-size: 0.85rem; }
	.cbox.small { width: auto; padding: 0.2rem; }
	textarea { width: 100%; box-sizing: border-box; font: inherit; }
	blockquote { margin: 0 0 0.35rem; padding-left: 0.5rem; border-left: 3px solid #e0a800; font-size: 0.8rem; max-height: 6rem; overflow: auto; }
	.row { display: flex; gap: 0.6rem; align-items: center; margin-top: 0.3rem; }
</style>
