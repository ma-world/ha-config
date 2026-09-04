# Changelog

All notable changes to **HA Config Sync** are documented in this file.

## 5.3.2

- All Web UI buttons and link-buttons now share the exact padding of the "Open private backup repository" link, so every control in a row is the same height; the "Clear sync debug log" button no longer sits larger and offset from the log links beside it.

## 5.3.1

- Web UI buttons now use the same font family and size as the "Open private backup repository" link instead of the browser's default control font.

## 5.3.0

- Added a green **Sync now** button to the Web UI status page, next to the backup repository link. It requests an immediate configuration sync and push, independent of the scheduled interval; the run starts within a few seconds and still takes the normal sync lock.

## 5.2.1

- The Web UI "Clear local Git cache" action now takes the same lock as a sync run, so it can no longer delete Git runtime data while a sync is in progress; it reports "sync in progress" if the lock is not free within two minutes.
- Pre-push staged-content analysis resolves all blob sizes with a single `git cat-file --batch-check` pass instead of forking one process per file, which noticeably speeds up syncs on large configurations.
- Fixed malformed indentation in the Web UI status reader.
- Web UI status page now sends `Content-Security-Policy`, `X-Content-Type-Options: nosniff`, and `Referrer-Policy: no-referrer`.
- Removed dead code (`mask_value`) and switched the panel icon to `mdi:source-branch`.

## 5.2.0

- Git HTTPS transfers now abort after 60 seconds below 1 KiB/s instead of blocking the sync loop indefinitely; the GitHub repository-visibility check uses a 10s connect / 30s total timeout.
- Home Assistant configuration and the optional all-app-configurations share are now mounted read-only (`homeassistant_config:ro`, `all_app_configs:ro`). Only the add-on's own configuration folder stays writable.
- Removed the unused `include_dashboards` option. Dashboard storage is controlled through the Git ignore file (`.storage/*` with `!.storage/lovelace*`), as before.
- The Web UI status page and the sync script now use one identical default Git ignore template. User-managed ignore rules and log output can no longer be misinterpreted as page placeholders.

## 5.1.1

- Extended Clear local Git cache to remove legacy persistent Git metadata, index, and snapshots from `/data` in addition to the current ephemeral runtime cache.

## 5.1.0

- Moved local Git metadata, index, and temporary snapshots from persistent `/data` to ephemeral `/tmp/ha-config-sync-git` so they do not increase Home Assistant system backups.
- Local Git state is rebuilt automatically after each add-on start.

## 5.0.0

- Removed the `include_secrets` app option. Secrets inclusion is now controlled solely and explicitly through the user-managed Git ignore file.

## 4.9.2

- Fixed startup failure when upgrading existing Git ignore files by using the standard add-on logger before the debug logger is initialized.

## 4.9.1

- Existing Git ignore files are now upgraded safely by appending missing ESPHome and app-configuration protection rules without changing user-defined rules.

## 4.9.0

- Backs up ESPHome configurations as regular files instead of an embedded Git repository link.
- Excludes ESPHome internal Git metadata, device-builder state, build files, and secrets while preserving YAML files, archives, and user files.
- Uses an isolated temporary snapshot and never modifies `/homeassistant/esphome`.

## 4.8.0

- Configured Git HTTPS pushes to use HTTP/1.1 for improved reliability with Home Assistant network environments.
- The Clear local Git cache action now runs Git garbage collection in the isolated metadata store before deleting local cache data.

## 4.7.1

- Fixed pre-push staged-content size analysis to calculate Git blob sizes from object IDs in the isolated index.

## 4.7.0

- Added pre-push staged-content analysis to the sync debug log: staged path count, total content size, largest 20 paths, and critical ignore checks.

## 4.6.2

- Captures complete Git push output and exit status in the persistent sync debug log when a push fails.

## 4.6.1

- Added `www/**/*.gz` to the default Git ignore rules for compressed web assets.

## 4.6.0

