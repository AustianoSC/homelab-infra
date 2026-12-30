# Phase 7: GPU node with the Titan X and GTX 1080

Goal: both GPUs are usable from Kubernetes. A new VM, `k3s-gpu-1`, gets the
Titan X (Pascal, 12GB) and the GTX 1080 (8GB) passed through from Proxmox,
joins the cluster as a tainted GPU node, and advertises `nvidia.com/gpu: 2`.
"Done" means a test pod on `k3s-gpu-1` runs `nvidia-smi` and sees both cards,
GPU metrics are in Grafana, `make plan` shows no drift, and the node comes back
from `make rebuild` with no manual steps (the one-time Proxmox host changes
are in `docs/bootstrap.md`, like the API user).

This is the first phase of the [AI platform roadmap](ai-platform-roadmap.md).
Nothing here serves a model yet; that's phase 8. The design choices are in
[ADR 0013](../adr/0013-gpu-passthrough-to-a-k3s-node.md).

## Decisions

| Topic | Decision | Why |
| --- | --- | --- |
| Where the GPUs go | A dedicated k3s agent VM with PCI passthrough, not the GPUs on `k3s-worker-1` | Keeps GPU workloads in the GitOps flow (Argo CD, External Secrets, monitoring); a standalone VM with Docker would be a second way to deploy things. Merging onto `k3s-worker-1` would save about 1GB (a guest OS and k3s agent), but GPU work means driver reboots and the occasional GPU hang, and on a shared node each would disconnect Palworld players. Calls between nodes on one Proxmox bridge take well under a millisecond, so co-location gains no speed |
| Memory | Palworld's request from 10Gi to 1Gi (limit 14Gi to 6Gi); `k3s-worker-1` from 16GB to 10GB, `k3s-worker-2` from 8GB to 4GB; `k3s-gpu-1` gets 10GB | The nodes are given 27GB, and a month of Grafana metrics showed actual use well below the original allocations (Palworld peaked around 1.55GB; monitoring stayed comfortably under 4GB). Palworld's 10Gi request, not its use, was what held the memory. The total stays at 27GB, and a passed-through VM pins all its memory, so it must fit inside that, not on top |
| Driver | `nvidia-driver-580-server` from Ubuntu's archive, held with `apt-mark hold` | 580 is the last branch that supports Pascal; later branches drop the cards. Ubuntu's packages ship signed, prebuilt kernel modules for its kernels, so no DKMS builds on kernel updates |
| Container runtime | NVIDIA container toolkit on the node; k3s detects it and adds an `nvidia` containerd runtime | The k3s-documented path. The NVIDIA GPU Operator would install its own driver, which pulls toward branches newer than 580 |
| Scheduling | Label `nvidia.com/gpu.present=true` and taint `nvidia.com/gpu=present:NoSchedule` | Only pods that ask for a GPU land there, so the node's 10GB isn't taken by unrelated pods |
| Device plugin | NVIDIA `k8s-device-plugin` Helm chart, as an Argo CD Application | Advertises `nvidia.com/gpu`. No time-slicing: each GPU belongs to one model server in phase 8 |
| GPU metrics | `nvidia_gpu_exporter` (reads `nvidia-smi`), scraped by a `VMServiceScrape` | DCGM's support for Pascal is limited; `nvidia-smi` covers what matters (utilization, VRAM, temperature, power) |
| PCI devices in OpenTofu | Proxmox resource mappings (`titan-x`, `gtx-1080`), referenced by the VM | Passing a raw PCI address needs `root@pam`; a mapping can be used by `tofu@pve` with `Mapping.Use`. Mappings also keep host addresses out of `nodes.tf` |
| Firmware | `q35` machine and OVMF (UEFI) for `k3s-gpu-1` only | The usual combination for PCIe passthrough. Variables default to the current settings, so the existing three VMs don't change |

## What changes in the repo

