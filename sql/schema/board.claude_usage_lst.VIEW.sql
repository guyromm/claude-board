-- Name: claude_usage_lst; Type: VIEW; Schema: board; Owner: -
--

CREATE OR REPLACE VIEW board.claude_usage_lst AS
 SELECT u.account_uuid,
    u.org_uuid,
    u.subscription,
    u.tier,
    u.at,
    u.handle AS reported_by,
    u.weekly_pct,
    u.weekly_resets,
    u.session_pct,
    u.session_resets,
    e.el AS week_elapsed_pct,
    p.pr AS projected_pct,
        CASE
            WHEN (p.pr IS NULL) THEN NULL::text
            WHEN (p.pr > (100)::numeric) THEN 'red'::text
            WHEN (p.pr >= (90)::numeric) THEN 'yellow'::text
            ELSE 'green'::text
        END AS level,
    ( SELECT array_agg(DISTINCT x.handle ORDER BY x.handle) AS array_agg
           FROM board.claude_usage x
          WHERE ((x.account_uuid = u.account_uuid) AND (x.at > (now() - '7 days'::interval)))) AS agents,
    u.raw
   FROM ((( SELECT DISTINCT ON (claude_usage.account_uuid) claude_usage.id,
            claude_usage.at,
            claude_usage.handle,
            claude_usage.account_uuid,
            claude_usage.org_uuid,
            claude_usage.subscription,
            claude_usage.tier,
            claude_usage.weekly_pct,
            claude_usage.weekly_resets,
            claude_usage.session_pct,
            claude_usage.session_resets,
            claude_usage.raw
           FROM board.claude_usage
          ORDER BY claude_usage.account_uuid, claude_usage.at DESC) u
     CROSS JOIN LATERAL ( SELECT
                CASE
                    WHEN (u.weekly_resets IS NULL) THEN NULL::numeric
                    ELSE round(LEAST((100)::numeric, GREATEST(0.01, ((EXTRACT(epoch FROM (u.at - (u.weekly_resets - '7 days'::interval))) / ((7 * 86400))::numeric) * (100)::numeric))), 2)
                END AS el) e)
     CROSS JOIN LATERAL ( SELECT round(((u.weekly_pct / e.el) * (100)::numeric), 1) AS pr) p);


--
