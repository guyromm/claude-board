// Reads an Excel file (.xlsx) in the browser, without a library: an .xlsx is a zip of small XML files. Values only, as a
// reader sees them: text, numbers with the cell's percent/thousands format, links. No formulas are run.
export type Cell = { v: string; n?: number; href?: string };
export type Sheet = { name: string; rows: Cell[][] };
const MAX = 40_000_000; // unpacked bytes per part: a small file that unpacks to gigabytes is refused

async function unzip(u8: Uint8Array): Promise<(name: string) => Promise<string | null>> {
	const dv = new DataView(u8.buffer, u8.byteOffset, u8.byteLength), parts = new Map<string, { at: number; size: number; how: number }>();
	let e = u8.length - 22;
	while (e >= 0 && dv.getUint32(e, true) !== 0x06054b50) e--;
	if (e < 0) throw new Error('not an .xlsx file');
	let p = dv.getUint32(e + 16, true);
	for (let i = dv.getUint16(e + 10, true); i > 0; i--) {
		const n = dv.getUint16(p + 28, true);
		parts.set(new TextDecoder().decode(u8.subarray(p + 46, p + 46 + n)), { how: dv.getUint16(p + 10, true), size: dv.getUint32(p + 20, true), at: dv.getUint32(p + 42, true) });
		p += 46 + n + dv.getUint16(p + 30, true) + dv.getUint16(p + 32, true);
	}
	return async (name) => {
		const f = parts.get(name);
		if (!f) return null;
		const from = f.at + 30 + dv.getUint16(f.at + 26, true) + dv.getUint16(f.at + 28, true), raw = u8.slice(from, from + f.size);
		if (f.how === 0) return new TextDecoder().decode(raw);
		const rd = new Blob([raw]).stream().pipeThrough(new DecompressionStream('deflate-raw')).getReader(), td = new TextDecoder();
		let out = '', got = 0;
		for (;;) {
			const { done, value } = await rd.read();
			if (done) return out + td.decode();
			if ((got += value.length) > MAX) { rd.cancel(); throw new Error('too large to show here'); }
			out += td.decode(value, { stream: true });
		}
	};
}

const xml = (s: string | null) => new DOMParser().parseFromString(s ?? '<x/>', 'application/xml');
const all = (d: Document | Element, tag: string) => Array.from(d.getElementsByTagNameNS('*', tag));
const text = (el: Element) => all(el, 't').filter((t) => t.parentElement?.localName !== 'rPh').map((t) => t.textContent ?? '').join('');
const col = (ref: string) => [...ref.replace(/\d+$/, '')].reduce((n, c) => n * 26 + c.charCodeAt(0) - 64, 0) - 1;
const rels = (d: Document) => new Map(all(d, 'Relationship').map((r) => [r.getAttribute('Id') ?? '', r.getAttribute('Target') ?? '']));
const rid = (el: Element) => Array.from(el.attributes).find((a) => a.localName === 'id' && a.prefix)?.value ?? '';

