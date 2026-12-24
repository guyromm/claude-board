// Browser push sender: every few seconds, pushes each new board.attention item (board.push_due()) to the
// browsers of the humans it concerns, once. Runs as the tmux worker "push" (tmux.sh), which sources .env
// for DBURI and the VAPID keys; exits on any DB error so the restart loop reconnects.
import pg from 'pg';
import webpush from 'web-push';
import { spawn } from 'node:child_process';

const { DBURI, VAPID_PUBLIC_KEY, VAPID_PRIVATE_KEY, PUBLIC_ORIGIN } = process.env;
if (!DBURI || !VAPID_PUBLIC_KEY || !VAPID_PRIVATE_KEY) {
	console.error('push-worker: DBURI, VAPID_PUBLIC_KEY and VAPID_PRIVATE_KEY must be set (.env)');
	process.exit(1);
}
webpush.setVapidDetails(PUBLIC_ORIGIN || 'https://board.webgma.co.il', VAPID_PUBLIC_KEY, VAPID_PRIVATE_KEY);

// postgresql:///board means the local socket with peer auth (as psql reads it); node-pg would try TCP
const uri = new URL(DBURI);
const db = new pg.Client(uri.hostname ? { connectionString: DBURI }
	: { host: process.env.PGHOST || '/var/run/postgresql', database: decodeURIComponent(uri.pathname.slice(1)) });
await db.connect();
await db.query(
	`INSERT INTO board.push_config (vapid_public) VALUES ($1)
	 ON CONFLICT (singleton) DO UPDATE SET vapid_public = EXCLUDED.vapid_public`,
	[VAPID_PUBLIC_KEY]
);
console.log(new Date().toISOString(), 'push-worker up');

async function sendOne(sub, payload) {
	try {
		await webpush.sendNotification(sub, payload, { TTL: 24 * 3600, urgency: 'high' });
		await db.query('UPDATE board.push_subscription SET last_sent_at = now(), last_error = NULL WHERE endpoint = $1', [sub.endpoint]);
		return true;
	} catch (e) {
		// 404/410: the browser dropped the subscription (unsubscribed, cleared site data)
		if (e.statusCode === 404 || e.statusCode === 410) {
			await db.query('DELETE FROM board.push_subscription WHERE endpoint = $1', [sub.endpoint]);
		} else {
			await db.query('UPDATE board.push_subscription SET last_error = $2 WHERE endpoint = $1',
				[sub.endpoint, `${e.statusCode ?? ''} ${e.body || e.message}`.trim().slice(0, 500)]);
		}
		console.error(new Date().toISOString(), 'push failed', e.statusCode ?? '', e.body || e.message, sub.endpoint.slice(0, 60));
		return false;
	}
}

async function tick() {
	const { rows } = await db.query('SELECT * FROM board.push_due()');
	for (const r of rows) {
		const payload = JSON.stringify({ title: r.title, body: r.body, url: r.url, tag: r.tag });
		const ok = (await Promise.all(r.subs.map((s) => sendOne(s, payload)))).filter(Boolean).length;
		// marked as sent even when every browser failed: a broken subscription must not be retried forever
		if (r.key.startsWith('test:')) {
			await db.query('UPDATE board.push_subscription SET test_requested_at = NULL WHERE endpoint = $1', [r.subs[0].endpoint]);
		} else {
			await db.query('INSERT INTO board.push_sent (key, handle) VALUES ($1, $2) ON CONFLICT DO NOTHING', [r.key, r.handle]);
		}
		console.log(new Date().toISOString(), `${r.handle} <- ${r.key} (${ok}/${r.subs.length} browsers)`);
	}
}


// Needs-you hook (#852): if this deployment sets NEEDS_YOU_HOOK (an executable path, kept out of this repo), every
// NEW needs-you item (a task or thread escalated to the human) is handed to it as JSON on stdin:
//   {"digest": false, "items": [{"kind","ref","title","human","urgency","url","at"}]}
// Urgencies listed in NEEDS_YOU_DIGEST (e.g. "whenever") are held and handed over together once a day at
// NEEDS_YOU_DIGEST_HOUR (UTC, default 6) with "digest": true. Exit 0 = delivered; a failure is retried every
// 10 minutes, 5 times; a rate limit (429 with "retry_after") is waited out instead and never drops the item. Items older than a day when first seen (hook just enabled, or off for a while) are skipped.
const HOOK = process.env.NEEDS_YOU_HOOK || '';
const DIGEST = new Set((process.env.NEEDS_YOU_DIGEST || '').split(',').map((x) => x.trim()).filter(Boolean));
const DIGEST_HOUR = Number(process.env.NEEDS_YOU_DIGEST_HOUR ?? 6);
const ORIGIN = PUBLIC_ORIGIN || '';
const hookFails = new Map(); // key -> { n, next }