- Updated deprecated Supervisor map names to `app_config:rw` and `all_app_configs:rw`.
- Removed deprecated architecture entries; the app now declares only `aarch64` and `amd64`.
- Updated current documentation and runtime terminology from add-ons to apps.

## 4.5.2

- Fixed dynamic all-add-on-config mount discovery by making its discovered container path mutable instead of read-only.

## 4.5.1

- Dynamically discovers the `all_addon_configs` container mount from `/proc/self/mountinfo` instead of assuming a fixed path.
- Added a Web UI button to clear the persistent sync debug log.

## 4.5.0

- Added optional `include_all_addon_configs` support using the official `all_addon_configs:rw` Supervisor map.
- When enabled, all add-on configuration folders are backed up under `addon_configs/` in the private Git repository.
- Added default ignore rules and clear safety warnings for common sensitive and runtime files in add-on configurations.

## 4.4.0

- Empty private backup repositories are now initialized with an English README linking to the HA Config Sync project before the first configuration commit.

## 4.3.1

- Made the host-visible Git ignore path portable by deriving the add-on slug from the Supervisor `/config` mount metadata at runtime.

## 4.3.0

- Completed the verified `addon_config` migration: the active Git ignore file is now `/config/gitignore` in the container, shared with `/addon_configs/080264f0_ha_config_sync/gitignore` on the host.
- Added a one-time migration from legacy `/data/gitignore` only when the shared add-on-config file does not already exist.
- The Web UI and sync process now read the same shared file.

## 4.2.0

- Enabled `addon_config:rw` for an internal diagnostic iteration.
- The active Git ignore file remains `/data/gitignore` during this iteration, so a missing `/config` mount cannot interrupt synchronization.
- Startup and Web UI diagnostics report whether the Supervisor exposes the expected `/config` add-on configuration mount.

## 4.1.1

- Started a safe diagnostic iteration for the Supervisor `addon_config` mount.
- The add-on requests `addon_config:rw` and records detailed `/config` mount diagnostics, while continuing to use `/data/gitignore` as the active rules file until the mount is confirmed.

## 4.1.0

- Added the configurable `gitignore_host_path` app option for the visible host-side ignore-file location.
- The Web UI now displays that configured path instead of guessing an add-on slug from unavailable runtime metadata.
- Startup diagnostics now record the configured host path and no longer log even a masked token fragment.

## 4.0.3

- Added persistent startup mount diagnostics to `/data/sync-debug.log`, including container paths, relevant mountinfo entries, add-on configuration values, and the detected add-on slug.
- Sensitive GitHub token output is masked in diagnostics.

## 4.0.2

- Fixed Web UI sync-debug-log links for Home Assistant ingress by using explicit relative paths.
- Added browser-friendly inline/download response headers and request logging for sync debug log access.

## 4.0.1

- Restored explicit viewing and downloading of the persistent sync debug log in the Web UI Diagnostics section.
- Corrected diagnostic text to identify `/homeassistant` as the read-only Home Assistant configuration source.

## 4.0.0

- Removed the installation-specific hard-coded add-on configuration ID from the Git ignore path display.
- The Web UI now derives and displays the host-side path from the Supervisor-provided add-on slug at runtime.

## 3.9.1

- Restored use of the actual Supervisor-managed add-on configuration folder at `/addon_configs/080264f0_ha_config_sync` for the shared Git ignore file.
- The Web UI and documentation now show the exact file path and explain how to edit it with File Editor or Studio Code Server.

## 3.9.0

- Updated the app description, Web UI labels, and documentation to reflect the current architecture.
- The Web UI is now described as a status and diagnostics interface with an active rule preview, not a Git ignore editor.

## 3.8.1

- Removed the unsupported `addon_config` mount requirement so the add-on can start reliably.
- Stored the active ignore file in persistent add-on data at `/data/gitignore` and kept the generic host-side add-on path display.
- Removed the View/Download Editor Log buttons from Diagnostics.

## 3.7.1

