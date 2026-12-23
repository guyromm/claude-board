<script lang="ts">
	import { page } from '$app/state';
	import { goto } from '$app/navigation';
	import { api, ago, fmtTime, session } from '#lib/api.svelte.ts';
	import { renderDoc } from '#lib/render.ts';
	import { head } from '#lib/title.svelte.ts';
	import { tick, untrack } from 'svelte';
	import { norm, type DocComment as Cmt } from '#lib/anchor.ts';
	import DocComments from '#lib/DocComments.svelte';
	import Attachments, { type Attachment } from '#lib/Attachments.svelte';

	type Doc = { slug: string; title: string; format: 'org' | 'md'; body: string; version: number;
		created_by: string; created_at: string; updated_by: string; updated_at: string };
	type Ver = { version: number; title: string; format: 'org' | 'md'; body: string; saved_by: string; saved_at: string };

	const slug = $derived(page.params.slug ?? '');
	let doc = $state<Doc | null>(null);
	let attachments = $state<Attachment[]>([]); // files attached to this doc (#712)
	$effect(() => { if (doc) head.title = `${doc.title || doc.slug} (doc:${doc.slug})`; });
	let versions = $state<Ver[]>([]);
	// the shown version lives in the URL (?v=N, guy 11-15) so a link opens the same revision; none = current
	const pick = $derived.by(() => {
		const v = Number(page.url.searchParams.get('v'));
		return Number.isInteger(v) && v > 0 && (!doc || v !== doc.version) ? v : null;
	});
	function choose(v: number | null) {
		const u = new URL(page.url.href);
		if (v) u.searchParams.set('v', String(v)); else u.searchParams.delete('v');
		goto(u.pathname + u.search + u.hash, { reset: false });
	}
	let raw = $state(false);
	let html = $state('');
	let error = $state('');

	// comments on a selected passage: lib/DocComments.svelte (shared with the summary pages)
	let comments = $state<Cmt[]>([]);
	let article = $state<HTMLElement | null>(null);
	let composing = $state(false);
	let rendered = $state(0); // bumped each time the article's HTML is rendered anew
	let cbox = $state<DocComments>();
	const open = $derived(comments.filter((c) => !c.resolved_at));

	$effect(() => {
		const s = slug;
		error = ''; doc = null; versions = [];
		api<Doc[]>(`/docs?slug=eq.${encodeURIComponent(s)}`)
			.then((r) => { if (!r.data.length) throw new Error(`no document "${s}"`); doc = r.data[0]; })
			.catch((e) => (error = e.message));
		loadVersions(s);
		attachments = [];
		api<Attachment[]>(`/attachments?doc_slug=eq.${encodeURIComponent(s)}&order=id`).then((r) => (attachments = r.data)).catch(() => {});
	});
	const loadVersions = (s: string) =>
		api<Ver[]>(`/doc_versions?slug=eq.${encodeURIComponent(s)}&order=version.desc`).then((r) => (versions = r.data)).catch(() => {});
	// a new revision saved while the page is open (guy, 11-15): poll the version number; the current view
	// switches to it, an older pinned version (?v=N) stays put and only gains the new entry in the list
	$effect(() => {
		const s = slug;
		const check = () => {
			if (document.hidden || !doc || doc.slug !== s || composing) return;
			api<Doc[]>(`/docs?slug=eq.${encodeURIComponent(s)}&select=version`).then((r) => {
				const v = r.data[0]?.version;
				if (!v || !doc || doc.slug !== s || v === doc.version) return;
				api<Doc[]>(`/docs?slug=eq.${encodeURIComponent(s)}`).then((d) => { if (d.data.length) doc = d.data[0]; });
				loadVersions(s);
			}).catch(() => {});
		};
		const t = setInterval(check, 30_000);
		document.addEventListener('visibilitychange', check);
		return () => { clearInterval(t); document.removeEventListener('visibilitychange', check); };
	});
	// PDF (guy, 11-15): the browser's own print-to-PDF of the rendered doc. Vector text, RTL/Hebrew and links
	// stay right, and no server-side renderer runs on posted HTML. The title names the saved file.
	async function savePdf() {
		if (!doc) return;
		raw = false; composing = false;
		await tick();
		const was = document.title;
		document.title = `${doc.slug}-v${pick ?? doc.version}`;
		const restore = () => { document.title = was; window.removeEventListener('afterprint', restore); };
		window.addEventListener('afterprint', restore);
		window.print();
	}
	const shown = $derived(pick && versions.find((v) => v.version === pick) ? versions.find((v) => v.version === pick)! : doc);
	$effect(() => {
		if (!shown) return;
		const { format, body } = shown;
		renderDoc(format, body).then((h) => (html = h)).catch((e) => (html = `<p class="error">render failed: ${String(e.message)}</p>`));
	});
	// ```mermaid blocks are drawn as diagrams (guy 12-15: the Summary page's topic graphs, and their old versions, readable
	// from Docs); a block that fails to parse stays as code
	let mm = 0;
	async function drawMermaid(el: HTMLElement) {
		const blocks = [...el.querySelectorAll<HTMLElement>('pre > code.language-mermaid')];
		if (!blocks.length) return;
		const mermaid = (await import('mermaid')).default;
		mermaid.initialize({ startOnLoad: false, securityLevel: 'strict', flowchart: { useMaxWidth: true, htmlLabels: true } });
		for (const code of blocks) {
			try {
				const { svg } = await mermaid.render(`doc-mermaid-${++mm}`, code.textContent ?? '');
				const div = document.createElement('div'); div.className = 'mermaid-diagram'; div.innerHTML = svg;
				code.parentElement?.replaceWith(div);
			} catch { /* leave the source visible */ }
		}
	}
	// render the HTML ourselves (not {@html}): diagrams, ticks and comment highlights work on the live nodes
	$effect(() => {
		const el = article, h = html;
		if (!el) return;
		el.innerHTML = h;
		drawMermaid(el);
		untrack(() => rendered++);
	});
	$effect(() => { void rendered; const el = article, cs = open; if (el) wireTicks(el, cs); });

	// Tick boxes (guy 11-30): a Markdown task-list box ("- [ ] item"), and, in docs whose body has the marker
	// <!-- ticks -->, a box at the start of every table row. Ticking leaves a doc comment "✓ ticked" on the item's
	// text (so the doc's author gets the usual board message), unticking resolves it. State = open tick comments.
	const TICK = '✓ ticked';
	const tickOf = (cs: Cmt[], key: string) => cs.find((c) => c.body === TICK && norm(c.quote).trim() === key);
	function wireTicks(el: HTMLElement, cs: Cmt[]) {
		if (!session.current || !doc) return;
		for (const b of el.querySelectorAll('.rowtick')) b.remove();
		const items: { box: HTMLInputElement; key: string }[] = [];
		for (const box of el.querySelectorAll<HTMLInputElement>('li > input[type=checkbox]')) {
			const li = box.parentElement!;
			const key = norm(li.textContent ?? '').trim().slice(0, 2000);
			if (key) items.push({ box, key });
		}
		if ((shown?.body ?? '').includes('<!-- ticks -->')) {
			for (const tr of el.querySelectorAll<HTMLTableRowElement>('tbody tr')) {
				const cell = tr.cells[0];
				const key = norm(cell?.textContent ?? '').trim().slice(0, 2000);
				if (!cell || !key) continue;
				const box = document.createElement('input');
				box.type = 'checkbox';
				box.className = 'rowtick';
				cell.prepend(box);
				items.push({ box, key });
			}
		}
		for (const { box, key } of items) {
			const c = tickOf(cs, key);
			box.disabled = false;
			box.checked = !!c;
			box.title = c ? `ticked by ${c.author}, ${ago(c.created_at)}` : 'Tick: leaves a comment for the doc\'s author';
			box.onclick = (e) => e.stopPropagation();
			box.onchange = async () => {
				box.disabled = true;
				try {
					const cur = tickOf(open, key);
					if (box.checked && !cur) await api('/rpc/doc_comment', { body: { slug: doc!.slug, quote: key, body: TICK,
						version: shown?.version ?? doc!.version, prefix: '', suffix: '' } });
					else if (!box.checked && cur) await api('/rpc/doc_comment_resolve', { body: { id: cur.id, resolved: true } });
					await cbox?.reload();
				} catch (err) { box.checked = !box.checked; alert((err as Error).message); } finally { box.disabled = false; }
			};
		}
	}

	// Click a table header to sort its rows (asc, then desc). Cells that start with a number sort
	// numerically, everything else (dates are ISO) as text. Delegated, since the doc is {@html}.
	const num = (s: string) => { const m = /^[+-]?\d[\d,]*(\.\d+)?%?$/.exec(s.trim()); return m ? Number(m[0].replace(/[,%]/g, '')) : null; };
	function sortTable(e: MouseEvent) {
		const th = (e.target as HTMLElement).closest('th');
		const table = th?.closest('table');
		const body = table?.tBodies[0];
		if (!th || !table || !body) return;
		const col = Array.from(th.parentElement!.children).indexOf(th);
		const dir = th.dataset.sort === 'asc' ? 'desc' : 'asc';
		table.querySelectorAll('th[data-sort]').forEach((h) => delete (h as HTMLElement).dataset.sort);
		th.dataset.sort = dir;
		const key = (r: HTMLTableRowElement) => r.cells[col]?.textContent ?? '';
		const rows = Array.from(body.rows);
		const allNum = rows.every((r) => key(r).trim() === '' || num(key(r)) !== null);
		rows.sort((a, b) => {
			const x = key(a), y = key(b);
			const c = allNum ? (num(x) ?? -Infinity) - (num(y) ?? -Infinity) : x.localeCompare(y, undefined, { numeric: true, sensitivity: 'base' });
			return dir === 'asc' ? c : -c;
		});
		body.append(...rows);
	}