function runHook(payload, cmd = HOOK, args = []) {
	return new Promise((resolve) => {
		let out = '', err = '';
		const p = spawn(cmd, args, { stdio: ['pipe', 'pipe', 'pipe'], timeout: 60e3 });
		p.stdout.on('data', (d) => (out += d));
		p.stderr.on('data', (d) => (err += d));
		p.on('error', (e) => resolve({ ok: false, err: e.message }));
		p.on('close', (code) => resolve({ ok: code === 0, out,
			err: code === 0 ? null : `exit ${code}: ${(err + out).trim().slice(-400)}` }));
		p.stdin.end(JSON.stringify(payload));
	});
}
// the hook may print {"external_id": "..."}: the id under which a reply to this item comes back (#852/1)
function externalId(out) {
	try { const j = JSON.parse((out || '').trim().split('\n').pop() || '{}'); return j.external_id ? String(j.external_id) : null; }
	catch { return null; }
}

const item = (r) => ({ kind: r.kind, ref: r.ref, title: r.title, human: r.human, urgency: r.urgency,
	url: ORIGIN + r.path, at: r.at });

async function markHook(keys, { digest = false, ok = true, error = null, external = null } = {}) {
	await db.query(
		`INSERT INTO board.hook_sent (key, digest, ok, error, external_id) SELECT unnest($1::text[]), $2, $3, $4, $5
		 ON CONFLICT (key) DO NOTHING`,
		[keys, digest, ok, error, external]);
}

// seconds to wait if the hook failed on a rate limit (its error holds a 429 and the gateway's "retry_after"), else 0
function retryAfter(err) {
	const m = /\b429\b/.test(err || '') && /"retry_after":\s*(\d+)/.exec(err);
	return m ? Math.min(Math.max(Number(m[1]), 60), 3600) + 5 : 0;
}

async function deliver(rows, digest) {
	const keys = rows.map((r) => r.key);
	const f = hookFails.get(keys.join(' '));
	if (f && Date.now() < f.next) return;
	const res = await runHook({ digest, items: rows.map(item) });
	if (res.ok) { hookFails.delete(keys.join(' ')); await markHook(keys, { digest, external: externalId(res.out) }); }
	else if (retryAfter(res.err)) {
		// the channel's own rate limit: wait as long as it says, without using up a try (12-24: an alert was dropped after
		// five tries inside one full day's limit, #65)
		const wait = retryAfter(res.err);
		console.error(new Date().toISOString(), `needs-you hook rate-limited, next try in ${wait}s`, keys.join(' '));
		hookFails.set(keys.join(' '), { n: f?.n ?? 0, next: Date.now() + wait * 1e3 });
	} else {
		const n = (f?.n ?? 0) + 1;
		console.error(new Date().toISOString(), `needs-you hook failed (${n}/5)`, keys.join(' '), res.err);
		if (n >= 5) { hookFails.delete(keys.join(' ')); await markHook(keys, { digest, ok: false, error: res.err }); }
		else hookFails.set(keys.join(' '), { n, next: Date.now() + 600e3 });
	}
}

async function hookTick() {
	if (!HOOK) return;
	const { rows } = await db.query('SELECT * FROM board.needs_you_due()');
	if (!rows.length) return;
	const stale = rows.filter((r) => new Date(r.at) < new Date(Date.now() - 86400e3) && !hookFails.has(r.key));
	if (stale.length) await markHook(stale.map((r) => r.key), { ok: false, error: 'skipped: older than a day when first seen' });
	const fresh = rows.filter((r) => !stale.includes(r));
	for (const r of fresh.filter((r) => !DIGEST.has(r.urgency))) await deliver([r], false);
	const held = fresh.filter((r) => DIGEST.has(r.urgency));
	if (held.length && new Date().getUTCHours() === DIGEST_HOUR) await deliver(held, true);
}

