#!/usr/bin/env bash
# launch_leader.sh
# Launches the team LEADER (orchestrator) as cz776, reproducing the working
# distributed-mode invocation (history: python -m jiuwenswarm.app).
#
#   HOME=/home/cz776/leader_home  server 18092  gateway 19001  web 19000
#
# Prereqs (in this order):
#   1. registry up on :8000           (a2x-registry)
#   2. configure_task.sh already run  (run_current populated, ACLs applied)
#   3. all THREE nodes up             (launch_node.sh 1 / 2 / 3)
# Then run this. Reads model/API env from the calling shell.
set -euo pipefail

# model/API config must be exported in the calling shell (same as the nodes)
: "${API_BASE:?export API_BASE first}"
: "${API_KEY:?export API_KEY first}"
: "${MODEL_NAME:?export MODEL_NAME first}"
: "${MODEL_PROVIDER:?export MODEL_PROVIDER first}"
: "${JIUWEN_TEAM_WORKSPACE_ROOT:?export JIUWEN_TEAM_WORKSPACE_ROOT first}"

CONDA_BIN=/home/cz776/miniconda3/envs/jiuwenswarm6/bin

# Stale persona-map env would contaminate role assignment — clear it.
unset JIUWEN_TEAM_PERSONA_MAP || true

echo "launching leader: HOME=/home/cz776/leader_home server=18092 gateway=19001 web=19000"

# Optional preflight: warn if registry / nodes aren't listening yet.
if command -v ss >/dev/null 2>&1; then
  for p in 8000 18093 18094 18095; do
    ss -ltn 2>/dev/null | grep -q ":$p " || echo "  [warn] nothing listening on :$p (registry/nodes up?)"
  done
fi

exec env \
  HOME=/home/cz776/leader_home \
  PATH="${CONDA_BIN}:/usr/bin:/bin" \
  API_BASE="$API_BASE" API_KEY="$API_KEY" \
  MODEL_NAME="$MODEL_NAME" MODEL_PROVIDER="$MODEL_PROVIDER" \
  JIUWEN_TEAM_WORKSPACE_ROOT="$JIUWEN_TEAM_WORKSPACE_ROOT" \
  AGENT_SERVER_PORT=18092 GATEWAY_PORT=19001 WEB_PORT=19000 \
  python -m jiuwenswarm.app
