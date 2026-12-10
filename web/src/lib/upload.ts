import { api } from '#lib/api.svelte.ts';

// base64 of a slice (450 KB, a multiple of 3, so the chunks concatenate into one valid base64 stream)
const b64 = (blob: Blob) => new Promise<string>((ok, bad) => {
	const r = new FileReader();
	r.onload = () => ok(String(r.result).replace(/^data:[^,]*,/, ''));
	r.onerror = () => bad(r.error);
	r.readAsDataURL(blob);
});
const CHUNK = 450 * 1024;

// Upload one file in chunks and seal it (private to the uploader until shared or attached). Returns its id.
export async function uploadFile(f: File, progress?: (pct: number) => void, share?: string, note?: string): Promise<string> {
	if (f.size > 50 * 1024 * 1024) throw new Error(`${f.name} is over 50 MB`);
	let id = '';
	for (let at = 0; at < Math.max(f.size, 1); at += CHUNK) {
		progress?.(Math.min(100, Math.round((at / Math.max(f.size, 1)) * 100)));
		const part = await b64(f.slice(at, at + CHUNK));
		id = id
			? (await api<string>('/rpc/file_upload', { body: { id, b64: part } })).data
			: (await api<string>('/rpc/file_upload', { body: { name: f.name, mime: f.type || 'application/octet-stream', b64: part } })).data;
	}
	await api('/rpc/file_seal', { body: { id, share: share ?? null, note: note ?? null } });
	return id;
}
