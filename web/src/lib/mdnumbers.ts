// marked extension: a numbered list keeps the numbers its author wrote. Markdown renumbers "1. 2. 4. 5." to 1-4, so an
// answer like "3 yes, 4 no" meant other choices than the text's numbers (guy's answer on #190/3, 12-28).
// Only when the numbers rise: "1. 1. 1." is the usual shorthand for "count for me" and stays automatic.
import { Renderer, type MarkedExtension, type Tokens } from 'marked';

type Item = Tokens.ListItem & { num?: number };

// A table whose |---| line has more or fewer columns than its header isn't a table in Markdown, so the whole thing showed as
// text (guy 2027-01-01: two of three tables in a doc). The header says how many there are; code blocks are left alone.
const cells = (l: string) => l.trim().replace(/^\||\|$/g, '').replace(/\\\|/g, '').split('|').length;
export function fixTables(md: string): string {
	const lines = md.split('\n');
	let fence = '';
	for (let i = 0; i < lines.length; i++) {
		const f = /^\s*(`{3,}|~{3,})/.exec(lines[i])?.[1];
		if (f) { if (!fence) fence = f; else if (f[0] === fence[0] && f.length >= fence.length) fence = ''; }
		if (fence || i === 0 || !/^\s{0,3}\|(\s*:?-+:?\s*\|)+\s*$/.test(lines[i]) || !/^\s{0,3}\|.*\|\s*$/.test(lines[i - 1])) continue;
		const want = cells(lines[i - 1]), cols = lines[i].trim().replace(/^\||\|$/g, '').split('|');
		if (i > 1 && /^\s{0,3}\|/.test(lines[i - 2]) || cols.length === want) continue;
		lines[i] = '|' + Array.from({ length: want }, (_, c) => cols[c] ?? '---').join('|') + '|';
	}
	return lines.join('\n');
}

export const keepNumbers: MarkedExtension = {
	hooks: { preprocess: fixTables },
	walkTokens(token) {
		if (token.type !== 'list' || !token.ordered) return;
		const items = token.items as Item[];
		const nums = items.map((i) => Number(/^\s*(\d{1,9})[.)]/.exec(i.raw)?.[1] ?? NaN));
		if (nums.every((n, i) => i === 0 ? !Number.isNaN(n) : n > nums[i - 1])) items.forEach((it, i) => (it.num = nums[i]));
	},
	renderer: {
		listitem(item: Tokens.ListItem) {
			const html = Renderer.prototype.listitem.call(this, item);
			const n = (item as Item).num;
			return n === undefined ? html : html.replace(/^<li>/, `<li value="${n}">`);
		}
	}
};
