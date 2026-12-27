#!/usr/bin/env bash
# Version the agent's PRIVATE rules (CLAUDE.local.md + the Claude memory folder) in their own private repo; this repo is
# public (#1244/1). Separate git dir, work tree = $HOME, only the paths below. Remote: PRIVATE_RULES_REMOTE, else skip setup
# if ~/.board-private.git already exists. Run nightly by backup.sh, or by hand after a rule changes.
set -euo pipefail
cd "$HOME"
G="$HOME/.board-private.git"
g() { git --git-dir="$G" --work-tree="$HOME" "$@"; }
if [ ! -d "$G" ]; then
    [ -n "${PRIVATE_RULES_REMOTE:-}" ] || { echo "private rules: no repo set up, skipped"; exit 0; }
    git init -q --bare "$G"; chmod 700 "$G"
    g symbolic-ref HEAD refs/heads/master
    g remote add origin "$PRIVATE_RULES_REMOTE"
fi
paths=(CLAUDE.local.md project-shares-merge.py project-shares-merge.sh ".claude/projects/${HOME//\//-}/memory")
# refuse to commit anything that looks like a credential (names the file only, never the value)
if hit=$(grep -rlE 'eyJ[A-Za-z0-9_-]{20,}|AKIA[A-Z0-9]{12,}|sk-[A-Za-z0-9_-]{20,}|AGE-SECRET-KEY|BEGIN [A-Z ]*PRIVATE KEY|://[^/ :]+:[^@ ]+@' "${paths[@]}"); then
    echo "private rules: NOT synced, possible credential in: $hit" >&2; exit 1
fi
g add -f -A -- "${paths[@]}"
g diff --cached --quiet 2>/dev/null || g commit -q -m "private rules $(date -u +%F\ %H:%MZ)"
GIT_SSH_COMMAND="ssh -o BatchMode=yes -o ConnectTimeout=20" g push -q origin HEAD:master
echo "private rules: $(g rev-parse --short HEAD) pushed, $(g ls-files | wc -l) files"
