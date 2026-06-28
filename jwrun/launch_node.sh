#!/usr/bin/env bash
# launch_node.sh N   (N = 1 | 2 | 3)
# Launches one teammate node as its own OS user, reproducing the working
# distributed-mode invocation. Reads model/API env from the parent shell.
#
#   1 -> jw_node1  HOME=/srv/jwteam/node1  bootstrap 28610  server 18093  (planner)
#   2 -> jw_node2  HOME=/srv/jwteam/node2  bootstrap 28620  server 18094  (executor)
#   3 -> jw_node3  HOME=/srv/jwteam/node3  bootstrap 28630  server 18095  (verifier)
#
# Prereqs: registry up on :8000; configure_task.sh already run; conda env's
# python on the PATH below. Run nodes 1,2,3 (each in its own terminal, or
# background with `&`) BEFORE launching the leader.
set -euo pipefail

N="${1:?usage: launch_node.sh <1|2|3>}"
case "$N" in 1|2|3) ;; *) echo "N must be 1, 2, or 3" >&2; exit 2;; esac

# per-node ports (from the pin fix — distinct bootstrap ports are REQUIRED)
declare -A BOOT=( [1]=28610 [2]=28620 [3]=28630 )
declare -A SRV=(  [1]=18093 [2]=18094 [3]=18095 )

# model/API config must be exported in the calling shell
: "${API_BASE:?export API_BASE first}"
: "${API_KEY:?export API_KEY first}"
: "${MODEL_NAME:?export MODEL_NAME first}"
: "${MODEL_PROVIDER:?export MODEL_PROVIDER first}"
: "${JIUWEN_TEAM_WORKSPACE_ROOT:?export JIUWEN_TEAM_WORKSPACE_ROOT first}"

CONDA_BIN=/home/cz776/miniconda3/envs/jiuwenswarm6/bin

echo "launching node $N: HOME=/srv/jwteam/node${N} bootstrap=${BOOT[$N]} server=${SRV[$N]}"

sudo -u "jw_node${N}" env \
  HOME="/srv/jwteam/node${N}" \
  PATH="${CONDA_BIN}:/usr/bin:/bin" \
  API_BASE="$API_BASE" API_KEY="$API_KEY" \
  MODEL_NAME="$MODEL_NAME" MODEL_PROVIDER="$MODEL_PROVIDER" \
  JIUWEN_TEAM_WORKSPACE_ROOT="$JIUWEN_TEAM_WORKSPACE_ROOT" \
  TEAM_BOOTSTRAP_PORT="${BOOT[$N]}" AGENT_SERVER_PORT="${SRV[$N]}" \
  GIT_AUTHOR_NAME=bot GIT_AUTHOR_EMAIL=bot@x.com \
  GIT_COMMITTER_NAME=bot GIT_COMMITTER_EMAIL=bot@x.com \
  bash -c "cd /srv/jwteam/node${N} && umask 002 && exec python -m jiuwenswarm.server.app_agentserver"
