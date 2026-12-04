# Phase 6: Observability with VictoriaMetrics, VictoriaLogs and Grafana

Goal: you can see what the cluster and its workloads are doing in Grafana —
both metrics (CPU, memory, disk, network, pod restarts and OOMs) and container
logs across every namespace — with dashboards and datasources provisioned from
Git, credentials from 1Password, and room left on the 32GB host for portfolio
apps, LLMs and agents. "Done" means Grafana is reachable at
`http://grafana.internal` through Traefik, shows live metrics and searchable
pod logs for all three k3s nodes and running workloads, survives a rebuild, and
Renovate watches the chart automatically.

This phase builds on phase 3 (External Secrets for Grafana's login), phase 4b
(`grafana.internal` in dnsmasq) and phase 5 (Renovate picks up the new chart
from day one). Alerting (Alertmanager + webhooks) and Proxmox host metrics are
deferred until wanted, so this phase stays lean and 100% inside Kubernetes. The
design choices will be recorded in
[ADR 0012](../adr/0012-victoriametrics-for-observability.md).

## Decisions

| Topic | Decision | Why |
| --- | --- | --- |
| Metrics engine | VictoriaMetrics, not Prometheus | The 32GB memory ceiling is the defining constraint of this homelab (especially with future portfolio apps, LLMs and agents). VictoriaMetrics uses 3–5x less RAM and disk than Prometheus while speaking PromQL (`MetricsQL`) and supporting standard Prometheus `ServiceMonitor` / `PodMonitor` CRDs |
| Log aggregation | VictoriaLogs (`vlsingle` + `vlagent`) in the same chart, not Loki | Already bundled into `victoria-metrics-k8s-stack` (one chart, one operator, one upgrade stream). Much lighter and simpler to operate than Loki (~150–200 MiB total), collects pod stdout/stderr from every node automatically via `vlagent`'s `k8sCollector` DaemonSet, and wires straight into Grafana Explore |
| Chart | `victoria-metrics-k8s-stack` (umbrella chart) | Installs the operator, `VMSingle`, `VMAgent`, `VMAlert`, `VLSingle`, `VLAgent`, Grafana, `kube-state-metrics` and `node-exporter` in one Argo CD Application, with 20+ pre-wired Kubernetes and node dashboards and CRD-based scrape discovery for future apps. Worth the ~80–100 MiB operator overhead over maintaining raw scrape configs and dashboard JSONs by hand |
| Placement | Pin stateful and control components to `k3s-worker-2` (`nodeSelector`) | `k3s-worker-1` (16GB) is spoken for by Palworld (`requests: 10Gi`, `limits: 14Gi`), and storage is `local-path` ([ADR 0006](../adr/0006-local-path-over-longhorn.md)). Pinning to `k3s-worker-2` (8GB RAM, 50GB data disk) keeps metrics and logs off Palworld's node. Only the two tiny DaemonSets (`node-exporter` and `vlagent`) run on all three nodes (including `k3s-cp-1`) |
| Retention & storage | Metrics: `30d` / `15Gi` PVC (`VMSingle`). Logs: `14d` / `10Gi` PVC (`VLSingle`) | `25Gi` combined fits comfortably inside `k3s-worker-2`'s 50GB SATA data disk with half the disk left free. 30 days of metrics catches capacity trends and leaks; 14 days of pod logs is plenty for debugging crashes and agent runs |
| Grafana storage | Stateless (`persistence.enabled: false`) | Datasources and dashboards are provisioned from ConfigMaps by the Grafana sidecar. Stateless avoids `ReadWriteOnce` volume lock contention during upgrades and keeps all dashboards in Git |
| Grafana login | Admin user/password from 1Password (`homelab-k8s` vault) via External Secrets | Reuses the phase 3 pattern (`admin.existingSecret: grafana-admin`); no generated secrets left inside Helm state |
| Exposing Grafana | Behind Traefik (`Ingress`, `grafana.internal` -> `192.168.8.56`), plain HTTP | First app behind Traefik (as noted in the README). Avoids burning another IP from the 8-IP `general` pool (`192.168.8.56/29`), establishes the Ingress pattern for future portfolio apps and LLM UIs, and needs no cert warnings since traffic is already LAN or WireGuard-encrypted |
| Alerting | Deferred: `alertmanager.enabled: false`, `vmalert.enabled: true` with `notifier.blackhole: "true"` | Keeps Alertmanager off to save RAM, while keeping `vmalert` (~30–40 MiB) on so it evaluates the recording rules that the bundled Kubernetes Grafana dashboards query (without `vmalert`, several cluster compute panels show "No data") |
| k3s control-plane targets | Disable `kubeEtcd`, `kubeControllerManager`, `kubeScheduler`, `kubeProxy` scraping for now | k3s embeds those components on `127.0.0.1` instead of running them as pods; leaving them enabled creates broken scrape targets with zero endpoints. Re-enable later if you want etcd metrics (see Notes) |
| Proxmox host metrics | Out of scope for phase 6 | Proxmox already has built-in RRD graphs in its UI. Skipping host exporters keeps phase 6 100% inside Kubernetes so `make rebuild` reproduces everything with zero host changes |

## What changes in the repo

| Path | Change |
| --- | --- |
| `kubernetes/argocd/applications/monitoring.yaml` | New: the `victoria-metrics-k8s-stack` chart (`ServerSideApply=true` for operator CRDs) |
| `kubernetes/argocd/applications/monitoring-config.yaml` | New: syncs plain manifests in `kubernetes/infra/monitoring/` (the Grafana `ExternalSecret`, and later custom `VMServiceScrape`s or dashboards) |
| `kubernetes/infra/monitoring/values.yaml` | New: tuned chart values pinned to `k3s-worker-2`, metrics (`30d` / `15Gi`) + logs (`14d` / `10Gi`), Traefik Ingress, `alertmanager` off, k3s-friendly scrape targets |
| `kubernetes/infra/monitoring/externalsecret.yaml` | New: builds the `grafana-admin` Secret from 1Password (`homelab-k8s`) |
| `ansible/inventory/group_vars/router.yml` | Add `grafana.internal` pointing at Traefik (`192.168.8.56`) |
| `docs/adr/0012-victoriametrics-for-observability.md`, `docs/adr/README.md` | New: the decisions above, indexed in `docs/adr/README.md` |
| `docs/bootstrap.md`, `README.md` | Add `grafana` to the `homelab-k8s` secrets table, document `grafana.internal` and Traefik Ingress, tick phase 6 in `README.md` |

## Part 1: Secret and DNS

- [ ] **1. Create the Grafana login item in 1Password.** In the `homelab-k8s`
  vault (the vault External Secrets reads), create a Login item named `grafana`
  with fields `username` (e.g. `admin`) and `password` (generated). Check that
  the field labels are unique (`username`, `password`) — the 1Password SDK
  provider rejects duplicate labels in an item.

- [ ] **2. Add `grafana.internal` to router DNS.** In
  `ansible/inventory/group_vars/router.yml`, under `dns_records`, point
  `grafana.internal` at Traefik's MetalLB address (`192.168.8.56`):
  ```yaml
  - { name: grafana.internal, ip: 192.168.8.56 }
  ```
  Run `make router-check` (should show only the three new `dhcp.homelab_dns_grafana_internal`
  lines), then `make router`. Verify from your Mac:
  ```zsh
  dig +short grafana.internal @192.168.8.1   # 192.168.8.56
  ```
  Nothing serves that host yet, so `curl -i http://grafana.internal` should
  return a `404` from Traefik (proving DNS -> MetalLB -> Traefik works before
  Grafana even exists).
  *Status:* the record is in `router.yml`. `make router-check` and
  `make router` have to run from the LAN, so they are still to do.

## Part 2: Manifests and offline validation

- [x] **3. Write `kubernetes/infra/monitoring/externalsecret.yaml`.** Builds
  the `grafana-admin` Secret (keys `admin-user` and `admin-password`) from the
  `grafana` item's `username` and `password` fields, as `palworld` does.

- [x] **4. Write `kubernetes/infra/monitoring/values.yaml`.** The file is the
  single copy of the settings (see the Decisions table for why). In short:
  everything but the `node-exporter` and `vlagent` DaemonSets has a
  `nodeSelector` for `k3s-worker-2`; `vmsingle` keeps 30 days on `15Gi` and
  `vlsingle` 14 days on `10Gi`; `vlagent` is on with a toleration for the
  control-plane taint; Grafana is stateless, reads its login from
  `grafana-admin`, loads the `victoriametrics-logs-datasource` plugin and has
  an Ingress for `grafana.internal`; Alertmanager and the four k3s
  control-plane scrape targets are off; `vmalert` stays on with
  `notifier.blackhole`; and `argocdReleaseOverride: monitoring` makes the
  chart's scrape selectors match the release name Argo CD gives it.
  Checked by rendering chart 0.99.1 with these values (`helm template`): a
  `VMSingle`, `VMAgent`, `VMAlert`, `VLSingle` and `VLAgent`, a Grafana
  Deployment on `k3s-worker-2` with the `grafana-admin` Secret and the plugin,
  the Ingress, and a datasource ConfigMap with `VictoriaMetrics` and
  `VictoriaLogs (DS)`. The `VictoriaMetrics (DS)` datasource is left out by the
  chart because its plugin isn't installed, which is intended.

- [x] **5. Add the two Argo CD Applications.** `monitoring.yaml` (the chart,
  `targetRevision: 0.99.1`, release name `monitoring`, `ServerSideApply` for
  the operator's large CRDs) and `monitoring-config.yaml` (only
  `externalsecret.yaml` from `kubernetes/infra/monitoring`, with
  `SkipDryRunOnMissingResource` because the `ExternalSecret` CRD may not exist
  on the first sync), the same chart-plus-config split as `metallb` and
  `external-secrets`. `0.99.1` was the newest chart on 2026-12-03; Renovate
  keeps it current from here.

- [x] **6. Validate offline before pushing.** `make validate` (`helm template`
  and `kubeconform`) passes: four charts render and 149 resources are valid,
  none invalid; the 63 skipped are VictoriaMetrics custom resources the schema
  catalog has no schema for. `pre-commit run --all-files` and `ansible-lint`
  pass. Run `make lint` before pushing too. Note that `validate_k8s.py` picks up the
  new Applications automatically — no changes to `scripts/validate_k8s.py` or
  `.github/renovate.json5` are needed.

## Part 3: Deploy and verify

- [ ] **7. Commit, push and watch Argo CD sync.** Do steps 1 and 2 first: with
  no `grafana` item the ExternalSecret fails and Grafana never starts. Give the operator,
  `syncJob` and Grafana (plugin download on first start) 2–3 minutes to settle.

  | Check | Command | Expected |
  | --- | --- | --- |
  | Applications | `kubectl -n argocd get applications` | `monitoring` and `monitoring-config` Synced and Healthy |
  | Secret synced | `kubectl -n monitoring get externalsecret grafana-admin` | Status `SecretSynced`, Ready `True` |
  | Pod placement | `kubectl -n monitoring get pods -o wide` | All pods Running; everything on `k3s-worker-2` except `node-exporter` (3 pods) and `vlagent` (3 pods: `cp-1`, `worker-1`, `worker-2`) |
  | Storage | `kubectl -n monitoring get pvc` | `vmsingle` (`15Gi`) and `vlsingle` (`10Gi`) both `Bound` on `local-path` |
  | Ingress | `kubectl -n monitoring get ingress` | `grafana.internal` pointing at Traefik (`192.168.8.56`) |
  | Memory footprint | `kubectl top nodes` and `kubectl -n monitoring top pods` | `k3s-worker-2` comfortably within 8GB; `k3s-worker-1` untouched aside from `node-exporter` + `vlagent` (~50 MiB total) |

  If Argo CD shows an out-of-sync diff on the operator's validating webhook CA
  bundle (similar to MetalLB in `metallb.yaml`), add an `ignoreDifferences`
  entry for it in `monitoring.yaml` with `RespectIgnoreDifferences=true`.

- [ ] **8. Verify Grafana metrics and logs.** Open `http://grafana.internal` in
  a browser (from the LAN or an `admin` WireGuard peer — `players` peers remain
  blocked by the router firewall) and log in with the `grafana` credentials
  from 1Password:
  - **Node Exporter / Nodes:** All three nodes (`k3s-cp-1`, `k3s-worker-1`,
    `k3s-worker-2`) appear with live CPU, memory and disk graphs.
  - **Kubernetes / Compute Resources / Namespace (Pods):** Check `palworld`
    (memory usage vs. its 14Gi limit) and `monitoring` (total stack RAM).
  - **VictoriaMetrics - single-node** and **vmagent:** Confirm active scrape
    targets are `UP` and there are zero failed targets.
  - **Explore -> `VictoriaLogs (DS)`:** Run a LogsQL query such as `*` or
    `kubernetes.pod_namespace:palworld` and confirm live pod logs from
    `palworld`, `argocd`, `monitoring` and `kube-system` appear.

- [ ] **9. Docs.** Written: `docs/adr/0012-victoriametrics-for-observability.md`
  (indexed in `docs/adr/README.md`), the `grafana` row in the `homelab-k8s`
  table in `docs/bootstrap.md`, and in `README.md` the phase 6 status line,
  the Grafana paragraph under "Use it", `monitoring` in the repository layout
  and Traefik's row in the address table. Still to do once step 8 passes: tick
  the phase 6 checkbox in `README.md`, and tick the boxes in this plan.

## Rolling back

Revert the commit that added `monitoring.yaml`, `monitoring-config.yaml` and
`kubernetes/infra/monitoring/`. Argo CD prunes the resources (`prune: true`).
If the `monitoring` namespace or `local-path` PVCs remain, delete them with
`kubectl delete namespace monitoring`. Remove `grafana.internal` from
`ansible/inventory/group_vars/router.yml` and run `make router`. Nothing else
in the cluster depends on the monitoring stack.

## Notes

- **Renovate tracks the chart automatically.** `.github/renovate.json5` already
  watches `kubernetes/argocd/applications/*.yaml` with the `argocd` manager, so
  `victoria-metrics-k8s-stack` updates arrive as `deploys-on-merge` PRs in the
  Friday batch with no Renovate config changes.
- **Scraping future portfolio apps, LLMs and Hermes agent:** Any workload that
  exposes a `/metrics` endpoint (FastAPI, Go, Ollama/vLLM, Traefik, Argo CD,
  ESO) is picked up automatically by dropping a small `VMServiceScrape` (or
  Prometheus `ServiceMonitor`, which `victoria-metrics-operator` converts
  automatically) next to the app's manifests. Their stdout/stderr logs are
  collected automatically by `vlagent` with no per-app config.
- **Exposing k3s control-plane metrics later:** To scrape embedded etcd,
  controller-manager or scheduler on `k3s-cp-1`, add `etcd-expose-metrics: true`
  and the bind-address flags in `ansible/roles/k3s_server/templates/config.yaml.j2`,
  run `make cluster`, and flip `kubeEtcd` / `kubeControllerManager` /
  `kubeScheduler` back on with `endpoints: ["192.168.8.11"]`.
- **Proxmox host / GPU metrics later:** When you pass through the GTX 1080 or
  want the 2TB backup HDD in Grafana, Proxmox has a built-in Metric Server
  (Datacenter -> Metric Server -> InfluxDB) that can push straight to
  `VMSingle`'s `/write` endpoint, or you can run `nvidia/dcgm-exporter` on the
  GPU workload.
- **Friends can't reach Grafana:** `grafana.internal` resolves to `192.168.8.56`
  (the `general` pool), while the `players` and `tunnel` WireGuard groups are
  restricted to `192.168.8.48/29` (`games`). Only LAN devices and `admin`
  WireGuard peers can reach it.

## After phase 6

1. **Optional: Alerting.** Turn `alertmanager.enabled: true`, remove
   `notifier.blackhole`, and wire a webhook (Discord, ntfy or Pushover) from
   1Password via External Secrets for disk pressure, OOMKills, Argo CD sync
   failures and 1Password token expiry.
2. **Nice to have:** `k8s_gateway` once several apps sit behind Traefik,
   off-host backups of the Palworld volume, and Reloader.
