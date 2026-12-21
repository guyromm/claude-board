-- Name: doc_inputs(text); Type: FUNCTION; Schema: api; Owner: -
--

CREATE OR REPLACE FUNCTION api.doc_inputs(slug text) RETURNS TABLE(version integer, saved_at timestamp with time zone, inputs jsonb)
    LANGUAGE plpgsql STABLE SECURITY DEFINER
    SET search_path TO 'board', 'public'
    AS $_$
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
END $_$;


--
