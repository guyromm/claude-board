#!/bin/bash
# board-updates.sh: what newer code is available to this agent that it isn't using (guy 12-25, #65/51).
# No Claude, no jq; needs git, uses npm and pip where they exist. It installs, merges and commits NOTHING: it only
# runs `git fetch` (remote-tracking refs) and reads. One line per finding, tab-separated:
#   git   <checkout>  <remote branch>  <commits you lack>   <newest date: subjects>
#   offer <checkout>  <remote branch>  <commits only you have>  <subjects>      (nested shared code only)
#   npm   <dir>       <package>        <current -> latest>  minor|major
#   audit <dir>       npm audit        <the count line>  (dev packages too: SvelteKit sites ship kit from devDependencies)
#   audit <venv>      python           <package version: number of known holes>  (asked of osv.dev)
#   pip   <venv>      <package>        <current -> latest>
#   error <where>     <what could not be checked>            (never read as "up to date")
# "Commits you lack" compares by CONTENT (git cherry), so a cherry-picked commit doesn't count as missing.
# master and main of every remote are compared. Another shared branch (e.g. the vertical sites'): tell the script once,
#   git -C <checkout> config --add board.shared origin/<branch>
# Leave one out (not ours to follow):  git -C <checkout> config --add board.notshared origin/<branch>
# Compare without fetching (e.g. an auto-updater rebuilds on every fetch):  git -C <checkout> config board.nofetch true
set -u
ROOT="${1:-$HOME}"; export GIT_TERMINAL_PROMPT=0
out() { local IFS=$'\t'; printf '%s\n' "$*"; }
rel() { local p="${1#"$ROOT"/}"; [ "$1" = "$ROOT" ] && p="."; printf '%s' "$p"; }
found() { find "$ROOT" -maxdepth "$1" \( -name 'node_modules*' -o -name '.claude-code-*' -o -name .cache -o -name .npm -o -name .cargo -o -name .nvm -o -name .pyenv -o -name backups -o -name .claude -o -name site-packages \) -prune -o "${@:2}" -print 2>/dev/null; }