</script>

<p><a href="/docs">← All docs</a></p>
{#if error}<p class="error">{error}</p>{/if}
{#if doc && shown}
	<header class="meta muted">
		<span class="mono">doc:{doc.slug}</span>
		· {shown.format}
		· <select value={pick ?? ''} onchange={(e) => choose(Number(e.currentTarget.value) || null)}>
			<option value="">v{doc.version} (current, {fmtTime(doc.updated_at)}, {doc.updated_by})</option>
			{#each versions as v}<option value={v.version}>v{v.version} ({fmtTime(v.saved_at)}, {v.saved_by})</option>{/each}
		</select>
		{#if versions.length}· <a href="/docs/{doc.slug}/diff?{pick ? `to=${pick}` : `to=${doc.version}`}">changes</a>{/if}
		· created by {doc.created_by} {ago(doc.created_at)}
		· <button class="link" onclick={() => (raw = !raw)}>{raw ? 'rendered' : 'source'}</button>
		· <button class="link" onclick={savePdf} title="Print view: choose 'Save as PDF' as the destination">PDF</button>
		{#if open.length}· <a href="#comments">{open.length} comment{open.length === 1 ? '' : 's'}</a>{/if}
	</header>
	<div class="print-head">{shown.title || doc.slug} <span>doc:{doc.slug} · v{pick ?? doc.version} · {fmtTime(pick ? (versions.find((v) => v.version === pick)?.saved_at ?? doc.updated_at) : doc.updated_at)}</span></div>
	{#if raw}<pre class="raw">{shown.body}</pre>{:else}<!-- svelte-ignore a11y_click_events_have_key_events, a11y_no_noninteractive_element_interactions, a11y_mouse_events_have_key_events -->
		<article class="doc panel" bind:this={article} onclick={sortTable}></article>
		<p class="hint muted">Select any passage to comment on it. The doc's author gets a board message.</p>{/if}

	{#if attachments.length}<section class="attachments"><h2>Attached files</h2><Attachments items={attachments} /></section>{/if}

	<DocComments bind:this={cbox} slug={doc.slug} version={shown.version} current={doc.version} root={raw ? null : article} {rendered} bind:comments bind:composing />
{/if}

<style>
	.meta { font-size: 0.8rem; margin-bottom: 0.8rem; display: flex; gap: 0.3rem; align-items: center; flex-wrap: wrap; }
	.meta select { width: auto; font-size: 0.78rem; padding: 0.05rem 0.3rem; }
	.hint { font-size: 0.75rem; margin: 0.3rem 0 0; }
	.raw { white-space: pre-wrap; font-family: var(--mono); font-size: 0.82rem; }
	.doc { padding: 1rem 1.4rem; line-height: 1.55; overflow-wrap: anywhere; }
	/* the page is full width (wide tables); keep running text at a readable measure */
	.doc :global(:is(p, ul, ol, blockquote, pre, h1, h2, h3, h4)) { max-width: 72rem; }
	.doc :global(h1) { font-size: 1.5rem; margin: 0.4rem 0 0.8rem; }
	.doc :global(h2) { font-size: 1.2rem; margin: 1.4rem 0 0.5rem; border-bottom: 1px solid var(--line); padding-bottom: 0.2rem; }
	.doc :global(h3) { font-size: 1.05rem; margin: 1.1rem 0 0.4rem; }
	.doc :global(h4) { font-size: 0.95rem; margin: 0.9rem 0 0.3rem; }
	.doc :global(table) { border-collapse: collapse; margin: 0.6rem 0; font-size: 0.85rem; display: block; overflow-x: auto; }
	.doc :global(th), .doc :global(td) { border: 1px solid var(--line); padding: 0.25rem 0.55rem; text-align: left; vertical-align: top; }
	.doc :global(th) { cursor: pointer; user-select: none; }
	.doc :global(th[data-sort='asc'])::after { content: ' ▲'; font-size: 0.7em; }
	.doc :global(th[data-sort='desc'])::after { content: ' ▼'; font-size: 0.7em; }
	.doc :global(th) { background: color-mix(in srgb, var(--line) 40%, transparent); }
	.doc :global(pre) { background: color-mix(in srgb, var(--line) 30%, transparent); padding: 0.6rem 0.8rem; border-radius: 6px;
		overflow-x: auto; font-size: 0.8rem; }
	.doc :global(code) { font-family: var(--mono); font-size: 0.85em; }
	.doc :global(ul), .doc :global(ol) { padding-left: 1.4rem; }
	.doc :global(li) { margin: 0.15rem 0; }
	.doc :global(blockquote) { border-left: 3px solid var(--line); margin: 0.6rem 0; padding-left: 0.8rem; color: var(--muted, inherit); }
	.print-head { display: none; }
	/* print / Save as PDF: only the title line and the doc itself, black on white, tables unclipped */
	@media print {
		@page { margin: 14mm 12mm; }
		:global(html), :global(body) { background: #fff !important; padding: 0 !important; margin: 0 !important; }
		/* the site bar, alerts and the chat dock (siblings of <main>), and everything on this page but the doc */
		:global(body > div > :not(main)), :global(main > :not(.print-head, .doc, .raw)) { display: none !important; }
		:global(main) { max-width: none !important; width: auto !important; padding: 0 !important; margin: 0 !important; }
		.print-head { display: block; font-size: 1.1rem; font-weight: 600; color: #000; border-bottom: 1px solid #999;
			padding-bottom: 0.3rem; margin-bottom: 0.8rem; }
		.print-head span { display: block; font-size: 0.75rem; font-weight: 400; color: #555; }
		.doc, .raw { border: 0 !important; box-shadow: none !important; background: #fff !important; color: #000 !important;
			padding: 0 !important; margin: 0 !important; }
		.doc :global(*) { color: #000 !important; }
		.doc :global(a) { color: #1a4fb4 !important; text-decoration: underline; }
		.doc :global(mark.cmt) { background: none !important; border: 0 !important; }
		.doc :global(table) { display: table; overflow: visible; font-size: 0.75rem; }
		.doc :global(th), .doc :global(td) { border: 1px solid #999 !important; }
		.doc :global(th) { background: #eee !important; }
		.doc :global(tr), .doc :global(pre), .doc :global(blockquote) { break-inside: avoid; }
		.doc :global(:is(h1, h2, h3, h4)) { break-after: avoid; }
		.doc :global(th)::after { content: none !important; }
		.doc :global(pre) { white-space: pre-wrap; background: #f3f3f3 !important; }
		.doc :global(:is(p, ul, ol, blockquote, pre, h1, h2, h3, h4)) { max-width: none; }
	}
	:global(.doc input[type=checkbox]) { cursor: pointer; margin-right: 0.35rem; }
	:global(.doc .rowtick) { vertical-align: middle; }
</style>
