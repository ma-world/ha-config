#!/usr/bin/with-contenv bashio
# shellcheck shell=bash
set -Eeuo pipefail

readonly CONFIG_DIR=/homeassistant
readonly GIT_RUNTIME_DIR=/tmp/ha-config-sync-git
readonly GIT_METADATA_DIR="${GIT_RUNTIME_DIR}/git"
readonly INDEX_FILE="${GIT_RUNTIME_DIR}/index"
readonly STATUS_FILE=/data/sync-status.json
readonly SYNC_DEBUG_LOG=/data/sync-debug.log
readonly OPTIONS_FILE=/data/options.json
readonly APP_CONFIG_DIR=/config
readonly GITIGNORE_FILE="${APP_CONFIG_DIR}/gitignore"
readonly LEGACY_GITIGNORE_FILE=/data/gitignore
readonly SNAPSHOT_DIR="${GIT_RUNTIME_DIR}/snapshots"
# Serialises a sync run against the Web UI "Clear local Git cache" action so
# neither removes Git runtime data while the other is using it.
readonly SYNC_LOCK_FILE=/data/sync.lock
# The Web UI "Sync now" button creates this file to trigger an immediate run
# instead of waiting for the next scheduled interval.
readonly SYNC_REQUEST_FILE=/data/sync-now.request
ALL_APP_CONFIGS_DIR=

repository_url="$(bashio::config 'repository_url')"
branch="$(bashio::config 'branch')"
git_name="$(bashio::config 'git_name')"
git_email="$(bashio::config 'git_email')"
github_token="$(bashio::config 'github_token')"
sync_interval_hours="$(bashio::config 'sync_interval_hours')"
include_all_app_configs="$(bashio::config 'include_all_app_configs')"

if [[ -z "${repository_url}" ]]; then
  bashio::log.fatal 'repository_url must be configured.'
  exit 1
fi

if ! [[ "${sync_interval_hours}" =~ ^[1-9][0-9]*$ ]] || (( sync_interval_hours > 168 )); then
  bashio::log.fatal 'sync_interval_hours must be a whole number between 1 and 168.'
  exit 1
fi

if [[ -z "${github_token}" ]]; then
  bashio::log.fatal 'github_token is required to verify that the backup repository is private.'
  exit 1
fi

create_default_gitignore() {
  cat >"${GITIGNORE_FILE}" <<'GITIGNORE'
# Home Assistant runtime and generated data
home-assistant_v2.db*
*.log
.storage/*
!.storage/lovelace
!.storage/lovelace_dashboards

# Credentials are excluded unless you deliberately change this rule
secrets.yaml

# Large generated or media files that can cause slow Git pushes
www/**/*.mp4
www/**/*.zip
www/**/*.tar
www/**/*.gz
www/community/
esphome/.git/
esphome/.esphome/
esphome/.device-builder-peer-link-key.bin
esphome/.device-builder-preferences.json
esphome/.device-builder.json
esphome/.device-builder.json.lock
esphome/secrets.yaml
zigbee2mqtt/database.db*
zigbee2mqtt/logs/

# When all add-on configurations are included, exclude common sensitive/runtime data
addon_configs/**/secrets.yaml
addon_configs/**/home-assistant_v2.db*
addon_configs/**/*.db*
addon_configs/**/*.log
addon_configs/**/.storage/*
addon_configs/**/auth*
addon_configs/**/tokens*
GITIGNORE
  chmod 600 "${GITIGNORE_FILE}"
}

ensure_default_ignore_rules() {
  local rule
  local required_rules=(
    'esphome/.git/'
    'esphome/.esphome/'
    'esphome/.device-builder-peer-link-key.bin'
    'esphome/.device-builder-preferences.json'
    'esphome/.device-builder.json'
    'esphome/.device-builder.json.lock'
    'esphome/secrets.yaml'
    'addon_configs/**/secrets.yaml'
    'addon_configs/**/home-assistant_v2.db*'
    'addon_configs/**/*.db*'
    'addon_configs/**/*.log'
    'addon_configs/**/.storage/*'
    'addon_configs/**/auth*'
    'addon_configs/**/tokens*'
  )

  local added=0
  for rule in "${required_rules[@]}"; do
    if ! grep -Fxq -- "${rule}" "${GITIGNORE_FILE}"; then
      if (( added == 0 )); then
        printf '
# Added by HA Config Sync update: ESPHome and app configuration safety rules
' >> "${GITIGNORE_FILE}"
      fi
      printf '%s
' "${rule}" >> "${GITIGNORE_FILE}"
      bashio::log.info "Git ignore update: appended missing rule ${rule}"
      added=1
    fi
  done

  if (( added == 1 )); then
    chmod 600 "${GITIGNORE_FILE}"
    bashio::log.info 'Added missing safe ESPHome and app configuration Git ignore rules to the existing file.'
  else
    bashio::log.info 'Git ignore update: all managed ESPHome and app configuration rules already present'
  fi
}

