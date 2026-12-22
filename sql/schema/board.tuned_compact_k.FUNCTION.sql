-- Name: tuned_compact_k(); Type: FUNCTION; Schema: board; Owner: -
--

CREATE OR REPLACE FUNCTION board.tuned_compact_k() RETURNS integer
    LANGUAGE sql STABLE SECURITY DEFINER
    SET search_path TO 'board', 'public'
    AS $$
    SELECT CASE WHEN coalesce(auto_compact_k, 0) <= 0 THEN 0
                ELSE least(600, greatest(60, round(auto_compact_k * tune_h)))::integer END FROM board.policy
$$;


--
