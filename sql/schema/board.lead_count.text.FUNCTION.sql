-- Name: lead_count(text); Type: FUNCTION; Schema: board; Owner: -
--

CREATE OR REPLACE FUNCTION board.lead_count(v text) RETURNS integer
    LANGUAGE sql IMMUTABLE
    AS $_$
    SELECT coalesce(substring(v FROM ': (\d{1,8}) known')::integer, substring(v FROM '^(\d{1,8})( |$)')::integer, 0)
$_$;


--
