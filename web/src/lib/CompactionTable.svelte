<script lang="ts">
	// COMPACTION VIEW on /agents (guy 12-15, quota): per agent, what a /compact would save, so compaction is chosen agent by
	// agent (projected saving against the perceived cost in session quality). Numbers: api.compaction_candidates()
	// (sql/bootstrap.sql: every call re-reads the whole context; saving per call = context now - expected context after;
	// projected 24 h = last 24 h's calls x that x 1/2 for the regrowth). "Compact" queues kind 'compact' (watcher v54+),
	// which types /compact into the session once it is idle. Every column sorts, multi-key, kept in the URL (?csort=).
	import { page } from '$app/state';
	import { replaceState } from '$app/navigation';
	import { api, ago, modelName, session } from '#lib/api.svelte.ts';
	import { every } from '#lib/poll.ts';

	type Row = { handle: string; model: string | null; busy: boolean | null; session_state: string | null; watcher_version: number | null;
		ctx_now: number; ctx_at: string; ctx_after: number; calls_24h: number; tok_in_24h: number; saving_per_call: number;
		saving_24h: number; saving_share: number | null; last_compact_at: string | null; last_compact_state: string | null;
		last_compact_message: string | null; instr_bytes: number | null; instr_files: Record<string, number> | null; instr_at: string | null;
		compactions_24h: number; actual_saving_24h: number };
	let rows = $state<Row[]>([]);
	let error = $state('');
	let sending = $state<Record<string, boolean>>({});
	const load = () => api<Row[]>('/rpc/compaction_candidates').then((r) => (rows = r.data)).catch((e) => (error = e.message));
	$effect(() => { load(); return every(30_000, load); });

	type K = 'handle' | 'model' | 'state' | 'instr' | 'instr24' | 'ctx' | 'after' | 'per_call' | 'calls' | 'tok' | 'saving' | 'share' | 'last' | 'ncomp' | 'actual';
	// always-loaded instruction files (guy 12-15): bytes from the watcher (v57), ~4 bytes per token; re-read on every call
	const instrTok = (r: Row) => r.instr_bytes == null ? null : Math.round(r.instr_bytes / 4);
	const instr24 = (r: Row) => r.instr_bytes == null ? null : Math.round(r.instr_bytes / 4) * r.calls_24h;
	const instrTitle = (r: Row) => r.instr_files ? Object.entries(r.instr_files).filter(([, b]) => b > 0).map(([f, b]) => `${f}: ${(b / 1024).toFixed(1)} KB`).join('\n')
		+ (r.instr_at ? `\nmeasured ${ago(r.instr_at)}` : '') : 'not reported yet (watcher v57)';
	type S = { k: K; desc: boolean };
	const DEFAULT: S[] = [{ k: 'saving', desc: true }];
	const parse = (v: string | null): S[] | null => {
		if (!v) return null;
		const out = v.split(',').map((x) => x.split('.')).filter(([k]) => k in names).map(([k, d]) => ({ k: k as K, desc: d !== 'a' }));
		return out.length ? out : null;
	};
	const names: Record<K, string> = { handle: 'agent', model: 'model', state: 'state', instr: 'CLAUDE.md etc.', instr24: 'instructions read 24 h', ctx: 'context now', after: 'after (est.)',
		per_call: 'saving / call', calls: 'calls 24 h', tok: 'tokens read 24 h', saving: 'projected saving 24 h', share: '% of all', last: 'last compact', ncomp: 'compactions 24 h', actual: 'actual saving 24 h' };
	let sorts = $state<S[]>(parse(page.url.searchParams.get('csort')) ?? DEFAULT);
	let touched = $state(!!page.url.searchParams.get('csort'));
	$effect(() => {
		const u = new URL(location.href);
		if (touched) u.searchParams.set('csort', sorts.map((s) => `${s.k}.${s.desc ? 'd' : 'a'}`).join(',')); else u.searchParams.delete('csort');
		if (u.search !== location.search) replaceState(u.pathname + u.search, {});
	});
	const stateOf = (r: Row) => r.session_state && r.session_state !== 'ok' ? r.session_state : r.busy ? 'working' : r.busy === false ? 'idle' : '?';
	const val = (r: Row, k: K): number | string => k === 'handle' ? r.handle : k === 'model' ? r.model ?? '' : k === 'state' ? stateOf(r)
		: k === 'instr' ? r.instr_bytes ?? -1 : k === 'instr24' ? instr24(r) ?? -1
		: k === 'ctx' ? r.ctx_now : k === 'after' ? r.ctx_after : k === 'per_call' ? r.saving_per_call : k === 'calls' ? r.calls_24h
		: k === 'tok' ? r.tok_in_24h : k === 'saving' ? r.saving_24h : k === 'share' ? r.saving_share ?? 0 : k === 'ncomp' ? r.compactions_24h : k === 'actual' ? r.actual_saving_24h : r.last_compact_at ?? '';
	const natural = (k: K) => !(k === 'handle' || k === 'model' || k === 'state');
	const sorted = $derived([...rows].sort((a, b) => {
		for (const { k, desc } of sorts) {
			const x = val(a, k), y = val(b, k);
			const c = typeof x === 'number' && typeof y === 'number' ? x - y : String(x).localeCompare(String(y), undefined, { numeric: true });
			if (c) return desc ? -c : c;
		}
		return a.handle.localeCompare(b.handle);
	}));
	function sortBy(k: K) {
		const i = sorts.findIndex((x) => x.k === k);
		if (!touched) { sorts = [{ k, desc: natural(k) }]; touched = true; }
		else if (i >= 0) sorts = sorts.map((x) => (x.k === k ? { ...x, desc: !x.desc } : x));
		else sorts = [...sorts, { k, desc: natural(k) }];
	}
	function reset() { sorts = DEFAULT; touched = false; }
	const mark = (k: K) => { const i = sorts.findIndex((x) => x.k === k); return i < 0 ? '' : ` ${sorts.length > 1 ? i + 1 : ''}${sorts[i].desc ? '▾' : '▴'}`; };
	const fmt = (n: number) => n >= 1e6 ? `${(n / 1e6).toFixed(1)}M` : n >= 1e3 ? `${Math.round(n / 1e3)}k` : String(n);
	const total = $derived(rows.reduce((n, r) => n + r.saving_24h, 0));
	const actualTotal = $derived(rows.reduce((n, r) => n + r.actual_saving_24h, 0));
	const readTotal = $derived(rows.reduce((n, r) => n + r.tok_in_24h, 0));
	const canCompact = (r: Row) => !!session.current?.is_admin && (r.watcher_version ?? 0) >= 54 && r.session_state === 'ok';
	async function compact(r: Row) {
		if (!confirm(`Compact ${r.handle}'s session? Its context (${fmt(r.ctx_now)}) is replaced by a summary once it is idle.`)) return;
		sending[r.handle] = true;
		try { await api('/rpc/send_session_input', { body: { handle: r.handle, kind: 'compact' } }); await load(); }
		catch (e) { alert((e as Error).message); }
		finally { sending[r.handle] = false; }
	}
	const cols: [K, string, boolean][] = [['handle', 'Agent', false], ['model', 'Model', false], ['state', 'State', false],
		['instr', 'CLAUDE.md etc.', true], ['instr24', 'Instructions read 24 h', true], ['ctx', 'Context now', true],
		['after', 'After (est.)', true], ['per_call', 'Saving / call', true], ['calls', 'Calls 24 h', true], ['tok', 'Tokens read 24 h', true],
		['ncomp', 'Compactions 24 h', true], ['actual', 'Actual saving 24 h', true], ['saving', 'Projected saving 24 h', true], ['share', '% of all agents', true], ['last', 'Last compact', false]];
