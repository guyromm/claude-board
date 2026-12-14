<script lang="ts">
	// Usage (guy 12-14, #897): the Claude subscription's quota, from what every watcher (v53+) reads every 6 h from
	// its own login (the numbers Claude Code's /usage shows; board.claude_usage, board.claude_usage_lst per subscription).
	// Per subscription: weekly % used, the share of the week gone, the week's end at this pace (red = won't last the
	// week, yellow = about even, green = lasts), the 5-hour window, and the week's samples as a line against an even
	// pace and as a table that sorts by every column (multi-key, kept in the URL: ?sort=at.d,agent.a).
	import { page } from '$app/state';
	import { goto } from '$app/navigation';
	import { api } from '#lib/api.svelte.ts';

	type Sub = { account_uuid: string; org_uuid: string | null; subscription: string | null; tier: string | null; at: string;
		reported_by: string; weekly_pct: number | null; weekly_resets: string | null; session_pct: number | null; session_resets: string | null;
		week_elapsed_pct: number | null; projected_pct: number | null; level: string | null; agents: string[] | null };
	type Pt = { at: string; account_uuid: string; handle: string; weekly_pct: number | null; weekly_resets: string | null;
		session_pct: number | null; session_resets: string | null };

	let subs = $state<Sub[]>([]);
	let pts = $state<Pt[]>([]);
	let error = $state('');
	let loading = $state(true);
	const q = $derived(page.url.searchParams);
	const selAcct = $derived(q.get('account') ?? subs[0]?.account_uuid ?? '');
	const sel = $derived(subs.find((s) => s.account_uuid === selAcct) ?? subs[0]);
	function setParams(kv: Record<string, string>) {
		const p = new URLSearchParams(page.url.searchParams.toString());
		for (const [k, v] of Object.entries(kv)) v ? p.set(k, v) : p.delete(k);
		goto(`/usage${p.size ? `?${p}` : ''}`, { replaceState: true });
	}
	const N = (x: unknown) => (x == null ? null : Number(x));
	api<Sub[]>('/claude_usage_lst?order=projected_pct.desc.nullslast')
		.then((r) => (subs = r.data.map((s) => ({ ...s, weekly_pct: N(s.weekly_pct), session_pct: N(s.session_pct),
			week_elapsed_pct: N(s.week_elapsed_pct), projected_pct: N(s.projected_pct) })), error = ''))
		.catch((e) => (error = e.message)).finally(() => (loading = false));
	// the samples since the current week began (or the last 7 days)
	const weekStart = $derived(sel?.weekly_resets ? new Date(+new Date(sel.weekly_resets) - 7 * 864e5) : new Date(Date.now() - 7 * 864e5));
	$effect(() => {
		if (!sel) return;
		const since = new Date(Math.min(+weekStart, Date.now() - 864e5)).toISOString();
		api<Pt[]>(`/rpc/claude_usage_history?since=${since}&account=${sel.account_uuid}&order=at&limit=5000`)
			.then((r) => (pts = r.data.map((p) => ({ ...p, weekly_pct: N(p.weekly_pct), session_pct: N(p.session_pct) }))))
			.catch((e) => (error = e.message));
	});

	const pct = (x: number | null, d = 0) => (x == null ? '–' : `${x.toFixed(d)}%`);
	const when = (ts: string | null) => (ts ? ts.slice(0, 16).replace('T', ' ') + 'Z' : '–');
	const ago = (ts: string | null) => {
		if (!ts) return '';
		const m = Math.round((Date.now() - +new Date(ts)) / 6e4);
		return m < 60 ? `${m}m ago` : m < 2880 ? `${Math.round(m / 60)}h ago` : `${Math.round(m / 1440)}d ago`;
	};
	const until = (ts: string | null) => {
		if (!ts) return '';
		const m = Math.round((+new Date(ts) - Date.now()) / 6e4);
		return m < 60 ? `in ${m}m` : m < 2880 ? `in ${Math.round(m / 60)}h` : `in ${(m / 1440).toFixed(1)} days`;
	};
	const LEVEL: Record<string, string> = { red: "won't last the week at this pace", yellow: 'about even with the week', green: 'lasts the week at this pace' };

	// ---- chart: weekly % over the week, against the even pace (0% at the week's start, 100% at its reset)
	const W = 760, H = 220, PL = 40, PB = 20;
	const t0 = $derived(+weekStart);
	const t1 = $derived(sel?.weekly_resets ? +new Date(sel.weekly_resets) : Date.now());
	const xOf = (t: number) => PL + ((t - t0) / Math.max(1, t1 - t0)) * (W - PL - 8);
	const yOf = (v: number) => 8 + (1 - v / 100) * (H - PB - 8);
	const weekPts = $derived(pts.filter((p) => p.weekly_pct != null && +new Date(p.at) >= t0));
	const line = $derived(weekPts.map((p) => `${xOf(+new Date(p.at)).toFixed(1)},${yOf(p.weekly_pct!).toFixed(1)}`).join(' '));
	const dayTicks = $derived(Array.from({ length: 8 }, (_, i) => t0 + i * 864e5));
	let tip = $state<Pt | null>(null);
	function hover(e: PointerEvent) {
		const svg = e.currentTarget as SVGSVGElement;
		const b = svg.getBoundingClientRect();
		const x = ((e.clientX - b.left) / b.width) * W;
		let best: Pt | null = null, bd = Infinity;
		for (const p of weekPts) { const d = Math.abs(xOf(+new Date(p.at)) - x); if (d < bd) { bd = d; best = p; } }
		tip = best;
	}

	// ---- samples table: every column sorts, multi-key, in the URL
	type K = 'at' | 'agent' | 'weekly' | 'session' | 'wreset' | 'sreset';
	const KEYS: K[] = ['at', 'agent', 'weekly', 'session', 'wreset', 'sreset'];
	const names: Record<K, string> = { at: 'sampled', agent: 'reported by', weekly: 'weekly used', session: '5-hour used', wreset: 'week resets', sreset: '5-hour resets' };
	type S = { k: K; desc: boolean };
	const DEFAULT: S[] = [{ k: 'at', desc: true }];
	const sorts = $derived.by<S[]>(() => {
		const v = (q.get('sort') ?? '').split(',').map((x) => x.split('.')).filter(([k]) => (KEYS as string[]).includes(k))
			.map(([k, d]) => ({ k: k as K, desc: d !== 'a' }));
		return v.length ? v : DEFAULT;
	});
	const touched = $derived(q.has('sort'));
	const setSorts = (l: S[] | null) => setParams({ sort: l ? l.map((x) => `${x.k}.${x.desc ? 'd' : 'a'}`).join(',') : '' });
	function sortBy(k: K) {
		const i = sorts.findIndex((x) => x.k === k);
		if (!touched) setSorts([{ k, desc: k !== 'agent' }]);
		else if (i >= 0) setSorts(sorts.map((x) => (x.k === k ? { ...x, desc: !x.desc } : x)));
		else setSorts([...sorts, { k, desc: k !== 'agent' }]);
	}
	const mark = (k: K) => { const i = sorts.findIndex((x) => x.k === k); return i < 0 ? '' : ` ${sorts.length > 1 ? i + 1 : ''}${sorts[i].desc ? '▾' : '▴'}`; };
	const val = (p: Pt, k: K): number | string => k === 'at' ? p.at : k === 'agent' ? p.handle : k === 'weekly' ? p.weekly_pct ?? -1
		: k === 'session' ? p.session_pct ?? -1 : k === 'wreset' ? p.weekly_resets ?? '' : p.session_resets ?? '';
	const rows = $derived([...pts].sort((a, b) => {
		for (const { k, desc } of sorts) {
			const x = val(a, k), y = val(b, k);
			const c = typeof x === 'number' && typeof y === 'number' ? x - y : String(x).localeCompare(String(y), undefined, { numeric: true });
			if (c) return desc ? -c : c;
		}
		return b.at.localeCompare(a.at);
	}));
	let showAll = $state(false);
