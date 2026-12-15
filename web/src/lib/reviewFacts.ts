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
