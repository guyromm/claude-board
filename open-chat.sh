#!/bin/bash
# open-chat.sh AGENT [PLACE]: open AGENT's chat on the human's /chats page, next to the board agent's (guy 12-31, #1750).
# PLACE: a board message id (17066; any message, also one between two agents) or m123 for a message of the agent's own chat.
# Does nothing when no /chats page is open. The page offers instead of switching while the human is typing there.
[[ ${1:-} =~ ^[a-z0-9_.-]+$ && ${2:-} =~ ^(m?[0-9]+|messages)?$ ]] || { sed -n '2,4p' "$0"; exit 2; }
psql -X -qAt "${PGDATABASE:-board}" -v ON_ERROR_STOP=1 -v a="$1" -v p="${2:-}" <<<"INSERT INTO board.chat_open(agent, at) VALUES (:'a', :'p') RETURNING 'opened ' || agent || ' ' || at"
