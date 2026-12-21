-- Name: summary_weeks(integer); Type: FUNCTION; Schema: api; Owner: -
--

CREATE OR REPLACE FUNCTION api.summary_weeks(weeks integer DEFAULT 12) RETURNS TABLE(handle text, week date, label text, calls bigint, tokens bigint, week_version integer)
    LANGUAGE plpgsql STABLE SECURITY DEFINER
    SET search_path TO 'board', 'public'
    AS $_$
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
END $_$;


--