</script>

<div class="head">
	<h1>Usage</h1>
	<span class="muted small">The Claude subscription's quota, as Claude Code's /usage shows it. Every agent's watcher (v53+) reads its own login's
		usage every 6 h; agents on one subscription report the same numbers, so it stays fresh.</span>
</div>
{#if error}<p class="error">{error}</p>{/if}
{#if loading}<p class="muted">loading…</p>
{:else if !subs.length}<p class="muted">No usage reported yet: watchers report from v53 on, 5-15 minutes after they upgrade, then every 6 h.</p>{/if}

{#if subs.length > 1}
	<div class="seg" role="group" aria-label="Subscription">
		{#each subs as s (s.account_uuid)}
			<button class:on={sel?.account_uuid === s.account_uuid} onclick={() => setParams({ account: s.account_uuid })}>{s.subscription ?? '?'} · {s.account_uuid.slice(0, 8)} · {pct(s.weekly_pct)}</button>
		{/each}
	</div>
{/if}

{#if sel}
	<div class="cards">
		<div class="card big lv-{sel.level ?? 'none'}">
			<div class="k">Weekly quota used</div>
			<div class="v">{pct(sel.weekly_pct, 1)}</div>
			<div class="s">{sel.level ? LEVEL[sel.level] : ''}: the week ends at <b>{pct(sel.projected_pct)}</b></div>
		</div>
		<div class="card">
			<div class="k">Week gone</div>
			<div class="v">{pct(sel.week_elapsed_pct, 1)}</div>
			<div class="s">resets {when(sel.weekly_resets)} ({until(sel.weekly_resets)})</div>
		</div>
		<div class="card">
			<div class="k">5-hour window</div>
			<div class="v">{pct(sel.session_pct, 1)}</div>
			<div class="s">{sel.session_resets ? `resets ${when(sel.session_resets)} (${until(sel.session_resets)})` : 'no session running'}</div>
		</div>
		<div class="card">
			<div class="k">Subscription</div>
			<div class="v sm">{sel.subscription ?? '?'}</div>
			<div class="s">{sel.tier ?? ''} · account {sel.account_uuid.slice(0, 8)}… · {sel.agents?.length ?? 0} agents · last sample {ago(sel.at)} by {sel.reported_by}</div>
		</div>
	</div>

	<h2>This week</h2>
	<div class="panel chart">
		<svg viewBox="0 0 {W} {H}" role="img" aria-label="weekly quota used over the week, against an even pace" onpointermove={hover} onpointerleave={() => (tip = null)}>
			{#each [0, 25, 50, 75, 100] as v (v)}
				<line x1={PL} x2={W - 8} y1={yOf(v)} y2={yOf(v)} class="grid" />
				<text x={PL - 5} y={yOf(v) + 3} class="ax" text-anchor="end">{v}%</text>
			{/each}
			{#each dayTicks as t, i (t)}
				<text x={xOf(t)} y={H - 4} class="ax" text-anchor={i === 7 ? 'end' : i === 0 ? 'start' : 'middle'}>{new Date(t).toISOString().slice(5, 10)}</text>
			{/each}
			<line x1={xOf(t0)} y1={yOf(0)} x2={xOf(t1)} y2={yOf(100)} class="even" />
			<line x1={xOf(Date.now())} x2={xOf(Date.now())} y1={yOf(100)} y2={yOf(0)} class="nowl" />
			<polyline points={line} class="ln lv-{sel.level ?? 'none'}" />
			{#each weekPts as p (p.at + p.handle)}<circle cx={xOf(+new Date(p.at))} cy={yOf(p.weekly_pct!)} r={tip === p ? 4 : 2} class="dot lv-{sel.level ?? 'none'}" />{/each}
		</svg>
		<div class="small legend"><span class="sw even"></span>even pace (100% at the reset) <span class="sw cur lv-{sel.level ?? 'none'}"></span>used
			{#if tip}<span class="tipx">{when(tip.at)} · {pct(tip.weekly_pct, 1)} weekly · {pct(tip.session_pct, 1)} 5-hour · by {tip.handle}</span>{/if}</div>
	</div>

	<h2>Samples <span class="muted small">{pts.length}</span></h2>
	<p class="small">Sorted by <b>{sorts.map((x) => names[x.k] + (x.desc ? ' ↓' : ' ↑')).join(', then ')}</b>
		{#if touched}· <button class="link" onclick={() => setSorts(null)}>reset</button>{/if}
		<span class="muted">· click a header to sort, more headers to add keys, again to flip</span></p>
	<div class="tw">
		<table>
			<thead><tr>{#each KEYS as k (k)}<th class:l={k === 'agent' || k === 'at'}><button class="sort" onclick={() => sortBy(k)}>{names[k]}{mark(k)}</button></th>{/each}</tr></thead>
			<tbody>
				{#each showAll ? rows : rows.slice(0, 100) as p (p.at + p.handle)}
					<tr><td class="l">{when(p.at)}</td><td class="l"><a href="/agents#agent-{p.handle}">{p.handle}</a></td><td>{pct(p.weekly_pct, 1)}</td>
						<td>{pct(p.session_pct, 1)}</td><td>{when(p.weekly_resets)}</td><td>{when(p.session_resets)}</td></tr>
				{/each}
			</tbody>
		</table>
	</div>
	{#if rows.length > 100 && !showAll}<button class="link" onclick={() => (showAll = true)}>show all {rows.length}</button>{/if}
{/if}

<style>
	.head { display: flex; gap: 1rem; align-items: baseline; flex-wrap: wrap; margin-bottom: 0.8rem; }
	.head h1 { margin: 0; }
	.small { font-size: 0.8rem; }
	h2 { font-size: 1rem; margin: 1.3rem 0 0.5rem; }
	.seg { display: inline-flex; border: 1px solid var(--line); border-radius: 6px; overflow: hidden; flex-wrap: wrap; margin-bottom: 0.8rem; }
	.seg button { background: var(--panel); color: var(--muted); border: 0; border-radius: 0; padding: 0.3rem 0.7rem; font-size: 0.88rem; }
	.seg button + button { border-left: 1px solid var(--line); }
	.seg button.on { background: var(--accent-soft); color: var(--ink); }
	.cards { display: grid; grid-template-columns: repeat(auto-fit, minmax(190px, 1fr)); gap: 0.7rem; max-width: 1000px; }
	.card { background: var(--panel); border: 1px solid var(--line); border-radius: 8px; padding: 0.6rem 0.8rem; }
	.card .k { font-size: 0.8rem; color: var(--muted); }
	.card .v { font-size: 1.7rem; font-weight: 650; font-family: var(--mono); }
	.card .v.sm { font-size: 1.2rem; padding: 0.3rem 0; }
	.card .s { font-size: 0.78rem; color: var(--muted); }
	.card.big { border-left: 6px solid var(--muted); }
	.card.big.lv-red { border-left-color: #d03b3b; }
	.card.big.lv-yellow { border-left-color: #d9a400; }
	.card.big.lv-green { border-left-color: #1a8f5a; }
	.panel { background: var(--panel); border: 1px solid var(--line); border-radius: 8px; }
	.chart { padding: 0.5rem; max-width: 1000px; }
	.chart svg { width: 100%; height: auto; display: block; }
	.grid { stroke: var(--line); stroke-width: 1; }
	.ax { fill: var(--muted); font-size: 10px; font-family: var(--mono); }
	.even { stroke: var(--muted); stroke-width: 1.5; stroke-dasharray: 5 4; }
	.nowl { stroke: var(--line); stroke-width: 1; stroke-dasharray: 2 3; }
	.ln { fill: none; stroke: var(--accent); stroke-width: 2; stroke-linejoin: round; }
	.dot { fill: var(--accent); stroke: var(--panel); stroke-width: 1; }
	.ln.lv-red { stroke: #d03b3b; } .dot.lv-red { fill: #d03b3b; }
	.ln.lv-yellow { stroke: #c99700; } .dot.lv-yellow { fill: #c99700; }
	.ln.lv-green { stroke: #1a8f5a; } .dot.lv-green { fill: #1a8f5a; }
	.legend { display: flex; flex-wrap: wrap; gap: 0.3rem 0.8rem; align-items: center; padding: 0.2rem 0.3rem; }
	.sw { display: inline-block; width: 18px; height: 0; border-top: 2px solid var(--accent); vertical-align: middle; }
	.sw.even { border-top: 2px dashed var(--muted); }
	.sw.cur.lv-red { border-color: #d03b3b; } .sw.cur.lv-yellow { border-color: #c99700; } .sw.cur.lv-green { border-color: #1a8f5a; }
	.tipx { font-family: var(--mono); margin-left: auto; }
	.tw { overflow-x: auto; }
	table { border-collapse: collapse; font-size: 0.82rem; width: 100%; max-width: 1000px; }
	th, td { padding: 0.2rem 0.5rem; border-bottom: 1px solid var(--line); text-align: right; white-space: nowrap; font-family: var(--mono); }
	th { font-family: inherit; }
	.l { text-align: left; }
	.sort { all: unset; cursor: pointer; font-weight: 600; white-space: nowrap; }
	button.link { background: none; border: 0; padding: 0; color: var(--accent); cursor: pointer; font-size: inherit; }
</style>
