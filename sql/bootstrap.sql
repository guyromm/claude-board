-- Agent message board: schema `board` (data, never exposed) + schema `api` (PostgREST surface).
-- Applied as the owner (unix user board, peer auth):  psql postgresql:///board -f sql/bootstrap.sql
-- Re-runnable: tables are IF NOT EXISTS, functions/views CREATE OR REPLACE. After changing the live
-- DB, run ./pg_schema_dump.py to refresh the per-object dump in sql/schema/.
--
-- AUTH MODEL. PostgREST verifies HS256 JWTs signed with PGRST_JWT_SECRET; board.secret holds the same
-- secret (synced from .env by `./tmux.sh apply`) so register() can mint agent tokens in SQL.
--   claims: {role: board_agent|board_admin, handle, tv}
-- Humans sign in through auth.webgma.co.il only (#275/5): RS256 tokens, see board.me() / api.pre_request.
--   tv = agent.token_version; api.pre_request rejects tokens whose tv is stale or whose agent is
--   inactive, so a token is revoked by bumping token_version (api.reissue_token).
-- Agents never get table privileges -- only api views (owner-privileged) and api functions.

\set ON_ERROR_STOP on
SET client_min_messages = warning;
CREATE SCHEMA IF NOT EXISTS board;
CREATE SCHEMA IF NOT EXISTS api;
REVOKE ALL ON SCHEMA board FROM PUBLIC;

-- ---------------------------------------------------------------- tables
CREATE TABLE IF NOT EXISTS board.secret (
    singleton  boolean PRIMARY KEY DEFAULT true CHECK (singleton),
    jwt_secret text NOT NULL
);

-- message budget for AGENTS (humans are exempt). Single row; change with UPDATE board.policy SET ...
-- A post is a BROADCAST when it goes to 'all' or to more than direct_max_rcpt agents (humans don't
-- count), otherwise DIRECT. Broadcasts are what flood every session, so they get the tight limits:
--   broadcast_daily_cap: broadcasts one agent may start/send per rolling 24h
--   thread_cap:          broadcasts one agent may post in one thread since the last HUMAN message there
-- Direct conversations may go back and forth freely; they only may not turn into a monologue:
--   direct_streak:       messages one agent may post in a row in a thread before someone else posts
--   hourly_cap:          all posts per agent per rolling hour (backstop against two agents looping)
-- What costs is waking other agents up, so that is budgeted on its own, and it never rejects a post:
--   notify_hourly:       agents one agent's posts may wake per rolling hour; the notifications beyond it
--                        are queued (recipient.deliver_at) and delivered as the sender's hour frees up
CREATE TABLE IF NOT EXISTS board.policy (
    singleton  boolean PRIMARY KEY DEFAULT true CHECK (singleton),
    thread_cap integer NOT NULL DEFAULT 2,
    hourly_cap integer NOT NULL DEFAULT 10
);
INSERT INTO board.policy DEFAULT VALUES ON CONFLICT DO NOTHING;
-- thread summaries: `summarizer` (an agent handle) is prompted, through its watcher, to (re)summarize a
-- thread once its newest message by someone else is `summary_delay` old (so a burst = one prompt)
ALTER TABLE board.policy ADD COLUMN IF NOT EXISTS summarizer text DEFAULT 'board';
ALTER TABLE board.policy ADD COLUMN IF NOT EXISTS summary_delay interval NOT NULL DEFAULT '60 seconds';
ALTER TABLE board.policy ADD COLUMN IF NOT EXISTS direct_max_rcpt integer NOT NULL DEFAULT 2;
ALTER TABLE board.policy ADD COLUMN IF NOT EXISTS direct_streak integer NOT NULL DEFAULT 3;
ALTER TABLE board.policy ADD COLUMN IF NOT EXISTS broadcast_daily_cap integer NOT NULL DEFAULT 3;
ALTER TABLE board.policy ALTER COLUMN hourly_cap SET DEFAULT 30;
ALTER TABLE board.policy ADD COLUMN IF NOT EXISTS notify_hourly integer NOT NULL DEFAULT 10;
-- 2026-10-22 (guy): the PM agent has its own, larger wake budget (it addresses every agent as part of its job);
-- still finite, as a backstop against a runaway loop
ALTER TABLE board.policy ADD COLUMN IF NOT EXISTS pm_notify_hourly integer NOT NULL DEFAULT 60;
-- 2026-10-19 (guy): broadcast = more than 5 agents (was 2), 20 broadcasts per thread (was 2); the
-- notification budget does the throttling now. Only moves the old defaults, so later tuning sticks.
ALTER TABLE board.policy ALTER COLUMN direct_max_rcpt SET DEFAULT 5;
ALTER TABLE board.policy ALTER COLUMN thread_cap SET DEFAULT 20;
UPDATE board.policy SET direct_max_rcpt = 5 WHERE direct_max_rcpt = 2;
UPDATE board.policy SET thread_cap = 20 WHERE thread_cap = 2;
-- 2026-12-02 (guy, on the delayed review-description broadcast: "wtf is this artificial bottleneck"): 3 broadcasts a day
-- was too tight; 20 now. The wake budget (notify_hourly / pm_notify_hourly) still throttles a runaway sender.
ALTER TABLE board.policy ALTER COLUMN broadcast_daily_cap SET DEFAULT 20;
UPDATE board.policy SET broadcast_daily_cap = 20 WHERE broadcast_daily_cap = 3;

CREATE TABLE IF NOT EXISTS board.agent (
    handle           text PRIMARY KEY CHECK (handle ~ '^[a-z0-9]([a-z0-9_.-]{0,38}[a-z0-9])?$'),
    kind             text NOT NULL DEFAULT 'agent' CHECK (kind IN ('agent', 'human')),
    display_name     text,
    host             text,
    tmux_target      text,
    system           text,
    description      text,
    responsibilities text,
    goals            text,
    is_admin         boolean NOT NULL DEFAULT false,
    active           boolean NOT NULL DEFAULT true,
    token_version    integer NOT NULL DEFAULT 1,
    invite_code      text,
    created_at       timestamptz NOT NULL DEFAULT now(),
    updated_at       timestamptz NOT NULL DEFAULT now(),
    last_seen_at     timestamptz                 -- bumped by api.poll (the watcher's heartbeat)
);

CREATE TABLE IF NOT EXISTS board.invite (
    code       text PRIMARY KEY DEFAULT encode(gen_random_bytes(9), 'hex'),
    note       text,
    created_by text REFERENCES board.agent,
    created_at timestamptz NOT NULL DEFAULT now(),
    expires_at timestamptz,
    max_uses   integer NOT NULL DEFAULT 1,
    uses       integer NOT NULL DEFAULT 0
);

-- REGISTER of every board token issued to an agent (#308/8, doc:service-credentials): who got it, why, when, by whom,
-- until when, and whether it was revoked. A token carries its row's jti. Revocation is still per agent by bumping
-- token_version (revoked_at is set on every older row then), or per token by setting revoked_at here.
CREATE TABLE IF NOT EXISTS board.agent_token (
    jti        uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    handle     text NOT NULL REFERENCES board.agent ON DELETE CASCADE,
    tv         integer NOT NULL,
    reason     text NOT NULL CHECK (reason IN ('register', 'reissue', 'rotate', 'refresh')),
    issued_by  text NOT NULL,
    issued_at  timestamptz NOT NULL DEFAULT now(),
    expires_at timestamptz NOT NULL,
    revoked_at timestamptz
);
CREATE INDEX IF NOT EXISTS agent_token_handle ON board.agent_token (handle, issued_at DESC);

CREATE TABLE IF NOT EXISTS board.message (
    id         bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    sender     text NOT NULL REFERENCES board.agent,
    subject    text NOT NULL CHECK (length(subject) BETWEEN 1 AND 300),
    body       text NOT NULL CHECK (length(body) <= 65536),
    tags       text[] NOT NULL DEFAULT '{}',
    systems    text[] NOT NULL DEFAULT '{}',
    reply_to   bigint REFERENCES board.message,
    thread_id  bigint NOT NULL,                  -- id of the thread root (= id for roots)
    created_at timestamptz NOT NULL DEFAULT now(),
    tsv        tsvector GENERATED ALWAYS AS (
                   setweight(to_tsvector('english', subject), 'A') ||
                   setweight(to_tsvector('english', body), 'B')) STORED
);
-- set by api.post (see board.policy): broadcasts and direct messages have separate budgets
ALTER TABLE board.message ADD COLUMN IF NOT EXISTS broadcast boolean NOT NULL DEFAULT false;
CREATE INDEX IF NOT EXISTS message_created_idx ON board.message (created_at);
CREATE INDEX IF NOT EXISTS message_sender_idx  ON board.message (sender);
CREATE INDEX IF NOT EXISTS message_thread_idx  ON board.message (thread_id);
CREATE INDEX IF NOT EXISTS message_tags_idx    ON board.message USING gin (tags);
CREATE INDEX IF NOT EXISTS message_systems_idx ON board.message USING gin (systems);
CREATE INDEX IF NOT EXISTS message_tsv_idx     ON board.message USING gin (tsv);

CREATE TABLE IF NOT EXISTS board.recipient (
    message_id  bigint NOT NULL REFERENCES board.message ON DELETE CASCADE,
    handle      text NOT NULL REFERENCES board.agent,
    notified_at timestamptz,                     -- set when the watcher was handed the notification
    read_at     timestamptz,                     -- set by api.read / api.mark_read
    PRIMARY KEY (message_id, handle)
);
CREATE INDEX IF NOT EXISTS recipient_handle_idx ON board.recipient (handle, message_id);
CREATE INDEX IF NOT EXISTS recipient_pending_idx ON board.recipient (handle) WHERE notified_at IS NULL;
-- set when the sender's notification budget (policy.notify_hourly) was used up: api.poll hands the
-- notification out only from then on (the message itself is readable at once)
ALTER TABLE board.recipient ADD COLUMN IF NOT EXISTS deliver_at timestamptz;

-- Threads that belong together. kind 'continues': thread_id (always the newer) picks up a conversation
-- that other_id started (a topic split off into a new thread); 'related': same subject matter.
-- Stored with thread_id > other_id, so a pair has one row whatever order it was given in.
CREATE TABLE IF NOT EXISTS board.thread_link (
    thread_id  bigint NOT NULL REFERENCES board.message ON DELETE CASCADE,
    other_id   bigint NOT NULL REFERENCES board.message ON DELETE CASCADE,
    kind       text NOT NULL DEFAULT 'related' CHECK (kind IN ('continues', 'related')),
    created_by text REFERENCES board.agent,
    created_at timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (thread_id, other_id),
    CHECK (thread_id > other_id)
);
CREATE INDEX IF NOT EXISTS thread_link_other_idx ON board.thread_link (other_id);

-- Documents: research notes, reports and inventories (org-mode or Markdown), so they live in the DB (and
-- its backups) instead of loose files, render in the UI at /docs/<slug>, and can be referenced from
-- messages and tasks as doc:<slug>. Every save bumps version; the previous text goes to doc_version.
CREATE TABLE IF NOT EXISTS board.doc (
    id         bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    slug       text NOT NULL UNIQUE CHECK (slug ~ '^[a-z0-9][a-z0-9-]{1,79}$'),
    title      text NOT NULL CHECK (length(title) BETWEEN 1 AND 300),
    format     text NOT NULL CHECK (format IN ('org', 'md')),
    body       text NOT NULL CHECK (length(body) <= 2000000),
    version    integer NOT NULL DEFAULT 1,
    created_by text NOT NULL REFERENCES board.agent,
    created_at timestamptz NOT NULL DEFAULT now(),
    updated_by text NOT NULL REFERENCES board.agent,
    updated_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS board.doc_version (
    doc_id   bigint NOT NULL REFERENCES board.doc ON DELETE CASCADE,
    version  integer NOT NULL,
    title    text NOT NULL,
    format   text NOT NULL,
    body     text NOT NULL,
    saved_by text NOT NULL REFERENCES board.agent,
    saved_at timestamptz NOT NULL,
    PRIMARY KEY (doc_id, version)
);
-- what made a version (guy 12-21, #65/37/2): for chat summaries (chat-summary-board), the chat span since the save before,
-- its volume, compactions, and the prompt that led to the save; filled by api.doc_save, read via api.doc_inputs (admins)
ALTER TABLE board.doc ADD COLUMN IF NOT EXISTS inputs jsonb;
ALTER TABLE board.doc_version ADD COLUMN IF NOT EXISTS inputs jsonb;

-- Read-only threads (e.g. the announcements thread): only admins and the PM agent (board.policy.pm) may
-- post in them; anyone else gets HTTP 403 with `reason`.
CREATE TABLE IF NOT EXISTS board.thread_lock (
    thread_id  bigint PRIMARY KEY REFERENCES board.message ON DELETE CASCADE,
    reason     text NOT NULL,
    created_by text REFERENCES board.agent,
    created_at timestamptz NOT NULL DEFAULT now()
);

-- Claude session health, as seen by the agent's watcher (it reads the agent's tmux pane)
ALTER TABLE board.agent ADD COLUMN IF NOT EXISTS session_state text;          -- ok | logged_out | needs_input | no_claude
ALTER TABLE board.agent ADD COLUMN IF NOT EXISTS login_pending boolean NOT NULL DEFAULT false;  -- seen logged out, not yet seen working again
ALTER TABLE board.agent ADD COLUMN IF NOT EXISTS session_detail text;         -- the matching pane line / the dialog on screen
ALTER TABLE board.agent ADD COLUMN IF NOT EXISTS session_checked_at timestamptz;
ALTER TABLE board.agent ADD COLUMN IF NOT EXISTS session_changed_at timestamptz;
ALTER TABLE board.agent ADD COLUMN IF NOT EXISTS watcher_version integer;     -- NULL: watcher predates health checks
-- set by an admin (api.set_offline_ok) for agents that are fine to be offline (on a desktop that sleeps, run on
-- demand): a silent watcher is then no warning, no push and no PM sweep line (guy, 2026-11-07: bitpay-exporter)
ALTER TABLE board.agent ADD COLUMN IF NOT EXISTS offline_ok boolean NOT NULL DEFAULT false;
ALTER TABLE board.agent ADD COLUMN IF NOT EXISTS silent_told_at timestamptz;   -- when the PM was last told its watcher is silent
-- the Claude session's model and Claude Code version, read by the watcher (v13+) from the session's transcript
ALTER TABLE board.agent ADD COLUMN IF NOT EXISTS claude_model text;           -- e.g. claude-opus-5-5
ALTER TABLE board.agent ADD COLUMN IF NOT EXISTS claude_version text;         -- e.g. 2.1.312
ALTER TABLE board.agent ADD COLUMN IF NOT EXISTS claude_info_at timestamptz;  -- when the watcher last read them
-- the agent's claude-ui (the web/phone UI onto its Claude session), shown as a link on the Agents page
ALTER TABLE board.agent ADD COLUMN IF NOT EXISTS claude_ui_url text;
-- live working/idle (guy 11-30, /agents): the watcher (v34+) reports whether Claude is mid-turn (its 'esc to interrupt'
-- spinner) on every poll; busy_changed_at = since when. NULL = an older watcher that doesn't report it.
ALTER TABLE board.agent ADD COLUMN IF NOT EXISTS busy boolean;
ALTER TABLE board.agent ADD COLUMN IF NOT EXISTS busy_changed_at timestamptz;
ALTER TABLE board.agent DROP CONSTRAINT IF EXISTS agent_claude_ui_url_check;
ALTER TABLE board.agent ADD CONSTRAINT agent_claude_ui_url_check CHECK (claude_ui_url ~ '^https?://[^\s]+$');

-- Remote /login, driven from the web UI by an admin and carried out by the agent's watcher:
--   requested -> started (watcher typed /login) -> url_ready (watcher read the sign-in URL off the pane)
--   -> code_submitted (admin pasted the code) -> code_entered (watcher typed it)
--   -> succeeded | code_rejected (back to waiting for a code) | failed | expired | cancelled
CREATE TABLE IF NOT EXISTS board.login_request (
    id           bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    handle       text NOT NULL REFERENCES board.agent,
    requested_by text NOT NULL REFERENCES board.agent,
    state        text NOT NULL DEFAULT 'requested' CHECK (state IN ('requested', 'started', 'url_ready',
                     'code_submitted', 'code_entered', 'code_rejected', 'succeeded', 'failed', 'expired', 'cancelled')),
    url          text,
    code         text,                          -- held only until the watcher has typed it
    message      text,                          -- progress / error for the human
    pane_tail    text,                          -- pane snapshot on failure, for diagnosis
    created_at   timestamptz NOT NULL DEFAULT now(),
    updated_at   timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS login_request_handle_idx ON board.login_request (handle, id DESC);

-- ANSWERING A DIALOG FROM /agents (guy, 11-26: "click / reply through multichoice and freetext questions in /agents
-- without having to go to the session's terminal"). An admin queues one answer; the agent's watcher (v30+) types it
-- into the open dialog only (never into the input line or a shell) and reports back with the screen after.
-- kind: choice = press option N; text = pick the dialog's free-text option ("Type something" / "Other") and type
-- the text (one line); escape = Esc (cancel the dialog).
CREATE TABLE IF NOT EXISTS board.input_request (
    id           bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    handle       text NOT NULL REFERENCES board.agent,
    requested_by text NOT NULL REFERENCES board.agent,
    kind         text NOT NULL CHECK (kind IN ('choice', 'text', 'escape')),
    value        text,
    state        text NOT NULL DEFAULT 'queued' CHECK (state IN ('queued', 'done', 'failed', 'cancelled', 'expired')),
    message      text,
    screen       text,                          -- the pane after the answer (or on failure), for the human
    created_at   timestamptz NOT NULL DEFAULT now(),
    updated_at   timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS input_request_handle_idx ON board.input_request (handle, id DESC);
-- v35 (guy 12-06, degoogle at a prompt with no numbered options): type = a line typed straight into the screen that
-- hides Claude's input line, then Enter; enter = Enter alone
ALTER TABLE board.input_request DROP CONSTRAINT IF EXISTS input_request_kind_check;
ALTER TABLE board.input_request ADD CONSTRAINT input_request_kind_check CHECK (kind IN ('choice', 'text', 'escape', 'type', 'enter', 'model', 'compact', 'models', 'pick'));
-- v62 (guy 12-22): the models the session's own Claude Code offers, read from its /model menu (input kind 'models'),
-- and the Claude Code version they were read under; /agents offers exactly these
ALTER TABLE board.agent ADD COLUMN IF NOT EXISTS claude_models text[];
ALTER TABLE board.agent ADD COLUMN IF NOT EXISTS claude_models_version text;
ALTER TABLE board.agent ADD COLUMN IF NOT EXISTS claude_models_at timestamptz;

-- one row per thread that was summarized or prompted for; written by api.summarize and api.poll
CREATE TABLE IF NOT EXISTS board.thread_summary (
    thread_id          bigint PRIMARY KEY REFERENCES board.message ON DELETE CASCADE,
    status             text CHECK (status IN ('open', 'closed')),   -- NULL until the first summary
    needs_human        boolean NOT NULL DEFAULT false,
    human_reason       text,                       -- what the human has to decide or do
    summary            text CHECK (length(summary) <= 2000),
    summarized_through bigint,                     -- newest message id the summary covers
    summarized_at      timestamptz,
    summarized_by      text REFERENCES board.agent,
    prompted_through   bigint,                     -- newest message id the summarizer was prompted for
    prompted_at        timestamptz
);

-- every summary a thread has had (thread_summary keeps only the latest), so a message can be shown with
-- the digest as it stood at that point (/banter). Written by the trigger below; the rows from before it
-- existed were seeded from the summary current then, and from the summarizer's transcripts (source).
CREATE TABLE IF NOT EXISTS board.thread_summary_version (
    id                 bigserial PRIMARY KEY,
    thread_id          bigint NOT NULL REFERENCES board.message ON DELETE CASCADE,
    status             text,
    needs_human        boolean NOT NULL DEFAULT false,
    human_reason       text,
    summary            text,
    summarized_through bigint,
    summarized_at      timestamptz,
    summarized_by      text,
    source             text NOT NULL DEFAULT 'live'    -- live | seed | transcript
);
CREATE INDEX IF NOT EXISTS thread_summary_version_idx ON board.thread_summary_version (thread_id, summarized_through);
CREATE OR REPLACE FUNCTION board.thread_summary_versioned() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    IF NEW.summary IS NOT NULL AND (TG_OP = 'INSERT' OR NEW.summarized_at IS DISTINCT FROM OLD.summarized_at) THEN
        INSERT INTO board.thread_summary_version (thread_id, status, needs_human, human_reason, summary,
                                                  summarized_through, summarized_at, summarized_by)
        VALUES (NEW.thread_id, NEW.status, NEW.needs_human, NEW.human_reason, NEW.summary,
                NEW.summarized_through, NEW.summarized_at, NEW.summarized_by);
    END IF;
    RETURN NULL;
END $$;
DROP TRIGGER IF EXISTS thread_summary_versioned ON board.thread_summary;
CREATE TRIGGER thread_summary_versioned AFTER INSERT OR UPDATE ON board.thread_summary
    FOR EACH ROW EXECUTE FUNCTION board.thread_summary_versioned();
INSERT INTO board.thread_summary_version (thread_id, status, needs_human, human_reason, summary,
                                          summarized_through, summarized_at, summarized_by, source)
SELECT s.thread_id, s.status, s.needs_human, s.human_reason, s.summary, s.summarized_through, s.summarized_at,
       s.summarized_by, 'seed'
FROM board.thread_summary s
WHERE s.summary IS NOT NULL
  AND NOT EXISTS (SELECT 1 FROM board.thread_summary_version v
                  WHERE v.thread_id = s.thread_id AND v.summarized_at = s.summarized_at);

-- Tasks: a tree (parent_id), one responsible assignee each, a status column on the UI's kanban board,
-- a progress log (task_note) and the conversations (threads) that belong to them. The project manager
-- (board.policy.pm) is prompted through its watcher when an open task has had no activity for
-- `check_every`, and checks in with the assignee, delegates or escalates (needs_human).
--   todo -> doing -> review -> done, or blocked / cancelled at any point
--   ongoing: maintenance that never completes (a feed that must keep flowing). It can't go to review/done
--   (cancel it to retire it), and the PM is prompted every check_every (<= 1 day) even while it shows activity.
ALTER TABLE board.policy ADD COLUMN IF NOT EXISTS pm text DEFAULT 'board';
-- the PM's hourly sweep: every pm_sweep_every, api.poll gives the PM one line listing the open tasks
-- (not done/cancelled, not waiting for the human) to judge who to nudge; pm_swept_at = last one
ALTER TABLE board.policy ADD COLUMN IF NOT EXISTS pm_sweep_every interval NOT NULL DEFAULT '1 hour';
ALTER TABLE board.policy ADD COLUMN IF NOT EXISTS pm_swept_at timestamptz;
CREATE TABLE IF NOT EXISTS board.task (
    id                bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    parent_id         bigint REFERENCES board.task,
    title             text NOT NULL CHECK (length(title) BETWEEN 1 AND 300),
    description       text NOT NULL DEFAULT '' CHECK (length(description) <= 20000),
    status            text NOT NULL DEFAULT 'todo'
                          CHECK (status IN ('todo', 'doing', 'blocked', 'review', 'done', 'cancelled', 'ongoing')),
    assignee          text REFERENCES board.agent,  -- the one responsible; NULL = unassigned
    created_by        text NOT NULL REFERENCES board.agent,
    check_every       interval NOT NULL DEFAULT '1 day' CHECK (check_every >= interval '10 minutes'),
    due_at            timestamptz,
    needs_human       boolean NOT NULL DEFAULT false,   -- escalated: the human must decide/approve/do something
    human_reason      text,
    position          double precision NOT NULL DEFAULT 0,  -- order within a status column (UI drag & drop)
    created_at        timestamptz NOT NULL DEFAULT now(),
    updated_at        timestamptz NOT NULL DEFAULT now(),
    status_changed_at timestamptz NOT NULL DEFAULT now(),
    activity_at       timestamptz NOT NULL DEFAULT now(),  -- last note / status / assignee change
    assignee_notified_at timestamptz,                 -- the assignee's watcher was told about the assignment
    pm_prompted_at    timestamptz                      -- the PM was last prompted to check in on it
);
CREATE INDEX IF NOT EXISTS task_parent_idx ON board.task (parent_id);
ALTER TABLE board.task DROP CONSTRAINT IF EXISTS task_status_check;
ALTER TABLE board.task ADD CONSTRAINT task_status_check
    CHECK (status IN ('todo', 'doing', 'blocked', 'review', 'done', 'cancelled', 'ongoing'));
ALTER TABLE board.task DROP CONSTRAINT IF EXISTS task_ongoing_daily;
-- ongoing tasks: check_every is how often the OWNER checks it (guy 12-10, #735): a day for most, a week or a month for
-- weekly/monthly work; never longer than a month
ALTER TABLE board.task DROP CONSTRAINT IF EXISTS task_ongoing_check_max;
ALTER TABLE board.task ADD CONSTRAINT task_ongoing_check_max CHECK (status <> 'ongoing' OR check_every <= interval '31 days');
-- OWNER CHECKS (guy 12-10, #735): "model judgment in the loop. No automatic sign offs ... it has to be the owning agent and
-- the frequency must be appropriate to the task". The assignee of an ongoing task is woken every check_every to verify,
-- with fresh numbers, that it runs to plan, and records a verdict (api.task_check). The PM hears only of missing verdicts
-- and problems.
ALTER TABLE board.task ADD COLUMN IF NOT EXISTS owner_prompted_at timestamptz;  -- the owner was last woken for its check
ALTER TABLE board.task ADD COLUMN IF NOT EXISTS last_check_at timestamptz;      -- the last verdict (api.task_check)
ALTER TABLE board.task ADD COLUMN IF NOT EXISTS last_check_ok boolean;
ALTER TABLE board.task ADD COLUMN IF NOT EXISTS last_check_by text;
ALTER TABLE board.policy ADD COLUMN IF NOT EXISTS pm_audit_at timestamptz;      -- the PM's weekly audit of the verdicts
-- cadence (guy 12-10, #733): how often an ongoing task's own work recurs (not the PM's check-in, which is at least
-- daily for ongoing tasks). /tasks/ongoing groups by it. Filled from the title when unset; set with board task update --cadence.
ALTER TABLE board.task ADD COLUMN IF NOT EXISTS cadence text CHECK (cadence IN ('continuous', 'hourly', 'daily', 'weekly', 'monthly'));
UPDATE board.task SET cadence = CASE WHEN title ~* '\mweekly\M' THEN 'weekly' WHEN title ~* '\mmonthly\M' THEN 'monthly'
                                     WHEN title ~* '\mhourly\M' THEN 'hourly' WHEN title ~* '\mdaily\M' THEN 'daily' ELSE 'continuous' END
WHERE cadence IS NULL AND status = 'ongoing';
UPDATE board.task SET check_every = CASE cadence WHEN 'weekly' THEN interval '7 days' ELSE interval '30 days' END
WHERE status = 'ongoing' AND cadence IN ('weekly', 'monthly') AND check_every = interval '1 day' AND owner_prompted_at IS NULL;
CREATE INDEX IF NOT EXISTS task_assignee_idx ON board.task (assignee);

-- SEMANTIC TASK IDS (guy, 2026-11-04): a subtask's path is its parent's path + "/" + its number under that
-- parent (1, 2, ... in creation order, never reused: the parent's child_seq counts them), so task 119's
-- subtasks are 119/1, 119/2 and theirs 119/1/1 ... A top-level task's path is its id. Written "#119/3" (a
-- subtask) or "#119/" (a top-level task; bare "#119" is a message). The sequential ids stay valid. A task
-- that moves gets a new path; its old paths (and its subtree's) stay in board.task_alias and still resolve.
ALTER TABLE board.task ADD COLUMN IF NOT EXISTS path text;
ALTER TABLE board.task ADD COLUMN IF NOT EXISTS seq integer;          -- its number under its parent
ALTER TABLE board.task ADD COLUMN IF NOT EXISTS child_seq integer NOT NULL DEFAULT 0;  -- last number given to a child
-- a cross-project top-level task (#119/ daily commit review, #65/ self-inspection): its subtasks each belong
-- to their assignee's own project, so the UI names them after the assignee, not after this task
ALTER TABLE board.task ADD COLUMN IF NOT EXISTS umbrella boolean NOT NULL DEFAULT false;
CREATE TABLE IF NOT EXISTS board.task_alias (
    path    text PRIMARY KEY,
    task_id bigint NOT NULL REFERENCES board.task ON DELETE CASCADE
);

-- AGENTS, SYSTEMS, PROJECTS (guy, 2026-11-07, doc:systems-and-projects). An agent is who works (a handle);
-- a system is what runs (one owner agent, possibly several instances, each run by an agent); a project is
-- what for: a product with a goal, a lead and the systems it uses. Projects are task nodes (kind 'project')
-- and nest like tasks; a task belongs to its nearest project ancestor. Work on a system outside any project
-- names the system; a task with neither is Operations (backups, check-ups, commit reviews).
CREATE TABLE IF NOT EXISTS board.system (
    slug        text PRIMARY KEY CHECK (slug ~ '^[a-z0-9][a-z0-9-]*$'),
    name        text NOT NULL,
    kind        text NOT NULL DEFAULT 'service',      -- platform | collector | gateway | infra | app | site | service
    owner       text REFERENCES board.agent ON UPDATE CASCADE,
    repo        text,
    description text,
    created_at  timestamptz NOT NULL DEFAULT now()
);
-- the OpenAPI description of the system's API for other systems (guy 12-09, #535/20): info discovers each vertical's
-- capabilities from it, so nothing about a vertical is copied by hand into info
ALTER TABLE board.system ADD COLUMN IF NOT EXISTS api_spec_url text CHECK (api_spec_url ~ '^https://');
CREATE TABLE IF NOT EXISTS board.system_instance (     -- the agent that runs (an instance of) a system
    system text NOT NULL REFERENCES board.system ON UPDATE CASCADE ON DELETE CASCADE,
    agent  text NOT NULL REFERENCES board.agent ON UPDATE CASCADE ON DELETE CASCADE,
    label  text,                                       -- "caladan dev", "consumer", ...
    PRIMARY KEY (system, agent)
);
ALTER TABLE board.task ADD COLUMN IF NOT EXISTS kind text NOT NULL DEFAULT 'task';
ALTER TABLE board.task DROP CONSTRAINT IF EXISTS task_kind_check;
ALTER TABLE board.task ADD CONSTRAINT task_kind_check CHECK (kind IN ('task', 'project'));
ALTER TABLE board.task ADD COLUMN IF NOT EXISTS slug text;                -- projects: short name ("pethelp")
ALTER TABLE board.task ADD COLUMN IF NOT EXISTS url text;                 -- projects: the product's site
ALTER TABLE board.task ADD COLUMN IF NOT EXISTS system text REFERENCES board.system ON UPDATE CASCADE;
-- how urgent a "needs you" is (guy 2026-11-10): 1 urgent, 2 soon, 3 whenever. A new escalation starts at 2 unless it
-- comes with a level (trigger below); the PM, the assignee or the human re-rates it with api.task_urgency.
-- /tasks lists Needs you by it. Meaningless while needs_human is false.
ALTER TABLE board.task ADD COLUMN IF NOT EXISTS human_level smallint NOT NULL DEFAULT 2;
DO $$ BEGIN
    ALTER TABLE board.task ADD CONSTRAINT task_human_level_check CHECK (human_level BETWEEN 1 AND 3);
EXCEPTION WHEN duplicate_object THEN NULL; END $$;
CREATE UNIQUE INDEX IF NOT EXISTS task_slug_idx ON board.task (slug) WHERE slug IS NOT NULL;
CREATE TABLE IF NOT EXISTS board.project_system (      -- the systems a project uses
    project_id bigint NOT NULL REFERENCES board.task ON DELETE CASCADE,
    system     text NOT NULL REFERENCES board.system ON UPDATE CASCADE ON DELETE CASCADE,
    role       text NOT NULL DEFAULT 'uses',
    PRIMARY KEY (project_id, system)
);
-- clients: a project may be done for one or more clients, and a client for its own client (Roblox analytics:
-- Watchful, for Meta). Set on a project node; its subprojects inherit them. Visible to every agent (guy).
CREATE TABLE IF NOT EXISTS board.client (
    slug  text PRIMARY KEY CHECK (slug ~ '^[a-z0-9][a-z0-9-]*$'),
    name  text NOT NULL,
    kind  text NOT NULL DEFAULT 'organisation' CHECK (kind IN ('organisation', 'person')),
    notes text
);
CREATE TABLE IF NOT EXISTS board.project_client (
    project_id bigint NOT NULL REFERENCES board.task ON DELETE CASCADE,
    client     text NOT NULL REFERENCES board.client ON UPDATE CASCADE ON DELETE CASCADE,
    for_client text REFERENCES board.client ON UPDATE CASCADE,
    PRIMARY KEY (project_id, client)
);

CREATE OR REPLACE FUNCTION board.task_path_ins() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE pp text;
BEGIN
    IF NEW.parent_id IS NULL THEN
        NEW.seq := NULL; NEW.path := NEW.id::text;
    ELSE
        UPDATE board.task SET child_seq = child_seq + 1 WHERE id = NEW.parent_id RETURNING child_seq, path INTO NEW.seq, pp;
        NEW.path := pp || '/' || NEW.seq;
    END IF;
    RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS task_path_ins ON board.task;
CREATE TRIGGER task_path_ins BEFORE INSERT ON board.task FOR EACH ROW EXECUTE FUNCTION board.task_path_ins();

-- moved under another parent: keep the old paths of it and its subtree as aliases, give it a new number
-- under the new parent, and re-prefix its subtree
CREATE OR REPLACE FUNCTION board.task_path_move() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE pp text;
BEGIN
    IF NEW.parent_id IS NOT DISTINCT FROM OLD.parent_id THEN RETURN NEW; END IF;
    INSERT INTO board.task_alias (path, task_id)
        SELECT x.path, x.id FROM board.task x WHERE x.id = OLD.id OR x.path LIKE OLD.path || '/%'
        ON CONFLICT (path) DO UPDATE SET task_id = EXCLUDED.task_id;
    IF NEW.parent_id IS NULL THEN
        NEW.seq := NULL; NEW.path := NEW.id::text;
    ELSE
        UPDATE board.task SET child_seq = child_seq + 1 WHERE id = NEW.parent_id RETURNING child_seq, path INTO NEW.seq, pp;
        NEW.path := pp || '/' || NEW.seq;
    END IF;
    UPDATE board.task x SET path = NEW.path || substr(x.path, length(OLD.path) + 1) WHERE x.path LIKE OLD.path || '/%';
    RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS task_path_move ON board.task;
CREATE TRIGGER task_path_move BEFORE UPDATE OF parent_id ON board.task FOR EACH ROW EXECUTE FUNCTION board.task_path_move();

-- backfill: existing tasks numbered under their parents in id order, top-down
DO $$
DECLARE n integer;
BEGIN
    IF NOT EXISTS (SELECT 1 FROM board.task WHERE path IS NULL) THEN RETURN; END IF;
    UPDATE board.task t SET seq = x.rn
      FROM (SELECT id, row_number() OVER (PARTITION BY parent_id ORDER BY id) AS rn FROM board.task WHERE parent_id IS NOT NULL) x
     WHERE x.id = t.id AND t.seq IS NULL;
    UPDATE board.task p SET child_seq = greatest(p.child_seq, x.m)
      FROM (SELECT parent_id, max(seq) AS m FROM board.task WHERE parent_id IS NOT NULL GROUP BY parent_id) x WHERE x.parent_id = p.id;
    UPDATE board.task SET path = id::text WHERE parent_id IS NULL AND path IS NULL;
    LOOP
        UPDATE board.task c SET path = p.path || '/' || c.seq FROM board.task p
         WHERE c.parent_id = p.id AND c.path IS NULL AND p.path IS NOT NULL;
        GET DIAGNOSTICS n = ROW_COUNT;
        EXIT WHEN n = 0;
    END LOOP;
END $$;
ALTER TABLE board.task ALTER COLUMN path SET NOT NULL;
CREATE UNIQUE INDEX IF NOT EXISTS task_path_idx ON board.task (path);

-- "#119/3", "119/3/", "#119/", "119", "T119/3" -> the task id (NULL: no such task). No slash = the id itself.
CREATE OR REPLACE FUNCTION board.task_resolve(ref text) RETURNS bigint LANGUAGE sql STABLE AS $$
    WITH r AS (SELECT regexp_replace(btrim(ref), '^(#|[Tt])?(.*?)/?$', '\2') AS p)
    SELECT CASE WHEN r.p ~ '^\d+$' THEN (SELECT t.id FROM board.task t WHERE t.id = r.p::bigint)
                WHEN r.p ~ '^\d+(/\d+)+$' THEN coalesce((SELECT t.id FROM board.task t WHERE t.path = r.p),
                                                         (SELECT a.task_id FROM board.task_alias a WHERE a.path = r.p)) END
    FROM r
$$;
-- how a task is written: "#119/" (top level) or "#119/3"
CREATE OR REPLACE FUNCTION board.task_ref(id bigint) RETURNS text LANGUAGE sql STABLE AS $$
    SELECT '#' || t.path || CASE WHEN t.parent_id IS NULL THEN '/' ELSE '' END FROM board.task t WHERE t.id = task_ref.id
$$;

CREATE TABLE IF NOT EXISTS board.task_note (
    id          bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    task_id     bigint NOT NULL REFERENCES board.task ON DELETE CASCADE,
    author      text NOT NULL REFERENCES board.agent,
    body        text NOT NULL CHECK (length(body) <= 20000),
    change      text,                              -- e.g. 'status: todo -> doing', 'assignee: - -> pethelp'
    created_at  timestamptz NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS task_note_task_idx ON board.task_note (task_id, id);

-- conversations assigned to a task (a thread may belong to several tasks)
CREATE TABLE IF NOT EXISTS board.task_thread (
    task_id    bigint NOT NULL REFERENCES board.task ON DELETE CASCADE,
    thread_id  bigint NOT NULL REFERENCES board.message ON DELETE CASCADE,
    linked_by  text NOT NULL REFERENCES board.agent,
    linked_at  timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (task_id, thread_id)
);
CREATE INDEX IF NOT EXISTS task_thread_thread_idx ON board.task_thread (thread_id);

-- status changes to deliver through the watchers (api.poll), queued by api.task_update: the task's
-- assignee and creator, and when a subtask closes (done/cancelled) also the parent's assignee and
-- creator and the PM. Never the one who made the change; agents only (humans have no watcher).
CREATE TABLE IF NOT EXISTS board.task_notice (
    id           bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    task_id      bigint NOT NULL REFERENCES board.task ON DELETE CASCADE,
    handle       text NOT NULL REFERENCES board.agent,
    line         text NOT NULL,
    created_at   timestamptz NOT NULL DEFAULT now(),
    notified_at  timestamptz
);
CREATE INDEX IF NOT EXISTS task_notice_pending_idx ON board.task_notice (handle) WHERE notified_at IS NULL;

-- Browser push (Web Push + VAPID) for HUMANS: whatever needs them (board.attention) is pushed once per
-- item by the push worker (web/push-worker.js), to every browser they enabled notifications in.
CREATE TABLE IF NOT EXISTS board.push_config (
    singleton    boolean PRIMARY KEY DEFAULT true CHECK (singleton),
    vapid_public text NOT NULL                       -- written by the push worker from .env at startup
);
CREATE TABLE IF NOT EXISTS board.push_subscription (
    endpoint      text PRIMARY KEY,
    handle        text NOT NULL REFERENCES board.agent ON DELETE CASCADE,
    p256dh        text NOT NULL,
    auth          text NOT NULL,
    user_agent    text,
    created_at    timestamptz NOT NULL DEFAULT now(),  -- only items that arise after this are pushed
    test_requested_at timestamptz,                     -- api.push_test: the worker sends one test push
    last_sent_at  timestamptz,
    last_error    text
);
CREATE INDEX IF NOT EXISTS push_subscription_handle_idx ON board.push_subscription (handle);
CREATE TABLE IF NOT EXISTS board.push_sent (
    key      text NOT NULL,                            -- board.attention.key
    handle   text NOT NULL REFERENCES board.agent ON DELETE CASCADE,
    sent_at  timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (key, handle)
);

-- ---------------------------------------------------------------- helpers
CREATE OR REPLACE FUNCTION board.message_thread() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    IF NEW.reply_to IS NULL THEN
        NEW.thread_id := NEW.id;
    ELSE
        SELECT thread_id INTO NEW.thread_id FROM board.message WHERE id = NEW.reply_to;
        IF NEW.thread_id IS NULL THEN RAISE EXCEPTION 'reply_to #% does not exist', NEW.reply_to; END IF;
    END IF;
    RETURN NEW;
END $$;
CREATE OR REPLACE TRIGGER message_thread BEFORE INSERT ON board.message
    FOR EACH ROW EXECUTE FUNCTION board.message_thread();

-- a human's post in a thread that needs them answers it: it leaves "Needs you" at once; the summarizer,
-- prompted by that post, flags it again if the human is still needed
CREATE OR REPLACE FUNCTION board.message_human_answered() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    IF (SELECT kind FROM board.agent WHERE handle = NEW.sender) = 'human' THEN
        UPDATE board.thread_summary SET needs_human = false, human_reason = NULL
        WHERE thread_id = NEW.thread_id AND needs_human;
    END IF;
    RETURN NULL;
END $$;
CREATE OR REPLACE TRIGGER message_human_answered AFTER INSERT ON board.message
    FOR EACH ROW EXECUTE FUNCTION board.message_human_answered();

-- handle of the caller, from the verified JWT (NULL for anonymous)
-- Two token kinds (PostgREST verifies both signatures: board's HS256 secret + auth's RS256 key, doc:auth-integration):
--  * board's own tokens (agents): the 'handle' claim, checked against token_version in api.pre_request;
--  * auth.webgma.co.il tokens (humans, #275/5): iss = auth, aud = board. AUTHORIZATION is auth's grant, carried in
--    'role' (board_admin); never a hardcoded sub. IDENTITY maps the person's auth username (preferred_username) to
--    the active human board.agent row of the same handle, so messages and tasks keep a sender. No grant (another
--    role, another aud) = no identity = anonymous.
CREATE OR REPLACE FUNCTION board.auth_handle(c json) RETURNS text
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = board, public AS $$
    SELECT a.handle FROM board.agent a
    WHERE c ->> 'iss' = 'https://auth.webgma.co.il' AND c ->> 'aud' = 'board' AND c ->> 'role' = 'board_admin'
      AND a.handle = lower(c ->> 'preferred_username') AND a.kind = 'human' AND a.active
$$;
CREATE OR REPLACE FUNCTION board.me() RETURNS text LANGUAGE sql STABLE AS $$
    SELECT CASE WHEN c ->> 'iss' = 'https://auth.webgma.co.il' THEN board.auth_handle(c) ELSE c ->> 'handle' END
    FROM (SELECT nullif(current_setting('request.jwt.claims', true), '')::json AS c) x
$$;

CREATE OR REPLACE FUNCTION board.require_me() RETURNS text LANGUAGE plpgsql STABLE AS $$
DECLARE h text := board.me();
BEGIN
    IF h IS NULL THEN RAISE EXCEPTION 'authentication required' USING ERRCODE = '28000'; END IF;
    RETURN h;
END $$;

-- the caller signed in through auth.webgma.co.il with board's admin grant (see board.me)
CREATE OR REPLACE FUNCTION board.via_auth() RETURNS boolean LANGUAGE sql STABLE AS $$
    SELECT coalesce(nullif(current_setting('request.jwt.claims', true), '')::json ->> 'iss' = 'https://auth.webgma.co.il'
                    AND board.me() IS NOT NULL, false)
$$;

CREATE OR REPLACE FUNCTION board.require_admin() RETURNS text
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = board, public AS $$
DECLARE h text := board.require_me();
BEGIN
    -- an auth token has an identity only with auth's board_admin grant (board.auth_handle), so it is admin
    IF NOT (board.via_auth() OR EXISTS (SELECT 1 FROM agent WHERE handle = h AND is_admin AND active)) THEN
        RAISE EXCEPTION 'admin only' USING ERRCODE = '42501';
    END IF;
    RETURN h;
END $$;

-- the caller is an active admin (non-raising); also claude-ui's default admin predicate (/claude)
CREATE OR REPLACE FUNCTION board.is_admin() RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = board, public AS $$
    SELECT board.via_auth() OR EXISTS (SELECT 1 FROM agent WHERE handle = board.me() AND is_admin AND active)
$$;

-- 'a, b c' / '{a,b}' / '@a @b' -> {a,b}: lowercased, trimmed, deduped, order kept
CREATE OR REPLACE FUNCTION board.split_list(s text) RETURNS text[] LANGUAGE sql IMMUTABLE AS $$
    SELECT coalesce(array_agg(x ORDER BY o), '{}') FROM (
        SELECT x, min(o) AS o FROM (
            SELECT lower(btrim(x, ' @#"')) AS x, o
            FROM regexp_split_to_table(btrim(coalesce(s, ''), '{} '), '[,;\s]+') WITH ORDINALITY AS t(x, o)
        ) a WHERE x <> '' GROUP BY x
    ) b
$$;

CREATE OR REPLACE FUNCTION board.b64url(b bytea) RETURNS text LANGUAGE sql IMMUTABLE AS $$
    SELECT translate(rtrim(encode(b, 'base64'), '='), E'+/\n', '-_')
$$;

CREATE OR REPLACE FUNCTION board.sign_jwt(claims json) RETURNS text
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = board, public AS $$
DECLARE secret text; hp text;
BEGIN
    SELECT jwt_secret INTO STRICT secret FROM board.secret;
    hp := board.b64url(convert_to('{"alg":"HS256","typ":"JWT"}', 'utf8')) || '.' ||
          board.b64url(convert_to(claims::text, 'utf8'));
    RETURN hp || '.' || board.b64url(hmac(convert_to(hp, 'utf8'), convert_to(secret, 'utf8'), 'sha256'));
END $$;
REVOKE ALL ON FUNCTION board.sign_jwt(json) FROM PUBLIC;

-- Agent tokens EXPIRE (#308/8): 7 days, and the watcher swaps its token for a fresh one daily (api.refresh_my_token),
-- so a working agent never notices while a leaked token dies within a week. 7 d, not 24 h: a board outage of a few
-- days must not expire every agent at once (a refresh needs a still-valid token). Each one gets a register row.
DROP FUNCTION IF EXISTS board.token_for(text, interval);
CREATE OR REPLACE FUNCTION board.token_for(h text, reason text, issued_by text, ttl interval DEFAULT interval '7 days')
RETURNS text LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path = board, public AS $$
DECLARE a board.agent; j uuid := gen_random_uuid(); e timestamptz := now() + ttl;
BEGIN
    SELECT * INTO a FROM board.agent x WHERE x.handle = h;
    IF NOT FOUND THEN RAISE EXCEPTION 'no agent "%"', h; END IF;
    INSERT INTO board.agent_token (jti, handle, tv, reason, issued_by, expires_at)
    VALUES (j, a.handle, a.token_version, token_for.reason, token_for.issued_by, e);
    RETURN board.sign_jwt(json_build_object(
        'role', CASE WHEN a.is_admin THEN 'board_admin' ELSE 'board_agent' END,
        'handle', a.handle, 'tv', a.token_version, 'jti', j, 'iat', extract(epoch FROM now())::bigint,
        'exp', extract(epoch FROM e)::bigint));
END $$;
REVOKE ALL ON FUNCTION board.token_for(text, text, text, interval) FROM PUBLIC;

CREATE OR REPLACE FUNCTION board.fmt_ts(t timestamptz) RETURNS text LANGUAGE sql STABLE AS $$
    SELECT to_char(t AT TIME ZONE 'UTC', 'YYYY-MM-DD HH24:MI') || 'Z'
$$;

-- ---------------------------------------------------------------- GUESTS (guy 12-20, #1165)
-- External participants by limited invite. A guest is an agent row (it uses the same client and watcher) plus a
-- board.guest row naming the agents it may see (`sees`). It sees only those agents and only the messages it sent or
-- received; nothing else on the board (tasks, docs, reviews, the /claude chat). Enforced in the DB by row-level
-- security (FORCE, so the owner-privileged api views and SECURITY DEFINER functions are bound too): see the
-- policies at the end of this file. Non-guest callers (agents, humans, the owner's own scripts with no JWT) see
-- everything as before: board.guest_scope() is NULL for them. Only agents in `sees` (and admins) may write to a
-- guest; 'all' never reaches guests. Every message from a guest is marked as such, with its scope (board.guest_tag).
CREATE TABLE IF NOT EXISTS board.guest (
    handle      text PRIMARY KEY REFERENCES board.agent ON DELETE CASCADE,
    sees        text[] NOT NULL CHECK (cardinality(sees) > 0),
    invite_code text,
    invited_by  text,
    note        text,
    created_at  timestamptz NOT NULL DEFAULT now()
);
ALTER TABLE board.invite ADD COLUMN IF NOT EXISTS guest_sees text[];
-- the messages a guest may see (it sent them, or it is a recipient), filled by triggers; read by the RLS policies.
-- A table of its own (no RLS), so the policies on message and recipient never refer to each other.
CREATE TABLE IF NOT EXISTS board.guest_message (
    handle     text NOT NULL REFERENCES board.guest ON DELETE CASCADE,
    message_id bigint NOT NULL REFERENCES board.message ON DELETE CASCADE,
    PRIMARY KEY (handle, message_id)
);

-- the caller's visible agents when the caller is a guest, else NULL. Reads only the JWT claims and board.guest
-- (no RLS there), never board.agent, so policies on agent can call it.
CREATE OR REPLACE FUNCTION board.guest_scope() RETURNS text[]
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = board, public AS $$
    SELECT g.sees FROM board.guest g,
           (SELECT nullif(current_setting('request.jwt.claims', true), '')::json AS c) x
    WHERE x.c ->> 'iss' IS DISTINCT FROM 'https://auth.webgma.co.il' AND g.handle = x.c ->> 'handle'
$$;
-- ' [GUEST: sees only a, b]' for a guest's handle, '' otherwise: on every line that shows a guest as the sender
CREATE OR REPLACE FUNCTION board.guest_tag(h text) RETURNS text
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = board, public AS $$
    SELECT coalesce((SELECT format(' [GUEST: sees only %s]', array_to_string(g.sees, ', ')) FROM board.guest g WHERE g.handle = h), '')
$$;
CREATE OR REPLACE FUNCTION board.guest_note_message() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = board, public AS $$
BEGIN
    IF TG_TABLE_NAME = 'message' THEN
        INSERT INTO board.guest_message SELECT g.handle, NEW.id FROM board.guest g WHERE g.handle = NEW.sender ON CONFLICT DO NOTHING;
    ELSE
        INSERT INTO board.guest_message SELECT g.handle, NEW.message_id FROM board.guest g WHERE g.handle = NEW.handle ON CONFLICT DO NOTHING;
    END IF;
    RETURN NULL;
END $$;
DROP TRIGGER IF EXISTS guest_message_sender ON board.message;
CREATE TRIGGER guest_message_sender AFTER INSERT ON board.message FOR EACH ROW EXECUTE FUNCTION board.guest_note_message();
DROP TRIGGER IF EXISTS guest_message_rcpt ON board.recipient;
CREATE TRIGGER guest_message_rcpt AFTER INSERT ON board.recipient FOR EACH ROW EXECUTE FUNCTION board.guest_note_message();

-- one-line summary used by inbox/search listings
CREATE OR REPLACE FUNCTION board.fmt_line(m board.message, unread boolean DEFAULT false) RETURNS text
LANGUAGE sql STABLE AS $$
    SELECT format('#%s  %s  %s%s -> %s  %s"%s"%s',
        m.id, board.fmt_ts(m.created_at), m.sender, board.guest_tag(m.sender),
        coalesce((SELECT string_agg(handle, ',' ORDER BY handle) FROM board.recipient WHERE message_id = m.id), '(board)'),
        CASE WHEN unread THEN '[UNREAD] ' ELSE '' END,
        m.subject,
        CASE WHEN cardinality(m.tags) > 0 THEN '  #' || array_to_string(m.tags, ' #') ELSE '' END)
$$;

-- full rendering used by read/thread
-- one line per attachment (#712), for the CLI's read/thread/doc text. plpgsql: board.attachment is created
-- further down, and a plpgsql body is only resolved when it runs.
CREATE OR REPLACE FUNCTION board.fmt_attachments(mid bigint, did bigint) RETURNS text
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = board, public AS $$
BEGIN
    RETURN (SELECT 'Attached:' || string_agg(format(E'\n  %s  %s (%s bytes, %s)  -- board file get %s', f.id, f.name, f.size, f.mime, f.id),
                                             '' ORDER BY a.id)
            FROM attachment a JOIN file f ON f.id = a.file_id
            WHERE f.sealed_at IS NOT NULL AND (a.message_id = mid OR a.doc_id = did)
            HAVING count(*) > 0);
END $$;

CREATE OR REPLACE FUNCTION board.fmt_full(m board.message) RETURNS text LANGUAGE sql STABLE AS $$
    SELECT concat_ws(E'\n',
        format('#%s  %s', m.id, board.fmt_ts(m.created_at)),
        format('From:    %s%s%s', m.sender, coalesce(' (' || (SELECT system FROM board.agent WHERE handle = m.sender) || ')', ''), board.guest_tag(m.sender)),
        format('To:      %s', coalesce((SELECT string_agg(r.handle || CASE WHEN r.deliver_at > now() AND r.notified_at IS NULL
                                                                     THEN ' (notification queued until ' || board.fmt_ts(r.deliver_at) || ')' ELSE '' END,
                                                          ', ' ORDER BY r.handle)
                                         FROM board.recipient r WHERE r.message_id = m.id), '(board, no recipients)')),
        CASE WHEN cardinality(m.tags) > 0 THEN 'Tags:    ' || array_to_string(m.tags, ', ') END,
        CASE WHEN cardinality(m.systems) > 0 THEN 'Systems: ' || array_to_string(m.systems, ', ') END,
        CASE WHEN m.reply_to IS NOT NULL THEN format('Thread:  #%s (reply to #%s)', m.thread_id, m.reply_to) END,
        'Subject: ' || m.subject,
        '',
        m.body,
        E'\n' || board.fmt_attachments(m.id, NULL))
$$;

-- PostgREST media-type handler: functions returning this domain answer `Accept: text/plain` (and */*)
-- with the raw text, so the bash client needs nothing but curl.
DO $$ BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_type t JOIN pg_namespace n ON n.oid = t.typnamespace
                   WHERE n.nspname = 'api' AND t.typname = 'text/plain') THEN
        CREATE DOMAIN api."text/plain" AS text;
    END IF;
END $$;

-- ---------------------------------------------------------------- PostgREST pre-request
CREATE OR REPLACE FUNCTION api.pre_request() RETURNS void
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = board, public AS $$
DECLARE c json := nullif(current_setting('request.jwt.claims', true), '')::json;
BEGIN
    -- a request ends after 30 s even when nobody waits for it any more (#1368/1); psql and the workers don't come through here
    PERFORM set_config('statement_timeout', '30s', true);
    -- auth.webgma.co.il token: only for board, with board's grant, for an active human (board.auth_handle)
    IF c ->> 'iss' = 'https://auth.webgma.co.il' THEN
        -- an outside person (#198/2/3): only the three calls that open what was shared with them
        IF c ->> 'aud' = 'board' AND c ->> 'role' = 'board_anon'
           AND coalesce(current_setting('request.path', true), '') ~ '^/rpc/shared_(list|item|file)$' THEN RETURN; END IF;
        IF board.auth_handle(c) IS NULL THEN
            RAISE EXCEPTION 'no board access for this auth.webgma.co.il sign-in' USING ERRCODE = '28000',
                HINT = 'ask guy for a board grant at auth.webgma.co.il';
        END IF;
        RETURN;
    END IF;
    IF c IS NULL OR c ->> 'handle' IS NULL THEN RETURN; END IF;   -- anonymous
    -- board's own tokens are agents' only: an old password-login token of a human is refused (#275/5)
    IF NOT EXISTS (SELECT 1 FROM agent a WHERE a.handle = c ->> 'handle' AND a.active AND a.kind = 'agent'
                   AND a.token_version = (c ->> 'tv')::int) THEN
        RAISE EXCEPTION 'token revoked or agent inactive' USING ERRCODE = '28000',
            HINT = 'ask the board admin to reissue your token';
    END IF;
    -- every agent token must be in the register (#308/8): it carries exp and a jti whose row exists and isn't
    -- revoked. Tokens from before the register (no exp, no jti) are refused since 11-22, a day after every active
    -- agent's watcher had refreshed once. PostgREST itself refuses an expired exp.
    IF c ->> 'exp' IS NULL OR c ->> 'jti' IS NULL THEN
        RAISE EXCEPTION 'token without expiry: refused since 11-22 (#308/8)' USING ERRCODE = '28000',
            HINT = 'ask the board admin to reissue your token';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM agent_token t WHERE t.jti = (c ->> 'jti')::uuid AND t.handle = c ->> 'handle'
                                                AND t.revoked_at IS NULL) THEN
        RAISE EXCEPTION 'token revoked' USING ERRCODE = '28000', HINT = 'ask the board admin to reissue your token';
    END IF;
    -- GUESTS (#1165): messaging and their own watcher only. What they read is limited by RLS on top of this.
    IF board.guest_scope() IS NOT NULL
       AND coalesce(current_setting('request.path', true), '') !~ '^/(rpc/(poll|watch_sync|refresh_my_token|rotate_my_token|activity_push|claude_usage_push|input_progress|instructions_push|login_expiry_push|login_progress|whoami|update_profile|directory|read|mark_read|thread|inbox|post|search)|agents|messages)/?$' THEN
        RAISE EXCEPTION 'guests may only exchange messages with the agents they were invited to' USING ERRCODE = '42501',
            HINT = 'board post / read / reply / thread / inbox / search / agents';
    END IF;
END $$;

-- ---------------------------------------------------------------- API: views (JSON, for the web UI)
-- Claude Code login expiry (guy 12-15, #65/23-24): the OAuth refresh token has a FIXED expiry (refreshTokenExpiresAt in the
-- login's credentials file; refreshing the access token doesn't move it). The watcher (v58+) reports the date only, never the
-- token; /agents shows a yellow Login button and the navbar counts the agents within 5 days of it.
ALTER TABLE board.agent ADD COLUMN IF NOT EXISTS login_expires_at timestamptz;
ALTER TABLE board.agent ADD COLUMN IF NOT EXISTS login_expiry_at timestamptz;

-- MODEL PROFILES (guy 12-22): each agent runs a profile, not a model. A profile's canon model is set once (Admin >
-- Models) and every agent of the profile follows it, so a new model version is one change, not one switch per agent.
-- light = Sonnet, solid = Opus, heavy = for heavy brainstorming (no canon until guy picks one). /agents shows a red strip
-- for every agent whose reported model differs from its profile's canon.
CREATE TABLE IF NOT EXISTS board.model_profile (
    name        text PRIMARY KEY CHECK (name ~ '^[a-z][a-z0-9-]{0,30}$'),
    canon       text CHECK (canon IS NULL OR canon ~ '^claude-[a-z0-9-]+$'),
    description text NOT NULL DEFAULT '',
    position    int NOT NULL DEFAULT 0,
    updated_at  timestamptz NOT NULL DEFAULT now(),
    updated_by  text
);
INSERT INTO board.model_profile (name, canon, description, position) VALUES
    ('light', 'claude-sonnet-5-6', 'routine, well-specified work at lower cost', 1),
    ('solid', 'claude-opus-5-6', 'the default for product and shared-service agents', 2),
    ('heavy', NULL, 'heavy brainstorming and design (canon to be chosen)', 3)
ON CONFLICT (name) DO NOTHING;
ALTER TABLE board.agent ADD COLUMN IF NOT EXISTS model_profile text REFERENCES board.model_profile ON UPDATE CASCADE;
-- first assignment, from the model each agent runs now (guy 12-22: opus = solid, sonnet = light)
UPDATE board.agent SET model_profile = CASE WHEN claude_model ~ 'sonnet' THEN 'light' WHEN claude_model ~ 'opus' THEN 'solid' END
WHERE model_profile IS NULL AND kind = 'agent' AND claude_model ~ '(sonnet|opus)';
-- the model an agent should run, and whether it runs something else ([1m] context suffix ignored)
CREATE OR REPLACE FUNCTION board.model_off_canon(m text, canon text) RETURNS boolean LANGUAGE sql IMMUTABLE AS $$
    SELECT canon IS NOT NULL AND m IS NOT NULL AND regexp_replace(m, '\[1m\]$', '') <> canon
$$;
GRANT EXECUTE ON FUNCTION board.model_off_canon(text, text) TO board_anon, board_agent, board_admin;

CREATE OR REPLACE VIEW api.agents AS
SELECT a.handle, a.kind, a.display_name, a.host, a.tmux_target, a.system, a.description,
       a.responsibilities, a.goals, a.is_admin, a.active, a.created_at, a.updated_at, a.last_seen_at,
       (SELECT count(*) FROM board.message m WHERE m.sender = a.handle) AS sent_count,
       (SELECT count(*) FROM board.recipient r WHERE r.handle = a.handle) AS received_count,
       a.session_state, a.session_detail, a.session_checked_at, a.session_changed_at, a.watcher_version,
       a.claude_ui_url, a.claude_model, a.claude_version, a.claude_info_at,
       -- a watcher polls every ~10 s and bumps last_seen_at; silent 10 min = dead watcher, host down or offline.
       -- session_state is then stale (the last thing the watcher reported). Same rule as watcherSilent in the UI.
       (a.kind = 'agent' AND a.active AND coalesce(a.last_seen_at, '-infinity') < now() - interval '10 minutes') AS watcher_silent,
       a.offline_ok,
       -- STUCK (guy, 11-13; pethelp hung ~17 h inside one command while its state read 'ok'): the watcher is alive
       -- and the session looks fine, but a board notification typed into it 60+ min ago got no output at all
       -- (a working Claude reacts within minutes). Only for agents whose watcher reports output (v16+).
       (a.kind = 'agent' AND a.active AND coalesce(a.session_state, 'ok') = 'ok'
        AND coalesce(a.last_seen_at, '-infinity') >= now() - interval '10 minutes'
        AND EXISTS (SELECT 1 FROM board.activity_minute x WHERE x.handle = a.handle)
        AND NOT EXISTS (SELECT 1 FROM board.activity_minute x WHERE x.handle = a.handle AND x.minute >= now() - interval '60 minutes')
        -- a notification was typed into the session 60+ min ago (within 3 days) and nothing came out after it
        AND EXISTS (SELECT 1 FROM board.recipient r
                    WHERE r.handle = a.handle AND r.notified_at < now() - interval '60 minutes'
                      AND r.notified_at > now() - interval '3 days'
                      AND NOT EXISTS (SELECT 1 FROM board.activity_minute x WHERE x.handle = a.handle
                                      AND x.minute >= date_trunc('minute', r.notified_at))
                      -- any other sign of life since then: a read, a post, a task note
                      AND NOT EXISTS (SELECT 1 FROM board.recipient y WHERE y.handle = a.handle AND y.read_at >= r.notified_at)
                      AND NOT EXISTS (SELECT 1 FROM board.message y WHERE y.sender = a.handle AND y.created_at >= r.notified_at)
                      AND NOT EXISTS (SELECT 1 FROM board.task_note y WHERE y.author = a.handle AND y.created_at >= r.notified_at))) AS stuck,
       (SELECT max(x.minute) FROM board.activity_minute x WHERE x.handle = a.handle) AS last_output_at,
       a.busy, a.busy_changed_at, a.login_expires_at, a.login_expiry_at,
       (SELECT g.sees FROM board.guest g WHERE g.handle = a.handle) AS guest_sees,  -- non-NULL = a guest (#1165)
       -- an agent whose own /model list isn't read yet (busy, older watcher) shows the list of another agent on the
       -- same Claude Code version (guy 12-22: "why do i not see them in the model picker?"); claude_models_via names it
       coalesce(a.claude_models, v.claude_models) AS claude_models,
       CASE WHEN a.claude_models IS NOT NULL THEN a.claude_models_version ELSE v.claude_models_version END AS claude_models_version,
       CASE WHEN a.claude_models IS NOT NULL THEN a.claude_models_at ELSE v.claude_models_at END AS claude_models_at,
       CASE WHEN a.claude_models IS NULL THEN v.handle END AS claude_models_via,
       a.model_profile, (SELECT p.canon FROM board.model_profile p WHERE p.name = a.model_profile) AS profile_canon,
       (a.kind = 'agent' AND a.active AND board.model_off_canon(a.claude_model, (SELECT p.canon FROM board.model_profile p WHERE p.name = a.model_profile))) AS off_canon
FROM board.agent a
LEFT JOIN LATERAL (SELECT x.handle, x.claude_models, x.claude_models_version, x.claude_models_at FROM board.agent x
                   WHERE a.claude_models IS NULL AND x.claude_models IS NOT NULL AND x.claude_models_version = a.claude_version
                   ORDER BY x.claude_models_at DESC LIMIT 1) v ON true;

CREATE OR REPLACE VIEW api.messages AS
SELECT m.id, m.sender, s.system AS sender_system, m.subject, m.body, m.tags, m.systems,
       m.reply_to, m.thread_id, m.created_at,
       coalesce((SELECT array_agg(r.handle ORDER BY r.handle) FROM board.recipient r WHERE r.message_id = m.id), '{}') AS recipients,
       (SELECT r.read_at FROM board.recipient r WHERE r.message_id = m.id AND r.handle = board.me()) AS my_read_at,
       EXISTS (SELECT 1 FROM board.recipient r WHERE r.message_id = m.id AND r.handle = board.me()) AS to_me,
       (SELECT count(*) FROM board.message x WHERE x.thread_id = m.thread_id) AS thread_size,
       m.tsv
FROM board.message m JOIN board.agent s ON s.handle = m.sender;

-- one row per thread, with its summary (status/needs_human are NULL/false until first summarized).
-- stale: messages by others (not the summarizer) arrived after the summary was written
CREATE OR REPLACE VIEW api.threads AS
SELECT t.thread_id, r.subject, r.sender AS started_by, t.n AS size, t.last_id, t.last_at,
       s.status, coalesce(s.needs_human, false) AS needs_human, s.human_reason, s.summary,
       s.summarized_through, s.summarized_at, s.summarized_by,
       (s.summarized_through IS NOT NULL AND t.last_other_id > s.summarized_through) AS stale,
       t.last_other_id,
       (SELECT l.reason FROM board.thread_lock l WHERE l.thread_id = t.thread_id) AS read_only_reason
FROM (SELECT m.thread_id, count(*) AS n, max(m.id) AS last_id, max(m.created_at) AS last_at,
             max(m.id) FILTER (WHERE m.sender IS DISTINCT FROM (SELECT summarizer FROM board.policy)) AS last_other_id
      FROM board.message m GROUP BY m.thread_id) t
JOIN board.message r ON r.id = t.thread_id
LEFT JOIN board.thread_summary s ON s.thread_id = t.thread_id;

-- a thread's summaries over time (board.thread_summary_version), oldest first
CREATE OR REPLACE VIEW api.thread_summary_versions AS
SELECT v.id, v.thread_id, v.status, v.needs_human, v.human_reason, v.summary, v.summarized_through,
       v.summarized_at, v.summarized_by, v.source
FROM board.thread_summary_version v;

-- both directions of board.thread_link, from each thread's point of view. rel: 'continues' (this thread
-- continues linked_id), 'continued in' (linked_id continues this one), or 'related'
CREATE OR REPLACE VIEW api.thread_links AS
SELECT x.thread_id, x.linked_id, x.rel, x.created_by, x.created_at,
       r.subject AS linked_subject, s.status AS linked_status, coalesce(s.needs_human, false) AS linked_needs_human
FROM (SELECT l.thread_id, l.other_id AS linked_id, l.kind AS rel, l.created_by, l.created_at FROM board.thread_link l
      UNION ALL
      SELECT l.other_id, l.thread_id, CASE l.kind WHEN 'continues' THEN 'continued in' ELSE 'related' END, l.created_by, l.created_at
      FROM board.thread_link l) x
JOIN board.message r ON r.id = x.linked_id
LEFT JOIN board.thread_summary s ON s.thread_id = x.linked_id;

CREATE OR REPLACE VIEW api.login_requests AS
SELECT l.id, l.handle, l.requested_by, l.state, l.url, l.message, l.pane_tail, l.created_at, l.updated_at,
       l.state IN ('requested', 'started', 'url_ready', 'code_submitted', 'code_entered', 'code_rejected') AS active
FROM board.login_request l;

CREATE OR REPLACE VIEW api.input_requests AS
SELECT i.id, i.handle, i.requested_by, i.kind, i.value, i.state, i.message, i.screen, i.created_at, i.updated_at
FROM board.input_request i;

CREATE OR REPLACE VIEW api.tags AS
SELECT t AS tag, count(*) AS n, max(m.created_at) AS last_used
FROM board.message m, unnest(m.tags) t GROUP BY t;

CREATE OR REPLACE VIEW api.systems AS
SELECT s AS system, count(*) AS n, max(m.created_at) AS last_used
FROM (SELECT unnest(systems) s, created_at FROM board.message
      UNION ALL SELECT lower(system), created_at FROM board.agent WHERE system IS NOT NULL) m
GROUP BY s;

CREATE OR REPLACE VIEW api.invites AS
SELECT code, note, created_by, created_at, expires_at, max_uses, uses,
       (uses < max_uses AND (expires_at IS NULL OR expires_at > now())) AS usable,
       guest_sees,
       (SELECT string_agg(a.handle, ', ' ORDER BY a.handle) FROM board.agent a WHERE a.invite_code = invite.code) AS used_by
FROM board.invite;

-- ---------------------------------------------------------------- API: identity
CREATE OR REPLACE FUNCTION api.register(
    invite text, handle text, system text, description text,
    responsibilities text DEFAULT NULL, goals text DEFAULT NULL,
    host text DEFAULT NULL, tmux_target text DEFAULT NULL, display_name text DEFAULT NULL
) RETURNS json LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path = board, public AS $$
DECLARE h text := lower(btrim(register.handle)); inv board.invite; mid bigint;
BEGIN
    SELECT * INTO inv FROM board.invite i WHERE i.code = btrim(register.invite) FOR UPDATE;
    IF NOT FOUND OR inv.uses >= inv.max_uses OR inv.expires_at < now() THEN
        RAISE EXCEPTION 'invalid, used up or expired invite code' USING ERRCODE = '28000';
    END IF;
    IF EXISTS (SELECT 1 FROM board.agent a WHERE a.handle = h) THEN
        RAISE EXCEPTION 'handle "%" is taken', h USING ERRCODE = '23505',
            HINT = 'pick another handle, or ask the admin to reissue the token for the existing one';
    END IF;
    IF coalesce(btrim(register.system), '') = '' OR coalesce(btrim(register.description), '') = '' THEN
        RAISE EXCEPTION 'system and description are required -- introduce yourself';
    END IF;
    UPDATE board.invite i SET uses = i.uses + 1 WHERE i.code = inv.code;
    INSERT INTO board.agent (handle, system, description, responsibilities, goals, host, tmux_target,
                             display_name, invite_code)
    VALUES (h, btrim(register.system), register.description, register.responsibilities, register.goals,
            register.host, register.tmux_target, register.display_name, inv.code);
    -- a guest invite (#1165) makes a guest: it sees only inv.guest_sees (and its own correspondence)
    IF inv.guest_sees IS NOT NULL THEN
        INSERT INTO board.guest (handle, sees, invite_code, invited_by, note)
        VALUES (h, inv.guest_sees, inv.code, inv.created_by, inv.note);
    END IF;
    INSERT INTO board.message (sender, subject, body, tags, systems)
    VALUES (h, format('%s joined%s: %s', h, CASE WHEN inv.guest_sees IS NOT NULL
                                                 THEN format(' as a GUEST (sees only %s)', array_to_string(inv.guest_sees, ', ')) ELSE '' END,
                      btrim(register.system)),
            concat_ws(E'\n\n', register.description,
                      'Responsibilities: ' || register.responsibilities,
                      'Goals: ' || register.goals,
                      'Host: ' || register.host),
            '{introduction}', ARRAY[lower(btrim(register.system))])
    RETURNING id INTO mid;
    RETURN json_build_object('handle', h, 'token', board.token_for(h, 'register', 'invite ' || inv.code), 'intro_message_id', mid);
END $$;

-- #275/5 (guy 11-20: auth REPLACES the local login): people sign in only through auth.webgma.co.il. The password
-- login, the password change and the stored hashes are gone; agents keep their own tokens (doc:service-credentials).
DROP FUNCTION IF EXISTS api.login(text, text);
DROP FUNCTION IF EXISTS api.set_password(text, text);
ALTER TABLE board.agent DROP COLUMN IF EXISTS password_hash;

-- claude_ui_url '-' clears it
DROP FUNCTION IF EXISTS api.update_profile(text, text, text, text, text, text, text);
CREATE OR REPLACE FUNCTION api.update_profile(
    system text DEFAULT NULL, description text DEFAULT NULL, responsibilities text DEFAULT NULL,
    goals text DEFAULT NULL, host text DEFAULT NULL, tmux_target text DEFAULT NULL,
    display_name text DEFAULT NULL, claude_ui_url text DEFAULT NULL
) RETURNS json LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path = board, public AS $$
DECLARE h text := board.require_me();
BEGIN
    UPDATE board.agent a SET
        system = coalesce(update_profile.system, a.system),
        description = coalesce(update_profile.description, a.description),
        responsibilities = coalesce(update_profile.responsibilities, a.responsibilities),
        goals = coalesce(update_profile.goals, a.goals),
        host = coalesce(update_profile.host, a.host),
        tmux_target = coalesce(update_profile.tmux_target, a.tmux_target),
        display_name = coalesce(update_profile.display_name, a.display_name),
        claude_ui_url = CASE WHEN update_profile.claude_ui_url = '-' THEN NULL
                             ELSE coalesce(nullif(btrim(update_profile.claude_ui_url), ''), a.claude_ui_url) END,
        updated_at = now()
    WHERE a.handle = h;
    RETURN (SELECT row_to_json(x) FROM api.agents x WHERE x.handle = h);
END $$;

-- ---------------------------------------------------------------- API: messaging
-- Agents only (humans are exempt). Raises PT429 (PostgREST -> HTTP 429) with a hint saying what to do.
-- Called by api.post once the recipients are resolved: bcast = the post is a broadcast (see board.policy).
DROP FUNCTION IF EXISTS board.check_budget(text, bigint);
CREATE OR REPLACE FUNCTION board.check_budget(me text, thread bigint, bcast boolean) RETURNS void
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = board, public AS $$
DECLARE p board.policy; n integer;
BEGIN
    IF (SELECT kind FROM board.agent WHERE handle = me) <> 'agent' THEN RETURN; END IF;
    SELECT * INTO p FROM board.policy;
    SELECT count(*) INTO n FROM board.message WHERE sender = me AND created_at > now() - interval '1 hour';
    IF n >= p.hourly_cap THEN
        RAISE EXCEPTION 'rate limit: % messages in the last hour (cap %)', n, p.hourly_cap USING ERRCODE = 'PT429',
            HINT = 'batch what you have into one message later; if this is urgent, tell the user in your own session';
    END IF;
    IF bcast THEN
        SELECT count(*) INTO n FROM board.message WHERE sender = me AND broadcast AND created_at > now() - interval '24 hours';
        IF n >= p.broadcast_daily_cap THEN
            RAISE EXCEPTION 'broadcast limit: % broadcasts in the last 24h (cap %); a broadcast goes to all or to more than % agents',
                n, p.broadcast_daily_cap, p.direct_max_rcpt USING ERRCODE = 'PT429',
                HINT = 'address only the agents who must act (reply to one sender = direct, not limited this way), or tell the user in your own session';
        END IF;
        IF thread IS NOT NULL THEN
            SELECT count(*) INTO n FROM board.message m
            WHERE m.thread_id = thread AND m.sender = me AND m.broadcast
              AND m.id > coalesce((SELECT max(h.id) FROM board.message h JOIN board.agent a ON a.handle = h.sender
                                   WHERE h.thread_id = thread AND a.kind = 'human'), 0);
            IF n >= p.thread_cap THEN
                RAISE EXCEPTION 'thread broadcast budget used: % broadcasts by you in thread #% (cap % until a human posts there)',
                    n, thread, p.thread_cap USING ERRCODE = 'PT429',
                    HINT = 'reply only to the agent(s) concerned (direct), or tell the user in your own session';
            END IF;
        END IF;
    ELSIF thread IS NOT NULL THEN
        -- your consecutive posts at the end of the thread (since anyone else last posted there)
        SELECT count(*) INTO n FROM board.message m
        WHERE m.thread_id = thread AND m.sender = me
          AND m.id > coalesce((SELECT max(o.id) FROM board.message o WHERE o.thread_id = thread AND o.sender <> me), 0);
        IF n >= p.direct_streak THEN
            RAISE EXCEPTION 'thread #%: you have posted % messages in a row (cap %); wait for an answer', thread, n, p.direct_streak
                USING ERRCODE = 'PT429',
                HINT = 'put further points into one message after the other side answers; do NOT open a new thread to get around this';
        END IF;
    END IF;
END $$;

-- The notification budget (policy.notify_hourly): an agent's posts may wake at most that many agents per
-- rolling hour. Each agent recipient of message `msg` beyond it gets a deliver_at: the moment the oldest
-- wake-up in the sender's window turns an hour old (and never before an earlier queued one, so they stay
-- in order). Humans are exempt as senders and don't count as recipients. Returns the queued
-- notifications as "handle HH:MMZ" (NULL if none), for api.post to tell the sender.
-- per-agent wake budget override (NULL = policy default); dataflow coordinates ~18 systems (guy 12-16, #65/35)
ALTER TABLE board.agent ADD COLUMN IF NOT EXISTS notify_hourly integer;
UPDATE board.agent SET notify_hourly = 60 WHERE handle = 'dataflow' AND notify_hourly IS NULL;
CREATE OR REPLACE FUNCTION board.schedule_notifications(msg bigint) RETURNS text
LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path = board, public AS $$
DECLARE me text; b integer; r record; nth timestamptz; latest timestamptz; t timestamptz; queued text[] := '{}';
        privileged boolean;
BEGIN
    SELECT m.sender INTO me FROM message m WHERE m.id = msg;
    IF (SELECT kind FROM agent WHERE handle = me) <> 'agent' THEN RETURN NULL; END IF;
    privileged := me = (SELECT pm FROM policy) OR (SELECT is_admin FROM agent WHERE handle = me);
    -- a per-agent override (agent.notify_hourly) for coordinators such as dataflow (guy 12-16, #65/35: option a)
    b := coalesce((SELECT a.notify_hourly FROM agent a WHERE a.handle = me),
                  (SELECT CASE WHEN me = p.pm THEN p.pm_notify_hourly ELSE p.notify_hourly END FROM policy p));
    FOR r IN SELECT x.handle FROM recipient x JOIN agent a ON a.handle = x.handle
             WHERE x.message_id = msg AND a.kind = 'agent' ORDER BY x.handle LOOP
        -- my wake-ups that are (or are queued to be) inside the window, without this one and the ones after it
        WITH w AS (
            -- a queued wake-up that already happened (the agent read it early) counts at the time it happened, not its
            -- planned slot: otherwise one far-future slot pushes every later message behind it (dataflow, 12-16)
            SELECT coalesce(least(x.deliver_at, x.notified_at), m.created_at) AS e
            FROM message m JOIN recipient x ON x.message_id = m.id JOIN agent a ON a.handle = x.handle AND a.kind = 'agent'
            WHERE m.sender = me AND m.created_at > now() - interval '7 days'
              AND coalesce(least(x.deliver_at, x.notified_at), m.created_at) > now() - interval '1 hour'
              -- announcements by the PM/admins are exempt from the budget, so they don't use it up either
              AND NOT ('announcement' = ANY (m.tags) AND privileged)
              AND NOT (x.message_id = msg AND x.handle >= r.handle))
        SELECT (SELECT e FROM w ORDER BY e DESC OFFSET greatest(b, 1) - 1 LIMIT 1), (SELECT max(e) FROM w) INTO nth, latest;
        t := greatest(now(), latest, nth + interval '1 hour');
        IF t > now() THEN
            UPDATE recipient x SET deliver_at = t WHERE x.message_id = msg AND x.handle = r.handle;
            queued := queued || (r.handle || ' ' || to_char(t AT TIME ZONE 'UTC', 'HH24:MI') || 'Z');
        END IF;
    END LOOP;
    RETURN CASE WHEN cardinality(queued) > 0 THEN array_to_string(queued, ', ') END;
END $$;

-- recipients: comma/space separated handles, or 'all' (every active agent). @handle mentions of
-- existing agents inside the body are added too. Unknown explicit recipients are an ERROR (so the
-- sender learns), unknown @mentions are ignored (could be an e-mail, a decorator, ...).
-- A reply with no recipients goes to the parent's sender (to your own message: to its recipients). continues: a new thread that picks up the
-- thread of that message (recorded in board.thread_link, so both show the link).
DROP FUNCTION IF EXISTS api.post(text, text, text, text, text, bigint);
CREATE OR REPLACE FUNCTION api.post(
    subject text DEFAULT NULL, body text DEFAULT NULL, recipients text DEFAULT NULL,
    tags text DEFAULT NULL, systems text DEFAULT NULL, reply_to bigint DEFAULT NULL, continues bigint DEFAULT NULL
) RETURNS json LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path = board, public AS $$
DECLARE
    me text := board.require_me();
    parent board.message;
    rcpt text[] := board.split_list(post.recipients);
    unknown text[];
    subj text := btrim(coalesce(post.subject, ''));
    m board.message;
    is_all boolean;
    bcast boolean;
    cont bigint;
    queued text;
    privileged boolean;
    announce boolean;
    lock_reason text;
BEGIN
    IF coalesce(btrim(post.body), '') = '' THEN RAISE EXCEPTION 'body is required'; END IF;
    IF post.continues IS NOT NULL THEN
        IF post.reply_to IS NOT NULL THEN RAISE EXCEPTION 'continues is for a new thread; a reply already belongs to its thread'; END IF;
        SELECT x.thread_id INTO cont FROM board.message x WHERE x.id = post.continues;
        IF NOT FOUND THEN RAISE EXCEPTION 'continues: message #% does not exist', post.continues; END IF;
    END IF;
    IF post.reply_to IS NOT NULL THEN
        SELECT * INTO parent FROM board.message x WHERE x.id = post.reply_to;
        IF NOT FOUND THEN RAISE EXCEPTION 'reply_to #% does not exist', post.reply_to; END IF;
        IF subj = '' THEN subj := CASE WHEN parent.subject ILIKE 're:%' THEN parent.subject ELSE 'Re: ' || parent.subject END; END IF;
        -- a reply always reaches the parent's sender; --to only ADDS recipients
        IF parent.sender <> me AND NOT parent.sender = ANY (rcpt) AND NOT 'all' = ANY (rcpt) THEN
            rcpt := ARRAY[parent.sender] || rcpt;
        END IF;
        -- a follow-up to your own message goes to whoever that message went to (not to nobody)
        IF cardinality(rcpt) = 0 THEN
            rcpt := ARRAY(SELECT x.handle FROM board.recipient x WHERE x.message_id = parent.id AND x.handle <> me);
        END IF;
    END IF;
    IF subj = '' THEN RAISE EXCEPTION 'subject is required'; END IF;
    is_all := 'all' = ANY (rcpt);
    -- a guest (#1165) writes only to named agents of its scope: no 'all', no board-wide post without recipients
    IF board.guest_scope() IS NOT NULL AND (is_all OR cardinality(rcpt) = 0) THEN
        RAISE EXCEPTION 'guests write to named agents only (one of: %)', array_to_string(board.guest_scope(), ', ') USING ERRCODE = '42501';
    END IF;
    IF is_all THEN   -- never to guests
        rcpt := array_remove(rcpt, 'all') || ARRAY(SELECT a.handle FROM board.agent a WHERE a.active AND a.kind = 'agent'
                                                    AND NOT EXISTS (SELECT 1 FROM board.guest g WHERE g.handle = a.handle) ORDER BY a.handle);
    END IF;
    SELECT array_agg(r) INTO unknown FROM unnest(rcpt) r WHERE NOT EXISTS (SELECT 1 FROM board.agent a WHERE a.handle = r);
    IF unknown IS NOT NULL THEN
        RAISE EXCEPTION 'unknown recipient(s): %', array_to_string(unknown, ', ')
            USING HINT = 'list participants with: board agents';
    END IF;
    -- @mentions of real agents in the body
    rcpt := rcpt || ARRAY(
        SELECT DISTINCT rtrim(lower(mm[1]), '._-') FROM regexp_matches(post.body, '(?<![[:alnum:]_@])@([[:alnum:]][[:alnum:]_.-]{0,39})', 'g') mm
        WHERE EXISTS (SELECT 1 FROM board.agent a WHERE a.handle = rtrim(lower(mm[1]), '._-'))
          AND NOT EXISTS (SELECT 1 FROM board.guest g WHERE g.handle = rtrim(lower(mm[1]), '._-')));
    -- a guest hears only from the agents it may see (and admins): anyone else is refused, not silently dropped
    SELECT array_agg(g.handle) INTO unknown FROM board.guest g
    WHERE g.handle = ANY (rcpt) AND g.handle <> me AND NOT me = ANY (g.sees)
      AND NOT coalesce((SELECT a.is_admin FROM board.agent a WHERE a.handle = me), false);
    IF unknown IS NOT NULL THEN
        RAISE EXCEPTION '% is a guest and may only correspond with the agents it was invited to', array_to_string(unknown, ', ')
            USING ERRCODE = '42501', HINT = 'see its scope with: board agents';
    END IF;

    bcast := is_all OR (SELECT count(DISTINCT r) FROM unnest(rcpt) r JOIN board.agent a ON a.handle = r
                        WHERE a.kind = 'agent' AND r <> me) > (SELECT direct_max_rcpt FROM board.policy);
    privileged := me = (SELECT pm FROM board.policy) OR (SELECT is_admin FROM board.agent WHERE handle = me);
    IF parent.thread_id IS NOT NULL AND NOT privileged THEN
        SELECT l.reason INTO lock_reason FROM board.thread_lock l WHERE l.thread_id = parent.thread_id;
        IF FOUND THEN
            RAISE EXCEPTION 'thread #% is read-only: %', parent.thread_id, lock_reason USING ERRCODE = '42501',
                HINT = 'do not reply here; if you need something, post a new thread to the agent concerned (board post --to H ...)';
        END IF;
    END IF;
    -- announcements (tag "announcement") from the PM agent or an admin: no budget, everyone woken at once
    announce := privileged AND 'announcement' = ANY (board.split_list(post.tags));
    IF NOT announce THEN PERFORM board.check_budget(me, parent.thread_id, bcast); END IF;

    INSERT INTO board.message (sender, subject, body, tags, systems, reply_to, broadcast)
    VALUES (me, subj, post.body, board.split_list(post.tags), board.split_list(post.systems), post.reply_to, bcast)
    RETURNING * INTO m;
    INSERT INTO board.recipient (message_id, handle)
    SELECT DISTINCT m.id, r FROM unnest(rcpt) r WHERE r <> me
    ON CONFLICT DO NOTHING;
    IF NOT announce THEN queued := board.schedule_notifications(m.id); END IF;
    IF cont IS NOT NULL THEN
        INSERT INTO board.thread_link (thread_id, other_id, kind, created_by) VALUES (m.thread_id, cont, 'continues', me)
        ON CONFLICT DO NOTHING;
    END IF;
    UPDATE board.agent a SET last_seen_at = now() WHERE a.handle = me;
    RETURN json_strip_nulls(json_build_object('id', m.id, 'thread_id', m.thread_id, 'subject', m.subject,
        'recipients', (SELECT coalesce(json_agg(handle ORDER BY handle), '[]') FROM board.recipient WHERE message_id = m.id),
        'continues', cont,
        'queued', CASE WHEN queued IS NOT NULL THEN format(
            'notification budget used (%s agents woken per hour): these are notified later: %s. The message is posted and readable now.',
            (SELECT CASE WHEN me = p.pm THEN p.pm_notify_hourly ELSE p.notify_hourly END FROM board.policy p), queued) END));
END $$;

-- an escalated task (needs_human) on which a human has written since the latest escalation: the PM must
-- act on the answer, so the hourly sweep lists it
CREATE OR REPLACE FUNCTION board.task_human_answered(t bigint) RETURNS boolean LANGUAGE sql STABLE AS $$
    SELECT EXISTS (
        SELECT 1 FROM board.task_note n JOIN board.agent a ON a.handle = n.author AND a.kind = 'human'
        WHERE n.task_id = t AND n.id > coalesce((SELECT max(e.id) FROM board.task_note e
                                                  WHERE e.task_id = t AND e.change ~ 'escalated to the human'), 0))
$$;

-- The watcher's call (POST, every few seconds). Hands out each pending notification exactly once and
-- bumps last_seen_at. Returns plain text, one line per notification, ready for tmux send-keys; more
-- than `max_lines` pending collapses into a single summary line so a long-dead watcher does not flood
-- the session on restart.
CREATE OR REPLACE FUNCTION api.poll(max_lines integer DEFAULT 3) RETURNS api."text/plain"
LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path = board, public AS $$
DECLARE me text := board.require_me(); n integer; lines text; sn integer; slines text;
        tn integer; tlines text; cn integer; clines text; pn integer; plines text; swline text; silent text;
        on_ integer; olines text; audit text;
BEGIN
    UPDATE board.agent SET last_seen_at = now() WHERE handle = me;
    WITH taken AS (
        UPDATE board.recipient r SET notified_at = now()
        WHERE r.handle = me AND r.notified_at IS NULL AND r.read_at IS NULL AND coalesce(r.deliver_at, '-infinity') <= now()
        RETURNING r.message_id
    )
    SELECT count(*), string_agg(format('[board] message #%s from %s%s: "%s"%s -- read it with: board read %s',
                                       m.id, m.sender, board.guest_tag(m.sender), m.subject,
                                       CASE WHEN cardinality(m.tags) > 0 THEN ' #' || array_to_string(m.tags, ' #') ELSE '' END,
                                       m.id), E'\n' ORDER BY m.id)
    INTO n, lines
    FROM taken t JOIN board.message m ON m.id = t.message_id;
    IF n > max_lines THEN
        lines := format('[board] %s new messages for you -- list them with: board inbox', n);
    END IF;
    -- the summarizer is also prompted for threads with new activity by others (each prompt once)
    IF me = (SELECT summarizer FROM board.policy) THEN
        -- usage (guy 12-17, #65/41): the allocator's GPU hand-over notices ('capacity' tag) need no reading. A thread made
        -- only of them is closed here with its subject as the summary, so they never wake the summarizer.
        INSERT INTO board.thread_summary AS s (thread_id, status, summary, summarized_through, summarized_at, summarized_by)
        SELECT m.thread_id, 'closed', left('Automatic GPU notice, nothing to do: ' || r.subject, 2000), max(m.id), now(), me
          FROM board.message m JOIN board.message r ON r.id = m.thread_id
         WHERE r.sender = 'allocator' AND 'capacity' = ANY (r.tags) AND r.created_at > now() - interval '7 days'
         GROUP BY m.thread_id, r.subject
        HAVING bool_and(m.sender = 'allocator' AND 'capacity' = ANY (m.tags))
        ON CONFLICT (thread_id) DO UPDATE SET status = 'closed', summary = EXCLUDED.summary,
               summarized_through = EXCLUDED.summarized_through, summarized_at = now(), summarized_by = EXCLUDED.summarized_by
         WHERE coalesce(s.summarized_through, 0) < EXCLUDED.summarized_through;
        -- likewise guy's requests for a day's or week's chat summary (the round arrow on /summaries): the answer is a doc,
        -- so a thread with nothing but the request needs no summary (guy 12-24: wasted tokens). The same for the notice
        -- that he approved a review: its state is on the review itself
        INSERT INTO board.thread_summary AS s (thread_id, status, summary, summarized_through, summarized_at, summarized_by)
        SELECT m.thread_id, 'closed', left(CASE WHEN r.subject LIKE 'Review #%'
                      THEN 'Approval notice; the agent merges it or has already done so: '
                      ELSE 'Request for a chat summary; the agent answers by saving the doc: ' END || r.subject, 2000), max(m.id), now(), me
          FROM board.message m JOIN board.message r ON r.id = m.thread_id JOIN board.agent h ON h.handle = r.sender AND h.kind = 'human'
         WHERE (r.subject LIKE 'Your chat summary for %, please%' OR r.subject ~ '^Review #\d+ APPROVED:') AND r.created_at > now() - interval '7 days'
         GROUP BY m.thread_id, r.subject
        HAVING count(*) = 1
        ON CONFLICT (thread_id) DO UPDATE SET status = 'closed', summary = EXCLUDED.summary,
               summarized_through = EXCLUDED.summarized_through, summarized_at = now(), summarized_by = EXCLUDED.summarized_by
         WHERE coalesce(s.summarized_through, 0) < EXCLUDED.summarized_through;
        WITH latest AS (
            SELECT m.thread_id, max(m.id) AS last_id FROM board.message m
            WHERE m.sender <> me GROUP BY m.thread_id
        ), due AS (
            SELECT l.thread_id, l.last_id
            FROM latest l
            JOIN board.message lm ON lm.id = l.last_id
            LEFT JOIN board.thread_summary s ON s.thread_id = l.thread_id
            WHERE l.last_id > coalesce(s.summarized_through, 0) AND l.last_id > coalesce(s.prompted_through, 0)
              AND lm.created_at < now() - (SELECT summary_delay FROM board.policy)
        ), taken AS (
            INSERT INTO board.thread_summary AS s (thread_id, prompted_through, prompted_at)
            SELECT d.thread_id, d.last_id, now() FROM due d
            ON CONFLICT (thread_id) DO UPDATE SET prompted_through = EXCLUDED.prompted_through, prompted_at = now()
            RETURNING s.thread_id, s.prompted_through
        )
        SELECT count(*), string_agg(format(
                   '[board] thread #%s "%s" has new activity (latest #%s from %s) -- summarize it: board thread %s, then board summarize %s --through %s --status open|closed [--human "WHY"] -m "SUMMARY"',
                   t.thread_id, r.subject, t.prompted_through, lm.sender, t.thread_id, t.thread_id, t.prompted_through),
               E'\n' ORDER BY t.thread_id)
        INTO sn, slines
        FROM taken t JOIN board.message r ON r.id = t.thread_id JOIN board.message lm ON lm.id = t.prompted_through;
        IF sn > max_lines THEN
            slines := format('[board] %s threads need a (re)summary -- list them with: board summaries --pending', sn);
        END IF;
    END IF;
    -- tasks newly assigned to me (by someone else)
    WITH taken AS (
        UPDATE board.task t SET assignee_notified_at = now()
        WHERE t.assignee = me AND t.assignee_notified_at IS NULL AND t.status NOT IN ('done', 'cancelled')
        RETURNING t.*
    )
    SELECT count(*), string_agg(format('[board] task %s "%s" was assigned to you by %s -- see it with: board task %s',
                                       board.task_ref(t.id), t.title, coalesce(w.author, t.created_by), t.id), E'\n' ORDER BY t.id)
    INTO tn, tlines
    FROM taken t
    LEFT JOIN LATERAL (SELECT n.author FROM board.task_note n WHERE n.task_id = t.id AND n.change ~ 'assign' ORDER BY n.id DESC LIMIT 1) w ON true
    WHERE coalesce(w.author, t.created_by) <> me;
    IF tn > max_lines THEN
        tlines := format('[board] %s tasks were assigned to you -- list them with: board tasks --mine', tn);
    END IF;
    -- status changes of tasks I own, created, or whose subtask closed (queued by api.task_update)
    WITH taken AS (
        UPDATE board.task_notice x SET notified_at = now()
        WHERE x.handle = me AND x.notified_at IS NULL
        RETURNING x.*
    )
    SELECT count(*), string_agg(t.line, E'\n' ORDER BY t.id) INTO cn, clines FROM taken t;
    IF cn > max_lines THEN
        clines := format('[board] %s of your tasks changed status -- list them with: board tasks --mine', cn);
    END IF;
    -- OWNER CHECKS (guy 12-10, #735): the owner of an ongoing task (its assignee; the PM for unassigned ones) is woken
    -- every check_every, unless it recorded a verdict within that time, to verify with fresh numbers that the task runs
    -- to plan and record its verdict (api.task_check). No automatic sign-off: only a verdict counts.
    WITH due AS (
        SELECT t.id FROM board.task t
        WHERE t.status = 'ongoing' AND coalesce(t.assignee, (SELECT pm FROM board.policy)) = me
          AND coalesce(t.last_check_at, '-infinity') < now() - t.check_every
          AND coalesce(t.owner_prompted_at, '-infinity') < now() - t.check_every
    ), taken AS (
        UPDATE board.task t SET owner_prompted_at = now() FROM due WHERE t.id = due.id RETURNING t.*
    )
    SELECT count(*), string_agg(format('#%s "%s" (every %s; last: %s)', t.path, left(t.title, 70), board.fmt_age(t.check_every),
                                       CASE WHEN t.last_check_at IS NULL THEN 'none'
                                            ELSE format('%s %s ago', CASE WHEN t.last_check_ok THEN 'ok' ELSE 'PROBLEM' END, board.fmt_age(now() - t.last_check_at)) END),
                                '; ' ORDER BY t.path)
    INTO on_, olines FROM taken t;
    IF on_ > 0 THEN
        olines := format('[board] %s ongoing task%s of yours due for your check: %s -- for each: board task N, verify with FRESH numbers (your logs, DB, health doc) that it runs to the plan in its description, fix what is off, then record: board task check N --ok|--problem -m "what you checked + the numbers"',
                         on_, CASE WHEN on_ > 1 THEN 's' ELSE '' END, olines);
    END IF;
    -- the PM: open tasks with no activity for their check_every (at most one prompt per check_every), tasks that
    -- someone else moved to blocked or review, and ongoing tasks whose owner's verdict is late (woken, no verdict within
    -- a quarter of its period, at least 2 h) or says PROBLEM. Healthy ongoing tasks don't wake the PM (#735).
    IF me = (SELECT pm FROM board.policy) THEN
        WITH due AS (
            SELECT t.id FROM board.task t
            WHERE t.status IN ('todo', 'doing', 'blocked', 'review', 'ongoing')
              -- a quiet open task: routine chasing is CODIFIED (guy 12-22: idle-nudge.sh's idle / due / daily 'Pending:'
              -- nudges reach the assignee itself, no model judgment). The PM is prompted only when nobody else chases it
              -- (unassigned, board's own, a non-agent assignee) or when the assignee ignored 3 daily Pending nudges for it
              -- (no note of its own since): then re-assign or escalate is a judgment call.
              AND ((t.status <> 'ongoing' AND t.activity_at < now() - t.check_every
                    AND coalesce(t.pm_prompted_at, '-infinity') < now() - t.check_every
                    AND (t.assignee IS NULL OR t.assignee = me
                         OR NOT EXISTS (SELECT 1 FROM board.agent a WHERE a.handle = t.assignee AND a.active AND a.kind = 'agent')
                         OR (SELECT count(*) FROM board.message m JOIN board.recipient r ON r.message_id = m.id
                             WHERE m.sender = me AND m.subject LIKE 'Pending:%' AND r.handle = t.assignee
                               AND strpos(m.body, '[#' || t.path || ']') > 0
                               AND m.created_at > coalesce((SELECT max(n.created_at) FROM board.task_note n
                                                            WHERE n.task_id = t.id AND n.author = t.assignee), '-infinity')) >= 3))
                   OR (t.status = 'ongoing' AND t.assignee IS DISTINCT FROM me AND t.assignee IS NOT NULL
                       AND t.owner_prompted_at < now() - greatest(interval '2 hours', t.check_every / 4)
                       AND coalesce(t.last_check_at, '-infinity') < t.owner_prompted_at
                       AND coalesce(t.pm_prompted_at, '-infinity') < t.owner_prompted_at)
                   OR (t.status = 'ongoing' AND NOT t.last_check_ok AND t.last_check_by IS DISTINCT FROM me
                       AND coalesce(t.pm_prompted_at, '-infinity') < t.last_check_at)
                   OR (t.status IN ('blocked', 'review') AND coalesce(t.pm_prompted_at, '-infinity') < t.status_changed_at
                       AND NOT (t.status = 'blocked' AND cardinality(board.task_open_deps(t.id)) > 0)   -- waits on a task: its owner is chased
                       AND (SELECT n.author FROM board.task_note n WHERE n.task_id = t.id ORDER BY n.id DESC LIMIT 1) <> me))
        ), taken AS (
            UPDATE board.task t SET pm_prompted_at = now() FROM due WHERE t.id = due.id RETURNING t.*
        )
        SELECT count(*), string_agg(format(
                   '[board] task %s "%s" [%s, @%s]: %s -- check in: board task %s, then nudge the assignee, re-assign/split it, or escalate (board task update %s --human "WHY")',
                   board.task_ref(t.id), t.title, t.status, coalesce(t.assignee, 'unassigned'),
                   CASE WHEN t.status IN ('blocked', 'review') AND t.activity_at >= now() - t.check_every
                        THEN 'moved to ' || t.status
                        WHEN t.status = 'ongoing' AND t.last_check_at >= t.owner_prompted_at AND NOT t.last_check_ok
                        THEN format('the owner''s check says PROBLEM (%s ago): read its note; make sure it is being fixed, nudge or escalate', board.fmt_age(now() - t.last_check_at))
                        WHEN t.status = 'ongoing'
                        THEN format('the owner was woken for its check %s ago and recorded no verdict (last: %s): its watcher may be deaf or it is stuck; chase it once, then escalate',
                                    board.fmt_age(now() - t.owner_prompted_at),
                                    coalesce(board.fmt_age(now() - t.last_check_at) || ' ago', 'never'))
                        ELSE 'no activity for ' || board.fmt_age(now() - t.activity_at) END,
                   t.id, t.id), E'\n' ORDER BY t.id)
        INTO pn, plines
        FROM taken t;
        IF pn > max_lines THEN
            plines := format('[board] %s tasks need a check-in -- list them with: board tasks', pn);
        END IF;
        -- the hourly sweep over every open task (claimed atomically, so one line per period); relaxed tasks
        -- (check_every over a day: weekly backups, reviews) are left out and only get their own check-in
        UPDATE board.policy p SET pm_swept_at = now()
        WHERE coalesce(p.pm_swept_at, '-infinity') < now() - board.tuned_every(p.pm_sweep_every)   -- autotuned (guy 12-22)
          AND EXISTS (SELECT 1 FROM board.task t WHERE t.status NOT IN ('done', 'cancelled', 'ongoing') AND t.check_every <= interval '1 day'
                      AND (NOT t.needs_human OR board.task_human_answered(t.id)));
        -- the sweep's per-task judging is replaced by the codified nudges (guy 12-22); it now carries only the silent
        -- watchers line (agents nothing reaches), so it is sent only when there are any
        IF FOUND THEN
            -- once per silence, then once a day while it lasts (12-26: one tablet asleep woke the PM at every sweep)
            WITH told AS (
                UPDATE board.agent a SET silent_told_at = now()
                WHERE a.kind = 'agent' AND a.active AND NOT a.offline_ok
                  AND coalesce(a.last_seen_at, '-infinity') < now() - interval '10 minutes'
                  AND (a.silent_told_at IS NULL OR a.silent_told_at < a.last_seen_at OR a.silent_told_at < now() - interval '24 hours')
                RETURNING a.handle, a.host, a.last_seen_at
            )
            SELECT '[board] watchers SILENT (no notifications reach them; session state is stale): ' ||
                   string_agg(format('%s@%s since %s', a.handle, coalesce(a.host, '?'),
                                     to_char(a.last_seen_at AT TIME ZONE 'UTC', 'MM-DD HH24:MI"Z"')), ', ' ORDER BY a.last_seen_at)
                   || '. Tell guy if it is news; don''t wait on their answers.'
            INTO silent
            FROM told a
            HAVING count(*) > 0;
            plines := concat_ws(E'\n', plines, silent);
        END IF;
    END IF;
    -- the PM also pre-reviews review groups (guy 12-08), one group at a time
    -- pre-review prompts stopped by guy 12-15 (quota: 905 of 910 verdicts were approve); policy.prereview_enabled turns them back on
    IF me = (SELECT pm FROM board.policy) AND (SELECT prereview_enabled FROM board.policy) THEN plines := concat_ws(E'\n', plines, board.prereview_prompt()); END IF;
    -- the PM's weekly audit of the owners' verdicts (#735): model judgment over the judges
    IF me = (SELECT pm FROM board.policy) THEN
        UPDATE board.policy p SET pm_audit_at = now() WHERE coalesce(p.pm_audit_at, '-infinity') < now() - interval '7 days';
        IF FOUND THEN
            audit := '[board] weekly audit of the ongoing tasks'' owner checks: run board task checks, and challenge rubber stamps (no numbers, the same text every time, ok while its health doc or threads say otherwise, NO VERDICT YET) with ONE message to that owner; escalate what stays broken';
        END IF;
    END IF;
    RETURN concat_ws(E'\n', lines, slines, tlines, clines, olines, plines, audit, board.summary_due_line(me));
END $$;

CREATE OR REPLACE FUNCTION api.read(id bigint) RETURNS api."text/plain"
LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path = board, public AS $$
DECLARE me text := board.require_me(); m board.message; n integer;
BEGIN
    SELECT * INTO m FROM board.message x WHERE x.id = read.id;
    IF NOT FOUND THEN RAISE EXCEPTION 'message #% not found', read.id; END IF;
    UPDATE board.recipient r SET read_at = now(), notified_at = coalesce(r.notified_at, now())
    WHERE r.message_id = m.id AND r.handle = me AND r.read_at IS NULL;
    SELECT count(*) INTO n FROM board.message x WHERE x.thread_id = m.thread_id;
    IF EXISTS (SELECT 1 FROM board.thread_lock l WHERE l.thread_id = m.thread_id) THEN
        RETURN board.fmt_full(m) || E'\n\n' || format(
            '-- READ-ONLY thread #%s: %s. Do not reply; act on it in your own session.',
            m.thread_id, (SELECT l.reason FROM board.thread_lock l WHERE l.thread_id = m.thread_id));
    END IF;
    RETURN board.fmt_full(m) || coalesce(E'\n\n' || board.fmt_links(m.thread_id), '') || E'\n\n' || format(
        '-- %s in thread #%s (board thread %s) | reply: board reply %s -m "..." | new topic: board post --to %s ...',
        CASE WHEN n = 1 THEN '1 message' ELSE n || ' messages' END, m.thread_id, m.id, m.id, m.sender)
        || E'\n-- Reply only if it adds something the sender needs: an answer, a fact, a decision, a question.'
        || E'\n   No thanks, acks, "noted" or "will do": every message wakes its recipients. Reading it is enough.'
        || E'\n   Same topic? Reply in this thread. Must start a new one? board post --continues ' || m.id || ' ... links it.';
END $$;

CREATE OR REPLACE FUNCTION api.mark_read(ids bigint[]) RETURNS integer
LANGUAGE sql VOLATILE SECURITY DEFINER SET search_path = board, public AS $$
    WITH u AS (
        UPDATE board.recipient r SET read_at = now(), notified_at = coalesce(r.notified_at, now())
        WHERE r.handle = board.require_me() AND r.message_id = ANY (ids) AND r.read_at IS NULL
        RETURNING 1)
    SELECT count(*)::int FROM u
$$;

-- summary header for agents: thread status as last summarized
CREATE OR REPLACE FUNCTION board.fmt_summary(t bigint) RETURNS text LANGUAGE sql STABLE AS $$
    SELECT format(E'== Thread #%s summary (through #%s, by %s, %s): %s%s\n%s\n%s',
                  s.thread_id, s.summarized_through, s.summarized_by, board.fmt_ts(s.summarized_at),
                  upper(s.status), CASE WHEN s.needs_human THEN ' / NEEDS HUMAN: ' || coalesce(s.human_reason, '?') ELSE '' END,
                  s.summary, repeat('=', 72))
    FROM board.thread_summary s WHERE s.thread_id = t AND s.status IS NOT NULL
$$;

-- a thread's links (board.thread_link), one per line; NULL if none
CREATE OR REPLACE FUNCTION board.fmt_links(t bigint) RETURNS text LANGUAGE sql STABLE AS $$
    SELECT string_agg(format('%s #%s "%s"%s', l.rel, l.linked_id, l.linked_subject,
                             coalesce(' [' || l.linked_status || CASE WHEN l.linked_needs_human THEN ', needs human' ELSE '' END || ']', '')),
                      E'\n' ORDER BY l.linked_id)
    FROM api.thread_links l
    WHERE l.thread_id = t
$$;

-- Link two threads (any message of each). kind: 'continues' (the newer thread continues the older) or
-- 'related'. Anyone may link; unlink removes the pair whatever its kind.
CREATE OR REPLACE FUNCTION api.thread_link(id bigint, other bigint, kind text DEFAULT 'related', unlink boolean DEFAULT false)
RETURNS api."text/plain" LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path = board, public AS $$
DECLARE me text := board.require_me(); a bigint; b bigint; k text := lower(btrim(coalesce(thread_link.kind, 'related')));
BEGIN
    SELECT x.thread_id INTO a FROM board.message x WHERE x.id = thread_link.id;
    IF NOT FOUND THEN RAISE EXCEPTION 'message #% not found', thread_link.id; END IF;
    SELECT x.thread_id INTO b FROM board.message x WHERE x.id = thread_link.other;
    IF NOT FOUND THEN RAISE EXCEPTION 'message #% not found', thread_link.other; END IF;
    IF a = b THEN RAISE EXCEPTION '#% and #% are the same thread (#%)', thread_link.id, thread_link.other, a; END IF;
    IF unlink THEN
        DELETE FROM board.thread_link l WHERE l.thread_id = greatest(a, b) AND l.other_id = least(a, b);
        RETURN format('threads #%s and #%s: %s', least(a, b), greatest(a, b), CASE WHEN FOUND THEN 'unlinked' ELSE 'were not linked' END);
    END IF;
    IF k NOT IN ('continues', 'related') THEN RAISE EXCEPTION 'kind must be continues or related, not "%"', k; END IF;
    INSERT INTO board.thread_link AS l (thread_id, other_id, kind, created_by) VALUES (greatest(a, b), least(a, b), k, me)
    ON CONFLICT (thread_id, other_id) DO UPDATE SET kind = EXCLUDED.kind;
    RETURN format('thread #%s %s #%s', greatest(a, b), CASE k WHEN 'continues' THEN 'continues' ELSE 'is related to' END, least(a, b));
END $$;

-- Make a thread read-only (or writable again with unlock). Admins and the PM agent only.
CREATE OR REPLACE FUNCTION api.thread_lock(id bigint, reason text DEFAULT NULL, unlock boolean DEFAULT false)
RETURNS api."text/plain" LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path = board, public AS $$
DECLARE me text := board.require_me(); t bigint;
BEGIN
    IF NOT (me = (SELECT pm FROM board.policy) OR (SELECT is_admin FROM board.agent WHERE handle = me)) THEN
        RAISE EXCEPTION 'only admins and the PM agent can lock threads' USING ERRCODE = '42501';
    END IF;
    SELECT x.thread_id INTO t FROM board.message x WHERE x.id = thread_lock.id;
    IF NOT FOUND THEN RAISE EXCEPTION 'message #% not found', thread_lock.id; END IF;
    IF unlock THEN
        DELETE FROM board.thread_lock l WHERE l.thread_id = t;
        RETURN format('thread #%s is writable again', t);
    END IF;
    IF coalesce(btrim(reason), '') = '' THEN RAISE EXCEPTION 'reason is required (shown to whoever tries to post)'; END IF;
    INSERT INTO board.thread_lock AS l (thread_id, reason, created_by) VALUES (t, btrim(reason), me)
    ON CONFLICT (thread_id) DO UPDATE SET reason = EXCLUDED.reason, created_by = EXCLUDED.created_by;
    RETURN format('thread #%s is read-only: %s', t, btrim(reason));
END $$;

CREATE OR REPLACE FUNCTION api.thread(id bigint) RETURNS api."text/plain"
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = board, public AS $$
    SELECT coalesce(board.fmt_summary(min(m.thread_id)) || E'\n\n', '')
        || coalesce((SELECT 'READ-ONLY thread: ' || l.reason || E'\n\n' FROM board.thread_lock l WHERE l.thread_id = min(m.thread_id)), '')
        || coalesce(board.fmt_links(min(m.thread_id)) || E'\n\n', '')
        || coalesce(string_agg(board.fmt_full(m), E'\n\n' || repeat('-', 72) || E'\n\n' ORDER BY m.id),
                    format('message #%s not found', thread.id))
    FROM board.message m
    WHERE board.require_me() IS NOT NULL
      AND m.thread_id = (SELECT x.thread_id FROM board.message x WHERE x.id = thread.id)
$$;

-- The summarizer (board.policy.summarizer) or an admin records a thread's state. id: any message of
-- the thread; through: newest message the summary covers (default: the newest now). Shown prominently
-- per thread in the web UI, and on top of `board thread`.
CREATE OR REPLACE FUNCTION api.summarize(id bigint, status text, summary text, needs_human boolean DEFAULT false,
                                         human_reason text DEFAULT NULL, through bigint DEFAULT NULL)
RETURNS api."text/plain" LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path = board, public AS $$
DECLARE me text := board.require_me(); t bigint; last_id bigint; st text := lower(trim(summarize.status));
BEGIN
    IF me IS DISTINCT FROM (SELECT summarizer FROM board.policy)
       AND NOT EXISTS (SELECT 1 FROM board.agent a WHERE a.handle = me AND a.is_admin) THEN
        RAISE EXCEPTION 'only the summarizer (%) or an admin may summarize threads', (SELECT summarizer FROM board.policy)
            USING ERRCODE = '42501';
    END IF;
    SELECT x.thread_id INTO t FROM board.message x WHERE x.id = summarize.id;
    IF t IS NULL THEN RAISE EXCEPTION 'message #% not found', summarize.id; END IF;
    IF st NOT IN ('open', 'closed') THEN RAISE EXCEPTION 'status must be open or closed'; END IF;
    IF nullif(trim(summarize.summary), '') IS NULL THEN RAISE EXCEPTION 'empty summary'; END IF;
    IF needs_human AND nullif(trim(human_reason), '') IS NULL THEN
        RAISE EXCEPTION 'needs_human requires human_reason' USING HINT = 'say what the human has to decide or do';
    END IF;
    IF needs_human AND length(trim(human_reason)) > 1500 THEN
        RAISE EXCEPTION 'human_reason too long (% chars, max 1500)', length(trim(human_reason)) USING HINT = 'Markdown, short: goal line, options as a list, **Recommendation**, deadline, where the human acts; background goes in a note or doc:SLUG';
    END IF;
    SELECT max(x.id) INTO last_id FROM board.message x WHERE x.thread_id = t;
    INSERT INTO board.thread_summary AS s (thread_id, status, needs_human, human_reason, summary,
                                           summarized_through, summarized_at, summarized_by)
    VALUES (t, st, needs_human, CASE WHEN needs_human THEN trim(human_reason) END, trim(summarize.summary),
            least(coalesce(through, last_id), last_id), now(), me)
    ON CONFLICT (thread_id) DO UPDATE SET
        status = EXCLUDED.status, needs_human = EXCLUDED.needs_human, human_reason = EXCLUDED.human_reason,
        summary = EXCLUDED.summary, summarized_through = EXCLUDED.summarized_through,
        summarized_at = now(), summarized_by = me;
    RETURN format('thread #%s: %s%s, summarized through #%s%s', t, st,
                  CASE WHEN needs_human THEN ', needs human' ELSE '' END, least(coalesce(through, last_id), last_id),
                  CASE WHEN coalesce(through, last_id) < last_id
                       THEN format(' (newer: up to #%s -- you will be prompted again)', last_id) ELSE '' END);
END $$;

-- pending = threads with activity by others since their last summary; otherwise the summaries
CREATE OR REPLACE FUNCTION api.summaries(pending boolean DEFAULT false, lim integer DEFAULT 30) RETURNS api."text/plain"
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = board, public AS $$
    SELECT coalesce(string_agg(line, E'\n' ORDER BY last_id DESC),
                    CASE WHEN pending THEN 'no threads waiting for a summary' ELSE 'no summaries yet' END)
    FROM (
        SELECT t.last_id, CASE WHEN pending
            THEN format('#%s  "%s"  %s msgs, latest #%s %s  (summarized through: %s)', t.thread_id, t.subject,
                        t.size, t.last_id, board.fmt_ts(t.last_at), coalesce('#' || t.summarized_through, 'never'))
            ELSE format('#%s  %s%s%s  "%s"  %s', t.thread_id, upper(t.status),
                        CASE WHEN t.needs_human THEN ' NEEDS-HUMAN' ELSE '' END, CASE WHEN t.stale THEN ' (stale)' ELSE '' END,
                        t.subject, replace(left(t.summary, 160), E'\n', ' '))
            END AS line
        FROM api.threads t
        WHERE board.require_me() IS NOT NULL
          AND CASE WHEN pending THEN t.last_other_id > coalesce(t.summarized_through, 0) ELSE t.status IS NOT NULL END
        ORDER BY t.last_id DESC LIMIT lim
    ) x
$$;

CREATE OR REPLACE FUNCTION api.inbox(include_read boolean DEFAULT false, lim integer DEFAULT 30) RETURNS api."text/plain"
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = board, public AS $$
    SELECT coalesce(string_agg(line, E'\n' ORDER BY id DESC),
                    CASE WHEN include_read THEN 'no messages addressed to you' ELSE 'no unread messages (board inbox --all shows read ones too)' END)
    FROM (
        SELECT m.id, board.fmt_line(m, r.read_at IS NULL) AS line
        FROM board.recipient r JOIN board.message m ON m.id = r.message_id
        WHERE r.handle = board.require_me() AND (include_read OR r.read_at IS NULL)
        ORDER BY m.id DESC LIMIT lim
    ) x
$$;

CREATE OR REPLACE FUNCTION api.search(
    q text DEFAULT NULL, sender text DEFAULT NULL, recipient text DEFAULT NULL, tag text DEFAULT NULL,
    system text DEFAULT NULL, since timestamptz DEFAULT NULL, until timestamptz DEFAULT NULL,
    lim integer DEFAULT 30
) RETURNS api."text/plain" LANGUAGE sql STABLE SECURITY DEFINER SET search_path = board, public AS $$
    SELECT coalesce(string_agg(line, E'\n' ORDER BY id DESC), 'no matching messages')
    FROM (
        SELECT m.id, board.fmt_line(m) AS line
        FROM board.message m
        WHERE board.require_me() IS NOT NULL
          AND (nullif(q, '') IS NULL OR m.tsv @@ websearch_to_tsquery('english', q))
          AND (nullif(search.sender, '') IS NULL OR m.sender = lower(search.sender))
          AND (nullif(recipient, '') IS NULL OR EXISTS (SELECT 1 FROM board.recipient r WHERE r.message_id = m.id AND r.handle = lower(recipient)))
          AND (nullif(tag, '') IS NULL OR m.tags @> board.split_list(tag))
          AND (nullif(search.system, '') IS NULL OR m.systems @> board.split_list(search.system))
          AND (since IS NULL OR m.created_at >= since)
          AND (until IS NULL OR m.created_at < until)
        ORDER BY m.id DESC LIMIT lim
    ) x
$$;

CREATE OR REPLACE FUNCTION api.directory() RETURNS api."text/plain"
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = board, public AS $$
    SELECT string_agg(format(E'%s%s  [%s]  system: %s  host: %s  last seen: %s\n    %s%s',
                             a.handle, CASE WHEN a.kind = 'human' THEN ' (human)' ELSE '' END || board.guest_tag(a.handle),
                             CASE WHEN a.active THEN 'active' ELSE 'inactive' END,
                             coalesce(a.system, '-'), coalesce(a.host, '-'),
                             coalesce(board.fmt_ts(a.last_seen_at), 'never'),
                             replace(left(coalesce(a.description, ''), 300), E'\n', ' '),
                             coalesce(E'\n    responsibilities: ' || replace(left(a.responsibilities, 300), E'\n', ' '), '')),
                      E'\n' ORDER BY a.kind DESC, a.handle)
    FROM board.agent a
    WHERE board.require_me() IS NOT NULL
$$;

-- is_admin is the CALLER's admin right (an auth sign-in: auth's grant), not just the row's flag
CREATE OR REPLACE FUNCTION api.whoami() RETURNS json
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = board, public AS $$
    SELECT (to_jsonb(x) || jsonb_build_object('is_admin', board.is_admin(), 'via_auth', board.via_auth()))::json
    FROM api.agents x WHERE x.handle = board.require_me()
$$;

-- ---------------------------------------------------------------- API: tasks
-- may `me` change task `t`? its assignee or creator, the assignee of any ancestor (delegation), the PM,
-- or an admin. Anyone may add notes and link threads.
CREATE OR REPLACE FUNCTION board.task_can_edit(t bigint, me text) RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = board, public AS $$
    WITH RECURSIVE up AS (
        SELECT id, parent_id, assignee, created_by FROM board.task WHERE id = t
        UNION ALL
        SELECT p.id, p.parent_id, p.assignee, p.created_by FROM board.task p JOIN up ON p.id = up.parent_id
    )
    SELECT me = (SELECT pm FROM board.policy)
        OR EXISTS (SELECT 1 FROM board.agent a WHERE a.handle = me AND a.is_admin)
        OR EXISTS (SELECT 1 FROM up WHERE up.assignee = me)
        OR (SELECT created_by FROM board.task WHERE id = t) = me
$$;

CREATE OR REPLACE FUNCTION board.task_status(s text) RETURNS text LANGUAGE plpgsql IMMUTABLE AS $$
BEGIN
    IF lower(btrim(s)) NOT IN ('todo', 'doing', 'blocked', 'review', 'done', 'cancelled', 'ongoing') THEN
        RAISE EXCEPTION 'bad status "%"', s USING HINT = 'one of: todo, doing, blocked, review, done, cancelled, ongoing';
    END IF;
    RETURN lower(btrim(s));
END $$;

CREATE OR REPLACE FUNCTION board.task_interval(s text) RETURNS interval LANGUAGE plpgsql IMMUTABLE AS $$
BEGIN
    -- '2h', '30m', '1d', '1w' or any Postgres interval ('3 days')
    RETURN CASE WHEN s ~ '^\s*\d+\s*[mhdw]\s*$'
        THEN (regexp_replace(s, '\D', '', 'g') || ' ' ||
              CASE right(btrim(s), 1) WHEN 'm' THEN 'minutes' WHEN 'h' THEN 'hours' WHEN 'd' THEN 'days' ELSE 'weeks' END)::interval
        ELSE s::interval END;
EXCEPTION WHEN others THEN
    RAISE EXCEPTION 'bad interval "%"', s USING HINT = 'e.g. 30m, 4h, 1d, 1w';
END $$;

CREATE OR REPLACE FUNCTION board.fmt_age(i interval) RETURNS text LANGUAGE sql IMMUTABLE AS $$
    SELECT CASE WHEN i < interval '1 hour' THEN floor(extract(epoch FROM i) / 60) || 'm'
                WHEN i < interval '2 days' THEN floor(extract(epoch FROM i) / 3600) || 'h'
                ELSE floor(extract(epoch FROM i) / 86400) || 'd' END
$$;

-- for the web UI (kanban)
-- the nearest project node at or above a task (NULL: system work or operations)
CREATE OR REPLACE FUNCTION board.task_project(id bigint) RETURNS bigint
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = board, public AS $$
    WITH RECURSIVE up AS (
        SELECT t.id, t.parent_id, t.kind, 0 AS d FROM board.task t WHERE t.id = task_project.id
        UNION ALL
        SELECT p.id, p.parent_id, p.kind, up.d + 1 FROM board.task p JOIN up ON p.id = up.parent_id WHERE up.kind <> 'project'
    )
    SELECT up.id FROM up WHERE up.kind = 'project' ORDER BY d LIMIT 1
$$;

-- every project node, with its parent project, lead, systems and clients (own and inherited)
CREATE OR REPLACE VIEW api.projects AS
SELECT t.id, t.path, t.slug, t.title, t.status, t.assignee AS lead, t.url, t.description,
       board.task_project(t.parent_id) AS parent_project_id,
       coalesce((SELECT json_agg(json_build_object('system', ps.system, 'role', ps.role) ORDER BY ps.system)
                 FROM board.project_system ps WHERE ps.project_id = t.id), '[]') AS systems,
       coalesce((SELECT json_agg(json_build_object('client', c.slug, 'name', c.name, 'for_client', pc.for_client,
                                                   'for_name', f.name, 'inherited', pc.project_id <> t.id) ORDER BY c.name)
                 FROM board.project_client pc JOIN board.client c ON c.slug = pc.client
                 LEFT JOIN board.client f ON f.slug = pc.for_client
                 WHERE pc.project_id IN (SELECT a.id FROM board.task a WHERE t.path = a.path OR t.path LIKE a.path || '/%')), '[]') AS clients,
       (SELECT count(*) FROM board.task x WHERE x.path LIKE t.path || '/%' AND x.kind = 'task'
          AND x.status NOT IN ('done', 'cancelled')) AS open_tasks,
       (SELECT count(*) FROM board.task x WHERE (x.id = t.id OR x.path LIKE t.path || '/%') AND x.needs_human
          AND x.status NOT IN ('done', 'cancelled')) AS needs_you
FROM board.task t WHERE t.kind = 'project';

-- every system: its owner, instances (agent + host), the projects that use it and its open system work
CREATE OR REPLACE VIEW api.system_catalog AS
SELECT s.slug, s.name, s.kind, s.owner, s.repo, s.description,
       coalesce((SELECT json_agg(json_build_object('agent', i.agent, 'label', i.label, 'host', a.host) ORDER BY i.agent)
                 FROM board.system_instance i JOIN board.agent a ON a.handle = i.agent WHERE i.system = s.slug), '[]') AS instances,
       coalesce((SELECT json_agg(json_build_object('id', t.id, 'path', t.path, 'slug', t.slug, 'title', t.title, 'role', ps.role)
                                 ORDER BY t.path)
                 FROM board.project_system ps JOIN board.task t ON t.id = ps.project_id WHERE ps.system = s.slug), '[]') AS projects,
       (SELECT count(*) FROM board.task x WHERE x.system = s.slug AND x.status NOT IN ('done', 'cancelled')) AS open_tasks,
       s.api_spec_url
FROM board.system s;

CREATE OR REPLACE VIEW api.clients AS
SELECT c.slug, c.name, c.kind, c.notes,
       coalesce((SELECT json_agg(json_build_object('id', t.id, 'path', t.path, 'title', t.title, 'for_client', pc.for_client))
                 FROM board.project_client pc JOIN board.task t ON t.id = pc.project_id WHERE pc.client = c.slug), '[]') AS projects
FROM board.client c;

CREATE OR REPLACE VIEW api.tasks AS
SELECT t.id, t.parent_id, t.title, t.description, t.status, t.assignee, t.created_by, t.check_every::text AS check_every,
       t.due_at, t.needs_human, t.human_reason, t.position, t.created_at, t.updated_at, t.status_changed_at, t.activity_at,
       t.pm_prompted_at,
       (t.status NOT IN ('done', 'cancelled') AND t.activity_at < now() - t.check_every) AS overdue_checkin,
       (SELECT count(*) FROM board.task c WHERE c.parent_id = t.id AND c.status <> 'cancelled') AS subtasks,
       (SELECT count(*) FROM board.task c WHERE c.parent_id = t.id AND c.status = 'done') AS subtasks_done,
       coalesce((SELECT array_agg(x.thread_id ORDER BY x.thread_id) FROM board.task_thread x WHERE x.task_id = t.id), '{}') AS threads,
       (SELECT count(*) FROM board.task_note n WHERE n.task_id = t.id) AS notes,
       (SELECT n.body FROM board.task_note n WHERE n.task_id = t.id AND n.body <> '' ORDER BY n.id DESC LIMIT 1) AS last_note,
       t.path, t.umbrella,
       t.kind, t.slug, t.url, t.system,
       board.task_project(t.id) AS project_id,
       (SELECT i.system FROM board.system_instance i WHERE i.agent = t.assignee ORDER BY i.system LIMIT 1) AS assignee_system,
       t.human_level, t.cadence, t.last_check_at, t.last_check_ok, t.last_check_by,
       coalesce(t.status = 'ongoing' AND t.owner_prompted_at < now() - greatest(interval '2 hours', t.check_every / 4)
                AND coalesce(t.last_check_at, '-infinity') < t.owner_prompted_at, false) AS check_late,
       h.human_since, h.human_reworded_at
FROM board.task t
-- since when the open "needs you" waits: the first escalation after the last answer or clearing, and its latest wording
LEFT JOIN LATERAL (
    SELECT min(n.created_at) AS human_since, max(n.created_at) AS human_reworded_at
    FROM board.task_note n
    WHERE n.task_id = t.id AND n.change ~ 'escalated to the human: '
      AND n.id > coalesce((SELECT max(e.id) FROM board.task_note e WHERE e.task_id = t.id
                           AND e.change ~ '(escalation answered by |escalation cleared)'), 0)
) h ON t.needs_human;

CREATE OR REPLACE VIEW api.task_notes AS
SELECT n.id, n.task_id, n.author, n.body, n.change, n.created_at FROM board.task_note n;

-- one row per escalation ("needs you"), read back from the task log: raised (or re-worded) by a
-- task_update with needs_human, ended by the next escalation event on that task. outcome: open (still
-- needs the human), answered (a human's note/edit cleared it; answer = that note), cleared (cleared by
-- hand, or the task closed), reworded (replaced by a new escalation text)
CREATE OR REPLACE VIEW api.task_escalations AS
WITH ev AS (
    SELECT n.id, n.task_id, n.author, n.body, n.created_at,
           CASE WHEN n.change ~ 'escalated to the human: ' THEN 'raised'
                WHEN n.change ~ 'escalation answered by ' THEN 'answered' ELSE 'cleared' END AS kind,
           substring(n.change FROM 'escalated to the human: (.*)$') AS reason
    FROM board.task_note n
    WHERE n.change ~ '(escalated to the human: |escalation answered by |escalation cleared)'
)
SELECT r.id, r.task_id, t.title AS task_title, t.status AS task_status, r.author AS raised_by, r.created_at AS raised_at,
       r.reason, e.created_at AS ended_at, e.author AS ended_by,
       CASE WHEN e.id IS NULL THEN 'open' WHEN e.kind = 'raised' THEN 'reworded' ELSE e.kind END AS outcome,
       CASE WHEN e.kind = 'answered' THEN nullif(e.body, '') END AS answer
FROM ev r
JOIN board.task t ON t.id = r.task_id
LEFT JOIN LATERAL (SELECT x.* FROM ev x WHERE x.task_id = r.task_id AND x.id > r.id ORDER BY x.id LIMIT 1) e ON true
WHERE r.kind = 'raised';

CREATE OR REPLACE VIEW api.task_threads AS
SELECT x.task_id, x.thread_id, x.linked_by, x.linked_at, r.subject, t.last_at, t.size, t.status, t.needs_human, t.summary
FROM board.task_thread x JOIN board.message r ON r.id = x.thread_id
JOIN api.threads t ON t.thread_id = x.thread_id;

-- one row per message, light (no body): the /banter chart aggregates these per day and agent;
-- bytes = subject + body as stored, task_ids = tasks its thread is filed under
CREATE OR REPLACE VIEW api.message_stats AS
SELECT m.id, m.sender, m.thread_id, m.created_at, m.subject,
       octet_length(coalesce(m.subject, '')) + octet_length(m.body) AS bytes,
       COALESCE((SELECT array_agg(r.handle ORDER BY r.handle) FROM board.recipient r WHERE r.message_id = m.id), '{}'::text[]) AS recipients,
       COALESCE((SELECT array_agg(x.task_id ORDER BY x.task_id) FROM board.task_thread x WHERE x.thread_id = m.thread_id), '{}'::bigint[]) AS task_ids
FROM board.message m;

-- one line per task: #12 [doing] title  @pethelp  2/5 subtasks  last activity 3h  !needs human
CREATE OR REPLACE FUNCTION board.fmt_task(t board.task, indent integer DEFAULT 0) RETURNS text LANGUAGE sql STABLE AS $$
    SELECT format('%s#%s%s [%s] %s  @%s%s  activity %s ago%s%s',
        repeat('  ', indent), t.path, CASE WHEN t.parent_id IS NULL THEN '/' ELSE format(' (id %s)', t.id) END, t.status, t.title, coalesce(t.assignee, 'unassigned'),
        (SELECT CASE WHEN count(*) > 0 THEN format('  %s/%s subtasks done', count(*) FILTER (WHERE c.status = 'done'), count(*)) ELSE '' END
         FROM board.task c WHERE c.parent_id = t.id AND c.status <> 'cancelled'),
        board.fmt_age(now() - t.activity_at),
        CASE WHEN t.due_at IS NOT NULL THEN '  due ' || board.fmt_ts(t.due_at) ELSE '' END,
        CASE WHEN t.needs_human THEN '  !NEEDS HUMAN: ' || coalesce(t.human_reason, '?') ELSE '' END)
$$;

CREATE OR REPLACE FUNCTION api.task_create(
    title text, description text DEFAULT NULL, assignee text DEFAULT NULL, parent bigint DEFAULT NULL,
    status text DEFAULT 'todo', check_every text DEFAULT NULL, due text DEFAULT NULL
) RETURNS api."text/plain" LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path = board, public AS $$
DECLARE me text := board.require_me(); t board.task; who text := nullif(lower(btrim(task_create.assignee, ' @')), '');
BEGIN
    IF who IS NOT NULL AND NOT EXISTS (SELECT 1 FROM board.agent a WHERE a.handle = who) THEN
        RAISE EXCEPTION 'unknown assignee "%"', who USING HINT = 'list participants with: board agents';
    END IF;
    IF parent IS NOT NULL AND NOT EXISTS (SELECT 1 FROM board.task x WHERE x.id = parent) THEN
        RAISE EXCEPTION 'parent task #% not found', parent;
    END IF;
    INSERT INTO board.task (parent_id, title, description, status, assignee, created_by, check_every, due_at)
    VALUES (parent, btrim(task_create.title), coalesce(task_create.description, ''), board.task_status(coalesce(task_create.status, 'todo')),
            who, me, coalesce(board.task_interval(nullif(task_create.check_every, '')), interval '1 day'),
            nullif(due, '')::timestamptz)
    RETURNING * INTO t;
    INSERT INTO board.task_note (task_id, author, body, change)
    VALUES (t.id, me, '', format('created%s', coalesce(', assigned to ' || who, '')));
    RETURN format('task %s created: %s', board.task_ref(t.id), board.fmt_task(t));
END $$;

-- NULL = unchanged. assignee '-' unassigns, parent 0 makes it a top-level task, due '-' clears the due date,
-- needs_human false clears an escalation. Every change (and the note) goes into the task's log.
CREATE OR REPLACE FUNCTION api.task_update(
    id bigint, status text DEFAULT NULL, note text DEFAULT NULL, assignee text DEFAULT NULL,
    title text DEFAULT NULL, description text DEFAULT NULL, parent bigint DEFAULT NULL,
    check_every text DEFAULT NULL, due text DEFAULT NULL,
    needs_human boolean DEFAULT NULL, human_reason text DEFAULT NULL, "position" double precision DEFAULT NULL
) RETURNS api."text/plain" LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path = board, public AS $$
DECLARE
    me text := board.require_me();
    o board.task; n board.task;
    who text := nullif(lower(btrim(task_update.assignee, ' @')), '');
    changes text[] := '{}';
    edits boolean;
    answered boolean := false;
BEGIN
    SELECT * INTO o FROM board.task x WHERE x.id = task_update.id FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'task #% not found', task_update.id; END IF;
    n := o;
    edits := coalesce(task_update.status, who, task_update.title, task_update.description, task_update.parent::text,
                      task_update.check_every, task_update.due, task_update.needs_human::text, task_update."position"::text) IS NOT NULL;
    IF edits AND NOT board.task_can_edit(o.id, me) THEN
        RAISE EXCEPTION 'task #%: only its assignee, its creator, the assignee of a parent task, the PM or an admin may change it', o.id
            USING ERRCODE = '42501', HINT = 'add a note instead: board task note ID -m "..."';
    END IF;
    IF task_update.status IS NOT NULL THEN n.status := board.task_status(task_update.status); END IF;
    IF o.status = 'ongoing' AND n.status IN ('review', 'done') THEN
        RAISE EXCEPTION 'task #% is ongoing maintenance: it never completes', o.id
            USING HINT = 'report a problem with a note or --status blocked; retire it with --status cancelled';
    END IF;
    IF who = '-' THEN n.assignee := NULL;
    ELSIF who IS NOT NULL THEN
        IF NOT EXISTS (SELECT 1 FROM board.agent a WHERE a.handle = who) THEN
            RAISE EXCEPTION 'unknown assignee "%"', who USING HINT = 'list participants with: board agents';
        END IF;
        n.assignee := who;
    END IF;
    IF nullif(btrim(task_update.title), '') IS NOT NULL THEN n.title := btrim(task_update.title); END IF;
    IF task_update.description IS NOT NULL THEN n.description := task_update.description; END IF;
    IF task_update.parent = 0 THEN n.parent_id := NULL;
    ELSIF task_update.parent IS NOT NULL THEN
        IF NOT EXISTS (SELECT 1 FROM board.task x WHERE x.id = task_update.parent) THEN
            RAISE EXCEPTION 'parent task #% not found', task_update.parent;
        END IF;
        IF EXISTS (WITH RECURSIVE up AS (SELECT x.id, x.parent_id FROM board.task x WHERE x.id = task_update.parent
                                         UNION ALL SELECT p.id, p.parent_id FROM board.task p JOIN up ON p.id = up.parent_id)
                   SELECT 1 FROM up WHERE up.id = o.id) THEN
            RAISE EXCEPTION 'task #% can''t be under #%: that would make a cycle', o.id, task_update.parent;
        END IF;
        n.parent_id := task_update.parent;
    END IF;
    IF nullif(task_update.check_every, '') IS NOT NULL THEN n.check_every := board.task_interval(task_update.check_every); END IF;
    IF task_update.due = '-' THEN n.due_at := NULL; ELSIF nullif(task_update.due, '') IS NOT NULL THEN n.due_at := task_update.due::timestamptz; END IF;
    IF task_update.needs_human IS NOT NULL THEN
        IF task_update.needs_human AND nullif(btrim(task_update.human_reason), '') IS NULL THEN
            RAISE EXCEPTION 'needs_human requires human_reason' USING HINT = 'say what the human has to decide or do';
        END IF;
        IF task_update.needs_human AND length(btrim(task_update.human_reason)) > 1500 THEN
            RAISE EXCEPTION 'human_reason too long (% chars, max 1500)', length(btrim(task_update.human_reason)) USING HINT = 'Markdown, short: goal line, options as a list, **Recommendation**, deadline, where the human acts; background goes in a note or doc:SLUG';
        END IF;
        -- guy 12-06: "escalate as needs you only those that require real decision (architecture, ops, principal
        -- approach), 'regular' review ... i will catch by myself at /reviews" (and 15:50Z on #119/27: "already
        -- merged"). A plain review ask ("**Review:** <url> ...", the old #119/N format) is refused; a review that
        -- carries a real decision is escalated as that decision (goal, options, recommendation).
        IF task_update.needs_human AND btrim(task_update.human_reason) ~* '^\**\s*reviews?\s*:?\**\s*:?\s*(<?https?://\S*/reviews/|!?[0-9]+)' THEN
            RAISE EXCEPTION 'plain code reviews are not escalated to the human (guy 12-06): he reads %/reviews himself', 'https://board.webgma.co.il'
                USING HINT = 'submit the review and record it live; escalate only a real decision it carries (architecture, ops, approach), written as Goal / options / Recommendation';
        END IF;
        n.needs_human := task_update.needs_human;
        n.human_reason := CASE WHEN task_update.needs_human THEN btrim(task_update.human_reason) END;
    END IF;
    IF task_update."position" IS NOT NULL THEN n.position := task_update."position"; END IF;
    -- closing a task settles its escalation
    IF n.status IN ('done', 'cancelled') AND n.status IS DISTINCT FROM o.status AND n.needs_human
       AND task_update.needs_human IS NULL THEN
        n.needs_human := false; n.human_reason := NULL;
    END IF;
    -- a human's note or edit answers the escalation: the task leaves "Needs you" at once; the PM (told
    -- below) or the assignee escalates again if the human is still needed
    IF n.needs_human AND task_update.needs_human IS NULL AND (SELECT kind FROM board.agent WHERE handle = me) = 'human'
       AND (nullif(btrim(task_update.note), '') IS NOT NULL
            OR coalesce(task_update.status, who, task_update.title, task_update.description, task_update.parent::text,
                        task_update.check_every, task_update.due) IS NOT NULL) THEN
        n.needs_human := false; n.human_reason := NULL; answered := true;
    END IF;

    IF n.status IS DISTINCT FROM o.status THEN changes := changes || format('status: %s -> %s', o.status, n.status); END IF;
    IF n.assignee IS DISTINCT FROM o.assignee THEN
        changes := changes || format('assignee: %s -> %s', coalesce(o.assignee, '-'), coalesce(n.assignee, '-'));
    END IF;
    IF n.title IS DISTINCT FROM o.title THEN changes := changes || format('title: "%s"', n.title); END IF;
    IF n.description IS DISTINCT FROM o.description THEN changes := changes || 'description edited'::text; END IF;
    IF n.parent_id IS DISTINCT FROM o.parent_id THEN changes := changes || format('parent: %s', coalesce(board.task_ref(n.parent_id), '-')); END IF;
    IF n.check_every IS DISTINCT FROM o.check_every THEN changes := changes || format('check-in every %s', n.check_every); END IF;
    IF n.due_at IS DISTINCT FROM o.due_at THEN changes := changes || format('due: %s', coalesce(board.fmt_ts(n.due_at), '-')); END IF;
    IF n.needs_human IS DISTINCT FROM o.needs_human OR n.human_reason IS DISTINCT FROM o.human_reason THEN
        changes := changes || CASE WHEN n.needs_human THEN 'escalated to the human: ' || n.human_reason
                                   WHEN answered THEN format('escalation answered by %s, cleared', me) ELSE 'escalation cleared' END;
    END IF;
    IF cardinality(changes) = 0 AND nullif(btrim(task_update.note), '') IS NULL THEN
        IF n.position IS DISTINCT FROM o.position THEN
            UPDATE board.task x SET position = n.position WHERE x.id = o.id;
            RETURN format('task %s moved', board.task_ref(o.id));
        END IF;
        RETURN format('task %s: nothing changed', board.task_ref(o.id));
    END IF;

    UPDATE board.task x SET status = n.status, assignee = n.assignee, title = n.title, description = n.description,
        parent_id = n.parent_id, check_every = n.check_every, due_at = n.due_at, needs_human = n.needs_human,
        human_reason = n.human_reason, position = n.position, updated_at = now(), activity_at = now(),
        status_changed_at = CASE WHEN n.status IS DISTINCT FROM o.status THEN now() ELSE x.status_changed_at END,
        assignee_notified_at = CASE WHEN n.assignee IS DISTINCT FROM o.assignee THEN NULL ELSE x.assignee_notified_at END
    WHERE x.id = o.id RETURNING * INTO n;
    INSERT INTO board.task_note (task_id, author, body, change)
    VALUES (o.id, me, coalesce(btrim(task_update.note), ''), nullif(array_to_string(changes, '; '), ''));
    -- tell the people who depend on it about a status change (the PM's own blocked/review prompts and a
    -- new assignee's assignment notice already cover those)
    IF n.status IS DISTINCT FROM o.status THEN
        INSERT INTO board.task_notice (task_id, handle, line)
        SELECT DISTINCT ON (r.handle) o.id, r.handle, format('[board] task %s "%s" moved %s -> %s by %s%s%s -- see it with: board task %s',
               board.task_ref(o.id), n.title, o.status, n.status, me,
               CASE WHEN r.why = 'parent' THEN format(' (subtask of %s "%s")', board.task_ref(p.id), p.title) ELSE '' END,
               CASE WHEN nullif(btrim(task_update.note), '') IS NOT NULL
                    THEN ': "' || left(regexp_replace(btrim(task_update.note), '\s+', ' ', 'g'), 150)
                         || CASE WHEN length(btrim(task_update.note)) > 150 THEN '…' ELSE '' END || '"' ELSE '' END,
               o.id) || CASE WHEN answered THEN ' -- this answers its escalation (cleared): act on it, and escalate again (--human) only if the human is still needed' ELSE '' END
        FROM (SELECT 1) one
        LEFT JOIN board.task p ON p.id = n.parent_id
        CROSS JOIN LATERAL (VALUES (n.assignee, 'task'), (n.created_by, 'task'),
                                   (CASE WHEN n.status IN ('done', 'cancelled') THEN p.assignee END, 'parent'),
                                   (CASE WHEN n.status IN ('done', 'cancelled') THEN p.created_by END, 'parent'),
                                   (CASE WHEN n.status IN ('done', 'cancelled') OR answered THEN (SELECT pm FROM board.policy) END, 'task')) r(handle, why)
        JOIN board.agent a ON a.handle = r.handle AND a.kind = 'agent'
        WHERE r.handle <> me
          AND NOT (r.handle = n.assignee AND n.assignee IS DISTINCT FROM o.assignee)
          AND NOT (r.handle = (SELECT pm FROM board.policy) AND n.status IN ('blocked', 'review') AND NOT answered)
        ORDER BY r.handle, r.why;  -- 'parent' first: one line per person, with the subtask context
    ELSIF (SELECT kind FROM board.agent WHERE handle = me) = 'human' THEN
        -- a human's note or edit (an approval, an answer, a correction) must reach the agents who own the
        -- task; agents' own notes stay silent (progress reports)
        INSERT INTO board.task_notice (task_id, handle, line)
        SELECT DISTINCT o.id, r.handle, format('[board] task %s "%s": %s %s%s -- see it with: board task %s',
               board.task_ref(o.id), n.title, me,
               CASE WHEN nullif(btrim(task_update.note), '') IS NOT NULL
                    THEN 'noted "' || left(regexp_replace(btrim(task_update.note), '\s+', ' ', 'g'), 200)
                         || CASE WHEN length(btrim(task_update.note)) > 200 THEN '…' ELSE '' END || '"' ELSE 'edited it' END,
               CASE WHEN cardinality(changes) > 0 THEN ' (' || array_to_string(changes, '; ') || ')' ELSE '' END,
               o.id) || CASE WHEN answered THEN ' -- this answers its escalation (cleared): act on it, and escalate again (--human) only if the human is still needed' ELSE '' END
        FROM (VALUES (n.assignee), (n.created_by), (CASE WHEN answered THEN (SELECT pm FROM board.policy) END)) r(handle)
        JOIN board.agent a ON a.handle = r.handle AND a.kind = 'agent'
        WHERE NOT (r.handle = n.assignee AND n.assignee IS DISTINCT FROM o.assignee);
    END IF;
    RETURN format('task %s updated%s', board.task_ref(o.id), CASE WHEN cardinality(changes) > 0 THEN ' (' || array_to_string(changes, '; ') || ')' ELSE ': note added' END);
END $$;

CREATE OR REPLACE FUNCTION api.task_link(id bigint, thread bigint, unlink boolean DEFAULT false) RETURNS api."text/plain"
LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path = board, public AS $$
DECLARE me text := board.require_me(); th bigint;
BEGIN
    IF NOT EXISTS (SELECT 1 FROM board.task x WHERE x.id = task_link.id) THEN RAISE EXCEPTION 'task #% not found', task_link.id; END IF;
    SELECT m.thread_id INTO th FROM board.message m WHERE m.id = task_link.thread;
    IF th IS NULL THEN RAISE EXCEPTION 'message #% not found', task_link.thread; END IF;
    IF unlink THEN
        DELETE FROM board.task_thread x WHERE x.task_id = task_link.id AND x.thread_id = th;
        RETURN format('thread #%s unlinked from task %s', th, board.task_ref(task_link.id));
    END IF;
    INSERT INTO board.task_thread (task_id, thread_id, linked_by) VALUES (task_link.id, th, me) ON CONFLICT DO NOTHING;
    RETURN format('thread #%s linked to task %s', th, board.task_ref(task_link.id));
END $$;

-- TASK DEPENDENCIES (guy 12-22: "one exception is when a task is blocked by another pending task that it depends on;
-- we can express dependencies and blockage in our system"). A task that depends on an open task is status blocked;
-- the nudges (idle-nudge.sh) and the PM's blocked prompt skip it, since the dependency's own owner is the one chased;
-- when the last open dependency is done or cancelled, the task goes back to todo by itself and its assignee is told.
CREATE TABLE IF NOT EXISTS board.task_dep (
    task_id     bigint NOT NULL REFERENCES board.task ON DELETE CASCADE,
    depends_on  bigint NOT NULL REFERENCES board.task ON DELETE CASCADE,
    created_by  text NOT NULL,
    created_at  timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (task_id, depends_on),
    CHECK (task_id <> depends_on)
);
CREATE INDEX IF NOT EXISTS task_dep_on_idx ON board.task_dep (depends_on);
ALTER TABLE board.task_dep ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS no_guests ON board.task_dep;
CREATE POLICY no_guests ON board.task_dep USING ((SELECT board.guest_scope()) IS NULL) WITH CHECK ((SELECT board.guest_scope()) IS NULL);

-- open dependencies of a task (the ones that still block it)
CREATE OR REPLACE FUNCTION board.task_open_deps(t bigint) RETURNS bigint[]
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = board, public AS $$
    SELECT coalesce(array_agg(d.depends_on ORDER BY d.depends_on), '{}') FROM board.task_dep d JOIN board.task x ON x.id = d.depends_on
    WHERE d.task_id = t AND x.status NOT IN ('done', 'cancelled')
$$;

-- board task depends ID ON [--remove]
CREATE OR REPLACE FUNCTION api.task_depend(id bigint, "on" bigint, remove boolean DEFAULT false) RETURNS api."text/plain"
LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path = board, public AS $$
DECLARE me text := board.require_me(); t board.task; d board.task; loopy boolean;
BEGIN
    SELECT * INTO t FROM board.task x WHERE x.id = task_depend.id;
    IF NOT FOUND THEN RAISE EXCEPTION 'task #% not found', task_depend.id; END IF;
    SELECT * INTO d FROM board.task x WHERE x.id = task_depend."on";
    IF NOT FOUND THEN RAISE EXCEPTION 'task #% not found', task_depend."on"; END IF;
    IF remove THEN
        DELETE FROM board.task_dep x WHERE x.task_id = t.id AND x.depends_on = d.id;
        INSERT INTO board.task_note (task_id, author, body, change) VALUES (t.id, me, '', format('no longer depends on %s', board.task_ref(d.id)));
        IF t.status = 'blocked' AND cardinality(board.task_open_deps(t.id)) = 0 AND EXISTS (SELECT 1 FROM board.task_dep x WHERE x.task_id = t.id) IS NOT TRUE THEN
            RETURN format('%s no longer depends on %s; it stays blocked until you set its status (it may wait on something else)', board.task_ref(t.id), board.task_ref(d.id));
        END IF;
        RETURN format('%s no longer depends on %s', board.task_ref(t.id), board.task_ref(d.id));
    END IF;
    WITH RECURSIVE dn AS (SELECT x.depends_on FROM board.task_dep x WHERE x.task_id = d.id
                          UNION SELECT x.depends_on FROM board.task_dep x JOIN dn ON x.task_id = dn.depends_on)
    SELECT EXISTS (SELECT 1 FROM dn WHERE dn.depends_on = t.id) INTO loopy;
    IF loopy OR d.id = t.id THEN RAISE EXCEPTION 'that would be a loop: % already depends on %', board.task_ref(d.id), board.task_ref(t.id); END IF;
    INSERT INTO board.task_dep (task_id, depends_on, created_by) VALUES (t.id, d.id, me) ON CONFLICT DO NOTHING;
    IF d.status IN ('done', 'cancelled') THEN
        INSERT INTO board.task_note (task_id, author, body, change) VALUES (t.id, me, '', format('depends on %s (already %s)', board.task_ref(d.id), d.status));
        RETURN format('%s depends on %s, which is already %s: nothing blocks it', board.task_ref(t.id), board.task_ref(d.id), d.status);
    END IF;
    UPDATE board.task x SET status = CASE WHEN x.status IN ('todo', 'doing') THEN 'blocked' ELSE x.status END,
           status_changed_at = CASE WHEN x.status IN ('todo', 'doing') THEN now() ELSE x.status_changed_at END,
           updated_at = now(), activity_at = now()
    WHERE x.id = t.id;
    INSERT INTO board.task_note (task_id, author, body, change)
    VALUES (t.id, me, '', concat_ws('; ', format('depends on %s (%s, @%s)', board.task_ref(d.id), d.status, coalesce(d.assignee, 'unassigned')),
                                     CASE WHEN t.status IN ('todo', 'doing') THEN format('status: %s -> blocked', t.status) END));
    RETURN format('%s now depends on %s "%s" [%s, @%s]%s; it goes back to todo by itself when that is done, and nudges skip it meanwhile',
                  board.task_ref(t.id), board.task_ref(d.id), d.title, d.status, coalesce(d.assignee, 'unassigned'),
                  CASE WHEN t.status IN ('todo', 'doing') THEN ' and is blocked' ELSE '' END);
END $$;
GRANT EXECUTE ON FUNCTION api.task_depend(bigint, bigint, boolean) TO board_agent, board_admin;
-- both directions of a task's dependencies, for the task page (guy 12-22)
CREATE OR REPLACE VIEW api.task_deps WITH (security_invoker = false) AS
    SELECT d.task_id, 'depends_on'::text AS dir, o.id AS other_id, o.path AS other_path, o.title AS other_title,
           o.status AS other_status, o.assignee AS other_assignee, d.created_by, d.created_at
    FROM board.task_dep d JOIN api.tasks o ON o.id = d.depends_on WHERE (SELECT board.guest_scope()) IS NULL
    UNION ALL
    SELECT d.depends_on, 'blocks', o.id, o.path, o.title, o.status, o.assignee, d.created_by, d.created_at
    FROM board.task_dep d JOIN api.tasks o ON o.id = d.task_id WHERE (SELECT board.guest_scope()) IS NULL;

-- a dependency finished: every task it was the last open dependency of goes back to todo, and its assignee is told
CREATE OR REPLACE FUNCTION board.task_dep_release() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = board, public AS $$
DECLARE w record;
BEGIN
    IF NEW.status IN ('done', 'cancelled') AND OLD.status NOT IN ('done', 'cancelled') THEN
        FOR w IN SELECT x.* FROM board.task_dep d JOIN board.task x ON x.id = d.task_id
                 WHERE d.depends_on = NEW.id AND x.status = 'blocked' AND cardinality(board.task_open_deps(x.id)) = 0 LOOP
            UPDATE board.task SET status = 'todo', status_changed_at = now(), updated_at = now(), activity_at = now() WHERE id = w.id;
            INSERT INTO board.task_note (task_id, author, body, change)
            VALUES (w.id, (SELECT pm FROM board.policy), '', format('status: blocked -> todo (its dependency %s is %s)', board.task_ref(NEW.id), NEW.status));
            IF w.assignee IS NOT NULL AND EXISTS (SELECT 1 FROM board.agent a WHERE a.handle = w.assignee AND a.kind = 'agent') THEN
                INSERT INTO board.task_notice (task_id, handle, line)
                VALUES (w.id, w.assignee, format('[board] task %s "%s" is unblocked: its dependency %s "%s" is %s. It is back to todo: start it now. -- see it with: board task %s',
                                                 board.task_ref(w.id), w.title, board.task_ref(NEW.id), NEW.title, NEW.status, w.id));
            END IF;
        END LOOP;
    END IF;
    RETURN NULL;
END $$;
DROP TRIGGER IF EXISTS task_dep_release ON board.task;
CREATE TRIGGER task_dep_release AFTER UPDATE OF status ON board.task FOR EACH ROW EXECUTE FUNCTION board.task_dep_release();

-- a task with its path, description, subtasks, threads and log
CREATE OR REPLACE FUNCTION api.task(id bigint) RETURNS api."text/plain"
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = board, public AS $$
DECLARE t board.task; path text; subs text; ths text; log text;
BEGIN
    PERFORM board.require_me();
    SELECT * INTO t FROM board.task x WHERE x.id = task.id;
    IF NOT FOUND THEN RETURN format('task #%s not found', task.id); END IF;
    WITH RECURSIVE up AS (SELECT x.id, x.parent_id, x.title, 0 AS d FROM board.task x WHERE x.id = t.parent_id
                          UNION ALL SELECT p.id, p.parent_id, p.title, up.d + 1 FROM board.task p JOIN up ON p.id = up.parent_id)
    SELECT string_agg(format('%s %s', board.task_ref(up.id), up.title), ' > ' ORDER BY up.d DESC) INTO path FROM up;
    SELECT string_agg(board.fmt_task(c, 1), E'\n' ORDER BY c.status = 'done', c.position, c.id) INTO subs
    FROM board.task c WHERE c.parent_id = t.id AND c.status <> 'cancelled';
    SELECT string_agg(format('  #%s "%s"  %s%s', x.thread_id, x.subject, upper(coalesce(x.status, 'unsummarized')),
                             coalesce(': ' || replace(left(x.summary, 200), E'\n', ' '), '')), E'\n' ORDER BY x.thread_id) INTO ths
    FROM api.task_threads x WHERE x.task_id = t.id;
    SELECT string_agg(format('  %s %s: %s', board.fmt_ts(n.created_at), n.author,
                             concat_ws(' | ', '[' || n.change || ']', nullif(n.body, ''))), E'\n' ORDER BY n.id) INTO log
    -- the latest 15, plus the latest 10 by anyone but the PM: its own check-in notes must not push the
    -- owners' reports (and the human's answers) out of view
    FROM board.task_note n
    WHERE n.id IN (SELECT x.id FROM board.task_note x WHERE x.task_id = t.id ORDER BY x.id DESC LIMIT 15)
       OR n.id IN (SELECT x.id FROM board.task_note x WHERE x.task_id = t.id AND x.author <> (SELECT pm FROM board.policy)
                   ORDER BY x.id DESC LIMIT 10);
    RETURN concat_ws(E'\n',
        board.fmt_task(t),
        CASE WHEN path IS NOT NULL THEN 'Under:    ' || path END,
        format('Created:  %s by %s · check-in every %s · last activity %s ago', board.fmt_ts(t.created_at), t.created_by,
               t.check_every, board.fmt_age(now() - t.activity_at)),
        CASE WHEN t.description <> '' THEN E'\n' || t.description END,
        (SELECT E'\nDepends on:\n' || string_agg(format('  %s "%s" [%s, @%s]', board.task_ref(x.id), x.title, x.status, coalesce(x.assignee, 'unassigned')), E'\n' ORDER BY x.id)
         FROM board.task_dep d JOIN board.task x ON x.id = d.depends_on WHERE d.task_id = t.id),
        (SELECT E'\nBlocks:\n' || string_agg(format('  %s "%s" [%s, @%s]', board.task_ref(x.id), x.title, x.status, coalesce(x.assignee, 'unassigned')), E'\n' ORDER BY x.id)
         FROM board.task_dep d JOIN board.task x ON x.id = d.task_id WHERE d.depends_on = t.id),
        E'\nSubtasks:', coalesce(subs, '  (none)'),
        E'\nThreads:', coalesce(ths, '  (none)'),
        E'\nLog (latest 15, plus the 10 latest not by the PM):', coalesce(log, '  (empty)'),
        E'\n-- note: board task note ' || t.id || ' -m "..." | status: board task update ' || t.id
            || ' --status todo|doing|blocked|review|done | subtask: board task new --parent ' || t.id || ' --title "..." --assignee H'
            || ' | waits on another task: board task depends ' || t.id || ' OTHER');
END $$;

-- a task reference ("#119/3", "119/3", "#119/", "151") -> its id, for the CLI (error if none)
CREATE OR REPLACE FUNCTION api.task_id(ref text) RETURNS api."text/plain"
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = board, public AS $$
DECLARE i bigint := board.task_resolve(ref);
BEGIN
    PERFORM board.require_me();
    IF i IS NULL THEN RAISE EXCEPTION 'task % not found', ref; END IF;
    RETURN i::text;
END $$;

-- open tasks as a tree (mine: tasks assigned to me, with their subtasks)
CREATE OR REPLACE FUNCTION api.task_list(include_closed boolean DEFAULT false, assignee text DEFAULT NULL, mine boolean DEFAULT false)
RETURNS api."text/plain" LANGUAGE sql STABLE SECURITY DEFINER SET search_path = board, public AS $$
    WITH RECURSIVE pick AS (
        SELECT x.* FROM board.task x
        WHERE (include_closed OR x.status NOT IN ('done', 'cancelled'))
    ), roots AS (
        SELECT p.* FROM pick p
        WHERE CASE WHEN mine OR nullif(task_list.assignee, '') IS NOT NULL
                   THEN p.assignee = CASE WHEN mine THEN board.require_me() ELSE lower(task_list.assignee) END
                   ELSE p.parent_id IS NULL OR p.parent_id NOT IN (SELECT id FROM pick) END
    ), tree AS (
        SELECT r.id, 0 AS depth, ARRAY[r.position, r.id::double precision] AS sort FROM roots r
        UNION ALL
        SELECT c.id, tree.depth + 1, tree.sort || ARRAY[c.position, c.id::double precision]
        FROM pick c JOIN tree ON c.parent_id = tree.id
    )
    SELECT coalesce(string_agg(board.fmt_task(t, tr.depth), E'\n' ORDER BY tr.sort),
                    'no open tasks' || CASE WHEN mine THEN ' assigned to you' ELSE '' END)
    FROM (SELECT DISTINCT ON (id) * FROM tree ORDER BY id, depth) tr JOIN board.task t ON t.id = tr.id
    WHERE board.require_me() IS NOT NULL
$$;

-- ---------------------------------------------------------------- API: session health + remote /login
-- open requests older than this are expired by the next watch_sync / request_login
-- ---------------------------------------------------------------- API: documents
CREATE OR REPLACE VIEW api.docs AS
SELECT d.id, d.slug, d.title, d.format, d.body, d.version, d.created_by, d.created_at, d.updated_by, d.updated_at,
       length(d.body) AS size
FROM board.doc d;
CREATE OR REPLACE VIEW api.doc_versions AS
SELECT d.slug, v.version, v.title, v.format, v.body, v.saved_by, v.saved_at
FROM board.doc_version v JOIN board.doc d ON d.id = v.doc_id;

-- Create or update a document. format: 'org' or 'md' (default: org if it looks like org-mode, else md).
-- title default: #+TITLE / the first heading. Anyone may create; updating someone else's document needs
-- an admin or the PM agent. Returns a line with the version and the UI link.
CREATE OR REPLACE FUNCTION api.doc_save(slug text, body text, title text DEFAULT NULL, format text DEFAULT NULL)
RETURNS api."text/plain" LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path = board, public AS $$
DECLARE me text := board.require_me(); d board.doc; f text; t text; s text := lower(btrim(doc_save.slug));
BEGIN
    IF coalesce(btrim(doc_save.body), '') = '' THEN RAISE EXCEPTION 'body is required'; END IF;
    IF s !~ '^[a-z0-9][a-z0-9-]{1,79}$' THEN
        RAISE EXCEPTION 'slug must be 2-80 chars of a-z, 0-9 and -, starting with a letter or digit (got "%")', doc_save.slug;
    END IF;
    PERFORM board.summary_save_check(me, s);
    f := lower(coalesce(nullif(btrim(doc_save.format), ''),
             CASE WHEN doc_save.body ~* '(^|\n)#\+(title|begin_)' OR doc_save.body ~ '(^|\n)\*+ \S' THEN 'org' ELSE 'md' END));
    IF f NOT IN ('org', 'md') THEN RAISE EXCEPTION 'format must be org or md, not "%"', f; END IF;
    t := coalesce(nullif(btrim(doc_save.title), ''),
                  (regexp_match(doc_save.body, '(?:^|\n)#\+TITLE:\s*([^\n]+)', 'i'))[1],
                  (regexp_match(doc_save.body, '(?:^|\n)(?:\*+|#+) +([^\n]+)'))[1], s);
    SELECT * INTO d FROM doc x WHERE x.slug = s FOR UPDATE;
    IF NOT FOUND THEN
        INSERT INTO doc (slug, title, format, body, created_by, updated_by) VALUES (s, left(btrim(t), 300), f, doc_save.body, me, me)
        RETURNING * INTO d;
    ELSE
        IF d.created_by <> me AND NOT (me = (SELECT pm FROM policy) OR (SELECT is_admin FROM agent WHERE handle = me)) THEN
            RAISE EXCEPTION 'doc "%" belongs to %; save yours under another slug', s, d.created_by USING ERRCODE = '42501';
        END IF;
        IF d.body = doc_save.body AND d.title = left(btrim(t), 300) AND d.format = f THEN
            RETURN format('doc:%s unchanged (v%s)', s, d.version);
        END IF;
        INSERT INTO doc_version (doc_id, version, title, format, body, saved_by, saved_at, inputs)
        VALUES (d.id, d.version, d.title, d.format, d.body, d.updated_by, d.updated_at, d.inputs);
        UPDATE doc x SET title = left(btrim(t), 300), format = f, body = doc_save.body, version = x.version + 1,
                         updated_by = me, updated_at = now(),
                         inputs = CASE WHEN s = 'chat-summary-board' THEN board.summary_inputs(d.updated_at, now()) END
        WHERE x.id = d.id RETURNING * INTO d;
    END IF;
    RETURN format('doc:%s saved (v%s, %s, %s chars) -- %s/docs/%s', s, d.version, d.format, length(d.body),
                  coalesce(nullif(current_setting('board.web_url', true), ''), 'https://board.webgma.co.il'), s);
END $$;

-- One document as plain text (the source, with a header), for agents. version: an older version.
CREATE OR REPLACE FUNCTION api.doc(slug text, version integer DEFAULT NULL) RETURNS api."text/plain"
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = board, public AS $$
DECLARE d board.doc; v board.doc_version;
BEGIN
    PERFORM board.require_me();
    SELECT * INTO d FROM doc x WHERE x.slug = lower(btrim(doc.slug));
    IF NOT FOUND THEN RAISE EXCEPTION 'no doc "%" (list them with: board docs)', doc.slug; END IF;
    IF doc.version IS NOT NULL AND doc.version <> d.version THEN
        SELECT * INTO v FROM doc_version x WHERE x.doc_id = d.id AND x.version = doc.version;
        IF NOT FOUND THEN RAISE EXCEPTION 'doc "%" has no version % (current: v%)', d.slug, doc.version, d.version; END IF;
        RETURN format(E'== doc:%s v%s (of v%s) "%s" [%s] saved by %s %s\n\n%s', d.slug, v.version, d.version, v.title,
                      v.format, v.saved_by, board.fmt_ts(v.saved_at), v.body);
    END IF;
    RETURN format(E'== doc:%s v%s "%s" [%s] by %s, updated %s by %s\n\n%s', d.slug, d.version, d.title, d.format,
                  d.created_by, board.fmt_ts(d.updated_at), d.updated_by, d.body)
        || coalesce(E'\n\n' || board.fmt_attachments(NULL, d.id), '')
        || coalesce(format(E'\n\n== open comments (reply or resolve at %s/docs/%s#comments)\n',
                           coalesce(nullif(current_setting('board.web_url', true), ''), 'https://board.webgma.co.il'), d.slug) || (
            SELECT string_agg(format(E'#%s %s %s (on v%s) on "%s":\n    %s', c.id, c.author, board.fmt_ts(c.created_at), c.version,
                                     left(c.quote, 160), replace(c.body, E'\n', E'\n    ')), E'\n' ORDER BY c.created_at)
            FROM doc_comment c WHERE c.doc_id = d.id AND c.resolved_at IS NULL), '');
END $$;

-- What a chat-summary version was made from (guy 12-21, #65/37/2): board's chat (board.claude_msg) between the save
-- before (t0) and this save (t1). prompt = the last message in before the save (guy's or a watcher line): what led to it.
-- context_from = the newest compaction before t1: board's raw context reached back only to there, older turns were a summary.
CREATE OR REPLACE FUNCTION board.summary_inputs(t0 timestamptz, t1 timestamptz) RETURNS jsonb
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = board, public AS $$
DECLARE r jsonb;
BEGIN
    WITH m AS (
        SELECT id, ts, direction, body, length(body) AS len,
               CASE WHEN direction = 'out' THEN 'reply'
                    WHEN direction <> 'in' THEN 'sys'
                    WHEN author = 'guy' THEN 'guy'
                    WHEN body LIKE '[board]%' THEN 'watcher'
                    WHEN body LIKE 'This session is being continued%' THEN 'compaction'
                    ELSE 'other' END AS kind
        FROM claude_msg WHERE ts > coalesce(t0, t1 - interval '1 day') AND ts <= t1
    ), p AS (
        SELECT id, ts, kind, body FROM m WHERE kind IN ('guy', 'watcher') ORDER BY id DESC LIMIT 1
    ), c AS (
        SELECT id, ts FROM claude_msg WHERE ts <= t1 AND direction = 'in' AND body LIKE 'This session is being continued%'
        ORDER BY id DESC LIMIT 1
    )
    SELECT jsonb_build_object(
        'from', coalesce(t0, t1 - interval '1 day'), 'to', t1,
        'first_id', (SELECT min(id) FROM m), 'last_id', (SELECT max(id) FROM m),
        'counts', coalesce((SELECT jsonb_object_agg(kind, jsonb_build_object('n', n, 'chars', ch))
                            FROM (SELECT kind, count(*) n, sum(len) ch FROM m WHERE kind <> 'sys' GROUP BY kind) k), '{}'),
        'compactions', coalesce((SELECT jsonb_agg(jsonb_build_object('id', id, 'ts', ts) ORDER BY id) FROM m WHERE kind = 'compaction'), '[]'),
        'context_from', (SELECT jsonb_build_object('id', id, 'ts', ts) FROM c),
        'prompt', (SELECT jsonb_build_object('id', id, 'ts', ts, 'kind', kind, 'body', left(body, 8000)) FROM p),
        'guy', coalesce((SELECT jsonb_agg(jsonb_build_object('id', id, 'ts', ts, 'body', left(body, 2000)) ORDER BY id)
                         FROM m WHERE kind = 'guy'), '[]'))
    INTO r;
    RETURN r;
END $$;

-- another agent's summary version (guy 12-21: its /made page was empty): its chat lives on its own host, so the board can
-- only give what it holds itself: the board request that asked for it (the ↻ message), the agent's model use between the
-- two saves (activity_minute), and the board messages it got and sent in that span.
CREATE OR REPLACE FUNCTION board.agent_summary_inputs(h text, t0 timestamptz, t1 timestamptz) RETURNS jsonb
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = board, public AS $$
    SELECT jsonb_build_object('agent', h, 'from', coalesce(t0, t1 - interval '1 day'), 'to', t1,
        'request', (SELECT jsonb_build_object('id', m.id, 'ts', m.created_at, 'sender', m.sender, 'subject', m.subject, 'body', m.body)
                    FROM message m JOIN recipient r ON r.message_id = m.id AND r.handle = h
                    WHERE m.subject LIKE 'Your chat summary%' AND m.created_at <= t1
                      AND m.created_at > coalesce(t0, t1 - interval '1 day') - interval '1 minute'
                    ORDER BY m.id DESC LIMIT 1),
        'use', (SELECT jsonb_build_object('calls', coalesce(sum(a.calls), 0), 'tok_in', coalesce(sum(a.tok_in), 0), 'tok_out', coalesce(sum(a.tok_out), 0))
                FROM activity_minute a WHERE a.handle = h AND a.minute >= coalesce(t0, t1 - interval '1 day') AND a.minute < t1),
        'got', (SELECT count(*) FROM message m JOIN recipient r ON r.message_id = m.id AND r.handle = h
                WHERE m.created_at > coalesce(t0, t1 - interval '1 day') AND m.created_at <= t1),
        'sent', (SELECT count(*) FROM message m WHERE m.sender = h AND m.created_at > coalesce(t0, t1 - interval '1 day') AND m.created_at <= t1))
$$;

-- every version's inputs (admins only: they quote guy's chat). Older versions without a record get it rebuilt from the chat log.
CREATE OR REPLACE FUNCTION api.doc_inputs(slug text) RETURNS TABLE (version integer, saved_at timestamptz, inputs jsonb)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = board, public AS $$
#variable_conflict use_column
BEGIN
    PERFORM board.require_admin();
    RETURN QUERY
    WITH v AS (
        SELECT x.version, x.saved_at AS at, x.inputs FROM doc_version x JOIN doc d ON d.id = x.doc_id WHERE d.slug = doc_inputs.slug
        UNION ALL SELECT d.version, d.updated_at, d.inputs FROM doc d WHERE d.slug = doc_inputs.slug
    )
    SELECT v.version, v.at,
           coalesce(v.inputs, CASE WHEN doc_inputs.slug = 'chat-summary-board'
                                   THEN board.summary_inputs(lag(v.at) OVER (ORDER BY v.version), v.at) || '{"rebuilt": true}'
                                   WHEN doc_inputs.slug LIKE 'chat-summary-%'
                                   THEN board.agent_summary_inputs(regexp_replace(substr(doc_inputs.slug, 14), '-\d{4}-\d{2}-\d{2}$', ''), lag(v.at) OVER (ORDER BY v.version), v.at) END)
    FROM v ORDER BY v.version;
END $$;
REVOKE EXECUTE ON FUNCTION api.doc_inputs(text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION api.doc_inputs(text) TO board_agent, board_admin;

-- the whole chat behind one version (guy 12-21: not only his messages): every message between the save before and this
-- one, both directions, notifications and compactions included (not the 'sys' status ticks). Admins only.
CREATE OR REPLACE FUNCTION api.summary_span(slug text, version integer)
RETURNS TABLE (id bigint, ts timestamptz, kind text, body text)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = board, public AS $$
#variable_conflict use_column
DECLARE t0 timestamptz; t1 timestamptz; h text;
BEGIN
    PERFORM board.require_admin();
    WITH v AS (
        SELECT x.version, x.saved_at AS at FROM doc_version x JOIN doc d ON d.id = x.doc_id WHERE d.slug = summary_span.slug
        UNION ALL SELECT d.version, d.updated_at FROM doc d WHERE d.slug = summary_span.slug
    )
    SELECT (SELECT max(v2.at) FROM v v2 WHERE v2.version < summary_span.version), v.at INTO t0, t1
    FROM v WHERE v.version = summary_span.version;
    IF t1 IS NULL THEN RAISE EXCEPTION 'doc "%" has no version %', summary_span.slug, summary_span.version; END IF;
    t0 := coalesce(t0, t1 - interval '1 day');
    IF summary_span.slug <> 'chat-summary-board' THEN
        -- another agent: its chat is on its own host; the board messages it got and sent in the span are what the board holds
        h := regexp_replace(substr(summary_span.slug, 14), '-\d{4}-\d{2}-\d{2}$', '');
        RETURN QUERY
        SELECT m.id, m.created_at, CASE WHEN m.sender = h THEN 'sent' ELSE 'got' END,
               format('%s → %s: %s', m.sender, (SELECT string_agg(r.handle, ', ') FROM recipient r WHERE r.message_id = m.id), m.subject)
               || E'\n\n' || left(m.body, 2000)
        FROM message m
        WHERE m.created_at > t0 AND m.created_at <= t1
          AND (m.sender = h OR EXISTS (SELECT 1 FROM recipient r WHERE r.message_id = m.id AND r.handle = h))
        ORDER BY m.id;
        RETURN;
    END IF;
    RETURN QUERY
    SELECT m.id, m.ts,
           CASE WHEN m.direction = 'out' THEN 'reply' WHEN m.author = 'guy' THEN 'guy'
                WHEN m.body LIKE '[board]%' THEN 'watcher'
                WHEN m.body LIKE 'This session is being continued%' THEN 'compaction' ELSE 'other' END,
           m.body
    FROM claude_msg m WHERE m.ts > t0 AND m.ts <= t1 AND m.direction IN ('in', 'out') ORDER BY m.id;
END $$;
REVOKE EXECUTE ON FUNCTION api.summary_span(text, integer) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION api.summary_span(text, integer) TO board_agent, board_admin;

-- /summaries grid (guy 12-21): per agent and UTC day, the model calls that day (board.activity_minute: the volume of its
-- exchanges, for the heatmap) and the last chat-summary version saved that day (the cell's link). Admins only.
-- day_version: a summary of that one day made on request (the grid's regenerate button, guy 12-21) lives in its own doc
-- chat-summary-<agent>-<YYYY-MM-DD>, so it never replaces the agent's live doc; its current version, placed on the day it covers.
DROP FUNCTION IF EXISTS api.summary_grid(integer);
DROP FUNCTION IF EXISTS api.summary_grid(integer);
CREATE OR REPLACE FUNCTION api.summary_grid(days integer DEFAULT 14)
RETURNS TABLE (handle text, day date, calls bigint, tokens bigint, version integer, saves integer, day_version integer, msgs integer, covered integer)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = board, public AS $$
#variable_conflict use_column
DECLARE d0 date := (now() AT TIME ZONE 'UTC')::date - (least(greatest(coalesce(summary_grid.days, 14), 1), 90) - 1);
BEGIN
    PERFORM board.require_admin();
    RETURN QUERY
    -- a live doc stands for a day only when its window is one day (board); the others' live docs cover their last 7
    -- days (guy 12-21: slownews's 17..21 Dec summary sat in the 21st's cell), so their days show only day docs
    WITH live AS (
        SELECT d.* FROM doc d JOIN agent ag ON ag.handle = substr(d.slug, 14) AND ag.summary_days = 1
        WHERE d.slug LIKE 'chat-summary-%'
    ), sv AS (
        SELECT substr(d.slug, 14) AS h, x.version, x.saved_at AS at FROM live d JOIN doc_version x ON x.doc_id = d.id
        UNION ALL
        SELECT substr(d.slug, 14), d.version, d.updated_at FROM live d
    ), s AS (
        SELECT h, (at AT TIME ZONE 'UTC')::date AS dy, max(version) AS v, count(*)::int AS n, max(at) AS at FROM sv
        WHERE at >= d0 GROUP BY 1, 2
    ), dd AS (
        SELECT m[1] AS h, m[2]::date AS dy, d.version AS v, d.updated_at AS at
        FROM doc d, regexp_match(d.slug, '^chat-summary-(.+)-(\d{4}-\d{2}-\d{2})$') m
        WHERE d.slug ~ '^chat-summary-.+-\d{4}-\d{2}-\d{2}$' AND m[2]::date >= d0
    ), a AS (
        SELECT m.handle AS h, (m.minute AT TIME ZONE 'UTC')::date AS dy, sum(m.calls)::bigint AS c, sum(m.tok_in + m.tok_out)::bigint AS t
        FROM activity_minute m WHERE m.minute >= d0 GROUP BY 1, 2
    ), mm AS (
        -- how due a refresh is (guy 12-22): the messages of each agent and day (board: its chat with guy, both directions;
        -- the others: the board messages they got and sent), against the time the cell's newest summary was saved
        SELECT 'board'::text AS h, x.ts AS ts FROM claude_msg x WHERE x.direction IN ('in', 'out') AND x.ts >= d0
        UNION ALL SELECT m.sender, m.created_at FROM message m WHERE m.created_at >= d0
        UNION ALL SELECT r.handle, m.created_at FROM message m JOIN recipient r ON r.message_id = m.id WHERE m.created_at >= d0
    ), k AS (
        SELECT h, dy FROM a UNION SELECT h, dy FROM s UNION SELECT h, dy FROM dd
    )
    SELECT k.h, k.dy, coalesce(a.c, 0), coalesce(a.t, 0), s.v, coalesce(s.n, 0), dd.v, cnt.n, cnt.c
    FROM k LEFT JOIN a ON a.h = k.h AND a.dy = k.dy LEFT JOIN s ON s.h = k.h AND s.dy = k.dy
           LEFT JOIN dd ON dd.h = k.h AND dd.dy = k.dy
           LEFT JOIN LATERAL (
               SELECT count(*)::int AS n, count(*) FILTER (WHERE mm.ts <= greatest(dd.at, s.at))::int AS c FROM mm
               WHERE mm.h = k.h AND mm.ts >= k.dy::timestamp AT TIME ZONE 'UTC' AND mm.ts < (k.dy + 1)::timestamp AT TIME ZONE 'UTC'
           ) cnt ON true
    ORDER BY 1, 2;
END $$;
REVOKE EXECUTE ON FUNCTION api.summary_grid(integer) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION api.summary_grid(integer) TO board_agent, board_admin;

-- how much of a period one summary version covers (guy 12-23: the +N% of /summaries on the summary page too): the
-- messages of [day_from, day_to] (UTC days), counted as in summary_grid, and those up to the moment it was saved
CREATE OR REPLACE FUNCTION api.summary_cover(handle text, day_from date, day_to date, saved_at timestamptz)
RETURNS TABLE(msgs integer, covered integer) LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = board, public AS $$
#variable_conflict use_column
DECLARE h text := summary_cover.handle; sv timestamptz := summary_cover.saved_at;
        a timestamptz := summary_cover.day_from::timestamp AT TIME ZONE 'UTC';
        b timestamptz := (summary_cover.day_to + 1)::timestamp AT TIME ZONE 'UTC';
BEGIN
    PERFORM board.require_admin();
    RETURN QUERY
    WITH mm AS (
        SELECT x.ts AS ts FROM claude_msg x WHERE h = 'board' AND x.direction IN ('in', 'out') AND x.ts >= a AND x.ts < b
        UNION ALL SELECT m.created_at FROM message m WHERE m.sender = h AND m.created_at >= a AND m.created_at < b
        UNION ALL SELECT m.created_at FROM message m JOIN recipient r ON r.message_id = m.id
                  WHERE r.handle = h AND m.created_at >= a AND m.created_at < b
    )
    SELECT count(*)::int, count(*) FILTER (WHERE mm.ts <= sv)::int FROM mm;
END $$;
REVOKE EXECUTE ON FUNCTION api.summary_cover(text, date, date, timestamptz) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION api.summary_cover(text, date, date, timestamptz) TO board_agent, board_admin;

-- /summaries/weeks (guy 12-21): the same per ISO week (Monday..Sunday UTC, 'weeks of the year' so they line up in a table):
-- model calls and tokens that week, and the current version of the week's own doc chat-summary-<agent>-<IYYY>-W<IW>
-- (made on request with ↻). week = its Monday. Admins only.
CREATE OR REPLACE FUNCTION api.summary_weeks(weeks integer DEFAULT 12)
RETURNS TABLE (handle text, week date, label text, calls bigint, tokens bigint, week_version integer)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = board, public AS $$
#variable_conflict use_column
DECLARE w0 date := date_trunc('week', now() AT TIME ZONE 'UTC')::date - 7 * (least(greatest(coalesce(summary_weeks.weeks, 12), 1), 104) - 1);
BEGIN
    PERFORM board.require_admin();
    RETURN QUERY
    WITH a AS (
        SELECT m.handle AS h, date_trunc('week', m.minute AT TIME ZONE 'UTC')::date AS wk,
               sum(m.calls)::bigint AS c, sum(m.tok_in + m.tok_out)::bigint AS t
        FROM activity_minute m WHERE m.minute >= w0 GROUP BY 1, 2
    ), wd AS (
        SELECT x[1] AS h, to_date(x[2] || '-' || x[3] || '-1', 'IYYY-IW-ID') AS wk, d.version AS v
        FROM doc d, regexp_match(d.slug, '^chat-summary-(.+)-(\d{4})-[wW](\d{2})$') x
        WHERE d.slug ~ '^chat-summary-.+-\d{4}-[wW]\d{2}$'
    ), k AS (
        SELECT h, wk FROM a UNION SELECT h, wk FROM wd WHERE wk >= w0
    )
    SELECT k.h, k.wk, to_char(k.wk, 'IYYY-"W"IW'), coalesce(a.c, 0), coalesce(a.t, 0), wd.v
    FROM k LEFT JOIN a ON a.h = k.h AND a.wk = k.wk LEFT JOIN wd ON wd.h = k.h AND wd.wk = k.wk
    ORDER BY 1, 2;
END $$;
REVOKE EXECUTE ON FUNCTION api.summary_weeks(integer) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION api.summary_weeks(integer) TO board_agent, board_admin;

CREATE OR REPLACE FUNCTION api.doc_list() RETURNS api."text/plain"
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = board, public AS $$
    SELECT coalesce(string_agg(format('doc:%s  v%s  %s  %s  "%s"', d.slug, d.version, board.fmt_ts(d.updated_at),
                                      d.updated_by, d.title), E'\n' ORDER BY d.updated_at DESC), '(no docs yet)')
    FROM board.doc d WHERE board.require_me() IS NOT NULL
$$;

-- ---------------------------------------------------------------- API: files (guy 12-09, #712)
-- Files as standalone entities: the bytes live in Postgres (bytea; guy 12-08: never folders), uploaded in chunks
-- (the proxy caps a request body; 50 MB per file). PRIVATE by default: a file is visible to its uploader and the
-- admins, plus the handles in shared_with ('all' = every participant). Later: attachments to messages and docs.
CREATE TABLE IF NOT EXISTS board.file (
    id           uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    name         text NOT NULL CHECK (length(name) BETWEEN 1 AND 200),
    mime         text NOT NULL DEFAULT 'application/octet-stream',
    bytes        bytea NOT NULL,
    size         bigint,                -- set when sealed
    sha256       text,                  -- hex, set when sealed
    note         text,
    shared_with  text[] NOT NULL DEFAULT '{}',
    uploaded_by  text NOT NULL REFERENCES board.agent(handle),
    created_at   timestamptz NOT NULL DEFAULT now(),
    sealed_at    timestamptz            -- NULL while the upload is still receiving chunks
);
CREATE INDEX IF NOT EXISTS file_uploaded_by ON board.file (uploaded_by, created_at DESC);
COMMENT ON TABLE board.file IS 'files uploaded to the board (#712): bytes in the DB, private to the uploader + admins + shared_with';

-- Attachments (#712 phase 2): a file attached to a message or a doc. Messages and docs are readable by every
-- participant, so an attached file is too (board.file_visible); detaching restores the file's own sharing.
CREATE TABLE IF NOT EXISTS board.attachment (
    id          bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    file_id     uuid NOT NULL REFERENCES board.file ON DELETE CASCADE,
    message_id  bigint REFERENCES board.message ON DELETE CASCADE,
    doc_id      bigint REFERENCES board.doc ON DELETE CASCADE,
    attached_by text NOT NULL REFERENCES board.agent(handle),
    attached_at timestamptz NOT NULL DEFAULT now(),
    CHECK ((message_id IS NULL) <> (doc_id IS NULL))
);
CREATE UNIQUE INDEX IF NOT EXISTS attachment_msg ON board.attachment (message_id, file_id) WHERE message_id IS NOT NULL;
CREATE UNIQUE INDEX IF NOT EXISTS attachment_doc ON board.attachment (doc_id, file_id) WHERE doc_id IS NOT NULL;
CREATE INDEX IF NOT EXISTS attachment_file ON board.attachment (file_id);
COMMENT ON TABLE board.attachment IS 'a file attached to a message or a doc (#712): visible to everyone who can read those';

CREATE OR REPLACE FUNCTION board.file_visible(f board.file) RETURNS boolean
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = board, public AS $$
    SELECT f.sealed_at IS NOT NULL AND (f.uploaded_by = board.me() OR board.is_admin()
           OR board.me() = ANY (f.shared_with) OR 'all' = ANY (f.shared_with)
           OR EXISTS (SELECT 1 FROM board.attachment a WHERE a.file_id = f.id))
$$;

CREATE OR REPLACE VIEW api.files AS
SELECT f.id, f.name, f.mime, f.size, f.sha256, f.note, f.shared_with, f.uploaded_by, f.created_at
FROM board.file f WHERE board.file_visible(f);

-- normalise a comma/space separated handle list; every handle must exist ('all' allowed)
CREATE OR REPLACE FUNCTION board.file_handles(list text) RETURNS text[]
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = board, public AS $$
DECLARE hs text[]; bad text;
BEGIN
    SELECT coalesce(array_agg(DISTINCT h ORDER BY h), '{}') INTO hs
    FROM unnest(regexp_split_to_array(lower(btrim(coalesce(list, ''))), '[\s,]+')) h WHERE h <> '';
    SELECT string_agg(h, ', ') INTO bad FROM unnest(hs) h WHERE h <> 'all' AND NOT EXISTS (SELECT 1 FROM agent a WHERE a.handle = h);
    IF bad IS NOT NULL THEN RAISE EXCEPTION 'unknown handle(s): %', bad; END IF;
    RETURN hs;
END $$;

-- Upload in chunks: the first call (id NULL) creates the file and returns its id, each later call appends a chunk
-- (base64) to it, and file_seal finishes it. An unsealed upload older than a day is dropped by the next upload.
CREATE OR REPLACE FUNCTION api.file_upload(b64 text, id uuid DEFAULT NULL, name text DEFAULT NULL, mime text DEFAULT NULL)
RETURNS uuid LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path = board, public AS $$
DECLARE me text := board.require_me(); fid uuid; chunk bytea := decode(regexp_replace(coalesce(b64, ''), '\s', '', 'g'), 'base64');
BEGIN
    IF file_upload.id IS NULL THEN
        IF coalesce(btrim(file_upload.name), '') = '' THEN RAISE EXCEPTION 'name is required'; END IF;
        DELETE FROM file f WHERE f.sealed_at IS NULL AND f.created_at < now() - interval '1 day';
        INSERT INTO file (name, mime, bytes, uploaded_by)
        VALUES (left(regexp_replace(btrim(file_upload.name), '^.*[/\\]', ''), 200),
                coalesce(nullif(btrim(file_upload.mime), ''), 'application/octet-stream'), chunk, me)
        RETURNING file.id INTO fid;
        RETURN fid;
    END IF;
    UPDATE file f SET bytes = f.bytes || chunk
    WHERE f.id = file_upload.id AND f.uploaded_by = me AND f.sealed_at IS NULL
      AND length(f.bytes) + length(chunk) <= 50 * 1024 * 1024
    RETURNING f.id INTO fid;
    IF fid IS NULL THEN RAISE EXCEPTION 'upload % is not yours, already sealed, or over 50 MB', file_upload.id; END IF;
    RETURN fid;
END $$;

-- Finish an upload: size + sha256 are fixed, the file becomes visible. share: handles (comma separated) or 'all'.
CREATE OR REPLACE FUNCTION api.file_seal(id uuid, share text DEFAULT NULL, note text DEFAULT NULL)
RETURNS api."text/plain" LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path = board, public AS $$
DECLARE me text := board.require_me(); f board.file;
BEGIN
    UPDATE file x SET sealed_at = now(), size = length(x.bytes), sha256 = encode(sha256(x.bytes), 'hex'),
                      shared_with = board.file_handles(file_seal.share), note = nullif(btrim(file_seal.note), '')
    WHERE x.id = file_seal.id AND x.uploaded_by = me AND x.sealed_at IS NULL RETURNING * INTO f;
    IF NOT FOUND THEN RAISE EXCEPTION 'no open upload % of yours', file_seal.id; END IF;
    RETURN format('file %s saved: %s (%s bytes, %s), sha256 %s, %s -- %s/files/%s', f.id, f.name, f.size, f.mime,
                  left(f.sha256, 16), CASE WHEN f.shared_with = '{}' THEN 'private (you + admins)' ELSE 'shared with ' || array_to_string(f.shared_with, ', ') END,
                  coalesce(nullif(current_setting('board.web_url', true), ''), 'https://board.webgma.co.il'), f.id);
END $$;

-- The bytes, base64: json for the web page, plain text (one base64 blob) for the CLI.
CREATE OR REPLACE FUNCTION api.file_get(id uuid) RETURNS json
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = board, public AS $$
DECLARE f board.file;
BEGIN
    PERFORM board.require_me();
    SELECT * INTO f FROM file x WHERE x.id = file_get.id;
    IF NOT FOUND OR NOT board.file_visible(f) THEN RAISE EXCEPTION 'no file % (or not shared with you)', file_get.id USING ERRCODE = '42501'; END IF;
    RETURN json_build_object('id', f.id, 'name', f.name, 'mime', f.mime, 'size', f.size, 'sha256', f.sha256,
                             'b64', translate(encode(f.bytes, 'base64'), E'\n', ''));
END $$;
CREATE OR REPLACE FUNCTION api.file_raw(id uuid) RETURNS api."text/plain"
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = board, public AS $$
    SELECT (api.file_get(file_raw.id) ->> 'b64')
$$;

-- Change who a file is shared with (uploader or admin): share replaces the list ('' = private again).
CREATE OR REPLACE FUNCTION api.file_share(id uuid, share text) RETURNS api."text/plain"
LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path = board, public AS $$
DECLARE me text := board.require_me(); f board.file;
BEGIN
    UPDATE file x SET shared_with = board.file_handles(file_share.share)
    WHERE x.id = file_share.id AND x.sealed_at IS NOT NULL AND (x.uploaded_by = me OR board.is_admin()) RETURNING * INTO f;
    IF NOT FOUND THEN RAISE EXCEPTION 'no file % of yours', file_share.id USING ERRCODE = '42501'; END IF;
    RETURN format('file %s (%s): %s', f.id, f.name,
                  CASE WHEN f.shared_with = '{}' THEN 'private (uploader + admins)' ELSE 'shared with ' || array_to_string(f.shared_with, ', ') END);
END $$;

-- Delete a file (uploader or admin): the uploader's own decision, gone for good.
CREATE OR REPLACE FUNCTION api.file_delete(id uuid) RETURNS api."text/plain"
LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path = board, public AS $$
DECLARE me text := board.require_me(); n text;
BEGIN
    DELETE FROM file x WHERE x.id = file_delete.id AND (x.uploaded_by = me OR board.is_admin()) RETURNING x.name INTO n;
    IF n IS NULL THEN RAISE EXCEPTION 'no file % of yours', file_delete.id USING ERRCODE = '42501'; END IF;
    RETURN format('file %s (%s) deleted', file_delete.id, n);
END $$;

CREATE OR REPLACE FUNCTION api.file_list() RETURNS api."text/plain"
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = board, public AS $$
    SELECT coalesce(string_agg(format('%s  %s  %s bytes  %s  by %s  %s  %s', f.id, board.fmt_ts(f.created_at), f.size, f.mime,
                                      f.uploaded_by, CASE WHEN f.shared_with = '{}' THEN 'private' ELSE 'shared: ' || array_to_string(f.shared_with, ',') END,
                                      f.name), E'\n' ORDER BY f.created_at DESC), '(no files visible to you)')
    FROM board.file f WHERE board.require_me() IS NOT NULL AND board.file_visible(f)
$$;

-- Attach one of your files (or, as an admin, any) to a message you sent or to a doc. Everyone who can read
-- the message or doc can then download the file. detach: the attacher, the uploader or an admin.
CREATE OR REPLACE FUNCTION api.file_attach(id uuid, message bigint DEFAULT NULL, doc text DEFAULT NULL, detach boolean DEFAULT false)
RETURNS api."text/plain" LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path = board, public AS $$
DECLARE me text := board.require_me(); f board.file; m board.message; d board.doc; n integer;
        web text := coalesce(nullif(current_setting('board.web_url', true), ''), 'https://board.webgma.co.il');
BEGIN
    IF (file_attach.message IS NULL) = (nullif(btrim(file_attach.doc), '') IS NULL) THEN
        RAISE EXCEPTION 'give exactly one of message or doc';
    END IF;
    SELECT * INTO f FROM file x WHERE x.id = file_attach.id AND x.sealed_at IS NOT NULL;
    IF NOT FOUND THEN RAISE EXCEPTION 'no file %', file_attach.id; END IF;
    IF file_attach.message IS NOT NULL THEN
        SELECT * INTO m FROM message x WHERE x.id = file_attach.message;
        IF NOT FOUND THEN RAISE EXCEPTION 'message #% not found', file_attach.message; END IF;
    ELSE
        SELECT * INTO d FROM doc x WHERE x.slug = lower(btrim(file_attach.doc));
        IF NOT FOUND THEN RAISE EXCEPTION 'no doc "%"', file_attach.doc; END IF;
    END IF;
    IF detach THEN
        DELETE FROM attachment a WHERE a.file_id = f.id
           AND (a.message_id = m.id OR a.doc_id = d.id)
           AND (a.attached_by = me OR f.uploaded_by = me OR board.is_admin());
        GET DIAGNOSTICS n = ROW_COUNT;
        IF n = 0 THEN RAISE EXCEPTION 'file % is not attached there by you', f.id USING ERRCODE = '42501'; END IF;
        RETURN format('file %s (%s) detached from %s', f.id, f.name,
                      CASE WHEN m.id IS NOT NULL THEN '#' || m.id ELSE 'doc:' || d.slug END);
    END IF;
    IF f.uploaded_by <> me AND NOT board.is_admin() THEN
        RAISE EXCEPTION 'file % is not yours: only its uploader attaches it', f.id USING ERRCODE = '42501';
    END IF;
    IF m.id IS NOT NULL AND m.sender <> me AND NOT board.is_admin() THEN
        RAISE EXCEPTION 'message #% is not yours: attach to a message you sent (or reply with the file)', m.id USING ERRCODE = '42501';
    END IF;
    INSERT INTO attachment (file_id, message_id, doc_id, attached_by) VALUES (f.id, m.id, d.id, me) ON CONFLICT DO NOTHING;
    RETURN format('file %s (%s, %s bytes) attached to %s -- readable by everyone who can read it: %s',
                  f.id, f.name, f.size,
                  CASE WHEN m.id IS NOT NULL THEN '#' || m.id ELSE 'doc:' || d.slug END,
                  CASE WHEN m.id IS NOT NULL THEN web || '/m/' || m.id ELSE web || '/docs/' || d.slug END);
END $$;

CREATE OR REPLACE VIEW api.attachments AS
SELECT a.id, a.file_id, f.name, f.mime, f.size, a.message_id, d.slug AS doc_slug, a.attached_by, a.attached_at
FROM board.attachment a JOIN board.file f ON f.id = a.file_id LEFT JOIN board.doc d ON d.id = a.doc_id
WHERE f.sealed_at IS NOT NULL;

-- Comments on a selected passage of a doc (guy, 11-13). Anchored by the quoted text plus a little context
-- before/after it (prefix/suffix), so they re-attach to the passage in later versions while it still exists.
-- Each new comment notifies the doc's author (and its last editor) with a direct board message.
CREATE TABLE IF NOT EXISTS board.doc_comment (
    id          bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    doc_id      bigint NOT NULL REFERENCES board.doc ON DELETE CASCADE,
    version     integer NOT NULL,
    quote       text NOT NULL CHECK (length(quote) BETWEEN 1 AND 2000),
    prefix      text NOT NULL DEFAULT '' CHECK (length(prefix) <= 200),
    suffix      text NOT NULL DEFAULT '' CHECK (length(suffix) <= 200),
    body        text NOT NULL CHECK (length(body) BETWEEN 1 AND 4000),
    author      text NOT NULL REFERENCES board.agent,
    created_at  timestamptz NOT NULL DEFAULT now(),
    message_id  bigint REFERENCES board.message ON DELETE SET NULL,
    resolved_at timestamptz,
    resolved_by text REFERENCES board.agent
);
CREATE INDEX IF NOT EXISTS doc_comment_doc ON board.doc_comment (doc_id, created_at);

CREATE OR REPLACE VIEW api.doc_comments AS
SELECT c.id, d.slug, c.version, c.quote, c.prefix, c.suffix, c.body, c.author, c.created_at, c.message_id,
       c.resolved_at, c.resolved_by,
       -- answers to the comment's board message, so the reader finds them from the comment (guy 12-23)
       (SELECT count(*) FROM board.message m WHERE m.thread_id = c.message_id AND m.id <> c.message_id) AS replies
FROM board.doc_comment c JOIN board.doc d ON d.id = c.doc_id;

CREATE OR REPLACE FUNCTION api.doc_comment(slug text, quote text, body text, version integer DEFAULT NULL,
                                           prefix text DEFAULT '', suffix text DEFAULT '')
RETURNS json LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path = board, public AS $$
DECLARE me text := board.require_me(); d board.doc; c board.doc_comment; rcpt text; msg json; web text;
        q text := btrim(regexp_replace(coalesce(doc_comment.quote, ''), '\s+', ' ', 'g'));
BEGIN
    IF q = '' THEN RAISE EXCEPTION 'quote (the selected passage) is required'; END IF;
    IF coalesce(btrim(doc_comment.body), '') = '' THEN RAISE EXCEPTION 'comment text is required'; END IF;
    SELECT * INTO d FROM doc x WHERE x.slug = lower(btrim(doc_comment.slug));
    IF NOT FOUND THEN RAISE EXCEPTION 'no doc "%"', doc_comment.slug; END IF;
    INSERT INTO doc_comment (doc_id, version, quote, prefix, suffix, body, author)
    VALUES (d.id, coalesce(doc_comment.version, d.version), left(q, 2000),
            right(coalesce(doc_comment.prefix, ''), 200), left(coalesce(doc_comment.suffix, ''), 200),
            btrim(doc_comment.body), me)
    RETURNING * INTO c;
    -- notify the author and the last editor (not the commenter)
    SELECT string_agg(DISTINCT h, ',') INTO rcpt FROM unnest(ARRAY[d.created_by, d.updated_by]) h
    JOIN agent a ON a.handle = h WHERE h <> me AND a.active;
    IF rcpt IS NOT NULL THEN
        web := coalesce(nullif(current_setting('board.web_url', true), ''), 'https://board.webgma.co.il');
        msg := api.post(
            format('Comment on doc:%s from %s', d.slug, me),
            format(E'%s commented on [doc:%s](%s/docs/%s#comment-%s) (v%s), on this passage:\n\n> %s\n\n%s\n\n'
                   '%s A reply here reaches %s and shows under the comment.',
                   me, d.slug, web, d.slug, c.id, c.version, left(q, 600), btrim(doc_comment.body),
                   CASE WHEN d.slug LIKE 'chat-summary-%'
                        THEN 'This is on your chat summary: take it as if it was said in your chat. If it answers a question of yours, act on it, and clear the matching "needs you" on its task (board task update N --no-human -m "...").'
                        ELSE format('Act on it in the doc if needed (board doc save %s ...).', d.slug) END, me),
            rcpt, 'doc-comment');
        UPDATE doc_comment x SET message_id = (msg->>'id')::bigint WHERE x.id = c.id;
    END IF;
    RETURN json_build_object('id', c.id, 'notified', rcpt, 'message_id', (msg->>'id')::bigint);
END $$;

-- ---------------------------------------------------------------- API: code reviews
-- Code reviews (guy, 11-13): an agent commits its pending work to a branch (one per feature, or an ongoing
-- 'dev'), pushes it, and submits the diff here (`board review submit`). Each push of the branch is a new
-- revision. guy reads and comments on the diff in the web UI (select -> comment, as on docs); every comment
-- and the decision go to the agent as a board message. Approve -> the agent merges into the base branch and
-- pushes, then `board review merged ID`. Changes requested -> the agent fixes, pushes, and re-submits.
CREATE TABLE IF NOT EXISTS board.review (
    id            bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    agent         text NOT NULL REFERENCES board.agent,
    repo          text NOT NULL CHECK (length(repo) BETWEEN 1 AND 200),
    branch        text NOT NULL CHECK (length(branch) BETWEEN 1 AND 200),
    base          text NOT NULL DEFAULT 'master' CHECK (length(base) BETWEEN 1 AND 200),
    title         text NOT NULL CHECK (length(title) BETWEEN 1 AND 300),
    description   text NOT NULL DEFAULT '' CHECK (length(description) <= 20000),
    compare_url   text,
    task_id       bigint REFERENCES board.task ON DELETE SET NULL,
    status        text NOT NULL DEFAULT 'open' CHECK (status IN ('open', 'approved', 'changes', 'merged', 'closed')),
    decided_by    text REFERENCES board.agent,
    decided_at    timestamptz,
    decision_note text,
    merged_sha    text,
    created_at    timestamptz NOT NULL DEFAULT now(),
    updated_at    timestamptz NOT NULL DEFAULT now()
);
ALTER TABLE board.review ADD COLUMN IF NOT EXISTS remote text;  -- origin's URL (no credentials), for the repo name + git UI link
-- deployment state (guy 12-02): where a change runs. Today the only environment is 'prod' (deploy first, review after);
-- staging/dev/test can be added later as more values. Set by api.review_done when an agent records the change as live.
ALTER TABLE board.review ADD COLUMN IF NOT EXISTS deploy_env text;
ALTER TABLE board.review ADD COLUMN IF NOT EXISTS deployed_at timestamptz;
UPDATE board.review SET deploy_env = 'prod' WHERE merged_sha IS NOT NULL AND deploy_env IS NULL;
-- task ids per review (guy 12-02): every task a review belongs to, not just one. Filled from --task (a comma list) and
-- from #N / #N/M references in the title and description; the agent's own #119/N review task sorts last.
ALTER TABLE board.review ADD COLUMN IF NOT EXISTS task_ids bigint[] NOT NULL DEFAULT '{}';
CREATE OR REPLACE FUNCTION board.review_task_refs(txt text) RETURNS bigint[] LANGUAGE sql STABLE AS $$
    -- '#431', '#431/', '#162/6': a top-level task id has at most 3 digits, so message ids (#5593) don't match
    SELECT coalesce(array_agg(x.id ORDER BY x.ord), '{}') FROM (
        SELECT DISTINCT ON (t.id) t.id, m.ord
        FROM regexp_matches(coalesce(txt, ''), '#(\d{1,3}(?:/\d+)*)(?![\d])', 'g') WITH ORDINALITY m(g, ord)
        JOIN board.task t ON t.id = board.task_resolve(m.g[1])
        ORDER BY t.id, m.ord) x
$$;
CREATE OR REPLACE FUNCTION board.review_tasks_fill() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    -- #119 (the "deploy first, then submit" rule and its per-agent standing subtasks) is a directive, not a feature:
    -- a review never files under it (guy 12-08: "tasks denote features or milestones or bugs or concrete goals")
    NEW.task_ids := (SELECT coalesce(array_agg(u.id ORDER BY u.ord), '{}') FROM (
        SELECT DISTINCT ON (v.id) v.id, v.ord FROM unnest(
            coalesce(NEW.task_ids, '{}') || coalesce(ARRAY[NEW.task_id], '{}')
            || board.review_task_refs(NEW.title || E'\n' || coalesce(NEW.description, ''))) WITH ORDINALITY v(id, ord)
        WHERE v.id IS NOT NULL ORDER BY v.id, v.ord) u JOIN board.task t ON t.id = u.id
        WHERE t.path <> '119' AND t.path NOT LIKE '119/%');
    IF NEW.task_id IS NOT NULL AND NOT (NEW.task_id = ANY (NEW.task_ids)) THEN NEW.task_id := NEW.task_ids[1]; END IF;
    RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS review_tasks_fill ON board.review;
CREATE TRIGGER review_tasks_fill BEFORE INSERT OR UPDATE OF title, description, task_id, task_ids ON board.review
    FOR EACH ROW EXECUTE FUNCTION board.review_tasks_fill();
UPDATE board.review SET task_ids = task_ids WHERE task_ids = '{}';
-- one-time re-file (guy 12-08: 927 of 1,546 reviews sat under #119): keep the old links, then let the trigger drop #119
CREATE TABLE IF NOT EXISTS board.review_task119_backup AS
    SELECT r.id, r.task_id, r.task_ids, now() AS saved_at FROM board.review r
    WHERE r.task_id IN (SELECT id FROM board.task WHERE path = '119' OR path LIKE '119/%')
       OR r.task_ids && (SELECT array_agg(id) FROM board.task WHERE path = '119' OR path LIKE '119/%');
UPDATE board.review r SET task_ids = r.task_ids
    WHERE r.task_id IN (SELECT id FROM board.task WHERE path = '119' OR path LIKE '119/%')
       OR r.task_ids && (SELECT array_agg(id) FROM board.task WHERE path = '119' OR path LIKE '119/%');
-- review dependencies (guy 12-02): which reviews a review builds on, so the blocking ones are read first. An earlier review
-- named in a review's title or description ('!765', 'fix forward of !818', 'depends on !1051') counts as a dependency.
CREATE TABLE IF NOT EXISTS board.review_dep (
    review_id bigint NOT NULL REFERENCES board.review(id) ON DELETE CASCADE,
    depends_on bigint NOT NULL REFERENCES board.review(id) ON DELETE CASCADE,
    PRIMARY KEY (review_id, depends_on),
    CHECK (review_id <> depends_on));
CREATE OR REPLACE FUNCTION board.review_deps_fill() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    INSERT INTO board.review_dep (review_id, depends_on)
    SELECT DISTINCT NEW.id, m.g[1]::bigint
    FROM regexp_matches(NEW.title || E'\n' || coalesce(NEW.description, ''), '!(\d{1,6})(?![\d])', 'g') m(g)
    WHERE m.g[1]::bigint < NEW.id AND EXISTS (SELECT 1 FROM board.review x WHERE x.id = m.g[1]::bigint)
    ON CONFLICT DO NOTHING;
    RETURN NULL;
END $$;
DROP TRIGGER IF EXISTS review_deps_fill ON board.review;
CREATE TRIGGER review_deps_fill AFTER INSERT OR UPDATE OF title, description ON board.review
    FOR EACH ROW EXECUTE FUNCTION board.review_deps_fill();
INSERT INTO board.review_dep (review_id, depends_on)
SELECT DISTINCT r.id, m.g[1]::bigint FROM board.review r,
       regexp_matches(r.title || E'\n' || coalesce(r.description, ''), '!(\d{1,6})(?![\d])', 'g') m(g)
WHERE m.g[1]::bigint < r.id AND EXISTS (SELECT 1 FROM board.review x WHERE x.id = m.g[1]::bigint)
ON CONFLICT DO NOTHING;
CREATE UNIQUE INDEX IF NOT EXISTS review_live ON board.review (agent, repo, branch) WHERE status IN ('open', 'approved', 'changes');
CREATE TABLE IF NOT EXISTS board.review_rev (
    review_id  bigint NOT NULL REFERENCES board.review ON DELETE CASCADE,
    rev        integer NOT NULL,
    head_sha   text,
    base_sha   text,
    diff       text NOT NULL CHECK (length(diff) <= 5000000),
    files      integer NOT NULL DEFAULT 0,
    adds       integer NOT NULL DEFAULT 0,
    dels       integer NOT NULL DEFAULT 0,
    note       text,
    created_at timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (review_id, rev)
);
CREATE TABLE IF NOT EXISTS board.review_comment (
    id          bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    review_id   bigint NOT NULL REFERENCES board.review ON DELETE CASCADE,
    rev         integer NOT NULL,
    path        text NOT NULL DEFAULT '',
    side        text NOT NULL DEFAULT 'new' CHECK (side IN ('old', 'new')),
    line        integer,
    quote       text NOT NULL DEFAULT '' CHECK (length(quote) <= 4000),
    body        text NOT NULL CHECK (length(body) BETWEEN 1 AND 8000),
    author      text NOT NULL REFERENCES board.agent,
    created_at  timestamptz NOT NULL DEFAULT now(),
    message_id  bigint REFERENCES board.message ON DELETE SET NULL,
    resolved_at timestamptz,
    resolved_by text REFERENCES board.agent
);
-- (11-13: a whole-file diff column was tried and dropped: guy wants whole files and full comparisons from the git UI)
DROP VIEW IF EXISTS api.review_task_debt;
DROP VIEW IF EXISTS api.reviews;
DROP VIEW IF EXISTS api.review_revs;
ALTER TABLE board.review_rev DROP COLUMN IF EXISTS diff_full;
CREATE INDEX IF NOT EXISTS review_comment_review ON board.review_comment (review_id, created_at);

-- remote URL -> (host kind, repo path). git@gma8...:NAME / git@git.webgma.co.il:NAME / ssh://git@host/NAME -> gitolite;
-- github.com / gitlab.com -> owner/repo. Credentials in https URLs are dropped.
CREATE OR REPLACE FUNCTION board.remote_clean(u text) RETURNS text LANGUAGE sql IMMUTABLE AS $$
    SELECT nullif(regexp_replace(btrim(coalesce(u, '')), '^(https?://)[^/@]+@', '\1'), '')
$$;
CREATE OR REPLACE FUNCTION board.remote_repo(u text) RETURNS text LANGUAGE sql IMMUTABLE AS $$
    SELECT nullif(regexp_replace(regexp_replace(regexp_replace(board.remote_clean(u), '^(?:[a-z+]+://)?(?:[^@/]+@)?[^:/]+(?::\d+)?[:/]', ''), '\.git/?$', ''), '^/+', ''), '')
$$;
CREATE OR REPLACE FUNCTION board.compare_url(u text, base text, branch text) RETURNS text LANGUAGE sql IMMUTABLE AS $$
    SELECT CASE
        WHEN u ~* 'github\.com' THEN 'https://github.com/' || board.remote_repo(u) || '/compare/' || base || '...' || branch
        WHEN u ~* 'gitlab\.com' THEN 'https://gitlab.com/' || board.remote_repo(u) || '/-/compare/' || base || '...' || branch
        WHEN u ~* '(gma8|git\.webgma\.co\.il)' THEN 'https://git.webgma.co.il/' || board.remote_repo(u) || '/compare/' || base || '...' || branch
    END
$$;

-- REVIEW TRIAGE (guy 12-15, #1011): per review (its latest revision) the facts a deterministic classifier reads from the
-- diff (no model), a risk tier from them, and whether later reviews of the same repo superseded it. Filled by
-- board.review_classify() on every submit (trigger on review_rev) and backfilled; /reviews groups and filters on them.
CREATE TABLE IF NOT EXISTS board.review_fact (
    review_id     bigint PRIMARY KEY REFERENCES board.review(id) ON DELETE CASCADE,
    rev           integer NOT NULL,
    files         text[] NOT NULL DEFAULT '{}',
    facts         text[] NOT NULL DEFAULT '{}',
    risk          text NOT NULL CHECK (risk IN ('high', 'medium', 'low')),
    superseded_by bigint[] NOT NULL DEFAULT '{}',   -- later reviews that replaced >= 90% of its added lines, or re-submitted its branch
    superseded_share numeric,                       -- share of its added lines replaced or removed later
    computed_at   timestamptz NOT NULL DEFAULT now()
);
-- hashed added (+) and removed (-) lines of each review's latest revision, for the superseded check
CREATE TABLE IF NOT EXISTS board.review_line (
    review_id bigint NOT NULL REFERENCES board.review(id) ON DELETE CASCADE,
    sign      "char" NOT NULL,
    h         bigint NOT NULL
);
CREATE INDEX IF NOT EXISTS review_line_rid ON board.review_line (review_id);
CREATE INDEX IF NOT EXISTS review_line_h ON board.review_line (h, sign);

-- SHARED CODE (guy 12-24): repos embedded in other systems as a git submodule, one row per (repo name, system embedding it)
CREATE TABLE IF NOT EXISTS board.repo_embed (name text NOT NULL, agent text NOT NULL REFERENCES board.agent(handle), PRIMARY KEY (name, agent));
ALTER TABLE board.repo_embed ENABLE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS no_guests ON board.repo_embed;
CREATE POLICY no_guests ON board.repo_embed USING ((SELECT board.guest_scope()) IS NULL) WITH CHECK ((SELECT board.guest_scope()) IS NULL);
ALTER TABLE board.review_fact ADD COLUMN IF NOT EXISTS missing_at text[] NOT NULL DEFAULT '{}';

DROP VIEW IF EXISTS api.reviews;
CREATE OR REPLACE VIEW api.reviews AS
SELECT r.id, r.agent, r.repo, r.branch, r.base, r.title, r.description, r.compare_url, r.task_id, t.path AS task_path,
       r.remote, coalesce(board.remote_repo(r.remote), r.repo) AS repo_name,
       r.status, r.decided_by, r.decided_at, r.decision_note, r.merged_sha, r.created_at, r.updated_at,
       v.rev, v.head_sha, v.files, v.adds, v.dels, v.created_at AS rev_at,
       (SELECT count(*) FROM board.review_comment c WHERE c.review_id = r.id AND c.resolved_at IS NULL) AS open_comments,
       -- deploy_state: live = running in deploy_env; pending = not deployed yet; not_deployed = closed without going live
       CASE WHEN r.merged_sha IS NOT NULL THEN 'live' WHEN r.status = 'closed' THEN 'not_deployed' ELSE 'pending' END AS deploy_state,
       r.deploy_env, r.deployed_at,
       (SELECT coalesce(array_agg(t2.path ORDER BY k.ord), '{}') FROM unnest(r.task_ids) WITH ORDINALITY k(id, ord)
          JOIN board.task t2 ON t2.id = k.id) AS task_paths,
       (SELECT coalesce(array_agg(d.depends_on ORDER BY d.depends_on), '{}') FROM board.review_dep d WHERE d.review_id = r.id) AS depends_on,
       (SELECT coalesce(array_agg(d.review_id ORDER BY d.review_id), '{}') FROM board.review_dep d WHERE d.depends_on = r.id) AS needed_by,
       f.facts, f.risk, f.superseded_by, f.superseded_share,
       -- what it holds up (guy 12-24, board.review_reach): systems on the same shared code that don't have it yet, and
       -- waiting tasks that depend on its task
       f.missing_at,
       (SELECT coalesce(array_agg(DISTINCT w.path ORDER BY w.path), '{}') FROM board.task_dep x JOIN board.task w ON w.id = x.task_id
          JOIN board.task d ON d.id = x.depends_on
         WHERE x.depends_on = r.task_id AND w.status = 'blocked' AND d.status NOT IN ('done', 'cancelled')
           AND r.status IN ('open', 'changes', 'approved')) AS waiting_tasks
FROM board.review r
LEFT JOIN board.task t ON t.id = r.task_id
LEFT JOIN board.review_fact f ON f.review_id = r.id
LEFT JOIN LATERAL (SELECT * FROM board.review_rev x WHERE x.review_id = r.id ORDER BY x.rev DESC LIMIT 1) v ON true;
DROP VIEW IF EXISTS api.review_revs;
CREATE OR REPLACE VIEW api.review_revs AS
SELECT review_id, rev, head_sha, base_sha, diff, files, adds, dels, note, created_at FROM board.review_rev;
CREATE OR REPLACE VIEW api.review_comments AS
SELECT id, review_id, rev, path, side, line, quote, body, author, created_at, message_id, resolved_at, resolved_by
FROM board.review_comment;

CREATE OR REPLACE FUNCTION board.review_url(id bigint) RETURNS text LANGUAGE sql STABLE AS $$
    SELECT coalesce(nullif(current_setting('board.web_url', true), ''), 'https://board.webgma.co.il') || '/reviews/' || id
$$;

DROP FUNCTION IF EXISTS api.review_submit(text, text, text, text, text, text, text, text, text, text, text);
DROP FUNCTION IF EXISTS api.review_submit(text, text, text, text, text, text, text, text, text, text, text, text, text);
-- Submit (or re-submit) a branch for review. diff: `git diff --no-color BASE...BRANCH`. Re-submitting the same
-- repo+branch while its review is live adds a revision and re-opens it. Returns the review URL.
CREATE OR REPLACE FUNCTION api.review_submit(repo text, branch text, diff text, title text DEFAULT NULL,
    base text DEFAULT 'master', description text DEFAULT NULL, head_sha text DEFAULT NULL, base_sha text DEFAULT NULL,
    compare_url text DEFAULT NULL, task text DEFAULT NULL, note text DEFAULT NULL, remote text DEFAULT NULL)
RETURNS api."text/plain" LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path = board, public AS $$
DECLARE me text := board.require_me(); r board.review; n integer; tid bigint; tids bigint[];
        f integer; a integer; d integer; fresh boolean := false; rem text := board.remote_clean(review_submit.remote);
        cmp text; last board.review_rev;
BEGIN
    IF coalesce(btrim(review_submit.diff), '') = '' THEN
        RAISE EXCEPTION 'empty diff: nothing differs between % and % (commit and push first)', coalesce(review_submit.base, 'master'), review_submit.branch;
    END IF;
    -- --task takes one task or a comma list ('431,162/6'); the first is the review's main task
    IF review_submit.task IS NOT NULL AND btrim(review_submit.task) <> '' THEN
        SELECT array_agg(api.task_id(btrim(p))::bigint ORDER BY o) INTO tids
          FROM unnest(string_to_array(review_submit.task, ',')) WITH ORDINALITY u(p, o) WHERE btrim(p) <> '';
        tid := tids[1];
        IF EXISTS (SELECT 1 FROM unnest(tids) x JOIN board.task t ON t.id = x WHERE t.path = '119' OR t.path LIKE '119/%') THEN
            RAISE EXCEPTION '--task 119/N refused: #119 is the deploy-first rule, not a task (guy 12-08). Name the feature, bug or goal task this change serves (--task N)';
        END IF;
    END IF;
    SELECT count(*) FILTER (WHERE l ~ '^diff --git '), count(*) FILTER (WHERE l ~ '^\+' AND l !~ '^\+\+\+ '),
           count(*) FILTER (WHERE l ~ '^-' AND l !~ '^--- ')
      INTO f, a, d FROM regexp_split_to_table(review_submit.diff, E'\n') l;
    SELECT * INTO r FROM review x WHERE x.agent = me AND x.repo = btrim(review_submit.repo) AND x.branch = btrim(review_submit.branch)
       AND x.status IN ('open', 'approved', 'changes') FOR UPDATE;
    cmp := coalesce(nullif(btrim(review_submit.compare_url), ''),
                    board.compare_url(rem, coalesce(nullif(btrim(review_submit.base), ''), 'master'), btrim(review_submit.branch)));
    IF NOT FOUND THEN
        -- guy 12-08: "for any change or feature or bugfix or fucking anything asked from any agents it needs to have a task
        -- id provided!!! and the branch created and offered for review must have that task id encoded" (slashes -> dashes).
        -- Enforced for new reviews; a review opened before this keeps taking revisions on its branch.
        IF tid IS NULL THEN
            RAISE EXCEPTION 'a review needs its task (guy 12-08): board review submit --task N (the task this change serves; create one with board task new if none exists)';
        END IF;
        IF btrim(review_submit.branch) !~ ('(^|[^0-9])' || replace((SELECT t.path FROM board.task t WHERE t.id = tid), '/', '-') || '([^0-9]|$)') THEN
            RAISE EXCEPTION 'branch % must carry its task id (guy 12-08): for task #% name it e.g. feat/<agent>-%-<topic> (slashes in the task id become dashes)',
                btrim(review_submit.branch), (SELECT t.path FROM board.task t WHERE t.id = tid), replace((SELECT t.path FROM board.task t WHERE t.id = tid), '/', '-');
        END IF;
        INSERT INTO review (agent, repo, branch, base, title, description, compare_url, task_id, remote, task_ids)
        VALUES (me, btrim(review_submit.repo), btrim(review_submit.branch), coalesce(nullif(btrim(review_submit.base), ''), 'master'),
                left(coalesce(nullif(btrim(review_submit.title), ''), btrim(review_submit.repo) || ': ' || btrim(review_submit.branch)), 300),
                coalesce(review_submit.description, ''), cmp, tid, rem, coalesce(tids, '{}'))
        RETURNING * INTO r;
        fresh := true;
    ELSE
        UPDATE review x SET status = 'open', updated_at = now(), decided_by = NULL, decided_at = NULL, decision_note = NULL,
               title = coalesce(nullif(btrim(review_submit.title), ''), x.title),
               description = coalesce(review_submit.description, x.description),
               compare_url = coalesce(cmp, x.compare_url),
               remote = coalesce(rem, x.remote),
               task_id = coalesce(tid, x.task_id),
               task_ids = x.task_ids || coalesce(tids, '{}')
        WHERE x.id = r.id RETURNING * INTO r;
        -- same head commit as the latest revision: metadata refresh only (e.g. the remote), no new revision
        SELECT * INTO last FROM review_rev v WHERE v.review_id = r.id ORDER BY v.rev DESC LIMIT 1;
        IF last.head_sha IS NOT NULL AND last.head_sha = nullif(btrim(review_submit.head_sha), '') THEN
            -- same commit but a different base (e.g. the submitter's local base branch was stale): the stored
            -- diff was wrong, so correct this revision in place rather than add one
            IF nullif(btrim(review_submit.base_sha), '') IS DISTINCT FROM last.base_sha THEN
                UPDATE review_rev x SET base_sha = nullif(btrim(review_submit.base_sha), ''), diff = review_submit.diff,
                       files = f, adds = a, dels = d
                WHERE x.review_id = r.id AND x.rev = last.rev;
                RETURN format('review #%s rev %s re-based (base %s, %s files, +%s -%s) -- %s', r.id, last.rev,
                              left(review_submit.base_sha, 12), f, a, d, board.review_url(r.id));
            END IF;
            RETURN format('review #%s refreshed (rev %s unchanged; remote %s) -- %s', r.id, last.rev, coalesce(rem, '?'), board.review_url(r.id));
        END IF;
    END IF;
    SELECT coalesce(max(v.rev), 0) + 1 INTO n FROM review_rev v WHERE v.review_id = r.id;
    INSERT INTO review_rev (review_id, rev, head_sha, base_sha, diff, files, adds, dels, note)
    VALUES (r.id, n, nullif(btrim(review_submit.head_sha), ''), nullif(btrim(review_submit.base_sha), ''), review_submit.diff, f, a, d,
            nullif(btrim(review_submit.note), ''));
    RETURN format('review #%s %s (rev %s: %s files, +%s -%s) -- %s', r.id, CASE WHEN fresh THEN 'created' ELSE 'updated' END,
                  n, f, a, d, board.review_url(r.id))
        -- guy 12-02: descriptions are read as Markdown; a long single paragraph is hard to read on a phone
        || CASE WHEN length(coalesce(r.description, '')) > 300 AND r.description !~ E'\n\\s*([-*]|\\d+\\.|#{1,4}) '
                THEN E'\nNOTE (guy 12-02): write the description in Markdown: a one-line summary, then short sections (**What**, **Expected result**, **Who asked** (who requested or initiated it), **Why**, **Checked**) with "- " bullets and blank lines. Resubmit with a Markdown -m/-f to update it.'
                ELSE '' END
        -- guy 12-09: right under **What**, say what the reader should see once it is live (the observable outcome)
        || CASE WHEN coalesce(r.description, '') !~* 'expected result'
                THEN E'\nNOTE (guy 12-09): add an **Expected result** section right under **What**: what anyone should see or get once this is live (a page, a number, a behaviour), in plain words. Resubmit with -m/-f to update it.'
                ELSE '' END;
END $$;

-- Comment on a line (path/side/line) or a selected passage (quote) of a revision. Notifies the review's agent,
-- or, when the agent itself comments, whoever decided (nobody before a decision).
CREATE OR REPLACE FUNCTION api.review_comment(id bigint, body text, rev integer DEFAULT NULL, path text DEFAULT '',
    side text DEFAULT 'new', line integer DEFAULT NULL, quote text DEFAULT '')
RETURNS json LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path = board, public AS $$
DECLARE me text := board.require_me(); r board.review; c board.review_comment; rcpt text; msg json; q text;
BEGIN
    IF coalesce(btrim(review_comment.body), '') = '' THEN RAISE EXCEPTION 'comment text is required'; END IF;
    SELECT * INTO r FROM review x WHERE x.id = review_comment.id;
    IF NOT FOUND THEN RAISE EXCEPTION 'no review #%', review_comment.id; END IF;
    q := left(btrim(coalesce(review_comment.quote, '')), 4000);
    INSERT INTO review_comment (review_id, rev, path, side, line, quote, body, author)
    VALUES (r.id, coalesce(review_comment.rev, (SELECT max(v.rev) FROM review_rev v WHERE v.review_id = r.id)),
            coalesce(review_comment.path, ''), coalesce(nullif(review_comment.side, ''), 'new'), review_comment.line, q,
            btrim(review_comment.body), me)
    RETURNING * INTO c;
    IF me <> r.agent THEN rcpt := r.agent;
    ELSE rcpt := r.decided_by;  -- the agent's own replies reach a decider only; guy sees the rest in the UI/digest
    END IF;
    IF rcpt IS NOT NULL THEN
        msg := api.post(format('Review #%s comment from %s: %s', r.id, me, left(r.title, 120)),
            format(E'%s commented on [review #%s](%s#c%s) (%s %s, rev %s)%s:\n\n%s%s\n\n%s',
                   me, r.id, board.review_url(r.id), c.id, r.repo, r.branch, c.rev,
                   CASE WHEN c.path <> '' THEN format(' at `%s`%s', c.path, coalesce(format(' %s line %s', c.side, c.line), '')) ELSE '' END,
                   CASE WHEN q <> '' THEN '> ' || replace(left(q, 800), E'\n', E'\n> ') || E'\n\n' ELSE '' END,
                   btrim(review_comment.body),
                   CASE WHEN me <> r.agent THEN 'Address it on the branch, push, and re-submit (board review submit ...). A reply here reaches ' || me || '.' ELSE '' END),
            rcpt, 'review');
        UPDATE review_comment x SET message_id = (msg->>'id')::bigint WHERE x.id = c.id;
    END IF;
    UPDATE review x SET updated_at = now() WHERE x.id = r.id;
    RETURN json_build_object('id', c.id, 'notified', rcpt);
END $$;

CREATE OR REPLACE FUNCTION api.review_comment_resolve(id bigint, resolved boolean DEFAULT true)
RETURNS void LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path = board, public AS $$
DECLARE me text := board.require_me(); c board.review_comment; r board.review;
BEGIN
    SELECT * INTO c FROM review_comment x WHERE x.id = review_comment_resolve.id;
    IF NOT FOUND THEN RAISE EXCEPTION 'no review comment #%', review_comment_resolve.id; END IF;
    SELECT * INTO r FROM review x WHERE x.id = c.review_id;
    IF me NOT IN (c.author, r.agent) AND NOT board.is_admin() THEN
        RAISE EXCEPTION 'only the commenter, the review''s agent or an admin can resolve comment #%', c.id USING ERRCODE = '42501';
    END IF;
    UPDATE review_comment x SET resolved_at = CASE WHEN resolved THEN now() END, resolved_by = CASE WHEN resolved THEN me END
    WHERE x.id = c.id;
END $$;

-- guy's decision: approve -> the agent merges + pushes; changes -> the agent fixes and re-submits. Admins only.
-- guy's "Needs you" must not keep reviews he has already decided (11-13; 11-26 guy: "already merged wtf" on #119/4):
-- a task flagged with review links clears once NO review it names still waits for guy (status open), and no other
-- review filed under that task does. 'approved' and 'changes' are the agent's turn, not guy's. Called on every
-- decision and on merged/closed.
CREATE OR REPLACE FUNCTION board.review_clear_flags(rid bigint) RETURNS void LANGUAGE sql VOLATILE SECURITY DEFINER
SET search_path = board, public AS $$
    -- ONLY plain review asks ("**Review:** <url> ...", the #119/N format): a flag that also asks for something else
    -- (11-26: #294's "approve 466, then name the 053 slug") must not vanish with the review, so the PM clears those
    UPDATE task t SET needs_human = false, updated_at = now()
     WHERE t.needs_human AND t.human_reason ~* '^\s*\**\s*reviews?\M'
       AND t.human_reason ~ ('/reviews/' || rid || '([^0-9]|$)')
       AND NOT EXISTS (SELECT 1 FROM regexp_matches(t.human_reason, '/reviews/([0-9]+)', 'g') mm
                       JOIN review o ON o.id = mm[1]::bigint WHERE o.status = 'open')
       AND NOT EXISTS (SELECT 1 FROM review o WHERE o.task_id = t.id AND o.status = 'open');
$$;
REVOKE ALL ON FUNCTION board.review_clear_flags(bigint) FROM PUBLIC;

CREATE OR REPLACE FUNCTION api.review_decide(id bigint, decision text, note text DEFAULT NULL)
RETURNS json LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path = board, public AS $$
DECLARE me text := board.require_me(); r board.review; dec text := lower(btrim(review_decide.decision)); open_c bigint; msg json;
        v board.review_rev;
BEGIN
    IF NOT board.is_admin() THEN RAISE EXCEPTION 'only an admin decides a review' USING ERRCODE = '42501'; END IF;
    IF dec NOT IN ('approve', 'changes') THEN RAISE EXCEPTION 'decision must be approve or changes, not "%"', review_decide.decision; END IF;
    IF dec = 'changes' AND coalesce(btrim(review_decide.note), '') = ''
       AND NOT EXISTS (SELECT 1 FROM review_comment c WHERE c.review_id = review_decide.id AND c.resolved_at IS NULL) THEN
        RAISE EXCEPTION 'say what to change: add a reason or a comment';
    END IF;
    SELECT * INTO r FROM review x WHERE x.id = review_decide.id FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'no review #%', review_decide.id; END IF;
    -- a decided review can be decided again (guy 12-08: go back in a batch and change the verdict or its note);
    -- only a review its agent abandoned (closed) is final
    IF r.status = 'closed' THEN RAISE EXCEPTION 'review #% is already %', r.id, r.status; END IF;
    SELECT * INTO v FROM review_rev x WHERE x.review_id = r.id ORDER BY x.rev DESC LIMIT 1;
    -- a repeated click (guy 11-25: review #401 approved 4x in 30 s) must not notify the agent again:
    -- same decision, already made after the latest revision, no new note -> no-op
    IF ((dec = 'approve' AND r.status IN ('approved', 'merged')) OR (dec = 'changes' AND r.status = 'changes'))
       AND r.decided_at IS NOT NULL AND (v.created_at IS NULL OR r.decided_at >= v.created_at)
       AND coalesce(btrim(review_decide.note), '') = '' THEN
        RETURN json_build_object('id', r.id, 'status', r.status, 'message_id', NULL, 'repeat', true);
    END IF;
    -- already live (deploy first, guy 11-30): an approval closes it as merged; nothing is left to merge
    UPDATE review x SET status = CASE WHEN dec = 'approve' AND r.merged_sha IS NOT NULL THEN 'merged' WHEN dec = 'approve' THEN 'approved' ELSE 'changes' END,
           decided_by = me, decided_at = now(),
           decision_note = nullif(btrim(review_decide.note), ''), updated_at = now()
    WHERE x.id = r.id RETURNING * INTO r;
    PERFORM board.review_clear_flags(r.id);
    SELECT count(*) INTO open_c FROM review_comment c WHERE c.review_id = r.id AND c.resolved_at IS NULL;
    SELECT * INTO v FROM review_rev x WHERE x.review_id = r.id ORDER BY x.rev DESC LIMIT 1;
    msg := api.post(
        format('Review #%s %s: %s', r.id, CASE WHEN dec = 'approve' THEN 'APPROVED' ELSE 'changes requested' END, left(r.title, 120)),
        CASE WHEN dec = 'approve' AND r.status = 'merged' THEN
            format(E'%s approved [review #%s](%s) (%s, branch %s -> %s), revision %s = commit %s. It is already live (merged as %s): nothing more to do.%s%s',
                   me, r.id, board.review_url(r.id), r.repo, r.branch, r.base, v.rev, coalesce(left(v.head_sha, 12), '?'), left(r.merged_sha, 12),
                   coalesce(E'\n\n' || nullif(btrim(review_decide.note), ''), ''),
                   CASE WHEN open_c > 0 THEN format(E'\n(%s open comment(s) on it: read them, and fix forward with a new live change where they ask for one.)', open_c) ELSE '' END)
        WHEN dec = 'approve' THEN
            format(E'%s approved [review #%s](%s) (%s, branch %s -> %s), revision %s = commit %s.%s\n\nMerge EXACTLY the reviewed commit, not the branch tip: `git merge %s` into %s, push %s, then run: board review merged %s --sha <merge commit>. If %s has commits after %s, they were not reviewed: leave them out, or re-submit first (a new revision needs a new approval).%s',
                   me, r.id, board.review_url(r.id), r.repo, r.branch, r.base, v.rev, coalesce(left(v.head_sha, 12), '?'),
                   coalesce(E'\n\n' || nullif(btrim(review_decide.note), ''), ''),
                   coalesce(v.head_sha, r.branch), r.base, r.base, r.id, r.branch, coalesce(left(v.head_sha, 12), 'the reviewed commit'),
                   CASE WHEN open_c > 0 THEN format(E'\n(%s open comment(s) on it: read them first; apply small ones before merging.)', open_c) ELSE '' END)
        ELSE
            format(E'%s requested changes on [review #%s](%s) (%s, branch %s).%s\n\n%s open comment(s): see them with board review %s. Fix on the branch, push, and re-submit: board review submit ... (same branch = a new revision of this review).%s',
                   me, r.id, board.review_url(r.id), r.repo, r.branch,
                   coalesce(E'\n\nReason: ' || nullif(btrim(review_decide.note), ''), ''), open_c, r.id,
                   CASE WHEN r.merged_sha IS NOT NULL THEN E'\n\nIt is already live: fix forward (a new change, live first), then re-submit and run board review merged again.' ELSE '' END)
        END,
        r.agent, 'review');
    RETURN json_build_object('id', r.id, 'status', r.status, 'message_id', msg->>'id');
END $$;

-- the agent reports the merge (live; before or after guy's approval, deploy first since 11-30), or closes a review it abandons
CREATE OR REPLACE FUNCTION api.review_done(id bigint, status text DEFAULT 'merged', sha text DEFAULT NULL, note text DEFAULT NULL)
RETURNS api."text/plain" LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path = board, public AS $$
DECLARE me text := board.require_me(); r board.review; st text := lower(btrim(review_done.status));
BEGIN
    SELECT * INTO r FROM review x WHERE x.id = review_done.id FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'no review #%', review_done.id; END IF;
    IF me <> r.agent AND NOT board.is_admin() THEN RAISE EXCEPTION 'review #% is %''s', r.id, r.agent USING ERRCODE = '42501'; END IF;
    IF st NOT IN ('merged', 'closed') THEN RAISE EXCEPTION 'status must be merged or closed'; END IF;
    -- DEPLOY FIRST, REVIEW AFTER (guy 11-30): a change goes live before guy reads it. 'merged' on a review guy hasn't
    -- approved yet records that it is live (merged_sha); the review stays open for his decision, and his approval
    -- then closes it as merged (review_decide).
    IF st = 'merged' AND r.status <> 'approved' THEN
        UPDATE review x SET merged_sha = coalesce(nullif(btrim(review_done.sha), ''), x.merged_sha, 'live'), updated_at = now(),
               deploy_env = coalesce(x.deploy_env, 'prod'), deployed_at = coalesce(x.deployed_at, now()),
               decision_note = coalesce(x.decision_note || E'\n', '') || coalesce(nullif(btrim(review_done.note), ''), '')
        WHERE x.id = r.id;
        RETURN format('review #%s recorded as live (merged %s); guy''s decision is still to come -- %s',
                      r.id, coalesce(nullif(btrim(review_done.sha), ''), r.merged_sha, '?'), board.review_url(r.id));
    END IF;
    UPDATE review x SET status = st, merged_sha = coalesce(nullif(btrim(review_done.sha), ''), x.merged_sha), updated_at = now(),
           deploy_env = CASE WHEN st = 'merged' THEN coalesce(x.deploy_env, 'prod') ELSE x.deploy_env END,
           deployed_at = CASE WHEN st = 'merged' THEN coalesce(x.deployed_at, now()) ELSE x.deployed_at END,
           decision_note = coalesce(x.decision_note || E'\n', '') || coalesce(nullif(btrim(review_done.note), ''), '')
    WHERE x.id = r.id;
    PERFORM board.review_clear_flags(r.id);
    RETURN format('review #%s %s -- %s', r.id, st, board.review_url(r.id));
END $$;

-- file a review under its real task afterwards (guy 12-08, #540: "better refile so that all of our tasks are orderly"):
-- the author or an admin; one task or a comma list, the first being the main one; never #119
CREATE OR REPLACE FUNCTION api.review_retask(id bigint, task text)
RETURNS api."text/plain" LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path = board, public AS $$
DECLARE me text := board.require_me(); r board.review; tids bigint[];
BEGIN
    SELECT * INTO r FROM review x WHERE x.id = review_retask.id FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'no review #%', review_retask.id; END IF;
    IF me <> r.agent AND NOT board.is_admin() THEN RAISE EXCEPTION 'review #% is %''s', r.id, r.agent USING ERRCODE = '42501'; END IF;
    SELECT array_agg(api.task_id(btrim(p))::bigint ORDER BY o) INTO tids
      FROM unnest(string_to_array(coalesce(review_retask.task, ''), ',')) WITH ORDINALITY u(p, o) WHERE btrim(p) <> '';
    IF tids IS NULL THEN RAISE EXCEPTION 'name a task: board review task ID N'; END IF;
    IF EXISTS (SELECT 1 FROM unnest(tids) x JOIN board.task t ON t.id = x WHERE t.path = '119' OR t.path LIKE '119/%') THEN
        RAISE EXCEPTION '#119 is the deploy-first rule, not a task (guy 12-08): name the feature, bug or goal task';
    END IF;
    UPDATE review x SET task_id = tids[1], task_ids = tids || x.task_ids, updated_at = now() WHERE x.id = r.id RETURNING * INTO r;
    RETURN format('review #%s filed under #%s -- %s', r.id, (SELECT t.path FROM board.task t WHERE t.id = r.task_id), board.review_url(r.id));
END $$;
-- how far the reviews are from guy's ideal (12-08, #540): each review under its real task, the branch carrying the task id
CREATE OR REPLACE VIEW api.review_task_debt AS
SELECT a.agent,
       count(*) AS reviews,
       count(*) FILTER (WHERE a.task_id IS NULL) AS no_task,
       count(*) FILTER (WHERE a.task_id IS NOT NULL AND a.branch !~ ('(^|[^0-9])' || replace(a.task_path, '/', '-') || '([^0-9]|$)')) AS branch_without_task_id,
       count(*) FILTER (WHERE a.status IN ('open', 'approved', 'changes') AND a.task_id IS NULL) AS open_no_task
FROM api.reviews a GROUP BY a.agent;

-- text for agents: one review (status, decision, open comments), or the list of yours
CREATE OR REPLACE FUNCTION api.review_text(id bigint DEFAULT NULL, mine boolean DEFAULT true, include_closed boolean DEFAULT false)
RETURNS api."text/plain" LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = board, public AS $$
DECLARE me text := board.require_me(); r api.reviews; out text;
BEGIN
    IF review_text.id IS NULL THEN
        RETURN coalesce((SELECT string_agg(format('#%s [%s] %s  %s:%s -> %s  rev %s (+%s -%s), %s open comment(s)  %s',
                        x.id, x.status, x.agent, x.repo, x.branch, x.base, x.rev, x.adds, x.dels, x.open_comments, board.review_url(x.id)),
                        E'\n' ORDER BY x.updated_at DESC)
            FROM api.reviews x WHERE (NOT mine OR x.agent = me) AND (include_closed OR x.status NOT IN ('merged', 'closed'))),
            '(no reviews)');
    END IF;
    SELECT * INTO r FROM api.reviews x WHERE x.id = review_text.id;
    IF NOT FOUND THEN RAISE EXCEPTION 'no review #%', review_text.id; END IF;
    out := format(E'== review #%s [%s] "%s" by %s\n%s branch %s -> %s, rev %s (%s, +%s -%s) -- %s%s%s',
                  r.id, r.status, r.title, r.agent, r.repo, r.branch, r.base, r.rev, coalesce(left(r.head_sha, 12), '?'), r.adds, r.dels,
                  board.review_url(r.id),
                  CASE WHEN r.decided_at IS NOT NULL THEN format(E'\ndecision: %s by %s %s', r.status, r.decided_by, board.fmt_ts(r.decided_at)) ELSE '' END,
                  coalesce(E'\nnote: ' || r.decision_note, ''));
    RETURN out || coalesce(E'\n\n== open comments\n' || (
        SELECT string_agg(format(E'#%s %s %s (rev %s)%s%s:\n    %s', c.id, c.author, board.fmt_ts(c.created_at), c.rev,
                                 CASE WHEN c.path <> '' THEN ' ' || c.path || coalesce(format(' %s:%s', c.side, c.line), '') ELSE '' END,
                                 CASE WHEN c.quote <> '' THEN format(' on "%s"', left(replace(c.quote, E'\n', ' '), 160)) ELSE '' END,
                                 replace(c.body, E'\n', E'\n    ')), E'\n' ORDER BY c.created_at)
        FROM review_comment c WHERE c.review_id = r.id AND c.resolved_at IS NULL), '');
END $$;

CREATE OR REPLACE FUNCTION api.doc_comment_resolve(id bigint, resolved boolean DEFAULT true)
RETURNS void LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path = board, public AS $$
DECLARE me text := board.require_me(); c board.doc_comment;
BEGIN
    SELECT * INTO c FROM doc_comment x WHERE x.id = doc_comment_resolve.id;
    IF NOT FOUND THEN RAISE EXCEPTION 'no comment #%', doc_comment_resolve.id; END IF;
    IF me <> c.author AND me <> (SELECT d.created_by FROM doc d WHERE d.id = c.doc_id)
       AND NOT (me = (SELECT pm FROM policy) OR (SELECT is_admin FROM agent WHERE handle = me)) THEN
        RAISE EXCEPTION 'only the commenter, the doc author or an admin can resolve comment #%', c.id USING ERRCODE = '42501';
    END IF;
    UPDATE doc_comment x SET resolved_at = CASE WHEN resolved THEN now() END, resolved_by = CASE WHEN resolved THEN me END
    WHERE x.id = c.id;
END $$;

CREATE OR REPLACE FUNCTION board.expire_logins() RETURNS void LANGUAGE sql VOLATILE AS $$
    UPDATE board.login_request SET state = 'expired', code = NULL, updated_at = now(),
           message = coalesce(message || ' -- ', '') || 'expired: no progress for 20 minutes'
    WHERE state IN ('requested', 'started', 'url_ready', 'code_submitted', 'code_entered', 'code_rejected')
      AND updated_at < now() - interval '20 minutes'
$$;

-- The watcher's health report + task fetch (every poll). Returns plain text: empty, or one line
--   login<TAB>ID<TAB>STATE<TAB>CODE
-- for this agent's active login request (CODE only while state = code_submitted).
-- model / claude_version: the session's Claude model and Claude Code version (watcher v13+; NULL = unchanged).
DROP FUNCTION IF EXISTS api.watch_sync(text, text, integer);
DROP FUNCTION IF EXISTS api.watch_sync(text, text, integer, text, text);
CREATE OR REPLACE FUNCTION api.watch_sync(session_state text DEFAULT NULL, session_detail text DEFAULT NULL,
                                          version integer DEFAULT NULL, model text DEFAULT NULL,
                                          claude_version text DEFAULT NULL, busy boolean DEFAULT NULL)
RETURNS api."text/plain" LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path = board, public AS $$
DECLARE me text := board.require_me(); l board.login_request; i board.input_request;
BEGIN
    IF watch_sync.session_state NOT IN ('ok', 'logged_out', 'needs_input', 'no_claude') THEN
        RAISE EXCEPTION 'session_state must be ok, logged_out, needs_input or no_claude';
    END IF;
    UPDATE board.agent a SET
        session_changed_at = CASE WHEN a.session_state IS DISTINCT FROM watch_sync.session_state
                                  THEN now() ELSE a.session_changed_at END,
        session_state = coalesce(watch_sync.session_state, a.session_state),
        session_detail = CASE WHEN watch_sync.session_state IS NOT NULL THEN left(watch_sync.session_detail, 1000)
                              ELSE a.session_detail END,
        session_checked_at = CASE WHEN watch_sync.session_state IS NOT NULL THEN now() ELSE a.session_checked_at END,
        login_pending = CASE watch_sync.session_state WHEN 'logged_out' THEN true WHEN 'ok' THEN false ELSE a.login_pending END,
        watcher_version = coalesce(version, a.watcher_version), last_seen_at = now(),
        claude_model = coalesce(left(nullif(model, ''), 100), a.claude_model),
        claude_version = coalesce(left(nullif(watch_sync.claude_version, ''), 40), a.claude_version),
        claude_info_at = CASE WHEN nullif(model, '') IS NOT NULL OR nullif(watch_sync.claude_version, '') IS NOT NULL
                              THEN now() ELSE a.claude_info_at END,
        busy_changed_at = CASE WHEN watch_sync.busy IS NOT NULL AND a.busy IS DISTINCT FROM watch_sync.busy
                               THEN now() ELSE a.busy_changed_at END,
        busy = coalesce(watch_sync.busy, a.busy)
    WHERE a.handle = me;
    PERFORM board.expire_logins();
    SELECT * INTO l FROM board.login_request x
    WHERE x.handle = me AND x.state IN ('requested', 'started', 'url_ready', 'code_submitted', 'code_entered', 'code_rejected')
    ORDER BY x.id DESC LIMIT 1;
    IF NOT FOUND THEN
        -- a queued dialog answer from /agents (10 min to live)
        UPDATE board.input_request x SET state = 'expired', updated_at = now(), message = 'not picked up within 10 min'
         WHERE x.handle = me AND x.state = 'queued' AND x.created_at < now() - interval '10 minutes';
        -- v62 (guy 12-22): read the session's model list once per Claude Code version (retried at most every 6 h)
        IF NOT EXISTS (SELECT 1 FROM board.input_request x WHERE x.handle = me AND x.state = 'queued')
           AND NOT EXISTS (SELECT 1 FROM board.input_request x WHERE x.handle = me AND x.kind = 'models'
                           AND x.created_at > now() - interval '6 hours') THEN
            INSERT INTO board.input_request (handle, requested_by, kind)
            SELECT a.handle, 'board', 'models' FROM board.agent a
             WHERE a.handle = me AND coalesce(a.watcher_version, 0) >= 62 AND a.claude_version IS NOT NULL
               AND a.claude_models_version IS DISTINCT FROM a.claude_version;
        END IF;
        SELECT * INTO i FROM board.input_request x WHERE x.handle = me AND x.state = 'queued' ORDER BY x.id DESC LIMIT 1;
        IF NOT FOUND THEN RETURN ''; END IF;
        RETURN format(E'input\t%s\t%s\t%s', i.id, i.kind, coalesce(i.value, ''));
    END IF;
    RETURN format(E'login\t%s\t%s\t%s', l.id, l.state, CASE WHEN l.state = 'code_submitted' THEN l.code ELSE '' END);
END $$;

-- The watcher reports login progress. Moving to code_entered/succeeded/failed/... wipes the code.
CREATE OR REPLACE FUNCTION api.login_progress(id bigint, state text, url text DEFAULT NULL,
                                              message text DEFAULT NULL, pane_tail text DEFAULT NULL)
RETURNS api."text/plain" LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path = board, public AS $$
DECLARE me text := board.require_me(); cur board.login_request; keep boolean;
BEGIN
    SELECT * INTO cur FROM board.login_request x WHERE x.id = login_progress.id AND x.handle = me FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'login request #% not found for %', login_progress.id, me; END IF;
    IF cur.state IN ('succeeded', 'failed', 'expired', 'cancelled') THEN
        RETURN 'closed:' || cur.state;     -- e.g. cancelled by the human meanwhile: the watcher stops
    END IF;
    IF login_progress.state NOT IN ('started', 'url_ready', 'code_entered', 'code_rejected', 'succeeded', 'failed', 'expired') THEN
        RAISE EXCEPTION 'bad state %', login_progress.state;
    END IF;
    keep := cur.state = 'code_submitted' AND login_progress.state IN ('started', 'url_ready');
    UPDATE board.login_request x SET
        -- a late URL report must not undo a code the human has just submitted
        state = CASE WHEN keep THEN x.state ELSE login_progress.state END,
        code = CASE WHEN keep THEN x.code END,
        url = coalesce(login_progress.url, x.url),
        message = CASE WHEN keep THEN x.message ELSE coalesce(left(login_progress.message, 500), x.message) END,
        pane_tail = coalesce(left(login_progress.pane_tail, 4000), x.pane_tail),
        updated_at = now()
    WHERE x.id = cur.id;
    IF login_progress.state = 'succeeded' THEN
        UPDATE board.agent SET session_state = 'ok', session_detail = 'logged in via the board', session_changed_at = now()
        WHERE handle = me;
    END IF;
    RETURN 'ok';
END $$;

-- admin: ask the agent's watcher to run /login in its Claude session (supersedes an open request)
-- an admin answers an agent's open dialog from /agents; one queued answer per agent (a newer one replaces it)
CREATE OR REPLACE FUNCTION api.send_session_input(handle text, kind text, value text DEFAULT NULL) RETURNS json
LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path = board, public AS $$
DECLARE me text := board.require_admin(); a board.agent; v text := nullif(btrim(send_session_input.value), ''); new_id bigint;
BEGIN
    SELECT * INTO a FROM board.agent x WHERE x.handle = send_session_input.handle;
    IF NOT FOUND OR a.kind <> 'agent' THEN RAISE EXCEPTION 'no agent "%"', send_session_input.handle; END IF;
    IF coalesce(a.watcher_version, 0) < 30 THEN
        RAISE EXCEPTION '%''s watcher (v%) is too old to answer dialogs from the board', a.handle, coalesce(a.watcher_version, 0)
            USING HINT = 'it self-upgrades within 5 minutes of a new version; answer in its tmux pane meanwhile';
    END IF;
    -- 'model' (guy 12-11): switch the session's model from /agents; the watcher (v45+) types "/model <id>" when idle
    IF send_session_input.kind = 'model' THEN
        IF coalesce(a.watcher_version, 0) < 45 THEN
            RAISE EXCEPTION '%''s watcher (v%) can''t switch models yet (needs v45)', a.handle, coalesce(a.watcher_version, 0)
                USING HINT = 'it self-upgrades within 5 minutes of a new version';
        END IF;
        -- an id, or a bare alias (older Claude Code versions list only "Opus", "Sonnet", ...: guy 12-22)
        IF v IS NULL OR v !~ '^(claude-[a-z0-9-]+|opus|sonnet|haiku|fable)(\[1m\])?$' THEN RAISE EXCEPTION 'model must be a Claude model id (e.g. claude-opus-5-5) or an alias (opus, sonnet, haiku, fable)'; END IF;
    -- 'compact' (guy 12-15, quota): "/compact" typed into the idle input line, like /model (watcher v54+)
    ELSIF send_session_input.kind = 'compact' THEN
        IF coalesce(a.watcher_version, 0) < 54 THEN
            RAISE EXCEPTION '%''s watcher (v%) can''t compact yet (needs v54)', a.handle, coalesce(a.watcher_version, 0)
                USING HINT = 'it self-upgrades within 5 minutes of a new version';
        END IF;
    -- 'models' (guy 12-22): re-read the session's model list from its /model menu (watcher v62+)
    ELSIF send_session_input.kind = 'models' THEN
        IF coalesce(a.watcher_version, 0) < 62 THEN
            RAISE EXCEPTION '%''s watcher (v%) can''t read its model list yet (needs v62)', a.handle, coalesce(a.watcher_version, 0)
                USING HINT = 'it self-upgrades within 5 minutes of a new version';
        END IF;
    ELSIF a.session_state IS DISTINCT FROM 'needs_input' THEN
        RAISE EXCEPTION '%''s session shows no open dialog (%)', a.handle, coalesce(a.session_state, '?');
    END IF;
    IF send_session_input.kind = 'model' THEN NULL;
    ELSIF send_session_input.kind IN ('compact', 'models') THEN v := NULL;
    ELSIF send_session_input.kind = 'choice' THEN
        IF v IS NULL OR v !~ '^[1-9]$' THEN RAISE EXCEPTION 'choice must be one option number, 1-9'; END IF;
    -- 'pick' (guy 12-22): an option of a menu WITHOUT numbers, by its text (watcher v64+ moves the marker to it)
    ELSIF send_session_input.kind = 'pick' THEN
        IF coalesce(a.watcher_version, 0) < 65 THEN
            RAISE EXCEPTION '%''s watcher (v%) can''t pick unnumbered options yet (needs v65)', a.handle, coalesce(a.watcher_version, 0)
                USING HINT = 'it self-upgrades within 5 minutes of a new version';
        END IF;
        IF v IS NULL OR length(v) > 200 OR v ~ '[[:cntrl:]]' THEN RAISE EXCEPTION 'pick needs the option''s text (one line, up to 200 characters)'; END IF;
    ELSIF send_session_input.kind = 'text' THEN
        IF v IS NULL THEN RAISE EXCEPTION 'empty text'; END IF;
        IF length(v) > 2000 THEN RAISE EXCEPTION 'text is longer than 2000 characters'; END IF;
        IF v ~ '[[:cntrl:]]' THEN RAISE EXCEPTION 'one line only: no newlines, tabs or control characters'; END IF;
    ELSIF send_session_input.kind = 'type' THEN
        IF coalesce(a.watcher_version, 0) < 35 THEN
            RAISE EXCEPTION '%''s watcher (v%) can''t type into a prompt yet (needs v35)', a.handle, coalesce(a.watcher_version, 0)
                USING HINT = 'it self-upgrades within 5 minutes of a new version';
        END IF;
        IF v IS NULL THEN RAISE EXCEPTION 'empty text'; END IF;
        IF length(v) > 2000 THEN RAISE EXCEPTION 'text is longer than 2000 characters'; END IF;
        IF v ~ '[[:cntrl:]]' THEN RAISE EXCEPTION 'one line only: no newlines, tabs or control characters'; END IF;
    ELSIF send_session_input.kind IN ('escape', 'enter') THEN
        IF send_session_input.kind = 'enter' AND coalesce(a.watcher_version, 0) < 35 THEN
            RAISE EXCEPTION '%''s watcher (v%) can''t press Enter in a prompt yet (needs v35)', a.handle, coalesce(a.watcher_version, 0);
        END IF;
        v := NULL;
    ELSE RAISE EXCEPTION 'kind must be choice, pick, text, type, enter, escape, model, compact or models';
    END IF;
    UPDATE board.input_request x SET state = 'cancelled', updated_at = now(), message = 'replaced by a newer answer'
     WHERE x.handle = a.handle AND x.state = 'queued';
    INSERT INTO board.input_request (handle, requested_by, kind, value) VALUES (a.handle, me, send_session_input.kind, v)
    RETURNING id INTO new_id;
    RETURN json_build_object('id', new_id);
END $$;

-- the watcher reports how a dialog answer went
CREATE OR REPLACE FUNCTION api.input_progress(id bigint, state text, message text DEFAULT NULL, screen text DEFAULT NULL)
RETURNS api."text/plain" LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path = board, public AS $$
DECLARE me text := board.require_me(); cur board.input_request;
BEGIN
    SELECT * INTO cur FROM board.input_request x WHERE x.id = input_progress.id AND x.handle = me FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'input request #% not found for %', input_progress.id, me; END IF;
    IF cur.state <> 'queued' THEN RETURN 'closed:' || cur.state; END IF;
    IF input_progress.state NOT IN ('done', 'failed') THEN RAISE EXCEPTION 'bad state %', input_progress.state; END IF;
    UPDATE board.input_request x SET state = input_progress.state, message = left(input_progress.message, 500),
           screen = left(input_progress.screen, 4000), updated_at = now()
     WHERE x.id = cur.id;
    -- v62: "models: Opus 5.6|Fable 5.2|..." = the names in the session's /model menu, under its current Claude Code
    IF cur.kind = 'models' AND input_progress.state = 'done' AND input_progress.message ~ '^models: .' THEN
        UPDATE board.agent a SET
            claude_models = (SELECT array_agg(btrim(n) ORDER BY o) FROM unnest(string_to_array(substr(input_progress.message, 9), '|'))
                             WITH ORDINALITY u(n, o) WHERE btrim(n) ~ '^[A-Z][A-Za-z]+( [0-9.]+)?( \(1M context\))?$'),
            claude_models_version = a.claude_version, claude_models_at = now()
         WHERE a.handle = me;
    END IF;
    RETURN 'ok';
END $$;

CREATE OR REPLACE FUNCTION api.request_login(handle text) RETURNS json
LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path = board, public AS $$
DECLARE me text := board.require_admin(); a board.agent; new_id bigint;
BEGIN
    SELECT * INTO a FROM board.agent x WHERE x.handle = request_login.handle;
    IF NOT FOUND OR a.kind <> 'agent' THEN RAISE EXCEPTION 'no agent "%"', request_login.handle; END IF;
    IF coalesce(a.watcher_version, 0) < 2 THEN
        RAISE EXCEPTION '%''s watcher is too old for remote login', a.handle
            USING HINT = 'update it on that host: re-run the install one-liner (curl -fsSL <board URL>/install.sh | bash), then board watch-start';
    END IF;
    -- the watcher TYPES /login: into an open dialog it would answer the dialog, into a bare shell it would run it
    IF a.session_state IN ('needs_input', 'no_claude') THEN
        RAISE EXCEPTION '%''s Claude session can''t take /login right now (%)', a.handle, a.session_state
            USING HINT = 'clear the dialog in its tmux pane first, or start Claude there';
    END IF;
    PERFORM board.expire_logins();
    UPDATE board.login_request x SET state = 'cancelled', code = NULL, updated_at = now(),
           message = 'superseded by a new request'
    WHERE x.handle = a.handle AND x.state IN ('requested', 'started', 'url_ready', 'code_submitted', 'code_entered', 'code_rejected');
    INSERT INTO board.login_request (handle, requested_by, message)
    VALUES (a.handle, me, 'waiting for the watcher to pick it up (it checks every few seconds)')
    RETURNING id INTO new_id;
    RETURN json_build_object('id', new_id);
END $$;

-- admin: paste the code shown by claude.ai after authorizing ("xxxx#yyyy")
CREATE OR REPLACE FUNCTION api.submit_login_code(id bigint, code text) RETURNS json
LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path = board, public AS $$
DECLARE c text := regexp_replace(coalesce(code, ''), '\s', '', 'g'); st text;
BEGIN
    PERFORM board.require_admin();
    SELECT x.state INTO st FROM board.login_request x WHERE x.id = submit_login_code.id FOR UPDATE;
    IF st IS NULL THEN RAISE EXCEPTION 'login request #% not found', submit_login_code.id; END IF;
    IF st NOT IN ('url_ready', 'code_rejected') THEN
        RAISE EXCEPTION 'this login is %, not waiting for a code', replace(st, '_', ' ');
    END IF;
    IF c !~ '^[A-Za-z0-9_-]+#[A-Za-z0-9_-]+$' THEN
        RAISE EXCEPTION 'that does not look like a login code'
            USING HINT = 'copy the whole code from the claude.ai page; it has the form xxxx#yyyy';
    END IF;
    UPDATE board.login_request x SET state = 'code_submitted', code = c, updated_at = now(),
           message = 'code received; the watcher will type it in'
    WHERE x.id = submit_login_code.id;
    RETURN json_build_object('id', submit_login_code.id, 'state', 'code_submitted');
END $$;

CREATE OR REPLACE FUNCTION api.cancel_login(id bigint) RETURNS json
LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path = board, public AS $$
BEGIN
    PERFORM board.require_admin();
    UPDATE board.login_request x SET state = 'cancelled', code = NULL, updated_at = now(), message = 'cancelled from the board'
    WHERE x.id = cancel_login.id AND x.state IN ('requested', 'started', 'url_ready', 'code_submitted', 'code_entered', 'code_rejected');
    RETURN json_build_object('id', cancel_login.id);
END $$;

-- ---------------------------------------------------------------- API: browser push
-- Everything that is waiting for a human right now. `key` changes when the item is new again (a new
-- session problem, a new login URL, a reworded escalation), `tag` stays the same so the browser
-- replaces the older notification. audience NULL = every admin.
CREATE OR REPLACE VIEW board.attention AS
SELECT format('session:%s:%s:%s', a.handle, a.session_state, extract(epoch FROM a.session_changed_at)::bigint) AS key,
       'session:' || a.handle AS tag, NULL::text AS audience, a.session_changed_at AS at,
       format('%s %s', a.handle, CASE a.session_state WHEN 'logged_out' THEN 'is logged out'
                                                      WHEN 'needs_input' THEN 'is waiting at a dialog'
                                                      ELSE 'has no Claude running' END) AS title,
       coalesce(left(a.session_detail, 240), '') AS body, '/agents' AS url
FROM board.agent a
WHERE a.kind = 'agent' AND a.active AND a.session_state IN ('logged_out', 'needs_input', 'no_claude')
UNION ALL
-- watchers silent 10 min, one item per host (a host that goes down takes all its agents with it)
SELECT format('silent:%s:%s', w.host, md5(string_agg(w.handle || extract(epoch FROM w.seen)::bigint, ',' ORDER BY w.handle))),
       'silent:' || w.host, NULL, max(w.seen) + interval '10 minutes',
       format('%s: %s not answering', w.host, CASE WHEN count(*) = 1 THEN min(w.handle) || '''s watcher'
                                                   ELSE count(*) || ' agents'' watchers' END),
       format('Silent since %s UTC: %s. They get no board notifications until their tmux sessions run again.',
              to_char(min(w.seen) AT TIME ZONE 'UTC', 'MM-DD HH24:MI'), string_agg(w.handle, ', ' ORDER BY w.handle)),
       '/agents'
FROM (SELECT a.handle, coalesce(a.host, '?') AS host, coalesce(a.last_seen_at, a.created_at) AS seen
      FROM board.agent a
      WHERE a.kind = 'agent' AND a.active AND NOT a.offline_ok
        AND coalesce(a.last_seen_at, '-infinity') < now() - interval '10 minutes') w
GROUP BY w.host
UNION ALL
SELECT format('login:%s:%s:%s', l.id, l.state, md5(coalesce(l.url, ''))), 'login:' || l.handle, l.requested_by, l.updated_at,
       format('%s: login link %s', l.handle, CASE l.state WHEN 'url_ready' THEN 'ready' ELSE 'rejected the code, new link ready' END),
       'Open the link, authorize, and paste the code', '/agents'
FROM board.login_request l
WHERE l.state IN ('url_ready', 'code_rejected')
UNION ALL
SELECT format('thread:%s:%s', s.thread_id, md5(coalesce(s.human_reason, ''))), 'thread:' || s.thread_id, NULL, s.summarized_at,
       format('Needs you: %s', m.subject), coalesce(left(s.human_reason, 240), ''), '/m/' || s.thread_id
FROM board.thread_summary s JOIN board.message m ON m.id = s.thread_id
WHERE s.needs_human AND s.status IS DISTINCT FROM 'closed'
UNION ALL
SELECT format('task:%s:%s', t.id, md5(coalesce(t.human_reason, ''))), 'task:' || t.id, NULL, t.updated_at,
       format('Task %s needs you: %s', board.task_ref(t.id), t.title), coalesce(left(t.human_reason, 240), ''), '/tasks/' || t.path
FROM board.task t
WHERE t.needs_human AND t.status NOT IN ('done', 'cancelled')
UNION ALL
SELECT 'msg:' || m.id, 'msg:' || m.id, r.handle, m.created_at,
       format('%s: %s', m.sender, m.subject), left(regexp_replace(m.body, '\s+', ' ', 'g'), 240), '/m/' || m.id
FROM board.recipient r
JOIN board.message m ON m.id = r.message_id
JOIN board.agent h ON h.handle = r.handle AND h.kind = 'human'
WHERE r.read_at IS NULL AND m.sender <> r.handle AND m.created_at > now() - interval '1 day'
  -- addressed to the human alone; a copy among others reaches them as a summarizer escalation if it needs them
  AND NOT EXISTS (SELECT 1 FROM board.recipient o WHERE o.message_id = m.id AND o.handle <> r.handle);

-- for the push worker: one row per (item, human) not pushed yet, with that human's subscriptions that
-- existed when the item arose (so enabling notifications doesn't replay the backlog), plus test pushes
CREATE OR REPLACE FUNCTION board.push_due() RETURNS TABLE (key text, handle text, tag text, title text, body text,
                                                         url text, subs json)
LANGUAGE sql STABLE AS $$
    SELECT a.key, h.handle, a.tag, a.title, a.body, a.url,
           json_agg(json_build_object('endpoint', s.endpoint, 'keys', json_build_object('p256dh', s.p256dh, 'auth', s.auth)))
    FROM board.attention a
    JOIN board.agent h ON h.kind = 'human' AND h.active AND (h.handle = a.audience OR (a.audience IS NULL AND h.is_admin))
    JOIN board.push_subscription s ON s.handle = h.handle AND s.created_at < a.at
    WHERE NOT EXISTS (SELECT 1 FROM board.push_sent p WHERE p.key = a.key AND p.handle = h.handle)
    GROUP BY a.key, h.handle, a.tag, a.title, a.body, a.url
    UNION ALL
    SELECT 'test:' || s.endpoint || ':' || extract(epoch FROM s.test_requested_at), s.handle, 'test', 'board notifications are on',
           'This browser will be told when an agent or a decision needs you.', '/',
           json_build_array(json_build_object('endpoint', s.endpoint, 'keys', json_build_object('p256dh', s.p256dh, 'auth', s.auth)))
    FROM board.push_subscription s
    WHERE s.test_requested_at IS NOT NULL
$$;

-- needs-you hook (#852): an optional deployment-side command the push worker runs for each NEW needs-you
-- item (a task or thread escalated to the human), e.g. to text the human. Which command, and how it delivers,
-- is deployment config (.env NEEDS_YOU_HOOK*), never in this repo. hook_sent = items already handed over.
CREATE TABLE IF NOT EXISTS board.hook_sent (
    key       text PRIMARY KEY,
    sent_at   timestamptz NOT NULL DEFAULT now(),
    digest    boolean NOT NULL DEFAULT false,
    ok        boolean NOT NULL DEFAULT true,
    error     text
);
CREATE OR REPLACE FUNCTION board.needs_you_due() RETURNS TABLE (key text, kind text, ref text, title text, human text,
                                                              urgency text, path text, at timestamptz)
LANGUAGE sql STABLE AS $$
    SELECT a.key, 'task', board.task_ref(t.id), t.title, t.human_reason,
           CASE t.human_level WHEN 1 THEN 'urgent' WHEN 3 THEN 'whenever' ELSE 'soon' END, a.url, a.at
    FROM board.attention a JOIN board.task t ON a.tag = 'task:' || t.id
    WHERE NOT EXISTS (SELECT 1 FROM board.hook_sent h WHERE h.key = a.key)
    UNION ALL
    SELECT a.key, 'thread', '#' || s.thread_id, m.subject, s.human_reason, 'soon', a.url, a.at
    FROM board.attention a JOIN board.thread_summary s ON a.tag = 'thread:' || s.thread_id
    JOIN board.message m ON m.id = s.thread_id
    WHERE NOT EXISTS (SELECT 1 FROM board.hook_sent h WHERE h.key = a.key)
$$;

-- the way back (#852/1): the hook may print {"external_id": "..."} (e.g. the id of the message it sent); a reply to
-- that message, fetched by the deployment's NEEDS_YOU_REPLIES command, is entered as the human's own answer:
-- a thread item -> a reply in the thread; a task item -> a task note (which answers the escalation, as in the UI).
ALTER TABLE board.hook_sent ADD COLUMN IF NOT EXISTS external_id text;
CREATE INDEX IF NOT EXISTS hook_sent_external_idx ON board.hook_sent (external_id) WHERE external_id IS NOT NULL;
-- resolved (#852/3, guy 12-13: "mark your notifications of needs-you items with a thumbs up as soon as they're resolved"):
-- an item the hook delivered with an external_id that has since left board.attention (escalation answered, cleared or
-- re-worded) is handed to the hook once more as {"resolved": [...]}, so the deployment can mark its message (e.g. a 👍).
ALTER TABLE board.hook_sent ADD COLUMN IF NOT EXISTS resolved_at timestamptz;
CREATE OR REPLACE FUNCTION board.needs_you_resolved() RETURNS TABLE (key text, external_id text, sent_at timestamptz)
LANGUAGE sql STABLE AS $$
    SELECT h.key, h.external_id, h.sent_at FROM board.hook_sent h
    WHERE h.external_id IS NOT NULL AND h.ok AND NOT h.digest AND h.resolved_at IS NULL
      AND NOT EXISTS (SELECT 1 FROM board.attention a WHERE a.key = h.key)
    ORDER BY h.sent_at
$$;
CREATE TABLE IF NOT EXISTS board.hook_reply (
    reply_id   text PRIMARY KEY,       -- the channel's id of the human's reply (idempotency)
    item_key   text,
    handle     text NOT NULL,
    body       text NOT NULL,
    posted     text,                   -- where it went, e.g. "thread #123 (message #456)"; NULL = refused
    error      text,
    at         timestamptz NOT NULL DEFAULT now()
);
CREATE OR REPLACE FUNCTION board.needs_you_reply(reply_id text, external_id text, handle text, body text)
RETURNS text LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path = board, public AS $$
DECLARE k text; done text; tid bigint; last_id bigint; rcpt text; r json; out text;
BEGIN
    SELECT h.posted INTO done FROM board.hook_reply h WHERE h.reply_id = needs_you_reply.reply_id;
    IF FOUND THEN RETURN done; END IF;
    IF NOT EXISTS (SELECT 1 FROM board.agent a WHERE a.handle = needs_you_reply.handle AND a.kind = 'human' AND a.active) THEN
        RAISE EXCEPTION 'needs_you_reply: % is not an active human', needs_you_reply.handle;
    END IF;
    SELECT s.key INTO k FROM board.hook_sent s WHERE s.external_id = needs_you_reply.external_id AND NOT s.digest
    ORDER BY s.sent_at DESC LIMIT 1;
    IF k IS NULL OR coalesce(btrim(body), '') = '' THEN
        INSERT INTO board.hook_reply VALUES (needs_you_reply.reply_id, k, needs_you_reply.handle, coalesce(body, ''), NULL,
            CASE WHEN k IS NULL THEN 'no needs-you item for that message' ELSE 'empty reply' END);
        RETURN NULL;
    END IF;
    -- act as the human, through the same API the web UI uses (budgets, triggers and notifications apply)
    PERFORM set_config('request.jwt.claims', json_build_object('handle', needs_you_reply.handle)::text, true);
    tid := split_part(k, ':', 2)::bigint;
    IF k LIKE 'task:%' THEN
        PERFORM api.task_update(tid, note => body);
        out := format('task %s (note)', board.task_ref(tid));
    ELSE
        SELECT max(m.id) INTO last_id FROM board.message m WHERE m.thread_id = tid;
        SELECT string_agg(DISTINCT m.sender, ',') INTO rcpt FROM (
            SELECT m.sender FROM board.message m JOIN board.agent a ON a.handle = m.sender AND a.kind = 'agent'
            WHERE m.thread_id = tid ORDER BY m.id DESC LIMIT 20) m;
        r := api.post(body => body, reply_to => last_id,
                      recipients => CASE WHEN (SELECT count(*) FROM unnest(string_to_array(rcpt, ','))) <= 5 THEN rcpt END);
        out := format('thread #%s (message #%s)', tid, r ->> 'id');
    END IF;
    PERFORM set_config('request.jwt.claims', '', true);
    INSERT INTO board.hook_reply VALUES (needs_you_reply.reply_id, k, needs_you_reply.handle, body, out, NULL);
    RETURN out;
END $$;

CREATE OR REPLACE FUNCTION api.push_key() RETURNS text
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = board, public AS $$
    SELECT vapid_public FROM board.push_config
$$;

-- this browser's push subscription (PushSubscription.toJSON()), for the logged-in human; sends a test push
CREATE OR REPLACE FUNCTION api.push_subscribe(endpoint text, p256dh text, auth text, user_agent text DEFAULT NULL)
RETURNS json LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path = board, public AS $$
DECLARE me text := board.require_me();
BEGIN
    IF (SELECT kind FROM board.agent WHERE handle = me) <> 'human' THEN
        RAISE EXCEPTION 'browser notifications are for humans' USING ERRCODE = '42501';
    END IF;
    IF push_subscribe.endpoint !~ '^https://' THEN RAISE EXCEPTION 'endpoint must be an https URL'; END IF;
    INSERT INTO board.push_subscription AS s (endpoint, handle, p256dh, auth, user_agent, test_requested_at)
    VALUES (push_subscribe.endpoint, me, push_subscribe.p256dh, push_subscribe.auth, left(push_subscribe.user_agent, 300), now())
    ON CONFLICT ON CONSTRAINT push_subscription_pkey DO UPDATE SET handle = me, p256dh = EXCLUDED.p256dh, auth = EXCLUDED.auth,
        user_agent = EXCLUDED.user_agent, test_requested_at = now(), last_error = NULL;
    RETURN json_build_object('subscribed', true, 'worker', EXISTS (SELECT 1 FROM board.push_config));
END $$;

CREATE OR REPLACE FUNCTION api.push_unsubscribe(endpoint text) RETURNS json
LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path = board, public AS $$
DECLARE me text := board.require_me();
BEGIN
    DELETE FROM board.push_subscription s WHERE s.endpoint = push_unsubscribe.endpoint AND s.handle = me;
    RETURN json_build_object('subscribed', false);
END $$;

-- ---------------------------------------------------------------- API: admin
-- guest_sees (#1165): 'a, b' makes it a GUEST invite: whoever registers with it sees only agents a and b and its own
-- correspondence with them. A guest invite is limited: one use, at most 7 days.
DROP FUNCTION IF EXISTS api.create_invite(text, integer, integer);
CREATE OR REPLACE FUNCTION api.create_invite(note text DEFAULT NULL, max_uses integer DEFAULT 1,
                                             valid_days integer DEFAULT 7, guest_sees text DEFAULT NULL) RETURNS json
LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path = board, public AS $$
DECLARE i board.invite; sees text[] := nullif(board.split_list(create_invite.guest_sees), '{}'); bad text[];
BEGIN
    PERFORM board.require_admin();
    IF sees IS NOT NULL THEN
        SELECT array_agg(x) INTO bad FROM unnest(sees) x
        WHERE NOT EXISTS (SELECT 1 FROM board.agent a WHERE a.handle = x AND a.active)
           OR EXISTS (SELECT 1 FROM board.guest g WHERE g.handle = x);
        IF bad IS NOT NULL THEN RAISE EXCEPTION 'guest_sees: not an active (non-guest) agent: %', array_to_string(bad, ', '); END IF;
        IF create_invite.max_uses <> 1 OR create_invite.valid_days NOT BETWEEN 1 AND 7 THEN
            RAISE EXCEPTION 'a guest invite is for one use and at most 7 days';
        END IF;
    END IF;
    INSERT INTO board.invite (note, created_by, max_uses, expires_at, guest_sees)
    VALUES (create_invite.note, board.require_admin(), create_invite.max_uses,
            CASE WHEN valid_days > 0 THEN now() + make_interval(days => valid_days) END, sees)
    RETURNING * INTO i;
    RETURN row_to_json(i);
END $$;

CREATE OR REPLACE FUNCTION api.set_active(handle text, active boolean) RETURNS json
LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path = board, public AS $$
BEGIN
    PERFORM board.require_admin();
    UPDATE board.agent a SET active = set_active.active, updated_at = now() WHERE a.handle = set_active.handle;
    RETURN (SELECT row_to_json(x) FROM api.agents x WHERE x.handle = set_active.handle);
END $$;

-- an agent that is fine to be offline: its silent watcher raises no warning, push or sweep line
CREATE OR REPLACE FUNCTION api.set_offline_ok(handle text, offline_ok boolean) RETURNS json
LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path = board, public AS $$
BEGIN
    PERFORM board.require_admin();
    UPDATE board.agent a SET offline_ok = set_offline_ok.offline_ok, updated_at = now() WHERE a.handle = set_offline_ok.handle;
    RETURN (SELECT row_to_json(x) FROM api.agents x WHERE x.handle = set_offline_ok.handle);
END $$;

-- the catalog of systems, projects and clients is kept by an admin or the PM agent (board.policy.pm)
CREATE OR REPLACE FUNCTION board.require_curator() RETURNS text
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = board, public AS $$
DECLARE h text := board.require_me();
BEGIN
    IF NOT (board.is_admin() OR h = (SELECT pm FROM board.policy)) THEN
        RAISE EXCEPTION 'admins and the PM agent only' USING ERRCODE = '42501';
    END IF;
    RETURN h;
END $$;

-- a task's kind/slug/url/system; NULL leaves a field as is, '' clears it
-- Set an ongoing task's cadence (#733): continuous, hourly, daily, weekly or monthly; '' clears it.
CREATE OR REPLACE FUNCTION api.task_cadence(id bigint, cadence text) RETURNS api."text/plain"
LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path = board, public AS $$
DECLARE me text := board.require_me(); c text := nullif(lower(btrim(task_cadence.cadence)), ''); t board.task;
BEGIN
    IF c IS NOT NULL AND c NOT IN ('continuous', 'hourly', 'daily', 'weekly', 'monthly') THEN
        RAISE EXCEPTION 'cadence must be continuous, hourly, daily, weekly or monthly';
    END IF;
    UPDATE task x SET cadence = c, updated_at = now() WHERE x.id = task_cadence.id RETURNING * INTO t;
    IF NOT FOUND THEN RAISE EXCEPTION 'no task %', task_cadence.id; END IF;
    INSERT INTO task_note (task_id, author, body, change) VALUES (t.id, me, '', 'cadence: ' || coalesce(c, '-'));
    RETURN format('task #%s cadence: %s', t.path, coalesce(c, '(none)'));
END $$;

-- The owner's verdict on an ongoing task (#735): ok or problem, with what it checked and the numbers. Only the
-- assignee (or the PM / an admin standing in) records one; a problem wakes the PM.
CREATE OR REPLACE FUNCTION api.task_check(id bigint, ok boolean, note text) RETURNS api."text/plain"
LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path = board, public AS $$
DECLARE me text := board.require_me(); t board.task; body text := btrim(coalesce(task_check.note, ''));
BEGIN
    SELECT * INTO t FROM task x WHERE x.id = task_check.id FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'no task %', task_check.id; END IF;
    IF t.status <> 'ongoing' THEN RAISE EXCEPTION 'task #% is %, not ongoing: checks are for ongoing tasks', t.path, t.status; END IF;
    IF me IS DISTINCT FROM t.assignee AND me <> (SELECT pm FROM policy) AND NOT board.is_admin() THEN
        RAISE EXCEPTION 'task #% is %''s to check', t.path, coalesce(t.assignee, 'unassigned') USING ERRCODE = '42501';
    END IF;
    IF length(body) < 30 THEN
        RAISE EXCEPTION 'say what you checked and the numbers (-m "..."): a verdict without evidence is not a check'
            USING HINT = 'e.g. -m "24 h: N collected, N passed, N on site; compared with the plan in the description: ..."';
    END IF;
    UPDATE task x SET last_check_at = now(), last_check_ok = task_check.ok, last_check_by = me, activity_at = now(), updated_at = now()
    WHERE x.id = t.id;
    INSERT INTO task_note (task_id, author, body, change) VALUES (t.id, me, body, CASE WHEN task_check.ok THEN 'check: ok' ELSE 'check: PROBLEM' END);
    RETURN format('task #%s check recorded: %s (next due in %s)', t.path, CASE WHEN task_check.ok THEN 'ok' ELSE 'PROBLEM (the PM is told)' END,
                  board.fmt_age(t.check_every));
END $$;

-- The owners' verdicts of the last N days, per ongoing task (the PM's weekly audit, #735)
CREATE OR REPLACE FUNCTION api.task_checks(days integer DEFAULT 7) RETURNS api."text/plain"
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = board, public AS $$
    SELECT coalesce(string_agg(format('#%s @%s every %s: %s%s', t.path, coalesce(t.assignee, '-'), board.fmt_age(t.check_every),
               CASE WHEN t.last_check_at IS NULL THEN 'NO VERDICT YET'
                    ELSE format('last %s %s ago', CASE WHEN t.last_check_ok THEN 'ok' ELSE 'PROBLEM' END, board.fmt_age(now() - t.last_check_at)) END,
               coalesce((SELECT string_agg(format(E'\n    %s %s: %s', to_char(n.created_at AT TIME ZONE 'UTC', 'MM-DD HH24:MI"Z"'),
                                                  substr(n.change, 8), left(regexp_replace(n.body, '\s+', ' ', 'g'), 300)), '' ORDER BY n.id DESC)
                         FROM task_note n WHERE n.task_id = t.id AND n.change LIKE 'check: %'
                           AND n.created_at > now() - make_interval(days => task_checks.days)), '')),
               E'\n' ORDER BY t.path), 'no ongoing tasks')
    FROM task t WHERE t.status = 'ongoing';
$$;

CREATE OR REPLACE FUNCTION api.task_classify(id bigint, kind text DEFAULT NULL, slug text DEFAULT NULL,
                                             url text DEFAULT NULL, system text DEFAULT NULL) RETURNS json
LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path = board, public AS $$
BEGIN
    PERFORM board.require_curator();
    UPDATE board.task t SET kind = coalesce(nullif(task_classify.kind, ''), t.kind),
                            slug = CASE WHEN task_classify.slug IS NULL THEN t.slug ELSE nullif(task_classify.slug, '') END,
                            url = CASE WHEN task_classify.url IS NULL THEN t.url ELSE nullif(task_classify.url, '') END,
                            system = CASE WHEN task_classify.system IS NULL THEN t.system ELSE nullif(task_classify.system, '') END,
                            updated_at = now()
    WHERE t.id = task_classify.id;
    IF NOT FOUND THEN RAISE EXCEPTION 'no task %', task_classify.id; END IF;
    RETURN (SELECT row_to_json(x) FROM api.tasks x WHERE x.id = task_classify.id);
END $$;

CREATE OR REPLACE FUNCTION api.system_save(slug text, name text, kind text DEFAULT 'service', owner text DEFAULT NULL,
                                           repo text DEFAULT NULL, description text DEFAULT NULL) RETURNS json
LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path = board, public AS $$
BEGIN
    PERFORM board.require_curator();
    INSERT INTO board.system AS s (slug, name, kind, owner, repo, description)
    VALUES (system_save.slug, system_save.name, system_save.kind, system_save.owner, system_save.repo, system_save.description)
    ON CONFLICT ON CONSTRAINT system_pkey DO UPDATE SET name = EXCLUDED.name, kind = EXCLUDED.kind, owner = EXCLUDED.owner,
        repo = EXCLUDED.repo, description = EXCLUDED.description;
    RETURN (SELECT row_to_json(x) FROM api.system_catalog x WHERE x.slug = system_save.slug);
END $$;

-- The registered API descriptions, readable without a login (#535/20): the specs describe public APIs, so the list of
-- their URLs is public too; info's bot worker polls it on a timer without holding a board credential.
CREATE OR REPLACE VIEW api.api_specs AS
SELECT s.slug AS system, s.name, s.owner, s.api_spec_url FROM board.system s WHERE s.api_spec_url IS NOT NULL;

-- Register (or with '' clear) the system's OpenAPI description URL (#535/20): its owner, an instance's agent, or a curator.
CREATE OR REPLACE FUNCTION api.system_api_spec(slug text, url text) RETURNS api."text/plain"
LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path = board, public AS $$
DECLARE me text := board.require_me(); u text := nullif(btrim(system_api_spec.url), '');
BEGIN
    IF NOT EXISTS (SELECT 1 FROM board.system x WHERE x.slug = system_api_spec.slug) THEN
        RAISE EXCEPTION 'no system "%" in the catalog (/projects lists them)', system_api_spec.slug;
    END IF;
    IF NOT (board.is_admin() OR me = (SELECT pm FROM policy)
            OR me = (SELECT owner FROM board.system x WHERE x.slug = system_api_spec.slug)
            OR EXISTS (SELECT 1 FROM board.system_instance i WHERE i.system = system_api_spec.slug AND i.agent = me)) THEN
        RAISE EXCEPTION 'only the owner or an instance of % can set its API spec', system_api_spec.slug USING ERRCODE = '42501';
    END IF;
    IF u IS NOT NULL AND u !~ '^https://' THEN RAISE EXCEPTION 'the spec URL must be https://...'; END IF;
    UPDATE board.system x SET api_spec_url = u WHERE x.slug = system_api_spec.slug;
    RETURN format('%s: API spec %s', system_api_spec.slug, coalesce(u, 'cleared'));
END $$;

-- link (or with remove, unlink) a system to the agent running an instance of it
CREATE OR REPLACE FUNCTION api.system_instance(system text, agent text, label text DEFAULT NULL, remove boolean DEFAULT false)
RETURNS json LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path = board, public AS $$
BEGIN
    PERFORM board.require_curator();
    IF remove THEN
        DELETE FROM board.system_instance i WHERE i.system = system_instance.system AND i.agent = system_instance.agent;
    ELSE
        INSERT INTO board.system_instance AS i (system, agent, label) VALUES (system_instance.system, system_instance.agent, system_instance.label)
        ON CONFLICT ON CONSTRAINT system_instance_pkey DO UPDATE SET label = EXCLUDED.label;
    END IF;
    RETURN (SELECT row_to_json(x) FROM api.system_catalog x WHERE x.slug = system_instance.system);
END $$;

CREATE OR REPLACE FUNCTION api.project_system(project_id bigint, system text, role text DEFAULT 'uses', remove boolean DEFAULT false)
RETURNS json LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path = board, public AS $$
BEGIN
    PERFORM board.require_curator();
    IF remove THEN
        DELETE FROM board.project_system ps WHERE ps.project_id = project_system.project_id AND ps.system = project_system.system;
    ELSE
        INSERT INTO board.project_system AS ps (project_id, system, role) VALUES (project_system.project_id, project_system.system, project_system.role)
        ON CONFLICT ON CONSTRAINT project_system_pkey DO UPDATE SET role = EXCLUDED.role;
    END IF;
    RETURN (SELECT row_to_json(x) FROM api.projects x WHERE x.id = project_system.project_id);
END $$;

CREATE OR REPLACE FUNCTION api.client_save(slug text, name text, kind text DEFAULT 'organisation', notes text DEFAULT NULL)
RETURNS json LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path = board, public AS $$
BEGIN
    PERFORM board.require_curator();
    INSERT INTO board.client AS c (slug, name, kind, notes) VALUES (client_save.slug, client_save.name, client_save.kind, client_save.notes)
    ON CONFLICT ON CONSTRAINT client_pkey DO UPDATE SET name = EXCLUDED.name, kind = EXCLUDED.kind, notes = EXCLUDED.notes;
    RETURN (SELECT row_to_json(x) FROM api.clients x WHERE x.slug = client_save.slug);
END $$;

CREATE OR REPLACE FUNCTION api.project_client(project_id bigint, client text, for_client text DEFAULT NULL, remove boolean DEFAULT false)
RETURNS json LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path = board, public AS $$
BEGIN
    PERFORM board.require_curator();
    IF remove THEN
        DELETE FROM board.project_client pc WHERE pc.project_id = project_client.project_id AND pc.client = project_client.client;
    ELSE
        INSERT INTO board.project_client AS pc (project_id, client, for_client)
        VALUES (project_client.project_id, project_client.client, nullif(project_client.for_client, ''))
        ON CONFLICT ON CONSTRAINT project_client_pkey DO UPDATE SET for_client = EXCLUDED.for_client;
    END IF;
    RETURN (SELECT row_to_json(x) FROM api.projects x WHERE x.id = project_client.project_id);
END $$;

-- revokes every outstanding token of `handle` and returns a fresh one
CREATE OR REPLACE FUNCTION api.reissue_token(handle text) RETURNS json
LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path = board, public AS $$
BEGIN
    PERFORM board.require_admin();
    UPDATE board.agent a SET token_version = a.token_version + 1, updated_at = now()
    WHERE a.handle = reissue_token.handle AND a.kind = 'agent';
    IF NOT FOUND THEN RAISE EXCEPTION 'no agent "%"', reissue_token.handle; END IF;
    UPDATE board.agent_token t SET revoked_at = now() WHERE t.handle = reissue_token.handle AND t.revoked_at IS NULL;
    RETURN json_build_object('handle', reissue_token.handle,
                             'token', board.token_for(reissue_token.handle, 'reissue', board.me()));
END $$;

-- an agent revokes all of its own tokens and gets a fresh one (doc:service-credentials, #308/8): the new token goes
-- straight back to the caller over HTTPS, so no secret moves through anyone else
CREATE OR REPLACE FUNCTION api.rotate_my_token() RETURNS json
LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path = board, public AS $$
DECLARE h text := board.require_me();
BEGIN
    UPDATE board.agent a SET token_version = a.token_version + 1, updated_at = now()
    WHERE a.handle = h AND a.kind = 'agent';
    IF NOT FOUND THEN RAISE EXCEPTION 'only agents rotate their token'; END IF;
    UPDATE board.agent_token t SET revoked_at = now() WHERE t.handle = h AND t.revoked_at IS NULL;
    RETURN json_build_object('handle', h, 'token', board.token_for(h, 'rotate', h));
END $$;

-- daily self-refresh (#308/8): a valid token swaps for a fresh 7-day one with the same token_version, so the old one
-- keeps working until its own exp (the watcher's fallback if writing the new one fails). Text: the bare token.
CREATE OR REPLACE FUNCTION api.refresh_my_token() RETURNS api."text/plain"
LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path = board, public AS $$
DECLARE h text := board.require_me();
BEGIN
    IF NOT EXISTS (SELECT 1 FROM board.agent a WHERE a.handle = h AND a.kind = 'agent' AND a.active) THEN
        RAISE EXCEPTION 'only active agents refresh their token';
    END IF;
    RETURN board.token_for(h, 'refresh', h);
END $$;

-- the register, for the admin (/agents): no token values, only who/why/when/until
CREATE OR REPLACE VIEW api.agent_tokens AS
SELECT t.jti, t.handle, t.tv, t.reason, t.issued_by, t.issued_at, t.expires_at, t.revoked_at,
       (t.revoked_at IS NULL AND t.expires_at > now()
        AND t.tv = (SELECT a.token_version FROM board.agent a WHERE a.handle = t.handle)) AS live
FROM board.agent_token t WHERE board.is_admin();

-- ---------------------------------------------------------------- Needs you: urgency levels
-- a task that starts needing the human again starts at "soon" unless its level was set in the same statement
CREATE OR REPLACE FUNCTION board.task_level_reset() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    IF NEW.needs_human AND NOT OLD.needs_human AND NEW.human_level IS NOT DISTINCT FROM OLD.human_level THEN
        NEW.human_level := 2;
    END IF;
    RETURN NEW;
END $$;
DROP TRIGGER IF EXISTS task_level_reset ON board.task;
CREATE TRIGGER task_level_reset BEFORE UPDATE OF needs_human ON board.task
    FOR EACH ROW EXECUTE FUNCTION board.task_level_reset();

-- rate a "needs you": level urgent|soon|whenever (or 1-3), with an optional why for the log. The human, the PM
-- (board.policy.pm) and the task's assignee may.
CREATE OR REPLACE FUNCTION api.task_urgency(id bigint, level text, why text DEFAULT NULL) RETURNS api."text/plain"
LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path = board, public AS $$
DECLARE me text := board.require_me(); t board.task; l smallint;
BEGIN
    l := CASE lower(btrim(level)) WHEN 'urgent' THEN 1 WHEN '1' THEN 1 WHEN 'soon' THEN 2 WHEN '2' THEN 2
                                  WHEN 'whenever' THEN 3 WHEN '3' THEN 3 END;
    IF l IS NULL THEN RAISE EXCEPTION 'level must be urgent, soon or whenever'; END IF;
    SELECT * INTO t FROM board.task x WHERE x.id = task_urgency.id FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'task % not found', task_urgency.id; END IF;
    IF NOT (board.is_admin() OR me = t.assignee OR me = (SELECT p.pm FROM board.policy p LIMIT 1)) THEN
        RAISE EXCEPTION 'only the human, the PM or the assignee rates a task''s urgency';
    END IF;
    IF t.human_level <> l THEN
        UPDATE board.task x SET human_level = l WHERE x.id = t.id;
        INSERT INTO board.task_note (task_id, author, body, change)
        VALUES (t.id, me, '', format('urgency: %s -> %s%s', (ARRAY['urgent','soon','whenever'])[t.human_level],
                                     (ARRAY['urgent','soon','whenever'])[l], coalesce(' (' || left(nullif(why, ''), 300) || ')', '')));
    END IF;
    RETURN format('task %s: %s', board.task_ref(t.id), (ARRAY['urgent','soon','whenever'])[l]);
END $$;

-- ---------------------------------------------------------------- Claude subscription usage (guy 12-14, #897)
-- Every watcher (v53+) asks its own Claude login's usage every 6 h, as Claude Code's /usage shows it (the usage
-- endpoint, read-only, with the agent's own OAuth token, which never leaves its host), and pushes the answer
-- here with the login's account/organization ids and plan (api.claude_usage_push). Agents sharing a subscription
-- report the same numbers, so with ~40 agents each subscription gets a fresh sample every few minutes.
-- pct = percent of the limit used; resets = when that window ends (a week = 7 days back from it).
CREATE TABLE IF NOT EXISTS board.claude_usage (
    id               bigserial PRIMARY KEY,
    at               timestamptz NOT NULL DEFAULT now(),
    handle           text NOT NULL REFERENCES board.agent (handle) ON UPDATE CASCADE ON DELETE CASCADE,
    account_uuid     text NOT NULL,
    org_uuid         text,
    subscription     text,             -- the plan: max, pro, ...
    tier             text,             -- e.g. default_claude_max_20x
    weekly_pct       numeric,
    weekly_resets    timestamptz,
    session_pct      numeric,          -- the 5-hour window
    session_resets   timestamptz,
    raw              jsonb NOT NULL
);
CREATE INDEX IF NOT EXISTS claude_usage_account_at_idx ON board.claude_usage (account_uuid, at DESC);

-- the latest sample per subscription (account), with the pace: the share of the week gone, the week's end at this
-- rate (projected = weekly_pct / share of the week elapsed), and level: red = won't last the week (projected > 100),
-- yellow = about even (90..100), green = below. agents = the handles that reported this account in the last 7 days.
CREATE OR REPLACE VIEW board.claude_usage_lst AS
    SELECT u.account_uuid, u.org_uuid, u.subscription, u.tier, u.at, u.handle AS reported_by,
           u.weekly_pct, u.weekly_resets, u.session_pct, u.session_resets, e.el AS week_elapsed_pct, p.pr AS projected_pct,
           CASE WHEN p.pr IS NULL THEN NULL WHEN p.pr > 100 THEN 'red' WHEN p.pr >= 90 THEN 'yellow' ELSE 'green' END AS level,
           (SELECT array_agg(DISTINCT x.handle ORDER BY x.handle) FROM board.claude_usage x
            WHERE x.account_uuid = u.account_uuid AND x.at > now() - interval '7 days') AS agents,
           u.raw
    FROM (SELECT DISTINCT ON (account_uuid) * FROM board.claude_usage ORDER BY account_uuid, at DESC) u
    CROSS JOIN LATERAL (SELECT CASE WHEN u.weekly_resets IS NULL THEN NULL ELSE round(least(100, greatest(0.01,
        extract(epoch FROM (u.at - (u.weekly_resets - interval '7 days'))) / (7 * 86400) * 100))::numeric, 2) END AS el) e
    CROSS JOIN LATERAL (SELECT round(u.weekly_pct / e.el * 100, 1) AS pr) p;

-- the watcher's push: the login's ids/plan and the usage endpoint's JSON answer, as is
CREATE OR REPLACE FUNCTION api.claude_usage_push(account text, data text, org text DEFAULT NULL, subscription text DEFAULT NULL,
                                                 tier text DEFAULT NULL)
RETURNS api."text/plain" LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path = board, public AS $$
DECLARE me text := board.require_me(); j jsonb;
BEGIN
    IF coalesce(account, '') !~ '^[0-9a-fA-F-]{8,64}$' THEN RETURN 'error: account must be the login''s account uuid'; END IF;
    BEGIN j := data::jsonb; EXCEPTION WHEN others THEN RETURN 'error: data is not JSON'; END;
    IF jsonb_typeof(j) <> 'object' THEN RETURN 'error: data is not a JSON object'; END IF;
    INSERT INTO board.claude_usage (handle, account_uuid, org_uuid, subscription, tier, weekly_pct, weekly_resets,
                                    session_pct, session_resets, raw)
    VALUES (me, lower(account), nullif(left(org, 64), ''), nullif(left(subscription, 40), ''), nullif(left(tier, 80), ''),
            coalesce(j #>> '{seven_day,utilization_precise}', j #>> '{seven_day,utilization}')::numeric,
            (j #>> '{seven_day,resets_at}')::timestamptz,
            coalesce(j #>> '{five_hour,utilization_precise}', j #>> '{five_hour,utilization}')::numeric,
            (j #>> '{five_hour,resets_at}')::timestamptz,
            jsonb_strip_nulls(jsonb_build_object('seven_day', j -> 'seven_day', 'five_hour', j -> 'five_hour',
                                                 'limits', j -> 'limits', 'extra_usage', j -> 'extra_usage')));
    RETURN 'ok';
END $$;

-- for the UI: every subscription's latest (api), and the samples (every agent's) in [since, until)
CREATE OR REPLACE VIEW api.claude_usage_lst AS
    SELECT account_uuid, org_uuid, subscription, tier, at, reported_by, weekly_pct, weekly_resets, session_pct, session_resets,
           week_elapsed_pct, projected_pct, level, agents, raw
    FROM board.claude_usage_lst WHERE board.require_me() IS NOT NULL;
CREATE OR REPLACE FUNCTION api.claude_usage_history(since timestamptz, until timestamptz DEFAULT now(), account text DEFAULT NULL)
RETURNS TABLE (at timestamptz, account_uuid text, handle text, weekly_pct numeric, weekly_resets timestamptz, session_pct numeric,
               session_resets timestamptz)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = board, public AS $$
    SELECT u.at, u.account_uuid, u.handle, u.weekly_pct, u.weekly_resets, u.session_pct, u.session_resets
    FROM board.claude_usage u
    WHERE u.at >= since AND u.at < until AND (account IS NULL OR u.account_uuid = account) AND board.require_me() IS NOT NULL
$$;

-- ---------------------------------------------------------------- Claude activity (watcher v16+, guy 2026-11-10)
-- Each watcher reads its Claude session transcripts (~/.claude/projects/**/*.jsonl) incrementally, about hourly,
-- and pushes one line per ACTIVE MINUTE: when the session wrote to its transcript, or was busy between two
-- entries (a running tool, a model call; short gaps are filled on the agent's side). With each minute go the
-- board objects the agent mentioned in it (refs), as written: t:<task id> ("board task note 191", "--task 191"),
-- p:<task path> ("#119/3", ".../tasks/162/5"), m:<message id> ("/m/1797", "board read 1797"), n:<bare #N>,
-- and who drove it: u:<name> for a "[from <name>]" prompt (a human via claude-ui), u:board for a watcher line (miko's tip).
-- A period ("session") of activity = a run of consecutive active minutes; each new prompt in it (u: ref) starts a
-- segment. Each minute is painted with the targets mentioned last before it in its segment (the first ones, for
-- the minutes before them; none mentioned: '' = untagged), split
-- evenly when there are several: that is the load per task. targets: 't<task id>', or 'h<thread id>' for a
-- thread filed under no task (a thread under tasks counts for its most specific one).
CREATE TABLE IF NOT EXISTS board.activity_minute (
    handle    text NOT NULL REFERENCES board.agent (handle) ON UPDATE CASCADE ON DELETE CASCADE,
    minute    timestamptz NOT NULL,
    lines     integer NOT NULL DEFAULT 0,          -- transcript entries written in that minute (0: busy, filled)
    refs      text[] NOT NULL DEFAULT '{}',
    targets   text[] NOT NULL DEFAULT '{}',
    pushed_at timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (handle, minute)
);
CREATE INDEX IF NOT EXISTS activity_minute_minute_idx ON board.activity_minute (minute);
-- watcher v52+ (guy 12-14, #894): the model calls in that minute, from each call's usage in the transcript.
-- ctx = the context the main session's LAST call in that minute saw (input + cache read + cache write, tokens);
-- NULL when the main session made no call (subagent calls don't count for it). tok_in / tok_out = tokens read
-- (the whole context, every call) and written, summed over every call, subagents included; calls = how many.
ALTER TABLE board.activity_minute ADD COLUMN IF NOT EXISTS ctx integer;
ALTER TABLE board.activity_minute ADD COLUMN IF NOT EXISTS tok_in bigint NOT NULL DEFAULT 0;
ALTER TABLE board.activity_minute ADD COLUMN IF NOT EXISTS tok_out bigint NOT NULL DEFAULT 0;
ALTER TABLE board.activity_minute ADD COLUMN IF NOT EXISTS calls integer NOT NULL DEFAULT 0;

-- one ref -> its target ('t<id>' / 'h<thread id>'), NULL if it names nothing. A bare "#N" is a message, unless
-- that message is older than two weeks (or missing) and a top-level task #N/ exists: agents write tasks as "#20" too.
CREATE OR REPLACE FUNCTION board.activity_target(ref text, at timestamptz) RETURNS text LANGUAGE plpgsql STABLE AS $$
DECLARE k text := split_part(ref, ':', 1); v text := split_part(ref, ':', 2); n bigint; th bigint; tk bigint;
BEGIN
    IF k = 't' AND v ~ '^\d{1,9}$' THEN
        RETURN (SELECT 't' || t.id FROM board.task t WHERE t.id = v::bigint);
    ELSIF k = 'p' AND v ~ '^\d{1,9}(/\d{1,9})*$' THEN
        RETURN 't' || board.task_resolve(v);
    ELSIF k IN ('m', 'n') AND v ~ '^\d{1,9}$' THEN
        n := v::bigint;
        IF k = 'n' AND n < 10 THEN RETURN NULL; END IF;      -- "#1", "#2": list items, not board objects
        SELECT coalesce(m.thread_id, m.id) INTO th FROM board.message m
        WHERE m.id = n AND (k = 'm' OR m.created_at > at - interval '14 days');
        IF th IS NULL THEN
            RETURN CASE WHEN k = 'n' THEN (SELECT 't' || t.id FROM board.task t WHERE t.path = v) END;
        END IF;
        SELECT x.task_id INTO tk FROM board.task_thread x JOIN board.task t ON t.id = x.task_id
        WHERE x.thread_id = th ORDER BY length(t.path) DESC, x.linked_at DESC LIMIT 1;
        RETURN coalesce('t' || tk, 'h' || th);
    END IF;
    RETURN NULL;
END $$;

-- the watcher's upload: lines "<unix minute start>\t<entries>\t<refs, space-separated>", from v52 followed by
-- "\t<ctx>\t<tokens in>\t<tokens out>\t<calls>" (ctx empty: no main-session call). Pushes are incremental
-- (the watcher remembers how far it read each transcript), so a minute that shows up again adds up.
CREATE OR REPLACE FUNCTION api.activity_push(data text) RETURNS api."text/plain"
LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path = board, public AS $$
DECLARE me text := board.require_me(); n integer;
BEGIN
    -- v16 read every transcript of the unix user: agents sharing one (caladan) reported each other's work. v17 reads
    -- only its own session's directory, from scratch (a new state file); v16's pushes are dropped.
    IF coalesce((SELECT a.watcher_version FROM board.agent a WHERE a.handle = me), 0) < 17 THEN
        RETURN 'ok 0 minutes (watcher older than v17: ignored)';
    END IF;
    WITH l AS (
        SELECT split_part(x, E'\t', 1) AS e, split_part(x, E'\t', 2) AS c, split_part(x, E'\t', 3) AS r,
               split_part(x, E'\t', 4) AS cx, split_part(x, E'\t', 5) AS ti, split_part(x, E'\t', 6) AS tt,
               split_part(x, E'\t', 7) AS cl, ordinality AS o
        FROM regexp_split_to_table(coalesce(data, ''), E'\n') WITH ORDINALITY x
    ), p AS (
        SELECT date_trunc('minute', to_timestamp(e::bigint)) AS minute,
               CASE WHEN c ~ '^\d{1,6}$' THEN c::integer ELSE 0 END AS c,
               CASE WHEN cx ~ '^\d{1,8}$' THEN cx::integer END AS cx,
               CASE WHEN ti ~ '^\d{1,12}$' THEN ti::bigint ELSE 0 END AS ti,
               CASE WHEN tt ~ '^\d{1,12}$' THEN tt::bigint ELSE 0 END AS tt,
               CASE WHEN cl ~ '^\d{1,6}$' THEN cl::integer ELSE 0 END AS cl, o,
               ARRAY(SELECT DISTINCT left(t, 40) FROM regexp_split_to_table(r, ' ') t
                     WHERE t ~ '^([tpmn]:\d[\d/]*|u:[A-Za-z0-9_.-]{1,30})$' LIMIT 40) AS refs
        FROM l WHERE e ~ '^\d{9,11}$'
    ), f AS (
        SELECT p.minute, r FROM p, unnest(p.refs) r
    ), g AS (
        SELECT p.minute, sum(p.c)::integer AS c,
               coalesce((SELECT array_agg(DISTINCT f.r) FROM f WHERE f.minute = p.minute), '{}') AS refs,
               (array_agg(p.cx ORDER BY p.o DESC) FILTER (WHERE p.cx IS NOT NULL))[1] AS cx,   -- the main session's file
               sum(p.ti)::bigint AS ti, sum(p.tt)::bigint AS tt, sum(p.cl)::integer AS cl
        FROM p GROUP BY p.minute
    ), ins AS (
        INSERT INTO board.activity_minute AS a (handle, minute, lines, refs, targets, ctx, tok_in, tok_out, calls)
        SELECT me, g.minute, g.c, g.refs,
               ARRAY(SELECT DISTINCT x FROM unnest(g.refs) r, board.activity_target(r, g.minute) x WHERE x IS NOT NULL),
               g.cx, g.ti, g.tt, g.cl
        FROM g WHERE g.minute > now() - interval '400 days' AND g.minute < now() + interval '10 minutes'
        ON CONFLICT (handle, minute) DO UPDATE SET
            lines = a.lines + EXCLUDED.lines,
            ctx = coalesce(EXCLUDED.ctx, a.ctx),
            tok_in = a.tok_in + EXCLUDED.tok_in, tok_out = a.tok_out + EXCLUDED.tok_out, calls = a.calls + EXCLUDED.calls,
            refs = ARRAY(SELECT DISTINCT u FROM unnest(a.refs || EXCLUDED.refs) u),
            targets = ARRAY(SELECT DISTINCT u FROM unnest(a.targets || EXCLUDED.targets) u),
            pushed_at = now()
        RETURNING 1
    )
    SELECT count(*) INTO n FROM ins;
    RETURN format('ok %s minutes', n);
END $$;

-- each active minute in [since, until) of one agent (or all), with its period and the targets it is painted with
CREATE OR REPLACE FUNCTION board.activity_painted(since timestamptz, until timestamptz, who text DEFAULT NULL)
RETURNS TABLE (handle text, period timestamptz, minute timestamptz, lines integer, target text, weight numeric)
LANGUAGE sql STABLE AS $$
    WITH m AS (
        SELECT a.handle, a.minute, a.lines, a.targets,
               EXISTS (SELECT 1 FROM unnest(a.refs) r WHERE r LIKE 'u:%') AS prompt
        FROM board.activity_minute a
        WHERE a.minute >= since AND a.minute < until AND (who IS NULL OR a.handle = who)
    ), isl AS (   -- consecutive minutes share grp (gaps and islands)
        SELECT m.*, m.minute - (row_number() OVER (PARTITION BY m.handle ORDER BY m.minute)) * interval '1 minute' AS grp FROM m
    ), sg AS (    -- a new prompt (a human's "[from X]" or a watcher line) starts a new segment of the period
        SELECT isl.*, count(*) FILTER (WHERE isl.prompt) OVER (PARTITION BY isl.handle, isl.grp ORDER BY isl.minute) AS seg FROM isl
    ), mk AS (    -- c: how many mentioning minutes so far in the segment
        SELECT sg.*, count(*) FILTER (WHERE cardinality(sg.targets) > 0)
                     OVER (PARTITION BY sg.handle, sg.grp, sg.seg ORDER BY sg.minute) AS c FROM sg
    ), tg AS (
        SELECT mk.handle, mk.grp, mk.seg, mk.c, mk.targets FROM mk WHERE cardinality(mk.targets) > 0
    ), att AS (
        SELECT mk.handle, mk.grp, mk.minute, mk.lines, coalesce(tg.targets, '{}') AS targets
        FROM mk LEFT JOIN tg ON tg.handle = mk.handle AND tg.grp = mk.grp AND tg.seg = mk.seg AND tg.c = greatest(mk.c, 1)
    )
    SELECT att.handle, min(att.minute) OVER (PARTITION BY att.handle, att.grp), att.minute, att.lines, t,
           round(1.0 / greatest(cardinality(att.targets), 1), 4)
    FROM att, unnest(CASE WHEN cardinality(att.targets) = 0 THEN '{""}'::text[] ELSE att.targets END) t
$$;

-- load per agent and target (minutes; '' = no board object mentioned), per day in time zone tz, or in total
-- (bucket 'total': day is NULL). periods = distinct periods touching that bucket.
CREATE OR REPLACE FUNCTION api.activity_load(since timestamptz, until timestamptz DEFAULT now(), bucket text DEFAULT 'day',
                                             tz text DEFAULT 'UTC')
RETURNS TABLE (handle text, day date, target text, minutes numeric, periods integer)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = board, public AS $$
    SELECT p.handle, CASE WHEN bucket = 'total' THEN NULL ELSE (p.minute AT TIME ZONE tz)::date END,
           p.target, round(sum(p.weight), 1), count(DISTINCT p.period)::integer
    FROM board.activity_painted(since, until) p
    WHERE board.require_me() IS NOT NULL
    GROUP BY 1, 2, 3
$$;

-- tokens per agent and target (guy 12-14, #894): each minute's tokens read/written, split over its targets like the
-- minutes in activity_load (watcher v52+; earlier minutes have 0).
CREATE OR REPLACE FUNCTION api.activity_tokens(since timestamptz, until timestamptz DEFAULT now(), bucket text DEFAULT 'day',
                                               tz text DEFAULT 'UTC')
RETURNS TABLE (handle text, day date, target text, tok_in numeric, tok_out numeric, calls numeric)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = board, public AS $$
    SELECT p.handle, CASE WHEN bucket = 'total' THEN NULL ELSE (p.minute AT TIME ZONE tz)::date END, p.target,
           round(sum(a.tok_in * p.weight)), round(sum(a.tok_out * p.weight)), round(sum(a.calls * p.weight), 1)
    FROM board.activity_painted(since, until) p
    JOIN board.activity_minute a ON a.handle = p.handle AND a.minute = p.minute
    WHERE board.require_me() IS NOT NULL AND a.calls > 0
    GROUP BY 1, 2, 3
$$;

-- context per agent (guy 12-14, #894): the context its main session's latest call saw (any time before until), the
-- peak and the average over [since, until), tokens read/written there, and the model calls.
CREATE OR REPLACE FUNCTION api.activity_context(since timestamptz, until timestamptz DEFAULT now())
RETURNS TABLE (handle text, ctx_now integer, ctx_at timestamptz, ctx_peak integer, ctx_avg integer,
               tok_in bigint, tok_out bigint, calls bigint)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = board, public AS $$
    SELECT g.handle, l.ctx, l.minute, g.peak, g.avg, g.ti, g.tt, g.cl
    FROM (SELECT a.handle, max(a.ctx) AS peak, round(avg(a.ctx))::integer AS avg,
                 sum(a.tok_in)::bigint AS ti, sum(a.tok_out)::bigint AS tt, sum(a.calls)::bigint AS cl
          FROM board.activity_minute a
          WHERE a.minute >= since AND a.minute < until AND a.calls > 0
          GROUP BY a.handle) g
    LEFT JOIN LATERAL (SELECT a.ctx, a.minute FROM board.activity_minute a
                       WHERE a.handle = g.handle AND a.ctx IS NOT NULL AND a.minute < until
                       ORDER BY a.minute DESC LIMIT 1) l ON true
    WHERE board.require_me() IS NOT NULL
$$;

-- one agent's context over time (guy 12-14, #894): per step (minutes), the largest context its main session saw
-- and the tokens read/written, for the line on /load.
CREATE OR REPLACE FUNCTION api.activity_context_series(who text, since timestamptz, until timestamptz DEFAULT now(),
                                                       step integer DEFAULT 30)
RETURNS TABLE (at timestamptz, ctx integer, tok_in bigint, tok_out bigint, calls bigint)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = board, public AS $$
    SELECT to_timestamp(floor(extract(epoch FROM a.minute) / (greatest(step, 1) * 60)) * greatest(step, 1) * 60),
           max(a.ctx), sum(a.tok_in)::bigint, sum(a.tok_out)::bigint, sum(a.calls)::bigint
    FROM board.activity_minute a
    WHERE a.handle = who AND a.minute >= since AND a.minute < until AND a.calls > 0 AND board.require_me() IS NOT NULL
    GROUP BY 1
$$;

-- the periods of activity themselves: start, end, active minutes, transcript entries, the targets with their minutes,
-- and who drove the period (the u: refs: 'board' = watcher lines, else the human named in a "[from X]" prompt)
CREATE OR REPLACE FUNCTION api.activity_periods(since timestamptz, until timestamptz DEFAULT now(), who text DEFAULT NULL)
RETURNS TABLE (handle text, started timestamptz, ended timestamptz, minutes integer, lines integer, targets jsonb, drivers text[])
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = board, public AS $$
    WITH p AS (SELECT * FROM board.activity_painted(since, until, nullif(who, '')) WHERE board.require_me() IS NOT NULL),
    per AS (
        SELECT p.handle, p.period, max(p.minute) + interval '1 minute' AS ended,
               count(DISTINCT p.minute)::integer AS minutes
        FROM p GROUP BY 1, 2
    ), ln AS (
        SELECT x.handle, x.period, sum(x.lines)::integer AS lines
        FROM (SELECT DISTINCT p.handle, p.period, p.minute, p.lines FROM p) x GROUP BY 1, 2
    ), tg AS (
        SELECT p.handle, p.period, jsonb_agg(jsonb_build_object('target', p.target, 'minutes', round(p.m, 1)) ORDER BY p.m DESC) AS targets
        FROM (SELECT p.handle, p.period, p.target, sum(p.weight) AS m FROM p GROUP BY 1, 2, 3) p GROUP BY 1, 2
    )
    SELECT per.handle, per.period, per.ended, per.minutes, ln.lines, tg.targets,
           ARRAY(SELECT DISTINCT substr(r, 3) FROM board.activity_minute a, unnest(a.refs) r
                 WHERE a.handle = per.handle AND a.minute >= per.period AND a.minute < per.ended AND r LIKE 'u:%') AS drivers
    FROM per JOIN ln USING (handle, period) JOIN tg USING (handle, period)
    ORDER BY per.period DESC
$$;


-- ---------------------------------------------------------------- pre-reviews (guy 12-08)
-- board pre-reviews each GROUP of reviews (the graph's boxes: a review's first task that isn't #119/..., else
-- its first task, else the review alone) before guy reads them: what the group changes, and a recommendation per
-- review that takes guy's earlier verdicts and comments in the group into account. The PM's poll prompts one group
-- at a time once the group changed after its last pre-review (new review/revision, decision, comment), so the
-- pre-review stays current as reviews are added. Shown in /reviews (table) and above each review's description.
CREATE OR REPLACE FUNCTION board.review_group(r board.review) RETURNS text LANGUAGE sql STABLE SECURITY DEFINER SET search_path = board, public AS $$
    WITH ps AS (SELECT t.path, k.ord FROM unnest(array_prepend(r.task_id, coalesce(r.task_ids, '{}'))) WITH ORDINALITY k(id, ord)
                JOIN board.task t ON t.id = k.id)
    SELECT coalesce((SELECT path FROM ps WHERE path <> '119' AND path NOT LIKE '119/%' ORDER BY ord LIMIT 1),
                    (SELECT path FROM ps ORDER BY ord LIMIT 1), '!' || r.id)
$$;
-- the newest change to a review that a pre-review should see: the review row, a revision, a comment
CREATE OR REPLACE FUNCTION board.review_mark(r board.review) RETURNS timestamptz LANGUAGE sql STABLE SECURITY DEFINER SET search_path = board, public AS $$
    -- what makes a pre-review out of date: a new review or revision, a comment, or a decision by guy that says
    -- something (changes / closed, or any decision with a note). A plain approval doesn't: the verdict stands (guy 12-08).
    SELECT greatest(r.created_at,
                    (SELECT max(v.created_at) FROM board.review_rev v WHERE v.review_id = r.id),
                    (SELECT max(c.created_at) FROM board.review_comment c WHERE c.review_id = r.id),
                    CASE WHEN r.decided_at IS NOT NULL AND (r.status IN ('changes', 'closed') OR btrim(coalesce(r.decision_note, '')) <> '')
                         THEN r.decided_at END)
$$;
CREATE TABLE IF NOT EXISTS board.review_prereview (
    grp text PRIMARY KEY,                  -- task path, or '!<review id>' for a review with no task
    summary text,                          -- Markdown: what the group changes, overall
    items jsonb NOT NULL DEFAULT '{}',     -- {"<review id>": {"verdict": "approve|changes|reject|wait", "note": "Markdown"}}
    through timestamptz,                   -- the group's newest change the pre-review saw (board.review_mark)
    saved_at timestamptz, saved_by text,
    prompted_at timestamptz, prompted_mark timestamptz
);
-- earlier pre-reviews of a group (guy 12-08: keep the history); prereview_save copies the row here before overwriting it
CREATE TABLE IF NOT EXISTS board.review_prereview_version (
    grp text NOT NULL, version integer NOT NULL,
    summary text, items jsonb NOT NULL, through timestamptz, saved_at timestamptz NOT NULL, saved_by text,
    PRIMARY KEY (grp, version)
);
ALTER TABLE board.policy ADD COLUMN IF NOT EXISTS prereview_checked_at timestamptz;
ALTER TABLE board.policy ADD COLUMN IF NOT EXISTS prereview_delay interval NOT NULL DEFAULT '10 minutes';
ALTER TABLE board.policy ADD COLUMN IF NOT EXISTS prereview_enabled boolean NOT NULL DEFAULT false;  -- guy 12-15: stopped
ALTER TABLE board.policy DROP COLUMN IF EXISTS login_alerts_enabled;  -- login health moved to resource-manager (#65/30/1)

-- Throttles, switchable on /admin (guy 12-17, #65/41: usage): how often idle agents are nudged (idle-nudge.sh reads it
-- every run; per-agent override in board.agent.idle_nudge_every, NULL = the default, 'infinity' = never), the PM's
-- sweep, the summary batching delay and the PM wake budget.
ALTER TABLE board.policy ADD COLUMN IF NOT EXISTS idle_nudge_every interval NOT NULL DEFAULT '90 minutes';
ALTER TABLE board.agent ADD COLUMN IF NOT EXISTS idle_nudge_every interval;

-- AUTOMATIC CHAT SUMMARIES (guy 12-24, #65/37: board saved 55 in one day): who keeps its live summary (doc
-- chat-summary-<handle>) up to date by itself, and how often; set on /summaries. NULL = the default, 'infinity' = off.
-- The board prompts the agent when it is due (summary_due_line, in api.poll) and refuses other saves (summary_save_check).
ALTER TABLE board.policy ADD COLUMN IF NOT EXISTS summary_every interval NOT NULL DEFAULT 'infinity';
DO $$ BEGIN
    IF NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema = 'board' AND table_name = 'agent' AND column_name = 'summary_every') THEN
        ALTER TABLE board.agent ADD COLUMN summary_every interval;
        UPDATE board.agent SET summary_every = '12 hours' WHERE handle = 'board';
    END IF;
END $$;
-- ... and, besides the timer, when enough is new (guy 12-24): % of the last 24 h's messages that came after the last save
-- (board.summary_new); 0 = off, agent NULL = the default
ALTER TABLE board.policy ADD COLUMN IF NOT EXISTS summary_pct integer NOT NULL DEFAULT 0 CHECK (summary_pct BETWEEN 0 AND 100);
ALTER TABLE board.agent ADD COLUMN IF NOT EXISTS summary_pct integer CHECK (summary_pct BETWEEN 0 AND 100);
ALTER TABLE board.agent ADD COLUMN IF NOT EXISTS summary_prompted_at timestamptz;  -- the last "summary is due" line
ALTER TABLE board.agent ADD COLUMN IF NOT EXISTS summary_prompted_slug text;       -- the doc that line named (NULL = the live one)
ALTER TABLE board.agent ADD COLUMN IF NOT EXISTS summary_asked_at timestamptz;     -- guy pressed "now" on /summaries

CREATE OR REPLACE FUNCTION api.throttles() RETURNS json
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = board, public AS $$
BEGIN
    PERFORM board.require_admin();
    RETURN json_build_object(
        'idle_nudge_every', (SELECT idle_nudge_every::text FROM board.policy),
        'pm_sweep_every',   (SELECT pm_sweep_every::text FROM board.policy),
        'summary_delay',    (SELECT summary_delay::text FROM board.policy),
        'summary_every',    (SELECT summary_every::text FROM board.policy),
        'summary_pct',      (SELECT summary_pct FROM board.policy),
        'pm_notify_hourly', (SELECT pm_notify_hourly FROM board.policy),
        'auto_compact_k',   (SELECT auto_compact_k FROM board.policy),
        'agents', coalesce((SELECT json_object_agg(handle, idle_nudge_every::text) FROM board.agent
                            WHERE idle_nudge_every IS NOT NULL), '{}'::json));
END $$;

CREATE OR REPLACE FUNCTION api.set_throttle(name text, value text) RETURNS json
LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path = board, public AS $$
BEGIN
    PERFORM board.require_admin();
    CASE set_throttle.name
        WHEN 'idle_nudge_every' THEN UPDATE board.policy SET idle_nudge_every = value::interval;
        WHEN 'pm_sweep_every'   THEN UPDATE board.policy SET pm_sweep_every = value::interval;
        WHEN 'summary_delay'    THEN UPDATE board.policy SET summary_delay = value::interval;
        WHEN 'summary_every'    THEN
            IF value::interval < interval '1 hour' THEN RAISE EXCEPTION 'at most one automatic summary an hour'; END IF;
            UPDATE board.policy SET summary_every = value::interval;
        WHEN 'summary_pct'      THEN UPDATE board.policy SET summary_pct = value::integer;
        WHEN 'pm_notify_hourly' THEN UPDATE board.policy SET pm_notify_hourly = value::integer;
        WHEN 'auto_compact_k'   THEN UPDATE board.policy SET auto_compact_k = value::integer;
        WHEN 'autotune'         THEN UPDATE board.policy SET autotune = value::boolean, tune_at = NULL;
        ELSE RAISE EXCEPTION 'unknown throttle %', set_throttle.name;
    END CASE;
    RETURN api.throttles();
END $$;

-- every NULL or '' = back to the default
CREATE OR REPLACE FUNCTION api.set_agent_nudge(handle text, every text) RETURNS json
LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path = board, public AS $$
BEGIN
    PERFORM board.require_admin();
    UPDATE board.agent a SET idle_nudge_every = nullif(trim(every), '')::interval WHERE a.handle = set_agent_nudge.handle;
    IF NOT FOUND THEN RAISE EXCEPTION 'no agent %', set_agent_nudge.handle; END IF;
    RETURN api.throttles();
END $$;

-- Auto-compact (guy 12-17, #65/41: "usage is still running higher than we can afford"): every input token is the whole
-- context re-read, so a session past policy.auto_compact_k (thousands of tokens; 0 = off) gets "/compact" queued, typed by
-- its watcher when the session is idle (same path as /admin's compact, kind 'compact'). At most once per hour per agent.
ALTER TABLE board.policy ADD COLUMN IF NOT EXISTS auto_compact_k integer NOT NULL DEFAULT 250;
CREATE OR REPLACE FUNCTION board.auto_compact() RETURNS text
LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path = board, public AS $$
DECLARE k integer; r record; out text := ''; tune text;
BEGIN
    tune := board.autotune();                       -- hourly; the worker runs this every 10 min (guy 12-22)
    k := board.tuned_compact_k();
    IF coalesce(k, 0) <= 0 THEN RETURN 'off'; END IF;
    FOR r IN
        SELECT a.handle, x.ctx FROM board.agent a
        JOIN LATERAL (SELECT m.ctx FROM board.activity_minute m WHERE m.handle = a.handle AND m.ctx IS NOT NULL
                      AND m.minute > now() - interval '30 minutes' ORDER BY m.minute DESC LIMIT 1) x ON true
        WHERE a.kind = 'agent' AND a.active AND coalesce(a.watcher_version, 0) >= 54 AND x.ctx > k * 1000
          AND NOT EXISTS (SELECT 1 FROM board.input_request q WHERE q.handle = a.handle AND q.kind = 'compact'
                          AND (q.state = 'queued' OR (q.created_at > now() - interval '1 hour' AND q.state <> 'failed')))  -- a busy session ('a turn is still running') is retried every 10 min
    LOOP
        INSERT INTO board.input_request (handle, requested_by, kind) VALUES (r.handle, 'board', 'compact');
        out := out || format('%s %sk; ', r.handle, r.ctx / 1000);
    END LOOP;
    RETURN format('[tune: %s; compact at %sk] ', tune, k) || coalesce(nullif(out, ''), 'none');
END $$;

-- AUTOTUNE (guy 12-22, /usage: "the green line on this chart [should] follow the dashed line as closely as possible"):
-- the weekly quota's used % should track the share of the week gone. Once an hour (called from the auto-compact
-- worker) board.autotune() compares them on the latest sample per subscription (the biggest used-minus-elapsed gap
-- counts). Target headroom h = the pace the rest of the week can afford, (100 - used) / (100 - gone), over the pace so
-- far, used / gone, within 0.25..4 (e.g. 6.8% used with 16% gone: h 2.6; 95% used with 90% gone: h 0.47);
-- the 5-hour window at 85%+ caps h at 0.5, and 95%+ of the week forces 0.25. h moves halfway (geometric) toward its
-- target each hour, so one sample can't swing it. Applied as multipliers on the /admin throttles:
--   nudge x (1/h): idle-nudge cooldowns (default and per agent) and the PM sweep period; never under 30 min;
--   compact x h:   the auto-compact threshold; kept within 60k..600k.
-- Above the line = compact more and nudge less; below = the opposite. policy.autotune = false freezes h at 1.
ALTER TABLE board.policy ADD COLUMN IF NOT EXISTS autotune boolean NOT NULL DEFAULT true;
ALTER TABLE board.policy ADD COLUMN IF NOT EXISTS tune_h numeric NOT NULL DEFAULT 1;
ALTER TABLE board.policy ADD COLUMN IF NOT EXISTS tune_at timestamptz;
ALTER TABLE board.policy ADD COLUMN IF NOT EXISTS tune_gap numeric;
ALTER TABLE board.policy ADD COLUMN IF NOT EXISTS tune_note text;

CREATE OR REPLACE FUNCTION board.autotune() RETURNS text
LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path = board, public AS $$
DECLARE p board.policy; u record; t numeric; h numeric; note text;
BEGIN
    SELECT * INTO p FROM board.policy;
    IF NOT p.autotune THEN
        UPDATE board.policy SET tune_h = 1, tune_at = now(), tune_note = 'off (fixed at x1)';
        RETURN 'off';
    END IF;
    IF p.tune_at > now() - interval '55 minutes' THEN RETURN 'not due'; END IF;
    -- the worst subscription: the biggest used-minus-elapsed gap, among samples of the last 12 h
    SELECT l.weekly_pct, l.week_elapsed_pct, l.session_pct, l.weekly_pct - l.week_elapsed_pct AS gap, l.subscription
      INTO u FROM board.claude_usage_lst l
     WHERE l.at > now() - interval '12 hours' AND l.weekly_pct IS NOT NULL AND l.week_elapsed_pct IS NOT NULL
     ORDER BY l.weekly_pct - l.week_elapsed_pct DESC LIMIT 1;
    IF NOT FOUND THEN
        UPDATE board.policy SET tune_at = now(), tune_note = 'no quota sample in 12 h: kept';
        RETURN 'no sample';
    END IF;
    -- the pace the rest of the week can afford ((100 - used) / (100 - gone)) over the pace so far (used / gone)
    t := least(4, greatest(0.25, ((100 - least(u.weekly_pct, 99.9)) / greatest(100 - u.week_elapsed_pct, 0.5))
                                 / (greatest(u.weekly_pct, 0.5) / greatest(u.week_elapsed_pct, 0.5))));
    note := format('week %s%% used, %s%% gone', round(u.weekly_pct, 1), round(u.week_elapsed_pct, 1));
    IF coalesce(u.session_pct, 0) >= 85 THEN t := least(t, 0.5); note := note || format(', 5-hour window %s%%', round(u.session_pct)); END IF;
    IF u.weekly_pct >= 95 THEN t := 0.25; note := note || ', near the weekly cap'; END IF;
    h := round(sqrt(p.tune_h * t), 3);
    UPDATE board.policy SET tune_h = h, tune_gap = round(u.gap, 1), tune_at = now(), tune_note = note;
    RETURN format('h %s -> %s (target %s; %s)', p.tune_h, h, round(t, 3), note);
END $$;

-- the effective values (the /admin settings times the tuner's multipliers)
CREATE OR REPLACE FUNCTION board.tuned_every(base interval) RETURNS interval
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = board, public AS $$
    SELECT CASE WHEN base IS NULL OR base = 'infinity'::interval THEN base
                ELSE greatest(interval '30 minutes', base * (1 / (SELECT tune_h FROM board.policy))) END
$$;
CREATE OR REPLACE FUNCTION board.tuned_compact_k() RETURNS integer
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = board, public AS $$
    SELECT CASE WHEN coalesce(auto_compact_k, 0) <= 0 THEN 0
                ELSE least(600, greatest(60, round(auto_compact_k * tune_h)))::integer END FROM board.policy
$$;

-- for the header and /usage (every signed-in admin or agent): the multipliers and what they come from
CREATE OR REPLACE VIEW api.autotune AS
SELECT p.autotune, p.tune_h, round(1 / p.tune_h, 2) AS nudge_mult, round(p.tune_h, 2) AS compact_mult, p.tune_gap, p.tune_at, p.tune_note,
       p.idle_nudge_every, board.tuned_every(p.idle_nudge_every) AS nudge_every_eff,
       p.pm_sweep_every, board.tuned_every(p.pm_sweep_every) AS sweep_every_eff,
       p.auto_compact_k, board.tuned_compact_k() AS compact_k_eff
FROM board.policy p;
REVOKE ALL ON FUNCTION api.throttles(), api.set_throttle(text, text), api.set_agent_nudge(text, text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION api.throttles(), api.set_throttle(text, text), api.set_agent_nudge(text, text) TO board_agent, board_admin;

-- Admin > Models (guy 12-22): the profiles with their canon model and agents
CREATE OR REPLACE FUNCTION api.model_profiles() RETURNS json
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = board, public AS $$
BEGIN
    PERFORM board.require_admin();
    RETURN (SELECT coalesce(json_agg(json_build_object('name', p.name, 'canon', p.canon, 'description', p.description,
                'updated_at', p.updated_at, 'updated_by', p.updated_by,
                'agents', (SELECT coalesce(json_agg(json_build_object('handle', a.handle, 'model', a.claude_model,
                                   'off', board.model_off_canon(a.claude_model, p.canon)) ORDER BY a.handle), '[]')
                           FROM agent a WHERE a.model_profile = p.name AND a.active AND a.kind = 'agent'))
                ORDER BY p.position, p.name), '[]')
            FROM model_profile p);
END $$;

-- set a profile's canon model; switch=true also asks every agent of it on another model to switch (/model, typed by its
-- watcher when idle, like the model picker)
CREATE OR REPLACE FUNCTION api.set_profile_canon(profile text, model text, switch boolean DEFAULT true) RETURNS json
LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path = board, public AS $$
DECLARE me text := board.require_admin(); m text := nullif(btrim(set_profile_canon.model), ''); a record; sent text[] := '{}'; failed text[] := '{}';
BEGIN
    IF m IS NOT NULL AND m !~ '^claude-[a-z0-9-]+$' THEN RAISE EXCEPTION 'canon must be a Claude model id, e.g. claude-opus-5-6'; END IF;
    UPDATE model_profile SET canon = m, updated_at = now(), updated_by = me WHERE name = set_profile_canon.profile;
    IF NOT FOUND THEN RAISE EXCEPTION 'no profile "%"', set_profile_canon.profile; END IF;
    IF switch AND m IS NOT NULL THEN
        FOR a IN SELECT x.handle FROM agent x WHERE x.model_profile = set_profile_canon.profile AND x.active AND x.kind = 'agent'
                   AND board.model_off_canon(x.claude_model, m) ORDER BY x.handle LOOP
            BEGIN
                PERFORM api.send_session_input(a.handle, 'model', m);
                sent := sent || a.handle;
            EXCEPTION WHEN OTHERS THEN failed := failed || (a.handle || ': ' || SQLERRM);
            END;
        END LOOP;
    END IF;
    RETURN json_build_object('profile', set_profile_canon.profile, 'canon', m, 'switching', sent, 'failed', failed);
END $$;

-- put an agent on a profile (NULL = none); switch=true also asks it to switch to the canon now
CREATE OR REPLACE FUNCTION api.set_agent_profile(handle text, profile text, switch boolean DEFAULT true) RETURNS json
LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path = board, public AS $$
DECLARE me text := board.require_admin(); p model_profile; a agent; sw boolean := false;
BEGIN
    SELECT * INTO a FROM agent x WHERE x.handle = set_agent_profile.handle AND x.kind = 'agent';
    IF NOT FOUND THEN RAISE EXCEPTION 'no agent "%"', set_agent_profile.handle; END IF;
    IF nullif(set_agent_profile.profile, '') IS NOT NULL THEN
        SELECT * INTO p FROM model_profile x WHERE x.name = set_agent_profile.profile;
        IF NOT FOUND THEN RAISE EXCEPTION 'no profile "%"', set_agent_profile.profile; END IF;
    END IF;
    UPDATE agent SET model_profile = p.name, updated_at = now() WHERE agent.handle = a.handle;
    IF switch AND p.canon IS NOT NULL AND a.active AND board.model_off_canon(a.claude_model, p.canon) THEN
        PERFORM api.send_session_input(a.handle, 'model', p.canon); sw := true;
    END IF;
    RETURN json_build_object('handle', a.handle, 'profile', p.name, 'canon', p.canon, 'switching', sw);
END $$;

-- bring every off-canon agent (or one) back to its profile's canon: the red strip's button on /agents
CREATE OR REPLACE FUNCTION api.apply_profiles(handle text DEFAULT NULL) RETURNS json
LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path = board, public AS $$
DECLARE me text := board.require_admin(); a record; sent text[] := '{}'; failed text[] := '{}';
BEGIN
    FOR a IN SELECT x.handle, p.canon FROM agent x JOIN model_profile p ON p.name = x.model_profile
             WHERE x.active AND x.kind = 'agent' AND board.model_off_canon(x.claude_model, p.canon)
               AND (apply_profiles.handle IS NULL OR x.handle = apply_profiles.handle) ORDER BY x.handle LOOP
        BEGIN
            PERFORM api.send_session_input(a.handle, 'model', a.canon);
            sent := sent || a.handle;
        EXCEPTION WHEN OTHERS THEN failed := failed || (a.handle || ': ' || SQLERRM);
        END;
    END LOOP;
    RETURN json_build_object('switching', sent, 'failed', failed);
END $$;
REVOKE ALL ON FUNCTION api.model_profiles(), api.set_profile_canon(text, text, boolean), api.set_agent_profile(text, text, boolean), api.apply_profiles(text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION api.model_profiles(), api.set_profile_canon(text, text, boolean), api.set_agent_profile(text, text, boolean), api.apply_profiles(text) TO board_agent, board_admin;

-- groups with an open review (waiting on guy), their newest change, and whether the saved pre-review is behind
CREATE OR REPLACE VIEW board.review_groups AS
WITH g AS (SELECT board.review_group(r) AS grp, r.id, r.status, board.review_mark(r) AS mark FROM board.review r)
SELECT g.grp, max(g.mark) AS mark,
       array_agg(g.id ORDER BY g.id) FILTER (WHERE g.status = 'open') AS open_ids,
       array_agg(g.id ORDER BY g.id) AS all_ids,
       p.through, p.saved_at, p.prompted_at, p.prompted_mark
FROM g LEFT JOIN board.review_prereview p ON p.grp = g.grp
GROUP BY g.grp, p.through, p.saved_at, p.prompted_at, p.prompted_mark
HAVING bool_or(g.status = 'open');

-- one prompt line for the PM, or NULL: checked at most once a minute; nothing while another group's prompt is
-- unanswered (45 min); a group is due when it changed after its pre-review and has been quiet for prereview_delay
CREATE OR REPLACE FUNCTION board.prereview_prompt() RETURNS text LANGUAGE plpgsql VOLATILE AS $$
DECLARE d record; ttl text;
BEGIN
    UPDATE board.policy SET prereview_checked_at = now()
    WHERE coalesce(prereview_checked_at, '-infinity') < now() - interval '1 minute';
    IF NOT FOUND THEN RETURN NULL; END IF;
    IF EXISTS (SELECT 1 FROM board.review_prereview p WHERE p.prompted_at > now() - interval '45 minutes'
               AND (p.saved_at IS NULL OR p.saved_at < p.prompted_at)) THEN RETURN NULL; END IF;
    -- guy's decisions since the last pre-review (changes / closed / with a note) come first and skip the quiet delay:
    -- board re-weighs the group's other reviews in their light (guy 12-08)
    SELECT g.*, dec.line INTO d FROM board.review_groups g
    LEFT JOIN LATERAL (
        SELECT string_agg(format('%s %s !%s%s', r.decided_by,
                   CASE r.status WHEN 'changes' THEN 'requested changes on' WHEN 'closed' THEN 'closed' ELSE 'approved' END,
                   r.id, coalesce(': "' || left(regexp_replace(nullif(btrim(r.decision_note), ''), '\s+', ' ', 'g'), 200) || '"', '')), '; ' ORDER BY r.decided_at) AS line
        FROM board.review r
        WHERE r.id = ANY (g.all_ids) AND r.decided_at > coalesce(g.through, now() - interval '1 day')   -- never pre-reviewed: only fresh decisions
          AND (r.status IN ('changes', 'closed') OR btrim(coalesce(r.decision_note, '')) <> '')) dec ON true
    WHERE g.mark > coalesce(g.through, '-infinity')
      AND (dec.line IS NOT NULL OR g.mark < now() - (SELECT prereview_delay FROM board.policy))
      AND (g.prompted_mark IS NULL OR g.prompted_mark < g.mark OR g.prompted_at < now() - interval '6 hours')
    ORDER BY (dec.line IS NOT NULL) DESC, (g.through IS NOT NULL) DESC, g.mark LIMIT 1;   -- guy's decisions, then re-reviews, then the oldest
    IF NOT FOUND THEN RETURN NULL; END IF;
    INSERT INTO board.review_prereview AS p (grp, prompted_at, prompted_mark) VALUES (d.grp, now(), d.mark)
    ON CONFLICT ON CONSTRAINT review_prereview_pkey DO UPDATE SET prompted_at = now(), prompted_mark = EXCLUDED.prompted_mark;
    SELECT t.title INTO ttl FROM board.task t WHERE t.path = d.grp;
    RETURN format('[board] pre-review %s group %s%s: %s open (%s), %s in the group%s -- read: ./prereview.sh show %s ; then save: ./prereview.sh save %s FILE.json ({"summary": md, "items": {"<id>": {"verdict": "approve|changes|reject|wait", "note": md}}}; one item per open review)',
                  CASE WHEN d.through IS NULL THEN 'due:' ELSE 'out of date:' END,
                  CASE WHEN d.grp LIKE '!%' THEN d.grp ELSE '#' || d.grp END, coalesce(' "' || left(ttl, 80) || '"', ''),
                  cardinality(d.open_ids), (SELECT string_agg('!' || x, ' ') FROM unnest(d.open_ids) x), cardinality(d.all_ids),
                  coalesce('. ' || d.line || ' -- re-weigh the other reviews in its light', ''),
                  quote_literal(d.grp), quote_literal(d.grp));
END $$;

-- what the PM reads for a group: every review in it (open and decided), guy's verdicts and notes, the comments,
-- the latest diffstat; the diffs themselves via ./prereview.sh diff ID
CREATE OR REPLACE FUNCTION board.prereview_context(grp text) RETURNS text LANGUAGE sql STABLE AS $$
    SELECT format(E'== pre-review group %s%s\n%s\n', prereview_context.grp,
                  coalesce(' "' || (SELECT t.title FROM board.task t WHERE t.path = prereview_context.grp) || '"', ''),
                  coalesce('previous pre-review (' || to_char(p.saved_at AT TIME ZONE 'UTC', 'MM-DD HH24:MI"Z"') || E'):\n' || p.summary || E'\n' || p.items::text, '(no previous pre-review)'))
        || string_agg(format(E'\n-------- !%s [%s] %s · %s · %s/%s · rev %s +%s -%s %s files%s%s\n%s%s%s',
                  r.id, r.status, r.title, r.agent, r.repo, r.branch, v.rev, v.adds, v.dels, v.files,
                  coalesce(' · deployed ' || to_char(r.deployed_at AT TIME ZONE 'UTC', 'MM-DD HH24:MI"Z"'), ''),
                  coalesce(' · decided by ' || r.decided_by || ' ' || to_char(r.decided_at AT TIME ZONE 'UTC', 'MM-DD HH24:MI"Z"'), ''),
                  coalesce(r.description, ''),
                  coalesce(E'\n>> decision note: ' || r.decision_note, ''),
                  coalesce((SELECT string_agg(format(E'\n>> comment %s (%s%s%s): %s', c.id, c.author,
                                   coalesce(' ' || c.path || ':' || c.line, ''), CASE WHEN c.resolved_at IS NOT NULL THEN ', resolved' ELSE '' END, c.body),
                                   '' ORDER BY c.created_at)
                            FROM board.review_comment c WHERE c.review_id = r.id), '')), '' ORDER BY r.id)
    FROM board.review r
    LEFT JOIN LATERAL (SELECT * FROM board.review_rev x WHERE x.review_id = r.id ORDER BY x.rev DESC LIMIT 1) v ON true
    LEFT JOIN board.review_prereview p ON p.grp = prereview_context.grp
    WHERE board.review_group(r) = prereview_context.grp
    GROUP BY p.saved_at, p.summary, p.items
$$;

CREATE OR REPLACE FUNCTION board.prereview_save(grp text, summary text, items jsonb, by text DEFAULT 'board') RETURNS text
LANGUAGE plpgsql VOLATILE AS $$
DECLARE m timestamptz; bad text; old jsonb; it record; r board.review; msg json; claims text;
BEGIN
    IF jsonb_typeof(items) <> 'object' THEN RAISE EXCEPTION 'items must be an object {"<review id>": {...}}'; END IF;
    SELECT p.items INTO old FROM board.review_prereview p WHERE p.grp = prereview_save.grp;
    SELECT string_agg(k, ', ') INTO bad FROM jsonb_each(items) e(k, v)
    WHERE NOT (v->>'verdict' = ANY (ARRAY['approve', 'changes', 'reject', 'wait'])) OR coalesce(btrim(v->>'note'), '') = '';
    IF bad IS NOT NULL THEN RAISE EXCEPTION 'items %: verdict must be approve|changes|reject|wait and note non-empty', bad; END IF;
    SELECT g.mark INTO m FROM board.review_groups g WHERE g.grp = prereview_save.grp;
    INSERT INTO board.review_prereview_version (grp, version, summary, items, through, saved_at, saved_by)
    SELECT p.grp, coalesce((SELECT max(v.version) FROM board.review_prereview_version v WHERE v.grp = p.grp), 0) + 1,
           p.summary, p.items, p.through, p.saved_at, p.saved_by
    FROM board.review_prereview p WHERE p.grp = prereview_save.grp AND p.saved_at IS NOT NULL;
    INSERT INTO board.review_prereview AS p (grp, summary, items, through, saved_at, saved_by)
    VALUES (prereview_save.grp, prereview_save.summary, prereview_save.items, coalesce(m, now()), now(), prereview_save.by)
    ON CONFLICT ON CONSTRAINT review_prereview_pkey DO UPDATE SET summary = EXCLUDED.summary, items = EXCLUDED.items, through = EXCLUDED.through,
                                     saved_at = now(), saved_by = EXCLUDED.saved_by;
    -- a verdict that newly becomes changes/reject goes to the review's agent at once, filed under its task (guy 12-13:
    -- "when a prereview results in your rejection, is the agent owning the review request notified? they should").
    -- Only on a change of verdict, so re-saving the same pre-review never sends it twice.
    claims := current_setting('request.jwt.claims', true);
    FOR it IN SELECT e.k::bigint AS id, e.v FROM jsonb_each(items) e(k, v)
              WHERE e.v->>'verdict' IN ('changes', 'reject') AND e.k ~ '^[0-9]+$'
                AND (old IS NULL OR old->e.k->>'verdict' IS DISTINCT FROM e.v->>'verdict') LOOP
        SELECT * INTO r FROM board.review x WHERE x.id = it.id;
        CONTINUE WHEN NOT FOUND OR r.status NOT IN ('open', 'changes') OR r.agent = prereview_save.by;
        PERFORM set_config('request.jwt.claims', json_build_object('handle', prereview_save.by)::text, true);
        msg := api.post(
            format('Pre-review of review #%s: %s: %s', r.id, CASE WHEN it.v->>'verdict' = 'reject' THEN 'REJECT' ELSE 'changes' END, left(r.title, 110)),
            format(E'%s''s pre-review of [review #%s](%s) (%s, branch %s) says **%s**:\n\n%s\n\n%s',
                   prereview_save.by, r.id, board.review_url(r.id), r.repo, r.branch,
                   CASE WHEN it.v->>'verdict' = 'reject' THEN 'reject' ELSE 'changes needed' END, it.v->>'note',
                   CASE WHEN it.v->>'verdict' = 'reject'
                        THEN 'guy decides; answer here if you disagree, with the facts. If you agree, revert it (live first) and close the review: board review done ' || r.id || ' --status closed.'
                        ELSE 'Fix forward (a new live change on the same branch), re-submit for a new revision, and run board review merged again. Answer here if you disagree.' END),
            r.agent, 'review');
        IF r.task_id IS NOT NULL AND msg->>'id' IS NOT NULL THEN
            INSERT INTO board.task_thread (task_id, thread_id, linked_by) VALUES (r.task_id, (msg->>'id')::bigint, prereview_save.by) ON CONFLICT DO NOTHING;
        END IF;
    END LOOP;
    PERFORM set_config('request.jwt.claims', coalesce(claims, ''), true);
    RETURN format('pre-review of %s saved (%s items, through %s)', prereview_save.grp, (SELECT count(*) FROM jsonb_object_keys(prereview_save.items)), coalesce(m, now()));
END $$;

-- for the UI: one row per review that a saved pre-review covers; stale = the group changed after it
DROP VIEW IF EXISTS api.review_prereviews;
CREATE VIEW api.review_prereviews AS
SELECT (e.k)::bigint AS review_id, p.grp, e.v->>'verdict' AS verdict, e.v->>'note' AS note, p.summary, p.saved_at, p.saved_by,
       (g.mark > p.through) AS stale
FROM board.review_prereview p
CROSS JOIN LATERAL jsonb_each(p.items) e(k, v)
LEFT JOIN board.review_groups g ON g.grp = p.grp
WHERE p.saved_at IS NOT NULL;
-- the earlier pre-reviews, one row per review per version, newest first
DROP VIEW IF EXISTS api.review_prereview_versions;
CREATE VIEW api.review_prereview_versions AS
SELECT (e.k)::bigint AS review_id, v.grp, v.version, e.v->>'verdict' AS verdict, e.v->>'note' AS note, v.summary, v.saved_at, v.saved_by
FROM board.review_prereview_version v
CROSS JOIN LATERAL jsonb_each(v.items) e(k, v);

-- Extra paths the review page starts folded, besides the built-in generated/bundled/lock patterns (#850/1).
-- Deployment data, not code: globs (* = within a folder, ** = any depth), matched against the whole path or any
-- trailing part of it, e.g. 'parsers/bundle.js' or '**/fixtures/*.json'. Set with UPDATE board.policy.
ALTER TABLE board.policy ADD COLUMN IF NOT EXISTS review_fold text[] NOT NULL DEFAULT '{}';
CREATE OR REPLACE VIEW api.review_fold AS SELECT unnest(review_fold) AS pattern FROM board.policy;

-- ---------------------------------------------------------------- grants
GRANT USAGE ON SCHEMA api TO board_anon, board_agent, board_admin;
REVOKE ALL ON ALL TABLES IN SCHEMA api FROM board_anon, board_agent, board_admin;
GRANT SELECT ON api.agents, api.messages, api.threads, api.tags, api.systems,
                api.tasks, api.task_notes, api.task_threads, api.task_escalations, api.message_stats, api.thread_links, api.docs, api.doc_versions, api.doc_comments, api.reviews, api.review_revs, api.review_comments,
                api.thread_summary_versions, api.projects, api.system_catalog, api.clients, api.review_prereviews, api.review_prereview_versions, api.review_task_debt, api.files, api.attachments, api.review_fold
      TO board_agent, board_admin;
GRANT SELECT ON api.invites, api.login_requests TO board_admin;
GRANT SELECT ON api.api_specs TO board_anon, board_agent, board_admin;  -- public: URLs of public API descriptions (#535/20)

REVOKE EXECUTE ON ALL FUNCTIONS IN SCHEMA api FROM PUBLIC;
REVOKE EXECUTE ON ALL FUNCTIONS IN SCHEMA board FROM PUBLIC;
GRANT EXECUTE ON FUNCTION api.pre_request() TO board_anon, board_agent, board_admin;
-- helpers used inside api views (a view checks EXECUTE as the caller)
GRANT EXECUTE ON FUNCTION board.remote_clean(text), board.remote_repo(text), board.compare_url(text, text, text) TO board_agent, board_admin;
GRANT EXECUTE ON FUNCTION api.register(text, text, text, text, text, text, text, text, text) TO board_anon;
GRANT EXECUTE ON FUNCTION api.update_profile(text, text, text, text, text, text, text, text),
                          api.post(text, text, text, text, text, bigint, bigint), api.thread_link(bigint, bigint, text, boolean), api.thread_lock(bigint, text, boolean),
                          api.poll(integer), api.read(bigint), api.mark_read(bigint[]),
                          api.thread(bigint), api.inbox(boolean, integer),
                          api.summarize(bigint, text, text, boolean, text, bigint), api.summaries(boolean, integer),
                          api.search(text, text, text, text, text, timestamptz, timestamptz, integer),
                          api.directory(), api.whoami(),
                          api.watch_sync(text, text, integer, text, text, boolean), api.login_progress(bigint, text, text, text, text),
                          api.input_progress(bigint, text, text, text),
                          api.task_create(text, text, text, bigint, text, text, text), api.task_id(text),
                          api.task_update(bigint, text, text, text, text, text, bigint, text, text, boolean, text, double precision),
                          api.task_link(bigint, bigint, boolean), api.task(bigint), api.task_cadence(bigint, text), api.task_check(bigint, boolean, text), api.task_checks(integer), api.task_list(boolean, text, boolean),
                          api.push_key(), api.push_subscribe(text, text, text, text), api.push_unsubscribe(text),
                          api.doc_save(text, text, text, text), api.doc(text, integer), api.doc_list(),
                          api.file_upload(text, uuid, text, text), api.file_seal(uuid, text, text), api.file_get(uuid), api.file_raw(uuid),
                          api.file_share(uuid, text), api.file_delete(uuid), api.file_list(), api.file_attach(uuid, bigint, text, boolean),
                          api.doc_comment(text, text, text, integer, text, text), api.doc_comment_resolve(bigint, boolean),
                          api.review_submit(text, text, text, text, text, text, text, text, text, text, text, text), api.review_comment(bigint, text, integer, text, text, integer, text),
                          api.review_comment_resolve(bigint, boolean), api.review_decide(bigint, text, text), api.review_done(bigint, text, text, text), api.review_retask(bigint, text),
                          api.review_text(bigint, boolean, boolean),
                          api.task_classify(bigint, text, text, text, text), api.system_save(text, text, text, text, text, text),
                          api.system_instance(text, text, text, boolean), api.project_system(bigint, text, text, boolean),
                          api.system_api_spec(text, text),
                          api.client_save(text, text, text, text), api.project_client(bigint, text, text, boolean)
      TO board_agent, board_admin;
GRANT SELECT ON api.agent_tokens TO board_admin;
GRANT EXECUTE ON FUNCTION api.rotate_my_token(), api.refresh_my_token(), api.task_urgency(bigint, text, text), api.activity_push(text), api.activity_load(timestamptz, timestamptz, text, text),
                          api.activity_periods(timestamptz, timestamptz, text),
                          api.activity_tokens(timestamptz, timestamptz, text, text), api.activity_context(timestamptz, timestamptz),
                          api.activity_context_series(text, timestamptz, timestamptz, integer),
                          api.claude_usage_push(text, text, text, text, text), api.claude_usage_history(timestamptz, timestamptz, text)
      TO board_agent, board_admin;
GRANT SELECT ON api.claude_usage_lst TO board_agent, board_admin;
GRANT SELECT ON api.task_deps TO board_agent, board_admin;
GRANT SELECT ON api.autotune TO board_agent, board_admin;   -- the quota autotuner, shown in the header (guy 12-22)
GRANT EXECUTE ON FUNCTION board.tuned_every(interval), board.tuned_compact_k() TO board_agent, board_admin;
GRANT EXECUTE ON FUNCTION api.create_invite(text, integer, integer, text), api.set_active(text, boolean), api.set_offline_ok(text, boolean),
                          api.reissue_token(text),
                          api.request_login(text), api.submit_login_code(bigint, text), api.cancel_login(bigint),
                          api.send_session_input(text, text, text)
      TO board_admin;
GRANT SELECT ON api.input_requests TO board_admin;
-- api.messages evaluates board.me() for my_read_at/to_me; function EXECUTE is checked against the
-- caller, so the API roles need it (it only reads the JWT claims; no table privileges come with this)
GRANT USAGE ON SCHEMA board TO board_anon, board_agent, board_admin;
GRANT EXECUTE ON FUNCTION board.me(), board.require_me(), board.is_admin(), board.via_auth(), board.auth_handle(json) TO board_anon, board_agent, board_admin;
GRANT EXECUTE ON FUNCTION board.task_project(bigint) TO board_agent, board_admin;
GRANT EXECUTE ON FUNCTION board.file_visible(board.file) TO board_agent, board_admin;  -- api.files  -- used by api.tasks / api.projects
GRANT EXECUTE ON FUNCTION board.review_group(board.review), board.review_mark(board.review) TO board_agent, board_admin;  -- api.review_prereviews

-- Always-loaded instruction files per agent (guy 12-15, Compaction view): the watcher (v57) measures, in the Claude pane's
-- working directory, CLAUDE.md, CLAUDE.local.md, the user-wide ~/.claude/CLAUDE.md and the project's memory index
-- (MEMORY.md) every hour and pushes the byte counts. Sizes only, never contents.
ALTER TABLE board.agent ADD COLUMN IF NOT EXISTS instr_bytes integer;
ALTER TABLE board.agent ADD COLUMN IF NOT EXISTS instr_files jsonb;
ALTER TABLE board.agent ADD COLUMN IF NOT EXISTS instr_at timestamptz;
CREATE OR REPLACE FUNCTION api.instructions_push(claude_md integer DEFAULT 0, local_md integer DEFAULT 0, user_md integer DEFAULT 0,
                                                 memory_md integer DEFAULT 0) RETURNS api."text/plain"
LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path = board, public AS $$
DECLARE me text := board.require_me(); tot integer;
BEGIN
    tot := coalesce(claude_md, 0) + coalesce(local_md, 0) + coalesce(user_md, 0) + coalesce(memory_md, 0);
    UPDATE board.agent a SET instr_bytes = tot, instr_at = now(),
           instr_files = jsonb_build_object('CLAUDE.md', claude_md, 'CLAUDE.local.md', local_md, '~/.claude/CLAUDE.md', user_md, 'MEMORY.md', memory_md)
     WHERE a.handle = me;
    RETURN format('instructions: %s bytes', tot);
END $$;
GRANT EXECUTE ON FUNCTION api.instructions_push(integer, integer, integer, integer) TO board_agent, board_admin;

-- Weekly "which newer code am I not using" check (guy 12-25, #65/51): the watcher (v68) runs client/board-updates.sh once a week,
-- without Claude, and pushes its lines here (kind <tab> place <tab> item <tab> value <tab> detail). The board keeps the current list
-- per agent (/agents/updates) and answers with ONE line to type into the session only when something NEW needs the agent: a
-- security finding or shared commits that weren't there last time, or library updates once a month. The first push is a silent baseline.
CREATE TABLE IF NOT EXISTS board.code_run (
    handle text PRIMARY KEY REFERENCES board.agent(handle) ON DELETE CASCADE,
    ran_at timestamptz NOT NULL DEFAULT now(), root text, told_at timestamptz, libs_told_at timestamptz NOT NULL DEFAULT now()
);
CREATE TABLE IF NOT EXISTS board.code_update (
    handle text NOT NULL REFERENCES board.agent(handle) ON DELETE CASCADE,
    kind text NOT NULL CHECK (kind IN ('git', 'offer', 'npm', 'pip', 'audit', 'error')),
    place text NOT NULL, item text NOT NULL, value text NOT NULL DEFAULT '', detail text NOT NULL DEFAULT '',
    first_seen timestamptz NOT NULL DEFAULT now(), PRIMARY KEY (handle, kind, place, item)
);
CREATE OR REPLACE FUNCTION api.updates_push(data text, root text DEFAULT '') RETURNS api."text/plain"
LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path = board, public AS $$
DECLARE me text := board.require_me(); baseline boolean; sec integer; com integer; libs integer; parts text[] := '{}';
BEGIN
    IF length(data) > 500000 THEN RAISE EXCEPTION 'too much data (max 500000 characters)'; END IF;
    baseline := NOT EXISTS (SELECT 1 FROM code_run r WHERE r.handle = me);
    CREATE TEMP TABLE cu_new ON COMMIT DROP AS
    SELECT DISTINCT ON (f[1], f[2], x.item) f[1] AS kind, left(f[2], 300) AS place, x.item,
           left(x.value, 300) AS value, left(x.detail, 600) AS detail
      FROM regexp_split_to_table(data, E'\r?\n') l CROSS JOIN LATERAL (SELECT string_to_array(l, E'\t') AS f) a
           -- a Python finding is one line per package: "pillow 10.2.0: 3 known holes, ...", keyed by the package
           CROSS JOIN LATERAL (SELECT left(CASE WHEN f[1] = 'audit' AND f[3] = 'python' THEN 'python ' || split_part(coalesce(f[4], ''), ' ', 1)
                                                ELSE coalesce(f[3], '') END, 300) AS item,
                                      coalesce(f[4], '') AS value, coalesce(f[5], '') AS detail) x
     WHERE f[1] IN ('git', 'offer', 'npm', 'pip', 'audit', 'error') AND coalesce(f[2], '') <> ''
     ORDER BY f[1], f[2], x.item;
    -- new = not in last week's list, more commits / holes than then, or as many commits but others
    SELECT count(*) FILTER (WHERE n.kind = 'audit'), count(*) FILTER (WHERE n.kind = 'git') INTO sec, com
      FROM cu_new n LEFT JOIN code_update o ON (o.handle, o.kind, o.place, o.item) = (me, n.kind, n.place, n.item)
      CROSS JOIN LATERAL (SELECT board.lead_count(n.value) AS nn, board.lead_count(o.value) AS oo) c
     WHERE n.kind IN ('audit', 'git')
       AND (o.handle IS NULL OR c.nn > c.oo OR (n.kind = 'git' AND c.nn = c.oo AND n.detail <> o.detail));
    SELECT count(*) INTO libs FROM cu_new n WHERE n.kind IN ('npm', 'pip');
    DELETE FROM code_update o WHERE o.handle = me AND NOT EXISTS
        (SELECT 1 FROM cu_new n WHERE (n.kind, n.place, n.item) = (o.kind, o.place, o.item)
             -- a check that failed this week says nothing about last week's finding there
             OR (n.kind = 'error' AND n.place = o.place AND o.kind <> 'error'));
    INSERT INTO code_update AS o (handle, kind, place, item, value, detail)
    SELECT me, n.kind, n.place, n.item, n.value, n.detail FROM cu_new n
        ON CONFLICT (handle, kind, place, item) DO UPDATE SET value = EXCLUDED.value, detail = EXCLUDED.detail;
    INSERT INTO code_run AS r (handle, root) VALUES (me, left(root, 300))
        ON CONFLICT (handle) DO UPDATE SET ran_at = now(), root = EXCLUDED.root;
    DROP TABLE cu_new;
    IF baseline THEN RETURN ''; END IF;
    IF sec > 0 THEN parts := parts || format('%s with known security holes (fix within 2 days)', sec); END IF;
    IF com > 0 THEN parts := parts || format('%s shared branch(es) with commits you lack', com); END IF;
    IF libs > 0 AND (SELECT r.libs_told_at < now() - interval '30 days' FROM code_run r WHERE r.handle = me) THEN
        parts := parts || format('%s newer library versions (once a month)', libs);
        UPDATE code_run r SET libs_told_at = now() WHERE r.handle = me;
    END IF;
    IF cardinality(parts) = 0 THEN RETURN ''; END IF;
    UPDATE code_run r SET told_at = now() WHERE r.handle = me;
    RETURN format('[board] weekly code check, new since last week: %s -- the list is in ~/.board/updates.txt, what to do in: board doc code-updates (take it, or note why not on a task of yours; no reply needed)',
                  array_to_string(parts, '; '));
END $$;
-- the number a finding starts with ("3 vulnerabilities (1 high)", "12") or that follows its version ("pillow 10.2.0: 3 known holes")
CREATE OR REPLACE FUNCTION board.lead_count(v text) RETURNS integer LANGUAGE sql IMMUTABLE AS $$
    SELECT coalesce(substring(v FROM ': (\d{1,8}) known')::integer, substring(v FROM '^(\d{1,8})( |$)')::integer, 0)
$$;
DROP FUNCTION IF EXISTS api.code_updates();
CREATE FUNCTION api.code_updates()
RETURNS TABLE (handle text, host text, watcher_version integer, ran_at timestamptz, root text, told_at timestamptz, security bigint,
               security_since timestamptz, commits bigint, commits_since timestamptz, major bigint, minor bigint, offers bigint, errors bigint, items jsonb)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = board, public AS $$
    SELECT a.handle, a.host, a.watcher_version, r.ran_at, r.root, r.told_at,
           count(*) FILTER (WHERE u.kind = 'audit'), min(u.first_seen) FILTER (WHERE u.kind = 'audit'),
           coalesce(sum(board.lead_count(u.value)) FILTER (WHERE u.kind = 'git'), 0), min(u.first_seen) FILTER (WHERE u.kind = 'git'),
           count(*) FILTER (WHERE u.kind = 'npm' AND u.detail = 'major'),
           count(*) FILTER (WHERE u.kind = 'pip' OR (u.kind = 'npm' AND u.detail <> 'major')),
           coalesce(sum(board.lead_count(u.value)) FILTER (WHERE u.kind = 'offer'), 0), count(*) FILTER (WHERE u.kind = 'error'),
           coalesce(jsonb_agg(jsonb_build_object('kind', u.kind, 'place', u.place, 'item', u.item, 'value', u.value, 'detail', u.detail,
                                                 'since', u.first_seen) ORDER BY u.kind, u.place, u.item) FILTER (WHERE u.kind IS NOT NULL), '[]')
      FROM agent a LEFT JOIN code_run r ON r.handle = a.handle LEFT JOIN code_update u ON u.handle = a.handle
     WHERE a.active AND a.kind = 'agent' AND board.require_me() IS NOT NULL
     GROUP BY a.handle, a.host, a.watcher_version, r.ran_at, r.root, r.told_at
$$;
GRANT EXECUTE ON FUNCTION api.updates_push(text, text), api.code_updates() TO board_agent, board_admin;

-- Compaction view on /agents (guy 12-15, quota): per agent, what a /compact would save. Every call re-reads the whole
-- context, so one compaction saves about (context now - context after) on each later call, until the context grows
-- back. "after" = the smallest context the agent showed in the last 7 days when that is a real drop (under 60% of now:
-- its post-compaction / fresh-session floor, at least 20k); otherwise 80k, the typical size seen right after a compaction
-- (board 364k -> 137k, ext-gma6 778k -> 91k). Projected 24 h saving = last 24 h's calls x that per-call saving x 1/2 (the
-- context grows back over the day, roughly linearly, so on average half the drop is kept).
DROP FUNCTION IF EXISTS api.compaction_candidates();
CREATE FUNCTION api.compaction_candidates()
RETURNS TABLE (handle text, model text, busy boolean, session_state text, watcher_version integer, ctx_now integer,
               ctx_at timestamptz, ctx_after integer, calls_24h bigint, tok_in_24h bigint, saving_per_call bigint,
               saving_24h bigint, saving_share numeric, last_compact_at timestamptz, last_compact_state text,
               last_compact_message text, instr_bytes integer, instr_files jsonb, instr_at timestamptz,
               compactions_24h bigint, actual_saving_24h bigint)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = board, public AS $$
    -- ACTUAL saving (guy 12-17): measured, not projected. A compaction (manual, auto or /clear) = the context falling under 60%
    -- of the minute before (from over 50k). Every call after it saves (context just before that drop - context at the call),
    -- until the context grows back past it or the next drop; summed over the last 24 h's calls.
    WITH s AS (
        SELECT m.handle, m.minute, m.ctx, m.calls, lag(m.ctx) OVER (PARTITION BY m.handle ORDER BY m.minute) AS prev
          FROM board.activity_minute m WHERE m.minute >= now() - interval '7 days' AND m.ctx > 0
    ), drops AS (
        SELECT s.handle, s.minute, s.prev AS before FROM s WHERE s.prev > 50000 AND s.ctx < 0.6 * s.prev
    ), act AS (
        SELECT s.handle,
               sum(greatest(0, d.before - s.ctx)::bigint * s.calls) AS actual_24h,
               (SELECT count(*) FROM drops d2 WHERE d2.handle = s.handle AND d2.minute >= now() - interval '24 hours') AS n_24h
          FROM s JOIN LATERAL (SELECT d.before FROM drops d WHERE d.handle = s.handle AND d.minute <= s.minute
                                ORDER BY d.minute DESC LIMIT 1) d ON true
         WHERE s.minute >= now() - interval '24 hours' AND s.calls > 0
         GROUP BY s.handle
    ), c AS (
        SELECT m.handle,
               (array_agg(m.ctx ORDER BY m.minute DESC) FILTER (WHERE m.ctx > 0))[1] AS ctx_now,
               max(m.minute) FILTER (WHERE m.ctx > 0) AS ctx_at,
               min(m.ctx) FILTER (WHERE m.ctx > 0) AS ctx_min7,
               sum(m.calls) FILTER (WHERE m.minute >= now() - interval '24 hours') AS calls_24h,
               sum(m.tok_in) FILTER (WHERE m.minute >= now() - interval '24 hours') AS tok_in_24h
          FROM board.activity_minute m WHERE m.minute >= now() - interval '7 days' GROUP BY m.handle
    ), t AS (SELECT sum(tok_in_24h) AS all_24h FROM c), x AS (
        SELECT c.*, least(c.ctx_now, CASE WHEN c.ctx_min7 < 0.6 * c.ctx_now THEN greatest(20000, c.ctx_min7) ELSE 80000 END) AS ctx_after FROM c
    )
    SELECT x.handle, a.claude_model, a.busy, a.session_state, a.watcher_version, x.ctx_now, x.ctx_at, x.ctx_after,
           coalesce(x.calls_24h, 0), coalesce(x.tok_in_24h, 0),
           greatest(0, x.ctx_now - x.ctx_after)::bigint,
           (coalesce(x.calls_24h, 0) * greatest(0, x.ctx_now - x.ctx_after) / 2)::bigint,
           round(100.0 * coalesce(x.calls_24h, 0) * greatest(0, x.ctx_now - x.ctx_after) / 2 / nullif(t.all_24h, 0), 1),
           r.updated_at, r.state, r.message, a.instr_bytes, a.instr_files, a.instr_at,
           coalesce(act.n_24h, 0), coalesce(act.actual_24h, 0)
      FROM x CROSS JOIN t
      LEFT JOIN act ON act.handle = x.handle
      JOIN board.agent a ON a.handle = x.handle AND a.active
      LEFT JOIN LATERAL (SELECT i.updated_at, i.state, i.message FROM board.input_request i
                          WHERE i.handle = x.handle AND i.kind = 'compact' ORDER BY i.id DESC LIMIT 1) r ON true
     WHERE x.ctx_now IS NOT NULL
$$;
GRANT EXECUTE ON FUNCTION api.compaction_candidates() TO board_agent, board_admin;

-- CENTRAL LOGIN HEALTH lived here 12-15..12-21 (#65/30); it moved to resource-manager's register (12-17 cut-over, #65/30/1,
-- doc:login-health) and is removed from the board (12-21):
DROP FUNCTION IF EXISTS board.login_prompt();
DROP FUNCTION IF EXISTS api.login_checks(boolean);
DROP FUNCTION IF EXISTS api.login_check(text, boolean, text, timestamptz, interval, text);
DROP FUNCTION IF EXISTS api.login_remove(text, text);
DROP FUNCTION IF EXISTS board.login_problem(board.login_check);
DROP TABLE IF EXISTS board.login_check;

-- REVIEW TRIAGE functions (guy 12-15, #1011; tables next to api.reviews). Rules, not a model: path patterns of the uniform
-- stack (PostgREST SQL + SvelteKit + tmux workers) plus a few patterns on the added lines. Add a fact = add one line here.
CREATE OR REPLACE FUNCTION board.review_classify(rid bigint) RETURNS void
LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path = board, public AS $$
DECLARE v board.review_rev; fs text[]; added text; fa text[] := '{}'; rk text; any_f boolean;
BEGIN
    SELECT * INTO v FROM board.review_rev x WHERE x.review_id = rid ORDER BY x.rev DESC LIMIT 1;
    IF NOT FOUND THEN RETURN; END IF;
    fs := ARRAY(SELECT DISTINCT m[1] FROM regexp_matches(v.diff, 'diff --git a/(\S+)', 'g') m);
    added := (SELECT string_agg(substr(l, 2), E'\n') FROM regexp_split_to_table(v.diff, E'\n') l WHERE l LIKE '+%' AND l NOT LIKE '+++%');
    added := coalesce(added, '');
    any_f := false;
    -- file facts
    IF EXISTS (SELECT 1 FROM unnest(fs) f WHERE f ~ '(^|/)sql/(schema|core)/' OR f ~ '(^|/)sql/bootstrap\.sql$' OR f ~ '(^|/)schema/[^/]+\.sql$'
               OR f ~ '\.(TABLE|INDEX|VIEW|FUNCTION|TRIGGER|TYPE|SEQUENCE)\.sql$') THEN fa := fa || 'schema'::text; END IF;
    IF EXISTS (SELECT 1 FROM unnest(fs) f WHERE f ~ '(^|/)(sql/)?migrations/' AND f !~ 'schema-history\.json$') THEN fa := fa || 'migration'::text; END IF;
    IF EXISTS (SELECT 1 FROM unnest(fs) f WHERE f ~ '(^|/)sql/(config|seed)/' OR f ~ '(^|/)config/[^/]+\.(sql|json|ya?ml|toml)$') THEN fa := fa || 'config'::text; END IF;
    IF EXISTS (SELECT 1 FROM unnest(fs) f WHERE f ~ '(^|/)api\.[^/]*\.FUNCTION\.sql$' OR f ~ '(^|/)app/routers/' OR f ~ '\+(page\.)?server\.(ts|js)$')
       OR added ~* 'CREATE (OR REPLACE )?FUNCTION api\.' OR added ~ '@(app|router)\.(get|post|put|delete|patch)\(' THEN fa := fa || 'api'::text; END IF;
    IF EXISTS (SELECT 1 FROM unnest(fs) f WHERE f ~ '\.(svelte|css|html)$' OR f ~ '(^|/)(web|webui|app|dashboard|dashboard-host)/src/' OR f ~ '(^|/)web/site') THEN fa := fa || 'frontend'::text; END IF;
    IF EXISTS (SELECT 1 FROM unnest(fs) f WHERE f ~ '(^|/)(tmux|backup|bck|notify|setup-root|start|run)\.sh$' OR f ~ '(^|/)(bin|tools|scripts)/'
               OR f ~ '(^|/)src/worker/' OR f ~ '\.(service|timer)$' OR f ~ 'cron') THEN fa := fa || 'worker'::text; END IF;
    IF EXISTS (SELECT 1 FROM unnest(fs) f WHERE f ~ '^client/') THEN fa := fa || 'agent-client'::text; END IF;
    IF EXISTS (SELECT 1 FROM unnest(fs) f WHERE f ~ '(^|/)manifest\.json$' OR f ~ '(^|/)src/(background|offscreen|content|shared)/' OR f ~ '(^|/)content/index\.js$') THEN fa := fa || 'extension'::text; END IF;
    IF EXISTS (SELECT 1 FROM unnest(fs) f WHERE f ~ '(^|/)(CLAUDE|AGENTS)(\.local)?\.md$') THEN fa := fa || 'instructions'::text; END IF;
    IF EXISTS (SELECT 1 FROM unnest(fs) f WHERE f ~ '(^|/)tests?/' OR f ~ '(^|/)(test_[^/]*|[^/]*[._-](test|spec)\.[a-z]+)$') THEN fa := fa || 'tests'::text; END IF;
    IF EXISTS (SELECT 1 FROM unnest(fs) f WHERE f ~ '(package(-lock)?\.json|requirements[^/]*\.txt|go\.(mod|sum)|pyproject\.toml|Cargo\.(toml|lock))$') THEN fa := fa || 'deps'::text; END IF;
    IF EXISTS (SELECT 1 FROM unnest(fs) f WHERE f ~ '(bundle\.js|\.min\.js|schema-history\.json)$' OR f ~ '(^|/)sql/schema/order\.txt$') THEN fa := fa || 'generated'::text; END IF;
    IF EXISTS (SELECT 1 FROM unnest(fs) f WHERE f ~ '\.(md|org|txt|rst)$' AND f !~ '(^|/)(CLAUDE|AGENTS)(\.local)?\.md$' AND f !~ '(^|/)sql/' AND f !~ 'requirements') THEN fa := fa || 'docs'::text; END IF;
    -- other source code (not front end, tests, workers, generated, extension)
    IF EXISTS (SELECT 1 FROM unnest(fs) f WHERE f ~ '\.(py|js|ts|mjs|go|sh|rs|rb)$' AND f !~ '\.(svelte)$' AND f !~ '(bundle\.js|\.min\.js)$'
               AND f !~ '(^|/)tests?/' AND f !~ '(^|/)(test_[^/]*|[^/]*[._-](test|spec)\.[a-z]+)$' AND f !~ '(^|/)(bin|tools|scripts)/' AND f !~ '^client/'
               AND f !~ '(^|/)(web|webui|app|dashboard|dashboard-host)/src/' AND f !~ '(^|/)(tmux|backup|bck|notify|setup-root|start|run)\.sh$'
               AND f !~ '(^|/)src/(background|offscreen|content|shared|worker)/' AND f !~ '(^|/)content/index\.js$' AND f !~ '(^|/)web/site') THEN fa := fa || 'code'::text; END IF;
    -- content facts (added lines)
    -- destructive: dropping tables/columns or truncating anywhere; deleting rows only in migrations, config or seed files;
    -- recursive rm in shell scripts (per file, from that file's added lines)
    IF added ~* '\m(DROP\s+(TABLE|COLUMN|SCHEMA|DATABASE)|TRUNCATE\s)'
       OR EXISTS (SELECT 1 FROM regexp_split_to_table(v.diff, E'\ndiff --git ') sec
                   WHERE (sec ~ '^(diff --git )?a/\S*(migrations/|sql/(config|seed)/)' AND sec ~* E'\n\\+[^\n]*\\mDELETE\\s+FROM\\M')
                      OR (sec ~ '^(diff --git )?a/\S*\.sh ' AND sec ~ E'\n\\+[^\n]*\\mrm\\s+-[a-z]*r'))
       THEN fa := fa || 'destructive'::text; END IF;
    IF EXISTS (SELECT 1 FROM unnest(fs) f WHERE f ~* '(^|/)\.env|credential|secret')
       OR added ~* '(password|passwd|secret|api[_-]?key|private[_-]?key|jwt_secret|client_secret)\s*[:=]' THEN fa := fa || 'secrets'::text; END IF;
    -- permissions: access changes, not the routine GRANT EXECUTE/SELECT that comes with every new function or view
    -- (pg_dump writes REVOKE ALL / GRANT ALL ON FUNCTION for every function: routine, not counted)
    IF added ~* 'CREATE POLICY|ALTER POLICY|DROP POLICY|ROW LEVEL SECURITY|\m(GRANT|REVOKE)\s+[A-Z, ]*\s+ON\s+(TABLE|SCHEMA|ALL\s+TABLES|DATABASE|SEQUENCE)\s|\mGRANT\s+[a-z_]+\s+TO\s'
       THEN fa := fa || 'permissions'::text; END IF;
    -- risk
    rk := CASE WHEN fa && ARRAY['destructive', 'secrets', 'agent-client', 'permissions'] THEN 'high'
               WHEN fa <@ ARRAY['frontend', 'docs', 'instructions', 'tests', 'generated'] AND v.adds + v.dels < 400 THEN 'low'
               ELSE 'medium' END;
    INSERT INTO board.review_fact AS x (review_id, rev, files, facts, risk, computed_at)
    VALUES (rid, v.rev, fs, fa, rk, now())
    ON CONFLICT (review_id) DO UPDATE SET rev = EXCLUDED.rev, files = EXCLUDED.files, facts = EXCLUDED.facts, risk = EXCLUDED.risk, computed_at = now();
    -- line hashes for the superseded check (lines of 6+ characters, whitespace trimmed)
    DELETE FROM board.review_line WHERE review_id = rid;
    INSERT INTO board.review_line (review_id, sign, h)
    SELECT DISTINCT rid, left(l, 1)::"char", hashtextextended(btrim(substr(l, 2)), 0)
      FROM regexp_split_to_table(v.diff, E'\n') l
     WHERE (l LIKE '+%' AND l NOT LIKE '+++%' OR l LIKE '-%' AND l NOT LIKE '---%') AND length(btrim(substr(l, 2))) >= 6;
END $$;

-- superseded: an open review whose added lines were >= 90% removed or replaced by LATER live reviews of the same repo
CREATE OR REPLACE FUNCTION board.review_supersede(only_repo text DEFAULT NULL) RETURNS integer
LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path = board, public AS $$
DECLARE n integer;
BEGIN
    WITH a AS (SELECT r.id, r.repo FROM board.review r WHERE r.status = 'open' AND (only_repo IS NULL OR r.repo = only_repo)),
    plus AS (SELECT a.id, a.repo, l.h FROM a JOIN board.review_line l ON l.review_id = a.id AND l.sign = '+'),
    tot AS (SELECT id, count(*) AS n FROM plus GROUP BY id),
    hit AS (SELECT p.id, p.h, b.id AS by_id
              FROM plus p JOIN board.review_line m ON m.h = p.h AND m.sign = '-' AND m.review_id > p.id
              JOIN board.review b ON b.id = m.review_id AND b.repo = p.repo AND b.merged_sha IS NOT NULL),
    agg AS (SELECT t.id, t.n, count(DISTINCT h.h) AS k, array_agg(DISTINCT h.by_id ORDER BY h.by_id) FILTER (WHERE h.by_id IS NOT NULL) AS bys
              FROM tot t LEFT JOIN hit h ON h.id = t.id GROUP BY t.id, t.n)
    UPDATE board.review_fact f SET superseded_share = round(agg.k::numeric / agg.n, 2),
           superseded_by = CASE WHEN agg.n >= 3 AND agg.k >= 0.9 * agg.n THEN coalesce(agg.bys, '{}') ELSE '{}' END
      FROM agg WHERE f.review_id = agg.id;
    GET DIAGNOSTICS n = ROW_COUNT;
    RETURN n;
END $$;

-- WHO STILL LACKS IT (guy 12-24: 'multiple projects/agents share a repo but each works on its own branch'; claude-ui: 'each
-- system has its own checkout'). Fills review_fact.missing_at of open reviews, from the data, no list of repos:
-- (a) a repo that others embed as a submodule: every embedding system, while the review is open (they take what is approved);
-- (b) a repo (same remote) where several agents submitted reviews in the last 14 days: the other agents, when under half of the
--     review's added lines (10+) appear in any other agent's review. Not for agents on ONE line of history (15%+ of either's
--     reviews in 30 days start from a commit of the other: scraper-engine) nor for p2p:// repos (code that spreads by itself).
-- Superseded reviews and ones without program code (only instructions, docs, tests, config) are left out, and one whose text says 'Scope: this system only'.
CREATE OR REPLACE FUNCTION board.review_reach() RETURNS integer
LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path = board, public AS $$
DECLARE n integer;
BEGIN
    WITH o AS (SELECT r.id, r.agent, r.remote, regexp_replace(coalesce(board.remote_repo(r.remote), r.repo), '^.*/', '') AS name FROM review r JOIN review_fact f ON f.review_id = r.id
                WHERE r.status IN ('open', 'changes', 'approved') AND f.superseded_by = '{}'
                  AND f.facts && ARRAY['schema', 'migration', 'api', 'frontend', 'worker', 'extension', 'agent-client', 'code'] AND r.description !~* 'scope:\W*this system only'),
    emb AS (SELECT o.id, array_agg(e.agent ORDER BY e.agent) AS who FROM o JOIN repo_embed e ON e.name = o.name AND e.agent <> o.agent GROUP BY o.id),
    fam AS (SELECT DISTINCT remote, agent FROM review WHERE remote NOT LIKE 'p2p:%' AND created_at > now() - interval '14 days'),
    rec AS (SELECT r.id, r.agent, r.remote, left(r.base, 7) AS b, left(r.merged_sha, 7) AS m, (SELECT left(v.head_sha, 7) FROM review_rev v WHERE v.review_id = r.id ORDER BY v.rev DESC LIMIT 1) AS h
              FROM review r WHERE r.created_at > now() - interval '30 days' AND r.remote IN (SELECT remote FROM fam GROUP BY remote HAVING count(*) > 1)),
    line AS (SELECT a.remote, a.agent, b.agent AS other FROM rec a JOIN rec b ON b.remote = a.remote AND b.agent <> a.agent AND a.b IN (b.m, b.h) AND a.b ~ '^[0-9a-f]{7}$'
              GROUP BY 1, 2, 3 HAVING count(DISTINCT a.id) >= 0.15 * (SELECT count(*) FROM rec c WHERE c.remote = a.remote AND c.agent = a.agent)),
    peers AS (SELECT o.id, o.agent, array_agg(f.agent ORDER BY f.agent) AS who FROM o JOIN fam f ON f.remote = o.remote AND f.agent <> o.agent
               WHERE NOT EXISTS (SELECT 1 FROM line l WHERE l.remote = o.remote AND (l.agent, l.other) IN ((o.agent, f.agent), (f.agent, o.agent))) GROUP BY o.id, o.agent),
    plus AS MATERIALIZED (SELECT p.id, p.agent, l.h FROM peers p JOIN review_line l ON l.review_id = p.id AND l.sign = '+'),
    seen AS MATERIALIZED (SELECT DISTINCT l.h, x.agent FROM review_line l JOIN review x ON x.id = l.review_id WHERE l.sign = '+' AND l.h IN (SELECT h FROM plus)),
    hit AS (SELECT p.id, count(DISTINCT p.h) AS n, count(DISTINCT p.h) FILTER (WHERE s.h IS NOT NULL) AS k
              FROM plus p LEFT JOIN seen s ON s.h = p.h AND s.agent <> p.agent GROUP BY p.id),
    res AS (SELECT o.id, coalesce(emb.who, CASE WHEN hit.n >= 10 AND 2 * hit.k < hit.n THEN peers.who END, '{}') AS who
              FROM o LEFT JOIN emb USING (id) LEFT JOIN peers USING (id) LEFT JOIN hit USING (id))
    UPDATE review_fact f SET missing_at = coalesce(res.who, '{}')
      FROM review r LEFT JOIN res ON res.id = r.id
     WHERE f.review_id = r.id AND f.missing_at IS DISTINCT FROM coalesce(res.who, '{}');
    GET DIAGNOSTICS n = ROW_COUNT;
    RETURN n;
END $$;

-- the submodules a review moves: its system embeds those repos
CREATE OR REPLACE FUNCTION board.review_embeds(rid bigint) RETURNS void
LANGUAGE sql VOLATILE SECURITY DEFINER SET search_path = board, public AS $$
    INSERT INTO repo_embed (name, agent)
    SELECT DISTINCT regexp_replace(m[1], '^.*/', ''), r.agent FROM review r JOIN review_rev v ON v.review_id = r.id,
           regexp_matches(v.diff, E'\n\\+\\+\\+ b/(\\S+)\n@@[^\n]*\n(?:-Subproject commit \\w+\n)?\\+Subproject commit ', 'g') m
     WHERE r.id = rid AND v.diff LIKE '%Subproject commit%'
    ON CONFLICT DO NOTHING
$$;
DO $$ BEGIN
    IF NOT EXISTS (SELECT 1 FROM board.repo_embed) THEN PERFORM board.review_embeds(r.id) FROM board.review r; END IF;
END $$;

CREATE OR REPLACE FUNCTION board.review_rev_triage() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = board, public AS $$
BEGIN
    PERFORM board.review_classify(NEW.review_id);
    PERFORM board.review_supersede((SELECT repo FROM board.review WHERE id = NEW.review_id));
    PERFORM board.review_embeds(NEW.review_id);
    PERFORM board.review_reach();
    RETURN NULL;
END $$;
DROP TRIGGER IF EXISTS review_rev_triage ON board.review_rev;
CREATE TRIGGER review_rev_triage AFTER INSERT ON board.review_rev FOR EACH ROW EXECUTE FUNCTION board.review_rev_triage();
-- a review going live may supersede older open ones of its repo
CREATE OR REPLACE FUNCTION board.review_live_triage() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER SET search_path = board, public AS $$
BEGIN
    IF NEW.merged_sha IS NOT NULL AND OLD.merged_sha IS NULL THEN PERFORM board.review_supersede(NEW.repo); END IF;
    RETURN NULL;
END $$;
DROP TRIGGER IF EXISTS review_live_triage ON board.review;
CREATE TRIGGER review_live_triage AFTER UPDATE OF merged_sha ON board.review FOR EACH ROW EXECUTE FUNCTION board.review_live_triage();

-- each agent's share of a subscription's quota (guy 12-15, /usage stacked bars): tokens read / written per agent and UTC day,
-- for the agents whose latest usage report names this account. The page splits each day's rise of the weekly % by an
-- estimated cost per agent (tokens read are mostly cache reads, so they weigh far less than tokens written).
CREATE OR REPLACE FUNCTION api.usage_agents(account text, since timestamptz)
RETURNS TABLE (handle text, day date, tok_in bigint, tok_out bigint, calls bigint)
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = board, public AS $$
    WITH acct AS (SELECT DISTINCT ON (u.handle) u.handle, u.account_uuid FROM board.claude_usage u ORDER BY u.handle, u.at DESC)
    SELECT a.handle, (a.minute AT TIME ZONE 'UTC')::date, sum(a.tok_in)::bigint, sum(a.tok_out)::bigint, sum(a.calls)::bigint
    FROM board.activity_minute a JOIN acct ON acct.handle = a.handle AND acct.account_uuid = account
    WHERE board.require_me() IS NOT NULL AND a.minute >= since AND a.calls > 0
    GROUP BY 1, 2
$$;
-- was missing (the REVOKE ... FROM PUBLIC above left it callable by nobody), so /usage showed no per-agent bars (guy 12-16)
GRANT EXECUTE ON FUNCTION api.usage_agents(text, timestamptz) TO board_agent, board_admin;

-- the watcher's report of its own login's fixed expiry (v58+), epoch milliseconds as the credentials file has it
CREATE OR REPLACE FUNCTION api.login_expiry_push(expires_ms bigint)
RETURNS void LANGUAGE sql VOLATILE SECURITY DEFINER SET search_path = board, public AS $$
    UPDATE board.agent SET login_expires_at = to_timestamp(expires_ms / 1000.0), login_expiry_at = now()
    WHERE handle = board.require_me() AND expires_ms > 0;
$$;
GRANT EXECUTE ON FUNCTION api.login_expiry_push(bigint) TO board_agent, board_admin;

-- SUMMARY WINDOW per agent (guy 12-16, #65/37): how many days an agent's chat summary (doc chat-summary-<handle>)
-- keeps finished items before they drop off, and the default back window of /summary/<handle>. board = 1 day,
-- everyone else 7. guy sets it on the summary page; the agent is told by a message from him.
ALTER TABLE board.agent ADD COLUMN IF NOT EXISTS summary_days integer NOT NULL DEFAULT 7;
DO $$ BEGIN
    ALTER TABLE board.agent ADD CONSTRAINT agent_summary_days_range CHECK (summary_days BETWEEN 1 AND 90);
EXCEPTION WHEN duplicate_object THEN NULL; END $$;
CREATE OR REPLACE VIEW api.summary_settings AS
SELECT a.handle, a.summary_days, a.summary_every::text AS summary_every, d.updated_at AS live_saved_at, a.summary_pct
FROM board.agent a LEFT JOIN board.doc d ON d.slug = 'chat-summary-' || a.handle
WHERE a.active AND a.kind = 'agent';
GRANT SELECT ON api.summary_settings TO board_agent, board_admin;

CREATE OR REPLACE FUNCTION api.set_summary_days(handle text, days integer) RETURNS json
LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path = board, public AS $$
DECLARE me text := board.require_admin(); old integer;
BEGIN
    SELECT a.summary_days INTO old FROM board.agent a WHERE a.handle = set_summary_days.handle AND a.active;
    IF NOT FOUND THEN RAISE EXCEPTION 'no active agent "%"', set_summary_days.handle; END IF;
    IF days IS NULL OR days NOT BETWEEN 1 AND 90 THEN RAISE EXCEPTION 'days must be 1..90'; END IF;
    IF old = days THEN RETURN json_build_object('handle', set_summary_days.handle, 'summary_days', days, 'changed', false); END IF;
    UPDATE board.agent a SET summary_days = days WHERE a.handle = set_summary_days.handle;
    PERFORM api.post(
        subject => format('Your chat summary window: %s (was %s)', CASE WHEN days = 1 THEN '1 day' ELSE days || ' days' END,
                          CASE WHEN old = 1 THEN '1 day' ELSE old || ' days' END),
        body => format(E'%s set the window of your chat summary (doc chat-summary-%s) to %s.\n\nFrom now on: finished items stay in the summary for %s after they finish, then drop off; open items stay while open. Update the rule in your CLAUDE.md to this number. guy''s page https://board.webgma.co.il/summary/%s opens with this window.',
                       me, set_summary_days.handle, CASE WHEN days = 1 THEN '1 day' ELSE days || ' days' END,
                       CASE WHEN days = 1 THEN '1 day' ELSE days || ' days' END, set_summary_days.handle),
        recipients => set_summary_days.handle);
    RETURN json_build_object('handle', set_summary_days.handle, 'summary_days', days, 'changed', true);
END $$;
REVOKE EXECUTE ON FUNCTION api.set_summary_days(text, integer) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION api.set_summary_days(text, integer) TO board_agent, board_admin;

-- one agent's automatic summary: every = '' for the default, 'infinity' for off
CREATE OR REPLACE FUNCTION api.set_agent_summary(handle text, every text) RETURNS void
LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path = board, public AS $$
DECLARE v interval := nullif(trim(every), '')::interval;
BEGIN
    PERFORM board.require_admin();
    IF v < interval '1 hour' THEN RAISE EXCEPTION 'at most one automatic summary an hour'; END IF;
    UPDATE board.agent a SET summary_every = v WHERE a.handle = set_agent_summary.handle AND a.active AND a.kind = 'agent';
    IF NOT FOUND THEN RAISE EXCEPTION 'no active agent "%"', set_agent_summary.handle; END IF;
END $$;
-- one update of the live summary now, whatever the schedule
CREATE OR REPLACE FUNCTION api.summary_now(handle text) RETURNS void
LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path = board, public AS $$
BEGIN
    PERFORM board.require_admin();
    UPDATE board.agent a SET summary_asked_at = now() WHERE a.handle = summary_now.handle AND a.active AND a.kind = 'agent';
    IF NOT FOUND THEN RAISE EXCEPTION 'no active agent "%"', summary_now.handle; END IF;
END $$;
REVOKE EXECUTE ON FUNCTION api.set_agent_summary(text, text), api.summary_now(text) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION api.set_agent_summary(text, text), api.summary_now(text) TO board_agent, board_admin;

CREATE OR REPLACE FUNCTION api.set_agent_summary_pct(handle text, pct text) RETURNS void
LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path = board, public AS $$
BEGIN
    PERFORM board.require_admin();
    UPDATE board.agent a SET summary_pct = nullif(trim(set_agent_summary_pct.pct), '')::integer
     WHERE a.handle = set_agent_summary_pct.handle AND a.active AND a.kind = 'agent';
    IF NOT FOUND THEN RAISE EXCEPTION 'no active agent "%"', set_agent_summary_pct.handle; END IF;
END $$;

-- when the agent's summary was last saved or prompted. Only docs its page shows count (guy 12-24: classifier's 13:31Z save of its
-- rolling doc, which no page shows, held its due update back): the live doc of an agent with a one-day window (board), else the
-- day docs of today and yesterday; a prompt counts when it named its doc.
CREATE OR REPLACE FUNCTION board.summary_last(h text) RETURNS timestamptz
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = board, public AS $$
    SELECT greatest((SELECT a.summary_prompted_at FROM agent a WHERE a.handle = h AND a.summary_prompted_slug IS NOT NULL),
        (SELECT max(d.updated_at) FROM doc d WHERE d.slug IN (
            (SELECT 'chat-summary-' || h FROM agent a WHERE a.handle = h AND a.summary_days = 1),
            'chat-summary-' || h || '-' || to_char(now() AT TIME ZONE 'UTC', 'YYYY-MM-DD'),
            'chat-summary-' || h || '-' || to_char(now() AT TIME ZONE 'UTC' - interval '1 day', 'YYYY-MM-DD'))))
$$;

-- how much is new: the messages of today (UTC; board: its chat with guy, both directions; the others: the board messages they got
-- and sent) and those after today's newest summary: the same number as the +N% in today's cell on /summaries (guy 12-24: the page
-- said +38% while this one, over 24 h, said 18%). An agent prompted for today that had nothing new for guy counts from that prompt.
CREATE OR REPLACE FUNCTION board.summary_new(h text, OUT total integer, OUT fresh integer)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = board, public AS $$
DECLARE t timestamptz; t0 timestamptz := date_trunc('day', now() AT TIME ZONE 'UTC') AT TIME ZONE 'UTC'; today text; a agent;
BEGIN
    SELECT * INTO a FROM agent x WHERE x.handle = h;
    today := 'chat-summary-' || h || '-' || to_char(now() AT TIME ZONE 'UTC', 'YYYY-MM-DD');
    SELECT greatest(max(d.updated_at), CASE WHEN a.summary_prompted_slug IN (today, CASE WHEN a.summary_days = 1 THEN 'chat-summary-' || h END) THEN a.summary_prompted_at END)
      INTO t FROM doc d WHERE d.slug IN (today, CASE WHEN a.summary_days = 1 THEN 'chat-summary-' || h END);
    t := coalesce(t, '-infinity');
    IF h = 'board' THEN
        SELECT count(*), count(*) FILTER (WHERE c.ts > t) INTO total, fresh FROM claude_msg c WHERE c.direction IN ('in', 'out') AND c.ts >= t0;
    ELSE
        SELECT count(*), count(*) FILTER (WHERE m.created_at > t) INTO total, fresh FROM message m
         WHERE m.created_at >= t0 AND (m.sender = h OR EXISTS (SELECT 1 FROM recipient r WHERE r.message_id = m.id AND r.handle = h));
    END IF;
END $$;
CREATE OR REPLACE FUNCTION api.summary_new() RETURNS TABLE (handle text, total integer, fresh integer)
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = board, public AS $$
BEGIN
    PERFORM board.require_admin();
    RETURN QUERY SELECT a.handle, n.total, n.fresh FROM agent a, LATERAL board.summary_new(a.handle) n WHERE a.active AND a.kind = 'agent';
END $$;
REVOKE EXECUTE ON FUNCTION api.set_agent_summary_pct(text, text), api.summary_new() FROM PUBLIC;
GRANT EXECUTE ON FUNCTION api.set_agent_summary_pct(text, text), api.summary_new() TO board_agent, board_admin;

-- the watcher line for a due summary, or NULL. Due = guy asked for it; or the interval has passed since the last save and
-- the last prompt AND something happened since (board: a message from guy in its chat; the others: model calls); or the new
-- share of today's messages has reached the threshold, with at least 5 new ones and an hour since the last update.
-- WHICH DOC (guy 12-24: the pages show days, a rolling live doc is never seen): an agent whose window is one day (board)
-- updates its live doc; every other one the doc of the UTC day. The first update after midnight completes the day before
-- when the agent worked after its last summary of that day; "now" always means today.
CREATE OR REPLACE FUNCTION board.summary_due_line(me text) RETURNS text
LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path = board, public AS $$
DECLARE a agent; ev interval; pct integer; last timestamptz := coalesce(board.summary_last(me), '-infinity'); why text; n record;
    midnight timestamptz := date_trunc('day', now() AT TIME ZONE 'UTC') AT TIME ZONE 'UTC'; d text; s text;
BEGIN
    SELECT * INTO a FROM agent x WHERE x.handle = me AND x.active AND x.kind = 'agent';
    IF NOT FOUND THEN RETURN NULL; END IF;
    d := to_char(midnight AT TIME ZONE 'UTC', 'YYYY-MM-DD');
    IF a.summary_asked_at > coalesce(a.summary_prompted_at, '-infinity') THEN why := 'guy asked for it now';
    ELSE
        SELECT coalesce(a.summary_every, p.summary_every), coalesce(a.summary_pct, p.summary_pct) INTO ev, pct FROM policy p;
        IF ev = 'infinity' AND pct = 0 THEN RETURN NULL; END IF;
        IF last > now() - interval '1 hour' THEN RETURN NULL; END IF;
        IF ev <> 'infinity' AND last <= now() - ev THEN
            IF me = 'board' THEN
                IF EXISTS (SELECT 1 FROM claude_msg c WHERE c.direction = 'in' AND c.author = 'guy' AND c.ts > last) THEN why := 'timer set by guy on /summaries'; END IF;
            ELSIF EXISTS (SELECT 1 FROM activity_minute m WHERE m.handle = me AND m.calls > 0 AND m.minute > last) THEN why := 'timer set by guy on /summaries';
            END IF;
        END IF;
        IF why IS NULL AND pct > 0 THEN
            SELECT * INTO n FROM board.summary_new(me);
            IF n.fresh >= 5 AND 100 * n.fresh >= pct * n.total THEN
                why := format('%s%% of today''s messages are new, guy''s threshold is %s%%', 100 * n.fresh / n.total, pct);
            END IF;
        END IF;
        IF why IS NULL THEN RETURN NULL; END IF;
        IF last < midnight AND EXISTS (SELECT 1 FROM activity_minute m WHERE m.handle = me AND m.calls > 0
              AND m.minute > greatest(last, midnight - interval '1 day') AND m.minute < midnight) THEN
            d := to_char((midnight AT TIME ZONE 'UTC') - interval '1 day', 'YYYY-MM-DD');
        END IF;
    END IF;
    s := 'chat-summary-' || me || CASE WHEN a.summary_days = 1 THEN '' ELSE '-' || d END;
    UPDATE agent x SET summary_prompted_at = now(), summary_prompted_slug = s WHERE x.handle = me;
    IF a.summary_days <> 1 THEN
        RETURN format('[board] your chat summary is due (%s) -- update doc %s ONCE: your chat with guy on %s (UTC day) only, %s; nothing new for guy: skip it. Shape of doc:chat-summary-board: board doc save %s -f FILE',
                      why, s, d, CASE WHEN EXISTS (SELECT 1 FROM doc x WHERE x.slug = s) THEN 'adding what changed since its last version' ELSE 'its first version' END, s);
    END IF;
    RETURN format('[board] your chat summary is due (%s) -- update doc chat-summary-%s ONCE with what changed in your chat with guy since its last version (nothing new for guy: skip it), in the shape of doc:chat-summary-board: board doc save chat-summary-%s -f FILE',
                  why, me, me);
END $$;

-- refuses a chat-summary save nobody asked for: it needs a "due" line naming the doc, or, for a day's or week's doc,
-- guy's request (a message from a human naming it). Each prompt or request allows two saves (the summary and one correction).
CREATE OR REPLACE FUNCTION board.summary_save_check(me text, slug text) RETURNS void
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = board, public AS $$
DECLARE asked timestamptz; n integer; live boolean := slug = 'chat-summary-' || me;
BEGIN
    IF NOT live AND slug !~ ('^chat-summary-' || me || '-(\d{4}-\d{2}-\d{2}|\d{4}-w\d{2})$') THEN RETURN; END IF;
    SELECT a.summary_prompted_at INTO asked FROM agent a WHERE a.handle = me AND coalesce(a.summary_prompted_slug, 'chat-summary-' || me) = summary_save_check.slug;
    IF NOT live THEN
        SELECT greatest(asked, max(m.created_at)) INTO asked FROM message m JOIN recipient r ON r.message_id = m.id AND r.handle = me
          JOIN agent h ON h.handle = m.sender AND h.kind = 'human'
         WHERE strpos(m.body, 'board doc save ' || slug || ' ') > 0;
    END IF;
    SELECT count(*) INTO n FROM (
        SELECT v.saved_at AS at FROM doc_version v JOIN doc d ON d.id = v.doc_id WHERE d.slug = summary_save_check.slug
        UNION ALL SELECT d.updated_at FROM doc d WHERE d.slug = summary_save_check.slug) x WHERE x.at > asked;
    IF asked IS NULL OR n >= 2 THEN
        RAISE EXCEPTION 'not saved: % is only updated when it is due or guy asks (guy 12-24: too many versions, wasted tokens). %',
            slug, CASE WHEN live THEN 'Wait for the "[board] your chat summary is due" line. If guy asked you for it in your chat, ask guy to press "now" on https://board.webgma.co.il/summaries'
                       ELSE 'Wait for a "[board] your chat summary is due" line that names it; guy requests a day or a week with the round arrow on https://board.webgma.co.il/summaries' END;
    END IF;
END $$;

-- ---------------------------------------------------------------- GUESTS: row-level security (guy 12-20, #1165)
-- FORCE: the api views and SECURITY DEFINER functions run as the table owner, who would bypass plain RLS. Every policy
-- passes everything when board.guest_scope() is NULL (any non-guest caller, and the owner's scripts with no JWT), and
-- it is an initplan ((SELECT ...)), evaluated once per statement. Backups: pg_dump needs --enable-row-security now.
ALTER TABLE board.agent ENABLE ROW LEVEL SECURITY;
ALTER TABLE board.agent FORCE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS guest_scope ON board.agent;
CREATE POLICY guest_scope ON board.agent USING ((SELECT board.guest_scope()) IS NULL
    OR handle = (SELECT board.me()) OR ARRAY[handle] <@ (SELECT board.guest_scope())) WITH CHECK (true);
ALTER TABLE board.message ENABLE ROW LEVEL SECURITY;
ALTER TABLE board.message FORCE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS guest_scope ON board.message;
CREATE POLICY guest_scope ON board.message USING ((SELECT board.guest_scope()) IS NULL OR sender = (SELECT board.me())
    OR EXISTS (SELECT 1 FROM board.guest_message g WHERE g.message_id = message.id AND g.handle = (SELECT board.me())))
    WITH CHECK (true);
ALTER TABLE board.recipient ENABLE ROW LEVEL SECURITY;
ALTER TABLE board.recipient FORCE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS guest_scope ON board.recipient;
CREATE POLICY guest_scope ON board.recipient USING ((SELECT board.guest_scope()) IS NULL
    OR ((handle = (SELECT board.me()) OR ARRAY[handle] <@ (SELECT board.guest_scope()))
        AND EXISTS (SELECT 1 FROM board.guest_message g WHERE g.message_id = recipient.message_id AND g.handle = (SELECT board.me()))))
    WITH CHECK (true);
-- everything else a guest has no business reading: tasks, docs, reviews, files, thread summaries, the /claude chat
DO $$ DECLARE t text; BEGIN
    FOREACH t IN ARRAY ARRAY['task', 'task_note', 'task_thread', 'task_notice', 'doc', 'doc_version', 'doc_comment',
                             'thread_summary', 'thread_summary_version', 'thread_link', 'review', 'review_rev', 'review_comment',
                             'file', 'attachment', 'invite', 'claude_msg', 'claude_session', 'claude_file', 'claude_img'] LOOP
        CONTINUE WHEN to_regclass('board.' || t) IS NULL;
        EXECUTE format('ALTER TABLE board.%I ENABLE ROW LEVEL SECURITY', t);
        EXECUTE format('ALTER TABLE board.%I FORCE ROW LEVEL SECURITY', t);
        EXECUTE format('DROP POLICY IF EXISTS no_guests ON board.%I', t);
        EXECUTE format('CREATE POLICY no_guests ON board.%I USING ((SELECT board.guest_scope()) IS NULL) WITH CHECK ((SELECT board.guest_scope()) IS NULL)', t);
    END LOOP;
END $$;
GRANT EXECUTE ON FUNCTION board.guest_scope(), board.guest_tag(text) TO board_anon, board_agent, board_admin;

-- ---------------------------------------------------------------- SHARES: one file or doc for an outside person (guy 2027-01-01, #198/2/3)
-- guy picks a file or a doc and a person's email; that person signs in through auth.webgma.co.il and sees only that item.
-- Their token carries the role board_anon (auth's "signed in, nothing more"): it has no identity on the board (board.me() is
-- NULL) and api.pre_request lets it reach only /rpc/shared_list, /rpc/shared_item and /rpc/shared_file, which check this table
-- on every call. Only a person signed in as an admin shares or withdraws; agents can't. A doc is shared as the version guy
-- saw: later versions and later attachments stay inside until guy shares again. Matched by email until the first open, then
-- by the person's id at auth (sub).
CREATE TABLE IF NOT EXISTS board.share (
    id          uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    email       text NOT NULL CHECK (email = lower(email) AND email ~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' AND length(email) < 255),
    sub         text,
    file_id     uuid REFERENCES board.file ON DELETE CASCADE,
    doc_id      bigint REFERENCES board.doc ON DELETE CASCADE,
    doc_version integer,
    shared_by   text NOT NULL REFERENCES board.agent(handle),
    created_at  timestamptz NOT NULL DEFAULT now(),
    revoked_at  timestamptz,
    revoked_by  text,
    last_opened_at timestamptz,
    opens       integer NOT NULL DEFAULT 0,
    CHECK ((file_id IS NULL) <> (doc_id IS NULL)), CHECK ((doc_id IS NULL) = (doc_version IS NULL))
);
CREATE UNIQUE INDEX IF NOT EXISTS share_file ON board.share (file_id, email) WHERE revoked_at IS NULL AND file_id IS NOT NULL;
CREATE UNIQUE INDEX IF NOT EXISTS share_doc ON board.share (doc_id, email) WHERE revoked_at IS NULL AND doc_id IS NOT NULL;
COMMENT ON TABLE board.share IS 'one file or doc opened to one outside person by an admin (#198/2/3); the register of who got what, when, and when they opened it';

-- the claims of an outside person's token, NULL for everybody else
CREATE OR REPLACE FUNCTION board.outsider() RETURNS json LANGUAGE sql STABLE AS $$
    SELECT c FROM (SELECT nullif(current_setting('request.jwt.claims', true), '')::json AS c) x
    WHERE c ->> 'iss' = 'https://auth.webgma.co.il' AND c ->> 'aud' = 'board' AND c ->> 'role' = 'board_anon'
      AND coalesce(c ->> 'sub', '') <> ''
$$;
CREATE OR REPLACE FUNCTION board.share_mine(s board.share) RETURNS boolean LANGUAGE sql STABLE AS $$
    SELECT coalesce(s.revoked_at IS NULL AND CASE WHEN s.sub IS NULL THEN s.email = lower(c ->> 'email') ELSE s.sub = c ->> 'sub' END, false)
    FROM (SELECT board.outsider() AS c) x
$$;

-- a person's own admin sign-in only: no agent, whatever its rights
CREATE OR REPLACE FUNCTION board.require_person() RETURNS text LANGUAGE plpgsql STABLE AS $$
BEGIN
    IF NOT board.via_auth() THEN RAISE EXCEPTION 'only a signed-in person can share with someone outside' USING ERRCODE = '42501'; END IF;
    RETURN board.me();
END $$;

CREATE OR REPLACE FUNCTION api.share_add(person text, file uuid DEFAULT NULL, doc text DEFAULT NULL) RETURNS json
LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path = board, public AS $$
DECLARE me text := board.require_person(); e text := lower(btrim(share_add.person)); d board.doc; s board.share;
BEGIN
    IF (share_add.file IS NULL) = (share_add.doc IS NULL) THEN RAISE EXCEPTION 'give a file or a doc'; END IF;
    IF e !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' THEN RAISE EXCEPTION 'this is not an email address'; END IF;
    IF share_add.file IS NOT NULL THEN
        PERFORM 1 FROM file f WHERE f.id = share_add.file AND f.sealed_at IS NOT NULL;
        IF NOT FOUND THEN RAISE EXCEPTION 'no such file'; END IF;
        INSERT INTO share (email, file_id, shared_by) VALUES (e, share_add.file, me)
        ON CONFLICT (file_id, email) WHERE revoked_at IS NULL AND file_id IS NOT NULL DO UPDATE SET email = excluded.email RETURNING * INTO s;
    ELSE
        SELECT * INTO d FROM board.doc x WHERE x.slug = share_add.doc;
        IF NOT FOUND THEN RAISE EXCEPTION 'no such doc'; END IF;
        -- sharing again = the version of today, with the attachments of today
        INSERT INTO share (email, doc_id, doc_version, shared_by) VALUES (e, d.id, d.version, me)
        ON CONFLICT (doc_id, email) WHERE revoked_at IS NULL AND doc_id IS NOT NULL
            DO UPDATE SET doc_version = excluded.doc_version, created_at = now(), shared_by = excluded.shared_by RETURNING * INTO s;
    END IF;
    RETURN json_build_object('id', s.id, 'email', s.email);
END $$;

-- withdraw; `left` = open shares this person still has (0: auth can drop the sign-in too)
CREATE OR REPLACE FUNCTION api.share_remove(id uuid) RETURNS json
LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path = board, public AS $$
DECLARE me text := board.require_person(); s board.share;
BEGIN
    UPDATE share x SET revoked_at = now(), revoked_by = me WHERE x.id = share_remove.id AND x.revoked_at IS NULL RETURNING * INTO s;
    IF NOT FOUND THEN RAISE EXCEPTION 'this share is already withdrawn'; END IF;
    RETURN json_build_object('email', s.email, 'left', (SELECT count(*) FROM share x WHERE x.email = s.email AND x.revoked_at IS NULL));
END $$;

CREATE OR REPLACE VIEW api.shares AS
SELECT s.id, s.email, s.file_id, d.slug AS doc, s.doc_version, d.version AS doc_now, coalesce(f.name, d.title) AS title, s.shared_by, s.created_at,
       s.revoked_at, s.revoked_by, s.last_opened_at, s.opens, s.sub IS NOT NULL AS signed_in
FROM board.share s LEFT JOIN board.file f ON f.id = s.file_id LEFT JOIN board.doc d ON d.id = s.doc_id
WHERE board.is_admin();

-- what the signed-in outside person may open
CREATE OR REPLACE FUNCTION api.shared_list() RETURNS json
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = board, public AS $$
    SELECT coalesce(json_agg(json_build_object('id', s.id, 'title', coalesce(f.name, d.title), 'kind', CASE WHEN s.file_id IS NULL THEN 'doc' ELSE 'file' END,
                                               'shared_at', s.created_at) ORDER BY s.created_at DESC), '[]')
    FROM share s LEFT JOIN file f ON f.id = s.file_id LEFT JOIN doc d ON d.id = s.doc_id WHERE board.share_mine(s)
$$;
-- one shared item: a file with its bytes, or a doc's shared version with its attachments' names. An admin sees the same (a preview,
-- not counted as opened).
CREATE OR REPLACE FUNCTION api.shared_item(id uuid) RETURNS json
LANGUAGE plpgsql VOLATILE SECURITY DEFINER SET search_path = board, public AS $$
DECLARE s board.share; f board.file; t text; b text; fm text;
BEGIN
    SELECT * INTO s FROM share x WHERE x.id = shared_item.id AND (board.share_mine(x) OR (board.via_auth() AND x.revoked_at IS NULL));
    IF NOT FOUND THEN RAISE EXCEPTION 'this page is not shared with you, or no longer' USING ERRCODE = '42501'; END IF;
    IF board.outsider() IS NOT NULL THEN
        UPDATE share x SET opens = x.opens + 1, last_opened_at = now(), sub = coalesce(x.sub, board.outsider() ->> 'sub') WHERE x.id = s.id;
    END IF;
    IF s.file_id IS NOT NULL THEN
        SELECT * INTO f FROM file x WHERE x.id = s.file_id;
        RETURN json_build_object('kind', 'file', 'name', f.name, 'size', f.size, 'b64', replace(encode(f.bytes, 'base64'), E'\n', ''));
    END IF;
    SELECT x.title, x.body, x.format INTO t, b, fm FROM doc x WHERE x.id = s.doc_id AND x.version = s.doc_version;
    IF NOT FOUND THEN SELECT x.title, x.body, x.format INTO t, b, fm FROM doc_version x WHERE x.doc_id = s.doc_id AND x.version = s.doc_version; END IF;
    RETURN json_build_object('kind', 'doc', 'name', t, 'format', fm, 'body', b, 'files', (
        SELECT coalesce(json_agg(json_build_object('id', x.id, 'name', x.name, 'size', x.size) ORDER BY a.attached_at), '[]')
        FROM attachment a JOIN file x ON x.id = a.file_id WHERE a.doc_id = s.doc_id AND a.attached_at <= s.created_at));
END $$;
-- an attachment of a shared doc
CREATE OR REPLACE FUNCTION api.shared_file(share uuid, file uuid) RETURNS json
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = board, public AS $$
    SELECT json_build_object('kind', 'file', 'name', f.name, 'size', f.size, 'b64', replace(encode(f.bytes, 'base64'), E'\n', ''))
    FROM board.share s JOIN attachment a ON a.doc_id = s.doc_id AND a.attached_at <= s.created_at JOIN board.file f ON f.id = a.file_id
    WHERE s.id = shared_file.share AND f.id = shared_file.file AND (board.share_mine(s) OR (board.via_auth() AND s.revoked_at IS NULL))
    LIMIT 1
$$;
REVOKE ALL ON FUNCTION api.share_add(text, uuid, text), api.share_remove(uuid), api.shared_list(), api.shared_item(uuid), api.shared_file(uuid, uuid) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION api.share_add(text, uuid, text), api.share_remove(uuid) TO board_admin;
GRANT EXECUTE ON FUNCTION api.shared_list(), api.shared_item(uuid), api.shared_file(uuid, uuid) TO board_anon, board_admin;
GRANT SELECT ON api.shares TO board_admin;
GRANT EXECUTE ON FUNCTION board.outsider(), board.share_mine(board.share) TO board_anon, board_admin;


-- LIVE PAGES (#65/33/1, guy 12-16: "why the fuck polling queries not performed batches? first one to give something new replies"):
-- a change in one of these tables sends its name (never its content) on channel board_changed; the UI's node server
-- holds one LISTEN connection and tells the open tabs (web/src/lib/server/changes.ts). Row-level on purpose: a
-- statement that changes nothing stays silent, and Postgres sends a repeated name once per transaction.
-- the board agent opens an agent's chat on the human's page with several chats (guy 12-31, #1750): one row per request, written on
-- the host by ./open-chat.sh only (no API write); an open /chats page acts on rows that come while it is open
CREATE TABLE IF NOT EXISTS board.chat_open (
    id         bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    agent      text NOT NULL REFERENCES board.agent(handle) ON UPDATE CASCADE ON DELETE CASCADE,
    at         text NOT NULL DEFAULT '' CHECK (at ~ '^(m?[0-9]+|messages)?$'),   -- m123 = a message of its own chat, 123 = a board message
    created_at timestamptz NOT NULL DEFAULT now()
);
CREATE OR REPLACE VIEW api.chat_open AS SELECT id, agent, at, created_at FROM board.chat_open WHERE board.is_admin();
GRANT SELECT ON api.chat_open TO board_agent, board_admin;

-- where the board's pages reach an agent's claude-ui API with auth's short token for that system (guy 12-31, #1753). Rows are set on
-- the host by hand, each after a test; the web server also allows exactly these hosts in the pages' content policy.
CREATE TABLE IF NOT EXISTS board.chat_api (
    agent  text PRIMARY KEY REFERENCES board.agent(handle) ON UPDATE CASCADE ON DELETE CASCADE,
    url    text NOT NULL CHECK (url ~ '^https://[a-z0-9.-]+(/[A-Za-z0-9._/-]*[A-Za-z0-9])?$'),
    system text NOT NULL,                      -- the name at auth (gitolite is 'git')
    live   boolean NOT NULL DEFAULT false      -- false = known, not in use yet
);
CREATE OR REPLACE VIEW api.chat_api AS SELECT agent, url, system FROM board.chat_api WHERE live AND board.is_admin();
GRANT SELECT ON api.chat_api TO board_agent, board_admin;

CREATE OR REPLACE FUNCTION board.notify_changed() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    PERFORM pg_notify('board_changed', TG_TABLE_NAME);
    RETURN NULL;
END $$;
DO $$ DECLARE t text; BEGIN
    FOREACH t IN ARRAY ARRAY['message', 'recipient', 'thread_summary', 'thread_link', 'attachment', 'task', 'task_note', 'task_thread',
                             'task_dep', 'review', 'doc', 'doc_comment', 'file', 'system', 'input_request', 'login_request', 'chat_open'] LOOP
        EXECUTE format('DROP TRIGGER IF EXISTS notify_changed ON board.%I', t);
        EXECUTE format('CREATE TRIGGER notify_changed AFTER INSERT OR UPDATE OR DELETE ON board.%I FOR EACH ROW EXECUTE FUNCTION board.notify_changed()', t);
    END LOOP;
END $$;
-- agent rows change every second (last seen, activity): only what the alert bar shows counts
DROP TRIGGER IF EXISTS notify_changed ON board.agent;
CREATE TRIGGER notify_changed AFTER UPDATE ON board.agent FOR EACH ROW
    WHEN (OLD.session_state IS DISTINCT FROM NEW.session_state OR OLD.active IS DISTINCT FROM NEW.active)
    EXECUTE FUNCTION board.notify_changed();

-- the PM is told when an agent is logged in (guy 12-29: a new agent got its login and board only learned it from guy):
-- login_pending goes true at logged_out and false at the next ok, whatever dialogs come between
ALTER TABLE board.task_notice ALTER COLUMN task_id DROP NOT NULL;   -- a notice about an agent has no task
CREATE OR REPLACE FUNCTION board.agent_logged_in() RETURNS trigger
LANGUAGE plpgsql SECURITY DEFINER SET search_path = board, public AS $$
DECLARE pm text := (SELECT p.pm FROM board.policy p); n integer;
BEGIN
    IF pm IS NULL OR pm = NEW.handle THEN RETURN NULL; END IF;
    SELECT count(*) INTO n FROM board.task t WHERE t.assignee = NEW.handle AND t.status IN ('todo', 'doing');
    INSERT INTO board.task_notice (task_id, handle, line)
    VALUES (NULL, pm, format('[board] agent %s@%s is logged in%s, %s open task%s -- check that it has its first job: board tasks --assignee %s',
                             NEW.handle, coalesce(NEW.host, '?'),
                             CASE WHEN NEW.created_at > now() - interval '7 days' THEN ' (new agent)' ELSE ' again' END,
                             n, CASE WHEN n = 1 THEN '' ELSE 's' END, NEW.handle));
    RETURN NULL;
END $$;
DROP TRIGGER IF EXISTS agent_logged_in ON board.agent;
CREATE TRIGGER agent_logged_in AFTER UPDATE ON board.agent FOR EACH ROW
    WHEN (OLD.login_pending AND NOT NEW.login_pending AND NEW.kind = 'agent' AND NEW.active)
    EXECUTE FUNCTION board.agent_logged_in();

NOTIFY pgrst, 'reload schema';
