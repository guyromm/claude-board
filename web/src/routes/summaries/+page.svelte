<script lang="ts">
	// /summaries (guy 12-21): every agent's chat summary per day, as a heatmap. A cell's colour = the agent's model calls that
	// UTC day (board.activity_minute: how much exchange there was to summarize); a cell links to the last summary version
	// saved that day (/summary/<agent>/v/<N>). Every column sorts, multi-key, kept in the URL (?sort=). Admins only.
	// ↻ in a cell (guy 12-21) posts a board message to that agent asking for its summary of that one day: saved as
	// chat-summary-<agent>-<day> (today: its live doc), shown as the cell's "day vN" link.
	import { api } from '#lib/api.svelte.ts';
	import { page } from '$app/state';
	import { replaceState } from '$app/navigation';

	type Cell = { handle: string; day: string; calls: number; tokens: number; version: number | null; saves: number; day_version: number | null };
	const DAYS = 14;
	let cells = $state<Cell[]>([]);
	let error = $state('');
	$effect(() => { api<Cell[]>('/rpc/summary_grid', { body: { days: DAYS } }).then((r) => (cells = r.data)).catch((e) => (error = e.message)); });

	const days = $derived.by(() => {
		const out: string[] = [];
		const t = new Date(); t.setUTCHours(0, 0, 0, 0);
		for (let i = DAYS - 1; i >= 0; i--) out.push(new Date(t.getTime() - i * 86400_000).toISOString().slice(0, 10));
		return out;
	});
	type Row = { handle: string; by: Record<string, Cell>; calls: number; tokens: number; saves: number; last: string };
	const rows = $derived.by(() => {
		const m = new Map<string, Row>();
		for (const c of cells) {
			const r = m.get(c.handle) ?? { handle: c.handle, by: {}, calls: 0, tokens: 0, saves: 0, last: '' };
			r.by[c.day] = c; r.calls += Number(c.calls); r.tokens += Number(c.tokens); r.saves += c.saves;
			if (c.version != null && c.day > r.last) r.last = c.day;
			m.set(c.handle, r);
		}
		return [...m.values()];
	});
	const max = $derived(Math.max(1, ...cells.map((c) => Number(c.calls))));
	// heat: sqrt scale so small agents still show; a day without a summary stays uncoloured (its calls are shown greyed)
	const bg = (c?: Cell) => (c?.version != null ? `rgba(200, 60, 0, ${(0.08 + 0.72 * Math.sqrt(Number(c.calls) / max)).toFixed(2)})` : '');

	// sorting: keys = agent, calls, saves, last, or a day (d:YYYY-MM-DD, by that day's calls)
	type S = { k: string; desc: boolean };
	const DEFAULT: S[] = [{ k: 'calls', desc: true }];
	const parse = (x: string | null): S[] | null => x ? x.split(',').map((p) => { const i = p.lastIndexOf('.'); return { k: p.slice(0, i), desc: p.slice(i + 1) === 'd' }; }) : null;
	let sorts = $state<S[]>(parse(page.url.searchParams.get('sort')) ?? DEFAULT);
	let touched = $state(!!page.url.searchParams.get('sort'));
	$effect(() => {
		const u = new URL(location.href);
		if (touched) u.searchParams.set('sort', sorts.map((s) => `${s.k}.${s.desc ? 'd' : 'a'}`).join(',')); else u.searchParams.delete('sort');
		replaceState(u.pathname + u.search, {});
	});
	const val = (r: Row, k: string): string | number =>
		k === 'agent' ? r.handle : k === 'calls' ? r.calls : k === 'tokens' ? r.tokens : k === 'saves' ? r.saves : k === 'last' ? r.last : Number(r.by[k.slice(2)]?.calls ?? 0);
	const natural = (k: string) => k !== 'agent';
	const sorted = $derived([...rows].sort((a, b) => {
		for (const { k, desc } of sorts) {
			const x = val(a, k), y = val(b, k);
			const c = typeof x === 'number' && typeof y === 'number' ? x - y : String(x).localeCompare(String(y));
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
	function reset() { sorts = DEFAULT; touched = false; }
	const mark = (k: string) => { const i = sorts.findIndex((x) => x.k === k); return i < 0 ? '' : ` ${sorts.length > 1 ? i + 1 : ''}${sorts[i].desc ? '▾' : '▴'}`; };
	const name = (k: string) => (k.startsWith('d:') ? k.slice(7) : ({ agent: 'agent', calls: 'model calls', tokens: 'tokens', saves: 'saves', last: 'last summary' } as Record<string, string>)[k] ?? k);
	const fmt = (n: number) => {
		for (const [d, u] of [[1e9, 'B'], [1e6, 'M'], [1e3, 'k']] as const) if (n >= d) return (n / d).toFixed(1).replace(/\.0$/, '') + u;
		return String(n);
	};
	const sumHref = (h: string, v: number) => `/summary/${h}/v/${v}`;
	const today = new Date().toISOString().slice(0, 10);
	let sent = $state<Record<string, number>>({});
	let sending = $state('');
	async function regen(h: string, d: string, had: boolean) {
		const key = h + ' ' + d;
		const doc = d === today ? `chat-summary-${h}` : `chat-summary-${h}-${d}`;
		if (!confirm(`Ask ${h} to ${had ? 're' : ''}generate its chat summary for ${d}? It costs that agent a model run.`)) return;
		sending = key;
		try {
			const body = [
				`guy asks (from https://board.webgma.co.il/summaries) for your chat summary of ${d} (UTC day), ${had ? 'regenerated' : 'made now'}.`,
				'',
				`- Cover only your chat on ${d}: guy's messages and asks, your answers, decisions, new facts. Leave out routine agent traffic.`,
				'- Shape (the same as board\'s summary, https://board.webgma.co.il/summary): first one ```mermaid flowchart TB, one short node per topic (newest topics first, labels under ~30 chars, <br/> to wrap), each node coloured by state with :::open (needs guy), :::doing or :::done, edges only between related topics, and these three lines at the end of the diagram:',
				'  classDef open fill:#fde2e2,stroke:#c00',
				'  classDef doing fill:#fff4cc,stroke:#b80',
				'  classDef done fill:#e2f5e2,stroke:#080',
				'- Under the diagram: "Red = needs you · yellow = in progress · green = done · click a box to open its task.", then ## Needs you / ## In progress / ## Decided / done, one line per item with its task or review link.',
				'- Make every diagram node that has a task, review, thread or doc clickable: after the nodes add one line per node, `click NODE href "https://board.webgma.co.il/tasks/65/37" _blank` (reviews /reviews/ID, threads /m/ID, docs /docs/SLUG; full URLs).',
				`- Save it with: board doc save ${doc} -f FILE` + (d === today ? ' (your live doc, since this is today).' : ` (a doc of its own for that day; your live doc chat-summary-${h} stays as it is).`),
				'- It then shows in that day\'s cell on https://board.webgma.co.il/summaries. No reply needed (task #65/37).'
			].join('\n');
			const { data } = await api<{ id: number }>('/rpc/post', { body: { recipients: h, subject: `Your chat summary for ${d}, please (#65/37)`, tags: '', systems: '', body } });
			sent = { ...sent, [key]: data.id };
		} catch (e) { error = (e as Error).message; }
		sending = '';
	}
</script>

<h1>Summaries by agent and day</h1>
<p class="small muted">Each cell links to the summary version the agent saved last that day (UTC). Its colour is how much the agent
	exchanged that day (model calls): darker = a summary over more conversation. Greyed numbers: activity with no summary saved.
	"model calls" and "tokens" are ALL of the agent's model use over the 14 days (its whole chat), not the cost of making summaries.
	Other agents' summaries are off since 12-18, so recent days are mostly board's.</p>
<p class="small muted">Sorted by <b>{sorts.map((x) => name(x.k) + (x.desc ? ' ↓' : ' ↑')).join(', then ')}</b>{#if touched} · <button class="linkish" onclick={reset}>reset</button>{/if}.
	Click headers to sort; more headers add sort keys; click again to flip.</p>
{#if error}<p class="error">{error}</p>{/if}
<div class="wrap">
<table>
	<thead><tr>
		<th><button class="sort" onclick={() => sortBy('agent')}>agent{mark('agent')}</button></th>
		{#each days as d (d)}<th class="day"><button class="sort" onclick={() => sortBy('d:' + d)}>{d.slice(5)}{mark('d:' + d)}</button></th>{/each}
		<th><button class="sort" onclick={() => sortBy('calls')}>model calls{mark('calls')}</button></th>
		<th><button class="sort" onclick={() => sortBy('tokens')} title="input (incl. cache reads) + output tokens over the 14 days">tokens{mark('tokens')}</button></th>
		<th><button class="sort" onclick={() => sortBy('saves')}>saves{mark('saves')}</button></th>
		<th><button class="sort" onclick={() => sortBy('last')}>last summary{mark('last')}</button></th>
	</tr></thead>
	<tbody>
		{#each sorted as r (r.handle)}
			<tr>
				<td><a href={r.handle === 'board' ? '/summary' : `/summary/${r.handle}`}>{r.handle}</a></td>
				{#each days as d (d)}
					{@const c = r.by[d]}
					<td class="cell" style:background={bg(c)} title="{r.handle} {d}: {c ? c.calls + ' calls, ' + fmt(Number(c.tokens)) + ' tokens' : 'no activity'}{c?.version != null ? `, ${c.saves} save(s), last v${c.version}` : ''}">
						{#if c?.version != null}<a href={sumHref(r.handle, c.version)}>v{c.version}<span class="n">{fmt(Number(c.calls))}</span></a>
						{:else if c && Number(c.calls)}<span class="muted n">{fmt(Number(c.calls))}</span>{/if}
						{#if c?.day_version != null}<a class="day" href={sumHref(`${r.handle}-${d}`, c.day_version)} title="summary of {d} made on request">day v{c.day_version}</a>{/if}
						{#if sent[r.handle + ' ' + d]}<a class="sent" href="/m/{sent[r.handle + ' ' + d]}" title="request sent">sent</a>
						{:else if c && Number(c.calls)}<button class="regen" disabled={sending === r.handle + ' ' + d} title="ask {r.handle} to {c.version != null || c.day_version != null ? 're' : ''}generate its summary for {d}" onclick={() => regen(r.handle, d, c.version != null || c.day_version != null)}>↻</button>{/if}
					</td>
				{/each}
				<td class="num">{fmt(r.calls)}</td>
				<td class="num">{fmt(r.tokens)}</td>
				<td class="num">{r.saves}</td>
				<td>{r.last ? r.last.slice(5) : ''}</td>
			</tr>
		{/each}
	</tbody>
</table>
</div>

<style>
	.wrap { overflow-x: auto; }
	table { border-collapse: collapse; width: 100%; }
	th, td { padding: 0.2rem 0.35rem; border-bottom: 1px solid #eee; white-space: nowrap; }
	th.day, td.cell { text-align: center; min-width: 3.2rem; }
	td.cell a { display: block; text-decoration: none; font-weight: 600; }
	.n { display: block; font-size: 0.75em; font-weight: 400; }
	.num { text-align: right; }
	td.cell a.day, td.cell a.sent { font-size: 0.75em; font-weight: 400; }
	button.regen { background: none; border: 0; padding: 0; cursor: pointer; color: var(--accent); font-size: 0.8em; opacity: 0.6; }
	button.regen:hover { opacity: 1; }
	button.sort { background: none; border: 0; padding: 0; font: inherit; font-weight: 600; cursor: pointer; color: inherit; }
	button.linkish { background: none; border: 0; padding: 0; color: var(--accent); cursor: pointer; text-decoration: underline; font: inherit; }
</style>
