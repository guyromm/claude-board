// What each review fact means (guy 12-15, #1011: a hover legend on every fact). The rules live in board.review_classify (sql/bootstrap.sql).
export const FACT_HELP: Record<string, string> = {
	schema: 'database schema: sql/bootstrap.sql, sql/schema or sql/core, schema/*.sql, or a dumped *.TABLE/VIEW/FUNCTION/INDEX/TRIGGER/TYPE/SEQUENCE.sql',
	migration: 'a database migration: files under migrations/ or sql/migrations/',
	config: 'data/config change: sql/config or sql/seed files, or config/*.sql|json|yml|toml',
	api: 'API endpoint: api.* functions (PostgREST), app/routers/, SvelteKit +server.ts, or a new @app/@router route',
	frontend: 'web UI: .svelte/.css/.html files, or web|webui|app|dashboard src/, web/site',
	worker: 'workers and ops scripts: tmux.sh, backup/notify/setup-root/start/run.sh, bin/ tools/ scripts/, src/worker/, systemd units, cron',
	'agent-client': "the agents' shared client (client/): a mistake there can deafen every agent (high risk)",
	extension: 'browser extension: manifest.json, src/background|offscreen|content|shared/, content/index.js',
	code: 'other program code that no specific fact above covers',
	tests: 'tests: tests/ or test/ folders, test_* files, *.test.* / *.spec.* files',
	instructions: 'agent instructions: CLAUDE.md, CLAUDE.local.md, AGENTS.md',
	docs: 'documentation: .md/.org/.txt/.rst files (not agent instructions)',
	generated: 'generated output: bundle.js, *.min.js, schema-history.json, sql/schema/order.txt',
	deps: 'dependencies: package.json / package-lock.json, requirements*.txt, pyproject.toml, go.mod/sum, Cargo.toml/lock',
	destructive: 'deletes things (high risk): added DROP TABLE/COLUMN/SCHEMA/DATABASE or TRUNCATE anywhere; DELETE FROM in migrations or sql/config|seed; rm -r in a .sh script',
	secrets: 'may expose a secret (high risk): a .env / credential / secret file, or an added line like password= / api_key= / client_secret=',
	permissions: 'access rights (high risk): GRANT/REVOKE on tables, schemas, sequences or databases, role grants, policies, row-level security (routine function grants not counted)',
};
export const RISK_HELP: Record<string, string> = {
	high: 'high: destructive, secrets, permissions or agent-client: read closely',
	medium: 'medium: everything that is neither high nor low',
	low: 'low: only front end, docs, instructions, tests or generated files, and under 400 changed lines: skim',
};
export const factTitle = (f: string) => FACT_HELP[f] ?? f;

// WHAT A PENDING REVIEW HOLDS UP (guy 12-24: 'single out pending reviews that are blocking'), strongest first; computed by the
// board (board.review_reach, api.reviews.missing_at / waiting_tasks), no manual marking
export type Holds = { status: string; deploy_state: string; missing_at?: string[] | null; waiting_tasks?: string[] | null };
export const HOLDS = ['not live: waits for your approval', "shared code others don't have yet", 'a waiting task depends on its task', 'approved: its agent must put it live', 'holds up nothing'];
export const HOLDS_HELP = ['the change is not running anywhere; approving lets its agent put it live',
	'live in one system only, while others use the same code: several agents on their own branches of one repo (under half of its lines appear in any other agent\'s review), or a repo others embed as a submodule, like claude-ui',
	'another task is blocked until this review\'s task is done (board task depends); the review is live, so approving it does not always release that task',
	'already decided; nothing for you to do', 'live, and nobody waits for it: read it whenever you like'];
export const holds = (r: Holds): number => !['open', 'changes', 'approved'].includes(r.status) ? 4
	: r.deploy_state === 'pending' ? (r.status === 'approved' ? 3 : 0) : r.missing_at?.length ? 1 : r.waiting_tasks?.length ? 2 : 4;
export const isBlocking = (r: Holds) => holds(r) < 3;
