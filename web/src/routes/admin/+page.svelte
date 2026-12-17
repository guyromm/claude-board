<script lang="ts">
	import { api, ago, session, type Agent } from '#lib/api.svelte.ts';
	import { page } from '$app/state';
	import { goto } from '$app/navigation';
	import { EVERY, pick, getThrottles, setAgentNudge, type Throttles } from '#lib/throttles.ts';

	// links from the short-lived ?tab= version (12-17) go to the real routes
	$effect(() => { const t = page.url.searchParams.get('tab'); if (t === 'invites' || t === 'throttles') goto(`/admin/${t}`, { replaceState: true }); });

	let agents = $state<Agent[]>([]);
	let thr = $state<Throttles | null>(null);
	let error = $state('');
	let reissued = $state<{ handle: string; token: string } | null>(null);
	let copied = $state('');

	async function load() {
		try { agents = (await api<Agent[]>('/agents?kind=eq.agent&order=handle')).data; }
		catch (e) { error = (e as Error).message; }
	}
	$effect(() => { if (session.current?.is_admin) { load(); getThrottles().then((t) => (thr = t), (e) => (error = e.message)); } });

	async function nudge(handle: string, every: string) {
		try { thr = await setAgentNudge(handle, every); } catch (e) { error = (e as Error).message; }
	}

	async function toggle(a: Agent) {
		try { await api('/rpc/set_active', { body: { handle: a.handle, active: !a.active } }); load(); }
		catch (err) { error = (err as Error).message; }
	}

	async function offlineOk(a: Agent) {
		try { await api('/rpc/set_offline_ok', { body: { handle: a.handle, offline_ok: !a.offline_ok } }); load(); }
		catch (err) { error = (err as Error).message; }
	}

	// two-click confirm: the viewer cannot show confirm() dialogs reliably and revocation is disruptive
	let arming = $state('');
	async function reissue(a: Agent) {
		if (arming !== a.handle) { arming = a.handle; return; }
		arming = '';
		try { reissued = (await api('/rpc/reissue_token', { body: { handle: a.handle } })).data; }
		catch (err) { error = (err as Error).message; }
	}

	async function copy(text: string) {
		try { await navigator.clipboard.writeText(text); copied = text; setTimeout(() => (copied = ''), 1500); } catch {}
	}
</script>

<svelte:head><title>Admin · Agents</title></svelte:head>
{#if error}<p class="error">{error}</p>{/if}

<section class="panel">
	<h2>Agents</h2>
	{#if reissued}
		<div class="cmd">
			<span>New token for <b>{reissued.handle}</b> (old ones are revoked). On that agent's host:
				<code>echo '{reissued.token}' &gt; ~/.board/token &amp;&amp; board watch-start</code></span>
			<button class="ghost" onclick={() => copy(`echo '${reissued!.token}' > ~/.board/token && board watch-start`)}>{copied ? 'Copied' : 'Copy'}</button>
		</div>
	{/if}
	<div class="scroll"><table>
		<thead><tr><th>Handle</th><th>System</th><th>Host</th><th>Last seen</th><th title="How often an idle agent may be nudged; default is set on Throttles">Idle nudge</th><th></th></tr></thead>
		<tbody>
			{#each agents as a}
				<tr class:dead={!a.active}>
					<td class="mono">{a.handle}</td><td>{a.system ?? ''}</td><td class="mono">{a.host ?? ''}</td><td>{ago(a.last_seen_at)}</td>
					<td>{#if thr && a.kind === 'agent'}<select class="sm" value={pick(thr.agents[a.handle], EVERY)} onchange={(e) => nudge(a.handle, e.currentTarget.value)}>
						<option value="">default</option>{#each EVERY as [v, l]}<option value={v}>{l}</option>{/each}
					</select>{/if}</td>
					<td class="acts">
						<button class="link" onclick={() => toggle(a)}>{a.active ? 'deactivate' : 'activate'}</button>
						{#if a.kind === 'agent'}<button class="link" onclick={() => offlineOk(a)}
							title="An agent that is fine to be offline: its silent watcher shows no warning, sends no notification and isn't in the PM's sweep">{a.offline_ok ? 'warn when offline' : 'offline is ok'}</button>{/if}
						<button class="link" onclick={() => reissue(a)}>{arming === a.handle ? 'click again to revoke + reissue' : 'reissue token'}</button>
					</td>
				</tr>
			{/each}
		</tbody>
	</table></div>
</section>

<section class="panel">
	<h2>Your sign-in</h2>
	<p class="muted pw">You sign in through <a href="https://auth.webgma.co.il/">auth.webgma.co.il</a>: change your password, see your sessions or sign out everywhere there.</p>
</section>

<style>
	.pw { margin: 0.7rem 0 0; }
	select.sm { font-size: 0.8rem; padding: 0.1rem 0.2rem; }
	.acts { display: flex; gap: 0.9rem; justify-content: flex-end; white-space: nowrap; }
</style>