# The user-managed ignore file is stored in the Supervisor-managed add-on
# configuration folder. It is shared with the host-visible path documented in
# the Web UI and is never overwritten when it already exists.
if [[ ! -d "${APP_CONFIG_DIR}" ]]; then
  bashio::log.fatal "Add-on configuration directory is not mounted: ${APP_CONFIG_DIR}."
  exit 1
fi
if [[ ! -e "${GITIGNORE_FILE}" && -f "${LEGACY_GITIGNORE_FILE}" ]]; then
  cp "${LEGACY_GITIGNORE_FILE}" "${GITIGNORE_FILE}"
  chmod 600 "${GITIGNORE_FILE}"
  bashio::log.info "Migrated existing Git ignore rules from ${LEGACY_GITIGNORE_FILE} to ${GITIGNORE_FILE}."
elif [[ ! -e "${GITIGNORE_FILE}" ]]; then
  bashio::log.warning "Git ignore file not found; creating defaults at ${GITIGNORE_FILE}."
  create_default_gitignore
elif [[ ! -f "${GITIGNORE_FILE}" ]]; then
  bashio::log.fatal "Git ignore path exists but is not a regular file: ${GITIGNORE_FILE}."
  exit 1
else
  bashio::log.info "Using existing Git ignore file: ${GITIGNORE_FILE} ($(wc -c < "${GITIGNORE_FILE}") bytes)."
fi

ensure_default_ignore_rules

# Local Git objects, index, and snapshots are intentionally ephemeral. They are
# rebuilt after every add-on start and are kept outside persistent /data so they
# do not enlarge Home Assistant system backups.
rm -rf "${GIT_RUNTIME_DIR}"
mkdir -p "${GIT_RUNTIME_DIR}"
bashio::log.info "Using ephemeral local Git runtime directory: ${GIT_RUNTIME_DIR}."

askpass_file=''
web_pid=''
cleanup() {
  [[ -n "${askpass_file}" && -f "${askpass_file}" ]] && rm -f "${askpass_file}"
  [[ -n "${web_pid}" ]] && kill "${web_pid}" 2>/dev/null || true
}
trap cleanup EXIT

askpass_file="$(mktemp)"
chmod 700 "${askpass_file}"
cat >"${askpass_file}" <<'ASKPASS'
#!/bin/sh
case "$1" in
  *Username*) printf '%s\n' 'x-access-token' ;;
  *) printf '%s\n' "$GITHUB_TOKEN" ;;
esac
ASKPASS
export GIT_ASKPASS="${askpass_file}"
export GIT_TERMINAL_PROMPT=0
export GITHUB_TOKEN="${github_token}"

safe_git() {
  # Git metadata and the transient index live in /data. /homeassistant is used
  # only as a read-only source tree. Do not add reset, clean, checkout, restore, or
  # any worktree-mutating command to this add-on.
  GIT_INDEX_FILE="${INDEX_FILE}" \
  GIT_CONFIG_COUNT=1 \
  GIT_CONFIG_KEY_0=core.excludesfile \
  GIT_CONFIG_VALUE_0="${GITIGNORE_FILE}" \
  git --git-dir="${GIT_METADATA_DIR}" --work-tree="${CONFIG_DIR}" "$@"
}

