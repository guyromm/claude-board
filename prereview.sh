#!/bin/bash
# board's pre-reviews of review groups (guy 12-08; sql: board.prereview_*). Run by the board agent when its poll says
# "[board] pre-review due/out of date: group ...".
#   ./prereview.sh show GRP        every review in the group: status, description, guy's verdicts, notes and comments
#   ./prereview.sh diff ID         the latest revision's diff of review ID
#   ./prereview.sh save GRP FILE   save {"summary": md, "items": {"<id>": {"verdict": "approve|changes|reject|wait", "note": md}}}
#   ./prereview.sh due             the groups that are due, without prompting
set -euo pipefail
cd "$(dirname "$0")"; set -a; source .env; set +a
q() { psql -X -qAt "${DATABASE_URL:-board}" -v ON_ERROR_STOP=1 "$@"; }
case "${1:-}" in
  show) echo "SELECT board.prereview_context(:'g');" | q -v g="$2" ;;
  diff) echo "SELECT diff FROM board.review_rev WHERE review_id = :'id' ORDER BY rev DESC LIMIT 1;" | q -v id="$2" ;;
  save) q -v g="$2" -v f="$(realpath "$3")" <<'SQL' ;;
\set j `cat :'f'`
SELECT board.prereview_save(:'g', (:'j')::jsonb->>'summary', (:'j')::jsonb->'items');
SQL
  due)  q -c "SELECT grp, cardinality(open_ids), mark, through FROM board.review_groups WHERE mark > coalesce(through, '-infinity') ORDER BY (through IS NOT NULL) DESC, mark" ;;
  *) sed -n '2,8p' "$0"; exit 1 ;;
esac
