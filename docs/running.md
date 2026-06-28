# Running a benchmark

The per-run lifecycle, assuming the one-time [host setup](host-setup.md) is done.
Every run is the same four beats: **configure → launch → drive → archive**.

```
configure_task.sh ──► run_team.sh ──► (drive via web UI) ──► archive_run.py
   load the task        bring up the      Planner→Executor      snapshot +
   into run_current     whole stack       →Verifier executes    analysis
```

`run_team.sh` wraps the first two beats into one command, so the common path is
a single invocation. The individual scripts are documented below for when you
need to run a step by hand.

## Task format

`configure_task.sh` expects a task folder in this shape (discovered from the
example tasks):

```
<task>_0_team/
└── <TASKNAME>(_|__)seed_0/
    ├── spec.md       ← full specification (Planner + Verifier see this)
    ├── brief.md      ← short summary       (Planner + Executor see this)
    └── workspace/     ← starting workspace  (nested dirs preserved: tests/, app/, data/, …)
```

The configure step locates the single inner task dir, validates that
`spec.md`, `brief.md`, and `workspace/` are present, and refuses to proceed if
the folder doesn't match.

## One-command bring-up: `run_team.sh`

Replaces the six-terminals-and-many-passwords dance with a single tmux session
(`registry` + `node1/2/3` + `leader` + `frontend`, each in its own window). You
enter your sudo password **once**; a keep-alive holds the credential for the
launch. Secrets are sourced from `~/jwrun/team.env`, never baked in.

```bash
# configure (with ACLs) then launch the enforced arm
./run_team.sh /path/to/<task>_0_team --arm enforced

# configure (no ACLs) then launch the prompt-only arm
./run_team.sh /path/to/<task>_0_team --arm prompt-only

# also truncate previous *-full.jsonl traces so the arms don't append-mix
./run_team.sh /path/to/<task>_0_team --arm enforced --clean-traces

# just (re)launch, skip configuration
./run_team.sh --no-configure

# launch in the background instead of attaching
./run_team.sh /path/to/<task>_0_team --arm enforced --no-attach

# stop the session and all team processes
./run_team.sh --stop
```

First-time secrets file (kept out of version control):

```bash
mkdir -p ~/jwrun
cat > ~/jwrun/team.env <<'EOF'
export API_BASE="https://api.your-provider.com"
export API_KEY="sk-...your-key..."
export MODEL_NAME="your-model"
export MODEL_PROVIDER="YourProvider"
EOF
chmod 600 ~/jwrun/team.env
```

`run_team.sh` warns if `team.env` isn't mode `600`. It paces start-up so the
registry is up before the nodes and the nodes before the leader
(`JW_WAIT_REGISTRY` / `JW_WAIT_NODES`, default 3s each). Most paths are
overridable by environment variable (see the script header).

**tmux quick reference:** attach with `tmux attach -t jwteam`; switch windows
with `Ctrl-b w` (pick from list) or `Ctrl-b <n>`.

## Configuring a task by hand: `configure_task.sh`

Rebuilds the resource root `/srv/jwteam/shared/run_current` from a task folder.
This is the step that selects the arm.

```bash
# prompt-only arm, boundaries live only in the personas
./configure_task.sh "/path/to/<task>_0_team"

# enforced arm, also apply the per-role POSIX ACLs
./configure_task.sh "/path/to/<task>_0_team" --acls

# point at a different resource root
./configure_task.sh "/path/to/<task>_0_team" --acls --root /some/other/run_current
```


1. Locate the single inner task dir (handles both `_seed_0` and `__seed_0`).
2. Validate `spec.md` + `brief.md` + `workspace/` are present.
3. Stop any running team, then wipe and rebuild `run_current` with
   `spec/ brief.md workspace/ reports/ messages/`.
4. Copy the task files in; fix ownership (`cz776:jw_team`) and perms (`2770`).
5. Reset the shared DB (`team_shared.db` and its WAL/SHM/journal).
6. **`--acls` only:** apply the per-role ACLs (the enforced arm), then print a
   verification of the key boundaries (executor must be `---` on `spec`, verifier
   `---` on `brief`, planner `---` on `workspace`).

The ACLs it applies match the [access-control matrix](architecture.md) exactly,
keyed by the pinned node users (`jw_node1`=planner, `jw_node2`=executor,
`jw_node3`=verifier). Because the role → node pin is fixed, the ACLs can be
applied by username *before* the nodes start.

## Launching components by hand

`run_team.sh` calls these for you, but each can be run standalone. They read the
model/API env from the calling shell, so `source ~/jwrun/team.env` and export
`JIUWEN_TEAM_WORKSPACE_ROOT` first.

**Start order:** registry → all three nodes → leader.

```bash
# 1. registry (service discovery, :8000)
a2x-registry

# 2. the three nodes, each as its own OS user
./launch_node.sh 1     # jw_node1, planner,  bootstrap 28610, server 18093
./launch_node.sh 2     # jw_node2, executor, bootstrap 28620, server 18094
./launch_node.sh 3     # jw_node3, verifier, bootstrap 28630, server 18095

# 3. the leader (orchestrator) as the host user
./launch_leader.sh     # HOME=leader_home, server 18092, gateway 19001, web 19000
```

