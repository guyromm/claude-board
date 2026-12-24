<script lang="ts">
	// The summaries heatmap (guy 12-21, #65/37/3), by UTC DAY (/summaries) or by ISO WEEK (/summaries/weeks: Monday..Sunday,
	// weeks of the year so they line up in a table). A cell's colour = the agent's model calls in that period
	// (board.activity_minute: how much exchange there was to summarize). Links: "vN" = board's live doc saved that day (its
	// window is one day, so it is a day's summary); "day vN" / "week vN" = the period's own doc chat-summary-<agent>-<period>,
	// made on request with ↻ (a board message to that agent). Other agents' live docs cover a rolling 7 days and so sit in
	// no cell; they open from the agent name. Every column sorts, multi-key, kept in the URL (?sort=). Admins only.
	import { api } from '#lib/api.svelte.ts';
	import { page } from '$app/state';
	import { replaceState } from '$app/navigation';
	import { every } from '#lib/poll.ts';
	import { requestSummary, periodAgent, isoWeek, utcToday, shiftDay, periodLabel, weekMonday } from '#lib/summaryRequest.ts';

	import { SUMMARY, SUMMARY_PCT, pick, secs, setThrottle, loadSummaryRules, type SummaryRules } from '#lib/throttles.ts';
	import SummaryAuto from '#lib/SummaryAuto.svelte';

	let { unit }: { unit: 'day' | 'week' } = $props();
	type Cell = { handle: string; p: string; calls: number; tokens: number; version: number | null; saves: number; own: number | null; msgs?: number; covered?: number };
	const N = $derived(unit === 'day' ? 14 : 12);
	let cells = $state<Cell[]>([]);
	let error = $state('');
	// live: re-read every 30 s while the tab is visible (and at once on return to it), so newly saved summaries
	// (e.g. the answer to a ↻ request) appear without a reload (guy 12-21)
	let updated = $state('');
	let today = $state(utcToday()); // re-read on every refresh, so an open page rolls over at UTC midnight
	function load(u: 'day' | 'week') {
		const done = () => { updated = new Date().toISOString().slice(11, 19) + 'Z'; error = ''; today = utcToday(); if (!touched) sorts = defaults(); };
		if (u === 'day')
			api<{ handle: string; day: string; calls: number; tokens: number; version: number | null; saves: number; day_version: number | null; msgs: number | null; covered: number | null }[]>('/rpc/summary_grid', { body: { days: 14 } })
				.then((r) => ((cells = r.data.map((c) => ({ handle: c.handle, p: c.day, calls: Number(c.calls), tokens: Number(c.tokens), version: c.version, saves: c.saves, own: c.day_version, msgs: c.msgs ?? 0, covered: c.covered ?? 0 }))), done()))
				.catch((e) => (error = e.message));
		else
			api<{ handle: string; label: string; calls: number; tokens: number; week_version: number | null }[]>('/rpc/summary_weeks', { body: { weeks: 12 } })
				.then((r) => ((cells = r.data.map((c) => ({ handle: c.handle, p: c.label, calls: Number(c.calls), tokens: Number(c.tokens), version: null, saves: 0, own: c.week_version }))), done()))
				.catch((e) => (error = e.message));
	}
	$effect(() => {
		const u = unit;
		load(u);
		return every(30_000, () => load(u));
	});

	// automatic updates: who and how often (guy 12-24); '' = the default
	let rules = $state<SummaryRules>({ every: 'infinity', pct: '0', agents: {} });
	const auto = $derived(rules.agents);
	const loadAuto = () => loadSummaryRules().then((r) => (rules = r), (e) => (error = e.message));
	$effect(() => { if (unit !== 'day') return; loadAuto(); return every(60_000, loadAuto); });
	async function setDefault(name: string, v: string) {
		try { await setThrottle(name, v); } catch (e) { error = (e as Error).message; }
		loadAuto();
	}
	const pctOf = (h: string) => Number(auto[h]?.pct || rules.pct);
	const share = (h: string) => (auto[h]?.total ? Math.floor((100 * auto[h].fresh) / auto[h].total) : 0);
	const autoOn = $derived(Object.entries(auto).filter(([, a]) => secs(a.every || rules.every) !== Infinity || Number(a.pct || rules.pct) > 0).map(([h]) => h).sort());

	const periods = $derived.by(() => {
		const out: string[] = [];
		const t = today;
		if (unit === 'day') for (let i = 0; i < N; i++) out.push(shiftDay(t, -i)); // newest first (guy 12-22)
		else { const m = weekMonday(isoWeek(t)); for (let i = 0; i < N; i++) out.push(isoWeek(shiftDay(m, -7 * i))); }
		return out;
	});
	type Row = { handle: string; by: Record<string, Cell>; calls: number; tokens: number; saves: number; last: string };
	const rows = $derived.by(() => {
		const m = new Map<string, Row>();
		for (const c of cells) {
			const r = m.get(c.handle) ?? { handle: c.handle, by: {}, calls: 0, tokens: 0, saves: 0, last: '' };
			r.by[c.p] = c; r.calls += c.calls; r.tokens += c.tokens; r.saves += c.saves;
			if ((c.version != null || c.own != null) && c.p > r.last) r.last = c.p;
			m.set(c.handle, r);
		}
		if (unit === 'day') for (const h of Object.keys(auto)) if (!m.has(h)) m.set(h, { handle: h, by: {}, calls: 0, tokens: 0, saves: 0, last: '' });
		return [...m.values()];
	});
	const max = $derived(Math.max(1, ...cells.map((c) => c.calls)));
	const has = (c?: Cell) => c != null && (c.version != null || c.own != null);
	// heat: sqrt scale so small agents still show; a period without a summary stays uncoloured (its calls shown greyed)
	const bg = (c?: Cell) => (has(c) ? `rgba(200, 60, 0, ${(0.08 + 0.72 * Math.sqrt(c!.calls / max)).toFixed(2)})` : '');

	// sorting: keys = agent, calls, tokens, saves, last, or a period (p:<period>, by that period's calls)
	type S = { k: string; desc: boolean };
	// by day: today's column first, then the total (guy 12-23); by week: the total
	const defaults = (): S[] => [...(unit === 'day' ? [{ k: 'p:' + today, desc: true }] : []), { k: 'calls', desc: true }];
	const parse = (x: string | null): S[] | null => x ? x.split(',').map((q) => { const i = q.lastIndexOf('.'); return { k: q.slice(0, i).replace(/^d:/, 'p:'), desc: q.slice(i + 1) === 'd' }; }) : null;
	let sorts = $state<S[]>(parse(page.url.searchParams.get('sort')) ?? defaults());
	let touched = $state(!!page.url.searchParams.get('sort'));
	$effect(() => {
		const u = new URL(location.href);
		if (touched) u.searchParams.set('sort', sorts.map((s) => `${s.k}.${s.desc ? 'd' : 'a'}`).join(',')); else u.searchParams.delete('sort');
		replaceState(u.pathname + u.search, {});
	});
	const val = (r: Row, k: string): string | number =>
		k === 'agent' ? r.handle : k === 'calls' ? r.calls : k === 'tokens' ? r.tokens : k === 'saves' ? r.saves : k === 'last' ? r.last : k === 'auto' ? -secs(auto[r.handle]?.every || rules.every) : k === 'pct' ? pctOf(r.handle) : k === 'new' ? share(r.handle) : (r.by[k.slice(2)]?.calls ?? 0);
	const natural = (k: string) => k !== 'agent';
	const sorted = $derived([...rows].sort((a, b) => {
		for (const { k, desc } of sorts) {
			const x = val(a, k), y = val(b, k);
			const c = x === y ? 0 : typeof x === 'number' && typeof y === 'number' ? x - y : String(x).localeCompare(String(y));
			if (c) return desc ? -c : c;
		}
		return a.handle.localeCompare(b.handle);
	}));
	function sortBy(k: string) {
		const i = sorts.findIndex((x) => x.k === k);
		if (!touched) { sorts = [{ k, desc: natural(k) }]; touched = true; }
		else if (i >= 0) sorts = sorts.map((x) => (x.k === k ? { ...x, desc: !x.desc } : x));
		else sorts = [...sorts, { k, desc: natural(k) }];
	}
	function reset() { sorts = defaults(); touched = false; }
	const mark = (k: string) => { const i = sorts.findIndex((x) => x.k === k); return i < 0 ? '' : ` ${sorts.length > 1 ? i + 1 : ''}${sorts[i].desc ? '▾' : '▴'}`; };
	// the current week has only the days so far (W52 began Monday 12-21: on that day its cell equals the day's)
	const head = (p: string) => (unit === 'week' && p === isoWeek(utcToday()) ? `${p.slice(5)} so far` : p.slice(5));
	const name = (k: string) => (k.startsWith('p:') ? head(k.slice(2)) : ({ agent: 'agent', calls: 'model calls', tokens: 'tokens', saves: 'live saves', last: 'last summary', auto: 'automatic update', pct: 'when new', new: 'new now' } as Record<string, string>)[k] ?? k);
	const fmt = (n: number) => {
		for (const [d, u] of [[1e9, 'B'], [1e6, 'M'], [1e3, 'k']] as const) if (n >= d) return (n / d).toFixed(1).replace(/\.0$/, '') + u;
		return String(n);
	};
	let sent = $state<Record<string, number>>({});
	let sending = $state('');
	async function regen(h: string, p: string, had: boolean) {
		const key = h + ' ' + p;
		sending = key;
		try { const id = await requestSummary(h, p, had); if (id) sent = { ...sent, [key]: id }; }
		catch (e) { error = (e as Error).message; }
		sending = '';
	}
