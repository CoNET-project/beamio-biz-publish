# beamio-biz-publish

Server-side publish scripts for the Beamio merchant console. The server clones a recorded commit, builds it, and switches the live directory. These scripts do not bump a version, do not push, and do not copy a build from another machine.

`/var/www/biz.beamio.app/biz` is a directory name on the server. It is not a hostname. The only public host these scripts request is `https://biz.beamio.ca/biz/`.

## Order

1. `downstream/1-server-precheck.sh --phase pre` checks the toolchain (including `NODE_BIN_SHA_PIN`), the recorded commit, the 85-file `0.55.341` baseline (`$HOME/biz-rel-0.55.341-f5d2169b6c/phase1-pm-20261210/formal/build-a/web-files.sha256`), and the 18 known residual files (`UNEXPECTED-EXTRA` if anything else or any hash differs).
2. `2-server-build.sh` verifies `NODE_BIN_SHA_PIN` before running `node`, installs with `yarn install --frozen-lockfile`, runs the test suite, runs the freeze scan and four local probes, then builds twice.
3. `downstream/5-public-readback.sh before` reads `https://biz.beamio.ca/biz/` only and produces `READBACK-RESULT.txt`.
4. `downstream/1-server-precheck.sh --phase post` checks the accepted build against the same record.
5. `downstream/3-server-backup-and-switch.sh` builds both per-file `replaced/` (plus `tree/` for step 4) and the full-directory rollback point `$HOME/biz-backups/full-0.55.341-<UTC>/`, verifies both against the 85-file baseline and 18 extra files (`BACKUP-VERIFY-FAILED` on mismatch before switching), switches files with `index.html` last, and records `status=switched` in `SWITCH-RESULT.txt`.
6. `downstream/5-public-readback.sh after` reads `https://biz.beamio.ca/biz/` only.
7. `downstream/6-server-remove-listed.sh` runs only after switch (`SWITCH-RESULT.txt` has `status=switched`), backs up each of the 16 listed files into `$HOME/biz-backups/<backup-id>/removed/` with sha256 verification before single-file removal, and skips `IN-NEW-BUILD` or refuses `SHA-MISMATCH`.
8. `downstream/5-public-readback.sh --removed` checks all 16 paths on `https://biz.beamio.ca/biz/` (`REMOVED-404`, `SPA-FALLBACK-OK`, or exits non-zero on `STILL-SERVED`; exits 3 on `CACHE-UNCERTAIN`).

> G1b 执行前，Peter 须在 Biz 页签直接确认这 16 个文件；未经该确认不得运行本脚本（`downstream/6-server-remove-listed.sh`）。

To roll back one switch, run `downstream/4-server-targeted-rollback.sh` with `--confirm` set to that backup id, then run the readback script in `before` mode. Step 4 stays unchanged and restores from `$HOME/biz-backups/<backup-id>/tree/` using `changed.list`.

## Full-Directory Rollback Point

Before switching, step 3 copies the entire live biz directory (preserving ownership, permissions, and timestamps) to `$HOME/biz-backups/full-0.55.341-<UTC>/`, runs `sha256sum -c` on the 85-file baseline inside that copy, and checks each of the 18 extra files, writing verification records alongside the backup. This full-directory snapshot is for manual recovery reference only; `downstream/4-server-targeted-rollback.sh` does not read it automatically.

## Record

All six scripts read one `KEY=VALUE` record. They check a private copy against `--record-sha256` and never source the file. The keys are:

`VERSION` `COMMIT` `TREE` `PARENT` `BASE_VERSION` `BASE_COMMIT10` `BASE_MAIN` `BASE_MANIFEST_SHA` `BASE_INDEX_SHA` `BASE_PUBLISH_COUNT` `MANIFEST_SHA` `PUBLISH_COUNT` `YARN_LOCK_SHA` `NEW_MAIN` `NEW_MAIN_SHA` `NEW_INDEX_SHA`

## Parameters

| Script | Required | Optional stand-in |
| --- | --- | --- |
| 1 | `--record`, `--record-sha256`, `--phase pre\|post` | `--app-dir`, `--baseline-manifest`; post also needs `--release-dir` |
| 2 | `--record`, `--record-sha256`, `--work-dir` | `--domain-fence DIR` and `--check-record` do not build |
| 3 | `--record`, `--record-sha256`, `--release-dir`, `--baseline-manifest` | `--dry-run`, `--before-readback`, `--backup-id`, `--app-dir`, `--backup-root`, `--check-record` |
| 4 | `--record`, `--record-sha256`, `--backup-id`, `--confirm` | `--app-dir`, `--backup-root` |
| 5 | `before`, `after`, or `--removed`, `--record`, `--record-sha256`, `--manifest` (for `before`/`after`), `--baseline-manifest` (for `after`/`--removed`) | `--check-host`, `--judge-cache`, `--out-dir` |
| 6 | `--record`, `--record-sha256`, `--confirm` | `--backup-id`, `--baseline-manifest`, `--release-manifest`, `--release-dir`, `--app-dir`, `--backup-root`, `--dry-run` |

Backup ids look like `biz-<version>-<first 10 hex of COMMIT>-<YYYYMMDD>`. Backups and the switch lock live under `$HOME/biz-backups`.

## Pins

- `NODE_PIN="v22.23.3"`
- `YARN_PIN="1.22.22"`
- `TOOL_PATH_PIN="$HOME/toolchains/node-v22.23.3-linux-x64/bin"`
- `NODE_BIN_SHA_PIN="fde6a4bf8d0562f7751d1a2d6cb9b417c4cfe107bbcb0aa3e9a24e125e348f48"`
- `QA_FROZEN_COMMIT_PIN="b29c080f8948694114d11d3ebc87ae1718afa124"`
- `QA_TOOL_SHA_PIN="553747bf4eae3731a0c58c8137328722729c33243fb31ae5d4d086fbfd533770"`
- `QA_LIST_SHA_PIN="afe7b512bc13fcc027febb6714e6d39449b51740d700e0f0db7f071e6e78d623"`

`require_pin` still fails closed (`pin not set`) if any pin is ever reset to `UNSET`. The live baseline is version `0.55.341`, commit `f5d2169b6ce39a3844dc273d27db7dc5a37f6364`, 85 files (`782fffb5719088c7a46c0eaefb21562c7d2d3bf45f3cfa53f12f3db8df588968`) plus 18 known residual files.

Host-specific notes, if they are ever required, belong in `$HOME/.config/beamio-biz-publish/ops.conf`, mode `600`, owned by the account that runs the script. Nothing in that file is written into this repository.
