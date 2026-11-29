// Syntax highlighting for the review diffs (guy 11-29). Each diff line is highlighted on its own: multi-line constructs
// (block comments, template strings) aren't tracked across lines, which is the usual trade-off of line-based diff views.
// highlight.js escapes the text, so the output is safe for {@html}.
import hljs from 'highlight.js/lib/core';
import bash from 'highlight.js/lib/languages/bash';
import c from 'highlight.js/lib/languages/c';
import cpp from 'highlight.js/lib/languages/cpp';
import css from 'highlight.js/lib/languages/css';
import dockerfile from 'highlight.js/lib/languages/dockerfile';
import go from 'highlight.js/lib/languages/go';
import ini from 'highlight.js/lib/languages/ini';
import java from 'highlight.js/lib/languages/java';
import javascript from 'highlight.js/lib/languages/javascript';
import json from 'highlight.js/lib/languages/json';
import kotlin from 'highlight.js/lib/languages/kotlin';
import lua from 'highlight.js/lib/languages/lua';
import makefile from 'highlight.js/lib/languages/makefile';
import markdown from 'highlight.js/lib/languages/markdown';
import nginx from 'highlight.js/lib/languages/nginx';
import perl from 'highlight.js/lib/languages/perl';
import php from 'highlight.js/lib/languages/php';
import python from 'highlight.js/lib/languages/python';
import ruby from 'highlight.js/lib/languages/ruby';
import rust from 'highlight.js/lib/languages/rust';
import scss from 'highlight.js/lib/languages/scss';
import sql from 'highlight.js/lib/languages/sql';
import swift from 'highlight.js/lib/languages/swift';
import typescript from 'highlight.js/lib/languages/typescript';
import xml from 'highlight.js/lib/languages/xml';
import yaml from 'highlight.js/lib/languages/yaml';

const LANGS = { bash, c, cpp, css, dockerfile, go, ini, java, javascript, json, kotlin, lua, makefile, markdown, nginx, perl,
	php, python, ruby, rust, scss, sql, swift, typescript, xml, yaml };
for (const [name, def] of Object.entries(LANGS)) hljs.registerLanguage(name, def);

const BY_EXT: Record<string, string> = {
	sh: 'bash', bash: 'bash', zsh: 'bash', c: 'c', h: 'c', cc: 'cpp', cpp: 'cpp', hpp: 'cpp', css: 'css', go: 'go',
	ini: 'ini', toml: 'ini', conf: 'ini', cfg: 'ini', env: 'ini', java: 'java', js: 'javascript', mjs: 'javascript',
	cjs: 'javascript', jsx: 'javascript', json: 'json', kt: 'kotlin', lua: 'lua', mk: 'makefile', md: 'markdown',
	pl: 'perl', php: 'php', py: 'python', rb: 'ruby', rs: 'rust', scss: 'scss', sql: 'sql', swift: 'swift',
	ts: 'typescript', tsx: 'typescript', mts: 'typescript', svelte: 'xml', html: 'xml', htm: 'xml', xml: 'xml',
	svg: 'xml', vue: 'xml', yml: 'yaml', yaml: 'yaml'
};
const BY_NAME: Record<string, string> = { Dockerfile: 'dockerfile', Makefile: 'makefile', 'nginx.conf': 'nginx', '.env': 'ini',
	'.gitignore': 'bash', crontab: 'bash' };

/** The highlight.js language for a file path, or null (plain text). */
export function langOf(path: string): string | null {
	const base = path.split('/').pop() ?? path;
	if (BY_NAME[base]) return BY_NAME[base];
	if (/\.(VIEW|FUNCTION|TABLE|TRIGGER|SEQUENCE|TYPE|INDEX)\.sql$/i.test(base)) return 'sql';
	const ext = base.includes('.') ? base.split('.').pop()!.toLowerCase() : '';
	return BY_EXT[ext] ?? null;
}

const cache = new Map<string, string>();
/** Highlighted HTML for one line or segment (escaped), or null when the file has no known language. */
export function hl(text: string, lang: string | null): string | null {
	if (!lang || text.length > 2000) return null;
	const k = lang + '\u0000' + text;
	let v = cache.get(k);
	if (v === undefined) {
		try { v = hljs.highlight(text, { language: lang, ignoreIllegals: true }).value; } catch { v = ''; }
		if (cache.size > 20000) cache.clear();
		cache.set(k, v);
	}
	return v || null;
}