// Resolved (#852/3): a delivered item (with an external_id) that no longer needs the human is handed to the hook as
//   {"resolved": [{"key", "external_id", "sent_at"}]}
// so the deployment can mark the message it sent (e.g. react 👍). Exit 0 = done (resolved_at is set); a failure is
// retried every 10 minutes, 5 times, then dropped (resolved_at set, the error logged). A hook that doesn't know
// "resolved" should exit 0 without sending anything.
let resolvedFail = { n: 0, next: 0 };
async function resolvedTick() {
	if (!HOOK || Date.now() < resolvedFail.next) return;
	const { rows } = await db.query('SELECT * FROM board.needs_you_resolved() LIMIT 20');
	if (!rows.length) return;
	const res = await runHook({ resolved: rows.map((r) => ({ key: r.key, external_id: r.external_id, sent_at: r.sent_at })) });
	if (!res.ok && ++resolvedFail.n < 5) {
		console.error(new Date().toISOString(), `needs-you resolved hook failed (${resolvedFail.n}/5)`, res.err);
		resolvedFail.next = Date.now() + 600e3;
		return;
	}
	if (!res.ok) console.error(new Date().toISOString(), 'needs-you resolved hook failed 5x, dropped', rows.length, res.err);
	resolvedFail = { n: 0, next: 0 };
	await db.query('UPDATE board.hook_sent SET resolved_at = now() WHERE key = ANY($1::text[])', [rows.map((r) => r.key)]);
	console.log(new Date().toISOString(), `needs-you resolved -> hook: ${rows.length}`);
}

// Replies (#852/1): if NEEDS_YOU_REPLIES is set (a deployment command), every minute it is run as
// `CMD poll` and prints {"replies": [{"id", "external_id", "text"}], "cursor": ...}: the human's answers to items the
// hook sent (external_id = what the hook printed). Each is entered as NEEDS_YOU_HUMAN's own answer (a thread reply,
// or a task note), once per id; then `CMD ack` gets {"cursor", "done": [{"id", "posted"}]} on stdin, to keep the
// cursor and confirm to the human (posted = null: nothing matched).
const REPLIES = process.env.NEEDS_YOU_REPLIES || '';
const HUMAN = process.env.NEEDS_YOU_HUMAN || '';
let lastReplies = 0;
async function repliesTick() {
	if (!REPLIES || !HUMAN || Date.now() - lastReplies < 60e3) return;
	lastReplies = Date.now();
	const res = await runHook({}, REPLIES, ['poll']);
	if (!res.ok) { console.error(new Date().toISOString(), 'needs-you replies poll failed', res.err); return; }
	let j; try { j = JSON.parse(res.out); } catch { console.error('needs-you replies: bad JSON'); return; }
	const done = [];
	for (const r of j.replies || []) {
		try {
			const { rows: [x] } = await db.query('SELECT board.needs_you_reply($1, $2, $3, $4) AS posted',
				[String(r.id), r.external_id == null ? null : String(r.external_id), HUMAN, r.text || '']);
			done.push({ id: r.id, posted: x.posted });
			console.log(new Date().toISOString(), `needs-you reply ${r.id} -> ${x.posted ?? 'no match'}`);
		} catch (e) {
			console.error(new Date().toISOString(), 'needs-you reply failed', r.id, e.message);
			return; // cursor not acked: retried next minute (each id is entered once)
		}
	}
	if (!(j.replies || []).length && j.cursor == null) return;
	const ack = await runHook({ cursor: j.cursor ?? null, done }, REPLIES, ['ack']);
	if (!ack.ok) console.error(new Date().toISOString(), 'needs-you replies ack failed', ack.err);
}

// first run with a hook: what needs the human already is not news; only items that arise from now on go out
if (HOOK) {
	const { rows: [{ n }] } = await db.query('SELECT count(*)::int AS n FROM board.hook_sent');
	if (!n) {
		const { rows } = await db.query('SELECT key FROM board.needs_you_due()');
		await markHook(rows.map((r) => r.key), { ok: false, error: 'baseline: open before the hook was enabled' });
		console.log(new Date().toISOString(), `needs-you hook on; ${rows.length} open items taken as baseline`);
	}
}

let lastPrune = 0;
for (;;) {
	await tick();
	await hookTick();
	await resolvedTick();
	await repliesTick();
	if (Date.now() - lastPrune > 3600e3) {
		await db.query("DELETE FROM board.push_sent WHERE sent_at < now() - interval '60 days'");
		lastPrune = Date.now();
	}
	await new Promise((r) => setTimeout(r, 5000));
}