</script>

<div class="head">
	<h1>Summaries by agent and {unit}</h1>
	<span class="small muted" title="this page re-reads every 30 s while open">{updated ? `live · updated ${updated}` : ''}</span>
	<span class="tabs">{#if unit === 'day'}<b>by day</b> · <a href="/summaries/weeks">by week</a>{:else}<a href="/summaries">by day</a> · <b>by week</b>{/if}</span>
</div>
<p class="small muted">Each cell is one {unit === 'day' ? 'UTC day' : 'week of the year (Monday to Sunday, UTC)'}. Its colour is how much the agent
	exchanged in it (model calls): darker = more conversation. Greyed numbers: activity with no summary of that {unit}.
	{#if unit === 'day'}<b>vN</b> = board's live summary as saved that day (board's window is one day).{/if}
	<b>{unit} vN</b> = a summary of exactly that {unit}, made automatically (days only, see below) or on request: ↻ asks the agent for it (a board message; it costs that agent a model run).
	{#if unit === 'day'}<b>+N%</b> = how due a refresh is: the share of that day's messages (board: its chat with you; others: the board messages they got and sent) that came after its newest summary was saved; amber from 25%, red from 50%.{/if}
	The agent's name opens its newest summary.
	"model calls" and "tokens" are ALL of the agent's model use over the {N} {unit}s shown, not the cost of making summaries.</p>
{#if unit === 'day'}
	<p class="auto"><b>Automatic updates</b> of today's summary: {autoOn.length ? autoOn.join(', ') : 'nobody'}.
		<label>Everyone not set in the table: <select value={pick(rules.every, SUMMARY)} onchange={(e) => setDefault('summary_every', e.currentTarget.value)}>
			{#each SUMMARY as [v, l]}<option value={v}>{l}</option>{/each}</select>
			or when <select aria-label="threshold of new messages for everyone not set" value={rules.pct} onchange={(e) => setDefault('summary_pct', e.currentTarget.value)}>
			{#each SUMMARY_PCT as [v, l]}<option value={v}>{l}</option>{/each}</select></label>
		<span class="small muted">Two triggers per agent, whichever comes first: a timer ("automatic update") and a share of new messages ("when new").
			<b>new now</b> = the same number as +N% in today's column. It triggers an update from 5 new messages on, at most once an hour; an agent that was asked and had nothing new for you counts from there.
			The share trigger needs at least 5 new messages and an hour since the last update. A timer runs only if something happened. Shortly after midnight UTC an update first completes the day before. <b>now</b> asks for one of today at once; the board refuses any other save.</span></p>
{/if}
<p class="small muted">Sorted by <b>{sorts.map((x) => name(x.k) + (x.desc ? ' ↓' : ' ↑')).join(', then ')}</b>{#if touched} · <button class="linkish" onclick={reset}>reset</button>{/if}.
	Click headers to sort; more headers add sort keys; click again to flip.</p>
{#if error}<p class="error">{error}</p>{/if}
<div class="wrap">
<table>
	<thead><tr>
		<th><button class="sort" onclick={() => sortBy('agent')}>agent{mark('agent')}</button></th>
		{#if unit === 'day'}<th><button class="sort" onclick={() => sortBy('auto')} title="how often the agent updates its summary of the day by itself">automatic update{mark('auto')}</button></th>
		<th><button class="sort" onclick={() => sortBy('pct')} title="also update when this share of today's messages is new">when new{mark('pct')}</button></th>
		<th><button class="sort" onclick={() => sortBy('new')} title="share of today's messages that came after today's newest summary">new now{mark('new')}</button></th>{/if}
		{#each periods as p (p)}<th class="day"><button class="sort" title={periodLabel(p)} onclick={() => sortBy('p:' + p)}>{head(p)}{mark('p:' + p)}</button></th>{/each}
		<th><button class="sort" onclick={() => sortBy('calls')}>model calls{mark('calls')}</button></th>
		<th><button class="sort" onclick={() => sortBy('tokens')} title="input (incl. cache reads) + output tokens over the {N} {unit}s">tokens{mark('tokens')}</button></th>
		{#if unit === 'day'}<th><button class="sort" onclick={() => sortBy('saves')} title="saves of the live summary (board's only: its window is one day)">live saves{mark('saves')}</button></th>{/if}
		<th><button class="sort" onclick={() => sortBy('last')}>last summary{mark('last')}</button></th>
	</tr></thead>
	<tbody>
		{#each sorted as r (r.handle)}
			<tr>
				<td><a href={r.handle === 'board' ? '/summary' : `/summary/${r.handle}`} title="{r.handle}'s newest summary">{r.handle}</a></td>
				{#if unit === 'day'}<td class="small au">{#if auto[r.handle]}
					<SummaryAuto h={r.handle} {rules} part="every" onsaved={loadAuto} onerror={(e) => (error = e)} />{/if}</td>
				<td class="small au">{#if auto[r.handle]}<SummaryAuto h={r.handle} {rules} part="pct" onsaved={loadAuto} onerror={(e) => (error = e)} />{/if}</td>
				<td class="num small" class:hit={pctOf(r.handle) > 0 && (auto[r.handle]?.fresh ?? 0) >= 5 && share(r.handle) >= pctOf(r.handle)} title="{auto[r.handle]?.fresh ?? 0} of {auto[r.handle]?.total ?? 0} messages">{auto[r.handle]?.total ? share(r.handle) + '%' : ''}</td>{/if}
				{#each periods as p (p)}
					{@const c = r.by[p]}
					{@const fresh = c && (c.version != null || c.own != null) && c.msgs ? Math.floor((100 * (c.msgs - (c.covered ?? 0))) / c.msgs) : null}
					<td class="cell" style:background={bg(c)} title="{r.handle} {periodLabel(p)}: {c ? c.calls + ' calls, ' + fmt(c.tokens) + ' tokens' : 'no activity'}{c?.version != null ? `, ${c.saves} save(s), last v${c.version}` : ''}">
						{#if c?.version != null}<a href="/summary/{r.handle}/v/{c.version}">v{c.version}<span class="n">{fmt(c.calls)}</span></a>
						{:else if c && c.calls}<span class="n" class:muted={c.own == null}>{fmt(c.calls)}</span>{/if}
						{#if c?.own != null}<a class="day" href="/summary/{periodAgent(r.handle, p)}/v/{c.own}" title="summary of {periodLabel(p)} made on request">{unit} v{c.own}</a>{/if}
						{#if fresh != null}<span class="due" class:d1={fresh >= 25} class:d2={fresh >= 50}
							title="how due a refresh is: {(c?.msgs ?? 0) - (c?.covered ?? 0)} of the {c?.msgs} messages of this day came after its newest summary was saved ({r.handle === 'board' ? 'board\'s chat with you' : 'board messages it got and sent'})">+{fresh}%</span>{/if}
						{#if sent[r.handle + ' ' + p]}<a class="sent" href="/m/{sent[r.handle + ' ' + p]}" title="request sent">sent</a>
						{:else if c && c.calls}<button class="regen" disabled={sending === r.handle + ' ' + p} title="ask {r.handle} to {c.own != null ? 're' : ''}generate its summary of {periodLabel(p)}" onclick={() => regen(r.handle, p, c.own != null)}>↻</button>{/if}
					</td>
				{/each}
				<td class="num">{fmt(r.calls)}</td>
				<td class="num">{fmt(r.tokens)}</td>
				{#if unit === 'day'}<td class="num">{r.saves}</td>{/if}
				<td>{r.last ? r.last.slice(5) : ''}</td>
			</tr>
		{/each}
	</tbody>
</table>
</div>

<style>
	.head { display: flex; flex-wrap: wrap; gap: 0.8rem; align-items: baseline; }
	.tabs { font-size: 0.95em; }
	.auto { font-size: 0.9em; }
	.auto label { display: inline-flex; gap: 0.4rem; align-items: center; font-size: 1em; margin: 0 0.6rem; }
	.auto select { width: auto; font-size: 0.8rem; padding: 0.15rem 1.4rem 0.15rem 0.4rem; margin: 0; display: inline-block; }
	.hit { color: #b07800; font-weight: 600; }
	.wrap { overflow-x: auto; }
	table { border-collapse: collapse; width: 100%; }
	th, td { padding: 0.2rem 0.35rem; border-bottom: 1px solid #eee; white-space: nowrap; }
	th.day, td.cell { text-align: center; min-width: 3.2rem; }
	td.cell a { display: block; text-decoration: none; font-weight: 600; }
	.n { display: block; font-size: 0.75em; font-weight: 400; }
	.num { text-align: right; }
	td.cell a.day, td.cell a.sent { font-size: 0.75em; font-weight: 400; }
	.due { display: block; font-size: 0.7em; color: var(--muted); }
	.due.d1 { color: #b07800; font-weight: 600; }
	.due.d2 { color: #c0392b; font-weight: 700; }
	button.regen { background: none; border: 0; padding: 0; cursor: pointer; color: var(--accent); font-size: 0.8em; opacity: 0.6; }
	button.regen:hover { opacity: 1; }
	button.sort { background: none; border: 0; padding: 0; font: inherit; font-weight: 600; cursor: pointer; color: inherit; }
	button.linkish { background: none; border: 0; padding: 0; color: var(--accent); cursor: pointer; text-decoration: underline; font: inherit; }
</style>
