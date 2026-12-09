-- Name: review_submit(text, text, text, text, text, text, text, text, text, text, text, text); Type: FUNCTION; Schema: api; Owner: -
--

CREATE OR REPLACE FUNCTION api.review_submit(repo text, branch text, diff text, title text DEFAULT NULL::text, base text DEFAULT 'master'::text, description text DEFAULT NULL::text, head_sha text DEFAULT NULL::text, base_sha text DEFAULT NULL::text, compare_url text DEFAULT NULL::text, task text DEFAULT NULL::text, note text DEFAULT NULL::text, remote text DEFAULT NULL::text) RETURNS api."text/plain"
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'board', 'public'
    AS $_$
DECLARE me text := board.require_me(); r board.review; n integer; tid bigint; tids bigint[];
        f integer; a integer; d integer; fresh boolean := false; rem text := board.remote_clean(review_submit.remote);
        cmp text; last board.review_rev;
BEGIN
    IF coalesce(btrim(review_submit.diff), '') = '' THEN
        RAISE EXCEPTION 'empty diff: nothing differs between % and % (commit and push first)', coalesce(review_submit.base, 'master'), review_submit.branch;
    END IF;
    -- --task takes one task or a comma list ('431,162/6'); the first is the review's main task
    IF review_submit.task IS NOT NULL AND btrim(review_submit.task) <> '' THEN
        SELECT array_agg(api.task_id(btrim(p))::bigint ORDER BY o) INTO tids
          FROM unnest(string_to_array(review_submit.task, ',')) WITH ORDINALITY u(p, o) WHERE btrim(p) <> '';
        tid := tids[1];
        IF EXISTS (SELECT 1 FROM unnest(tids) x JOIN board.task t ON t.id = x WHERE t.path = '119' OR t.path LIKE '119/%') THEN
            RAISE EXCEPTION '--task 119/N refused: #119 is the deploy-first rule, not a task (guy 12-08). Name the feature, bug or goal task this change serves (--task N)';
        END IF;
    END IF;
    SELECT count(*) FILTER (WHERE l ~ '^diff --git '), count(*) FILTER (WHERE l ~ '^\+' AND l !~ '^\+\+\+ '),
           count(*) FILTER (WHERE l ~ '^-' AND l !~ '^--- ')
      INTO f, a, d FROM regexp_split_to_table(review_submit.diff, E'\n') l;
    SELECT * INTO r FROM review x WHERE x.agent = me AND x.repo = btrim(review_submit.repo) AND x.branch = btrim(review_submit.branch)
       AND x.status IN ('open', 'approved', 'changes') FOR UPDATE;
    cmp := coalesce(nullif(btrim(review_submit.compare_url), ''),
                    board.compare_url(rem, coalesce(nullif(btrim(review_submit.base), ''), 'master'), btrim(review_submit.branch)));
    IF NOT FOUND THEN
        -- guy 12-08: "for any change or feature or bugfix or fucking anything asked from any agents it needs to have a task
        -- id provided!!! and the branch created and offered for review must have that task id encoded" (slashes -> dashes).
        -- Enforced for new reviews; a review opened before this keeps taking revisions on its branch.
        IF tid IS NULL THEN
            RAISE EXCEPTION 'a review needs its task (guy 12-08): board review submit --task N (the task this change serves; create one with board task new if none exists)';
        END IF;
        IF btrim(review_submit.branch) !~ ('(^|[^0-9])' || replace((SELECT t.path FROM board.task t WHERE t.id = tid), '/', '-') || '([^0-9]|$)') THEN
            RAISE EXCEPTION 'branch % must carry its task id (guy 12-08): for task #% name it e.g. feat/<agent>-%-<topic> (slashes in the task id become dashes)',
                btrim(review_submit.branch), (SELECT t.path FROM board.task t WHERE t.id = tid), replace((SELECT t.path FROM board.task t WHERE t.id = tid), '/', '-');
        END IF;
        INSERT INTO review (agent, repo, branch, base, title, description, compare_url, task_id, remote, task_ids)
        VALUES (me, btrim(review_submit.repo), btrim(review_submit.branch), coalesce(nullif(btrim(review_submit.base), ''), 'master'),
                left(coalesce(nullif(btrim(review_submit.title), ''), btrim(review_submit.repo) || ': ' || btrim(review_submit.branch)), 300),
                coalesce(review_submit.description, ''), cmp, tid, rem, coalesce(tids, '{}'))
        RETURNING * INTO r;
        fresh := true;
    ELSE
        UPDATE review x SET status = 'open', updated_at = now(), decided_by = NULL, decided_at = NULL, decision_note = NULL,
               title = coalesce(nullif(btrim(review_submit.title), ''), x.title),
               description = coalesce(review_submit.description, x.description),
               compare_url = coalesce(cmp, x.compare_url),
               remote = coalesce(rem, x.remote),
               task_id = coalesce(tid, x.task_id),
               task_ids = x.task_ids || coalesce(tids, '{}')
        WHERE x.id = r.id RETURNING * INTO r;
        -- same head commit as the latest revision: metadata refresh only (e.g. the remote), no new revision
        SELECT * INTO last FROM review_rev v WHERE v.review_id = r.id ORDER BY v.rev DESC LIMIT 1;
        IF last.head_sha IS NOT NULL AND last.head_sha = nullif(btrim(review_submit.head_sha), '') THEN
            -- same commit but a different base (e.g. the submitter's local base branch was stale): the stored
            -- diff was wrong, so correct this revision in place rather than add one
            IF nullif(btrim(review_submit.base_sha), '') IS DISTINCT FROM last.base_sha THEN
                UPDATE review_rev x SET base_sha = nullif(btrim(review_submit.base_sha), ''), diff = review_submit.diff,
                       files = f, adds = a, dels = d
                WHERE x.review_id = r.id AND x.rev = last.rev;
                RETURN format('review #%s rev %s re-based (base %s, %s files, +%s -%s) -- %s', r.id, last.rev,
                              left(review_submit.base_sha, 12), f, a, d, board.review_url(r.id));
            END IF;
            RETURN format('review #%s refreshed (rev %s unchanged; remote %s) -- %s', r.id, last.rev, coalesce(rem, '?'), board.review_url(r.id));
        END IF;
    END IF;
    SELECT coalesce(max(v.rev), 0) + 1 INTO n FROM review_rev v WHERE v.review_id = r.id;
    INSERT INTO review_rev (review_id, rev, head_sha, base_sha, diff, files, adds, dels, note)
    VALUES (r.id, n, nullif(btrim(review_submit.head_sha), ''), nullif(btrim(review_submit.base_sha), ''), review_submit.diff, f, a, d,
            nullif(btrim(review_submit.note), ''));
    RETURN format('review #%s %s (rev %s: %s files, +%s -%s) -- %s', r.id, CASE WHEN fresh THEN 'created' ELSE 'updated' END,
                  n, f, a, d, board.review_url(r.id))
        -- guy 12-02: descriptions are read as Markdown; a long single paragraph is hard to read on a phone
        || CASE WHEN length(coalesce(r.description, '')) > 300 AND r.description !~ E'\n\\s*([-*]|\\d+\\.|#{1,4}) '
                THEN E'\nNOTE (guy 12-02): write the description in Markdown: a one-line summary, then short sections (**What**, **Expected result**, **Who asked** (who requested or initiated it), **Why**, **Checked**) with "- " bullets and blank lines. Resubmit with a Markdown -m/-f to update it.'
                ELSE '' END
        -- guy 12-09: right under **What**, say what the reader should see once it is live (the observable outcome)
        || CASE WHEN coalesce(r.description, '') !~* 'expected result'
                THEN E'\nNOTE (guy 12-09): add an **Expected result** section right under **What**: what anyone should see or get once this is live (a page, a number, a behaviour), in plain words. Resubmit with -m/-f to update it.'
                ELSE '' END;
END $_$;


--