function show(n: number, fmt: string): string {
	if (/%/.test(fmt)) return (n * 100).toFixed(/0\.(0+)%/.exec(fmt)?.[1].length ?? 0) + '%';
	if (/[ymd]/i.test(fmt.replace(/"[^"]*"|\[[^\]]*\]/g, '')) && n > 0) {
		const d = new Date(Math.round((n - 25569) * 86400_000)).toISOString();
		return n % 1 ? d.slice(0, 16).replace('T', ' ') : d.slice(0, 10);
	}
	return n.toLocaleString('en-US', { maximumFractionDigits: /0\.(0+)/.exec(fmt)?.[1].length ?? (fmt === 'General' ? 6 : 0), useGrouping: /,/.test(fmt) });
}
const BUILTIN: Record<number, string> = { 1: '0', 2: '0.00', 3: '#,##0', 4: '#,##0.00', 9: '0%', 10: '0.00%', 14: 'yyyy-mm-dd', 15: 'd-mmm-yy', 16: 'd-mmm', 17: 'mmm-yy', 22: 'yyyy-mm-dd h:mm' };

export async function readSheets(u8: Uint8Array, maxRows = 5000): Promise<Sheet[]> {
	const part = await unzip(u8);
	const [book, bookRels, strings, styles] = (await Promise.all(['xl/workbook.xml', 'xl/_rels/workbook.xml.rels', 'xl/sharedStrings.xml', 'xl/styles.xml'].map(part))).map(xml);
	const shared = all(strings, 'si').map(text), target = rels(bookRels);
	const custom = new Map(all(styles, 'numFmt').map((f) => [Number(f.getAttribute('numFmtId')), f.getAttribute('formatCode') ?? '']));
	const fmts = all(styles, 'cellXfs').flatMap((x) => Array.from(x.children)).map((x) => { const id = Number(x.getAttribute('numFmtId') ?? 0); return custom.get(id) ?? BUILTIN[id] ?? 'General'; });
	const out: Sheet[] = [];
	for (const s of all(book, 'sheet')) {
		const t = (target.get(rid(s)) ?? '').replace(/^\/?(xl\/)?/, '');
		const d = xml(await part('xl/' + t)), links = rels(xml(await part('xl/' + t.replace(/([^/]+)$/, '_rels/$1.rels'))));
		const href = new Map(all(d, 'hyperlink').map((h) => [h.getAttribute('ref') ?? '', links.get(rid(h)) ?? '']));
		const rows = all(d, 'row').slice(0, maxRows).map((r) => {
			const cells: Cell[] = [];
			all(r, 'c').forEach((c, i) => {
				const ref = c.getAttribute('r') ?? '', kind = c.getAttribute('t'), v = all(c, 'v')[0]?.textContent ?? '', at = ref ? col(ref) : i;
				const cell: Cell = kind === 'inlineStr' ? { v: text(c) } : kind === 's' ? { v: shared[Number(v)] ?? '' } : kind === 'b' ? { v: v === '1' ? 'yes' : 'no' }
					: kind || v === '' ? { v } : { n: Number(v), v: show(Number(v), fmts[Number(c.getAttribute('s') ?? 0)] ?? 'General') };
				const h = href.get(ref);
				if (h && /^https?:\/\//i.test(h)) cell.href = h;
				if (at < 500) cells[at] = cell;
			});
			return Array.from(cells, (c) => c ?? { v: '' });
		});
		out.push({ name: s.getAttribute('name') ?? '', rows });
	}
	return out;
}

/** comma- or tab-separated text as one sheet (quotes as in Excel's export) */
export function readCsv(s: string, maxRows = 5000): Sheet[] {
	const head = s.slice(0, s.indexOf('\n') + 1 || undefined), sep = head.includes('\t') ? '\t' : head.split(';').length > head.split(',').length ? ';' : ',';
	const rows: Cell[][] = []; let row: Cell[] = [], f = '', q = false;
	const cell = () => { const n = f.trim() !== '' && /^-?\d+(\.\d+)?$/.test(f.trim()) ? Number(f) : undefined; row.push({ v: f, n, href: /^https?:\/\/\S+$/.test(f) ? f : undefined }); f = ''; };
	for (let i = s.charCodeAt(0) === 0xfeff ? 1 : 0; i < s.length && rows.length < maxRows; i++) {
		const c = s[i];
		if (q) { if (c !== '"') f += c; else if (s[i + 1] === '"') { f += c; i++; } else q = false; }
		else if (c === '"' && f === '') q = true;
		else if (c === sep) cell();
		else if (c === '\n') { cell(); rows.push(row); row = []; }
		else if (c !== '\r') f += c;
	}
	if (f || row.length) { cell(); rows.push(row); }
	return [{ name: '', rows }];
}
