# VPS gateway

This deployment runs the gateway on the existing HostUp VPS independently of
llm-router. The VPS has limited memory, so
GitHub-hosted runners build releases; it pulls only the highest plain version
with both the binary and Sigstore bundle. It
verifies the asset SHA-256 and the GitHub-hosted release workflow identity at
that exact tag before touching the installed binary. A public prerelease makes
the artifact available before TestFlight, without a GitHub credential on the
VPS. TestFlight success promotes it to a full release. The simpler alternative,
building on the VPS, risks starving llm-router; a public-repository self-hosted
runner would violate the private-repository runner boundary.

The bootstrap is release `0.17.0`, commit
`aaadd86870d155015fe0ed4c39355944e0b758a5`, built on emils-linux and copied
to the VPS with SHA-256
`d925698241992de75f88ff1c8e54960242e7fc07494dd4f527f3076934d09407` checked
on both hosts. It predates the attested release pipeline and is not attested.
Future releases must pass verification; do not treat this bootstrap exception
as a fallback for them.

`install` installs the units, pinned GitHub CLI and scripts without starting
them. Provision APNs keys at `/etc/lykta/apns-development.p8` and
`/etc/lykta/apns-production.p8` and the dedicated tunnel credential at
`/etc/lykta/tunnel.json`; all are root-owned and untracked. Their off-box
sources are the Mini's APNs and tunnel stores. The Lykta account reads only its
own APNs credentials through systemd credentials. Never share the llm-router
process or credentials.

The `esmadil.se` Cloudflare configuration rule disables Browser Integrity
Check for `lykta.esmadil.se`. Without it, Python's default `urllib` client can
receive Cloudflare error 1010 before reaching the gateway.

Previews need `/etc/lykta/render.env`, root-owned and untracked, holding
`LYKTA_RENDER_TOKEN_SHA256` for the render worker that `deploy/mac-render`
runs on the Mini. Its token exists only in the Mini's
`~/.config/lykta/render-worker.env`; to replace it, write both and restart the
gateway. Without the file, previews answer `render_unavailable`.

The unit sets `LYKTA_MAX_DEVICES=1000`. At up to roughly 8 MB of events per
device, that permits around 8 GB of event storage. Devices leave through Reset
in the app. Before raising the cap to resolve `registration_closed`, check disk
headroom for both Lykta and llm-router on their shared VPS.

## Phone diagnostics and simulator invites

On the VPS, `systemctl status lykta-gateway.service` shows the service state.
Read the newest events or one device's history as the gateway user:

```sh
runuser -u lykta -- env LYKTA_DATABASE=/var/lib/lykta/lykta.sqlite /opt/lykta/current/lykta-gateway events --limit 50
runuser -u lykta -- env LYKTA_DATABASE=/var/lib/lykta/lykta.sqlite /opt/lykta/current/lykta-gateway events --device <device-uuid> --limit 500
```

Development `push.*` events can include a `uniqueID` for Apple's Push
Notifications Console. Treat event output as private.

A simulator needs a one-time invite, valid for one hour. Create it on the VPS
without printing the invite into logs:

```sh
umask 077
runuser -u lykta -- env LYKTA_DATABASE=/var/lib/lykta/lykta.sqlite /opt/lykta/current/lykta-gateway invite > /root/lykta-simulator-invite
```

Remove that private file after use.

Only one real gateway may hold the APNs keys. To migrate, fence the Mini's
automatic deployer, drain and stop its gateway and tunnel, take a `VACUUM INTO`
copy after the writer stops, verify its integrity and copy digest, then start
the VPS gateway and dedicated tunnel. Keep the stopped Mini copy until the VPS
has delivered real notifications and has an R2 snapshot. To roll back after
the VPS has accepted writes, fence it and move its current consistent database
back first. A second test gateway uses `simulate` without APNs keys.

Backups use the separate EU `lykta-backups` R2 bucket, not the indefinitely
locked service-state repository. Every six hours the gateway creates a
consistent SQLite snapshot, verifies its integrity and row counts against the
unchanged source, compresses and encrypts it as one object to the recipient at
`/etc/lykta-backup/recipient`. The age identity is root-only on emils-linux;
the Mini login keychain holds a verified recovery copy. The bucket-only writer
credentials are in `/etc/lykta-backup/r2.env`; Emil's Cloudflare account can
replace them.

The bucket locks each object for 11 days. Each backup run deletes objects at
least 12 days old and raises an error if one had reached 13 days. R2 lifecycle
also expires objects at 12 days. Cloudflare says lifecycle deletion typically
takes up to 24 hours, without a hard deadline. These independent deletion paths
have two days of margin against the 14-day privacy promise, but simultaneous
prolonged VPS and Cloudflare lifecycle failures could breach it. This residual
risk is accepted by the operator. An indefinitely locked restic repository
cannot meet the deletion policy because snapshots share old pack objects.

### Planned restarts

Roll out a participating gateway and the unit setting
`LYKTA_ADMISSION_FILE=/var/lib/lykta/admission` together during an idle
window before enabling this updater. Only use it with participating
binaries, including the rollback target. The gateway creates the admission
files. Missing files stop the update. Never remove or replace them while
either side runs.

A host maintenance owner must take the same exclusive locks in order.
Hold `/var/lib/lykta-deploy/update.lock` through recovery and health.
Take `/var/lib/lykta/admission.waiting` to let empty polls return, then
try `/var/lib/lykta/admission` exclusively while the gateway still admits
work. Defer after 60 seconds of contention. Hold both through the switch
and restart, then close them before probing health. Acquire both again
before rollback. The gateway returns 503 during an exclusive fence and
leaves unclaimed deliveries queued. Closing the owner's descriptors
reopens admission, including on failure.

An update preflights in simulation without APNs keys, retains the previous
binary and a consistent local database copy, drains before replacement and
checks both local and public versions. On failure it rolls back only when the
database schema version still permits the previous binary; it never restores
old state over new writes. `pending.json` records an interrupted swap, and a
failed-version marker stops repeated replacement. Investigate before removing
the marker. Local pre-deploy copies retain at most the three newest backups for
at most 14 days, while
R2's separate retention policy controls its snapshots.
