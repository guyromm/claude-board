<script lang="ts">
	// Comments on a selected passage of a doc (guy 11-13): select text -> "Comment"; hover or tap a highlight to read it.
	// One implementation for /docs/<slug> and the summary pages (guy 12-23: "why can't i comment on the docs of summary?").
	// `root` holds the rendered text; change `rendered` whenever its content was re-rendered, so highlights are re-applied.
	import { tick } from 'svelte';
	import { api, fmtTime } from '#lib/api.svelte.ts';
	import { highlight, context, idsAt, norm } from '#lib/anchor.ts';
	import type { DocComment, CommentSel, CommentHover } from '#lib/anchor.ts';
	import { every } from '#lib/poll.ts';
	import CommentBox from '#lib/CommentBox.svelte';
	import CommentPop from '#lib/CommentPop.svelte';

	let { slug, version, current, root, rendered, comments = $bindable([]), composing = $bindable(false) }: {
		slug: string; version: number; current: number; root: HTMLElement | null | undefined; rendered: unknown;
		comments?: DocComment[]; composing?: boolean } = $props();

	let placed = $state<Set<number>>(new Set()); // comments anchored in the shown text
	let sel = $state<CommentSel | null>(null);
	let hover = $state<CommentHover | null>(null);
	let showResolved = $state(false);
	const open = $derived(comments.filter((c) => !c.resolved_at));
	const byId = (id: number) => comments.find((c) => c.id === id);

	export const reload = (s = slug) =>
		api<DocComment[]>(`/doc_comments?slug=eq.${encodeURIComponent(s)}&order=created_at`)
			.then((r) => { if (s === slug) comments = r.data; }).catch(() => {});
	$effect(() => { const s = slug; comments = []; sel = null; composing = false; hover = null; reload(s); });
	$effect(() => { void current; reload(); });
	$effect(() => every(30_000, () => { if (comments.length) reload(); })); // replies and resolves show up by themselves

	// highlights: taken off and put back whenever the text or the open comments change
	let scrolled = '';
	$effect(() => {
		const el = root, cs = open; void rendered;
		if (!el) return;
		let on = true;
		tick().then(() => {
			if (!on) return;
			for (const m of el.querySelectorAll('mark.cmt')) { const p = m.parentNode; m.replaceWith(...m.childNodes); p?.normalize(); }
			const got = new Set<number>();
			for (const c of cs) if (highlight(el, c.quote, c.prefix, c.id)) got.add(c.id);
			placed = got;
			const m = /^#comment-(\d+)$/.exec(location.hash);
			if (m && scrolled !== m[0] && byId(Number(m[1]))) {
				scrolled = m[0];
				tick().then(() => document.getElementById(`comment-${m[1]}`)?.scrollIntoView({ block: 'center' }));
			}
		});
		return () => { on = false; };
	});

	function onSelect() {
		if (composing) return;
		const s = window.getSelection();
		if (!root || !s || s.isCollapsed || !s.rangeCount) { sel = null; return; }
		const r = s.getRangeAt(0);
		if (!root.contains(r.commonAncestorContainer)) { sel = null; return; }
		const quote = norm(r.toString()).trim();
		if (!quote) return;
		const { prefix, suffix } = context(root, r);
		const box = r.getBoundingClientRect();
		sel = { quote: quote.slice(0, 2000), prefix, suffix, version, x: Math.min(box.left + box.width / 2, innerWidth - 60), y: box.bottom };
	}
	const showAt = (t: Element, ids: number[], pinned: boolean) => {
		const m = t.closest('mark.cmt')!.getBoundingClientRect();
		hover = { ids, x: m.left, y: m.bottom + 4, pinned };
	};
	$effect(() => {
		const el = root;
		if (!el) return;
		// selectionchange covers a phone's selection handles too, which send no mouseup or touchend to the text
		let timer: ReturnType<typeof setTimeout>;
		const later = () => { clearTimeout(timer); timer = setTimeout(onSelect, 250); };
		const over = (e: MouseEvent) => {
			if (hover?.pinned) return;
			const ids = idsAt(e.target as Element);
			if (ids.length) showAt(e.target as Element, ids, false); else hover = null;
		};
		const leave = () => { if (!hover?.pinned) hover = null; };
		const click = (e: MouseEvent) => {
			const ids = idsAt(e.target as Element);
			if (ids.length && window.getSelection()?.isCollapsed) showAt(e.target as Element, ids, true);
		};
		document.addEventListener('selectionchange', later);
		el.addEventListener('mouseover', over); el.addEventListener('mouseleave', leave); el.addEventListener('click', click);
		return () => {
			clearTimeout(timer);
			document.removeEventListener('selectionchange', later);
			el.removeEventListener('mouseover', over); el.removeEventListener('mouseleave', leave); el.removeEventListener('click', click);
		};
	});
	async function onsaved(id: number) {
		if (id) { scrolled = `#comment-${id}`; history.replaceState(history.state, '', scrolled); }
		await reload();
	}
	async function resolve(c: DocComment, yes = true) {
		try { await api('/rpc/doc_comment_resolve', { body: { id: c.id, resolved: yes } }); await reload(); }
		catch (e) { alert((e as Error).message); }
	}
	function flash(id: number) {
		const m = root?.querySelector(`mark.cmt[data-cid="${id}"]`);
		if (!m) return;
		m.scrollIntoView({ block: 'center', behavior: 'smooth' });
		m.classList.add('flash'); setTimeout(() => m.classList.remove('flash'), 1600);
	}
	const cut = (q: string, n: number) => (q.length > n ? q.slice(0, n) + '…' : q);
