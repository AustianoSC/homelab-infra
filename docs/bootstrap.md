# One-time setup

What has to exist before `make up` works. Do this once per environment; none of
it is managed by this repo, because it is what the repo's own tooling needs.

## Tools

On the WSL desktop, install OpenTofu (the `deb` method from
[opentofu.org](https://opentofu.org/docs/intro/install/)), Ansible and
ansible-lint through `pipx`, and `kubectl`, `helm` and the 1Password CLI from
their own docs. On macOS:

```bash
brew install opentofu ansible ansible-lint kubectl helm 1password-cli tflint pre-commit
```

On every machine, run `make hooks` once in the clone, to install the git
pre-commit hooks (see the README).

## Proxmox

1. Create an API user and token for OpenTofu, on the Proxmox host (not in a VM):

   ```bash
   pveum user add tofu@pve --comment "OpenTofu"
   pveum role add TofuProvisioner --privs "<privileges from the bpg/proxmox docs for your PVE version>"
   pveum role modify TofuProvisioner --append --privs "Mapping.Audit Mapping.Modify Mapping.Use"
   pveum acl modify / --users tofu@pve --roles TofuProvisioner
   pveum user token add tofu@pve provider --privsep 0
   ```

   The `Mapping.*` privileges allow `tofu@pve` to manage Proxmox PCI resource
   mappings (`infra/gpu.tf`) and attach them to `k3s-gpu-1` without `root@pam`.

2. Store the token in 1Password as the **full string**
   `tofu@pve!provider=<secret>`, not just the secret. The provider rejects
   anything else ("must be in the format USER@REALM!TOKENID=UUID").
3. The provider also uploads cloud-init snippets over SSH as root, and it only
   reads `ssh-agent`, not `~/.ssh/config`. Put your public key in root's
   `authorized_keys` on the host, then on each machine:

   ```bash
   ssh-add ~/.ssh/id_ed25519
   ssh-add -L          # the key must be listed
   ```

   An empty agent shows up as `EOF`, `connection reset`, or `unable to
   authenticate` during `tofu apply`, and repeated failures make sshd back off
   for a while. On macOS with the 1Password SSH agent (`IdentityAgent` in
   `~/.ssh/config`), also export `SSH_AUTH_SOCK="$HOME/Library/Group Containers/2BUA8C4S2C.com.1password/t/agent.sock"`
   in `~/.zshrc` so the provider sees the agent.
4. A machine that isn't the one that first applied needs its public key in
   `local.ssh_public_keys` in `infra/access.tf`, then an apply, so every machine
   renders identical cloud-init.

The storage names used in `infra/nodes.tf` (`nvme-ssd-1tb`, `sata-ssd-1tb`) must
exist on the host as directory storages with `images` and `snippets` enabled,
and `local` must allow `import` for the Ubuntu cloud image.

### GPU passthrough (one-time host setup)

1. In UEFI/BIOS (ASUS PRIME Z690-P WIFI): enable VT-d and Above 4G Decoding,
   set the Intel iGPU as primary display (so the host never initializes either
   NVIDIA card), and disable CSM.
2. On the Proxmox host, load VFIO modules at boot (`/etc/modules-load.d/vfio.conf`):

   ```text
   vfio
   vfio_iommu_type1
   vfio_pci
   ```

3. Bind both GPUs and their HDMI audio functions (IDs from `lspci -nn -d 10de:`)
   to `vfio-pci` in `/etc/modprobe.d/vfio.conf`:

   ```text
   options vfio-pci ids=10de:1b00,10de:10ef,10de:1b80,10de:10f0
   softdep nouveau pre: vfio-pci
   softdep nvidia pre: vfio-pci
   softdep nova_core pre: vfio-pci
   softdep snd_hda_intel pre: vfio-pci
   ```

4. Blacklist host NVIDIA drivers in `/etc/modprobe.d/blacklist-gpu.conf`:

   ```text
   blacklist nouveau
   blacklist nvidia
   blacklist nvidiafb
   blacklist nova_core
   ```

5. Rebuild initramfs and reboot:

   ```bash
   update-initramfs -u -k all
   reboot
   ```

   After reboot, `lspci -nnk -d 10de:` should show `Kernel driver in use: vfio-pci`
   for all four functions (`01:00.0`, `01:00.1`, `05:00.0`, `05:00.1`), and each
   card should share its IOMMU group only with its own audio function.

## Network

- The router's DHCP pool must not overlap the node addresses
  (`192.168.8.11` - `.14`) or the MetalLB pools (`192.168.8.48/29` and
  `192.168.8.56/29`). The GL.iNet default pool is `.100` - `.249`.
- Give the Proxmox host a DHCP reservation, since it sits inside that pool.
- The `.internal` names are `dns_records` in
  `ansible/inventory/group_vars/router.yml`, served by dnsmasq and applied with
  `make router` ([ADR 0010](adr/0010-dns-names-in-dnsmasq.md)). AdGuard answers
  clients and forwards `*.internal` to dnsmasq. Only `homelab.internal` is
  required by code: without it `make plan` and `make apply` can't reach
  Proxmox. After a router reset, in AdGuard Home (Settings, DNS settings) add
  `[/internal/]127.0.0.1:53` under Upstream DNS servers and set Private reverse
  DNS servers to `127.0.0.1:53`, then run `make router`. It adds the names and
  refuses to run until that upstream line is there. DHCP reservations stay
  manual.

## Secrets (1Password, vault `homelab`)

| Item | Field | Used by | Notes |
| --- | --- | --- | --- |
| `proxmox-tofu` | `token` | OpenTofu | The full token string, see above |
| `tofu-state` | `password` | OpenTofu | The state encryption passphrase. **If it's lost the state can't be read.** |
| `r2-tofu-state` | `access-key-id`, `secret-access-key`, `endpoint` | OpenTofu | Bucket-scoped Cloudflare R2 API token (`Object Read & Write`) and S3 endpoint (`https://<account-id>.r2.cloudflarestorage.com`) |
| `k3s` | `password` | Ansible | The cluster join token. It is baked in at install time, so it can't be changed later |
| `homelab-eso-service-account` | `credential` | `make eso-token` | The 1Password service account token External Secrets uses (read-only on the `homelab-k8s` vault, with an expiry). It lives here, not in `homelab-k8s` |
Generate the two random ones with:

```bash
op item create --vault homelab --category password --title tofu-state --generate-password='64,letters,digits'
op item create --vault homelab --category password --title k3s --generate-password='64,letters,digits'
```

The router's WireGuard keys are kept in this vault too, as items with the key in
the `password` field (see [ADR 0009](adr/0009-router-config-as-code.md)). They
are created once, from the router, without printing a key (the commands are in
[the phase 4 plan](plans/phase-4-router-as-code.md), step 3):

| Item | Field | Used by | Notes |
| --- | --- | --- | --- |
| `wg-server` | `password` | recovery | The router's WireGuard private key. Setting it back after a factory reset keeps every client config working |
| `wg-server` | `endpoint` | `make wg-client` | `host:port` friends connect to: the router's public IP or DDNS name and `51820`, never a LAN address (`192.168.8.1` works only at home, and the client then fails to connect without an error). A custom text field, kept out of Git because the repo is public |
| `wg-peer-<name>` | `password` | `make wg-client` | One per peer in `group_vars/router.yml`: that peer's WireGuard private key. Put who the nickname is in the item's notes |

Add the endpoint with `op item edit wg-server --vault homelab 'endpoint[text]=<host>:51820'`.

## Secrets for the cluster (1Password, vault `homelab-k8s`)

A second, small vault holds only what workloads running on the cluster need.
External Secrets Operator reads it with a service account that has **read-only**
access to this vault and an expiry, so keep Proxmox, state and join secrets out
of it. See [ADR 0008](adr/0008-external-secrets-for-1password.md).

| Item | Field | Used by |
| --- | --- | --- |
| `palworld` | `server-password`, `admin-password` | `kubernetes/apps/palworld/externalsecret.yaml` |
| `grafana` | `username`, `password` | `kubernetes/infra/monitoring/externalsecret.yaml`: Grafana's admin login. Create it before the first sync, or the Grafana pod waits for its Secret |

Create the service account in 1Password on the web (Developer, Infrastructure
Secrets, Service Accounts), save its token as the item
`homelab-eso-service-account` in the `homelab` vault (table above), then run
`make eso-token`. It is also part of `make up`. To renew an expiring token,
create a new one, update that item's `credential` field and run
`make eso-token` again. A new app adds its items here and an `ExternalSecret`
next to its manifests.

## State bucket (Cloudflare R2)

State lives in the Cloudflare R2 bucket named in `infra/backend.tf`
(`homelab-tofu-state`), accessed through OpenTofu's S3-compatible backend with
native lockfile locking (`use_lockfile = true`).

1. In the Cloudflare dashboard under **R2 Object Storage**, create the bucket
   `homelab-tofu-state` with public access disabled.
2. Under **Manage R2 API Tokens**, create a token with **Object Read & Write**
   scoped to `homelab-tofu-state` only.
3. Save the Access Key ID, Secret Access Key, and S3 endpoint
   (`https://<account-id>.r2.cloudflarestorage.com`) in 1Password as the
   `r2-tofu-state` item listed above.

`infra/.env.tpl` injects `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY` and
`AWS_ENDPOINT_URL_S3` via `op run`, and the `Makefile` unsets `AWS_PROFILE` so
any AWS CLI profile in your shell doesn't interfere. The state is also encrypted
client-side, so the bucket never holds readable state. See
[ADR 0019](adr/0019-encrypted-state-in-cloudflare-r2.md).

## Then

Make the repo public (Argo CD pulls it without credentials), then run
`make up`. The GitOps and Palworld steps are in
[the phase 2 plan](plans/phase-2-gitops-palworld.md).

## Dependency updates (GitHub)

To enable automated dependency PRs and safe auto-merge for CI/tooling updates
(see [ADR 0011](adr/0011-renovate-for-dependency-updates.md)):

1. In GitHub Settings, General, tick **Allow auto-merge**.
2. In Settings, Rules, Rulesets, create a branch ruleset for `main` with
   **Require status checks to pass** listing the four lint jobs
   (`OpenTofu fmt, validate, tflint`, `ansible-lint`,
   `Kubernetes manifests (helm template, kubeconform)`, `gitleaks`), and add
   the **Repository admin** role to the bypass list so direct pushes still work.
3. Install the [Renovate GitHub App](https://github.com/apps/renovate) on this
   repository only (`homelab-infra`). Keep GitHub Dependabot **alerts** enabled
   under Settings, Advanced Security (without adding a `dependabot.yml`) so
   Renovate opens security PRs right away.