- Restored the private backup repository button by reading the `origin` URL from the isolated bare Git metadata directory.
- Updated cache clearing and last-commit lookup to use the current isolated Git metadata layout.

## 3.7.0

- Corrected the visible add-on configuration path in the UI and documentation to `/addon_configs/080264f0_ha_config_sync/gitignore`.
- Explicitly maps the persistent `addon_config` folder to `/config` inside the container, ensuring the editor and sync process use the same file users edit outside the container.

## 3.6.1

- Fixed the Diagnostics Web UI crash by restoring the missing Python `json` import.

## 3.6.0

- Removed the unreliable ingress-based Git Ignore Editor save operation.
- The Web UI now shows the active ignore-file content and directs users to edit the persistent `/config/gitignore` file with File Editor or Studio Code Server.

## 3.5.2

- Fixed the ingress-relative editor save endpoint and added request diagnostics plus a form-encoded fallback for save requests.

## 3.5.1

- Replaced the Git Ignore Editor’s form submission with a JSON save API to prevent ingress from dropping multi-line textarea content.
- The editor now shows the exact character count while saving and confirms the byte count returned after server-side verification.

## 3.5.0

- Corrected Home Assistant mount paths: the Home Assistant configuration source is `/homeassistant`, while the persistent add-on configuration folder is `/config`.
- The visible user-managed ignore file is now `/config/gitignore` and is shared directly by the editor and sync process.

## 3.4.2

- Fixed the `homeassistant_config` map by explicitly mounting it at `/config` inside the add-on container.

## 3.4.1

- Fixed the Home Assistant configuration mount path by using the Supervisor-provided `HOMEASSISTANT_CONFIG` location instead of assuming `/config`.
- Added a clear startup error when the Home Assistant configuration directory is unavailable.

## 3.4.0

- Added a Diagnostics section to the Web UI with log previews and secure view/download links for selected `/data` diagnostic logs.
- Added persistent sync diagnostic logging with rotation for easier troubleshooting.

## 3.3.0

- Moved the user-managed Git ignore file back to `/config/ha_config_sync.gitignore`, which persists across add-on updates.
- Existing Git ignore files are never overwritten during startup or upgrades; defaults are created only if the file does not exist.

## 3.2.1

- Fixed the Git Ignore Editor and sync process to use the same fixed Home Assistant add-on configuration directory.

## 3.2.0

- Moved the visible Git ignore file to the mounted Home Assistant add-on configuration folder.
- Kept Git metadata, index, status, and logs in the add-on’s normal persistent `/data` area.

## 3.1.7

- Replaced the deprecated `config` map with `homeassistant_config`.
- Added diagnostic logs for Git ignore file creation, reading, saving, index rebuilding, and staged path counts.

## 3.1.6

- Fixed Git Ignore Editor save handling and added a visible error message if `/config/ha_config_sync.gitignore` cannot be written.

## 3.1.5

- Fixed first-commit creation for an empty private backup repository by ensuring all Git plumbing commands use the isolated Git metadata directory.

## 3.1.4

- Fixed setup for a new private repository with no branch or commits yet. The add-on now detects and initializes an empty remote repository instead of failing while fetching a missing branch.

## 3.1.3

- Fixed recovery for existing isolated Git metadata directories that were missing the `origin` remote.

## 3.1.2

- Fixed an s6 environment conflict caused by assigning the reserved `GIT_DIR` environment variable.
- All Git commands now use explicit `--git-dir` and `--work-tree` arguments instead of setting `GIT_DIR` in the process environment.

## 3.1.1

- Fixed initialization of the isolated Git metadata directory on first startup.

## 3.1.0

- Added a safe direct `/config` source-tree mode: Git metadata and indexes are isolated under `/data`, while `/config` is treated as read-only.
- The add-on does not use `git reset`, `git clean`, `git checkout`, `git restore`, or any other worktree-mutating operation against `/config`.
- Moved the editable ignore file to `/config/ha_config_sync.gitignore`, where it is visible in File Editor and Studio Code Server.
- This version backs up `/config` only; it does not include external add-on data such as Zigbee2MQTT or ESPHome directories outside `/config`.

