# Palworld dedicated server

Deployed by Argo CD (`kubernetes/argocd/applications/palworld.yaml`) as a
one-pod `StatefulSet` pinned to `k3s-worker-1`, with a MetalLB `LoadBalancer`
Service at `192.168.8.48` (`palworld.internal`).

World data and the server install live in the 40GiB `palworld-data`
`local-path` claim on `k3s-worker-1`'s SATA SSD (`sata-ssd-1tb`). Palworld's
own documentation warns that low-performance storage can corrupt save data,
which is why this lives on the SSD and not the 2TB HDD. The claim has
`Prune=false,Delete=false` so Argo CD never deletes it.

Passwords come from the `palworld` item in the `homelab-k8s` 1Password vault,
synced into the `palworld` Secret by External Secrets (`externalsecret.yaml`).

## Connecting

Connect to `palworld.internal:8211` (or `192.168.8.48:8211`) from the LAN or
over WireGuard. No game ports are forwarded on the router: friends' WireGuard
peers are limited by the router firewall to internal DNS and the `games` pool
(`192.168.8.48/29`).

## Migrating a local co-op save

Save data lives at
`%LOCALAPPDATA%\Pal\Saved\SaveGames\<SteamID64>\<WorldGUID>\` on Windows and
belongs in `/palworld/Pal/Saved/SaveGames/0/<WorldGUID>/` inside the
`palworld-data` volume.

1. Keep `replicas: 0` in `statefulset.yaml` while restoring so the server isn't
   writing to the volume (and doesn't generate a fresh world on an empty claim),
   then mount `palworld-data` in a temporary pod on `k3s-worker-1` (see step 7
   of [the phase 2 plan](../../../docs/plans/phase-2-gitops-palworld.md)).
2. Copy `Level.sav`, `LevelMeta.sav`, `GameUserSettings.ini` (which tells the
   server which world GUID to load) and the whole `Players/` directory.
3. **Do not copy `WorldOption.sav`**, and delete it if the server generated one.
   While that file exists it overrides `PalWorldSettings.ini` entirely, which
   means every environment variable set in `statefulset.yaml` is silently
   ignored. This is the most common cause of "my server settings do nothing".
4. Skip `LocalData.sav` and the game's own `backup/` directory.
5. `chown -R 1000:1000 /palworld` to match `PUID`/`PGID`.
6. Remap the host player GUID (see below), then set `replicas: 1` and push to
   `main`.

### The host GUID remap

In co-op and single player the host's character is stored under the fixed
placeholder GUID `00000000000000000000000000000001`. A dedicated server derives
real GUIDs from the Steam account ID, so without a remap the host logs in as a
fresh level 1 character while the real save sits unused on disk.

Other players who joined the co-op world already have server-format GUIDs
(8 hex characters of Steam account ID followed by zeros) and carry over
untouched.

Use the Physgun browser converter, which computes the new ID from a SteamID64
directly and also rewrites pal ownership and guild records. Converters that only
rewrite the character entry are why migrated pals end up standing around
unresponsive at base.

The scripted alternative is `xNul/palworld-host-save-fix`. Verify its argument
order against the current README first, because reversing the old and new GUIDs
silently produces a broken character.

After migrating, check Dimensional Pal Storage specifically. `GlobalPalStorage.sav`
sits at the account level rather than in the world folder and is easy to miss.

## Operational notes

- The first start on a fresh volume downloads the server via SteamCMD and takes
  several minutes. `UPDATE_ON_BOOT` must stay `true` or the server is never
  installed.
- Nightly restart at 05:00 works around Palworld's server memory leak; the
  container exits and Kubernetes restarts it. It depends on
  `REST_API_ENABLED: "true"` — without that the cron job is never registered and
  the setting fails silently.
- Backups run inside the volume at 03:00 with 14-day retention, and update
  checks run at 04:00.
- `AUTO_PAUSE_ENABLED` idles the process while the server is empty.
- `statefulset.yaml` is the source of truth for server settings: edit it and
  merge to `main`, and Argo CD rolls the pod.
