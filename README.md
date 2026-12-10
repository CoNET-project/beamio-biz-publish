# beamio-biz-publish

Server-side publish scripts for the Beamio merchant console. The server clones a recorded commit, builds it, and switches the live directory. These scripts do not bump a version, do not push, and do not copy a build from another machine.

`/var/www/biz.beamio.app/biz` is a directory name on the server. It is not a hostname. The only public host these scripts request is `https://biz.beamio.ca/biz/`.

## Order

1. `downstream/1-server-precheck.sh --phase pre` checks the recorded commit, the live baseline, and the toolchain.
2. `2-server-build.sh` installs with `yarn install --frozen-lockfile`, runs the test suite, runs the freeze scan and four local probes, then builds twice.
3. `downstream/1-server-precheck.sh --phase post` checks the accepted build against the same record.
4. `downstream/3-server-backup-and-switch.sh` backs up the live directory and switches files. `index.html` is written last.
5. `downstream/5-public-readback.sh after` reads `https://biz.beamio.ca/biz/` only.

To roll back one switch, run `downstream/4-server-targeted-rollback.sh` with `--confirm` set to that backup id, then run the readback script in `before` mode.

## Record

All five scripts read one `KEY=VALUE` record. They check a private copy against `--record-sha256` and never source the file. The keys are:

`VERSION` `COMMIT` `TREE` `PARENT` `BASE_VERSION` `BASE_COMMIT10` `BASE_MAIN` `BASE_MANIFEST_SHA` `BASE_INDEX_SHA` `BASE_PUBLISH_COUNT` `MANIFEST_SHA` `PUBLISH_COUNT` `YARN_LOCK_SHA` `NEW_MAIN` `NEW_MAIN_SHA` `NEW_INDEX_SHA`

## Parameters

| Script | Required | Optional stand-in |
| --- | --- | --- |
| 1 | `--record`, `--record-sha256`, `--phase pre\|post` | `--app-dir`; post also needs `--release-dir` |
| 2 | `--record`, `--record-sha256`, `--work-dir` | `--domain-fence DIR` and `--check-record` do not build |
| 3 | `--record`, `--record-sha256`, `--release-dir`, `--baseline-manifest` | `--dry-run`, `--before-readback`, `--backup-id`, `--app-dir`, `--backup-root`, `--check-record` |
| 4 | `--record`, `--record-sha256`, `--backup-id`, `--confirm` | `--app-dir`, `--backup-root` |
| 5 | `before` or `after`, `--record`, `--record-sha256`, `--manifest` | `--check-host`, `--judge-cache`, `--baseline-manifest`, `--out-dir` |

Backup ids look like `biz-<version>-<first 10 hex of COMMIT>-<YYYYMMDD>`. Backups and the switch lock live under `$HOME/biz-backups`.

## Pins

`NODE_PIN`, `YARN_PIN`, `TOOL_PATH_PIN`, `QA_FROZEN_COMMIT_PIN`, `QA_TOOL_SHA_PIN`, and `QA_LIST_SHA_PIN` are the literal `UNSET`. A script that needs one of them exits immediately and prints `pin not set`. Do not guess the values. The first live baseline those pins will be checked against is version `0.55.340`, commit `e2caa8dc2b3fe47abfcb3f5cdc1755d5269853e3`, 94 files.

Host-specific notes, if they are ever required, belong in `$HOME/.config/beamio-biz-publish/ops.conf`, mode `600`, owned by the account that runs the script. Nothing in that file is written into this repository.
