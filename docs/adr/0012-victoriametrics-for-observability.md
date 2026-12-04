# 0012. VictoriaMetrics, VictoriaLogs and Grafana for observability

Status: Accepted (2026-12). Built in phase 6; see
[the plan](../plans/phase-6-observability.md).

## Context

The cluster needs metrics (CPU, memory, disk, pod restarts and OOM kills) and
searchable pod logs, and it will run more later: portfolio projects, LLM
servers and agents. The defining constraint is memory. The three nodes take
27GB of the host's 32GB, and Palworld alone is allowed 14Gi on
`k3s-worker-1`. Whatever watches the cluster must be small, must stay off
Palworld's node, and must not need hand-written scrape configs for every new
app.

Proxmox already graphs the host's own CPU, memory and disks in its UI, so the
host isn't part of this.

## Decision

Run the `victoria-metrics-k8s-stack` Helm chart as one Argo CD Application
(`monitoring`), with this repo's `kubernetes/infra/monitoring/values.yaml`.

- **VictoriaMetrics, not Prometheus.** Both are pull-based and speak PromQL,
  and the operator converts Prometheus Operator `ServiceMonitor` and
  `PodMonitor` objects, so dashboards, queries and manifests carry over to a
  Prometheus shop. VictoriaMetrics keeps the same data in a fraction of the
  RAM and disk, which is the constraint here.
- **VictoriaLogs, not Loki.** It ships in the same chart and operator, so
  there is one upgrade stream. A `VLAgent` DaemonSet tails every pod's logs, so
  a new workload is logged with no configuration, and Grafana queries the
  store through the VictoriaLogs datasource plugin.
- **The umbrella chart, not standalone charts.** It brings the operator,
  Grafana, `kube-state-metrics`, `node-exporter` and about twenty Kubernetes
  and node dashboards, and a new app's metrics are one small `VMServiceScrape`
  (or `ServiceMonitor`). The cost is the operator, about 100MiB, and
  `ServerSideApply` for its large CRDs, as MetalLB and External Secrets
  already use.
- **Everything with state runs on `k3s-worker-2`** (8GB, 50GB data disk) via
  `nodeSelector`: the metrics store (`30d`, `15Gi`), the log store (`14d`,
  `10Gi`), the agent, the operator and Grafana. Only the two small DaemonSets,
  `node-exporter` and `vlagent`, run on every node. Volumes use `local-path`
  as in [ADR 0006](0006-local-path-over-longhorn.md), and half of that disk
  stays free.
- **Grafana is stateless.** Datasources and dashboards come from ConfigMaps
  rendered from Git. Its admin login is an `ExternalSecret` reading the
  `grafana` item in the `homelab-k8s` vault
  ([ADR 0008](0008-external-secrets-for-1password.md)).
- **Grafana sits behind Traefik** at `http://grafana.internal`, which resolves
  to Traefik's address `192.168.8.56`. MetalLB gives out addresses and works
  for any TCP or UDP; Traefik shares one of them between HTTP apps by
  hostname. The `general` pool has eight addresses, so web apps use Traefik
  and keep an address of their own for things that aren't HTTP. Plain HTTP,
  because the traffic is on the LAN or inside WireGuard.
- **Alerting is off.** Alertmanager isn't installed. `vmalert` stays, with its
  notifier set to a blackhole, because the bundled Kubernetes dashboards read
  recording rules it computes.
- **Control-plane scrape targets are off.** k3s runs etcd, the controller
  manager, the scheduler and kube-proxy inside its own process, not as pods,
  so their targets would only show as down.

## Alternatives

- **kube-prometheus-stack.** The name everyone recognizes, and the dashboards
  are the same. It needs roughly twice the memory for the same data, which
  this host can't spare.
- **Standalone `victoria-metrics-single`, `vmagent` and `grafana` charts.**
  About 100MiB lighter, with no operator and no CRDs, but scrape configs and
  dashboards are then hand-maintained.
- **Loki with Promtail or Alloy.** The common pairing with Grafana, but a
  second stack to run and upgrade, and heavier than VictoriaLogs.
- **A dedicated MetalLB address for Grafana,** as Argo CD has. It would skip a
  hop, but it uses one of eight addresses and doesn't build the Ingress
  pattern later apps will use. Argo CD keeps its own address so it is
  reachable when Traefik isn't.
- **Scraping Proxmox,** to put host metrics in the same Grafana. Useful once
  the GPU is passed through to a VM, but it's a change on the host that
  `make rebuild` can't reproduce, so it waits.

## Consequences

- Grafana at `http://grafana.internal` shows the nodes, pods, Argo CD and
  Traefik metrics, and Explore searches the logs of every namespace, with no
  per-app work.
- On `k3s-worker-2` the stack requests about 830MiB of memory, and its limits
  add up to 3GiB, which that node's 8GB can hold even if every component
  reached its limit. The other two nodes carry only `node-exporter` and
  `vlagent`, about 64MiB of requests each. The numbers are guesses until
  `kubectl top` has shown a few days of real use; tune them in `values.yaml`.
- Only LAN devices and `admin` WireGuard peers can open Grafana: `grafana.internal`
  is in the `general` block, and friends are allowed only the `games` block.
- Grafana downloads the VictoriaLogs plugin at start-up. With no internet
  access from the cluster it doesn't start.
- Metrics and logs are history, not data. A rebuild starts them empty, as it
  does Palworld's world.
- Chart updates arrive as Renovate PRs labelled `deploys-on-merge`.
- Nothing alerts. A full disk or an OOM kill shows in Grafana only if someone
  looks, until alerting is added.
