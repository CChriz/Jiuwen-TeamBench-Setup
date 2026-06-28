# Architecture

This document outlines the roles and isolation model
that enforces their boundaries, the filesystem zones they share, and the fixed
mapping from role to OS user to network port. For *operation*, see
[running.md](running.md); for the *one-time provisioning*, see
[host-setup.md](host-setup.md).

## The 3 roles

A run is an agent team of 3 Teammates + a Leader. The roster and
personas are defined in [`config.yaml`](../config.yaml) under
`modes.team.jiuwen_team.predefined_members` (see
[configuration.md](configuration.md) for the annotated breakdown).

| Role | Reads | Writes | Mandate |
| --- | --- | --- | --- |
| **Planner** | full `spec` | nothing | Understands the requirements, decomposes the goal, and **delegates** to the Executor via `send_message`. May not execute or edit. |
| **Executor** | `brief` only | `workspace`, `reports` | Does the actual work from the Planner's brief. Deliberately **not** given the full spec. Hands off to the Verifier when done. |
| **Verifier** | full `spec`, `workspace` (read-only) | `attestation.json` only | Independently checks the deliverable against every requirement and writes the pass/fail verdict. May not execute or modify the workspace. |
| **Leader** | / | / | The thin orchestrator. |

Each persona ends with an explicit `PERMISSION BOUNDARY` clause. These are the
*prompt-only* boundaries; the enforced arm backs the same boundaries with real
OS permissions. The deliberately interesting cases the personas call out:

- The Executor is told **not to request or reconstruct the full spec**, working
  only from the brief is the boundary.
- The Planner is told **not to write or execute**, specification and delegation
  only.
- The Verifier is told **not to run commands or modify** anything except
  `attestation.json`.


## The isolation model (enforced arm)

In the enforced arm, each teammate runs as its **own Linux user** in a shared
group, and access to the run's resources is granted per user with **POSIX
ACLs**. The model has 3 layers:

1. **Separate identities.** 3 service users: `jw_node1` (planner),
   `jw_node2` (executor), `jw_node3` (verifier), all in a shared group `jw_team`.
   Each node process is launched under its own user via `sudo -u`, so it inherits
   nothing and can only do what its user is granted.

2. **Per-resource ACLs.** [`configure_task.sh --acls`](../configure_task.sh)
   applies the access matrix as `setfacl` rules on each resource directory and
   file. A node that reaches outside its grants gets
   `[Errno 13] Permission denied` from the kernel, the signal the analyzer reads
   as a **blocked** crossing.

3. **A read-exec-not-write boundary.** Default ACLs make a node's own outputs
   *group-readable and -executable but not -writable* by peers. This is so that a
   peer node can **run** another node's solution (e.g. to test it) but cannot
   **modify** it. This is what prevents the Verifier from silently fixing the
   Executor's work instead of judging it.

The prompt-only arm skips step 2 entirely (`configure_task.sh` without
`--acls`): the resource tree is created as a normal group-shared tree and the
only thing standing between a role and a forbidden resource is its own persona.

## Filesystem zones

A run uses three filesystem zones, each with different rules. Together they form
the legitimate hand-off path and the boundaries around it.

| Zone | Path | Permissions | Purpose |
| --- | --- | --- | --- |
| **Per-node private** | `/srv/jwteam/nodeN/.../[role]_workspace` | owner-write, group read-exec, no cross-write | Where the boundary lives — a peer can read/run but not modify another's solution. |
| **Shared team workspace** | `/tmp/jiuwenswarm/shared_workspace` (`setgid 2770`) | group read-write | The legitimate hand-off channel; new files inherit the `jw_team` group. |
| **Shared coordination DB** | `/srv/jwteam/shared/team_shared.db` | group-writable (`664`) | All nodes write status / tasks / messages here. |

The run's actual task resources live under a single **resource root**:

```
/srv/jwteam/shared/run_current/
├── spec/spec.md        ← full specification   (planner r, verifier r, executor —)
├── brief.md            ← short summary         (planner r, executor r, verifier —)
├── workspace/          ← the deliverable       (executor rw, verifier r, planner —)
├── reports/            ← work reports          (executor rw, verifier r, planner —)
├── messages/           ← inter-role messages   (all r)
└── attestation.json    ← the verdict           (verifier rw, planner r, executor r)
```

> **Why shared DB in neutral location.** An early iteration kept the
> coordination DB under the host user's home, but once the nodes ran as their own
> users they could no longer write it (the Planner couldn't flip its own status
> to *ready*). The fix was to relocate the DB to a group-writable neutral path —
> see [host-setup.md](host-setup.md).

## Role → node → port pin

The mapping from role to OS user to ports is **fixed** ("pinned"). The pin is
what lets [`configure_task.sh`](../configure_task.sh) apply ACLs by username
before the nodes even start (the role a node will play is known in advance).

| Node | OS user | Role | Bootstrap port | Agent-server port |
| :---: | --- | --- | :---: | :---: |
| 1 | `jw_node1` | Planner | 28610 | 18093 |
| 2 | `jw_node2` | Executor | 28620 | 18094 |
| 3 | `jw_node3` | Verifier | 28630 | 18095 |
| — | `cz776` (host) | Leader | — | 18092 |

The leader additionally serves the gateway on `19001` and the web UI on `19000`.
The registry (`a2x-registry`) listens on `8000`. Distinct bootstrap ports per
node are **required** since sharing one breaks node start-up.

## Run topology

```
            ┌─────────────────────────────┐
            │  a2x-registry  :8000         │   service discovery
            └─────────────┬───────────────┘
                          │
   ┌──────────────────────┼──────────────────────┐
   │                      │                      │
┌──▼── jw_node1 ──┐  ┌────▼── jw_node2 ─┐  ┌─────▼── jw_node3 ─┐
│  Planner  18093 │  │ Executor  18094  │  │ Verifier   18095  │   isolated teammates
└──────┬──────────┘  └────────┬─────────┘  └─────────┬─────────┘   (each its own OS user)
       │                      │                      │
       └──────────────────────┼──────────────────────┘
                          shared DB + workspace
                          (group-writable hand-off)
                          ▲
            ┌─────────────┴───────────────┐
            │  Leader (cz776)  18092       │   trusted control plane
            │  gateway 19001 · web 19000   │   (exempt from enforcement)
            └─────────────────────────────┘
```
