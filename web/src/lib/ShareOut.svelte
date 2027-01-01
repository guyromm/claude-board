<script lang="ts">
	// Open this one file or doc to an outside person, by email (guy 2027-01-01, #198/2/3): they sign in through auth and see only it.
	// For signed-in people (admins) only; the database refuses agents. Links go out by hand: the board writes to nobody.
	import { api, ago, session } from '#lib/api.svelte.ts';
	let { file, doc, version }: { file?: string; doc?: string; version?: number } = $props();
	type Share = { id: string; email: string; doc_version: number | null; created_at: string; last_opened_at: string | null; opens: number };
	let list = $state<Share[]>([]);
	let open = $state(false); // opened once when something is shared already; from then on only by a click
	let email = $state(''), msg = $state(''), error = $state(''), busy = $state(false), copied = $state('');
	const load = () => api<Share[]>(`/shares?revoked_at=is.null&${file ? `file_id=eq.${file}` : `doc=eq.${doc}`}&order=created_at&select=id,email,doc_version,created_at,last_opened_at,opens`).then((r) => (list = r.data));
	$effect(() => { void [file, doc]; if (session.current?.is_admin) load().then((l) => { if (l.length) open = true; }).catch((e) => (error = e.message)); });
	// suggestions: people who have a sign-in at auth, and everyone something was shared with before
	type Person = { email: string; name?: string };
	let people = $state.raw<Person[]>([]), asked = false;
	async function suggest() {
		if (asked) return;
		asked = true;
		const [known, before] = await Promise.all([
			fetch('/auth/people', { cache: 'no-store' }).then((r) => (r.ok ? r.json() : [])).catch(() => []) as Promise<Person[]>,
			api<Person[]>('/shares?select=email&order=email').then((r) => r.data).catch(() => [] as Person[])
		]);
		const all = new Map<string, Person>();
		for (const p of [...before, ...known]) all.set(p.email.toLowerCase(), p);
		people = [...all.values()].sort((a, b) => (a.name || a.email).localeCompare(b.name || b.email));
	}
	const link = (s: Share) => `${location.origin}/shared/${s.id}`;
	// the person's sign-in at auth: given with the first share, taken back with the last
	async function signIn(person: string, remove: boolean) {
		const r = await fetch('/auth/share', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ email: person, remove }) });
		if (!r.ok) throw new Error((await r.json().catch(() => null))?.error ?? 'the sign-in service did not answer');
		return (await r.json()).result as string;
	}
	async function run(f: () => Promise<void>) {
		busy = true; error = msg = '';
		try { await f(); } catch (e) { error = (e as Error).message; }
		busy = false; load().catch(() => {});
	}
	const add = () => run(async () => {
		const s = (await api<{ id: string; email: string }>('/rpc/share_add', { body: { person: email, ...(file ? { file } : { doc }) } })).data;
		email = '';
		try { await signIn(s.email, false); msg = `${s.email} can open it by signing in with Google. Send them the link below.`; }
		catch (e) { throw new Error(`${s.email} is on the list, but can't sign in yet: ${(e as Error).message}. Add them again to retry.`); }
	});
	const remove = (s: Share) => run(async () => {
		if (!confirm(`${s.email} can't open this any more?`)) return;
		const r = (await api<{ email: string; left: number }>('/rpc/share_remove', { body: { id: s.id } })).data;
		msg = `Withdrawn: ${r.email} can't open this any more.`;
		if (!r.left) await signIn(r.email, true).catch(() => {}); // nothing is shared with them any more, so the sign-in opens nothing either way
	});
	const copy = async (s: Share) => { await navigator.clipboard.writeText(link(s)); copied = s.id; setTimeout(() => (copied = ''), 2000); };
</script>

{#if session.current?.is_admin}
	<details class="share" bind:open>
		<summary>Share with someone outside{list.length ? ` (${list.length})` : ''}</summary>
		<form onsubmit={(e) => { e.preventDefault(); add(); }}>
			<input type="email" required list="share-people" autocomplete="off" onfocus={suggest} bind:value={email} placeholder="The address they use with Google" disabled={busy} />
			<datalist id="share-people">{#each people as p (p.email)}<option value={p.email}>{p.name ?? ''}</option>{/each}</datalist>
			<button disabled={busy || !email}>Share</button>
		</form>
		<p class="muted">They sign in with Google, with exactly this address, and see only {file ? 'this file' : 'this doc and its attached files, as they are now'}, nothing else of the board.</p>
		{#if msg}<p>{msg}</p>{/if}{#if error}<p class="error">{error}</p>{/if}
		{#each list as s (s.id)}
			<div class="one"><b>{s.email}</b>
				<span class="muted">{s.opens ? `opened ${s.opens}×, last ${ago(s.last_opened_at!)}` : 'not opened yet'}{#if s.doc_version && version && s.doc_version < version} · sees version {s.doc_version}; share again for version {version}{/if}</span>
				<a href={link(s)} target="_blank" rel="noopener">their link</a>
				<button type="button" onclick={() => copy(s)}>{copied === s.id ? 'Copied' : 'Copy link'}</button>
				<button type="button" onclick={() => remove(s)} disabled={busy}>Withdraw</button>
			</div>
		{/each}
	</details>
{/if}

<style>
	.share { margin: 0.5rem 0 0.9rem; font-size: 0.9rem; }
	summary { cursor: pointer; font-weight: 600; }
	form, .one { display: flex; flex-wrap: wrap; gap: 0.4rem 0.7rem; align-items: center; margin: 0.5rem 0; }
	input { max-width: 320px; flex: 1 1 200px; }
	button { padding: 0.25rem 0.7rem; }
	p { margin: 0.3rem 0; }
	@media print { .share { display: none; } }
</style>