| Path | Change |
| --- | --- |
| `kubernetes/apps/palworld/statefulset.yaml` | Memory request 1Gi, limit 6Gi; comments updated for the 10GB node |
| `infra/modules/proxmox-vm/` | Optional `machine`, `bios` and `pci_mappings` variables; an EFI disk when `bios = "ovmf"`; `hostpci` blocks from the mappings |
| `infra/gpu.tf` | New: `proxmox_hardware_mapping_pci` resources for the two GPUs |
| `infra/nodes.tf` | `k3s-worker-1` memory to 10240, `k3s-worker-2` to 4096; new `k3s-gpu-1` (VMID 321, `192.168.8.14`, 6 cores, 10GB, 30GB boot, 100GB data disk for model files, both GPU mappings, label and taint) |
| `infra/templates/hosts.yml.tftpl` | A `k3s_gpu` group, and per-host `k3s_node_labels` and `k3s_node_taints` |
| `ansible/roles/nvidia/` | New: driver 580, held; NVIDIA container toolkit, pinned; reboot when the driver changes; check `nvidia-smi` sees two GPUs |
| `ansible/roles/k3s_agent/templates/config.yaml.j2` | `node-label` and `node-taint` from host variables |
| `ansible/playbooks/site.yml` | Run `nvidia` on `k3s_gpu` before `k3s_agent`, so k3s finds the runtime when it starts |
| `ansible/inventory/group_vars/router.yml` | `k3s-gpu-1.internal` -> `192.168.8.14` |
| `kubernetes/argocd/applications/nvidia-device-plugin.yaml` | New: the device plugin chart, on the GPU node only |
| `kubernetes/argocd/applications/gpu-monitoring.yaml`, `kubernetes/infra/gpu-monitoring/` | New: the exporter, its `VMServiceScrape` and a Grafana dashboard ConfigMap |
| `.github/renovate.json5` | Track the container toolkit version; never propose a driver branch past 580 |
| `docs/bootstrap.md` | One-time Proxmox host setup for passthrough, and the `Mapping.*` privileges for `tofu@pve` |
| `docs/adr/0013-gpu-passthrough-to-a-k3s-node.md`, `README.md` | The ADR (accepted once built), hardware table, node list, diagram, address table, status line |

## Part 1: Make room

- [x] **1. Get a week of real numbers first.** Monitoring was a day old when
  this plan was written (2026-12-04: cluster 7.9GB, Palworld peak 1.55GB).
  Before changing anything, look at a week that includes a multi-player
  Palworld session, in Grafana or with:
  ```promql
  max_over_time(container_memory_working_set_bytes{namespace="palworld",container="palworld"}[7d])
  max_over_time((node_memory_MemTotal_bytes - node_memory_MemAvailable_bytes)[7d:5m])
  ```
  Palworld's memory grows with players and uptime (hence the nightly
  restart). If its peak is well above 3GB, raise the numbers in step 3
  before applying them.

- [x] **2. Back up the Palworld world.** The node VM is resized, not
  recreated, so the volume stays, but take a fresh copy off the node anyway,
  as in phase 2: copy `/palworld/backups/` (or the whole `Pal/Saved` folder)
  from the pod to the Mac and to `hdd-2tb`.

- [x] **3. Right-size Palworld.** In `kubernetes/apps/palworld/statefulset.yaml`,
  set `requests.memory: 1Gi` and `limits.memory: 6Gi`, and update the
  comments that describe a 16GiB node. The request is what the scheduler
  reserves, so it should cover normal use; the limit makes Kubernetes restart
  the container rather than let a leak squeeze the platform services on the
  same node. Merge when nobody is online (the pod restarts). Afterwards,
  `kubectl describe node k3s-worker-1` shows memory requests of about 1.1Gi
  instead of 10Gi.

- [x] **4. Shrink the workers.** In `infra/nodes.tf`, set `k3s-worker-1` to
  `memory = 10240` and `k3s-worker-2` to `memory = 4096`. `make plan` should
  show only those two memory values changing, in place. `make apply` reboots
  each VM, so Palworld and the monitoring stack restart; do it when nobody is
  playing. Check both rejoin (`kubectl get nodes`), allocatable memory is
  about 9.6Gi and 3.6Gi (`kubectl describe node`), and every pod is back to
  `Running`. The monitoring stack's requests sit well below 1Gi, which
  `k3s-worker-2`'s 4GB holds based on a month of Grafana history.

## Part 2: Hardware and the Proxmox host

