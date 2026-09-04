#!/usr/bin/env python3
"""Authenticated Home Assistant ingress panel for HA Config Sync status and diagnostics."""
from http import HTTPStatus
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from datetime import datetime, timezone
import os
import re
import json
import time
import fcntl
import subprocess
from urllib.parse import parse_qs, urlparse

CONFIG_DIR = Path("/homeassistant")
ADDON_CONFIG_DIR = Path("/config")
GITIGNORE_FILE = ADDON_CONFIG_DIR / "gitignore"
STATUS_FILE = Path("/data/sync-status.json")
SYNC_LOCK_FILE = Path("/data/sync.lock")
SYNC_REQUEST_FILE = Path("/data/sync-now.request")
WEB_DEBUG_LOG = Path("/data/web-editor-debug.log")
SYNC_DEBUG_LOG = Path("/data/sync-debug.log")
OPTIONS_FILE = Path("/data/options.json")
GIT_RUNTIME_DIR = Path("/tmp/ha-config-sync-git")
GIT_METADATA_DIR = GIT_RUNTIME_DIR / "git"
ADDON_VERSION = os.getenv("ADDON_VERSION", "unknown")
PROJECT_URL = "https://github.com/ma-world/ha-config"
# Keep this in exact sync with create_default_gitignore() in run.sh.
DEFAULT_RULES = """# Home Assistant runtime and generated data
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
"""

