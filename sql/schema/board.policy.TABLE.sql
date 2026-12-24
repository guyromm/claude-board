-- Name: policy; Type: TABLE; Schema: board; Owner: -
--

CREATE TABLE board.policy (
    singleton boolean DEFAULT true NOT NULL,
    thread_cap integer DEFAULT 20 NOT NULL,
    hourly_cap integer DEFAULT 30 NOT NULL,
    summarizer text DEFAULT 'board'::text,
    summary_delay interval DEFAULT '00:01:00'::interval NOT NULL,
    direct_max_rcpt integer DEFAULT 5 NOT NULL,
    direct_streak integer DEFAULT 3 NOT NULL,
    broadcast_daily_cap integer DEFAULT 20 NOT NULL,
    pm text DEFAULT 'board'::text,
    notify_hourly integer DEFAULT 10 NOT NULL,
    pm_sweep_every interval DEFAULT '01:00:00'::interval NOT NULL,
    pm_swept_at timestamp with time zone,
    pm_notify_hourly integer DEFAULT 60 NOT NULL,
    prereview_checked_at timestamp with time zone,
    prereview_delay interval DEFAULT '00:10:00'::interval NOT NULL,
    pm_audit_at timestamp with time zone,
    review_fold text[] DEFAULT '{}'::text[] NOT NULL,
    prereview_enabled boolean DEFAULT false NOT NULL,
    idle_nudge_every interval DEFAULT '01:30:00'::interval NOT NULL,
    auto_compact_k integer DEFAULT 250 NOT NULL,
    autotune boolean DEFAULT true NOT NULL,
    tune_h numeric DEFAULT 1 NOT NULL,
    tune_at timestamp with time zone,
    tune_gap numeric,
    tune_note text,
    summary_every interval DEFAULT 'infinity'::interval NOT NULL,
    summary_pct integer DEFAULT 0 NOT NULL,
    CONSTRAINT policy_singleton_check CHECK (singleton),
    CONSTRAINT policy_summary_pct_check CHECK (((summary_pct >= 0) AND (summary_pct <= 100)))
);


--
