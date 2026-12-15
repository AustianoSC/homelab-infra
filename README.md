# homelab-infra

Infrastructure-as-code for a single-node Proxmox homelab: a three-node k3s
cluster created with OpenTofu, configured with Ansible, and used to run game
servers for friends. Built as a platform engineering portfolio project. The
whole cluster can be destroyed and rebuilt from this repo.

## Architecture

What runs where, and how traffic reaches it:

```mermaid
flowchart TB
  friends["Friends and me<br/>over WireGuard"] --> router

  subgraph lan["Home LAN 192.168.8.0/24"]
    router["GL.iNet Flint 3 router 192.168.8.1<br/>WireGuard, firewall, AdGuard DNS"]
    router -->|"games 192.168.8.48/29<br/>general 192.168.8.56/29"| metallb["MetalLB, layer 2<br/>fixed LAN IPs for Services"]

    subgraph pve["Proxmox host 192.168.8.150: i9-12900K, 32GB"]
      cp["k3s-cp-1 192.168.8.11<br/>control plane, 3GB"]
      w1["k3s-worker-1 192.168.8.12<br/>16GB, 100GB data disk<br/>Palworld, at 192.168.8.48"]
      w2["k3s-worker-2 192.168.8.13<br/>8GB, 50GB data disk<br/>VictoriaMetrics, VictoriaLogs, Grafana"]
    end

    metallb --> w1
    metallb --> w2
    cp --- w1
    cp --- w2
  end
```

How it gets built:

```mermaid
flowchart LR
  op["1Password<br/>secrets, via op run"]

  subgraph client["WSL desktop or MacBook"]
    tofu["OpenTofu<br/>make apply"]
    ans["Ansible<br/>make cluster"]
    helm["Helm<br/>make argocd"]
  end

  s3[("S3 bucket<br/>encrypted state")]
  vms["Proxmox<br/>3 VMs"]
  nodes["k3s cluster"]
  argo["Argo CD<br/>in the cluster"]
  gh["GitHub<br/>this repo"]

  op -.-> tofu
  op -.-> ans
  tofu <--> s3
  tofu -->|"Proxmox API and SSH"| vms
  tofu -->|"writes the inventory"| ans
  ans -->|"SSH"| nodes
  helm -->|"installs once"| argo
  argo -->|"pulls manifests"| gh
  argo -->|"deploys MetalLB, monitoring, Palworld"| nodes
```

Design choices and their trade-offs are recorded in [docs/adr](docs/adr).

## Status

- [x] Palworld server on a VM, reachable over WireGuard
- [x] OpenTofu with client-side encrypted state in a versioned S3 bucket
- [x] k3s cluster provisioned by OpenTofu, configured by Ansible
- [x] MetalLB giving Services fixed LAN addresses
- [x] Lint CI (OpenTofu, Ansible, secret scanning)
- [x] GitOps with Argo CD ([phase 2](docs/plans/phase-2-gitops-palworld.md))
- [x] Palworld running on the cluster, old VM retired (phase 2)
- [x] Secrets from 1Password via External Secrets, encrypted at rest in k3s ([phase 3](docs/plans/phase-3-external-secrets.md))
- [x] Router WireGuard peers and firewall rules managed by Ansible ([phase 4](docs/plans/phase-4-router-as-code.md))
- [x] Internal `.internal` DNS names managed by Ansible, in dnsmasq on the router ([phase 4b](docs/plans/phase-4b-router-dns.md))
- [ ] Dependency update PRs with Renovate ([phase 5](docs/plans/phase-5-renovate.md))
- [x] Observability: metrics, logs and Grafana with VictoriaMetrics and VictoriaLogs ([phase 6](docs/plans/phase-6-observability.md))

Next, a self-hosted AI platform: local models on the GPUs, a governed gateway
and an agent ([roadmap](docs/plans/ai-platform-roadmap.md)):

