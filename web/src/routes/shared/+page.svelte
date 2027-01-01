<script lang="ts">
	// Everything shared with the signed-in outside person; for an admin: who outside got what (#198/2/3).
	import { api, session, fmtTime } from '#lib/api.svelte.ts';
	import { NotSignedIn, shared, signInHref } from '#lib/shared.ts';
	import type { Cell, Sheet } from '#lib/sheet.ts';
	import SheetTable from '#lib/SheetTable.svelte';
	type Row = { email: string; title: string; file_id: string | null; doc: string | null; shared_by: string; created_at: string; last_opened_at: string | null; opens: number; revoked_at: string | null };
	let list = $state<{ id: string; title: string }[] | null>(null);
	let all = $state.raw<Sheet | null>(null);
	let error = $state(''), out = $state(false);
	const day = (t: string | null): Cell => ({ v: t ? fmtTime(t) : '', n: t ? +new Date(t) : undefined });
	$effect(() => {
		if (session.current?.is_admin) api<Row[]>('/shares?order=created_at.desc').then((r) => (all = { name: '', rows: [['Person', 'What', 'Shared by', 'Shared', 'Opened', 'Last opened', 'Withdrawn'].map((v) => ({ v })),
			...r.data.map((s): Cell[] => [{ v: s.email }, { v: s.title, href: location.origin + (s.file_id ? `/files/${s.file_id}` : `/docs/${s.doc}`) }, { v: s.shared_by }, day(s.created_at), { v: String(s.opens), n: s.opens }, day(s.last_opened_at), day(s.revoked_at)])] })).catch((e) => (error = e.message));
		else shared<{ id: string; title: string }[]>('shared_list').then((r) => (list = r)).catch((e) => (e instanceof NotSignedIn ? (out = true) : (error = e.message)));
	});
</script>

{#if all}<h1>Shared outside the board</h1>
	{#if all.rows.length > 1}<SheetTable sheet={all} />{:else}<p class="muted">Nothing is shared with anyone outside. Share from a file's or a doc's page.</p>{/if}
{:else}<h1>Shared with you</h1>
	{#if out}<p><a href={signInHref()} data-sveltekit-reload>Sign in</a> to see what was shared with you.</p>
	{:else if error}<p class="error">{error}</p>
	{:else if list}{#each list as s}<p><a href="/shared/{s.id}">{s.title}</a></p>{:else}<p class="muted">Nothing is shared with you at the moment.</p>{/each}{/if}
{/if}
