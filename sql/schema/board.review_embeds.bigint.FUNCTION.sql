-- Name: review_embeds(bigint); Type: FUNCTION; Schema: board; Owner: -
--

CREATE OR REPLACE FUNCTION board.review_embeds(rid bigint) RETURNS void
    LANGUAGE sql SECURITY DEFINER
    SET search_path TO 'board', 'public'
    AS $$
    INSERT INTO repo_embed (name, agent)
    SELECT DISTINCT regexp_replace(m[1], '^.*/', ''), r.agent FROM review r JOIN review_rev v ON v.review_id = r.id,
           regexp_matches(v.diff, E'\n\\+\\+\\+ b/(\\S+)\n@@[^\n]*\n(?:-Subproject commit \\w+\n)?\\+Subproject commit ', 'g') m
     WHERE r.id = rid AND v.diff LIKE '%Subproject commit%'
    ON CONFLICT DO NOTHING
$$;


--
