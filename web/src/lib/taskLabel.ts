// Which project a task belongs to, with its name and hue: the grouping and colours of /tasks (doc:systems-and-projects),
// shared with /summary (guy 12-21: summary items grouped and coloured by project, like /tasks).
import type { Task, SystemInfo } from '#lib/api.svelte.ts';

export type Label = { group: 0 | 1 | 2; name: string; hue: number };
export const GROUP = ['Projects', 'Systems', 'Operations'] as const;
export const hue = (id: number) => Math.round((id * 137.508) % 360);

export function makeLabeler(tasks: Task[], systems: SystemInfo[]) {
	const byId = new Map(tasks.map((t) => [t.id, t]));
	// each project (top-level task tree) gets its own hue, stable per root id (golden-angle spacing)
	const rootOf = (t: Task) => {
		let x = t;
		while (x.parent_id && byId.has(x.parent_id)) x = byId.get(x.parent_id)!;
		return x;
	};
	// under an umbrella task (#119/ daily commit review: one subtask per project) a task belongs to its
	// assignee's project, so it is named and coloured after the assignee instead of the umbrella
	const viaOwner = (t: Task) => rootOf(t).umbrella && rootOf(t).id !== t.id && !!t.assignee;
	const nameHue = (s: string) => [...s].reduce((h, c) => (h * 31 + c.charCodeAt(0)) % 360, 7);
	// what a task is for (doc:systems-and-projects): its nearest project node; else the system it (or an
	// ancestor) names: system work; else Operations (backups, check-ups), named after its top-level task.
	// An umbrella's subtasks (#119/ commit reviews, one per agent) go with their ASSIGNEE's work (guy 11-10): if a
	// system the agent runs serves exactly one open project (ofana-app -> ofana), that project; else the agent's
	// system, which serves several (classifier, scraper-engine: its commits touch many projects); else its handle.
	const systemOf = (t: Task) => {
		for (let x: Task | undefined = t; x; x = x.parent_id ? byId.get(x.parent_id) : undefined) if (x.system) return x.system;
		return null;
	};
	const labelOf = (t: Task): Label => {
		const p = t.project_id ? byId.get(t.project_id) : undefined;
		if (p) return { group: 0, name: p.slug ?? p.title.split(/ \(|:/)[0].trim(), hue: hue(p.id) };
		if (viaOwner(t)) {
			const a = t.assignee!;
			const mine = systems.filter((s) => s.owner === a || s.instances.some((i) => i.agent === a))
				.sort((x, y) => Number(y.owner === a) - Number(x.owner === a));
			const open = (id: number) => { const p = byId.get(id); return !!p && p.status !== 'done' && p.status !== 'cancelled'; };
			for (const s of mine) {
				const ps = s.projects.filter((p) => open(p.id));
				if (ps.length === 1) { const p = byId.get(ps[0].id)!; return { group: 0, name: p.slug ?? p.title.split(/ \(|:/)[0].trim(), hue: hue(p.id) }; }
			}
			const sys = mine[0]?.slug ?? t.assignee_system;
			if (sys) return { group: 1, name: sys, hue: nameHue(sys) };
			return { group: 2, name: a, hue: nameHue(a) };
		}
		const sys = systemOf(t);
		if (sys) return { group: 1, name: sys, hue: nameHue(sys) };
		const r = rootOf(t);
		return { group: 2, name: r.title.split(/ \(|:|,/)[0].trim(), hue: hue(r.id) };
	};

	return { rootOf, labelOf };
}

export type Block = { md: string; group?: { name: string; hue: number | null } };
/** splits a summary's Markdown: inside each ## section, list items grouped by the project of the first task they link */
export function groupByProject(text: string, label: (path: string) => Label | null): Block[] {
	const out: Block[] = [];
	let plain: string[] = [];
	let items: string[][] = [];
	const flushItems = () => {
		if (!items.length) return;
		const groups = new Map<string, { hue: number | null; order: number; lines: string[] }>();
		for (const it of items) {
			const m = it.join('\n').match(/\/tasks\/(\d+(?:\/\d+)*)/);
			const l = m ? label(m[1]) : null;
			const key = l ? l.name : 'Other';
			const g = groups.get(key) ?? { hue: l ? l.hue : null, order: l ? groups.size : 1e9, lines: [] };
			g.lines.push(...it); groups.set(key, g);
		}
		for (const [name, g] of [...groups].sort((a, b) => a[1].order - b[1].order)) out.push({ md: g.lines.join('\n'), group: { name, hue: g.hue } });
		items = [];
	};
	const flushPlain = () => { if (plain.length) { out.push({ md: plain.join('\n') }); plain = []; } };
	let inSection = false;
	for (const line of text.split('\n')) {
		if (/^#{1,6}\s/.test(line)) { flushItems(); plain.push(line); inSection = /^##\s/.test(line); continue; }
		if (inSection && /^[-*]\s/.test(line)) { flushPlain(); items.push([line]); continue; }
		if (inSection && items.length && /^\s+\S/.test(line)) { items[items.length - 1].push(line); continue; }
		if (inSection && !line.trim() && items.length) continue;
		flushItems(); plain.push(line);
	}
	flushItems(); flushPlain();
	return out;
}

const hex = (h: number, s: number, l: number) => {
	// hsl -> #rrggbb (mermaid `style` lines split on commas, so no hsl(...) there)
	s /= 100; l /= 100;
	const f = (n: number) => { const k = (n + h / 30) % 12; const c = l - s * Math.min(l, 1 - l) * Math.max(-1, Math.min(k - 3, 9 - k, 1)); return Math.round(c * 255).toString(16).padStart(2, '0'); };
	return `#${f(0)}${f(8)}${f(4)}`;
};
/** the summary DIAGRAM grouped by project (guy 12-21): every node whose `click` line links a task moves into a subgraph
 *  titled and tinted like that project on /tasks; nodes without a task link stay outside; edges and classes untouched */
export function groupGraph(src: string, label: (path: string) => Label | null, reviewTask: Map<number, string> = new Map()): string {
	const lines = src.split('\n');
	const nodeOf = new Map<string, Label>();
	for (const l of lines) {
		const m = l.match(/^\s*click\s+([A-Za-z]\w*)\s+href\s+"[^"]*\/(tasks|reviews)\/(\d+(?:\/\d+)*)/);
		const path = !m ? null : m[2] === 'tasks' ? m[3] : reviewTask.get(Number(m[3])) ?? null;
		if (m && path) { const lb = label(path); if (lb) nodeOf.set(m[1], lb); }
	}
	if (!nodeOf.size) return src;
	const groups = new Map<string, { hue: number; defs: string[] }>();
	const rest: string[] = [];
	let header = -1;
	lines.forEach((l, i) => {
		if (header < 0 && /^\s*(flowchart|graph)\b/.test(l)) { header = i; rest.push(l); return; }
		const x = l.trim().match(/^([A-Za-z]\w*)\s*[\[\(\{]/);
		const lb = x && !/-->|---|==>|-\.->/.test(l) && !/^(click|classDef|class|style|subgraph|end)\b/.test(l.trim()) ? nodeOf.get(x[1]) : undefined;
		if (!lb) { rest.push(l); return; }
		const g = groups.get(lb.name) ?? { hue: lb.hue, defs: [] };
		g.defs.push('    ' + l.trim()); groups.set(lb.name, g);
	});
	if (header < 0 || !groups.size) return src;
	const sub: string[] = [];
	let i = 0;
	for (const [name, g] of groups) {
		const id = `pg_${i++}`;
		sub.push(`  subgraph ${id} ["${name.replace(/"/g, "'")}"]`, ...g.defs, '  end',
			`  style ${id} fill:${hex(g.hue, 65, 96)},stroke:${hex(g.hue, 65, 45)},stroke-width:2px,color:${hex(g.hue, 65, 25)}`);
	}
	rest.splice(1, 0, ...sub);
	return rest.join('\n');
}
/** review ids a diagram's click lines link (their task decides the box's project) */
export const graphReviews = (src: string) => [...src.matchAll(/^\s*click\s+[A-Za-z]\w*\s+href\s+"[^"]*\/reviews\/(\d+)/gm)].map((m) => Number(m[1]));