PAGE = """<!doctype html>
<html lang="en">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1">
  <title>HA Config Sync Status</title>
  <style>
    :root { color-scheme: light dark; font-family: system-ui, -apple-system, sans-serif; }
    body { margin: 0; background: #f4f6f8; color: #1f2933; }
    main { max-width: 900px; margin: 28px auto; padding: 0 20px; }
    section { background: #fff; padding: 24px; border-radius: 10px; box-shadow: 0 2px 8px #0002; }
    h1 { margin: 0; font-size: 1.5rem; }
    .header { display: flex; align-items: baseline; justify-content: space-between; gap: 16px; margin-bottom: 16px; }
    .metadata { color: #5e6b76; font-size: .9rem; white-space: nowrap; }
    a { color: #0288d1; }
    p { line-height: 1.5; }
    .repository-link { display: inline-block; padding: 9px 14px; border-radius: 5px; background: #37474f; color: #fff; font-weight: 700; text-decoration: none; }
    .repository-link:hover { background: #455a64; }
    .top-actions { display: flex; flex-wrap: wrap; align-items: center; gap: 10px; margin: 0 0 16px; }
    .top-actions form { margin: 0; }
    .top-actions button { margin: 0; }
    button { margin-top: 16px; margin-right: 8px; padding: 9px 14px; border: 0; border-radius: 5px; background: #03a9f4; color: #fff; font-family: inherit; font-size: inherit; line-height: inherit; font-weight: 700; cursor: pointer; }
    .sync-button { background: #2e7d32; color: #fff; }
    .sync-button:hover { background: #1b5e20; }
    .danger-button { background: #c62828; }
    .danger-button:hover { background: #b71c1c; }
    .notice { padding: 10px 12px; border-radius: 6px; background: #d9f5e5; color: #095a31; }
    .warning { padding: 10px 12px; border-radius: 6px; background: #fff1c2; color: #6a4600; line-height: 1.5; }
    .error { padding: 10px 12px; border-radius: 6px; background: #ffd9d9; color: #7a0000; line-height: 1.5; }
    .logs { margin-top: 28px; padding-top: 20px; border-top: 1px solid #c7cdd4; }
    .log-links { display: flex; flex-wrap: wrap; align-items: center; gap: 10px; margin-bottom: 12px; }
    .log-links form { margin: 0; }
    .log-links button { margin: 0; }
    .log-link { display: inline-block; padding: 9px 14px; border-radius: 5px; background: #37474f; color: #fff; font-weight: 700; text-decoration: none; }
    .log-link:hover { background: #455a64; }
    pre { max-height: 22em; overflow: auto; padding: 12px; border: 1px solid #89939e; border-radius: 6px; background: #151a1f; color: #ecf1f5; white-space: pre-wrap; overflow-wrap: anywhere; font: 12px/1.45 ui-monospace, SFMono-Regular, Menlo, monospace; }
    .status { display: grid; grid-template-columns: repeat(auto-fit, minmax(230px, 1fr)); gap: 12px; margin: 16px 0; }
    .status-item { padding: 12px; border: 1px solid #c7cdd4; border-radius: 6px; }
    .status-label { display: block; font-size: .85rem; color: #5e6b76; }
    .status-value { display: block; margin-top: 4px; font-weight: 700; }
    code { background: #e8ebef; padding: 2px 4px; border-radius: 3px; }
    @media (prefers-color-scheme: dark) { body { background: #101418; color: #ecf1f5; } section { background: #20262c; } textarea { background: #151a1f; color: #ecf1f5; } .notice { background: #153d29; color: #bff5d3; } .warning { background: #4a3612; color: #ffe2a3; } .error { background: #4a1717; color: #ffb8b8; } .logs { border-color: #48535e; } .log-link { background: #455a64; color: #fff; } .log-link:hover { background: #546e7a; } .status-item { border-color: #48535e; } .status-label, .metadata { color: #b5c0c9; } a { color: #4fc3f7; } .repository-link { background: #455a64; color: #fff; } .repository-link:hover { background: #546e7a; } .danger-button { background: #c62828; } .danger-button:hover { background: #b71c1c; } .sync-button { background: #2e7d32; color: #fff; } .sync-button:hover { background: #1b5e20; } code { background: #343d46; } }
  </style>
</head>
<body>
<main><section>
  <div class="header">
    <h1>HA Config Sync Status</h1>
    <span class="metadata">Version {version} · <a href="{project_url}" target="_blank" rel="noopener noreferrer">GitHub project</a></span>
  </div>
  {notice}
  <div class="status">
    <div class="status-item"><span class="status-label">Last check</span><span class="status-value">{last_check}</span></div>
    <div class="status-item"><span class="status-label">Last commit with changes</span><span class="status-value">{last_commit}</span></div>
  </div>
  <div class="top-actions">
    {backup_repository_link}
    <form method="post" action="sync-now">
      <button class="sync-button" type="submit">Sync now</button>
    </form>
  </div>
  <p>Home Assistant configuration source: <code>/homeassistant</code>. Git metadata and diagnostics: <code>/data</code>.</p>
  {secrets_warning}
  {all_app_configs_warning}
  <p><strong>Security:</strong> Keep <code>secrets.yaml</code> ignored unless you deliberately want to store secrets in a private repository.</p>
  <section class="logs">
    <h2>Active Git ignore rules</h2>
    <p>Edit this persistent user-managed file with File Editor or Studio Code Server:</p>
    <pre>{host_gitignore_path}</pre>
    <p>Inside the add-on container, this same file is mounted at <code>/config/gitignore</code>. This read-only preview shows the exact rules currently applied during synchronization.</p>
    <pre>{rules}</pre>
  </section>
  <form method="post" action="clear-cache" onsubmit="return confirm('Clear the local Git cache and remove legacy persistent Git data? Unpushed local commits will be discarded. The next sync will rebuild local Git data.');">
    <button class="danger-button" type="submit">Clear local Git cache</button>
  </form>
  <section class="logs">
    <h2>Diagnostics</h2>
    <p>These are selected diagnostic logs from the add-on’s persistent <code>/data</code> directory. Local Git metadata is stored ephemerally under <code>/tmp/ha-config-sync-git</code> and is never exposed here.</p>
    <div class="log-links">
      <a class="log-link" href="./sync-log">View sync debug log</a>
      <a class="log-link" href="./sync-log?download=1">Download sync debug log</a>
      <form method="post" action="clear-sync-log" onsubmit="return confirm('Clear the sync debug log?');">
        <button class="danger-button" type="submit">Clear sync debug log</button>
      </form>
    </div>
    <h3>Startup mount diagnostics and latest sync debug log</h3>
    <pre>{sync_log_preview}</pre>
  </section>
</section></main>
</body></html>"""


def debug_log(message: str) -> None:
    timestamp = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")
    try:
        with WEB_DEBUG_LOG.open("a", encoding="utf-8") as log_file:
            log_file.write(f"{timestamp} {message}\n")
        WEB_DEBUG_LOG.chmod(0o600)
    except OSError:
        pass


MAX_LOG_BYTES = 256 * 1024


