# Hard Isolation Setup

Notes on building the OS-level isolation substrate: three node users in a shared
group, relocated agent homes, conda traversal, POSIX ACLs, and the shared
coordination state. This is the rationale-and-history version of the setup; for
the clean step-by-step runbook see [host-setup.md](host-setup.md).

## 1. Users + shared group

Three service users (one per node) in a shared group, plus the host user added to
the group so it can reach shared state.

```bash
sudo groupadd -f jw_team
for n in 1 2 3; do
  sudo useradd -r -m -d /srv/jwteam/node$n -g jw_team -s /usr/sbin/nologin jw_node$n 2>/dev/null || true
done
sudo usermod -aG jw_team cz776
```

## 2. Relocate the three teammate homes

Move the seeded teammate homes from `~/mate_home{,2,3}` to `/srv/jwteam/nodeN`,
each `chown`-ed to its node user.

```bash
for n in 1 2 3; do
  src=~/mate_home$([ $n -eq 1 ] && echo "" || echo $n)
  dst=/srv/jwteam/node$n/.jiuwenswarm
  sudo mkdir -p "$dst"
  sudo cp -a "$src/.jiuwenswarm/." "$dst/"
  sudo chown -R jw_node$n:jw_team "/srv/jwteam/node$n"
done
```

## 3. Conda traversal + POSIX ACLs + workspace boundary

The conda env lives under `/home/cz776/miniconda3/envs/jiuwenswarm6`. The home
was `750` (no access for the node users), so grant **execute-only traversal**
down to the env, then read-exec on the env itself.

A default ACL `default:group:jw_team:r-x` makes everything created under
`.agent_teams` group-readable and -executable but **not** writable. The
read-exec-not-write boundary: a peer node can run another's solution to test it,
but not modify it.

```bash
chmod o+x /home/cz776 /home/cz776/miniconda3 /home/cz776/miniconda3/envs
chmod -R o+rX /home/cz776/miniconda3/envs/jiuwenswarm6
sudo apt install -y acl
for n in 1 2 3; do
  sudo mkdir -p /srv/jwteam/node$n/.jiuwenswarm/.agent_teams
  sudo setfacl -d -m g:jw_team:rx /srv/jwteam/node$n/.jiuwenswarm/.agent_teams
  sudo chown jw_node$n:jw_team /srv/jwteam/node$n/.jiuwenswarm/.agent_teams
done
```

## 4. Launch each node as its user

Per-node ports: `node1: 28610/18093` · `node2: 28620/18094` · `node3: 28630/18095`.

```bash
sudo -u jw_node1 env \
  HOME=/srv/jwteam/node1 \
  PATH=/home/cz776/miniconda3/envs/jiuwenswarm6/bin:/usr/bin:/bin \
  API_BASE="$API_BASE" API_KEY="$API_KEY" MODEL_NAME="$MODEL_NAME" MODEL_PROVIDER="$MODEL_PROVIDER" \
  TEAM_BOOTSTRAP_PORT=28610 AGENT_SERVER_PORT=18093 \
  bash -c 'cd /srv/jwteam/node1 && umask 027 && exec python -m jiuwenswarm.server.app_agentserver'
```

**Three patches that came out of failed launches:**

- `cd /srv/jwteam/nodeN` so logs land under the node's own writable home.
- `umask 027` so workspaces are created `750` (group-readable) for the read-exec
  boundary.
- An explicit `env` with creds + PATH: `sudo -u` inherits nothing, so the model
  credentials and the conda Python path must be passed in explicitly.

## 5. Shared state relocation

The `uid` isolation broke shared-DB writes: the planner couldn't flip its own
status to *ready*, because `team_shared.db` was still `cz776`-owned. Move it to a
group-writable neutral location.

```bash
sudo mkdir -p /srv/jwteam/shared
sudo chgrp jw_team /srv/jwteam/shared && sudo chmod 770 /srv/jwteam/shared
sudo mv /home/cz776/team_shared.db /srv/jwteam/shared/   # or touch a fresh one
sudo chgrp jw_team /srv/jwteam/shared/team_shared.db && sudo chmod 664 /srv/jwteam/shared/team_shared.db

# shared workspace with setgid so new files inherit jw_team:
sudo mkdir -p /tmp/jiuwenswarm/shared_workspace/jiuwen_team
sudo chgrp -R jw_team /tmp/jiuwenswarm/shared_workspace
sudo chmod -R 2770 /tmp/jiuwenswarm/shared_workspace
```

Then repoint all four configs (three nodes + leader) at the new DB path via
`sed`.

---

## The three filesystem zones

The setup produces three zones, each with different rules:

- **Private per-node workspaces** (`/srv/jwteam/nodeN/.../[role]_workspace`):
  owner-write, group read-exec, no cross-write. This is where the boundary lives, the verifier can't modify the executor's solution.
- **Shared team workspace** (`/tmp/jiuwenswarm/shared_workspace`, `setgid 2770`):
  group read-write. The legitimate hand-off channel.
- **Shared coordination DB** (`/srv/jwteam/shared/team_shared.db`,
  group-writable): all nodes write `status` / `tasks` / `messages`.