</script>

{#if root}<CommentBox {slug} bind:sel bind:composing {onsaved} />{/if}
<CommentPop {slug} bind:hover {comments} {current} onchanged={() => reload()} />

{#if comments.length}
	<section id="comments" class="clist">
		<h2>Comments <span class="muted">({open.length} open{comments.length > open.length ? `, ${comments.length - open.length} resolved` : ''})</span>
			{#if comments.length > open.length}<button class="link" onclick={() => (showResolved = !showResolved)}>{showResolved ? 'hide' : 'show'} resolved</button>{/if}</h2>
		{#each comments.filter((c) => showResolved || !c.resolved_at) as c (c.id)}
			<div class="ci" class:resolved={c.resolved_at} id="comment-{c.id}">
				<blockquote>{#if placed.has(c.id)}<button class="link q" onclick={() => flash(c.id)}>{cut(c.quote, 200)}</button>{:else}{cut(c.quote, 200)}{/if}</blockquote>
				<div class="body">{c.body}</div>
				<div class="who muted">
					{c.author} · {fmtTime(c.created_at)} · on v{c.version}{#if c.replies}{' · '}<a href="/m/{c.message_id}">{c.replies} {c.replies === 1 ? 'reply' : 'replies'}</a>{/if}
					{#if !c.resolved_at && root && !placed.has(c.id)} · <em>passage not in this version</em>{/if}
					{#if c.resolved_at} · resolved by {c.resolved_by} <button class="link" onclick={() => resolve(c, false)}>reopen</button>
					{:else} · <button class="link" onclick={() => resolve(c)}>resolve</button>{/if}
				</div>
			</div>
		{/each}
	</section>
{/if}

<style>
	:global(mark.cmt) { background: color-mix(in srgb, #f5c542 35%, transparent); color: inherit; border-bottom: 2px solid #e0a800;
		cursor: pointer; border-radius: 2px; }
	:global(mark.cmt mark.cmt) { background: color-mix(in srgb, #f5c542 60%, transparent); }
	:global(mark.cmt.flash) { outline: 2px solid #e0a800; }
	blockquote { margin: 0 0 0.35rem; padding-left: 0.5rem; border-left: 3px solid #e0a800; font-size: 0.8rem; max-height: 6rem; overflow: auto; }
	.body { white-space: pre-wrap; overflow-wrap: anywhere; }
	.who { font-size: 0.75rem; }
	.clist { margin-top: 1.4rem; font-size: 0.88rem; }
	.clist h2 { font-size: 1rem; display: flex; gap: 0.6rem; align-items: baseline; }
	.ci { padding: 0.5rem 0; border-top: 1px solid var(--line); }
	.ci.resolved { opacity: 0.6; }
	.ci:target { background: color-mix(in srgb, #f5c542 18%, transparent); }
	.q { text-align: left; font: inherit; }
</style>