- [x] **5. Hardware as installed.** The board is an ASUS PRIME Z690-P WIFI.
  Its only CPU-wired slot is the top PCIe 5.0 x16; the other three x16-size
  slots are wired x4 from the Z690 chipset, and they stay x4 whatever else
  is installed (nothing splits the CPU slot). All chipset slots share the
  chipset's DMI 4.0 x8 link (about 16 GB/s) with the chipset M.2 slots, SATA,
  USB and the network.
  - The Titan X is in the CPU slot: PCIe 3.0 x16 (the card's maximum), about
  16 GB/s. It serves the agent model.
  - The GTX 1080 is in the third slot for clearance: chipset, PCIe 3.0 x4,
  about 4 GB/s. Enough for layer-split inference, which passes only small
  activations between cards per token; bandwidth mostly sets model load
  time (8GB in a few seconds, once). Row split (tensor parallelism) would
  suffer at x4, and isn't worth using on these cards anyway.
  - Confirm the card is the Pascal Titan X: in `lspci -nn` it shows as
  `10de:1b00` (`10de:1b02` would be a Titan Xp, also Pascal; `10de:17c2`
  would be the Maxwell card). `lspci -vv` under each card's `LnkSta` shows
  the negotiated speed and width (`8GT/s`, `x16` and `x4`).
  - Power: the 850W PSU covers this pair (Titan X 250W, GTX 1080 180W,
  i9-12900K up to about 241W, about 60W for the rest: about 730W peak),
  so the cards run at their stock power limits.

- [ ] **6. Firmware settings.** VT-d on, Above 4G Decoding on, the iGPU as the
  primary display (so the host never initializes either NVIDIA card), and
  CSM off. Pascal has no Resizable BAR, so that setting doesn't matter for
  these cards.

- [ ] **7. Host passthrough setup** (one time, in `docs/bootstrap.md`):
  - IOMMU: Proxmox's kernel turns it on for Intel by default. Check
  `dmesg | grep -e DMAR -e IOMMU` shows it enabled.
  - Load VFIO at boot: `vfio`, `vfio_iommu_type1`, `vfio_pci` in
  `/etc/modules`.
  - Bind both cards, including their HDMI audio functions, to `vfio-pci` by
  ID in `/etc/modprobe.d/vfio.conf` (`options vfio-pci ids=...`, using the
  IDs `lspci -nn` shows for all four functions), and blacklist `nouveau`
  and `nvidia` on the host.
  - `update-initramfs -u -k all`, reboot, and check
  `lspci -nnk -d 10de:` shows `Kernel driver in use: vfio-pci` for all four.
  - Check each card is alone in its IOMMU group (together with its own audio
  function is fine): list `/sys/kernel/iommu_groups/*/devices/`.

- [x] **8. Give** `tofu@pve` **the mapping privileges.** Add `Mapping.Audit`,
  `Mapping.Modify` and `Mapping.Use` to the `TofuProvisioner` role
  (`pveum role modify TofuProvisioner --append --privs ...`), and record them
  in `docs/bootstrap.md`.

## Part 3: OpenTofu

- [x] **9. Extend the VM module.** Add optional variables, each defaulting to
  what the module does today so the existing VMs are untouched:
  - `machine` (default `null`, Proxmox's default), set to `q35` for the GPU
  node;
  - `bios` (default `seabios`), `ovmf` for the GPU node, with an `efi_disk`
  on the boot datastore when it's `ovmf`;
  - `pci_mappings` (default `[]`), one `hostpci` block per mapping name with
  `pcie = true`.
  Run `make plan` with no other change: it must show **no changes** to the
  three existing VMs.

- [x] **10. Add the mappings and the node.** `infra/gpu.tf` defines the two
  PCI mappings (`titan-x`, `gtx-1080`) with the host's PCI paths and IDs. In
  `infra/nodes.tf`, add:
  ```hcl
  k3s-gpu-1 = {
    vmid         = 321
    ip           = "192.168.8.14"
    role         = "agent"
    cores        = 6
    memory       = 10240
    boot_disk    = 30
    data_disk    = 100
    machine      = "q35"
    bios         = "ovmf"
    pci_mappings = ["titan-x", "gtx-1080"]
    labels       = ["nvidia.com/gpu.present=true"]
    taints       = ["nvidia.com/gpu=present:NoSchedule"]
  }
  ```
  The other nodes get empty defaults for the new fields (a `merge` with
  defaults in the locals keeps their entries short). The 100GB data disk on
  the SATA SSD holds model files through `local-path`, as game data does on
  `k3s-worker-1`. `.14` sits outside the DHCP pool, next to the other nodes.
  `make plan` shows one new VM, its user-data snippet and the two mappings.

- [x] **11. Inventory.** `hosts.yml.tftpl` adds a `k3s_gpu` group (hosts with
  `pci_mappings`) and writes `k3s_node_labels` and `k3s_node_taints` as host
  variables. `k3s_gpu` hosts stay in `k3s_agent` too.

## Part 4: Ansible

- [x] **12. Write the** `nvidia` **role.**
  - Install `nvidia-driver-580-server` and `nvidia-utils-580-server` and
  `apt-mark hold` them. Keep the branch in `roles/nvidia/defaults/main.yml`
  as `nvidia_driver_branch: "580"`, with a comment saying why it's pinned
  and with no `# renovate:` comment, so nothing proposes a newer branch.
  - Add NVIDIA's container toolkit apt repository and install
  `nvidia-container-toolkit` at a pinned version, with a `# renovate:`
  comment (`datasource=github-releases depName=NVIDIA/nvidia-container-toolkit`)
  and the file added to the Renovate regex manager's file patterns.
  - Reboot when the driver package changed (handler), then assert
  `nvidia-smi -L` lists two GPUs.

- [ ] **13. Labels and taints for k3s.** In the agent's `config.yaml.j2`, add
  `node-label` and `node-taint` lists from `k3s_node_labels` and
  `k3s_node_taints` when they're set. In `site.yml`, run the `nvidia` role on
  `k3s_gpu` before the `K3s agents` play. Run `make cluster`.
  - `kubectl get node k3s-gpu-1 --show-labels` shows the label, and
  `kubectl describe node k3s-gpu-1` shows the taint.
  - On the node, `grep nvidia /var/lib/rancher/k3s/agent/etc/containerd/config.toml`
  shows the `nvidia` runtime k3s added.
  - `kubectl get runtimeclass` lists `nvidia`. If this k3s version doesn't
  create it, add a `RuntimeClass` manifest with the device plugin in step 14.
  - A second `make cluster` reports no changes.

## Part 5: Kubernetes

- [ ] **14. Device plugin.** An Argo CD Application for the
  `nvidia-device-plugin` chart (`https://nvidia.github.io/k8s-device-plugin`,
  pinned version), with `runtimeClassName: nvidia`, a `nodeSelector` for
  `nvidia.com/gpu.present: "true"` and a toleration for the taint. Then
  `kubectl describe node k3s-gpu-1` shows `nvidia.com/gpu: 2` under
  Capacity and Allocatable.

- [ ] **15. GPU metrics.** `nvidia_gpu_exporter` as a DaemonSet on the GPU
  node (same selector and toleration, `runtimeClassName: nvidia`, no GPU
  request, since it only reads `nvidia-smi`), a `VMServiceScrape`, and the
  exporter's Grafana dashboard as a ConfigMap the Grafana sidecar loads.
  Check both GPUs appear in Grafana with temperature, power, utilization and
  memory.

- [ ] **16. Smoke test.** Apply by hand, then delete:
  ```yaml
  apiVersion: v1
  kind: Pod
  metadata:
    name: gpu-smoke
  spec:
    restartPolicy: Never
    runtimeClassName: nvidia
    nodeSelector: { nvidia.com/gpu.present: "true" }
    tolerations:
      - { key: nvidia.com/gpu, operator: Exists, effect: NoSchedule }
    containers:
      - name: cuda
        image: nvidia/cuda:12.9.1-base-ubuntu24.04
        command: ["nvidia-smi"]
        resources:
          limits: { nvidia.com/gpu: 2 }
  ```
  `kubectl logs gpu-smoke` lists the TITAN X (Pascal) and the GTX 1080 with
  driver 580. Use whatever 12.x tag is current; the point is a CUDA 12 image.

- [ ] **17. Validate and rebuild.** `make validate` and `make lint` pass. Then
  test the rebuild. `make rebuild` deletes every VM's disks, Palworld's world
  included, so copy the world off first (step 2) and restore it afterwards
  as in phase 2, or test on a quiet weekend. Check steps 13 to 16 pass again
  with no manual steps.

## Part 6: Docs

- [ ] **18. Docs.** In `README.md`: the hardware table (both GPUs, passed
  through to `k3s-gpu-1`), the architecture diagram and node list (new
  memory sizes), the address table (`k3s-gpu-1.internal`), the 32GB paragraph
  (measured use, right-sized nodes), and the phase 7 status line ticked. In
  `docs/bootstrap.md`: the host passthrough steps and the mapping privileges.
  Mark ADR 0013 accepted, and add a "Where the build differed" section here
  if it did.

## Rolling back

Remove `k3s-gpu-1` from `infra/nodes.tf` and `infra/gpu.tf` and run
`make apply`; drain and delete the node first (`kubectl drain k3s-gpu-1 --ignore-daemonsets --delete-emptydir-data`, `kubectl delete node k3s-gpu-1`).
Revert the device plugin and GPU monitoring Applications; Argo CD prunes them.
The right-sizing in Part 1 can stay, since it doesn't depend on the GPU node;
to undo it too, revert Palworld's resources and set the workers back to 16384
and 8192 with `make apply`. The host's VFIO binding can stay; it only means
the host never uses the cards.

## Notes

- **Memory for passed-through VMs is pinned.** Proxmox locks all of
`k3s-gpu-1`'s memory for DMA, so it counts fully against the host even when
idle. The module already disables ballooning, which passthrough requires.
- **Changing the driver branch is a decision, not an update.** A newer branch
doesn't support these cards. Moving off 580 means new GPUs.
- **CUDA images.** Use CUDA 12.x images built for compute capability 6.1.
CUDA 13 images won't run kernels on Pascal. This matters most in phase 8,
where `llama.cpp`'s published CUDA images must be checked for `sm_61`
support or built from source.
- **No live migration or RAM snapshots.** Proxmox can't live-migrate a VM
with passed-through PCI devices or snapshot its memory. That's fine on a
single host; disk backups still work.

## Where the build differed

- **Memory sizing.** A month of Grafana metrics showed lower real usage than the
  initial day-one estimate, so `k3s-worker-1` moved to 10GB (`10240`),
  `k3s-worker-2` to 4GB (`4096`), Palworld's request to `1Gi` (limit `6Gi`),
  and `k3s-gpu-1` got 10GB (`10240`) instead of 6GB — keeping the total at
  27GB while giving the GPU node extra room for model loading and host-side
  buffers.
- **Proxmox 9 / Linux 7.0 host VFIO config.** Proxmox 9 marks `/etc/modules`
  obsolete, so VFIO modules live in `/etc/modules-load.d/vfio.conf`. Kernel
  `7.0.2-6-pve` also ships `nova_core`, which is blacklisted alongside
  `nouveau`, `nvidia`, and `nvidiafb`, with `softdep` rules in
  `/etc/modprobe.d/vfio.conf` so `vfio-pci` claims the HDMI audio functions
  before `snd_hda_intel`.
- **OpenTofu PCI mapping resource.** `bpg/proxmox` 0.127 deprecates
  `proxmox_virtual_environment_hardware_mapping_pci`, so `infra/gpu.tf` uses
  `proxmox_hardware_mapping_pci` and omits `.0` on PCI paths (`0000:01:00`,
  `0000:05:00`) so Proxmox maps both VGA and HDMI audio functions together.
- **State backend.** OpenTofu state moved from AWS S3 to Cloudflare R2 before
  `make plan` ran (see [ADR 0019](../adr/0019-encrypted-state-in-cloudflare-r2.md)).

## After phase 7

Phase 8 deploys `llama-server` on each GPU and benchmarks the models; see
[the phase 8 plan](phase-8-inference.md) and the
[roadmap](ai-platform-roadmap.md). Before phase 9 adds the platform services
to `k3s-worker-1`, re-check its memory with a few weeks of history. If the
host gets 64GB later, the obvious uses are Langfuse, a larger GPU node for
experiments, and headroom on `k3s-worker-1`.
