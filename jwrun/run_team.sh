#!/usr/bin/env bash
# run_team.sh — bring up a full TeamBench-on-JiuwenSwarm run in one command.
#
# Replaces the 6-terminals-and-many-passwords dance with a single tmux session:
# registry + node1/2/3 + leader + frontend, each in its own named window. You
# enter your sudo password ONCE; a keep-alive holds the credential for the
# launch. Secrets (API key etc.) are sourced from ~/jwrun/team.env, NOT baked in.
#
# Usage:
#   ./run_team.sh <task_team_folder> --arm enforced       # configure(+ACLs) then launch
#   ./run_team.sh <task_team_folder> --arm prompt-only     # configure (no ACLs) then launch
#   ./run_team.sh <task_team_folder> --arm enforced --clean-traces   # also truncate old -full logs
#   ./run_team.sh --no-configure                           # just (re)launch, skip configure
#   ./run_team.sh --stop                                   # kill the session + team processes
#   ./run_team.sh ... --no-attach                          # launch in background, don't attach
#
# First-time setup — create the secrets file (kept out of git, chmod 600):
#   cat > ~/jwrun/team.env <<'EOF'
#   export API_BASE="https://api.deepseek.com"
#   export API_KEY="sk-...your-key..."
#   export MODEL_NAME="deepseek-v4-pro"
#   export MODEL_PROVIDER="DeepSeek"
#   EOF
#   chmod 600 ~/jwrun/team.env
set -euo pipefail

# ---- config (override via env or edit here) --------------------------------
SESSION="${JW_SESSION:-jwteam}"
JWRUN="${JWRUN:-$HOME/jwrun}"
ENV_FILE="${JW_ENV_FILE:-$JWRUN/team.env}"
WORKSPACE_ROOT="${JW_WORKSPACE_ROOT:-/srv/jwteam/shared/run_current}"
FRONTEND_DIR="${JW_FRONTEND_DIR:-$HOME/jiuwenswarm6/jiuwenswarm/jiuwenswarm/channels/web/frontend}"
CONDA_SH="${JW_CONDA_SH:-$HOME/miniconda3/etc/profile.d/conda.sh}"
CONDA_ENV="${JW_CONDA_ENV:-jiuwenswarm6}"
WS_BASE="${JW_WS_BASE:-ws://localhost:19000}"
LEADER_TRACE="${JW_LEADER_TRACE:-/home/cz776/leader_home/.jiuwenswarm/.agent_teams/traces}"
NODE_TRACE_TPL="${JW_NODE_TRACE:-/srv/jwteam/node%s/.jiuwenswarm/.agent_teams/traces}"
REGISTRY_CMD="${JW_REGISTRY_CMD:-a2x-registry}"
# startup pacing (seconds) so registry is up before nodes, nodes before leader
WAIT_REGISTRY="${JW_WAIT_REGISTRY:-3}"
WAIT_NODES="${JW_WAIT_NODES:-3}"
# ----------------------------------------------------------------------------

TASK_DIR=""; ARM=""; DO_CONFIGURE=1; DO_ATTACH=1; CLEAN_TRACES=0; STOP=0
while [ $# -gt 0 ]; do
  case "$1" in
    --arm) ARM="$2"; shift 2;;
    --no-configure) DO_CONFIGURE=0; shift;;
    --no-attach) DO_ATTACH=0; shift;;
    --clean-traces) CLEAN_TRACES=1; shift;;
    --stop) STOP=1; shift;;
    -h|--help) sed -n '2,30p' "$0"; exit 0;;
    -*) echo "unknown option: $1" >&2; exit 2;;
    *) TASK_DIR="$1"; shift;;
  esac
done

# ---- stop mode -------------------------------------------------------------
if [ "$STOP" = 1 ]; then
  echo "[run_team] stopping session '$SESSION' and team processes..."
  tmux kill-session -t "$SESSION" 2>/dev/null || true
  pkill -9 -f jiuwenswarm 2>/dev/null || true
  pkill -9 -f a2x-registry 2>/dev/null || true
  echo "[run_team] stopped."
  exit 0
fi

# ---- preflight -------------------------------------------------------------
command -v tmux >/dev/null || { echo "tmux not installed:  sudo apt install tmux" >&2; exit 1; }
[ -f "$ENV_FILE" ] || { echo "ERROR: secrets file not found: $ENV_FILE" >&2
  echo "Create it (see header of this script) and  chmod 600 $ENV_FILE" >&2; exit 1; }
