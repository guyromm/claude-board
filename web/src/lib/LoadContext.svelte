<script lang="ts">
	// /load "Context" mode (guy 12-14, #894): how much context each agent's Claude session carries and how many tokens
	// it reads and writes. Watchers v52+ read each model call's usage from the transcripts (every 30 min) and push it
	// with the active minutes (api.activity_push): ctx = the context the main session's last call saw;
	// tokens in = the whole context, every call (what the model reads), out = what it writes.
	// The bars split tokens read by task, painted like the minutes of the Time mode (api.activity_tokens); the table
	// (api.activity_context) sorts by every column, multi-key, kept in the URL (?csort=now.d,in.d).
	import { page } from '$app/state';
	import { goto } from '$app/navigation';
	import { api } from '#lib/api.svelte.ts';

	type Tok = { handle: string; day: string | null; target: string; tok_in: number; tok_out: number; calls: number };
	type Ctx = { handle: string; ctx_now: number | null; ctx_at: string | null; ctx_peak: number | null; ctx_avg: number | null;
		tok_in: number; tok_out: number; calls: number };
	type Pt = { at: string; ctx: number | null; tok_in: number; tok_out: number; calls: number };

	let { span, selAgent, days, keyOf, label, targetLabel, setParams, all }: {
		span: { from: string; to: string }; selAgent: string; days: string[];
		keyOf: (t: string) => string; label: (k: string) => string;
		targetLabel: (t: string) => { text: string; href: string }; setParams: (kv: Record<string, string>) => void;
		all: <T>(path: string, order: string) => Promise<T[]>;
	} = $props();

	const iso = (d: string) => `${d}T00:00:00Z`;
	let toks = $state<Tok[]>([]);
	let ctxs = $state<Ctx[]>([]);
	let pts = $state<Pt[]>([]);
	let error = $state('');
	let loading = $state(true);
	const N = (x: unknown) => (x == null ? 0 : Number(x));
	$effect(() => {
		const { from, to } = span;
		loading = true;
		Promise.all([
			all<Tok>(`/rpc/activity_tokens?since=${iso(from)}&until=${iso(to)}&bucket=day`, 'handle,day,target'),
			api<Ctx[]>(`/rpc/activity_context?since=${iso(from)}&until=${iso(to)}`)
		]).then(([t, c]) => {
			toks = t.map((x) => ({ ...x, tok_in: N(x.tok_in), tok_out: N(x.tok_out), calls: N(x.calls) }));
			ctxs = c.data.map((x) => ({ ...x, tok_in: N(x.tok_in), tok_out: N(x.tok_out), calls: N(x.calls) }));
			error = '';
		}).catch((e) => (error = e.message)).finally(() => (loading = false));
	});
	const ndays = $derived(Math.round((+new Date(iso(span.to)) - +new Date(iso(span.from))) / 864e5));
	const step = $derived(ndays <= 2 ? 30 : ndays <= 7 ? 60 : ndays <= 31 ? 240 : 1440);
	$effect(() => {
		const { from, to } = span;
		if (!selAgent) { pts = []; return; }
		all<Pt>(`/rpc/activity_context_series?who=${encodeURIComponent(selAgent)}&since=${iso(from)}&until=${iso(to)}&step=${step}`, 'at')
			.then((r) => (pts = r.map((x) => ({ ...x, ctx: x.ctx == null ? null : Number(x.ctx), tok_in: N(x.tok_in), tok_out: N(x.tok_out), calls: N(x.calls) }))))
			.catch((e) => (error = e.message));
	});

	const fk = (n: number | null) => (n == null ? '–' : n >= 1e9 ? `${(n / 1e9).toFixed(1)}B` : n >= 1e6 ? `${(n / 1e6).toFixed(1)}M` : n >= 1e3 ? `${Math.round(n / 1e3)}k` : String(Math.round(n)));
	const ago = (ts: string | null) => {
		if (!ts) return '';
		const m = Math.round((Date.now() - +new Date(ts)) / 6e4);
		return m < 60 ? `${m}m ago` : m < 2880 ? `${Math.round(m / 60)}h ago` : `${Math.round(m / 1440)}d ago`;
	};

	// ---- series: the 8 projects/tasks with the most tokens read in THIS view get their own colour (guy 12-14: ranking
	// them by all-time minutes, as the Time mode does, left most tokens in 'other')
	const SLOTS = 8;
	const named = $derived.by(() => {
		const n = new Map<string, number>();
		for (const r of toks) { const k = keyOf(r.target); if (k !== 'none' && k !== 'thread') n.set(k, (n.get(k) ?? 0) + r.tok_in); }
		return [...n.entries()].sort((a, b) => b[1] - a[1]).slice(0, SLOTS).map(([k]) => k);
	});
	const seriesOf = (k: string) => (k === 'none' || k === 'thread' || named.includes(k) ? k : 'other');
	const color = (s: string) => (s === 'other' ? 'var(--s-other)' : s === 'none' ? 'var(--s-none)' : s === 'thread' ? 'var(--s-thread)' : `var(--s${named.indexOf(s) + 1})`);

	// ---- bars: tokens read per agent, split by series
	const agents = $derived.by(() => {
		const m = new Map<string, { handle: string; total: number; by: Map<string, number> }>();
		for (const r of toks) {
			const a = m.get(r.handle) ?? { handle: r.handle, total: 0, by: new Map() };
			const s = seriesOf(keyOf(r.target));
			a.total += r.tok_in; a.by.set(s, (a.by.get(s) ?? 0) + r.tok_in);
			m.set(r.handle, a);
		}
		return [...m.values()].sort((a, b) => b.total - a.total);
	});
	const maxTotal = $derived(Math.max(1, ...agents.map((a) => a.total)));
	const series = $derived([...named, 'other', 'thread', 'none'].filter((s) => agents.some((a) => a.by.has(s))));
	const ctxOf = $derived(new Map(ctxs.map((c) => [c.handle, c])));
	const grand = $derived(agents.reduce((s, a) => s + a.total, 0));

	let tip = $state<{ x: number; y: number; who: string; k: string; v: number } | null>(null);
	let wrap: HTMLDivElement | undefined = $state();
	function hover(e: PointerEvent, who: string, k: string, v: number) {
		const b = wrap!.getBoundingClientRect();
		tip = { x: e.clientX - b.left, y: e.clientY - b.top, who, k, v };
	}

	// ---- the table: every column sorts, multi-key, in the URL
	type K = 'agent' | 'now' | 'at' | 'peak' | 'avg' | 'in' | 'out' | 'calls' | 'per';
	const KEYS: K[] = ['agent', 'now', 'at', 'peak', 'avg', 'in', 'out', 'calls', 'per'];
	const names: Record<K, string> = { agent: 'agent', now: 'context now', at: 'last call', peak: 'peak', avg: 'average',
		in: 'tokens read', out: 'tokens written', calls: 'calls', per: 'read per call' };
	type S = { k: K; desc: boolean };
	const DEFAULT: S[] = [{ k: 'now', desc: true }];
	const sorts = $derived.by<S[]>(() => {
		const v = (page.url.searchParams.get('csort') ?? '').split(',').map((x) => x.split('.'))
			.filter(([k]) => (KEYS as string[]).includes(k)).map(([k, d]) => ({ k: k as K, desc: d !== 'a' }));
		return v.length ? v : DEFAULT;
	});
	const touched = $derived(page.url.searchParams.has('csort'));
	const setSorts = (l: S[] | null) => setParams({ csort: l ? l.map((x) => `${x.k}.${x.desc ? 'd' : 'a'}`).join(',') : '' });
	const natural = (k: K) => k !== 'agent';
	function sortBy(k: K) {
		const i = sorts.findIndex((x) => x.k === k);
		if (!touched) setSorts([{ k, desc: natural(k) }]);
		else if (i >= 0) setSorts(sorts.map((x) => (x.k === k ? { ...x, desc: !x.desc } : x)));
		else setSorts([...sorts, { k, desc: natural(k) }]);
	}
	const mark = (k: K) => { const i = sorts.findIndex((x) => x.k === k); return i < 0 ? '' : ` ${sorts.length > 1 ? i + 1 : ''}${sorts[i].desc ? '▾' : '▴'}`; };
	const val = (c: Ctx, k: K): number | string => k === 'agent' ? c.handle : k === 'now' ? c.ctx_now ?? -1 : k === 'at' ? c.ctx_at ?? ''
		: k === 'peak' ? c.ctx_peak ?? -1 : k === 'avg' ? c.ctx_avg ?? -1 : k === 'in' ? c.tok_in : k === 'out' ? c.tok_out : k === 'calls' ? c.calls
		: c.calls ? c.tok_in / c.calls : 0;
	const rowsSorted = $derived([...ctxs].sort((a, b) => {
		for (const { k, desc } of sorts) {
			const x = val(a, k), y = val(b, k);
			const c = typeof x === 'number' && typeof y === 'number' ? x - y : String(x).localeCompare(String(y), undefined, { numeric: true });
			if (c) return desc ? -c : c;
		}
		return a.handle.localeCompare(b.handle);
	}));

	// ---- the selected agent: context over time (a line), tokens per day, per task
	const W = 760, H = 150, PADL = 44, PADB = 18;
	const tMin = $derived(+new Date(iso(span.from)));
	const tMax = $derived(Math.min(+new Date(iso(span.to)), Date.now()));
	const cMax = $derived(Math.max(1, ...pts.map((p) => p.ctx ?? 0)));
	const xOf = (ts: string) => PADL + ((+new Date(ts) - tMin) / Math.max(1, tMax - tMin)) * (W - PADL - 6);
	const yOf = (v: number) => 6 + (1 - v / cMax) * (H - PADB - 6);
	const line = $derived(pts.filter((p) => p.ctx != null).map((p) => `${xOf(p.at).toFixed(1)},${yOf(p.ctx!).toFixed(1)}`).join(' '));
	let ptip = $state<Pt | null>(null);
	function hoverLine(e: PointerEvent) {
		const svg = e.currentTarget as SVGSVGElement;
		const b = svg.getBoundingClientRect();
		const x = ((e.clientX - b.left) / b.width) * W;
		let best: Pt | null = null, bd = Infinity;
		for (const p of pts) { if (p.ctx == null) continue; const d = Math.abs(xOf(p.at) - x); if (d < bd) { bd = d; best = p; } }
		ptip = best;
	}
	const daily = $derived.by(() => {
		const m = new Map<string, Map<string, number>>();
		for (const r of toks) {
			if (r.handle !== selAgent || !r.day) continue;
			const dm = m.get(r.day) ?? new Map();
			const s = seriesOf(keyOf(r.target));
			dm.set(s, (dm.get(s) ?? 0) + r.tok_in);
			m.set(r.day, dm);
		}
		return m;
	});
	const dayMax = $derived(Math.max(1, ...days.map((d) => [...(daily.get(d)?.values() ?? [])].reduce((a, b) => a + b, 0))));
	// per task: its own sort (?tsort=), every column
	type TK = 'task' | 'in' | 'out' | 'calls' | 'share';
	const TKEYS: TK[] = ['task', 'in', 'out', 'calls', 'share'];
	const tnames: Record<TK, string> = { task: 'task', in: 'tokens read', out: 'tokens written', calls: 'calls', share: 'share' };
	const tsorts = $derived.by<{ k: TK; desc: boolean }[]>(() => {
		const v = (page.url.searchParams.get('tsort') ?? '').split(',').map((x) => x.split('.'))
			.filter(([k]) => (TKEYS as string[]).includes(k)).map(([k, d]) => ({ k: k as TK, desc: d !== 'a' }));
		return v.length ? v : [{ k: 'in', desc: true }];
	});
	const ttouched = $derived(page.url.searchParams.has('tsort'));
	const setT = (l: { k: TK; desc: boolean }[] | null) => setParams({ tsort: l ? l.map((x) => `${x.k}.${x.desc ? 'd' : 'a'}`).join(',') : '' });
	function tsortBy(k: TK) {
		const i = tsorts.findIndex((x) => x.k === k);
		if (!ttouched) setT([{ k, desc: k !== 'task' }]);
		else if (i >= 0) setT(tsorts.map((x) => (x.k === k ? { ...x, desc: !x.desc } : x)));
		else setT([...tsorts, { k, desc: k !== 'task' }]);
	}
	const tmark = (k: TK) => { const i = tsorts.findIndex((x) => x.k === k); return i < 0 ? '' : ` ${tsorts.length > 1 ? i + 1 : ''}${tsorts[i].desc ? '▾' : '▴'}`; };
	const agentTargets = $derived.by(() => {
		const m = new Map<string, { t: string; in: number; out: number; calls: number }>();
		for (const r of toks) if (r.handle === selAgent) {
			const x = m.get(r.target) ?? { t: r.target, in: 0, out: 0, calls: 0 };
			x.in += r.tok_in; x.out += r.tok_out; x.calls += r.calls; m.set(r.target, x);
		}
		const tot = [...m.values()].reduce((s, x) => s + x.in, 0) || 1;
		const l = [...m.values()].map((x) => ({ ...x, label: targetLabel(x.t), share: x.in / tot }));
		const tv = (x: (typeof l)[number], k: TK): number | string => k === 'task' ? x.label.text : k === 'in' ? x.in : k === 'out' ? x.out : k === 'calls' ? x.calls : x.share;
		return l.sort((a, b) => {
			for (const { k, desc } of tsorts) {
				const p = tv(a, k), q = tv(b, k);
				const c = typeof p === 'number' && typeof q === 'number' ? p - q : String(p).localeCompare(String(q), undefined, { numeric: true });
				if (c) return desc ? -c : c;
			}
			return b.in - a.in;
		});
	});
	const DH = 160;
