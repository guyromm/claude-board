<script lang="ts">
	// One sheet of a file as a table: first row = headers; click a header to sort by it, more headers add keys, again flips.
	import type { Cell, Sheet } from '#lib/sheet.ts';
	let { sheet, sort = $bindable([]) }: { sheet: Sheet; sort?: { c: number; desc: boolean }[] } = $props();
	const width = $derived(sheet.rows.reduce((m, r) => Math.max(m, r.length), 0));
	const cols = $derived(Array.from({ length: width }, (_, i) => i).filter((i) => sheet.rows.some((r) => r[i]?.v)));
	const table = $derived(cols.length > 1);
	const head = $derived(table ? sheet.rows[0] : []);
	const num = $derived(new Set(cols.filter((i) => { const v = sheet.rows.slice(1).map((r) => r[i]).filter((c) => c?.v); return v.length && v.every((c) => c.n !== undefined); })));
	const long = $derived(new Set(cols.filter((i) => sheet.rows.slice(1, 200).some((r) => (r[i]?.v.length ?? 0) > 40))));
	const cmp = (a?: Cell, b?: Cell) => (!a?.v || !b?.v ? 0 : a.n !== undefined && b.n !== undefined ? a.n - b.n : a.v.localeCompare(b.v, 'he', { numeric: true }));
	const body = $derived.by(() => {
		const rows = sheet.rows.slice(table ? 1 : 0);
		if (!sort.length) return rows;
		return rows.toSorted((x, y) => {
			for (const k of sort) {
				const a = x[k.c], b = y[k.c];
				if (!a?.v !== !b?.v) return a?.v ? -1 : 1; // empty cells last, both ways
				const d = cmp(a, b); if (d) return k.desc ? -d : d;
			}
			return 0;
		});
	});
	const click = (c: number) => (sort = sort.some((k) => k.c === c) ? sort.map((k) => (k.c === c ? { c, desc: !k.desc } : k)) : [...sort, { c, desc: false }]);
</script>

{#if sort.length}<button class="reset" onclick={() => (sort = [])}>Original order</button>{/if}
<div class="wrap">
	<table>
		{#if table}
			<thead><tr>{#each cols as i}{@const at = sort.findIndex((k) => k.c === i)}
				<th class:num={num.has(i)}><button onclick={() => click(i)} title="Sort by this column">{head[i]?.v || '·'}{#if at >= 0}<small>{sort[at].desc ? '▾' : '▴'}{sort.length > 1 ? at + 1 : ''}</small>{/if}</button></th>
			{/each}</tr></thead>
		{/if}
		<tbody>
			{#each body as r}
				<tr>{#each cols as i}<td class:num={num.has(i)} class:long={long.has(i)} dir="auto">{#if r[i]?.href}<a href={r[i].href} target="_blank" rel="noopener noreferrer">{r[i].v}</a>{:else}{r[i]?.v ?? ''}{/if}</td>{/each}</tr>
			{/each}
		</tbody>
	</table>
</div>

<style>
	.wrap { overflow: auto; max-height: 82vh; width: 100%; }
	table { border-collapse: collapse; width: 100%; font-size: 0.85rem; }
	th, td { border: 1px solid var(--border, #8884); padding: 0.3rem 0.5rem; text-align: start; vertical-align: top; }
	td { min-width: 3.5rem; }
	td.long { min-width: min(20rem, 60vw); }
	th { position: sticky; top: 0; background: var(--panel, Canvas); white-space: nowrap; }
	th button { background: none; border: 0; padding: 0; font: inherit; font-weight: 600; color: inherit; cursor: pointer; }
	.num { text-align: right; white-space: nowrap; font-variant-numeric: tabular-nums; }
	.reset { margin-bottom: 0.4rem; }
</style>