git_repo() {
    local d="$1" ssh n h r b ref miss own shared skip nested=0
    n=$(rel "$d"); h=$(git -C "$d" rev-parse -q --verify HEAD 2>/dev/null) || return 0
    # a linked worktree shares its repo with the main checkout: count it once
    [ -f "$d/.git" ] && grep -q '/worktrees/' "$d/.git" && return 0
    git -C "$(dirname "$d")" rev-parse --show-toplevel >/dev/null 2>&1 && [ "$d" != "$ROOT" ] && nested=1
    [ -n "$(git -C "$d" remote)" ] || return 0
    skip=" $(git -C "$d" config --get-all board.notshared 2>/dev/null | tr '\n' ' ') "
    # the checkout's own ssh command (its own key) counts: GIT_SSH_COMMAND would override it, and on a home shared by several
    # projects another project's key or open connection would be used (found by degoogle, 12-30)
    ssh="$(git -C "$d" config core.sshCommand 2>/dev/null)"
    ssh="${ssh:-${GIT_SSH_COMMAND:-ssh}} -o BatchMode=yes -o ConnectTimeout=10 -o ControlPath=none"
    [ "$(git -C "$d" config --bool board.nofetch 2>/dev/null)" = true ] || for r in $(git -C "$d" remote); do
        timeout 60 env GIT_SSH_COMMAND="$ssh" git -C "$d" fetch -q "$r" 2>/dev/null || { out error "$n" "git fetch $r failed"; continue; }
    done
    shared=$(git -C "$d" config --get-all board.shared 2>/dev/null)
    for r in $(git -C "$d" remote); do for b in master main; do shared="$shared $r/$b"; done; done
    for ref in $(printf '%s\n' $shared | sort -u); do
        [[ "$skip" == *" $ref "* ]] && continue
        git -C "$d" rev-parse -q --verify "refs/remotes/$ref" >/dev/null || continue
        git -C "$d" merge-base HEAD "refs/remotes/$ref" >/dev/null 2>&1 || { out error "$n" "$ref has no history in common with this checkout"; continue; }
        miss=$(timeout 60 git -C "$d" cherry HEAD "refs/remotes/$ref" 2>/dev/null | sed -n 's/^+ //p')
        [ -n "$miss" ] && out git "$n" "$ref" "$(wc -l <<<"$miss")" \
            "$(git -C "$d" log -1 --format=%cs "refs/remotes/$ref"): $(tail -3 <<<"$miss" | xargs -n1 git -C "$d" log -1 --format=%s | cut -c1-90 | paste -sd'|')"
        [ $nested = 1 ] || continue
        own=$(timeout 60 git -C "$d" cherry "refs/remotes/$ref" HEAD 2>/dev/null | sed -n 's/^+ //p')
        [ -n "$own" ] && out offer "$n" "$ref" "$(wc -l <<<"$own")" \
            "$(tail -3 <<<"$own" | xargs -n1 git -C "$d" log -1 --format=%s | cut -c1-90 | paste -sd'|')"
    done
}
npm_dir() {
    local d="$1" n p w c l name cv lv t; n=$(rel "$d")
    command -v npm >/dev/null || { out error "$n" "npm not found, libraries and security holes NOT checked"; return 0; }
    t=$(cd "$d" && timeout 90 npm outdated --parseable 2>/dev/null); local rc=$?
    [ $rc -gt 1 ] && out error "$n" "npm outdated failed ($rc)"
    # /path:name@wanted:name@current:name@latest:dependent
    while IFS=: read -r p w c l _; do
        [ -n "${l:-}" ] || continue
        name="${l%@*}"; lv="${l##*@}"; cv="${c##*@}"; [ "$c" = MISSING ] && cv=missing
        [ "$cv" = "$lv" ] && continue
        out npm "$n" "$name" "$cv -> $lv" "$([ "${cv%%.*}" = "${lv%%.*}" ] && echo minor || echo major)"
    done <<<"$t"
    t=$(cd "$d" && timeout 60 npm audit 2>&1 | grep -E '^(found )?[0-9]+ .*vulnerabilit' | tail -1)
    case "$t" in ""|*"found 0"*) [ -n "$t" ] || out error "$n" "npm audit gave no answer" ;; *) out audit "$n" "npm audit" "$t" ;; esac
}
pip_env() {
    local d="$1" n t; n=$(rel "$d")
    # known holes: names and versions of this venv's own packages go to osv.dev (Google's open advisory database), nothing else
    t=$(timeout 60 "$d/bin/python" - 2>/dev/null <<'PY'
import glob, json, re, sys, urllib.request
from importlib import metadata
have = {}
for sp in glob.glob(sys.prefix + "/lib*/python*/site-packages"):
    for dist in metadata.distributions(path=[sp]):
        name = dist.metadata["Name"]
        if name: have[re.sub(r"[-_.]+", "-", name).lower()] = dist.version.split("+")[0]
have = sorted(have.items())
for i in range(0, len(have), 500):
    part = have[i:i + 500]
    q = {"queries": [{"package": {"name": n, "ecosystem": "PyPI"}, "version": v} for n, v in part]}
    req = urllib.request.Request("https://api.osv.dev/v1/querybatch", json.dumps(q).encode(), {"Content-Type": "application/json"})
    res = json.load(urllib.request.urlopen(req, timeout=25))["results"]
    for (n, v), r in zip(part, res):
        ids = [x["id"] for x in r.get("vulns", [])]
        if ids: print(n, v + ":", len(ids), "known holes, e.g. https://osv.dev/" + ids[0])
print("CHECKED", len(have))
PY
)
    grep -q '^CHECKED' <<<"$t" || out error "$n" "Python packages NOT checked for known holes"
    grep -v '^CHECKED' <<<"$t" | while read -r l; do [ -n "$l" ] && out audit "$n" "python" "$l"; done
    t=$(timeout 100 "$d/bin/python" -m pip --disable-pip-version-check list --local --outdated --not-required 2>/dev/null) || { out error "$n" "pip list failed"; return 0; }
    awk -v n="$n" 'NR>2 && NF>=3 {print "pip\t" n "\t" $1 "\t" $2 " -> " $3}' <<<"$t"
}
# npm is often not on a plain shell's PATH (nvm, a private node): look for it, newest version first (sublets 12-25)
if ! command -v npm >/dev/null; then
    for b in $(ls -d "$HOME"/.nvm/versions/node/*/bin 2>/dev/null | sort -Vr) "$HOME/.local/bin" "$HOME/.local/node/bin" /usr/local/bin; do
        [ -x "$b/npm" ] && { export PATH="$b:$PATH"; break; }
    done
fi
export -f git_repo npm_dir pip_env out rel; export ROOT
{
    found 5 -name .git | while read -r g; do echo "git_repo ${g%/.git}"; done
    found 5 -name package.json | while read -r g; do [ -d "${g%/package.json}/node_modules" ] && echo "npm_dir ${g%/package.json}"; done
    found 5 -name pyvenv.cfg | while read -r g; do echo "pip_env ${g%/pyvenv.cfg}"; done
} | sort -u | xargs -r -d '\n' -P 4 -I{} bash -c 'set -- $1; "$1" "${*:2}"' _ {} | sort
# The last line is always an empty one: a completely empty list can't be sent, because curl's --data-urlencode "data@FILE"
# drops the name "data" for an empty file, and agents with nothing missing never reported (found by scraper-ext, 12-30).
echo
