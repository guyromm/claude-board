<script lang="ts">
	// One code review: header, decision, file filter, diff with line comments, general comments. Used by /reviews/[id]
	// (standalone: rev, filter and keys wired to the URL and window) and by /reviews/batch (guy 11-26: many small reviews
	// of one repo on one screen; group=true: the latest rev, no URL state, no window keys, the batch page drives decide()).
	import Md from '#lib/Md.svelte';
	import { page } from '$app/state';
	import { goto, replaceState } from '$app/navigation';
	import { tick } from 'svelte';
	import { api, ago, fmtTime, session } from '#lib/api.svelte.ts';
	import { parseDiff, generatedKind, foldMatcher, type DFile, type DLine } from '#lib/udiff.ts';
	import { head } from '#lib/title.svelte.ts';
	import { hl, langOf } from '#lib/hl.ts';
	import { RISK_HELP, factTitle, isBlocking } from '#lib/reviewFacts.ts';
	import ReviewHolds from '#lib/ReviewHolds.svelte';
	// why a review got its risk tier (the same rule as board.review_classify): the high-risk facts, else what made it low/medium
	const HIGH = ['destructive', 'secrets', 'agent-client', 'permissions'];
	const LOWOK = ['frontend', 'docs', 'instructions', 'tests', 'generated'];
	const esc = (t: string) => t.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;');
	// syntax-highlighted HTML for a line or word segment (guy 11-29); plain escaped text for unknown file types
	const code = (t: string, lang: string | null) => hl(t, lang) ?? esc(t);

	type R = { id: number; agent: string; repo: string; repo_name: string; remote: string | null; branch: string; base: string; title: string; description: string;
		compare_url: string | null; task_path: string | null; status: string; decided_by: string | null; decided_at: string | null;
		decision_note: string | null; merged_sha: string | null; deploy_state: string; deploy_env?: string | null; deployed_at?: string | null;
		task_paths?: string[]; depends_on?: number[]; needed_by?: number[];
		missing_at?: string[] | null; waiting_tasks?: string[] | null; facts?: string[] | null; risk?: string | null; superseded_by?: number[] | null; superseded_share?: number | null; adds?: number; dels?: number; rev: number; head_sha: string | null; created_at: string; updated_at: string };
	type Rev = { review_id: number; rev: number; head_sha: string | null; base_sha: string | null; files: number; adds: number; dels: number; note: string | null; created_at: string };
	type C = { id: number; review_id: number; rev: number; path: string; side: 'old' | 'new'; line: number | null; quote: string;
		body: string; author: string; created_at: string; resolved_at: string | null; resolved_by: string | null };

	let { id, group = false, ondecided }: { id: number; group?: boolean; ondecided?: (id: number, status: string) => void } = $props();
	let r = $state<R | null>(null);
	$effect(() => { if (r && !group) head.title = `Review #${r.id} ${r.agent}: ${r.title}`; });
	let revs = $state<Rev[]>([]);
	let diffText = $state('');
	let comments = $state<C[]>([]);
	let error = $state('');
	let collapsed = $state<Set<string>>(new Set());

	let groupRev = $state<number | null>(null);
	const want = $derived(group ? groupRev : Number(page.url.searchParams.get('rev')) || null);
	const rev = $derived(want && revs.some((v) => v.rev === want) ? want : (revs[0]?.rev ?? null));
	const files = $derived<DFile[]>(diffText ? parseDiff(diffText) : []);

	// FILE FILTER (guy, 11-13): a regexp on the full path, live, plus which changes a file has. Both in the URL
	// (?f=...&has=adds|dels|both) next to ?rev, so a filtered view can be shared and survives a reload.
	let fq = $state(group ? '' : page.url.searchParams.get('f') ?? '');
	let fmode = $state<'all' | 'adds' | 'dels' | 'both'>((!group && ['adds', 'dels', 'both'].includes(page.url.searchParams.get('has') ?? '') ? page.url.searchParams.get('has') : 'all') as 'all');
	const fre = $derived.by(() => { try { return fq.trim() ? new RegExp(fq.trim(), 'i') : null; } catch { return undefined; } });
	const shown = $derived(files.filter((f) =>
		(fre === null || fre === undefined || fre.test(f.path) || fre.test(f.oldPath))
		&& (fmode === 'all' || (fmode === 'adds' ? f.adds > 0 : fmode === 'dels' ? f.dels > 0 : f.adds > 0 && f.dels > 0))));
	$effect(() => {
		if (group) return;
		const u = new URLSearchParams(location.search);
		if (fq.trim()) u.set('f', fq.trim()); else u.delete('f');
		if (fmode !== 'all') u.set('has', fmode); else u.delete('has');
		const next = u.toString() ? `?${u}` : '';
		if (next !== location.search) replaceState(`${location.pathname}${next}${location.hash}`, {});
	});

	// WHOLE FILES (guy, 11-13: "link to the git UI"): the file at the reviewed commit and its whole-file comparison open in
	// the review's git host. git.webgma.co.il: /<repo>/blob/<sha>/<path> and /<repo>/compare/<base>...<head>?path=<p>&context=full
	// (gitolite, #2452); GitHub/GitLab: their blob and compare pages.
	const GIT_FILE_LINKS = true;   // gitolite: blob + whole-file compare live since 21:0xZ 11-13 (review #40, #2458)
	const curRev = $derived(revs.find((v) => v.rev === rev));
	function host(): { kind: 'git' | 'github' | 'gitlab'; base: string } | null {
		const c = r?.compare_url; if (!c) return null;
		const m = /^(https:\/\/(git\.webgma\.co\.il|github\.com|gitlab\.com)\/.+?)\/(?:-\/)?compare\//.exec(c);
		if (!m) return null;
		// git.webgma.co.il: the blob + whole-file compare routes aren't live yet (asked of gitolite, #2452); until then
		// no per-file links there (the compare page 500s on SHAs). Flip GIT_FILE_LINKS once gitolite confirms.
		if (m[2] === 'git.webgma.co.il' && !GIT_FILE_LINKS) return null;
		return { kind: m[2] === 'github.com' ? 'github' : m[2] === 'gitlab.com' ? 'gitlab' : 'git', base: m[1] };
	}
	function blobUrl(path: string, sha: string | null | undefined): string | null {
		const h = host(); if (!h || !sha) return null;
		const p = path.split('/').map(encodeURIComponent).join('/');
		return h.kind === 'gitlab' ? `${h.base}/-/blob/${sha}/${p}` : `${h.base}/blob/${sha}/${p}`;
	}
	function fullCompareUrl(path: string): string | null {
		const h = host(); const v = curRev; if (!h || !v?.head_sha || !v.base_sha) return null;
		if (h.kind === 'git') return `${h.base}/compare/${v.base_sha}...${v.head_sha}?path=${encodeURIComponent(path)}&context=full`;
		if (h.kind === 'github') return `${h.base}/compare/${v.base_sha}...${v.head_sha}`;   // GitHub: the commit range; expand the file there
		return `${h.base}/-/compare/${v.base_sha}...${v.head_sha}`;
	}
	const isAdmin = $derived(!!session.current?.is_admin);

	// board's pre-review of this review's group (guy 12-08), shown above the description
	type Pre = { review_id: number; grp: string; verdict: string; note: string; summary: string | null; saved_at: string; saved_by: string; stale: boolean };
	let pre = $state<Pre | null>(null);
	// earlier pre-reviews of this review (guy 12-08: keep the history), newest first
	type PreV = { review_id: number; grp: string; version: number; verdict: string; note: string; saved_at: string; saved_by: string };
	let preV = $state<PreV[]>([]);
	async function loadAll() {
		try {
			const [a, b] = await Promise.all([
				api<R[]>(`/reviews?id=eq.${id}`),
				api<Rev[]>(`/review_revs?review_id=eq.${id}&select=review_id,rev,head_sha,base_sha,files,adds,dels,note,created_at&order=rev.desc`),
			]);
			if (!a.data.length) throw new Error(`no review #${id}`);
			r = a.data[0]; revs = b.data;
			api<Pre[]>(`/review_prereviews?review_id=eq.${id}`).then((x) => (pre = x.data[0] ?? null)).catch(() => {});
			api<PreV[]>(`/review_prereview_versions?review_id=eq.${id}&order=version.desc`).then((x) => (preV = x.data)).catch(() => {});
			await loadComments();
		} catch (e) { error = (e as Error).message; }
	}
	// extra start-folded paths, set per deployment in board.policy.review_fold (#850/1); loaded once per page
	let setFold = $state<(p: string) => boolean>(() => false);
	api<{ pattern: string }[]>('/review_fold').then((x) => {
		const m = foldMatcher(x.data.map((d) => d.pattern));
		setFold = m;
		const hit = parseDiff(diffText).filter((f) => m(f.path)).map((f) => f.path); // the diff may have arrived first
		if (hit.length) collapsed = new Set([...collapsed, ...hit]);
	}).catch(() => {});
	const loadComments = () => api<C[]>(`/review_comments?review_id=eq.${id}&order=created_at`).then((x) => (comments = x.data));
	$effect(() => { void id; r = null; revs = []; diffText = ''; comments = []; error = ''; loadAll(); });
	$effect(() => {
		const v = rev;
		if (v === null) return;
		api<{ diff: string }[]>(`/review_revs?review_id=eq.${id}&rev=eq.${v}&select=diff`).then((x) => {
			diffText = x.data[0]?.diff ?? '';
			const big = new Set<string>();
			for (const f of parseDiff(diffText)) if (f.adds + f.dels > 600 || generatedKind(f) || setFold(f.path)) big.add(f.path); // big, machine-written or set by the deployment: folded (#850, #850/1)
			collapsed = big;
			const m = group ? null : /^#c(\d+)$/.exec(location.hash);
			if (m) tick().then(() => document.getElementById(`c${m[1]}`)?.scrollIntoView({ block: 'center' }));
		}).catch((e) => (error = e.message));
	});

	const here = $derived(comments.filter((c) => c.rev === rev));
	const elsewhere = $derived(comments.filter((c) => c.rev !== rev));
	const general = $derived(here.filter((c) => !c.path));
	const key = (path: string, side: string, line: number | undefined) => `${path}|${side}|${line}`;
	const byLine = $derived.by(() => {
		const m = new Map<string, C[]>();
		for (const c of here) if (c.path && c.line != null) { const k = key(c.path, c.side, c.line); m.set(k, [...(m.get(k) ?? []), c]); }
		return m;
	});
	// a line's comments: new-side ones on + and context lines, old-side ones on - lines (and context, by old number)
	function lineComments(path: string, l: DLine): C[] {
		const out: C[] = [];
		if (l.new !== undefined) out.push(...(byLine.get(key(path, 'new', l.new)) ?? []));
		if (l.old !== undefined) out.push(...(byLine.get(key(path, 'old', l.old)) ?? []));
		return out;
	}
	const fileComments = (path: string) => here.filter((c) => c.path === path && c.line == null);

	// composing: a line (click its number) or a selection inside a line
	let compose = $state<{ path: string; side: 'old' | 'new'; line: number | null; quote: string } | null>(null);
	let draft = $state(''), saving = $state(false), cerr = $state('');
	const sideOf = (l: DLine): 'old' | 'new' => (l.t === '-' ? 'old' : 'new');
	const numOf = (l: DLine) => (l.t === '-' ? l.old! : l.new!);
	function startLine(path: string, l: DLine) { compose = { path, side: sideOf(l), line: numOf(l), quote: '' }; draft = ''; cerr = ''; }
	function onSelect() {
		setTimeout(() => {
			const s = window.getSelection();
			if (!s || s.isCollapsed || !s.rangeCount) return;
			const rg = s.getRangeAt(0);
			const el = (rg.startContainer.nodeType === 1 ? rg.startContainer as Element : rg.startContainer.parentElement)?.closest('tr[data-path]') as HTMLElement | null;
			if (!el) return;
			const quote = rg.toString().trim();
			if (!quote) return;
			compose = { path: el.dataset.path!, side: el.dataset.side as 'old' | 'new', line: Number(el.dataset.line), quote: quote.slice(0, 4000) };
			if (!draft) cerr = '';
		}, 0);
	}
	async function save() {
		if (!compose || !draft.trim() || rev === null) return;
		saving = true; cerr = '';
		try {
			await api('/rpc/review_comment', { body: { id, body: draft.trim(), rev, path: compose.path, side: compose.side,
				line: compose.line, quote: compose.quote } });
			compose = null; draft = ''; window.getSelection()?.removeAllRanges();
			await loadComments();
		} catch (e) { cerr = (e as Error).message; } finally { saving = false; }
	}
	let generalDraft = $state('');
	// the general-comment form is rarely used (guy 12-02): folded under the file list until opened (or Alt+C)
	let generalOpen = $state(false);
	async function saveGeneral() {
		if (!generalDraft.trim()) return;
		try { await api('/rpc/review_comment', { body: { id, body: generalDraft.trim(), rev } }); generalDraft = ''; await loadComments(); }
		catch (e) { alert((e as Error).message); }
	}
	async function resolve(c: C, yes = true) {
		try { await api('/rpc/review_comment_resolve', { body: { id: c.id, resolved: yes } }); await loadComments(); }
		catch (e) { alert((e as Error).message); }
	}

	// decision
	let reason = $state(''), deciding = $state(false), derr = $state('');
	// exported for /reviews/batch (its Alt+A / Alt+J and "approve all"); resolves true when the decision went through
	export async function decide(decision: 'approve' | 'changes'): Promise<boolean> {
		if (deciding || !canDecide) return false;
		deciding = true; derr = '';
		try {
			await api('/rpc/review_decide', { body: { id, decision, note: reason.trim() || null } }); reason = ''; await loadAll();
			ondecided?.(id, r?.status ?? '');
			return true;
		}
		catch (e) { derr = (e as Error).message; return false; } finally { deciding = false; }
	}
	export const status = () => r?.status ?? null;

	const pickRev = (v: number) => (group ? (groupRev = v) : goto(`/reviews/${id}?rev=${v}`, { replaceState: true }));
	const toggle = (p: string) => { const s = new Set(collapsed); if (s.has(p)) s.delete(p); else s.add(p); collapsed = s; };
	const anchor = (p: string) => (group ? `r${id}-f-` : 'f-') + p.replace(/[^\w.-]+/g, '_');
	const label: Record<string, string> = { open: 'to review', approved: 'approved: the agent merges', changes: 'changes requested',
		merged: 'merged', closed: 'closed' };
	const openCount = $derived(comments.filter((c) => !c.resolved_at).length);

	// keyboard (guy, 11-16; 11-26: reject moved from Alt+R to Alt+J): Alt+A approve, Alt+J request changes, Alt+F the file
	// filter, Alt+C the general comment box. Alt+R is the layout's Reviews menu key again.
	// Capture phase, so they win over the layout's Alt+A/R/C menu shortcuts on this page (it skips defaultPrevented).
	let filterEl = $state<HTMLInputElement | null>(null), generalEl = $state<HTMLTextAreaElement | null>(null);
	// a decided (even merged) review can be decided again (guy 12-08); only an abandoned (closed) one is final
	const canDecide = $derived(!!r && isAdmin && r.status !== 'closed');
	$effect(() => {
		if (group) return;
		const onKey = (e: KeyboardEvent) => {
			if (!e.altKey || e.ctrlKey || e.metaKey) return;
			const k = e.code.startsWith('Key') ? e.code.slice(3).toLowerCase() : '';
			const go = (f: () => void) => { e.preventDefault(); f(); };
			if (k === 'a' && canDecide) go(() => { if (!deciding) decide('approve'); });
			else if (k === 'j' && canDecide) go(() => { if (!deciding) decide('changes'); });
			else if (k === 'f' && filterEl) go(() => { filterEl!.focus(); filterEl!.select(); });
			else if (k === 'c') { generalOpen = true; go(() => setTimeout(() => { generalEl?.scrollIntoView({ block: 'center' }); generalEl?.focus(); }, 0)); }
		};
		window.addEventListener('keydown', onKey, true);
		return () => window.removeEventListener('keydown', onKey, true);
	});
