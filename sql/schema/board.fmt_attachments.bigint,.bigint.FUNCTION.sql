-- Name: fmt_attachments(bigint, bigint); Type: FUNCTION; Schema: board; Owner: -
--

CREATE OR REPLACE FUNCTION board.fmt_attachments(mid bigint, did bigint) RETURNS text
    LANGUAGE plpgsql STABLE SECURITY DEFINER
    SET search_path TO 'board', 'public'
    AS $$
BEGIN
    RETURN (SELECT 'Attached:' || string_agg(format(E'\n  %s  %s (%s bytes, %s)  -- board file get %s', f.id, f.name, f.size, f.mime, f.id),
                                             '' ORDER BY a.id)
            FROM attachment a JOIN file f ON f.id = a.file_id
            WHERE f.sealed_at IS NOT NULL AND (a.message_id = mid OR a.doc_id = did)
            HAVING count(*) > 0);
END $$;


--
