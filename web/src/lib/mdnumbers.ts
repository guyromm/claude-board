// marked extension: a numbered list keeps the numbers its author wrote. Markdown renumbers "1. 2. 4. 5." to 1-4, so an
// answer like "3 yes, 4 no" meant other choices than the text's numbers (guy's answer on #190/3, 12-28).
// Only when the numbers rise: "1. 1. 1." is the usual shorthand for "count for me" and stays automatic.
import { Renderer, type MarkedExtension, type Tokens } from 'marked';

type Item = Tokens.ListItem & { num?: number };

export const keepNumbers: MarkedExtension = {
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