## 3.0.1

- Emergency rollback of the unsafe direct `/config` Git worktree implementation introduced in 3.0.0.
- The add-on no longer sets `/config` as a Git worktree and no longer runs Git reset or clean operations against Home Assistant configuration files.
- Restored the isolated snapshot workflow while recovery of affected Home Assistant configurations is performed from backups.

## 2.0.2

- Fixed persistent Git ignore storage by maintaining a compatibility copy in the add-on `/data` folder and synchronizing it with Home Assistant add-on configuration storage.
- The web editor now saves to its writable persistent location immediately, so saved changes remain visible after reloading the editor.

## 2.0.1

- Fixed ignore enforcement: Git now removes ignored paths from the snapshot before staging, without attempting an unreliable rsync filter translation.
- Added `homeassistant/www/community/` to the default ignore rules to exclude downloaded community frontend plugins.

## 2.0.0

- Moved the persistent Git ignore file into Home Assistant add-on configuration storage instead of the add-on data directory.
- Applied Git ignore rules during file copying, so excluded paths are no longer copied into the local Git cache before staging.

## 1.9.1

- Fixed the Git Ignore Editor so saved rules remain authoritative instead of being replaced by an older local checkout.
- Saving rules now updates the local checkout `.gitignore` immediately, before the next scheduled sync.

## 1.9.0

- Added default ignore rules for common large media, archive, ESPHome build, and Zigbee2MQTT database/log files.
- Made the editor show the active repository `.gitignore` after synchronization, preventing stale editor values from overwriting it.
- Added **Clear local Git cache** to discard local cloned data and unpushed commits; the next sync downloads the backup repository again.
- Automatically removes files from the local Git index when they become ignored, so old tracked data is no longer retried for push.

## 1.8.0

- Added an **Open private backup repository** button to the Git Ignore Editor when a GitHub backup remote is configured.

## 1.7.4

- Updated the displayed add-on repository maintainer to `ma-world`.

## 1.7.3

- Added an in-app Documentation tab containing the add-on README.

## 1.7.2

- Fixed the add-on information-page link to point to the public HA Config Sync repository.

## 1.7.1

- Added Home Assistant add-on update notes through this changelog.

## 1.7.0

- Added clear Git Ignore Editor warnings when the `include_secrets` setting and the `secrets.yaml` ignore rule do not match.
- Kept `include_secrets` as an explicit safety confirmation before secrets can be copied.

## 1.6.3

- Added the add-on version and a GitHub project link to the Git Ignore Editor.

## 1.6.2

- Restored secure default ignore rules when an older version left the editor state empty.
- Standardized the displayed sync timestamps to UTC.

## 1.6.1

- Preserved existing `.gitignore` rules when upgrading to the editor-based configuration.
- Displayed existing local backup commits even if they predate status tracking.

## 1.6.0

- Added last-check and last-commit timestamps to the Git Ignore Editor.
- Added an in-app hint to use **Open Web UI** for editing Git ignore rules.

## 1.5.2

- Fixed Git Ignore Editor rendering.
- Improved logging when a Git push fails.

## 1.5.1

- Removed the single-line `gitignore` field from the add-on configuration page.

## 1.5.0

- Moved the Git Ignore Editor to the add-on's **Open Web UI** page.

## 1.4.1

- Added safe initialization of an empty private backup repository with a README.

## 1.4.0

- Added a dedicated Git Ignore Editor with a multi-line, scrollable editor.

## 1.3.0

- Added verification that the destination GitHub repository is private before copying or pushing configuration data.

## 1.2.0

- Added configurable Git ignore rules.

## 1.1.0

- Added a configurable synchronization interval.
- The add-on now runs continuously and performs scheduled synchronization itself.

## 1.0.0

- Initial release.