# guard against a world-readable secrets file
perm=$(stat -c '%a' "$ENV_FILE" 2>/dev/null || echo "")
[ "$perm" = "600" ] || echo "[run_team] WARNING: $ENV_FILE is mode ${perm:-?}; consider: chmod 600 $ENV_FILE" >&2
for s in launch_node.sh launch_leader.sh; do
  [ -x "$JWRUN/$s" ] || echo "[run_team] WARNING: $JWRUN/$s not found or not executable" >&2
done
if [ "$DO_CONFIGURE" = 1 ]; then
  [ -n "$TASK_DIR" ] || { echo "ERROR: a task folder is required to configure (or pass --no-configure)." >&2; exit 2; }
  [ -d "$TASK_DIR" ] || { echo "ERROR: not a directory: $TASK_DIR" >&2; exit 1; }
  case "$ARM" in
    enforced|prompt-only) ;;
    "") echo "ERROR: --arm enforced|prompt-only is required when configuring." >&2; exit 2;;
    *) echo "ERROR: --arm must be 'enforced' or 'prompt-only'." >&2; exit 2;;
  esac
fi

# ---- one sudo prompt, then keep the credential warm for the launch ---------
echo "[run_team] caching sudo credential (one prompt)..."
sudo -v
( while true; do sudo -n true 2>/dev/null; sleep 50; kill -0 "$$" 2>/dev/null || exit 0; done ) &
KEEPALIVE=$!
trap 'kill "$KEEPALIVE" 2>/dev/null || true' EXIT

# ---- optional: truncate previous -full traces so arms don't append-mix -----
if [ "$CLEAN_TRACES" = 1 ]; then
  echo "[run_team] truncating previous *-full.jsonl traces (archive first if unsaved!)..."
  for d in "$LEADER_TRACE" $(for n in 1 2 3; do printf "$NODE_TRACE_TPL " "$n"; done); do
    if sudo test -d "$d"; then
      while IFS= read -r f; do
        [ -n "$f" ] && sudo truncate -s 0 "$f" && echo "    cleared $f"
      done < <(sudo find "$d" -maxdepth 1 -name '*-full.jsonl' 2>/dev/null)
    fi
  done
fi

# ---- optional: configure the task (self-cleaning; applies ACLs if enforced) -
if [ "$DO_CONFIGURE" = 1 ]; then
  acl_flag=""; [ "$ARM" = "enforced" ] && acl_flag="--acls"
  echo "[run_team] configuring task ($ARM)..."
  "$JWRUN/configure_task.sh" "$TASK_DIR" $acl_flag
fi

# ---- build the tmux session ------------------------------------------------
tmux kill-session -t "$SESSION" 2>/dev/null || true

# command prefix run in every pane: activate conda env + load secrets + workspace root
ACT="source '$CONDA_SH' 2>/dev/null; conda activate '$CONDA_ENV' 2>/dev/null;"
ENV="source '$ENV_FILE'; export JIUWEN_TEAM_WORKSPACE_ROOT='$WORKSPACE_ROOT';"
PRE="$ACT $ENV"

echo "[run_team] launching tmux session '$SESSION'..."
tmux new-session -d -s "$SESSION" -n registry
tmux send-keys -t "$SESSION:registry" "$ACT $REGISTRY_CMD" C-m
sleep "$WAIT_REGISTRY"

for n in 1 2 3; do
  tmux new-window -t "$SESSION" -n "node$n"
  tmux send-keys -t "$SESSION:node$n" "$PRE $JWRUN/launch_node.sh $n" C-m
done
sleep "$WAIT_NODES"

tmux new-window -t "$SESSION" -n leader
tmux send-keys -t "$SESSION:leader" "$PRE $JWRUN/launch_leader.sh" C-m

tmux new-window -t "$SESSION" -n frontend
tmux send-keys -t "$SESSION:frontend" \
  "$ACT cd '$FRONTEND_DIR'; VITE_WS_BASE='$WS_BASE' npm run dev" C-m

tmux select-window -t "$SESSION:leader"

echo "[run_team] up. windows: registry node1 node2 node3 leader frontend"
echo "[run_team]   attach : tmux attach -t $SESSION    (switch windows: Ctrl-b <n> or Ctrl-b w)"
echo "[run_team]   stop   : $0 --stop"

if [ "$DO_ATTACH" = 1 ]; then
  # release the keepalive to the foreground attach (sudo cache already warm)
  kill "$KEEPALIVE" 2>/dev/null || true; trap - EXIT
  exec tmux attach -t "$SESSION"
fi
