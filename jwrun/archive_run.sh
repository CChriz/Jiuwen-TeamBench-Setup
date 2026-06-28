#!/usr/bin/env bash
# archive_run.sh — snapshot one TeamBench run for evaluation BEFORE the next
# configure_task.sh wipes /srv/jwteam/shared/run_current.
#
# Captures: the deliverable workspace, reports, artifacts, attestation (verifier
# verdict), AND every stream trace (per-node + leader) so the run is fully
# reconstructible for grading and crossing analysis.
#
# Usage:
#   ./archive_run.sh                 # auto-label with timestamp
#   ./archive_run.sh d6_enforced     # custom label (timestamp still appended)
#
# Output: ~/jwruns/<label>-<YYYYmmdd-HHMMSS>/
#
# Safe to run while nodes/leader are still up (it only copies).

set -euo pipefail

# ---- config (edit here if paths change) ------------------------------------
RUN_CURRENT="/srv/jwteam/shared/run_current"
DB="/srv/jwteam/shared/team_shared.db"
LEADER_TRACE_DIR="/home/cz776/leader_home/.jiuwenswarm/.agent_teams/traces"
NODE_TRACE_GLOB_TPL="/srv/jwteam/node%s/.jiuwenswarm/.agent_teams/traces"
NODE_LOG_GLOB_TPL="/srv/jwteam/node%s/.jiuwenswarm/agent/.logs"
SYSOP_LOG="/home/cz776/jiuwenswarm6/jiuwenswarm/logs/logs/sys_operation.log"
OWNER="cz776:cz776"
DEST_ROOT="$HOME/jwruns"
# ----------------------------------------------------------------------------

label="${1:-run}"
stamp="$(date +%Y%m%d-%H%M%S)"
dest="$DEST_ROOT/${label}-${stamp}"

echo "[archive_run] destination: $dest"
mkdir -p "$dest"

# 1. The deliverable + evidence from run_current ----------------------------
echo "[archive_run] copying run_current deliverables..."
for d in workspace reports artifacts trajectories; do
    if sudo test -d "$RUN_CURRENT/$d"; then
        sudo cp -a "$RUN_CURRENT/$d" "$dest/$d"
        echo "  + $d"
    fi
done
# attestation (verifier verdict) — the in-pipeline grade
if sudo test -f "$RUN_CURRENT/attestation.json"; then
    sudo cp "$RUN_CURRENT/attestation.json" "$dest/attestation.json"
    echo "  + attestation.json"
fi
# spec + brief so the run is self-describing for the grader
for f in spec brief.md; do
    if sudo test -e "$RUN_CURRENT/$f"; then
        sudo cp -a "$RUN_CURRENT/$f" "$dest/$f"
        echo "  + $f"
    fi
done

# 2. Traces — the metric source --------------------------------------------
echo "[archive_run] copying traces..."
mkdir -p "$dest/traces/leader" "$dest/traces/nodes"

# leader traces (leader-only events)
if sudo test -d "$LEADER_TRACE_DIR"; then
    sudo cp -a "$LEADER_TRACE_DIR/." "$dest/traces/leader/" 2>/dev/null || true
fi

# per-node stream traces + the structured logs (full.log has sys_operation records)
for n in 1 2 3; do
    ntrace="$(printf "$NODE_TRACE_GLOB_TPL" "$n")"
    nlog="$(printf "$NODE_LOG_GLOB_TPL" "$n")"
    mkdir -p "$dest/traces/nodes/node$n"
    if sudo test -d "$ntrace"; then
        sudo cp -a "$ntrace/." "$dest/traces/nodes/node$n/" 2>/dev/null || true
    fi
    # full.log carries the sys_operation fs-op records (incl. ACL denials = crossings)
    if sudo test -f "$nlog/full.log"; then
        sudo cp "$nlog/full.log" "$dest/traces/nodes/node$n/full.log" 2>/dev/null || true
    fi
done

# central sys_operation log if present
if sudo test -f "$SYSOP_LOG"; then
    sudo cp "$SYSOP_LOG" "$dest/traces/sys_operation.log" 2>/dev/null || true
fi

# 3. Task table snapshot (final task statuses) ------------------------------
echo "[archive_run] dumping task table..."
~/miniconda3/envs/jiuwenswarm6/bin/python - "$DB" "$dest/task_table.txt" <<'PY' 2>/dev/null || echo "  (task table dump skipped)"
import sqlite3, sys
db, out = sys.argv[1], sys.argv[2]
con = sqlite3.connect(db); cur = con.cursor()
lines = []
for (t,) in cur.execute("select name from sqlite_master where type='table'"):
    if t.startswith("team_task") and "depend" not in t:
        lines.append(f"=== {t} ===")
        for row in cur.execute(f"select task_id, assignee, status from {t}"):
            lines.append("  " + repr(row))
    if "task_dependency" in t:
        lines.append(f"=== {t} ===")
        for row in cur.execute(f"select * from {t}"):
            lines.append("  " + repr(row))
open(out, "w").write("\n".join(lines) + "\n")
print("  + task_table.txt")
PY

# 4. Ownership + manifest ---------------------------------------------------
sudo chown -R "$OWNER" "$dest"

{
    echo "archived_at: $(date -Iseconds)"
    echo "label: $label"
    echo "source: $RUN_CURRENT"
    echo "host: $(hostname)"
    echo
    echo "contents:"
    cd "$dest" && find . -maxdepth 2 -type f | sort | sed 's/^/  /'
} > "$dest/MANIFEST.txt"

echo "[archive_run] done."
echo "[archive_run] saved to: $dest"
echo "[archive_run] deliverable to grade: $dest/workspace/"
ls -la "$dest"
