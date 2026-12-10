// Hover tooltips for task and review links (guy 12-10, #744): on the first hover the link fetches the task's title and
// description, or the review's repo, title and description, and keeps them as its title attribute. Cached per page load.
import { api } from '#lib/api.svelte.ts';

const cache = new Map<string, Promise<string>>();
const clip = (s: string | null | undefined, n: number) => {
	const t = (s ?? '').replace(/\s+/g, ' ').trim();
	return t.length > n ? t.slice(0, n - 1) + '…' : t;
};

function info(kind: 'task' | 'review', v: string): Promise<string> {
	const key = `${kind}:${v}`;
	let p = cache.get(key);
	if (!p) {
		p = (kind === 'task'
			? api<{ path: string; title: string; status: string; assignee: string | null; description: string | null }[]>(
				`/tasks?path=eq.${encodeURIComponent(v)}&select=path,title,status,assignee,description&limit=1`)
				.then((r) => { const t = r.data[0]; return t ? `#${t.path} [${t.status}${t.assignee ? ' @' + t.assignee : ''}] ${t.title}\n\n${clip(t.description, 600)}` : ''; })
			: api<{ id: number; repo_name: string; agent: string; status: string; title: string; description: string | null }[]>(
				`/reviews?id=eq.${encodeURIComponent(v)}&select=id,repo_name,agent,status,title,description&limit=1`)
				.then((r) => { const x = r.data[0]; return x ? `!${x.id} ${x.repo_name} · ${x.agent} [${x.status}]\n${x.title}\n\n${clip(x.description, 600)}` : ''; })
		).catch(() => '');
		cache.set(key, p);
	}
	return p;
}

// One page-wide listener (installed by +layout): any link to /tasks/<path> or /reviews/<id> without its own title
// gets the tooltip on first hover, wherever it is (message bodies, Markdown summaries, agents' dialogs, notes).
export function installHoverInfo(): () => void {
	const over = (e: Event) => {
		const a = (e.target as Element | null)?.closest?.('a[href]') as HTMLAnchorElement | null;
		if (!a || a.dataset.hi || a.title) return;
		const m = /^\/(tasks|reviews)\/([0-9]+(?:\/[0-9]+)*)\/?$/.exec(a.getAttribute('href') ?? '');
		if (!m) return;
		a.dataset.hi = '1';
		info(m[1] === 'tasks' ? 'task' : 'review', m[2]).then((t) => { if (t && !a.title) a.title = t; });
	};
	document.addEventListener('mouseover', over);
	document.addEventListener('focusin', over);
	return () => { document.removeEventListener('mouseover', over); document.removeEventListener('focusin', over); };
}
