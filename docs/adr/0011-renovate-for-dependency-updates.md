# 0011. Dependency updates with the hosted Renovate GitHub App

Status: Accepted (2026-12). Built in phase 5; see
[the plan](../plans/phase-5-renovate.md).

## Context

Most versions in this repo are pinned in places outside a standard package
manifest: Helm chart revisions in Argo CD `Application`s, a k3s release in an
Ansible variable, the Argo CD chart version in the `Makefile`, container images
in Kubernetes manifests, OpenTofu providers, Ansible collections, GitHub
Actions, and pre-commit hooks. Checking each upstream project by hand doesn't
scale, especially as observability and personal apps add more charts and
images.

At the same time, updates have very different blast radii. Merging a change
under `kubernetes/` deploys to the cluster within minutes through Argo CD
([ADR 0007](0007-pull-based-gitops.md)); changing k3s, the Argo CD chart, a
provider, or an Ansible collection does nothing until a `make` target runs; and
changing CI or local tooling never touches the cluster.

## Decision

Track pinned versions with the hosted **Mend Renovate GitHub App**, installed
on this repo only and configured in `.github/renovate.json5` (JSON5 so the
config can carry comments like every other file in the repo).

- **Weekly batch with a cooldown.** PRs open on Fridays and Saturdays Pacific
  (`* * * * 5,6` — a 48-hour window so the hosted app's background poll doesn't
  miss it), after a 3-day `minimumReleaseAge` so pulled or hotfixed releases
  settle first. Security fixes ignore the schedule (Dependabot alerts stay on so
  Renovate picks them up, with no `dependabot.yml`).
- **Major updates opt-in.** Major bumps wait in the `Dependency Dashboard`
  issue (`dependencyDashboardApproval: true`) until ticked after reading the
  release notes.
- **Custom regex manager.** Plain variables (`ARGOCD_CHART_VERSION` in the
  `Makefile`, `k3s_version` in `ansible/inventory/group_vars/all.yml`, and
  `ANSIBLE_LINT_VERSION` in `.github/workflows/lint.yml`) carry a `# renovate:`
  comment on the line directly above (OpenTofu's `tofu_version` is tracked
  natively by the `github-actions` manager). k3s uses a custom versioning regex
  with `separateMultipleMinor: true` so upgrades step one minor version at a
  time.
- **Auto-merge for CI and tooling only.** Minor, patch, and digest updates to
  `.github/**`, `.pre-commit-config.yaml`, and `scripts/requirements.txt` are
  grouped and auto-merged once GitHub's branch ruleset sees the four lint jobs
  pass.
- **Manual merge with action labels for everything else.** Changes under
  `kubernetes/` get `deploys-on-merge` and a reminder that Argo CD applies them
  within minutes (with an extra warning on Palworld that players disconnect).
  OpenTofu providers (`rangeStrategy: "bump"` so `.terraform.lock.hcl` moves
  with the constraint), k3s, the Argo CD chart, and pinned Ansible collections
  get `needs-make` and a note saying which `make` target applies them.
- **Explicitly not tracked.** The Ubuntu cloud image in `infra/image.tf` and
  `kubeconform` in `.github/workflows/lint.yml` pair a version with a checksum
  or dated URL Renovate can't recompute, so they stay manual.

## Alternatives

- **Dependabot.** Built into GitHub, but doesn't read Helm chart revisions in
  Argo CD `Application`s and has no regex manager for versions in a `Makefile`
  or Ansible variables—which is where most of this repo's versions live.
- **Self-hosted Renovate in the cluster** (a CronJob with a GitHub App key via
  External Secrets). Adds another workload and credential to maintain, and
  stops opening update PRs whenever the cluster is down. The hosted app is free
  for a public repo and has nothing to run or update.
- **Argo CD Image Updater.** Writes image bumps back to Git or overrides them
  live. Renovate already opens PRs for container image tags under
  `kubernetes/apps/`, so every deploy stays a reviewed commit in Git without
  running another controller.

## Consequences

- Every pinned version (except the two manual ones noted above) appears in
  the `Dependency Dashboard` issue and arrives as a PR stating whether merging
  deploys immediately (`deploys-on-merge`) or waits for a `make` target
  (`needs-make`).
- CI and local tooling stay current automatically, gated by a GitHub branch
  ruleset requiring the four lint checks on `main` (with Repository admin in
  the bypass list so direct pushes still work).
- `.github/renovate.json5` is checked before commit by the
  `renovate-config-validator` pre-commit hook (`--strict --no-global`).
- Pausing or removing Renovate has no effect on the cluster (`enabled: false`
  in `.github/renovate.json5`, or uninstalling the GitHub App).