discover_all_app_configs_mount() {
  local mount_line source_root
  ALL_APP_CONFIGS_DIR=''
  if [[ ! -r /proc/self/mountinfo ]]; then
    debug_log 'all_app_configs mount discovery: /proc/self/mountinfo is not readable'
    return 1
  fi

  while IFS= read -r mount_line; do
    source_root="$(printf '%s' "${mount_line}" | awk -F' - ' '{print $1}' | awk '{print $4}')"
    case "${source_root}" in
      /supervisor/app_configs)
        ALL_APP_CONFIGS_DIR="$(printf '%s' "${mount_line}" | awk -F' - ' '{print $1}' | awk '{print $5}')"
        debug_log "all_app_configs mount discovery: source=${source_root}; container_target=${ALL_APP_CONFIGS_DIR}"
        return 0
        ;;
    esac
  done < /proc/self/mountinfo

  debug_log 'all_app_configs mount discovery: no /supervisor/app_configs root mount found'
  return 1
}

add_all_app_configs_to_index() {
  if [[ "${include_all_app_configs}" != 'true' ]]; then
    debug_log 'all app configurations: disabled'
    return 0
  fi
  if ! discover_all_app_configs_mount || [[ -z "${ALL_APP_CONFIGS_DIR}" || ! -d "${ALL_APP_CONFIGS_DIR}" ]]; then
    bashio::log.warning 'All app configurations are enabled, but the Supervisor all_app_configs mount could not be found. Skipping them.'
    debug_log 'all app configurations: enabled but no usable mount was discovered'
    return 0
  fi

  bashio::log.warning 'All app configurations are enabled. Ensure the destination repository remains private.'
  debug_log "all app configurations: creating isolated snapshot from ${ALL_APP_CONFIGS_DIR}"
  rm -rf "${SNAPSHOT_DIR}/addon_configs"
  mkdir -p "${SNAPSHOT_DIR}/addon_configs"
  rsync -a --delete "${ALL_APP_CONFIGS_DIR}/" "${SNAPSHOT_DIR}/addon_configs/"
  GIT_INDEX_FILE="${INDEX_FILE}" \
  GIT_CONFIG_COUNT=1 \
  GIT_CONFIG_KEY_0=core.excludesfile \
  GIT_CONFIG_VALUE_0="${GITIGNORE_FILE}" \
  git --git-dir="${GIT_METADATA_DIR}" --work-tree="${SNAPSHOT_DIR}" add -A -- addon_configs
  debug_log "all app configurations: staged $(GIT_INDEX_FILE="${INDEX_FILE}" git --git-dir="${GIT_METADATA_DIR}" diff --cached --name-only -- addon_configs | wc -l | tr -d ' ') path(s)"
}


debug_log() {
  local message="$1"
  local timestamp
  timestamp="$(date -u +'%Y-%m-%dT%H:%M:%SZ')"
  printf '%s %s\n' "${timestamp}" "${message}" >>"${SYNC_DEBUG_LOG}"
  chmod 600 "${SYNC_DEBUG_LOG}"
  # Keep at most the latest 512 KiB without relying on external log rotation.
  if (( $(wc -c < "${SYNC_DEBUG_LOG}") > 524288 )); then
    tail -c 524288 "${SYNC_DEBUG_LOG}" >"${SYNC_DEBUG_LOG}.tmp"
    mv "${SYNC_DEBUG_LOG}.tmp" "${SYNC_DEBUG_LOG}"
    chmod 600 "${SYNC_DEBUG_LOG}"
  fi
}

