-- Name: claude_usage_lst; Type: VIEW; Schema: api; Owner: -
--

CREATE OR REPLACE VIEW api.claude_usage_lst AS
 SELECT account_uuid,
    org_uuid,
    subscription,
    tier,
    at,
    reported_by,
    weekly_pct,
    weekly_resets,
    session_pct,
    session_resets,
    week_elapsed_pct,
    projected_pct,
    level,
    agents,
    raw
   FROM board.claude_usage_lst
  WHERE (board.require_me() IS NOT NULL);


--
