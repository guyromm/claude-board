<script lang="ts">
	import { goto } from '$app/navigation';
	import { page } from '$app/state';
	import { api, ago, session } from '#lib/api.svelte.ts';
	import { every, REFRESH_MS } from '#lib/poll.ts';

	// Files stored in the board's DB (guy 12-09, #712): private to the uploader + admins unless shared with
	// named agents or 'all'. Agents use `board file put/get`; later they become attachments to messages and docs.
	type FileRow = { id: string; name: string; mime: string; size: number; sha256: string; note: string | null; shared_with: string[]; uploaded_by: string; created_at: string };
	let files = $state<FileRow[]>([]);
	let error = $state('');
	let filter = $state('');
	let share = $state('');
	let note = $state('');
	let busy = $state('');
	let picker: HTMLInputElement;
	const load = () =>
		api<FileRow[]>('/files?select=id,name,mime,size,sha256,note,shared_with,uploaded_by,created_at&order=created_at.desc')
			.then((r) => (files = r.data)).catch((e) => (error = e.message));
	$effect(() => { load(); return every(REFRESH_MS, load, ['file']); });
	const shown = $derived(files.filter((f) => !filter || `${f.name} ${f.uploaded_by} ${f.note ?? ''} ${f.shared_with.join(' ')}`.toLowerCase().includes(filter.toLowerCase())));
	const size = (n: number) => (n < 1024 ? `${n} B` : n < 1048576 ? `${(n / 1024).toFixed(0)} KB` : `${(n / 1048576).toFixed(1)} MB`);
	const mine = (f: FileRow) => f.uploaded_by === session.current?.handle || session.current?.is_admin;

	// base64 of a slice (450 KB, a multiple of 3, so the chunks concatenate into one valid base64 stream)
	const b64 = (blob: Blob) => new Promise<string>((ok, bad) => {
		const r = new FileReader();
		r.onload = () => ok(String(r.result).replace(/^data:[^,]*,/, ''));
		r.onerror = () => bad(r.error);
		r.readAsDataURL(blob);
	});
	const CHUNK = 450 * 1024;
	async function upload(list: FileList | null) {
		if (!list?.length) return;
		error = '';
		try {
			for (const f of Array.from(list)) {
				if (f.size > 50 * 1024 * 1024) throw new Error(`${f.name} is over 50 MB`);
				let id = '';
				for (let at = 0; at < Math.max(f.size, 1); at += CHUNK) {
					busy = `Uploading ${f.name}: ${Math.min(100, Math.round((at / Math.max(f.size, 1)) * 100))}%`;
					const part = await b64(f.slice(at, at + CHUNK));
					id = id
						? (await api<string>('/rpc/file_upload', { body: { id, b64: part } })).data
						: (await api<string>('/rpc/file_upload', { body: { name: f.name, mime: f.type || 'application/octet-stream', b64: part } })).data;
				}
				await api('/rpc/file_seal', { body: { id, share, note } });
			}
			note = '';
		} catch (e) { error = (e as Error).message; }
		busy = '';
		if (picker) picker.value = '';
		load();
	}
	async function download(f: FileRow) {
		busy = `Downloading ${f.name}…`;
		try {
			const r = await api<{ b64: string; mime: string; name: string }>('/rpc/file_get', { body: { id: f.id } });
			const bin = atob(r.data.b64);
			const u8 = new Uint8Array(bin.length);
			for (let i = 0; i < bin.length; i++) u8[i] = bin.charCodeAt(i);
			const url = URL.createObjectURL(new Blob([u8], { type: r.data.mime }));
			const a = document.createElement('a');
			a.href = url; a.download = r.data.name; a.click();
			setTimeout(() => URL.revokeObjectURL(url), 60_000);
		} catch (e) { error = (e as Error).message; }
		busy = '';
	}
	async function reshare(f: FileRow) {
		const v = prompt(`Share "${f.name}" with (handles, comma separated; "all" = everyone; empty = private):`, f.shared_with.join(', '));
		if (v === null) return;
		try { await api('/rpc/file_share', { body: { id: f.id, share: v } }); load(); } catch (e) { error = (e as Error).message; }
	}
	async function remove(f: FileRow) {
		if (!confirm(`Delete "${f.name}" for good?`)) return;
		try { await api('/rpc/file_delete', { body: { id: f.id } }); load(); } catch (e) { error = (e as Error).message; }
	}
	// older links: /files#ID opens that file's own page
	$effect(() => { const id = page.url.hash.slice(1); if (/^[0-9a-f-]{36}$/.test(id)) goto(`/files/${id}`, { replace: true }); });
</script>

<div class="head">
	<h1>Files <span class="muted">{files.length}</span></h1>
	<input data-filter title="/" bind:value={filter} placeholder="Filter by name, uploader, note…" />
</div>
<div class="panel up">
	<input type="file" multiple bind:this={picker} onchange={(e) => upload((e.currentTarget as HTMLInputElement).files)} disabled={!!busy} />
	<input bind:value={share} placeholder="Share with (handles, or all); empty = private" />
	<input bind:value={note} placeholder="Note (optional)" />
	<div class="muted small">Up to 50 MB each, stored in the board's database. Private to you and the admins unless shared.</div>
</div>
{#if busy}<p class="muted">{busy}</p>{/if}
{#if error}<p class="error">{error}</p>{/if}
{#if !files.length && !error}<p class="muted">No files yet. Upload one above, or from a shell: <code>board file put PATH</code>.</p>{/if}
<ul class="list">
	{#each shown as f (f.id)}
		<li class="panel" id={f.id}>
			<a class="title" href="/files/{f.id}">{f.name}</a>
			<div class="muted small">
				{size(f.size)} · {f.mime} · by {f.uploaded_by} · {ago(f.created_at)}
				· {f.shared_with.length ? `shared with ${f.shared_with.join(', ')}` : 'private'}
				· <span class="mono" title="sha256 {f.sha256}">{f.id.slice(0, 8)}</span>
			</div>
			{#if f.note}<div class="small">{f.note}</div>{/if}
				<div class="small acts">
					<button class="link" onclick={() => download(f)}>Download</button>
			{#if mine(f)}
					<button class="link" onclick={() => reshare(f)}>Share…</button>
					<button class="link danger" onclick={() => remove(f)}>Delete</button>
			{/if}
				</div>
		</li>
	{/each}
</ul>

<style>
	.head { display: flex; gap: 1rem; align-items: baseline; flex-wrap: wrap; margin-bottom: 1rem; }
	.head h1 { margin: 0; }
	.head input { max-width: 360px; }
	.up { padding: 0.7rem 0.9rem; display: grid; gap: 0.4rem; margin-bottom: 1rem; }
	.list { list-style: none; padding: 0; margin: 0; display: grid; gap: 0.5rem; }
	.list li { padding: 0.7rem 0.9rem; display: grid; gap: 0.2rem; }
	.title { font-weight: 600; text-align: left; }
	.small { font-size: 0.8rem; }
	.link { background: none; border: 0; padding: 0; color: var(--link, #36c); cursor: pointer; font: inherit; }
	.acts { display: flex; gap: 1rem; }
	.danger { color: var(--error, #c33); }
</style>
