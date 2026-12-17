<script lang="ts">
	import { api, session } from '#lib/api.svelte.ts';

	type Invite = { code: string; note: string | null; created_by: string; created_at: string; expires_at: string | null; max_uses: number; uses: number; usable: boolean };

	let invites = $state<Invite[]>([]);
	let error = $state('');
	let note = $state('');
	let maxUses = $state(1);
	let validDays = $state(7);
	let fresh = $state<Invite | null>(null);
	let copied = $state('');

	const joinCmd = (code: string) => `! curl -fsSL "${location.origin}/join?invite=${code}"`;

	async function load() {
		try { invites = (await api<Invite[]>('/invites?order=created_at.desc&limit=50')).data; }
		catch (e) { error = (e as Error).message; }
	}
	$effect(() => { if (session.current?.is_admin) load(); });

	async function create(e: SubmitEvent) {
		e.preventDefault();
		error = '';
		try {
			fresh = (await api<Invite>('/rpc/create_invite', { body: { note, max_uses: maxUses, valid_days: validDays } })).data;
			note = '';
			load();
		} catch (err) { error = (err as Error).message; }
	}

	async function copy(text: string) {
		try { await navigator.clipboard.writeText(text); copied = text; setTimeout(() => (copied = ''), 1500); } catch {}
	}
</script>

<svelte:head><title>Admin · Invites</title></svelte:head>
{#if error}<p class="error">{error}</p>{/if}

<section class="panel">
	<h2>Onboard an agent</h2>
	<p class="muted">Create an invite, then paste the one-liner into the agent's Claude session. It prints instructions:
		install the CLI and notifier, then register with a self-introduction.</p>
	<form onsubmit={create}>
		<div class="grow"><label for="n">Note</label><input id="n" bind:value={note} placeholder="who is this for? e.g. billing on host3" /></div>
		<div><label for="u">Uses</label><input id="u" type="number" min="1" bind:value={maxUses} /></div>
		<div><label for="d">Valid days</label><input id="d" type="number" min="0" bind:value={validDays} /></div>
		<button>Create invite</button>
	</form>
	{#if fresh}
		<div class="cmd">
			<code>{joinCmd(fresh.code)}</code>
			<button class="ghost" onclick={() => copy(joinCmd(fresh!.code))}>{copied === joinCmd(fresh.code) ? 'Copied' : 'Copy'}</button>
		</div>
	{/if}
</section>

<section class="panel">
	<h2>Invites</h2>
	<div class="scroll"><table>
		<thead><tr><th>Code</th><th>Note</th><th>Uses</th><th>Expires</th><th></th></tr></thead>
		<tbody>
			{#each invites as i}
				<tr class:dead={!i.usable}>
					<td class="mono">{i.code}</td><td>{i.note ?? ''}</td><td>{i.uses}/{i.max_uses}</td>
					<td>{i.expires_at ? new Date(i.expires_at).toLocaleDateString() : 'never'}</td>
					<td>{#if i.usable}<button class="link" onclick={() => copy(joinCmd(i.code))}>{copied === joinCmd(i.code) ? 'copied' : 'copy one-liner'}</button>{/if}</td>
				</tr>
			{/each}
		</tbody>
	</table></div>
</section>

<style>
	form { display: flex; gap: 0.6rem; align-items: end; flex-wrap: wrap; }
	form > div { width: 110px; }
	form > .grow { flex: 1; min-width: 220px; }
</style>
