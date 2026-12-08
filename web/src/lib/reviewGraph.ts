// Mermaid source for the /reviews graph view (guy 12-07). Pure, so it can be tested outside the browser.
export type GR = { id: number; repo_name: string; title: string; status: string; deploy_state: string; task_path: string | null;
	task_paths: string[]; depends_on: number[]; adds?: number; dels?: number };

const gid = (p: string | null) => (p ? 't_' + p.replaceAll('/', '_') : 't_none');
// labels are HTML (htmlLabels; mermaid's DOMPurify cleans them): escape as HTML. Mermaid's own '#quot;' entities
// rendered as garbage in 12.4, and a '#name;' run in a title would be read as one, so break that pattern too.
const esc = (s: string) => s.replaceAll('&', '&amp;').replaceAll('"', '&quot;').replaceAll('<', '&lt;').replaceAll('>', '&gt;')
	.replace(/#(\w+;)/g, '#\u200b$1');
const cut = (s: string, n: number) => (s.length > n ? s.slice(0, n - 1) + '…' : s);

// the box a review sits in: its first real task. #119/N is every agent's standing code-review subtask (where
// --task usually points), so it only counts when the review names no other task.
const umbrella = (p: string) => p === '119' || p.startsWith('119/');
export const primary = (r: GR): string | null => {
	const ps = [...(r.task_path ? [r.task_path] : []), ...r.task_paths];
	return ps.find((p) => !umbrella(p)) ?? ps[0] ?? null;
};

// singles = false leaves out reviews with no arrow and no other review in their box: they add nothing a table
// doesn't show, and the graph stays readable on a phone. Returns the mermaid source and how many were left out.
// boxes: each box id (as in the SVG) -> every review id inside it, nested boxes included (click a box to select them all)
// board's pre-reviews (guy 12-08): review id -> its verdict and whether the group changed since
export type PreMark = { verdict: string; stale: boolean };
const preIcon: Record<string, string> = { approve: '✓', changes: '✎', reject: '✗', wait: '…' };
export function reviewGraph(all: GR[], titles: Record<string, string>, singles = false, pre: Record<number, PreMark> = {}):
	{ code: string; hidden: number; boxes: Record<string, number[]> } {
	const boxes: Record<string, number[]> = {};
	const linked = new Set<number>();
	for (const r of all) if (r.depends_on.length) { linked.add(r.id); for (const d of r.depends_on) linked.add(d); }
	const per = new Map<string | null, number>();
	for (const r of all) per.set(primary(r), (per.get(primary(r)) ?? 0) + 1);
	const rows = singles ? all : all.filter((r) => linked.has(r.id) || (primary(r) !== null && per.get(primary(r))! > 1));
	const shown = new Set(rows.map((r) => r.id));
	const groups = new Map<string | null, GR[]>();
	for (const r of rows) { const p = primary(r); groups.set(p, [...(groups.get(p) ?? []), r]); }
	// nest a task box inside the nearest ancestor task that has its own box
	const parentOf = (p: string): string | null => {
		const parts = p.split('/');
		for (let i = parts.length - 1; i > 0; i--) { const a = parts.slice(0, i).join('/'); if (groups.has(a)) return a; }
		return null;
	};
	const kids = new Map<string | null, string[]>();
	for (const p of groups.keys()) if (p) { const a = parentOf(p); kids.set(a, [...(kids.get(a) ?? []), p]); }
	const byPath = (a: string, b: string) => a.localeCompare(b, undefined, { numeric: true });
	// boxes biggest first (guy 12-08): a box's volume = changed lines (+adds +dels) of its reviews, nested boxes included
	const vol = new Map<string, number>();
	const volOf = (p: string): number => {
		if (!vol.has(p)) vol.set(p, (groups.get(p) ?? []).reduce((n, r) => n + (r.adds ?? 0) + (r.dels ?? 0), 0)
			+ (kids.get(p) ?? []).reduce((n, k) => n + volOf(k), 0));
		return vol.get(p)!;
	};
	const byVol = (a: string, b: string) => volOf(b) - volOf(a) || byPath(a, b);
	const out: string[] = ['flowchart LR'];
	const pend: number[] = [];
	const node = (r: GR, ind: string) => {
		const also = r.task_paths.filter((t) => t !== primary(r) && !umbrella(t));
		// repo first and prominent (guy 12-07): a task box often mixes several repos
		const lines = [`<span class='rp'>${esc(r.repo_name.replace(/^[^/]+\//, ''))}</span>`,
			`<b>!${r.id}</b> ${esc(cut(r.title, 48))}`];
		if (also.length) lines.push(`also ${also.map((t) => '#' + t).join(', ')}`);
		const pm = pre[r.id];
		if (pm) lines.push(`<span class='pv pv-${pm.verdict}'>pre-review: ${preIcon[pm.verdict] ?? ''} ${esc(pm.verdict)}${pm.stale ? ' ⟳' : ''}</span>`);
		else if (r.status === 'open') lines.push(`<span class='pv pv-none'>not pre-reviewed</span>`);
		out.push(`${ind}r${r.id}["${lines.join('<br/>')}"]:::${r.status}`);
		if (r.deploy_state === 'pending') pend.push(r.id);
	};
	const emit = (p: string, ind: string): number[] => {
		const t = titles[p];
		const ids = (groups.get(p) ?? []).map((r) => r.id);
		// the box's own pre-review state (guy 12-08: see in the graph which groups are pre-reviewed)
		const own = (groups.get(p) ?? []).filter((r) => r.status === 'open');
		const marks = own.map((r) => pre[r.id]);
		const preTxt = !own.length ? '' : marks.every((m) => !m) ? ' · ○ not pre-reviewed'
			: marks.some((m) => !m || m.stale) ? ' · ⟳ pre-review out of date' : ' · ✓ pre-reviewed';
		out.push(`${ind}subgraph ${gid(p)} ["${esc('#' + p + (t ? ' · ' + cut(t, 60) : '') + ' · ' + volOf(p).toLocaleString('en') + ' lines' + preTxt)}"]`);
		out.push(`${ind}  direction LR`);
		for (const r of groups.get(p) ?? []) node(r, ind + '  ');
		for (const k of (kids.get(p) ?? []).sort(byVol)) ids.push(...emit(k, ind + '  '));
		out.push(`${ind}end`);
		boxes[gid(p)] = ids;
		return ids;
	};
	for (const p of (kids.get(null) ?? []).sort(byVol)) emit(p, '  ');
	if (groups.has(null)) {
		out.push(`  subgraph t_none ["no task"]`, '    direction LR');
		for (const r of groups.get(null)!) node(r, '    ');
		out.push('  end');
		boxes.t_none = groups.get(null)!.map((r) => r.id);
	}
	const ghosts = new Set<number>();
	for (const r of rows) for (const d of r.depends_on) {
		if (!shown.has(d)) { if (!ghosts.has(d)) out.push(`  r${d}["!${d}"]:::ghost`); ghosts.add(d); }
		out.push(`  r${d} --> r${r.id}`);
	}
	for (const id of pend) out.push(`  class r${id} pending`);
	out.push(
		'  classDef open fill:#fff4d6,stroke:#d4a72c,color:#7a5200',
		'  classDef approved fill:#dafbe1,stroke:#4ac26b,color:#1a7f37',
		'  classDef changes fill:#ffebe9,stroke:#ff8182,color:#a40e26',
		'  classDef merged fill:#ece4ff,stroke:#a475f9,color:#5a32a3',
		'  classDef closed fill:#eaeef2,stroke:#8c959f,color:#57606a',
		'  classDef pending stroke-width:3px,stroke-dasharray:4 2',
		'  classDef ghost fill:#fff,stroke:#8c959f,stroke-dasharray:3 3,color:#57606a',
	);
	return { code: out.join('\n'), hidden: all.length - rows.length, boxes };
}
