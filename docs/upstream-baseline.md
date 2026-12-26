# Upstream as a patch baseline

Voneko is a macOS fork of [VoCat](https://github.com/MengMengCode/VoCat) and
keeps merging it (remote `upstream`, push disabled). Every upstream file the
fork edits or deletes can conflict at the next sync, so the fork is written to
touch as few upstream files as possible.

## Rules

1. **Add, don't edit.** Put fork behaviour in new files: `*_darwin.go` for
   platform code, a new file in the same package for new features (for example
   `internal/server/events_api.go`, `internal/store/fork_migrations.go`). When
   an upstream file must change, keep the change to the smallest hook (one
   route line, one call) and mark it `// Voneko: <file>`.
2. **Don't delete what macOS doesn't build.** `*_linux.go` files and the React
   UI under `web/` stay as upstream ships them; build tags and the lack of an
   embed keep them out of the app. Deleting them only turns every upstream edit
   into a modify/delete conflict.
3. **Deleting on purpose is listed.** The few upstream paths the fork removes
   are in [upstream-removed.list](upstream-removed.list), each with a reason:
   - `drop`: removed by design (Linux packaging, upstream CI, the self-updater,
     and the whole authentication layer, which the owner-only Unix socket
     replaces). Upstream edits to them are discarded.
   - `port`: the fork moved code out of the file into a shared one
     (`internal/vowifi/ike/userspace_routes.go`). Upstream edits must be
     carried over by hand, so these stay as visible conflicts.
   If you copy code out of an upstream file, list that file as `port`.
4. **Migrations are numbered apart.** Upstream owns `PRAGMA user_version` and
   `internal/store/migrations.go`, which stays byte-identical to upstream.
   Voneko's migrations live in `internal/store/fork_migrations.go` and count in
   the `voneko_schema` table. Never add a case to upstream's switch.

## Syncing upstream

Upstream's release tags (`v0.2.0`, `v0.4.x`, …) reuse names Voneko releases
under, so a plain `git fetch upstream` would put VoCat's commits behind
Voneko's tag names in your clone. Fetch upstream without tags, once per clone,
and drop any upstream tags already fetched. Voneko's come back from `origin`; push
any unpublished Voneko tag before running this.

```bash
git config remote.upstream.tagOpt --no-tags
git tag -l | xargs git tag -d && git fetch origin --tags
```

```bash
git fetch upstream
git switch -c sync/upstream-YYYY-MM master
git merge upstream/master
scripts/upstream-footprint.sh --resolve   # keeps "drop" paths deleted, lists the rest
# resolve the listed conflicts; for "port" files, apply upstream's change to the
# fork's copy as well
go test ./... && (cd macos/Voneko && swift test)
scripts/upstream-footprint.sh             # fails if a deleted file is unlisted
```

`scripts/upstream-footprint.sh` with no argument prints how many upstream files
the fork modifies, deletes (by class) and renames. Keep the modified count
going down, and the unlisted count at zero.