</script>

{#if error}<p class="error">{error}</p>{/if}
<p class="small">Compactions in the last 24 h saved <b>{fmt(actualTotal)}</b> tokens of re-reads (all agents read <b>{fmt(readTotal)}</b>; without them it would have been ≈ <b>{fmt(readTotal + actualTotal)}</b>).
	Projected saving if compacted now: <b>{fmt(total)}</b> tokens over 24 h across all agents.
	Sorted by <b>{sorts.map((x) => names[x.k] + (x.desc ? ' ↓' : ' ↑')).join(', then ')}</b>{#if touched} · <button class="linkish" onclick={reset}>reset</button>{/if}</p>
<p class="muted small">Every call re-reads the whole context. <b>Saving / call</b> = context now − the expected context after compacting (the agent's
	own low point in the last 7 days when it dropped that far before, else 80k, the typical size right after a compaction).
	<b>Projected saving 24 h</b> = last 24 h's calls × saving per call × ½ (the context grows back over the day). <b>Actual saving 24 h</b> is measured, not projected: a compaction (manual, automatic or a fresh session) shows as the context falling under 60% of the minute before; every call after it saves (context just before that drop − context at the call) until it grows back or drops again, summed over the last 24 h's calls. <b>Compactions 24 h</b> counts those drops. <b>Compact</b> types
	<code>/compact</code> into the session once it is idle (watcher v54+). <b>CLAUDE.md etc.</b> = the always-loaded files (CLAUDE.md,
	CLAUDE.local.md, ~/.claude/CLAUDE.md, the memory index; hover for each) in KB and ≈ tokens; <b>Instructions read 24 h</b> = those tokens ×
	calls 24 h (watcher v57+, hourly). Click headers to sort; more headers add sort keys; click again to flip.</p>
<div class="wrap panel">
<table>
	<thead><tr>{#each cols as [k, label, num]}<th class:num><button class="sort" onclick={() => sortBy(k)}>{label}{mark(k)}</button></th>{/each}<th></th></tr></thead>
	<tbody>
	{#each sorted as r (r.handle)}
		<tr>
			<td class="mono"><a href="/agents#agent-{r.handle}">{r.handle}</a></td>
			<td class="small">{r.model ? modelName(r.model) : ''}</td>
			<td class="small">{stateOf(r)}</td>
			<td class="num" title={instrTitle(r)}>{r.instr_bytes == null ? '–' : `${(r.instr_bytes / 1024).toFixed(1)} KB`}<span class="muted small">{instrTok(r) == null ? '' : ` ${fmt(instrTok(r)!)}`}</span></td>
			<td class="num">{instr24(r) == null ? '–' : fmt(instr24(r)!)}</td>
			<td class="num" title="as of {ago(r.ctx_at)}">{fmt(r.ctx_now)}</td>
			<td class="num muted">{fmt(r.ctx_after)}</td>
			<td class="num">{fmt(r.saving_per_call)}</td>
			<td class="num">{r.calls_24h.toLocaleString('en')}</td>
			<td class="num">{fmt(r.tok_in_24h)}</td>
			<td class="num">{r.compactions_24h || ''}</td>
			<td class="num">{r.actual_saving_24h ? fmt(r.actual_saving_24h) : '–'}</td>
			<td class="num"><b>{fmt(r.saving_24h)}</b></td>
			<td class="num">{r.saving_share ?? 0}%</td>
			<td class="small" title={r.last_compact_message ?? ''}>{#if r.last_compact_at}{r.last_compact_state} {ago(r.last_compact_at)}{/if}</td>
			<td>{#if canCompact(r)}<button disabled={sending[r.handle] || r.last_compact_state === 'queued' || r.last_compact_state === 'sent'}
					onclick={() => compact(r)}>{r.last_compact_state === 'queued' || r.last_compact_state === 'sent' ? 'queued…' : 'Compact'}</button>
				{:else if (r.watcher_version ?? 0) < 54}<span class="muted small">watcher v{r.watcher_version ?? '?'}</span>{/if}</td>
		</tr>
	{/each}
	</tbody>
</table>
</div>

<style>
	.wrap { overflow-x: auto; }
	table { border-collapse: collapse; width: 100%; }
	th, td { padding: 0.3rem 0.5rem; border-bottom: 1px solid var(--border, #ddd); text-align: left; white-space: nowrap; }
	.num { text-align: right; }
	th.num { text-align: right; }
	button.sort { background: none; border: 0; padding: 0; font: inherit; font-weight: 600; cursor: pointer; color: inherit; }
	button.linkish { background: none; border: 0; padding: 0; color: var(--link, #06c); cursor: pointer; font: inherit; }
</style>