</script>

{#snippet thread(cs: C[])}
	{#each cs as c (c.id)}
		<div class="cm" class:resolved={c.resolved_at} id="c{c.id}">
			<div class="who muted">{c.author} · {ago(c.created_at)}{c.resolved_at ? ` · resolved by ${c.resolved_by}` : ''}
				· <a href="#c{c.id}">link</a> ·
				{#if c.resolved_at}<button class="link" onclick={() => resolve(c, false)}>reopen</button>{:else}<button class="link" onclick={() => resolve(c)}>resolve</button>{/if}</div>
			{#if c.quote}<blockquote>{c.quote.length > 300 ? c.quote.slice(0, 300) + '…' : c.quote}</blockquote>{/if}
			<div class="body">{c.body}</div>
		</div>
	{/each}
{/snippet}

{#snippet composer()}
	<div class="composer">
		{#if compose?.quote}<blockquote>{compose.quote.length > 300 ? compose.quote.slice(0, 300) + '…' : compose.quote}</blockquote>{/if}
		<!-- svelte-ignore a11y_autofocus -->
		<textarea bind:value={draft} rows="3" autofocus placeholder="Comment on {compose?.path} {compose?.side} line {compose?.line} (Ctrl+Enter saves)"
			onkeydown={(e) => { if (e.key === 'Enter' && (e.ctrlKey || e.metaKey)) save(); if (e.key === 'Escape') compose = null; }}></textarea>
		{#if cerr}<p class="error">{cerr}</p>{/if}
		<div class="row"><button onclick={save} disabled={saving || !draft.trim()}>{saving ? 'Saving…' : 'Comment'}</button>
			<button class="link" onclick={() => (compose = null)}>cancel</button></div>
	</div>
{/snippet}

{#if error}<p class="error">{error}</p>{/if}
{#if r}
	<!-- WHERE THIS CODE LIVES (guy, 11-13): the repo, the branch and a link to the git UI, up top -->
	<div class="repo panel">
		<div class="rname">
			<span class="lbl muted">repo</span>
			{#if r.compare_url}<a class="mono big" href={r.compare_url.replace(/\/(-\/)?compare\/.*$/, '')} target="_blank" rel="noopener">{r.repo_name}</a>
			{:else}<span class="mono big">{r.repo_name}</span>{/if}
			<span class="mono br">{r.branch} → {r.base}</span>
			{#if r.remote}<span class="muted mono rem" title="git remote">{r.remote}</span>{/if}
		</div>
		{#if r.compare_url}
			<a class="gitbtn" href={r.compare_url} target="_blank" rel="noopener">Open in {r.compare_url.includes('git.webgma.co.il') ? 'git UI' : r.compare_url.includes('github.com') ? 'GitHub' : r.compare_url.includes('gitlab.com') ? 'GitLab' : 'git'} ↗</a>
		{:else}
			<span class="muted small">no git UI link yet: {r.agent} re-runs <code>board review submit</code> to send its remote</span>
		{/if}
		<!-- guy 12-02: the approve / request-changes form on the same row as the repo, branch and git link -->
		<section class="decide inrow">
			{#if r.decided_at}<p class="small">Decision: <b>{r.status === 'approved' ? 'approved' : r.status === 'changes' ? 'changes requested' : r.status}</b>
				by {r.decided_by} {ago(r.decided_at)}{#if r.decision_note}: {r.decision_note}{/if}{#if r.merged_sha} · merged {r.merged_sha.slice(0, 10)}{/if}</p>{/if}
			{#if isAdmin && r.status !== 'closed'}
				<textarea bind:value={reason} rows="1" placeholder="Note for the agent (required for 'request changes' unless there are open comments)"></textarea>
				{#if derr}<p class="error">{derr}</p>{/if}
				<div class="row">
					<button class="ok" onclick={() => decide('approve')} disabled={deciding} title={group ? undefined : "Alt+A"}>✓ Approve</button>
					<button class="no" onclick={() => decide('changes')} disabled={deciding} title={group ? undefined : "Alt+J"}>✗ Request changes</button>
				</div>
			{:else if !r.decided_at}<p class="muted small">Waiting for guy's review.</p>{/if}
		</section>
	</div>
	<h1 class="title">{#if group}<a href="/reviews/{r.id}" title="open this review on its own page">{r.title}</a>{:else}{r.title}{/if}</h1>
	<div class="meta muted">
		<span class="badge s-{r.status}">{label[r.status]}</span>
		{#if r.depends_on?.length}<span class="small">depends on {#each r.depends_on as d, i}{#if i}, {/if}<a href="/reviews/{d}">!{d}</a>{/each}</span>{/if}
		{#if r.needed_by?.length}<span class="small">needed by {#each r.needed_by as d, i}{#if i}, {/if}<a href="/reviews/{d}">!{d}</a>{/each}</span>{/if}
		{#if r.task_paths?.length}<span class="small">tasks {#each r.task_paths as tp, i}{#if i}, {/if}<a href="/tasks/{tp}">#{tp}</a>{/each}</span>{/if}
		{#if r.deploy_state}<span class="badge d-{r.deploy_state}" title={r.deployed_at ? `deployed ${fmtTime(r.deployed_at)}` : ''}>{r.deploy_state === 'live' ? `Live${r.deploy_env && r.deploy_env !== 'prod' ? ` (${r.deploy_env})` : ''}` : r.deploy_state === 'pending' ? 'Pending deploy' : 'Not deployed'}</span>{/if}
		#{r.id} · {r.agent}
		· rev <select value={rev} onchange={(e) => pickRev(Number(e.currentTarget.value))}>
			{#each revs as v}<option value={v.rev}>{v.rev} · {fmtTime(v.created_at)} · {v.head_sha?.slice(0, 8) ?? ''} · +{v.adds} −{v.dels}</option>{/each}
		</select>
		{#if r.task_path}· <a href="/tasks/{r.task_path}">#{r.task_path}</a>{/if}
		· {openCount} open comment{openCount === 1 ? '' : 's'}
	</div>
	{#if isBlocking(r)}<p class="small"><ReviewHolds {r} /></p>{/if}
	<!-- the rule-based triage, right under the meta line (guy 12-15, #1011): risk and why, facts, superseded -->
	{#if r.risk || r.facts?.length || r.superseded_share}
		{@const why = r.risk === 'high' ? (r.facts ?? []).filter((f) => HIGH.includes(f)).join(', ')
			: r.risk === 'low' ? 'only ' + (r.facts ?? []).filter((f) => LOWOK.includes(f)).join(', ') + ', under 400 lines'
			: (r.facts ?? []).some((f) => !LOWOK.includes(f)) ? (r.facts ?? []).filter((f) => !LOWOK.includes(f)).join(', ') : '400+ lines'}
		<div class="triage small">
			{#if r.risk}<span class="badge r-{r.risk}" title={RISK_HELP[r.risk]}>{r.risk} risk</span>
				<span class="muted">({why})</span>{/if}
			{#if r.facts?.length}· facts: {#each r.facts as fa, i}{#if i}, {/if}<span class="fact" title={factTitle(fa)}>{fa}</span>{/each}{/if}
			{#if r.superseded_by?.length}· <b>superseded</b>: {Math.round((r.superseded_share ?? 0) * 100)}% of its added lines replaced by
				{#each r.superseded_by as x, i}{#if i}, {/if}<a href="/reviews/{x}">!{x}</a>{/each}
			{:else if r.superseded_share}· {Math.round(r.superseded_share * 100)}% of its added lines changed by later live reviews{/if}
			<a class="muted" href="/reviews?view=group" title="rule-based, no model: board.review_classify">ⓘ</a>
		</div>
	{/if}


	<!-- guy 12-02: the decision form first, full width; then two columns: the description above the file list on the left
	     (sticky; a click on a file scrolls the right column there), the diffs on the right. On a phone it stacks. -->
	<div class="layout">
	<aside class="side">
		{#if pre}
		<fieldset class="pre panel" id="prereview">
			<legend>Pre-review by {pre.saved_by} · {ago(pre.saved_at)} · group <a href={pre.grp.startsWith('!') ? `/reviews/${pre.grp.slice(1)}` : `/tasks/${pre.grp}`}>{pre.grp.startsWith('!') ? pre.grp : '#' + pre.grp}</a>{#if pre.stale} · <span class="muted">out of date: the group changed since, a new one is due</span>{/if}</legend>
			<p><span class="badge pv-{pre.verdict}">{pre.verdict}</span></p>
			<Md text={pre.note} />
			{#if pre.summary}<details><summary class="small">The whole group</summary><Md text={pre.summary} /></details>{/if}
			{#if preV.length}<details><summary class="small">Earlier pre-reviews ({preV.length})</summary>
				{#each preV as v (v.grp + ":" + v.version)}<div class="prev"><p class="small muted">v{v.version} · {fmtTime(v.saved_at)} · <span class="badge pv-{v.verdict}">{v.verdict}</span></p><Md text={v.note} /></div>{/each}
			</details>{/if}
		</fieldset>
		{/if}
		{#if r.description}<div class="desc panel"><Md text={r.description} /></div>{/if}
		{#if revs.find((v) => v.rev === rev)?.note}<p class="muted small">rev {rev}: {revs.find((v) => v.rev === rev)?.note}</p>{/if}
		{#if files.length}
		<div class="fbar">
			<input type="search" bind:this={filterEl} title="Alt+F" placeholder="filter files by path (regexp), e.g. ^web/.*\.svelte$" bind:value={fq} class:bad={fre === undefined} />
			<span class="seg">
				{#each [['all', 'all'], ['adds', 'with +'], ['dels', 'with −'], ['both', '+ and −']] as [k, l]}
					<button class:on={fmode === k} onclick={() => (fmode = k as typeof fmode)}>{l}</button>
				{/each}
			</span>
			<span class="muted small">{shown.length} of {files.length} files{#if fre === undefined} · <span class="minus">invalid regexp</span>{/if}</span>
		</div>
		<nav class="toc">
			{#each shown as f}<a href="#{anchor(f.path)}" title="{f.status === 'renamed' ? `${f.oldPath} → ${f.newPath}` : f.path} (+{f.adds} −{f.dels}{f.status !== 'modified' ? `, ${f.status}` : ''})"><span class="mono fp">{f.path}</span>{#if f.status === 'added'}<span class="ft new">new</span>{:else if f.status === 'deleted'}<span class="ft gone">deleted</span>{:else if f.status === 'renamed'}<span class="ft ren">renamed</span>{/if}<span class="cnt"><span class="plus">+{f.adds}</span> <span class="minus">−{f.dels}</span></span></a>{/each}
		</nav>
		{/if}
		<section class="general">
			{#if general.length}{@render thread(general)}{/if}
			{#if generalOpen}
				<textarea bind:this={generalEl} bind:value={generalDraft} rows="3" title={group ? undefined : 'Alt+C'} placeholder="A comment on the whole change{group ? '' : ' (Alt+C)'}"></textarea>
				<button onclick={saveGeneral} disabled={!generalDraft.trim()}>Comment</button>
				<button class="link small" onclick={() => (generalOpen = false)}>cancel</button>
			{:else}
				<button class="link small" onclick={() => (generalOpen = true)} title={group ? undefined : 'Alt+C'}>💬 comment on the whole change{general.length ? ` (${general.length})` : ''}</button>
			{/if}
		</section>
	</aside>
	<div class="mainc">


	<p class="muted small">Click a line number to comment on that line, or select text in a line. Comments go to {r.agent}.</p>

	<!-- svelte-ignore a11y_no_static_element_interactions -->
	<div onmouseup={onSelect}>
		{#each shown as f, fi (fi + ":" + f.path)}
			{@const lang = langOf(f.path)}
			{@const nf = f.status === 'added' && f.dels === 0 /* brand-new file: shown as a plain file, nothing to compare (guy 11-29) */}
			<section class="file panel" id={anchor(f.path)}>
				<!-- the whole row folds/unfolds (guy 12-16: the triangle was too small to hit); links, buttons and a text
				     selection keep their own behaviour -->
				<!-- svelte-ignore a11y_click_events_have_key_events -->
				<header class="foldrow" onclick={(e) => { if ((e.target as HTMLElement).closest('a, button, input, textarea, select') || String(getSelection() ?? '')) return; toggle(f.path); }}
					title={collapsed.has(f.path) ? 'click to open this file' : 'click to fold this file'}>
					<button class="link" onclick={() => toggle(f.path)} aria-label={collapsed.has(f.path) ? 'open file' : 'fold file'}>{collapsed.has(f.path) ? '▸' : '▾'}</button>
					<span class="mono path">{f.status === 'renamed' ? `${f.oldPath} → ${f.newPath}` : f.path}</span>
					{#if f.status !== 'modified'}<span class="tag">{f.status}</span>{/if}
					{#if generatedKind(f)}<span class="tag" title="machine-written: folded by default, click ▸ to open">{generatedKind(f)}</span>{:else if setFold(f.path)}<span class="tag" title="folded by default by this board's review_fold setting, click ▸ to open">folded</span>{/if}
					<span class="plus">+{f.adds}</span> <span class="minus">−{f.dels}</span>
					<button class="link small" onclick={() => { compose = { path: f.path, side: 'new', line: null, quote: '' }; draft = ''; }}>comment on file</button>
					<span class="views small">
						{#if host()}
							{#if f.status !== 'added' && curRev?.base_sha}<a href={blobUrl(f.oldPath, curRev.base_sha)} target="_blank" rel="noopener">old file ↗</a>{/if}
							{#if f.status !== 'deleted' && curRev?.head_sha}<a href={blobUrl(f.path, curRev.head_sha)} target="_blank" rel="noopener">new file ↗</a>{/if}
							{#if fullCompareUrl(f.path)}<a href={fullCompareUrl(f.path)} target="_blank" rel="noopener">whole-file diff ↗</a>{/if}
						{:else}<span class="muted" title="no git UI link for this review yet">no git link</span>{/if}
					</span>
				</header>
				{#if fileComments(f.path).length}<div class="filec">{@render thread(fileComments(f.path))}</div>{/if}
				{#if compose && compose.path === f.path && compose.line === null}{@render composer()}{/if}
				{#if !collapsed.has(f.path)}
					{#if f.binary}<p class="muted small pad">binary file</p>
					{:else if !f.hunks.length}<p class="muted small pad">{f.meta.join(' · ') || 'no content change'}</p>
					{:else}
						<div class="wrap"><table class="diff"><tbody>
							{#each f.hunks as h}
								{#if !nf}<tr class="hunk"><td colspan="3" class="mono">{h.header}</td></tr>{/if}
								{#each h.lines as l}
									{#if l.t === '\\'}<tr class="nl"><td></td><td></td><td class="t muted">{l.text}</td></tr>
									{:else}
										{@const cs = lineComments(f.path, l)}
										<tr class="l{nf ? ' nf' : l.t === '+' ? ' add' : l.t === '-' ? ' del' : ''}" data-path={f.path} data-side={sideOf(l)} data-line={numOf(l)}>
											<td class="n"><button class="ln" onclick={() => startLine(f.path, l)} title="comment on this line">{l.old ?? ''}</button></td>
											<td class="n"><button class="ln" onclick={() => startLine(f.path, l)} title="comment on this line">{l.new ?? ''}</button></td>
											<td class="t hljs">{#if l.segs}{#each l.segs as s}{#if s.op === 'eq'}{@html code(s.text, lang)}{:else}<mark class={s.op}>{@html code(s.text, lang)}</mark>{/if}{/each}{:else}{@html code(l.text, lang)}{/if}</td>
										</tr>
										{#if cs.length}<tr class="cmrow"><td colspan="3">{@render thread(cs)}</td></tr>{/if}
										{#if compose && compose.path === f.path && compose.line === numOf(l) && compose.side === sideOf(l)}
											<tr class="cmrow"><td colspan="3">{@render composer()}</td></tr>
										{/if}
									{/if}
								{/each}
							{/each}
						</tbody></table></div>
					{/if}
				{/if}
			</section>
		{/each}
	</div>
	</div>
	</div>

	{#if elsewhere.length}
		<section class="general">
			<h2>Comments on other revisions</h2>
			{#each elsewhere as c}
				<div class="small"><button class="link" onclick={() => pickRev(c.rev)}>rev {c.rev}</button>{c.path ? ` · ${c.path}${c.line != null ? `:${c.line}` : ''}` : ''}</div>
				{@render thread([c])}
			{/each}
		</section>
	{/if}
{/if}

<style>
	.title { font-size: 1.3rem; margin: 0.2rem 0 0.4rem; }
	.meta { font-size: 0.8rem; display: flex; flex-wrap: wrap; gap: 0.3rem; align-items: center; }
	.meta select { width: auto; font-size: 0.78rem; padding: 0.05rem 0.3rem; }
	.small { font-size: 0.8rem; }
	.badge { padding: 0.05rem 0.45rem; border-radius: 999px; font-size: 0.75rem; border: 1px solid var(--line); }
	.s-open { background: #fff4d6; color: #7a5200; } .s-approved { background: #dafbe1; color: #1a7f37; }
	.d-live { background: #dafbe1; color: #116329; } .d-pending { background: #fff8c5; color: #7d4e00; font-weight: 600; }
	.d-not_deployed { background: #eaeef2; color: #57606a; }
	.s-changes { background: #ffebe9; color: #a40e26; } .s-merged { background: #ece4ff; color: #5a32a3; }
	.prev { border-top: 1px solid var(--line); padding-top: 0.3rem; } .pre { margin: 0 0 0.6rem; border: 1px solid #d0d7de; } .pre legend { font-size: 0.85em; padding: 0 0.3rem; }
	.pv-approve { background: #dafbe1; color: #1a7f37; } .pv-changes { background: #fff4d6; color: #7a5200; }
	.pv-reject { background: #ffebe9; color: #a40e26; } .pv-wait { background: #eaeef2; color: #57606a; }
	/* Markdown (guy 11-30), like task asks and summaries; Md keeps single newlines, so plain-text descriptions still read */
	.desc { padding: 0.6rem 0.8rem; margin: 0.6rem 0; font-size: 0.88rem; }
	.desc :global(p) { margin: 0.35rem 0; }
	.desc :global(ul), .desc :global(ol) { margin: 0.35rem 0; padding-left: 1.3rem; }
	.decide { padding: 0.6rem 0.8rem; margin: 0.7rem 0; }
	.decide textarea, .composer textarea, .general textarea { width: 100%; box-sizing: border-box; font: inherit; }
	.row { display: flex; gap: 0.6rem; align-items: center; flex-wrap: wrap; margin-top: 0.3rem; }
	button.ok { background: #1a7f37; color: #fff; border-color: #1a7f37; }
	button.no { background: #cf222e; color: #fff; border-color: #cf222e; }
	.layout { display: grid; grid-template-columns: minmax(16rem, 26rem) minmax(0, 1fr); gap: 0 1rem; align-items: start; }
	.side { position: sticky; top: 0.5rem; max-height: calc(100vh - 1rem); overflow: auto; padding-right: 0.3rem; }
	.side .fbar input[type='search'] { flex: 1 1 100%; max-width: none; }
	.side .toc a { display: flex; gap: 0.35rem; align-items: baseline; white-space: nowrap; }
	.side .toc .fp { flex: 1 1 auto; min-width: 0; overflow: hidden; text-overflow: ellipsis; direction: rtl; text-align: left; }
	.side .toc .cnt { flex: 0 0 auto; font-variant-numeric: tabular-nums; }
	.ft { flex: 0 0 auto; font-size: 0.68rem; padding: 0 0.35rem; border-radius: 999px; border: 1px solid var(--line); }
	.ft.new { background: #dafbe1; color: #116329; } .ft.gone { background: #ffebe9; color: #a40e26; } .ft.ren { background: #ddf4ff; color: #0550ae; }
	.side .toc a.cur { background: var(--hover, #eef2f7); border-radius: 4px; }
	.mainc { min-width: 0; }
	@media (max-width: 900px) {
		.layout { grid-template-columns: minmax(0, 1fr); }
		.side { position: static; max-height: none; }
		.side .toc { max-height: 16rem; overflow: auto; }
	}
	.toc { display: flex; flex-direction: column; gap: 0.1rem; font-size: 0.8rem; margin: 0.6rem 0; }
	.file { margin: 0.7rem 0; padding: 0; overflow: hidden; }
	.file header { display: flex; gap: 0.5rem; align-items: center; padding: 0.35rem 0.6rem; border-bottom: 1px solid var(--line);
		background: color-mix(in srgb, var(--line) 30%, transparent); font-size: 0.82rem; flex-wrap: wrap; }
	.path { font-weight: 600; overflow-wrap: anywhere; }
	.tag { font-size: 0.7rem; border: 1px solid var(--line); border-radius: 4px; padding: 0 0.3rem; }
	.pad { padding: 0.4rem 0.6rem; }
	.wrap { overflow-x: auto; }
	table.diff { border-collapse: collapse; width: 100%; font-family: var(--mono); font-size: 0.76rem; line-height: 1.45; }
	td.n { width: 1%; white-space: nowrap; text-align: right; color: var(--muted, #888); user-select: none; padding: 0 0.25rem; }
	button.ln { all: unset; cursor: pointer; padding: 0 0.15rem; }
	button.ln:hover { color: #0969da; text-decoration: underline; }
	td.t { white-space: pre-wrap; overflow-wrap: anywhere; padding: 0 0.5rem; }
	tr.nf td.n:first-child { display: none; }
	tr.add td { background: var(--diff-add-bg, #e6ffec); } tr.del td { background: var(--diff-del-bg, #ffebe9); }
	mark { color: inherit; border-radius: 2px; }
	mark.add { background: var(--diff-add-mark, #abf2bc); } mark.del { background: var(--diff-del-mark, #ffc1bc); }
	/* syntax colours (highlight.js classes; GitHub-like palette, own steps for dark) */
	td.t :global(.hljs-keyword), td.t :global(.hljs-built_in), td.t :global(.hljs-selector-tag), td.t :global(.hljs-doctag) { color: var(--hl-kw); }
	td.t :global(.hljs-string), td.t :global(.hljs-regexp), td.t :global(.hljs-attr-value), td.t :global(.hljs-template-tag) { color: var(--hl-str); }
	td.t :global(.hljs-comment), td.t :global(.hljs-quote), td.t :global(.hljs-meta) { color: var(--hl-cmt); font-style: italic; }
	td.t :global(.hljs-number), td.t :global(.hljs-literal), td.t :global(.hljs-symbol), td.t :global(.hljs-variable.language_) { color: var(--hl-num); }
	td.t :global(.hljs-title), td.t :global(.hljs-title.function_), td.t :global(.hljs-section) { color: var(--hl-fn); }
	td.t :global(.hljs-name), td.t :global(.hljs-tag), td.t :global(.hljs-selector-class), td.t :global(.hljs-selector-id) { color: var(--hl-tag); }
	td.t :global(.hljs-attr), td.t :global(.hljs-attribute), td.t :global(.hljs-property), td.t :global(.hljs-params) { color: var(--hl-attr); }
	td.t :global(.hljs-type), td.t :global(.hljs-title.class_) { color: var(--hl-type); }
	:global(:root) { --hl-kw: #cf222e; --hl-str: #0a3069; --hl-cmt: #6e7781; --hl-num: #0550ae; --hl-fn: #8250df; --hl-tag: #116329; --hl-attr: #0550ae; --hl-type: #953800; }
	@media (prefers-color-scheme: dark) {
		:global(:root:not([data-theme='light'])) { --hl-kw: #ff7b72; --hl-str: #a5d6ff; --hl-cmt: #8b949e; --hl-num: #79c0ff; --hl-fn: #d2a8ff; --hl-tag: #7ee787; --hl-attr: #79c0ff; --hl-type: #ffa657; }
	}
	:global(:root[data-theme='dark']) { --hl-kw: #ff7b72; --hl-str: #a5d6ff; --hl-cmt: #8b949e; --hl-num: #79c0ff; --hl-fn: #d2a8ff; --hl-tag: #7ee787; --hl-attr: #79c0ff; --hl-type: #ffa657; }
	tr.hunk td { background: color-mix(in srgb, #0969da 10%, transparent); color: var(--muted, #666); padding: 0.1rem 0.5rem; }
	tr.cmrow td { padding: 0.3rem 0.6rem; background: var(--bg, #fff); font-family: system-ui, sans-serif; font-size: 0.85rem; }
	.cm { border: 1px solid var(--line); border-left: 3px solid #e0a800; border-radius: 6px; padding: 0.35rem 0.55rem; margin: 0.25rem 0; }
	.cm.resolved { opacity: 0.55; }
	.cm:target { box-shadow: 0 0 0 2px #e0a800; }
	.cm .body { white-space: pre-wrap; overflow-wrap: anywhere; }
	.cm blockquote, .composer blockquote { margin: 0.2rem 0; padding-left: 0.5rem; border-left: 3px solid var(--line); font-family: var(--mono);
		font-size: 0.75rem; white-space: pre-wrap; max-height: 6rem; overflow: auto; }
	.who { font-size: 0.72rem; }
	.composer { padding: 0.3rem 0; }
	.filec { padding: 0.3rem 0.6rem; }
	.general { margin-top: 0.6rem; }
	.general h2 { font-size: 1rem; }
	.plus { color: #1a7f37; } .minus { color: #cf222e; }
	@media (prefers-color-scheme: dark) {
		:global(:root:not([data-theme='light'])) .s-open { background: #3d2e00; color: #f5c542; }
	}
	.repo { display: flex; flex-wrap: wrap; gap: 0.4rem 1rem; align-items: center; padding: 0.55rem 0.8rem; margin: 0.4rem 0 0.6rem; }
	.rname { display: flex; flex-wrap: wrap; gap: 0.3rem 0.7rem; align-items: baseline; flex: 1 1 auto; min-width: 0; }
	.lbl { font-size: 0.72rem; text-transform: uppercase; letter-spacing: 0.04em; }
	.big { font-size: 1.15rem; font-weight: 700; overflow-wrap: anywhere; }
	.br { font-size: 0.9rem; }
	.gitbtn { padding: 0.3rem 0.8rem; border: 1px solid var(--line); border-radius: 6px; font-weight: 600; white-space: nowrap;
		background: color-mix(in srgb, #0969da 10%, transparent); }
	.rem { overflow-wrap: anywhere; font-size: 0.75rem; }
	.repo .decide.inrow { flex: 1 1 26rem; margin: 0; padding: 0; min-width: 0; display: flex; flex-wrap: wrap; gap: 0.4rem; align-items: center; }
	.repo .decide.inrow .row { display: flex; flex: 0 0 auto; gap: 0.4rem; align-items: center; margin: 0; }
	.repo .decide.inrow textarea { flex: 1 1 14rem; width: auto; min-height: 2rem; resize: vertical; }
	.repo .decide.inrow p { margin: 0; }
	.fbar { display: flex; flex-wrap: wrap; gap: 0.5rem 0.8rem; align-items: center; margin: 0.6rem 0 0.3rem; }
	.fbar input[type='search'] { flex: 1 1 18rem; max-width: 36rem; font-family: var(--mono); font-size: 0.8rem; }
	.fbar input.bad { outline: 2px solid #cf222e; }
	.seg { display: inline-flex; gap: 0; }
	.seg button { font-size: 0.75rem; padding: 0.15rem 0.5rem; border-radius: 0; }
	.seg button:first-child { border-radius: 6px 0 0 6px; } .seg button:last-child { border-radius: 0 6px 6px 0; }
	.seg button.on { font-weight: 700; background: color-mix(in srgb, #0969da 14%, transparent); }
	.views { margin-left: auto; display: inline-flex; gap: 0.6rem; }
	.triage { margin: 0.1rem 0 0.4rem; display: flex; flex-wrap: wrap; gap: 0.3rem; align-items: baseline; }
	.fact { text-decoration: underline dotted; text-underline-offset: 2px; cursor: help; }
	.r-high { background: #ffebe9; color: #a40e26; font-weight: 600; } .r-medium { background: #fff4d6; color: #7a5200; } .r-low { background: #dafbe1; color: #1a7f37; }
	.foldrow { cursor: pointer; }
	.foldrow:hover { background: color-mix(in srgb, var(--accent) 8%, transparent); }
</style>