- [ ] GPU node: Titan X and GTX 1080 passed through to a k3s node ([phase 7](docs/plans/phase-7-gpu-node.md))
- [ ] Inference: `llama-server` on each GPU (phase 8)
- [ ] Desktop RTX 4090 as an optional, preferred backend when it's switched on: Docker Compose on Docker Desktop (phase 8b)
- [ ] vLLM on the desktop, benchmarked against llama.cpp (phase 8c, optional)
- [ ] Gateway: LiteLLM with virtual keys, budgets and tracing (phase 9)
- [ ] Hermes Agent, reachable from Telegram, egress locked to the gateway (phase 10)
- [ ] Guardrails and content classification (phase 11)
- [ ] Agent authorization with OPA: personas and roles, tool and data policies, a governed data service (phase 12)
- [ ] Human approval and session labels (phase 13)
- [ ] Portfolio write-ups, threat model and evals (phase 14)

Nice to have, not scheduled: off-host backups of the Palworld volume, Reloader
(restart pods when a Secret changes), a deploy flow for personal projects
(new image tags arrive as Renovate PRs), and DNS names from the cluster with
[k8s_gateway](https://github.com/k8s-gateway/k8s_gateway): a small CoreDNS in
the cluster answers a subzone such as `k8s.internal` from Ingress hosts and
LoadBalancer Services, and the router's dnsmasq forwards that subzone to it, so
a new app behind Traefik needs no `dns_records` entry. Worth it once several
apps sit behind Traefik (Grafana is the first); the static names stay on the
router so they work while the cluster is down. The project is active but small,
so check it's still maintained before adopting it.

Each phase has a plan in [docs/plans](docs/plans): a runbook with a checklist,
kept afterwards as a record of how the work was done.

## Set up a clone

Do this first, on every machine you work from. Git doesn't clone hooks, so each
clone needs it once:

```bash
git clone https://github.com/AustianoSC/homelab-infra.git
cd homelab-infra
pipx install pre-commit      # or: brew install pre-commit
make hooks
```

From then on, every `git commit` first runs:

- **gitleaks**, which blocks a commit that contains a secret;
- whitespace, final-newline, YAML-syntax, merge-conflict and large-file checks;
- `renovate-config-validator` (`--strict`) when `.github/renovate.json5` changes;
- `tofu fmt` on `.tf` files;
- when anything under `kubernetes/` changes, a render-and-validate of every
  manifest Argo CD would deploy (`helm template` and `kubeconform`). It needs
  `helm`, `kubeconform` and network access; offline, use
  `SKIP=k8s-validate git commit`.

Hooks that fix files (whitespace, newlines, `tofu fmt`) fail the commit once:
review the change, `git add` it, and commit again. `git commit --no-verify`
skips the hooks, so CI runs the same secret scan as a backstop. The config is
[`.pre-commit-config.yaml`](.pre-commit-config.yaml); the slower checks
(`tflint`, `ansible-lint`, `tofu validate`) are in `make lint` and CI.

## Run it

You need an existing Proxmox host, an S3 bucket for state, and a 1Password
vault with the secrets listed in the `.env.tpl` files. The one-time setup
(Proxmox API user, bucket, ssh key, 1Password items) is in
[docs/bootstrap.md](docs/bootstrap.md).

Tools: [OpenTofu](https://opentofu.org) 1.8+, Ansible, `helm`, `kubectl`, the
1Password CLI (`op`) and the AWS CLI. `make lint` also needs `ansible-lint`,
[shellcheck](https://www.shellcheck.net) (`brew install shellcheck`),
[tflint](https://github.com/terraform-linters/tflint) (`brew install tflint` on
macOS; on Linux, the install script in its README) and
[kubeconform](https://github.com/yannh/kubeconform) (`brew install kubeconform`;
on Linux, download the binary from its releases page). `make validate` keeps its
one Python dependency in a private virtualenv (`.venv-validate`, pinned in
`scripts/requirements.txt`), so it needs only `python3` with `venv`. Then, from
the repo root:

```bash
make up                                  # VMs, k3s, then Argo CD, which deploys the rest
```

`make` with no arguments lists every target. The individual steps are:

| Command | What it does |
| --- | --- |
| `make plan` | Preview OpenTofu changes (read-only) |
| `make apply` | Create or update the three VMs |
| `make cluster` | Configure the nodes and install k3s (safe to repeat) |
| `make argocd` | Install Argo CD and point it at this repo; it deploys MetalLB, Palworld and the rest |
| `make eso-token` | Put the 1Password service account token in the cluster, so External Secrets can read the `homelab-k8s` vault (`make up` does this) |
| `make kubeconfig` | Refresh `~/.kube/homelab.yaml`, e.g. on a new machine |
| `make router-check` | Show what would change on the router's WireGuard peers and firewall rules (read-only) |
| `make router` | Apply them. Run from the LAN; the router puts its old config back by itself if the change fails |
| `make wg-client PEER=friend-1` | Print a peer's WireGuard client config (`QR=1` for a QR code), with its key filled in from 1Password |
| `make validate` | Render the Helm charts and validate the Kubernetes manifests, no cluster needed |
| `make lint` | Run the same checks as CI (includes `make validate`) |

## Use it

```bash
export KUBECONFIG=~/.kube/homelab.yaml
kubectl get nodes          # three nodes, Ready
kubectl get svc -A         # Traefik should hold 192.168.8.56
k9s
```

Everything on the cluster is deployed by Argo CD from this repo: merge to `main`
and it applies the change within a few minutes. Its UI is at
`https://192.168.8.57` (self-signed certificate).

Grafana, for metrics and logs, is at `http://grafana.internal`, from the LAN or
an `admin` WireGuard peer. The login is the `grafana` item in the `homelab-k8s`
vault. Explore, with the `VictoriaLogs (DS)` datasource, searches every pod's
logs (see [ADR 0012](docs/adr/0012-victoriametrics-for-observability.md)).

Nodes are reachable as `austin@192.168.8.11`, `.12` and `.13` with the SSH
key registered in `infra/access.tf`.

## Dependency updates

The hosted Mend Renovate GitHub App watches pinned versions across the repo
(configured in [`.github/renovate.json5`](.github/renovate.json5); see
[ADR 0011](docs/adr/0011-renovate-for-dependency-updates.md)). Updates arrive in
a weekly batch on Fridays and Saturdays Pacific after a 3-day release cooldown,
while security alerts open immediately. Major updates wait in the repository's
`Dependency Dashboard` issue until ticked.

- **CI and local tooling** (`.github/**`, `.pre-commit-config.yaml`,
  `scripts/requirements.txt`): minor, patch and digest updates are grouped and
  auto-merge once CI passes.
- **`deploys-on-merge`**: changes under `kubernetes/` (Helm charts, app
  images). Merging lets Argo CD apply them to the cluster within minutes.
- **`needs-make`**: k3s, the Argo CD chart, OpenTofu providers and Ansible
  collections. Merging changes nothing on the cluster until the `make` target
  named in the PR runs.

## Destroy

```bash
make destroy
```

This deletes all three VMs **and their disks**, including anything stored in
persistent volumes (game worlds). Back up what you want to keep first. OpenTofu
asks for confirmation before it deletes anything.

## Rebuild from zero

```bash
make rebuild
```

That is `make destroy` followed by `make up`. The VMs come back with new SSH
host keys, so `make up` clears the old ones from `known_hosts` for you. Argo CD
redeploys every workload from Git, but their data is not restored: a rebuilt
Palworld starts with an empty world.

## Repository layout

```
infra/       OpenTofu: Proxmox VMs for the k3s nodes, Ansible inventory
ansible/     Ansible: node baseline and k3s install; roles/router for the router's
             WireGuard peers, firewall rules and internal DNS
kubernetes/  What Argo CD deploys: argocd/ (itself and the app list),
             infra/ (MetalLB, External Secrets, monitoring), apps/ (Palworld)
docs/        adr/ decision records, plans/ runbooks, bootstrap.md one-time setup
Makefile     Entry points for all of the above
```

## Secrets

No secrets live in this repository, encrypted or otherwise. Files ending in
`.env.tpl` contain 1Password secret references (`op://vault/item/field`) and are
safe to commit. The real values are injected at run time:

```bash
op run --env-file=.env.tpl -- <command>
```

CI has no credentials at all: it only lints, and never runs `apply`. Argo CD
reads this public repo with no credentials. Secrets the cluster needs come from
1Password through External Secrets Operator: an `ExternalSecret` in Git (for
example `kubernetes/apps/palworld/externalsecret.yaml`) names the item and field,
and the operator creates the Kubernetes Secret. Only the read-only service
account token for the `homelab-k8s` vault is loaded by hand (`make eso-token`).
See [ADR 0008](docs/adr/0008-external-secrets-for-1password.md).

## Networking

Nothing is exposed on the public IP except the router's WireGuard listener.
Administration and friends' game traffic both arrive over WireGuard terminated
on the router. Friends' peers are restricted by the router firewall to the DNS
server and the game servers, so they can't reach the rest of the LAN.

Every game server gets a fixed address from the `192.168.8.48/29` block, and
friends' `AllowedIPs` and the firewall rule name that block, so adding a game
needs no change on either side. Internal names use `.internal`, served by
dnsmasq on the router from `dns_records` in `group_vars/router.yml`, with
AdGuard forwarding that zone to it ([ADR 0010](docs/adr/0010-dns-names-in-dnsmasq.md)).
macOS reserves `.local` for mDNS. Adding a name is one line there and
`make router`.

The WireGuard peers and the firewall rules that limit them are defined in
`ansible/inventory/group_vars/router.yml` and applied with `make router` (see
[ADR 0009](docs/adr/0009-router-config-as-code.md)). Peers belong to a group:
`admin` (the LAN and the router itself), `tunnel` (the game servers, and the
internet through the router) and `players` (the game servers only). To add a
friend, run `make wg-peer PEER=<name> GROUP=<group>` (it creates the key in
1Password as `wg-peer-<name>` and prints the line to paste under `wg_peers` in
that file), then run `make router-check` and `make router`, then hand over the config from `make wg-client PEER=<name>`. To
open a new game, add a destination to the groups that should reach it. To
remove someone, give their entry `state: absent` and run `make router`. Peers
have nicknames because this repo is public. Changes made to those peers or to
`homelab_*` firewall rules in the router's UI are overwritten by the next run;
everything else there is left alone.

**If the router is reset:** set up the WireGuard server in the UI, put the
server's private key back from the 1Password item `wg-server` (over SSH:
`uci set wireguard_server.main_server.private_key=<key>` and `.public_key=` the
`wg_server.public_key` from `group_vars/router.yml`, `uci commit`, then
`ifdown wgserver; ifup wgserver`), keep "allow access to the local network"
off, and run `make router`. Existing client configs keep working. If the key is
gone, every client needs a new config. For the `.internal` names, first set
AdGuard's upstream `[/internal/]127.0.0.1:53` and its private reverse DNS
server `127.0.0.1:53` (see [ADR 0010](docs/adr/0010-dns-names-in-dnsmasq.md));
`make router` then puts the names back and refuses to run until the upstream
line is there.

| Name | Address |
| --- | --- |
| Router, AdGuard DNS (`router.internal`) | `192.168.8.1` |
| Proxmox host (`homelab.internal`) | `192.168.8.150` |
| k3s nodes (`k3s-cp-1.internal`, `k3s-worker-1.internal`, `k3s-worker-2.internal`) | `192.168.8.11` - `192.168.8.13` |
| MetalLB `games` pool | `192.168.8.48/29`: Palworld `.48` (`palworld.internal`), the rest free for future games |
| MetalLB `general` pool | `192.168.8.56/29`: Traefik `.56` (`grafana.internal` and future web apps), Argo CD `.57` (`argocd.internal`) |
| DHCP pool | `192.168.8.100` - `192.168.8.249` |

## Hardware

| Component | Spec | Proxmox storage |
| --- | --- | --- |
| CPU | Intel i9-12900K (8 P-cores + 8 E-cores, 24 threads) | |
| RAM | 32GB DDR5 | |
| GPU | NVIDIA GTX 1080 (8GB, reserved for later passthrough) | |
| Boot | 500GB SATA SSD (Proxmox VE 9) | `local`, `local-lvm` |
| Fast storage | 1TB NVMe (k3s node boot disks) | `nvme-ssd-1tb` |
| Bulk storage | 1TB SATA SSD (application data) | `sata-ssd-1tb` |
| Backups | 2TB 7200rpm HDD | `hdd-2tb` |

The 32GB memory ceiling is the defining constraint of this project: the three
nodes take 27GB, leaving about 4GB for the Proxmox host.
