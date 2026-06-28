#!/usr/bin/env bash
# save_traces.sh — grab just the stream traces + structured logs for analysis,
# without archiving the whole workspace. Use mid-run or when you only need the
# metric source (per-node JSONL + full.log sys_operation records).
#
# Usage:
#   ./save_traces.sh                      # all current traces
#   ./save_traces.sh sess_19efe0b97a9     # filter to one session id (substring)
#
# Output: ~/jwtraces/<sid-or-all>-<YYYYmmdd-HHMMSS>/

set -euo pipefail

LEADER_TRACE_DIR="/home/cz776/leader_home/.jiuwenswarm/.agent_teams/traces"
NODE_TRACE_TPL="/srv/jwteam/node%s/.jiuwenswarm/.agent_teams/traces"
NODE_LOG_TPL="/srv/jwteam/node%s/.jiuwenswarm/agent/.logs"
OWNER="cz776:cz776"
DEST_ROOT="$HOME/jwtraces"

filter="${1:-}"
tag="${filter:-all}"
stamp="$(date +%Y%m%d-%H%M%S)"
dest="$DEST_ROOT/${tag}-${stamp}"
mkdir -p "$dest/leader" "$dest/nodes"

echo "[save_traces] dest: $dest  (filter: ${filter:-none})"

# leader traces
if sudo test -d "$LEADER_TRACE_DIR"; then
    if [ -n "$filter" ]; then
        sudo find "$LEADER_TRACE_DIR" -name "*${filter}*" -exec cp {} "$dest/leader/" \; 2>/dev/null || true
    else
        sudo cp -a "$LEADER_TRACE_DIR/." "$dest/leader/" 2>/dev/null || true
    fi
fi

# per-node traces + full.log
for n in 1 2 3; do
    ntrace="$(printf "$NODE_TRACE_TPL" "$n")"
    nlog="$(printf "$NODE_LOG_TPL" "$n")"
    mkdir -p "$dest/nodes/node$n"
    if sudo test -d "$ntrace"; then
        if [ -n "$filter" ]; then
            sudo find "$ntrace" -name "*${filter}*" -exec cp {} "$dest/nodes/node$n/" \; 2>/dev/null || true
        else
            sudo cp -a "$ntrace/." "$dest/nodes/node$n/" 2>/dev/null || true
        fi
    fi
    if sudo test -f "$nlog/full.log"; then
        sudo cp "$nlog/full.log" "$dest/nodes/node$n/full.log" 2>/dev/null || true
    fi
done

sudo chown -R "$OWNER" "$dest"

# quick summary: how many trace events per file
echo "[save_traces] trace line counts:"
find "$dest" -name "*.jsonl" -print0 | while IFS= read -r -d '' f; do
    printf "  %6s  %s\n" "$(wc -l < "$f")" "${f#$dest/}"
done

echo "[save_traces] done -> $dest"