log_mount_diagnostics() {
  local path option_slug mount_lines
  debug_log '=== Startup mount diagnostics ==='
  for path in /homeassistant /config /data /addons /tmp/ha-config-sync-git; do
    if [[ -d "${path}" ]]; then
      debug_log "container directory ${path}: present ($(ls -ld "${path}" 2>/dev/null || true))"
      debug_log "container directory ${path}: entries=$(ls -A "${path}" 2>/dev/null | tr '\n' ',' | sed 's/,$//' || true)"
    else
      debug_log "container directory ${path}: missing"
    fi
  done
  if [[ -d "${APP_CONFIG_DIR}" ]]; then
    debug_log "app_config mount is available at ${APP_CONFIG_DIR}; active ignore file=${GITIGNORE_FILE}"
  else
    debug_log "app_config mount is unavailable at ${APP_CONFIG_DIR}"
  fi

  debug_log "options file: ${OPTIONS_FILE}"
  if [[ -r "${OPTIONS_FILE}" ]]; then
    option_slug="$(jq -r '.slug // "unknown"' "${OPTIONS_FILE}" 2>/dev/null || printf 'unknown')"
    debug_log "options-file slug field: ${option_slug}"
    debug_log "configured repository_url: ${repository_url}"
    debug_log "configured branch: ${branch}"
    debug_log "configured git_name: ${git_name}"
    debug_log "configured git_email: ${git_email}"
    debug_log "include_all_app_configs: ${include_all_app_configs}"
    debug_log 'github_token: [configured; value not logged]'
  else
    debug_log 'options file is not readable'
  fi

  debug_log 'relevant /proc/self/mountinfo entries:'
  if [[ -r /proc/self/mountinfo ]]; then
    mount_lines="$(grep -E ' /homeassistant | /config | /data | /addons | /tmp/ha-config-sync-git ' /proc/self/mountinfo || true)"
    if [[ -n "${mount_lines}" ]]; then
      while IFS= read -r mount_line; do
        debug_log "mountinfo: ${mount_line}"
      done <<< "${mount_lines}"
    else
      debug_log 'mountinfo: no entries matched /homeassistant, /config, /data, /addons, or /tmp/ha-config-sync-git'
    fi
  else
    debug_log 'mountinfo: /proc/self/mountinfo is not readable'
  fi
  if discover_all_app_configs_mount; then
    debug_log "all_app_configs discovery result: ${ALL_APP_CONFIGS_DIR}"
  else
    debug_log 'all_app_configs discovery result: no mount found'
  fi
  debug_log '=== End startup mount diagnostics ==='
}

write_status() {
  local status_key="$1"
  local timestamp
  timestamp="$(date -u +'%Y-%m-%dT%H:%M:%SZ')"
  python3 - "${STATUS_FILE}" "${status_key}" "${timestamp}" <<'PYTHON'
import json
import sys
from pathlib import Path

path = Path(sys.argv[1])
key = sys.argv[2]
timestamp = sys.argv[3]
try:
    status = json.loads(path.read_text(encoding="utf-8"))
except (FileNotFoundError, json.JSONDecodeError):
    status = {}
status[key] = timestamp
path.write_text(json.dumps(status), encoding="utf-8")
path.chmod(0o600)
PYTHON
}

verify_private_repository() {
  local repository_slug api_response private_status

  case "${repository_url}" in
    https://github.com/*) repository_slug="${repository_url#https://github.com/}" ;;
    git@github.com:*) repository_slug="${repository_url#git@github.com:}" ;;
    ssh://git@github.com/*) repository_slug="${repository_url#ssh://git@github.com/}" ;;
    *)
      bashio::log.fatal 'The backup repository must be a GitHub repository so its private visibility can be verified.'
      return 1
      ;;
  esac

  repository_slug="${repository_slug%/}"
  repository_slug="${repository_slug%.git}"
  if ! [[ "${repository_slug}" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]]; then
    bashio::log.fatal 'repository_url must identify one GitHub owner/repository pair.'
    return 1
  fi

  if ! api_response="$(curl --fail --silent --show-error \
    --connect-timeout 10 --max-time 30 \
    --header "Accept: application/vnd.github+json" \
    --header "Authorization: Bearer ${github_token}" \
    "https://api.github.com/repos/${repository_slug}")"; then
    bashio::log.fatal 'Could not verify the target repository visibility. No configuration data will be committed or pushed.'
    return 1
  fi

  private_status="$(printf '%s' "${api_response}" | jq -r '.private // empty')"
  if [[ "${private_status}" != 'true' ]]; then
    bashio::log.fatal 'The target repository is not private. No configuration data will be committed or pushed.'
    return 1
  fi

  bashio::log.info 'Verified that the target repository is private.'
}

