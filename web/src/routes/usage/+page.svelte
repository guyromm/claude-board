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

	// ---- per-agent stacked bars (guy 12-15): each day's rise of the weekly %, split by each agent's estimated share.
	// The quota is reported per subscription only, so the split is an estimate from the watchers' token counts
	// (api.usage_agents): tokens read are mostly cache reads (weight 0.1), tokens written weigh 5, as in API prices.
	type UA = { handle: string; day: string; tok_in: number; tok_out: number; calls: number };
	let ua = $state<UA[]>([]);
	$effect(() => {
		if (!sel) return;
		api<UA[]>(`/rpc/usage_agents?account=${sel.account_uuid}&since=${new Date(t0).toISOString()}`)
			.then((r) => (ua = r.data.map((x) => ({ ...x, tok_in: Number(x.tok_in), tok_out: Number(x.tok_out), calls: Number(x.calls) }))))
			.catch(() => (ua = []));
	});
	const cost = (x: { tok_in: number; tok_out: number }) => x.tok_in * 0.1 + x.tok_out * 5;
	// the weekly % at time t: the last sample at or before t in this week (0 at the week's start)
	const pctAt = (t: number) => { let v = 0; for (const p of weekPts) { if (+new Date(p.at) <= t) v = p.weekly_pct!; else break; } return v; };
	const SERIES = ['#2a78d6', '#eb6834', '#1baf7a', '#eda100', '#e87ba4', '#008300', '#6250d6', '#e34948'];
	const OTHER = '#9a9a92', NONE = '#d4d4ce';
	const days = $derived.by(() => {
		const out: { day: string; t: number; rise: number; parts: { h: string; v: number }[]; known: boolean }[] = [];
		for (let t = t0; t < Math.min(t1, Date.now()); t += 864e5) {
			const day = new Date(t).toISOString().slice(0, 10);
			const rise = Math.max(0, pctAt(Math.min(t + 864e5, Date.now())) - pctAt(t));
			// day buckets from the API are UTC dates; the week's days start at the reset time, so take the UTC date the day mostly covers
			const mid = new Date(t + 432e5).toISOString().slice(0, 10);
			const rs = ua.filter((x) => x.day === mid);
			const tot = rs.reduce((a, x) => a + cost(x), 0);
			out.push({ day, t, rise, known: tot > 0, parts: tot > 0 ? rs.map((x) => ({ h: x.handle, v: (rise * cost(x)) / tot })) : [] });
		}
		return out;
	});
	// agents ranked by their estimated share of the week; the top 8 get a colour, the rest are "other" (one grey)
	const byAgent = $derived.by(() => {
		const m = new Map<string, { h: string; v: number; tok_in: number; tok_out: number; calls: number }>();
		for (const d of days) for (const p of d.parts) { const a = m.get(p.h) ?? { h: p.h, v: 0, tok_in: 0, tok_out: 0, calls: 0 }; a.v += p.v; m.set(p.h, a); }
		for (const x of ua) { const a = m.get(x.handle); if (a) { a.tok_in += x.tok_in; a.tok_out += x.tok_out; a.calls += x.calls; } }
		return [...m.values()].sort((a, b) => b.v - a.v);
	});
	const colorOf = $derived(Object.fromEntries(byAgent.map((a, i) => [a.h, i < 8 ? SERIES[i] : OTHER])));
	const stack = (d: { parts: { h: string; v: number }[] }) => {
		const top = byAgent.slice(0, 8).map((a) => a.h);
		const segs = top.map((h) => ({ h, v: d.parts.find((p) => p.h === h)?.v ?? 0 })).filter((x) => x.v > 0);
		const o = d.parts.filter((p) => !top.includes(p.h)).reduce((a, p) => a + p.v, 0);
		return o > 0 ? [...segs, { h: 'other', v: o }] : segs;
	};
	const BW = 760, BH = 220, BL = 40, BB = 20;
	const maxRise = $derived(Math.max(5, ...days.map((d) => d.rise)));
	const yMax = $derived(Math.ceil(maxRise / 5) * 5);
	const by = (v: number) => 8 + (1 - v / yMax) * (BH - BB - 8);
	const slot = $derived((BW - BL - 8) / 7);
	let btip = $state<{ day: string; rise: number; segs: { h: string; v: number }[]; known: boolean } | null>(null);
	// per-agent table: every column sorts, multi-key, in the URL (?asort=share.d,agent.a)
	type AK = 'agent' | 'share' | 'pct' | 'read' | 'written' | 'calls';
	const AKEYS: AK[] = ['agent', 'share', 'pct', 'read', 'written', 'calls'];
	const anames: Record<AK, string> = { agent: 'agent', share: 'share of the week', pct: 'quota % (est.)', read: 'tokens read', written: 'tokens written', calls: 'model calls' };
	const asorts = $derived.by<{ k: AK; desc: boolean }[]>(() => {
		const v = (q.get('asort') ?? '').split(',').map((x) => x.split('.')).filter(([k]) => (AKEYS as string[]).includes(k)).map(([k, d]) => ({ k: k as AK, desc: d !== 'a' }));
		return v.length ? v : [{ k: 'share', desc: true }];
	});
	const atouched = $derived(q.has('asort'));
	const setA = (l: { k: AK; desc: boolean }[] | null) => setParams({ asort: l ? l.map((x) => `${x.k}.${x.desc ? 'd' : 'a'}`).join(',') : '' });
	function asortBy(k: AK) {
		const i = asorts.findIndex((x) => x.k === k);
		if (!atouched) setA([{ k, desc: k !== 'agent' }]);
		else if (i >= 0) setA(asorts.map((x) => (x.k === k ? { ...x, desc: !x.desc } : x)));
		else setA([...asorts, { k, desc: k !== 'agent' }]);
	}
	const amark = (k: AK) => { const i = asorts.findIndex((x) => x.k === k); return i < 0 ? '' : ` ${asorts.length > 1 ? i + 1 : ''}${asorts[i].desc ? '▾' : '▴'}`; };
	const weekRise = $derived(days.reduce((a, d) => a + (d.known ? d.rise : 0), 0));
	const aval = (a: (typeof byAgent)[number], k: AK): number | string => k === 'agent' ? a.h : k === 'share' || k === 'pct' ? a.v : k === 'read' ? a.tok_in : k === 'written' ? a.tok_out : a.calls;
	const arows = $derived([...byAgent].sort((a, b) => {
		for (const { k, desc } of asorts) { const x = aval(a, k), y = aval(b, k);
			const c = typeof x === 'number' && typeof y === 'number' ? x - y : String(x).localeCompare(String(y)); if (c) return desc ? -c : c; }
		return 0;
	}));
	const big = (n: number) => n >= 1e9 ? (n / 1e9).toFixed(1) + 'B' : n >= 1e6 ? (n / 1e6).toFixed(1) + 'M' : n >= 1e3 ? (n / 1e3).toFixed(0) + 'k' : String(n);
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

	<h2>Per agent <span class="muted small">each day's rise of the weekly quota, split by each agent's estimated share</span></h2>
	<div class="panel chart">
		<svg viewBox="0 0 {BW} {BH}" role="img" aria-label="daily quota used, stacked by agent" onpointerleave={() => (btip = null)}>
			{#each [0, 0.25, 0.5, 0.75, 1] as f (f)}
				<line x1={BL} x2={BW - 8} y1={by(yMax * f)} y2={by(yMax * f)} class="grid" />
				<text x={BL - 5} y={by(yMax * f) + 3} class="ax" text-anchor="end">{(yMax * f).toFixed(yMax < 20 ? 1 : 0)}%</text>
			{/each}
			{#each days as d, i (d.day)}
				{@const x = BL + i * slot + slot * 0.18}
				{@const w = slot * 0.64}
				{@const segs = d.known ? stack(d) : [{ h: 'not attributed', v: d.rise }]}
				<g role="presentation" onpointerenter={() => (btip = { day: d.day, rise: d.rise, segs, known: d.known })}>
					<rect x={BL + i * slot} y="0" width={slot} height={BH - BB} fill="transparent" />
					{#each segs as sg, j (sg.h)}
						{@const below = segs.slice(0, j).reduce((a, z) => a + z.v, 0)}
						{@const y0 = by(below)}
						{@const y1 = by(below + sg.v)}
						<rect {x} y={y1 + (j ? 0 : 0)} width={w} height={Math.max(0, y0 - y1 - (j < segs.length - 1 ? 0 : 0) - 2 * (y0 - y1 > 3 ? 1 : 0)) }
							rx={j === segs.length - 1 ? 3 : 0} fill={d.known ? (sg.h === 'other' ? OTHER : colorOf[sg.h] ?? OTHER) : NONE} />
					{/each}
					<text x={x + w / 2} y={BH - 4} class="ax" text-anchor="middle">{d.day.slice(5)}</text>
				</g>
			{/each}
		</svg>
		<div class="small legend">
			{#each byAgent.slice(0, 8) as a (a.h)}<span><span class="blk" style="background:{colorOf[a.h]}"></span>{a.h}</span>{/each}
			{#if byAgent.length > 8}<span><span class="blk" style="background:{OTHER}"></span>other ({byAgent.length - 8})</span>{/if}
			{#if days.some((d) => !d.known && d.rise > 0)}<span><span class="blk" style="background:{NONE}"></span>not attributed (no per-agent counts that day)</span>{/if}
		</div>
		{#if btip}<div class="small tipbox"><b>{btip.day}</b> · {btip.rise.toFixed(1)}% of the weekly quota{#if btip.known}:
			{#each [...btip.segs].reverse() as sg, i (sg.h)}{#if i}, {/if}{sg.h} {sg.v.toFixed(1)}%{/each}{/if}</div>{/if}
		<p class="small muted">The quota is reported per subscription, not per agent: each day's rise is split by the agents' token counts,
			weighting tokens read 0.1 (mostly cache reads) and tokens written 5, as the API prices them. An estimate; the per-agent counts start 12-14.</p>
	</div>
	<p class="small">Sorted by <b>{asorts.map((x) => anames[x.k] + (x.desc ? ' ↓' : ' ↑')).join(', then ')}</b>
		{#if atouched}· <button class="link" onclick={() => setA(null)}>reset</button>{/if}</p>
	<div class="tw">
		<table>
			<thead><tr>{#each AKEYS as k (k)}<th class:l={k === 'agent'}><button class="sort" onclick={() => asortBy(k)}>{anames[k]}{amark(k)}</button></th>{/each}</tr></thead>
			<tbody>
				{#each arows as a (a.h)}
					<tr><td class="l"><span class="blk" style="background:{colorOf[a.h]}"></span><a href="/agents#agent-{a.h}">{a.h}</a></td>
						<td>{weekRise ? ((a.v / weekRise) * 100).toFixed(1) : '–'}%</td><td>{a.v.toFixed(2)}%</td>
						<td>{big(a.tok_in)}</td><td>{big(a.tok_out)}</td><td>{a.calls.toLocaleString('en')}</td></tr>
				{/each}
			</tbody>
		</table>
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
	.blk { display: inline-block; width: 10px; height: 10px; border-radius: 2px; margin-right: 0.3rem; vertical-align: -1px; }
	.tipbox { font-family: var(--mono); padding: 0.2rem 0.3rem; }
</style>