def read_log(path: Path) -> str:
    try:
        with path.open("rb") as log_file:
            log_file.seek(0, 2)
            size = log_file.tell()
            log_file.seek(max(0, size - MAX_LOG_BYTES))
            content = log_file.read().decode("utf-8", errors="replace")
        prefix = "[Showing the last 256 KiB]\n" if size > MAX_LOG_BYTES else ""
        return prefix + content
    except FileNotFoundError:
        return "No diagnostic log has been created yet."
    except OSError as error:
        return f"Unable to read diagnostic log: {error}"


def serve_log(handler: BaseHTTPRequestHandler, path: Path, download: bool) -> None:
    content = read_log(path).encode("utf-8")
    handler.send_response(HTTPStatus.OK)
    handler.send_header("Content-Type", "text/plain; charset=utf-8")
    handler.send_header("Cache-Control", "no-store")
    handler.send_header("X-Content-Type-Options", "nosniff")
    if download:
        handler.send_header("Content-Disposition", f'attachment; filename="{path.name}"')
    else:
        handler.send_header("Content-Disposition", f'inline; filename="{path.name}"')
    handler.send_header("Content-Length", str(len(content)))
    handler.end_headers()
    handler.wfile.write(content)


def html_escape(value: str) -> str:
    return (value.replace("&", "&amp;").replace("<", "&lt;")
                 .replace(">", "&gt;").replace('"', "&quot;"))


def render_page(template: str, values: dict[str, str]) -> str:
    """Fill {name} placeholders in a single pass.

    The template is scanned once, so substituted values (user-managed ignore
    rules, log output) are never re-scanned for further placeholders, and the
    literal braces in the inline CSS are left untouched.
    """
    pattern = re.compile("|".join(re.escape("{" + key + "}") for key in values))
    return pattern.sub(lambda match: values[match.group(0)[1:-1]], template)


def acquire_sync_lock(deadline_seconds: float = 120.0) -> int | None:
    """Take the exclusive lock the sync loop in run.sh holds during a run.

    Returns an open file descriptor to release with release_sync_lock(), or
    None if a sync stayed in progress past the deadline.
    """
    fd = os.open(str(SYNC_LOCK_FILE), os.O_CREAT | os.O_RDWR, 0o600)
    deadline = time.monotonic() + deadline_seconds
    while True:
        try:
            fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
            return fd
        except OSError:
            if time.monotonic() >= deadline:
                os.close(fd)
                return None
            time.sleep(0.5)


def release_sync_lock(fd: int) -> None:
    try:
        fcntl.flock(fd, fcntl.LOCK_UN)
    finally:
        os.close(fd)


def host_gitignore_path() -> str:
    """Derive Studio Code's host-visible path from Supervisor mount metadata."""
    try:
        for line in Path("/proc/self/mountinfo").read_text(encoding="utf-8").splitlines():
            parts = line.split(" - ", 1)
            if len(parts) != 2:
                continue
            pre, post = parts
            fields = pre.split()
            if len(fields) < 5 or fields[4] != "/config":
                continue
            source_root = fields[3]
            marker = "/supervisor/app_configs/"
            if source_root.startswith(marker):
                slug = source_root.removeprefix(marker).strip("/")
                if slug:
                    return f"/addon_configs/{slug}/gitignore"
    except OSError:
        pass
    return "/config/gitignore (inside the add-on container)"


def backup_repository_url() -> str | None:
    try:
        output = subprocess.check_output(
            ["git", f"--git-dir={GIT_METADATA_DIR}", "remote", "get-url", "origin"],
            text=True,
            stderr=subprocess.DEVNULL,
        ).strip()
    except (OSError, subprocess.CalledProcessError):
        return None

    if output.startswith("https://github.com/"):
        return output.removesuffix(".git").rstrip("/")
    if output.startswith("git@github.com:"):
        return "https://github.com/" + output.removeprefix("git@github.com:").removesuffix(".git")
    if output.startswith("ssh://git@github.com/"):
        return "https://github.com/" + output.removeprefix("ssh://git@github.com/").removesuffix(".git")
    return None


def backup_repository_link() -> str:
    url = backup_repository_url()
    if not url:
        return ""
    safe_url = html_escape(url)
    return (f'<a class="repository-link" href="{safe_url}" target="_blank" '
            f'rel="noopener noreferrer">Open private backup repository</a>')


