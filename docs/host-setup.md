# Host setup (one-time)

**One-time** work that builds the isolation substrate on a fresh
host: the Linux users and group, the relocated agent homes, the conda traversal
permissions, and the shared coordination state. After this is in place, every
benchmark run is just the per-run lifecycle in [running.md](running.md).

> The commands below are pinned to the original deployment: host user `cz776`,
> conda env `jiuwenswarm6` under `/home/cz776/miniconda3`, and resource root
> `/srv/jwteam`. (**Adapt these constants for another host**)

## Agent homes

A JiuwenSwarm agent home has 2 layers, only 1 needs to persist:

- **Auto-generated state**: `.jiuwenswarm/agent/.checkpoint/`, `.agent_teams/`,
  `agent/.logs/`. The agent server scaffolds these on first boot under whatever
  `HOME` points at. This is per-run state and should be empty/fresh each run.
- **Custom config**: `.jiuwenswarm/config/config.yaml`. The edited personas and
  team settings. **This is the only part that must persist across fresh runs.**

So a fresh run is: lay down the saved `config.yaml` template into an otherwise
empty home, then let the server scaffold the rest on launch. NOT re-run the
auto-scaffold by hand, provision the config and let the runtime fill in the
state.

### How the agent homes were originally seeded

The teammate home was created simply by pointing `HOME` at an empty directory
and starting the agent server once. The framework wrote its own default config
and state tree. That config was then edited (env-driven `bootstrap_direct_addr`,
registry role/dataset settings) to produce the teammate prototype.

The second and third teammate homes are clones of that prototype with the
**per-node state wiped** so the clones don't inherit checkpoints, workspaces, or
logs (those can't be shared even when the config is identical):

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

The **leader** home (`~/leader_home`) was created by the same auto-scaffold
mechanism (a first `python -m jiuwenswarm.app` launch with
`HOME=~/leader_home`). Its config differs: it carries the
`predefined_members` roster and `team_mode: predefined`.

When provisioning a leader home from a template, copy in **only**
`.jiuwenswarm/config/config.yaml`. Everything else (`.cache/`, the
`.agent_teams/` session traces, runtime state) is generated and can be ignored.

## Hard isolation setup

The steps below promote the seeded homes into a hard-isolated, multi-user
deployment. Run them once.

### 1. Users and shared group

Create 3 service users (one per node) in a shared group, and add the host
user to that group so it can read shared state.

```bash
sudo groupadd -f jw_team
for n in 1 2 3; do
  sudo useradd -r -m -d /srv/jwteam/node$n -g jw_team -s /usr/sbin/nologin jw_node$n 2>/dev/null || true
done
sudo usermod -aG jw_team cz776
```

### 2. Relocate the teammate homes

Move the 3 seeded teammate homes from `~/mate_home{,2,3}` to
`/srv/jwteam/nodeN`, owned by the matching node user.

```bash
for n in 1 2 3; do
  src=~/mate_home$([ $n -eq 1 ] && echo "" || echo $n)
  dst=/srv/jwteam/node$n/.jiuwenswarm
  sudo mkdir -p "$dst"
  sudo cp -a "$src/.jiuwenswarm/." "$dst/"
  sudo chown -R jw_node$n:jw_team "/srv/jwteam/node$n"
done
```

### 3. Conda traversal, default ACLs, workspace boundary

The conda env lives under the host user's home (mode `750`, no access for node
users), so grant **execute-only traversal** down to the env, then read-exec on
the env itself. Then set a **default ACL** that makes everything created under
`.agent_teams` group-readable and -executable but **not** writable. This is the
read-exec-not-write boundary (a peer can run another node's solution to test it,
but not modify it).

```bash
# execute-only traversal down to the env, read-exec on the env itself
chmod o+x /home/cz776 /home/cz776/miniconda3 /home/cz776/miniconda3/envs
chmod -R o+rX /home/cz776/miniconda3/envs/jiuwenswarm6

sudo apt install -y acl
for n in 1 2 3; do
  sudo mkdir -p /srv/jwteam/node$n/.jiuwenswarm/.agent_teams
  sudo setfacl -d -m g:jw_team:rx /srv/jwteam/node$n/.jiuwenswarm/.agent_teams
  sudo chown jw_node$n:jw_team /srv/jwteam/node$n/.jiuwenswarm/.agent_teams
done
```

### 4. Shared coordination state

Node isolation breaks any shared state that lived under the host user's home
(the nodes can no longer write it). Relocate the coordination DB to a
group-writable neutral location, and create the shared workspace with `setgid`
so new files inherit the `jw_team` group.

```bash
# coordination DB → group-writable neutral path
sudo mkdir -p /srv/jwteam/shared
sudo chgrp jw_team /srv/jwteam/shared && sudo chmod 770 /srv/jwteam/shared
sudo mv /home/cz776/team_shared.db /srv/jwteam/shared/   # or: sudo touch a fresh one
sudo chgrp jw_team /srv/jwteam/shared/team_shared.db
sudo chmod 664 /srv/jwteam/shared/team_shared.db

# shared workspace with setgid so new files inherit jw_team
sudo mkdir -p /tmp/jiuwenswarm/shared_workspace/jiuwen_team
sudo chgrp -R jw_team /tmp/jiuwenswarm/shared_workspace
sudo chmod -R 2770 /tmp/jiuwenswarm/shared_workspace
```

Then repoint all four configs (three nodes + leader) at the relocated DB path.

## Launch invariants (learned the hard way)

When a node is started under its own user with `sudo -u`, a few things must be
made explicit, these are baked into [`launch_node.sh`](../launch_node.sh):

- **`cd` into the node's own home before launch** so logs land under a directory
  the node can write.
- **Pass credentials and PATH explicitly.** `sudo -u` inherits nothing, so the
  model API env (`API_BASE`, `API_KEY`, …) and the conda Python path must be
  handed in via an explicit `env` block.
- **Set the umask deliberately.** The umask controls the mode of files the node
  creates, which determines whether peers can read them under the group-share
  model. `launch_node.sh` uses `umask 002` (group-writable shared outputs);
  earlier isolation experiments used `umask 027` to force `750` workspaces for a
  stricter read-exec boundary. In the enforced arm the boundary is supplied by
  the explicit per-resource ACLs from `configure_task.sh`, not by the umask.

## After setup

Once the substrate exists, you never touch it again per run. The per-run flow
provisions the task into the resource root and launches the team, see [running.md](running.md).