</script>

<p class="muted small note">Tokens per agent from each model call's usage in its transcripts (watcher v52+, pushed every 30 min; nothing before
	12-14). <b>Context</b> = what the main session's latest call carried (input + cache), <b>read</b> = the whole context, summed over every
	call (subagents included), <b>written</b> = output. Bars: tokens read in the period, split by the task the agent was on.</p>
{#if error}<p class="error">{error}</p>{/if}

<div class="legend">
	{#each series as s (s)}<span class="item"><span class="sw" style="background:{color(s)}"></span>{label(s)}</span>{/each}
	<span class="muted small">· {fk(grand)} tokens read in total</span>
</div>

<div class="chart panel" role="group" aria-label="tokens read per agent" bind:this={wrap} onpointerleave={() => (tip = null)}>
	{#if loading && !agents.length}<p class="muted pad">loading…</p>
	{:else if !agents.length}<p class="muted pad">No token data in this period. Watchers older than v52 don't report it.</p>{/if}
	{#each agents as a (a.handle)}
		{@const c = ctxOf.get(a.handle)}
		<div class="arow" class:sel={selAgent === a.handle}>
			<button class="who link" onclick={() => setParams({ agent: selAgent === a.handle ? '' : a.handle })}>{a.handle}</button>
			<div class="bar" role="img" aria-label="{a.handle}: {fk(a.total)} tokens read">
				{#each series.filter((s) => a.by.has(s)) as s (s)}
					{@const v = a.by.get(s) ?? 0}
					<span class="segm" role="presentation" style="width:{(v / maxTotal) * 100}%; background:{color(s)}"
						onpointermove={(e) => hover(e, a.handle, s, v)}></span>
				{/each}
			</div>
			<span class="num">{fk(a.total)}</span>
			<span class="num muted" title="context of the latest call">ctx {fk(c?.ctx_now ?? null)}</span>
		</div>
	{/each}
	{#if tip}
		<div class="tip" style="left:{Math.min(tip.x + 12, (wrap?.clientWidth ?? 600) - 220)}px; top:{tip.y + 12}px">
			<div class="tday">{tip.who}</div>
			<div class="trow"><span class="sw" style="background:{color(tip.k)}"></span>{label(tip.k)}<b>{fk(tip.v)}</b></div>
		</div>
	{/if}
</div>

<p class="small sortbar">Sorted by <b>{sorts.map((x) => names[x.k] + (x.desc ? ' ↓' : ' ↑')).join(', then ')}</b>
	{#if touched}· <button class="linkish" onclick={() => setSorts(null)}>reset</button>{/if}
	<span class="muted">· click a header to sort, more headers to add keys, again to flip</span></p>
<div class="tw">
<table class="ctab">
	<thead><tr>
		{#each KEYS as k (k)}<th class:l={k === 'agent'}><button class="sort" onclick={() => sortBy(k)}>{names[k]}{mark(k)}</button></th>{/each}
	</tr></thead>
	<tbody>
		{#each rowsSorted as c (c.handle)}
			<tr class:sel={selAgent === c.handle}>
				<td class="l"><button class="link" onclick={() => setParams({ agent: selAgent === c.handle ? '' : c.handle })}>{c.handle}</button></td>
				<td>{fk(c.ctx_now)}</td><td class="muted" title={c.ctx_at ?? ''}>{ago(c.ctx_at)}</td><td>{fk(c.ctx_peak)}</td><td>{fk(c.ctx_avg)}</td>
				<td>{fk(c.tok_in)}</td><td>{fk(c.tok_out)}</td><td>{c.calls}</td><td>{fk(c.calls ? c.tok_in / c.calls : null)}</td>
			</tr>
		{/each}
	</tbody>
</table>
</div>

{#if selAgent}
	<section class="detail">
		<h2>{selAgent} <a class="small" href="/agents#{selAgent}">profile</a></h2>
		<h3>Context over time <span class="muted small">largest per {step >= 1440 ? 'day' : step >= 60 ? `${step / 60} h` : `${step} min`}</span></h3>
		{#if pts.some((p) => p.ctx != null)}
			<div class="panel lw">
				<svg viewBox="0 0 {W} {H}" role="img" aria-label="{selAgent}: context size over time" onpointermove={hoverLine} onpointerleave={() => (ptip = null)}>
					{#each [0, 0.5, 1] as f (f)}
						<line x1={PADL} x2={W - 6} y1={yOf(cMax * f)} y2={yOf(cMax * f)} class="grid" />
						<text x={PADL - 4} y={yOf(cMax * f) + 3} class="ax" text-anchor="end">{fk(cMax * f)}</text>
					{/each}
					<polyline points={line} class="ln" />
					{#each pts.filter((p) => p.ctx != null) as p (p.at)}<circle cx={xOf(p.at)} cy={yOf(p.ctx!)} r={ptip === p ? 4 : 1.6} class="dot" />{/each}
					<text x={PADL} y={H - 3} class="ax">{span.from}</text>
					<text x={W - 6} y={H - 3} class="ax" text-anchor="end">{new Date(tMax).toISOString().slice(0, 16).replace('T', ' ')}</text>
				</svg>
				{#if ptip}<div class="small ptip">{ptip.at.slice(0, 16).replace('T', ' ')} · context {fk(ptip.ctx)} · read {fk(ptip.tok_in)} · written {fk(ptip.tok_out)} · {ptip.calls} calls</div>{/if}
			</div>
		{:else}<p class="muted small">No main-session calls reported in this period.</p>{/if}

		{#if days.length > 1}
			<h3>Tokens read per day</h3>
			<div class="days panel" role="img" aria-label="{selAgent}: tokens read per day">
				{#each days as d (d)}
					{@const dm = daily.get(d)}
					{@const tot = [...(dm?.values() ?? [])].reduce((a, b) => a + b, 0)}
					<div class="dcol" title="{d}: {fk(tot)}">
						<div class="stack" style="height:{DH}px">
							{#each series.filter((s) => dm?.has(s)) as s (s)}
								<span style="height:{((dm!.get(s) ?? 0) / dayMax) * DH}px; background:{color(s)}" title="{d} · {label(s)}: {fk(dm!.get(s) ?? 0)}"></span>
							{/each}
						</div>
						<span class="dl">{days.length <= 14 || d.endsWith('01') || d.endsWith('15') ? d.slice(5) : ''}</span>
					</div>
				{/each}
			</div>
		{/if}

		<h3>By task</h3>
		<p class="small sortbar">Sorted by <b>{tsorts.map((x) => tnames[x.k] + (x.desc ? ' ↓' : ' ↑')).join(', then ')}</b>
			{#if ttouched}· <button class="linkish" onclick={() => setT(null)}>reset</button>{/if}</p>
		<table class="ctab">
			<thead><tr>{#each TKEYS as k (k)}<th class:l={k === 'task'}><button class="sort" onclick={() => tsortBy(k)}>{tnames[k]}{tmark(k)}</button></th>{/each}</tr></thead>
			<tbody>
				{#each agentTargets as x (x.t)}
					<tr><td class="l">{#if x.label.href}<a href={x.label.href}>{x.label.text}</a>{:else}<span class="muted">{x.label.text}</span>{/if}</td>
						<td>{fk(x.in)}</td><td>{fk(x.out)}</td><td>{Math.round(x.calls)}</td><td>{Math.round(x.share * 100)}%</td></tr>
				{/each}
			</tbody>
		</table>
	</section>
{/if}

<style>
	.note { margin: 0 0 0.5rem; max-width: 60rem; }
	.small { font-size: 0.8rem; }
	.pad { padding: 0.8rem; }
	.legend { display: flex; flex-wrap: wrap; gap: 0.3rem 0.9rem; margin-bottom: 0.5rem; font-size: 0.85rem; align-items: center; }
	.legend .item { display: inline-flex; gap: 0.35rem; align-items: center; }
	.sw { width: 10px; height: 10px; border-radius: 3px; display: inline-block; flex: none; }
	.panel { background: var(--panel); border: 1px solid var(--line); border-radius: 8px; }
	.chart { position: relative; padding: 0.5rem 0.7rem; display: grid; gap: 0.35rem; }
	.arow { display: grid; grid-template-columns: minmax(6rem, 10rem) 1fr 4rem 6rem; gap: 0.6rem; align-items: center; }
	.arow.sel .who { font-weight: 700; }
	.who { text-align: left; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
	.bar { display: flex; gap: 2px; height: 16px; }
	.segm { display: block; height: 100%; min-width: 2px; }
	.segm:last-child { border-radius: 0 4px 4px 0; }
	.num { font-family: var(--mono); font-size: 0.82rem; text-align: right; white-space: nowrap; }
	button.link { background: none; border: 0; padding: 0; color: var(--accent); font-weight: 500; cursor: pointer; }
	.linkish { background: none; border: 0; padding: 0; color: var(--accent); cursor: pointer; font-size: inherit; }
	.tip { position: absolute; pointer-events: none; background: var(--panel); border: 1px solid var(--line); border-radius: 6px;
		padding: 0.4rem 0.55rem; font-size: 0.8rem; box-shadow: 0 4px 14px rgb(0 0 0 / 0.15); min-width: 200px; z-index: 2; }
	.tday { font-weight: 600; margin-bottom: 0.2rem; }
	.trow { display: flex; gap: 0.4rem; align-items: center; }
	.trow b { margin-left: auto; font-weight: 500; font-family: var(--mono); }
	.sortbar { margin: 0.9rem 0 0.3rem; }
	.tw { overflow-x: auto; }
	.ctab { border-collapse: collapse; font-size: 0.82rem; width: 100%; max-width: 900px; }
	.ctab th, .ctab td { padding: 0.2rem 0.5rem; border-bottom: 1px solid var(--line); text-align: right; white-space: nowrap; font-family: var(--mono); }
	.ctab th { font-family: inherit; }
	.ctab .l { text-align: left; font-family: inherit; }
	.ctab tr.sel td { background: var(--accent-soft); }
	.sort { all: unset; cursor: pointer; font-weight: 600; white-space: nowrap; }
	.detail h2 { font-size: 1.1rem; margin: 1.3rem 0 0.5rem; }
	.detail h3 { font-size: 0.95rem; margin: 1rem 0 0.4rem; }
	.lw { padding: 0.4rem; max-width: 900px; }
	.lw svg { width: 100%; height: auto; display: block; }
	.grid { stroke: var(--line); stroke-width: 1; }
	.ax { fill: var(--muted); font-size: 10px; font-family: var(--mono); }
	.ln { fill: none; stroke: var(--s1); stroke-width: 2; stroke-linejoin: round; }
	.dot { fill: var(--s1); stroke: var(--panel); stroke-width: 1; }
	.ptip { padding: 0.2rem 0.4rem; font-family: var(--mono); }
	.days { display: flex; gap: 2px; align-items: flex-end; padding: 0.5rem; overflow-x: auto; }
	.dcol { display: grid; justify-items: center; gap: 0.2rem; flex: 1 0 14px; max-width: 40px; }
	.stack { display: flex; flex-direction: column-reverse; gap: 1px; width: 100%; }
	.stack span { display: block; width: 100%; }
	.stack span:last-child { border-radius: 4px 4px 0 0; }
	.dl { font-size: 0.65rem; color: var(--muted); font-family: var(--mono); height: 0.9rem; }
	@media (max-width: 600px) {
		.arow { grid-template-columns: 6rem 1fr 3.5rem; }
		.arow .num.muted { display: none; }
	}
</style>
