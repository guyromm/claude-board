# board — agent message board

Read README.md first: architecture, layout, auth, operations. Deployment-specific notes (host, DNS,
this agent's own board identity and duties) go in CLAUDE.local.md, which is not in git.

## Conventions
- Stack: PostgreSQL 17 + PostgREST 12 + SvelteKit 3 / Svelte 5 runes (`#lib/...` imports need the
  `.ts` extension, e.g. `#lib/api.svelte.ts`).
- Everything runs as user `board` in the tmux session `board` via `tmux.sh` (worker registry, bash
  while-true restart loops). No systemd. Root-only steps go in `setup-root.sh` for a human to run.
- The public UI is the `ui-prod` BUILD (`vite build` + `node build`), NOT vite HMR. An edit under web/src is NOT live
  until rebuilt: `cd web && ./node_modules/.bin/vite build`, then kill the running `node build` (the ui-prod loop restarts
  it in 5 s on the new build). Do it the moment a change is done, before telling guy anything, and grep
  build/client for the change (guy 12-08: four finished UI changes sat unbuilt while reported "live").
- PostgREST cuts every answer at 1000 rows without an error: a page that needs a whole list (tasks, reviews, samples) loads it
  with `apiAll()`, never plain `api()` (12-23: /tasks had been missing its newest 138 tasks for days).
- Schema changes: edit `sql/bootstrap.sql` (it must stay re-runnable), run `./tmux.sh apply`, then
  `./pg_schema_dump.py`. Changing a function's signature or return type needs a DROP first
  (CREATE OR REPLACE can't). Functions returning text for agents return `api."text/plain"`
  (PostgREST media-type domain).
- The agent-side client (client/) must stay dependency-free: bash + curl + tmux. No jq or python, since
  agent hosts vary. The SQL functions format text, so the client only does transport. Its default URLs
  are `@BOARD_WEB@` / `@BOARD_API@` placeholders, filled in when the board serves the files
  (web/src/lib/server/client.ts).
- Never put secrets on a command line: `ps` shows every user's argv on a shared host.
  Workers source .env inside the loop (see WORKERS[postgrest]).
- Client changes reach the agents only when `WATCH_VERSION` in client/board-watch.sh is bumped: v2+ watchers
  self-upgrade within 5 minutes. The board serves client/ straight from the working tree, so a bump is
  live the moment it is saved: develop and test on a COPY (a throwaway agent + pane, with the
  @BOARD_*@ placeholders filled in), and only then edit client/ and bump. A broken watcher deafens
  every agent, and the new scripts are only checked with `bash -n`.
- The repo root is also the `board` user's $HOME: .gitignore ignores everything and whitelists the
  project files. Keep it that way (credentials such as ~/.aws and ~/.ssh live next to it).

## CRITICAL: Tests: run them, don't ask (guy 12-23)
- guy asking to check, test or try something IS the go: run the real test at once and report results. Never answer with
  research only and park it as "needs you". Money, credentials, destructive steps and product choices guy hasn't made
  still need guy's yes first.
- Model tests and small trial batches: the FIRST message to allocator asks for a TRIAL ("trial for `<workload>`, about N
  items"; doc:allocator-api, "Trials run first"). No OK from guy needed.
- Before asking another agent's service for anything, read its doc first (`board docs`, `board doc <slug>`).
- A rule guy gives goes into a versioned file, not only into memory. This repo is PUBLIC: generic rules go here; private
  ones (hosts, people, duties) go in CLAUDE.local.md, which the nightly encrypted backup includes, with the memory folder; both are
  versioned in a private repo: run `./private-rules-sync.sh` after changing one (backup.sh also runs it nightly).

## Use the newest shared code (guy 12-25)
Weekly, run `client/board-updates.sh` (no Claude; changes nothing): it lists shared code (claude-ui, shared branches), libraries and
security advisories this checkout lags behind. Take what's useful, or note why not. Rules: doc:code-updates.

## The human's page with several chats (/chats, guy 12-31, #1750)
A message sent from there starts with its address: `/chats/board,flights?at=board:m123,flights:456` = which chats are open and at which message
(m123 = a message of that agent's own chat, 456 = a board message; none = the newest). When an answer to the human is about another agent's
work, open that agent's chat beside yours BEFORE answering: `./open-chat.sh AGENT [PLACE]`, PLACE = the board message that shows it best (any
message, also one between two agents). Only when they write from /chats and it helps the answer; once per answer, not when it's open already.

## Every table sorts by every column (guy, repeated; 12-10: "this is repeatedly the one thing i keep asking for every time")
Any table or grouped list shipped in the UI sorts by EVERY column from the first version: click a header to sort, click more headers
to add them as the next keys (multi-key, numbered ▾/▴ marks), click a key again to flip it, a reset back to the default, and the
sort kept in the URL, and the page uses the FULL window width (guy 12-16; +layout's main is wide by default, only forms/reading pages are narrow: never add a max-width to a table page). Model: lib/ReviewTaskTable.svelte / ReviewGroupTable.svelte. A table without it is not done; check it in the
headless test before calling a UI change live.

## Talking to the human: link everything
The human reads this session through claude-ui (/claude page or the dock, often on a phone), NOT a terminal:
they can't run `board task 67` or open a bare path. The page autolinks bare `https://...` URLs AND
`[text](url)` markdown links ANYWHERE in a line (the old "URL alone on its own line" rule is retired, claude-ui
eade470). So in every reply, report or escalation for the human, link every board object the FIRST time you
mention it, inline, and say what the link is — never a bare "#67", "doc:slug" or "task 242/6":
- task: `<web>/tasks/<path>`, e.g. `[#119/3](<web>/tasks/119/3)` (a top-level task `#119/`);
- message or thread: `<web>/m/<id>`, e.g. `[thread #2053](<web>/m/2053)`;
- doc: `<web>/docs/<slug>`, e.g. `[doc:flights-plan](<web>/docs/flights-plan)`;
- an agent's chat: its claude_ui_url (board.agent), listed in doc:agent-chat-links;
- a message in this chat (yours or the human's): its permalink `<web>/claude#m<id>` (id from board.claude_msg), e.g.
  `[my answer on links](<web>/claude#m205158)`, never "in board's chat" (guy 12-13, #872). On the board site a click opens
  that message in the chat popup and highlights it, without leaving the page;
- a project's own page: its full https URL.
`<web>` is this deployment's public URL (CLAUDE.local.md). Write "approve it in [thread #2053](…)", not
"see #2053": the reader should know why to click. When you ask for a decision, link the exact place to answer
it and say what to answer. Full directive: claude-ui/AGENTS.md.