def read_rules() -> tuple[str, str]:
    try:
        rules = GITIGNORE_FILE.read_text(encoding="utf-8")
    except FileNotFoundError:
        rules = ""
    except OSError as error:
        return "", f"<p class='error'><strong>Cannot read the Git ignore file:</strong> {html_escape(str(error))}</p>"

    if rules.strip():
        debug_log(f"editor read {len(rules)} bytes from {GITIGNORE_FILE}")
        return rules, ""

    debug_log(f"editor found no rules in {GITIGNORE_FILE}; creating defaults")
    try:
        GITIGNORE_FILE.write_text(DEFAULT_RULES, encoding="utf-8")
        GITIGNORE_FILE.chmod(0o600)
    except OSError as error:
        debug_log(f"editor failed to create {GITIGNORE_FILE}: {error}")
        return "", f"<p class='error'><strong>Cannot create the Git ignore file:</strong> {html_escape(str(error))}</p>"
    debug_log(f"editor created default rules at {GITIGNORE_FILE}")
    return DEFAULT_RULES, ""


def git_last_commit() -> str | None:
    if not (GIT_METADATA_DIR / "HEAD").is_file():
        return None
    try:
        return subprocess.check_output(
            ["git", f"--git-dir={GIT_METADATA_DIR}", "log", "-1", "--format=%cI"],
            text=True,
            stderr=subprocess.DEVNULL,
        ).strip() or None
    except (OSError, subprocess.CalledProcessError):
        return None


def format_timestamp(value: str | None, fallback: str) -> str:
    if not value:
        return fallback
    try:
        parsed = datetime.fromisoformat(value.replace("Z", "+00:00"))
        return parsed.astimezone(timezone.utc).strftime("%Y-%m-%d %H:%M:%S UTC")
    except ValueError:
        return value


def include_all_app_configs_enabled() -> bool:
    try:
        return json.loads(OPTIONS_FILE.read_text(encoding="utf-8")).get("include_all_app_configs") is True
    except (FileNotFoundError, ValueError):
        return False


def all_app_configs_warning() -> str:
    if include_all_app_configs_enabled():
        return ("<p class='warning'><strong>All app configurations are included.</strong> "
                "The backup contains configuration data for other apps. Keep the destination repository private and review the active Git ignore rules.</p>")
    return ""


def secrets_warning(rules: str) -> str:
    secrets_ignored = any(
        line.strip().lstrip("/") == "secrets.yaml"
        for line in rules.splitlines()
        if not line.strip().startswith("#")
    )
    if secrets_ignored:
        return ("<p class='warning'><strong>Secrets protection is active.</strong> "
                "The Git ignore rules exclude <code>secrets.yaml</code>. To include secrets, explicitly edit the Git ignore file in File Editor or Studio Code Server and remove the relevant rules.</p>")
    return ("<p class='warning'><strong>Secrets may be included.</strong> "
            "The Git ignore rules do not exclude <code>secrets.yaml</code>. Keep the destination repository private and review the active rules carefully.</p>")


def read_status() -> dict[str, str]:
    try:
        status = json.loads(STATUS_FILE.read_text(encoding="utf-8"))
    except (FileNotFoundError, ValueError):
        status = {}
    return {
        "last_check": format_timestamp(status.get("last_check"), "Not checked yet"),
        # Fall back to the existing local Git history so the UI shows commits
        # made before this status tracking feature was introduced.
        "last_commit": format_timestamp(
            status.get("last_commit") or git_last_commit(), "No commits yet"
        ),
    }


