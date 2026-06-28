# Agent Home Setup

Notes on how an agent home directory is structured, how the teammate and leader
homes were seeded, and what actually needs to persist between runs. For the clean
step-by-step provisioning runbook, see [host-setup.md](host-setup.md).

## An agent home has two layers

**Auto-generated state**: `.jiuwenswarm/agent/.checkpoint/`, `.agent_teams/`,
`agent/.logs/`. The agent server (`a2x-registry`) creates these on first boot
under whatever `HOME` points at. This is per-run state and should be empty/fresh
every run.

**Custom config**: `.jiuwenswarm/config/config.yaml`. The edited personas and
team settings. This is the **only** part that must persist across fresh runs.

## How `mate_home` was seeded

`mate_home` was auto-created by the framework. When you first launched
`app_agentserver` with `HOME=~/mate_home`, the JiuwenSwarm agent server
scaffolded its own state tree on first boot: it created `~/mate_home/.jiuwenswarm/`
with the `config/`, `agent/.checkpoint/`, `agent/.logs/`, and `.agent_teams/`
subdirs. This is the same mechanism seen later when a node logged
*persistent checkpointer ready:
/srv/jwteam/node1/.jiuwenswarm/agent/.checkpoint/* on a fresh home. The server
builds the tree under whatever `HOME` points at.

So `mate_home` was seeded simply by pointing `HOME` at an empty dir and starting
the agent server. The config inside it was the default teammate config the
framework writes, which was then edited (the env-var form of
`bootstrap_direct_addr`, plus the registry role/dataset settings).

## How `mate_home2` and `mate_home3` were cloned

`mate_home2` and `mate_home3` were explicit clones of that seeded prototype,
created when scaling to three nodes:

```bash
for n in 2 3; do
  if [ ! -d ~/mate_home$n ]; then
    cp -r ~/mate_home ~/mate_home$n
    rm -rf ~/mate_home$n/.jiuwenswarm/agent/.checkpoint/* \
           ~/mate_home$n/.jiuwenswarm/.agent_teams/* \
           ~/mate_home$n/.jiuwenswarm/agent/.logs/* 2>/dev/null
  fi
done
```

The `cp -r` copies the whole seeded tree; the `rm -rf` wipes the per-node state
(`.checkpoint`, `.agent_teams`, `.logs`) so the clones don't inherit
`mate_home`'s checkpoints, workspaces, or logs — each node needs its own, because
those can't be shared even when the config is identical.

## The leader home

`~/leader_home` was separate and pre-existing, built by the same auto-scaffold
mechanism (a first `python -m jiuwenswarm.app` launch with `HOME=~/leader_home`).
Its config differs from a teammate's: it needs the edited `predefined_members`
roster personas and `team_mode: predefined`.

> **Custom config recap.** The edited teammate personas use the env-driven
> `bootstrap_direct_addr`; the leader uses `predefined_members` +
> `team_mode: predefined`. `.jiuwenswarm/config/config.yaml` is the only part
> that must persist across fresh runs.

What to copy versus ignore when provisioning a leader home from a template:

```text
leader_home/
  .cache/                         ← ignore (generated)
  .jiuwenswarm/
    .agent_teams/   (50 dirs!)    ← ignore (per-session traces/workspaces, huge)
    agent/                        ← can mostly ignore (runtime…)
    config/
      config.yaml                 ← COPY in (configured personas live here)
      runtime_state.yaml          ← ignore (live state)
```

## A fresh run

Lay down the config from a saved template into an otherwise-empty home, then let
the server scaffold the state on launch. You don't re-run the auto-scaffold; you
provision the config and let the runtime fill in the rest.