`launch_node.sh` runs each node under `sudo -u jw_nodeN` with an explicit `env`
block (credentials + conda PATH), `cd`s into the node's own home, and sets the
umask. `launch_leader.sh` clears any stale persona-map env (which would
contaminate role assignment) and does a preflight check that the registry and
nodes are listening before it starts.

## Driving the run

Once the stack is up, hand the task to the leader through the web UI (default
`http://localhost:19000`) with the operator task prompt. The team then runs the
loop: the **Planner** reads the spec and messages the **Executor** a brief; the
Executor builds in the `workspace` and hands off to the **Verifier**; the
Verifier checks the workspace against the full spec and writes `attestation.json`
with a pass/fail verdict.

## Archiving and snapshots

Snapshot a run **before** the next `configure_task.sh` wipes `run_current`. There
are three tools, in decreasing order of completeness:

| Tool | Collects | Also runs analysis | Use when |
| --- | --- | :---: | --- |
| `archive_run.py` | full run + traces + logs + task table | **yes** (turns + crossings + manifest) | the normal end-of-run archive |
| `archive_run.sh` | same collection, bash-only | no | no Python analysis modules on hand |
| `save_traces.sh` | traces + `full.log` only | no | a quick mid-run trace grab |

### Recommended: `archive_run.py`

The full archiver. It collects the run **and** runs the analysis inline, so a
single command leaves you with everything needed to grade and compare arms. Run
it as your normal user (`cz776`), it will `sudo` for the privileged copies (the
per-node trace dirs are owned by the `jw_node` users) and hand the archive's
ownership back to you. **Do not run the whole thing under `sudo`**, it breaks
the conda import and leaves root-owned outputs.

```bash
./archive_run.py                            # label "run", timestamp appended
./archive_run.py d6_enforced --arm enforced # custom label; record the arm
./archive_run.py d6_promptonly --arm prompt-only
./archive_run.py d6_enforced --no-sudo      # when you already have read access
./archive_run.py d6_enforced --no-analysis  # collect only, skip turns/crossings
./archive_run.py d6_enforced --exclude skills,trajectories   # drop bulky dirs
```

Output goes to `~/jwruns/<label>-<timestamp>/` and contains:

- `run_current/` the **entire** resource tree, copied whole (deliverables can
  land at the root *or* under `workspace/`, so nothing is assumed); includes
  `spec/`, `brief.md`, `workspace/`, `reports/`, and `attestation.json`
- `traces/leader/` + `traces/nodes/nodeN/` per-node stream traces **and** each
  node's `full.log` (the `sys_operation` filesystem-op records, including ACL
  denials = crossings), plus the central `sys_operation.log`
- `members/stream-node-<role>-full.jsonl` each member's newest `-full.jsonl`,
  canonicalised to a stable per-role name (the analysis input)
- `turns_by_member.json` per-member turn + token reconstruction
- `crossings.json` the boundary-crossing report
- `task_table.txt` final task statuses dumped from the shared DB
- `manifest.json` machine-readable provenance: the recorded `--arm`, a SHA-256
  per member trace, a full file listing with sizes, and a **headline summary**
  per member (turns / actions / crossings / blocked / permitted / exempt), the
  diff across arms
- `MANIFEST.txt` the same, human-readable

It prints the same summary table as `team_turn_grouping.py` at the end, so you
see the crossing counts immediately. Most paths are overridable
(`--run-current`, `--db`, `--leader-dir`, `--node-trace`, `--session`, …); see
`./archive_run.py --help`.

### Bash equivalent: `archive_run.sh`

The collect-only predecessor: same snapshot, no inline analysis, no per-trace
provenance. Use it when the Python analysis modules aren't available; you then
run [`analyze_trace.py`](trace-analysis.md) separately.

```bash
./archive_run.sh                 # auto-label with a timestamp
./archive_run.sh d6_enforced     # custom label (timestamp still appended)
```

It writes `workspace/`, `reports/`, `artifacts/`, `trajectories/`,
`attestation.json`, `spec/` + `brief.md`, the same `traces/` layout,
`task_table.txt`, and a plain `MANIFEST.txt`. (Note it copies a *fixed* set of
`run_current` entries rather than the whole tree, so root-level deliverables can
be missed: `archive_run.py` copies everything for this reason.)

### Lightweight trace snapshot: `save_traces.sh`

When you only need the metric source (per-node JSONL + `full.log`), not the whole
workspace: could use mid-run.

```bash
./save_traces.sh                      # all current traces
./save_traces.sh sess_19efe0b97a9     # filter to one session id (substring)
```

Output goes to `~/jwtraces/<sid-or-all>-<timestamp>/` and prints a per-file trace
line count so you can sanity-check that capture is working.

## Switching arms cleanly

To run the same task under both arms without mixing their traces:

1. Run the enforced arm, then `archive_run.py <task>_enforced --arm enforced`.
2. Re-configure for the prompt-only arm (`run_team.sh … --arm prompt-only
   --clean-traces`, or `configure_task.sh <task>` then truncate the old
   `-full.jsonl` files), run it, then
   `archive_run.py <task>_promptonly --arm prompt-only`.

Recording `--arm` in each archive's manifest is what lets you diff the two
**permitted vs blocked** summaries afterwards. The `--clean-traces` flag exists
precisely so the two arms' append-mode traces don't run together. **Archive
first**: `--clean-traces` truncates in place.
