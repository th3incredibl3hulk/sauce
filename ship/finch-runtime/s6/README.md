# s6-overlay service tree for the combined Finch container

This is the service definition s6-rc reads inside the `finch` container. The
files land at `/etc/s6-overlay/s6-rc.d/` (and `/etc/s6-overlay/scripts/`)
during the image build (see `ship/Dockerfile.finch`).

## Layout

```
scripts/
  finch-init.sh              — postgres-wait + brain migrate + bird db:prepare
s6-rc.d/
  finch-init/                — oneshot, runs scripts/finch-init.sh once at boot
  brain/                     — longrun (Brain Go binary), depends on finch-init
  bird/                      — longrun (Rails server), depends on finch-init
  user/contents.d/{...}      — bundle membership; lists which services the
                               default `user` bundle starts
```

## Adding a new longrun (e.g. an async upload worker)

1. `mkdir -p s6-rc.d/<svc>/dependencies.d`
2. Write `s6-rc.d/<svc>/type` containing `longrun`.
3. Write `s6-rc.d/<svc>/run` — must start `#!/command/with-contenv bash`,
   end with `exec <command>` so s6-supervise tracks the right PID.
4. Touch `s6-rc.d/<svc>/dependencies.d/finch-init` so migrations finish first.
5. Touch `s6-rc.d/user/contents.d/<svc>` to add it to the default bundle.

## Failure behaviour

- s6-rc default policy: longruns auto-restart on exit (no backoff). If a
  service flaps, add a `finish` script that returns 125 to mark the
  service permanently down.
- The container itself stays up while at least one service is alive — a
  Brain crash does NOT take Bird down. This is the point of using s6 over
  goreman/bash.
- If the `finch-init` oneshot fails, no longrun starts and the container
  exits non-zero. Compose's restart policy takes over from there.
