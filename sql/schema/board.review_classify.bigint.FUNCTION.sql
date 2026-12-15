-- Name: review_classify(bigint); Type: FUNCTION; Schema: board; Owner: -
--

CREATE OR REPLACE FUNCTION board.review_classify(rid bigint) RETURNS void
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'board', 'public'
    AS $_$
DECLARE v board.review_rev; fs text[]; added text; fa text[] := '{}'; rk text; any_f boolean;
BEGIN
    SELECT * INTO v FROM board.review_rev x WHERE x.review_id = rid ORDER BY x.rev DESC LIMIT 1;
    IF NOT FOUND THEN RETURN; END IF;
    fs := ARRAY(SELECT DISTINCT m[1] FROM regexp_matches(v.diff, 'diff --git a/(\S+)', 'g') m);
    added := (SELECT string_agg(substr(l, 2), E'\n') FROM regexp_split_to_table(v.diff, E'\n') l WHERE l LIKE '+%' AND l NOT LIKE '+++%');
    added := coalesce(added, '');
    any_f := false;
    -- file facts
    IF EXISTS (SELECT 1 FROM unnest(fs) f WHERE f ~ '(^|/)sql/(schema|core)/' OR f ~ '(^|/)sql/bootstrap\.sql$' OR f ~ '(^|/)schema/[^/]+\.sql$'
               OR f ~ '\.(TABLE|INDEX|VIEW|FUNCTION|TRIGGER|TYPE|SEQUENCE)\.sql$') THEN fa := fa || 'schema'::text; END IF;
    IF EXISTS (SELECT 1 FROM unnest(fs) f WHERE f ~ '(^|/)(sql/)?migrations/' AND f !~ 'schema-history\.json$') THEN fa := fa || 'migration'::text; END IF;
    IF EXISTS (SELECT 1 FROM unnest(fs) f WHERE f ~ '(^|/)sql/(config|seed)/' OR f ~ '(^|/)config/[^/]+\.(sql|json|ya?ml|toml)$') THEN fa := fa || 'config'::text; END IF;
    IF EXISTS (SELECT 1 FROM unnest(fs) f WHERE f ~ '(^|/)api\.[^/]*\.FUNCTION\.sql$' OR f ~ '(^|/)app/routers/' OR f ~ '\+(page\.)?server\.(ts|js)$')
       OR added ~* 'CREATE (OR REPLACE )?FUNCTION api\.' OR added ~ '@(app|router)\.(get|post|put|delete|patch)\(' THEN fa := fa || 'api'::text; END IF;
    IF EXISTS (SELECT 1 FROM unnest(fs) f WHERE f ~ '\.(svelte|css|html)$' OR f ~ '(^|/)(web|webui|app|dashboard|dashboard-host)/src/' OR f ~ '(^|/)web/site') THEN fa := fa || 'frontend'::text; END IF;
    IF EXISTS (SELECT 1 FROM unnest(fs) f WHERE f ~ '(^|/)(tmux|backup|bck|notify|setup-root|start|run)\.sh$' OR f ~ '(^|/)(bin|tools|scripts)/'
               OR f ~ '(^|/)src/worker/' OR f ~ '\.(service|timer)$' OR f ~ 'cron') THEN fa := fa || 'worker'::text; END IF;
    IF EXISTS (SELECT 1 FROM unnest(fs) f WHERE f ~ '^client/') THEN fa := fa || 'agent-client'::text; END IF;
    IF EXISTS (SELECT 1 FROM unnest(fs) f WHERE f ~ '(^|/)manifest\.json$' OR f ~ '(^|/)src/(background|offscreen|content|shared)/' OR f ~ '(^|/)content/index\.js$') THEN fa := fa || 'extension'::text; END IF;
    IF EXISTS (SELECT 1 FROM unnest(fs) f WHERE f ~ '(^|/)(CLAUDE|AGENTS)(\.local)?\.md$') THEN fa := fa || 'instructions'::text; END IF;
    IF EXISTS (SELECT 1 FROM unnest(fs) f WHERE f ~ '(^|/)tests?/' OR f ~ '(^|/)(test_[^/]*|[^/]*[._-](test|spec)\.[a-z]+)$') THEN fa := fa || 'tests'::text; END IF;
    IF EXISTS (SELECT 1 FROM unnest(fs) f WHERE f ~ '(package(-lock)?\.json|requirements[^/]*\.txt|go\.(mod|sum)|pyproject\.toml|Cargo\.(toml|lock))$') THEN fa := fa || 'deps'::text; END IF;
    IF EXISTS (SELECT 1 FROM unnest(fs) f WHERE f ~ '(bundle\.js|\.min\.js|schema-history\.json)$' OR f ~ '(^|/)sql/schema/order\.txt$') THEN fa := fa || 'generated'::text; END IF;
    IF EXISTS (SELECT 1 FROM unnest(fs) f WHERE f ~ '\.(md|org|txt|rst)$' AND f !~ '(^|/)(CLAUDE|AGENTS)(\.local)?\.md$' AND f !~ '(^|/)sql/' AND f !~ 'requirements') THEN fa := fa || 'docs'::text; END IF;
    -- other source code (not front end, tests, workers, generated, extension)
    IF EXISTS (SELECT 1 FROM unnest(fs) f WHERE f ~ '\.(py|js|ts|mjs|go|sh|rs|rb)$' AND f !~ '\.(svelte)$' AND f !~ '(bundle\.js|\.min\.js)$'
               AND f !~ '(^|/)tests?/' AND f !~ '(^|/)(test_[^/]*|[^/]*[._-](test|spec)\.[a-z]+)$' AND f !~ '(^|/)(bin|tools|scripts)/' AND f !~ '^client/'
               AND f !~ '(^|/)(web|webui|app|dashboard|dashboard-host)/src/' AND f !~ '(^|/)(tmux|backup|bck|notify|setup-root|start|run)\.sh$'
               AND f !~ '(^|/)src/(background|offscreen|content|shared|worker)/' AND f !~ '(^|/)content/index\.js$' AND f !~ '(^|/)web/site') THEN fa := fa || 'code'::text; END IF;
    -- content facts (added lines)
    -- destructive: dropping tables/columns or truncating anywhere; deleting rows only in migrations, config or seed files;
    -- recursive rm in shell scripts (per file, from that file's added lines)
    IF added ~* '\m(DROP\s+(TABLE|COLUMN|SCHEMA|DATABASE)|TRUNCATE\s)'
       OR EXISTS (SELECT 1 FROM regexp_split_to_table(v.diff, E'\ndiff --git ') sec
                   WHERE (sec ~ '^(diff --git )?a/\S*(migrations/|sql/(config|seed)/)' AND sec ~* E'\n\\+[^\n]*\\mDELETE\\s+FROM\\M')
                      OR (sec ~ '^(diff --git )?a/\S*\.sh ' AND sec ~ E'\n\\+[^\n]*\\mrm\\s+-[a-z]*r'))
       THEN fa := fa || 'destructive'::text; END IF;
    IF EXISTS (SELECT 1 FROM unnest(fs) f WHERE f ~* '(^|/)\.env|credential|secret')
       OR added ~* '(password|passwd|secret|api[_-]?key|private[_-]?key|jwt_secret|client_secret)\s*[:=]' THEN fa := fa || 'secrets'::text; END IF;
    -- permissions: access changes, not the routine GRANT EXECUTE/SELECT that comes with every new function or view
    -- (pg_dump writes REVOKE ALL / GRANT ALL ON FUNCTION for every function: routine, not counted)
    IF added ~* 'CREATE POLICY|ALTER POLICY|DROP POLICY|ROW LEVEL SECURITY|\m(GRANT|REVOKE)\s+[A-Z, ]*\s+ON\s+(TABLE|SCHEMA|ALL\s+TABLES|DATABASE|SEQUENCE)\s|\mGRANT\s+[a-z_]+\s+TO\s'
       THEN fa := fa || 'permissions'::text; END IF;
    -- risk
    rk := CASE WHEN fa && ARRAY['destructive', 'secrets', 'agent-client', 'permissions'] THEN 'high'
               WHEN fa <@ ARRAY['frontend', 'docs', 'instructions', 'tests', 'generated'] AND v.adds + v.dels < 400 THEN 'low'
               ELSE 'medium' END;
    INSERT INTO board.review_fact AS x (review_id, rev, files, facts, risk, computed_at)
    VALUES (rid, v.rev, fs, fa, rk, now())
    ON CONFLICT (review_id) DO UPDATE SET rev = EXCLUDED.rev, files = EXCLUDED.files, facts = EXCLUDED.facts, risk = EXCLUDED.risk, computed_at = now();
    -- line hashes for the superseded check (lines of 6+ characters, whitespace trimmed)
    DELETE FROM board.review_line WHERE review_id = rid;
    INSERT INTO board.review_line (review_id, sign, h)
    SELECT DISTINCT rid, left(l, 1)::"char", hashtextextended(btrim(substr(l, 2)), 0)
      FROM regexp_split_to_table(v.diff, E'\n') l
     WHERE (l LIKE '+%' AND l NOT LIKE '+++%' OR l LIKE '-%' AND l NOT LIKE '---%') AND length(btrim(substr(l, 2))) >= 6;
END $_$;


--