class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        parsed_url = urlparse(self.path)
        path = parsed_url.path.rstrip("/") or "/"
        query = parse_qs(parsed_url.query)
        if path == "/sync-log":
            download = "download" in query
            debug_log(f"sync debug log requested; download={download}")
            serve_log(self, SYNC_DEBUG_LOG, download)
            return
        if path != "/":
            self.send_error(HTTPStatus.NOT_FOUND)
            return
        if "sync-requested=1" in query:
            message = '<p class="notice">Manual sync requested. It starts within a few seconds and the status above updates once it finishes.</p>'
        elif "sync-request-error=1" in query:
            message = '<p class="error">Could not request a manual sync.</p>'
        elif "cache-cleared=1" in query:
            message = '<p class="notice">Local Git cache cleared. The next sync will download the repository again.</p>'
        elif "cache-clear-busy=1" in query:
            message = '<p class="warning">A configuration sync is currently running. The local Git cache was not cleared; try again once the sync finishes.</p>'
        elif "sync-log-cleared=1" in query:
            message = '<p class="notice">Sync debug log cleared.</p>'
        elif "sync-log-clear-error=1" in query:
            message = '<p class="error">Could not clear the sync debug log.</p>'
        else:
            message = ""
        status = read_status()
        rules, rules_error = read_rules()
        page = render_page(PAGE, {
            "notice": message + rules_error,
            "secrets_warning": secrets_warning(rules),
            "all_app_configs_warning": all_app_configs_warning(),
            "backup_repository_link": backup_repository_link(),
            "rules": html_escape(rules),
            "host_gitignore_path": html_escape(host_gitignore_path()),
            "last_check": html_escape(status["last_check"]),
            "last_commit": html_escape(status["last_commit"]),
            "sync_log_preview": html_escape(read_log(SYNC_DEBUG_LOG)),
            "version": html_escape(ADDON_VERSION),
            "project_url": PROJECT_URL,
        })
        body = page.encode("utf-8")
        self.send_response(HTTPStatus.OK)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Content-Security-Policy",
                         "default-src 'none'; style-src 'unsafe-inline'; form-action 'self'; base-uri 'none'")
        self.send_header("X-Content-Type-Options", "nosniff")
        self.send_header("Referrer-Policy", "no-referrer")
        self.end_headers()
        self.wfile.write(body)

    def do_POST(self):
        path = urlparse(self.path).path.rstrip("/")
        if path == "/sync-now":
            try:
                SYNC_REQUEST_FILE.write_text("", encoding="utf-8")
                SYNC_REQUEST_FILE.chmod(0o600)
                debug_log("manual sync requested from Web UI")
                location = "./?sync-requested=1"
            except OSError as error:
                debug_log(f"manual sync request failed: {error}")
                location = "./?sync-request-error=1"
            self.send_response(HTTPStatus.SEE_OTHER)
            self.send_header("Location", location)
            self.end_headers()
            return
        if path == "/clear-sync-log":
            try:
                SYNC_DEBUG_LOG.write_text("", encoding="utf-8")
                SYNC_DEBUG_LOG.chmod(0o600)
                debug_log("sync debug log cleared from Web UI")
            except OSError as error:
                self.send_response(HTTPStatus.SEE_OTHER)
                self.send_header("Location", "./?sync-log-clear-error=1")
                self.end_headers()
                return
            self.send_response(HTTPStatus.SEE_OTHER)
            self.send_header("Location", "./?sync-log-cleared=1")
            self.end_headers()
            return
        if path == "/clear-cache":
            debug_log("local Git cache clear requested")
            lock_fd = acquire_sync_lock()
            if lock_fd is None:
                debug_log("local Git cache clear aborted: a sync run holds the lock")
                self.send_response(HTTPStatus.SEE_OTHER)
                self.send_header("Location", "./?cache-clear-busy=1")
                self.end_headers()
                return
            try:
                if (GIT_METADATA_DIR / "HEAD").is_file():
                    try:
                        completed = subprocess.run(
                            ["git", f"--git-dir={GIT_METADATA_DIR}", "gc", "--prune=now"],
                            text=True,
                            stdout=subprocess.PIPE,
                            stderr=subprocess.STDOUT,
                            timeout=60,
                            check=False,
                        )
                        debug_log(f"local Git garbage collection exit={completed.returncode}")
                        for line in completed.stdout.splitlines():
                            debug_log(f"git gc output: {line}")
                    except (OSError, subprocess.TimeoutExpired) as error:
                        debug_log(f"local Git garbage collection failed: {error}")

                import shutil
                removed_paths = []
                for cache_path in (
                    GIT_RUNTIME_DIR,
                    Path("/data/git"),
                    Path("/data/index"),
                    Path("/data/snapshots"),
                ):
                    try:
                        if cache_path.is_dir():
                            shutil.rmtree(cache_path)
                        else:
                            cache_path.unlink()
                        removed_paths.append(str(cache_path))
                    except FileNotFoundError:
                        pass
                debug_log("local Git cache cleanup removed: " + (", ".join(removed_paths) or "nothing"))
            finally:
                release_sync_lock(lock_fd)
            self.send_response(HTTPStatus.SEE_OTHER)
            self.send_header("Location", "./?cache-cleared=1")
            self.end_headers()
            return
        self.send_error(HTTPStatus.NOT_FOUND)

    def log_message(self, _format, *_args):
        pass


if __name__ == "__main__":
    ThreadingHTTPServer(("0.0.0.0", 8099), Handler).serve_forever()