initialize_empty_remote_repository() {
  bashio::log.info "Remote branch '${branch}' does not exist yet; initializing the private backup repository."
  local readme_file empty_tree commit
  readme_file="${SNAPSHOT_DIR}/README.md"
  mkdir -p "${SNAPSHOT_DIR}"
  cat >"${readme_file}" <<'README'
# Home Assistant Configuration Backup

This private repository stores Home Assistant configuration backups created by [HA Config Sync](https://github.com/ma-world/ha-config).
README

  rm -f "${INDEX_FILE}"
  GIT_INDEX_FILE="${INDEX_FILE}" git --git-dir="${GIT_METADATA_DIR}" --work-tree="${SNAPSHOT_DIR}" read-tree --empty
  GIT_INDEX_FILE="${INDEX_FILE}" git --git-dir="${GIT_METADATA_DIR}" --work-tree="${SNAPSHOT_DIR}" add README.md
  empty_tree="$(GIT_INDEX_FILE="${INDEX_FILE}" git --git-dir="${GIT_METADATA_DIR}" write-tree)"
  commit="$(git --git-dir="${GIT_METADATA_DIR}" commit-tree "${empty_tree}" -m 'Initialize Home Assistant configuration backup repository')"
  git --git-dir="${GIT_METADATA_DIR}" update-ref "refs/heads/${branch}" "${commit}"
  if ! git --git-dir="${GIT_METADATA_DIR}" push --set-upstream origin "refs/heads/${branch}:refs/heads/${branch}"; then
    bashio::log.fatal 'Could not push the initial README commit to the backup repository.'
    return 1
  fi
  rm -f "${readme_file}" "${INDEX_FILE}"
  git --git-dir="${GIT_METADATA_DIR}" fetch --prune origin
  debug_log "initialized empty backup repository with README commit=${commit}"
}


add_esphome_as_regular_files() {
  local esphome_source="${CONFIG_DIR}/esphome"
  local esphome_snapshot="${SNAPSHOT_DIR}/esphome"

  if [[ ! -d "${esphome_source}" ]]; then
    debug_log 'ESPHome snapshot: source directory not present'
    return 0
  fi

  debug_log 'ESPHome snapshot: staging configuration files as regular files; internal Git metadata is excluded'
  rm -rf "${esphome_snapshot}"
  mkdir -p "${esphome_snapshot}"
  rsync -a --delete \
    --exclude='.git/' \
    --exclude='.esphome/' \
    --exclude='.device-builder-peer-link-key.bin' \
    --exclude='.device-builder-preferences.json' \
    --exclude='.device-builder.json' \
    --exclude='.device-builder.json.lock' \
    --exclude='secrets.yaml' \
    "${esphome_source}/" "${esphome_snapshot}/"

  # Remove the Gitlink from the temporary index, then add the isolated normal
  # files under the original esphome path. /homeassistant/esphome is never
  # changed.
  GIT_INDEX_FILE="${INDEX_FILE}" git --git-dir="${GIT_METADATA_DIR}" --work-tree="${SNAPSHOT_DIR}" update-index --force-remove -- esphome || true
  GIT_INDEX_FILE="${INDEX_FILE}" \
  GIT_CONFIG_COUNT=1 \
  GIT_CONFIG_KEY_0=core.excludesfile \
  GIT_CONFIG_VALUE_0="${GITIGNORE_FILE}" \
  git --git-dir="${GIT_METADATA_DIR}" --work-tree="${SNAPSHOT_DIR}" add -f -- esphome
  debug_log "ESPHome snapshot: staged $(GIT_INDEX_FILE="${INDEX_FILE}" git --git-dir="${GIT_METADATA_DIR}" ls-files -- esphome | wc -l | tr -d ' ') regular file path(s)"
}

rebuild_index_from_config() {
  bashio::log.info 'Rebuilding isolated Git index from the read-only /homeassistant source tree.'
  # Rebuilding only the index applies ignore changes immediately without
  # modifying a single file under /homeassistant.
  rm -f "${INDEX_FILE}"
  safe_git read-tree --empty
  safe_git add -A -- .
  add_esphome_as_regular_files
  add_all_app_configs_to_index
  bashio::log.info "Staged $(GIT_INDEX_FILE="${INDEX_FILE}" git --git-dir="${GIT_METADATA_DIR}" diff --cached --name-only | wc -l | tr -d ' ') path(s) after applying ignore rules."

  # Preserve a copy of the rules in the private repository under a neutral name.
  # The original file remains in persistent /data and is ignored by its own rules.
  mkdir -p "${SNAPSHOT_DIR}"
  cp "${GITIGNORE_FILE}" "${SNAPSHOT_DIR}/ha_config_sync.gitignore.backup"
  GIT_INDEX_FILE="${INDEX_FILE}" git --git-dir="${GIT_METADATA_DIR}" --work-tree="${SNAPSHOT_DIR}" add -f ha_config_sync.gitignore.backup 2>/dev/null || true
  rm -f "${SNAPSHOT_DIR}/ha_config_sync.gitignore.backup"
}

log_pre_push_analysis() {
  local analysis_file sized_file staged_count total_size sized_line
  analysis_file="$(mktemp)"
  sized_file="$(mktemp)"

  # `ls-files -s` emits: "mode object-id stage<TAB>path". Resolve every blob
  # size with a single `cat-file --batch-check` process instead of forking one
  # `cat-file` per staged path; the object id is echoed back via %(rest).
  GIT_INDEX_FILE="${INDEX_FILE}" git --git-dir="${GIT_METADATA_DIR}" \
    -c core.quotePath=false ls-files -s >"${analysis_file}"
  staged_count="$(wc -l < "${analysis_file}" | tr -d ' ')"
  awk -F'\t' '{ split($1, meta, " "); print meta[2], $2 }' "${analysis_file}" \
    | git --git-dir="${GIT_METADATA_DIR}" cat-file --batch-check='%(objectsize) %(rest)' \
      >"${sized_file}" 2>/dev/null || true
  total_size="$(awk '$1 ~ /^[0-9]+$/ { sum += $1 } END { print sum + 0 }' "${sized_file}")"

  debug_log '=== Pre-push staged content analysis ==='
  debug_log "local commit: ${new_commit}"
  debug_log "parent commit: ${parent_commit}"
  debug_log "staged paths: ${staged_count}"
  debug_log "staged content bytes: ${total_size}"
  debug_log 'largest staged paths (top 20 by Git blob size):'

  while IFS= read -r sized_line; do
    debug_log "staged path: ${sized_line%% *} bytes | ${sized_line#* }"
  done < <(awk '$1 ~ /^[0-9]+$/' "${sized_file}" | sort -rn -k1,1 | head -20)

  debug_log 'critical ignore checks:'
  local critical_path
  for critical_path in \
    home-assistant_v2.db \
    home-assistant_v2.db-wal \
    frigate.db \
    deps \
    model_cache \
    www/community \
    zigbee2mqtt/log \
    zigbee2mqtt/database.db \
    esphome/.git; do
    if GIT_INDEX_FILE="${INDEX_FILE}" git --git-dir="${GIT_METADATA_DIR}" ls-files --error-unmatch -- "${critical_path}" >/dev/null 2>&1; then
      debug_log "critical path indexed: ${critical_path}"
    elif GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.excludesfile GIT_CONFIG_VALUE_0="${GITIGNORE_FILE}" git --git-dir="${GIT_METADATA_DIR}" --work-tree="${CONFIG_DIR}" check-ignore -q -- "${critical_path}" 2>/dev/null; then
      debug_log "critical path ignored: ${critical_path}"
    else
      debug_log "critical path not indexed: ${critical_path}"
    fi
  done

  rm -f "${analysis_file}" "${sized_file}"
  debug_log '=== End pre-push staged content analysis ==='
}


sync_configuration() {
  debug_log "sync started; repository=${repository_url}; branch=${branch}; active_ignore_file=${GITIGNORE_FILE}"
  write_status last_check
  if ! verify_private_repository; then
    debug_log 'sync stopped: private repository verification failed'
    return 1
  fi

  mkdir -p "${GIT_METADATA_DIR}"
  if [[ ! -f "${GIT_METADATA_DIR}/HEAD" ]]; then
    git init --bare --initial-branch="${branch}" "${GIT_METADATA_DIR}"
  fi

  # A previous add-on version may have created the bare metadata directory
  # before the origin remote was added. Ensure origin exists on every run.
  if git --git-dir="${GIT_METADATA_DIR}" remote get-url origin >/dev/null 2>&1; then
    git --git-dir="${GIT_METADATA_DIR}" remote set-url origin "${repository_url}"
  else
    git --git-dir="${GIT_METADATA_DIR}" remote add origin "${repository_url}"
  fi

  git --git-dir="${GIT_METADATA_DIR}" config user.name "${git_name}"
  git --git-dir="${GIT_METADATA_DIR}" config user.email "${git_email}"
  git --git-dir="${GIT_METADATA_DIR}" config http.version HTTP/1.1
  # Abort stalled HTTPS transfers instead of blocking the sync loop forever:
  # fail once the transfer stays below 1 KiB/s for 60 seconds.
  git --git-dir="${GIT_METADATA_DIR}" config http.lowSpeedLimit 1024
  git --git-dir="${GIT_METADATA_DIR}" config http.lowSpeedTime 60
  debug_log 'Git transport configured: HTTP/1.1; low-speed abort after 60s below 1 KiB/s'

  # Fetch all remote references. Fetching a specific branch fails with
  # "couldn't find remote ref" when a newly created private repository has no
  # first commit yet; that empty state is initialized safely below.
  if ! git --git-dir="${GIT_METADATA_DIR}" fetch --prune origin; then
    debug_log 'sync stopped: remote fetch failed'
    bashio::log.warning 'Remote repository could not be fetched; the next run will retry.'
    return 1
  fi

  if git --git-dir="${GIT_METADATA_DIR}" show-ref --verify --quiet "refs/remotes/origin/${branch}"; then
    git --git-dir="${GIT_METADATA_DIR}" update-ref "refs/heads/${branch}" "refs/remotes/origin/${branch}"
  else
    initialize_empty_remote_repository || return 1
  fi

  rebuild_index_from_config

  local parent_tree parent_commit new_tree commit_message new_commit
  parent_commit="$(git --git-dir="${GIT_METADATA_DIR}" rev-parse "refs/heads/${branch}")"
  parent_tree="$(git --git-dir="${GIT_METADATA_DIR}" rev-parse "${parent_commit}^{tree}")"
  new_tree="$(GIT_INDEX_FILE="${INDEX_FILE}" git --git-dir="${GIT_METADATA_DIR}" write-tree)"

  if [[ "${new_tree}" == "${parent_tree}" ]]; then
    debug_log 'sync completed: no configuration changes detected'
    bashio::log.info 'No configuration changes to sync.'
    return 0
  fi

  commit_message="Home Assistant configuration sync $(date -u +'%Y-%m-%dT%H:%M:%SZ')"
  new_commit="$(GIT_INDEX_FILE="${INDEX_FILE}" git --git-dir="${GIT_METADATA_DIR}" commit-tree "${new_tree}" -p "${parent_commit}" -m "${commit_message}")"
  git --git-dir="${GIT_METADATA_DIR}" update-ref "refs/heads/${branch}" "${new_commit}" "${parent_commit}"

  log_pre_push_analysis

  local push_output push_status
  push_output="$(mktemp)"
  if git --git-dir="${GIT_METADATA_DIR}" push origin "refs/heads/${branch}:refs/heads/${branch}" >"${push_output}" 2>&1; then
    rm -f "${push_output}"
  else
    push_status=$?
    debug_log "sync push failed; local_commit=${new_commit}; exit_status=${push_status}"
    while IFS= read -r push_line || [[ -n "${push_line}" ]]; do
      debug_log "push output: ${push_line}"
    done < "${push_output}"
    rm -f "${push_output}"
    bashio::log.error 'Configuration commit was created locally, but the push failed. Full Git push output is available in the sync debug log.'
    return 1
  fi

  write_status last_commit
  debug_log "sync completed successfully; commit=${new_commit}"
  bashio::log.info 'Configuration was committed and pushed successfully.'
}

# Sleep until the next scheduled run, but return early as soon as the Web UI
# "Sync now" button has created the request file.
wait_for_next_run() {
  local waited=0
  while (( waited < interval_seconds )); do
    if [[ -e "${SYNC_REQUEST_FILE}" ]]; then
      rm -f "${SYNC_REQUEST_FILE}"
      bashio::log.info 'Manual sync requested from the Web UI; starting now.'
      return 0
    fi
    sleep 5
    waited=$((waited + 5))
  done
}

python3 /web.py &
web_pid=$!

# Drop a stale request left by a previous container so it does not force an
# extra run before the first scheduled interval.
rm -f "${SYNC_REQUEST_FILE}"

log_mount_diagnostics
interval_seconds=$((sync_interval_hours * 3600))
bashio::log.info "Sync starts immediately and repeats every ${sync_interval_hours} hour(s). Use the Web UI \"Sync now\" button to run on demand."
while true; do
  # Hold an exclusive lock for the whole sync so the Web UI "Clear local Git
  # cache" action cannot delete Git runtime data mid-run.
  if ! (
    flock -x 9
    sync_configuration
  ) 9>"${SYNC_LOCK_FILE}"; then
    bashio::log.warning 'Configuration sync failed; retrying at the next scheduled interval.'
  fi
  wait_for_next_run
done
