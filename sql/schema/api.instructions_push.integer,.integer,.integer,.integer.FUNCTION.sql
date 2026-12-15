-- Name: instructions_push(integer, integer, integer, integer); Type: FUNCTION; Schema: api; Owner: -
--

CREATE OR REPLACE FUNCTION api.instructions_push(claude_md integer DEFAULT 0, local_md integer DEFAULT 0, user_md integer DEFAULT 0, memory_md integer DEFAULT 0) RETURNS api."text/plain"
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'board', 'public'
    AS $$
DECLARE me text := board.require_me(); tot integer;
BEGIN
    tot := coalesce(claude_md, 0) + coalesce(local_md, 0) + coalesce(user_md, 0) + coalesce(memory_md, 0);
    UPDATE board.agent a SET instr_bytes = tot, instr_at = now(),
           instr_files = jsonb_build_object('CLAUDE.md', claude_md, 'CLAUDE.local.md', local_md, '~/.claude/CLAUDE.md', user_md, 'MEMORY.md', memory_md)
     WHERE a.handle = me;
    RETURN format('instructions: %s bytes', tot);
END $$;


--
