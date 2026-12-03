# ~/.config/shell/mihomo.sh — mihomo 控制面管理（节点测速、切换与日志）
# 依赖 mihomo external-controller（默认 http://127.0.0.1:9090）与 python3。

MIHOMO_API="${MIHOMO_API:-http://127.0.0.1:9090}"
MIHOMO_GROUP="${MIHOMO_GROUP:-🔰 选择节点}"
MIHOMO_SECRET="${MIHOMO_SECRET:-}"
MIHOMO_GITHUB_URL="${MIHOMO_GITHUB_URL:-https://github.com/robots.txt}"
MIHOMO_TEST_TIMEOUT="${MIHOMO_TEST_TIMEOUT:-5000}"
MIHOMO_VERIFY_TIMEOUT="${MIHOMO_VERIFY_TIMEOUT:-8}"

_mihomo_py() {
    MIHOMO_API="$MIHOMO_API" \
    MIHOMO_GROUP="$MIHOMO_GROUP" \
    MIHOMO_SECRET="$MIHOMO_SECRET" \
    MIHOMO_GITHUB_URL="$MIHOMO_GITHUB_URL" \
    MIHOMO_TEST_TIMEOUT="$MIHOMO_TEST_TIMEOUT" \
    MIHOMO_VERIFY_TIMEOUT="$MIHOMO_VERIFY_TIMEOUT" \
    MIHOMO_PROXY_PORT="${PROXY_PORT:-7892}" \
    python3 - "$@" <<'PYEOF'
import json
import os
import subprocess
import sys
import urllib.error
import urllib.parse
import urllib.request

API = os.environ["MIHOMO_API"].rstrip("/")
GROUP = os.environ["MIHOMO_GROUP"]
SECRET = os.environ.get("MIHOMO_SECRET", "")
GITHUB_URL = os.environ["MIHOMO_GITHUB_URL"]
TIMEOUT_MS = int(os.environ["MIHOMO_TEST_TIMEOUT"])
VERIFY_TIMEOUT = os.environ["MIHOMO_VERIFY_TIMEOUT"]
PROXY_PORT = os.environ["MIHOMO_PROXY_PORT"]

opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))


def api_request(path, method="GET", payload=None, timeout=10):
    headers = {}
    if SECRET:
        headers["Authorization"] = f"Bearer {SECRET}"
    data = None
    if payload is not None:
        headers["Content-Type"] = "application/json"
        data = json.dumps(payload).encode("utf-8")
    req = urllib.request.Request(f"{API}{path}", data=data, method=method, headers=headers)
    with opener.open(req, timeout=timeout) as resp:
        raw = resp.read().decode("utf-8")
        return json.loads(raw) if raw else {}


def get_group():
    proxies = api_request("/proxies").get("proxies", {})
    if GROUP not in proxies:
        raise RuntimeError(f"proxy group not found: {GROUP}")
    return proxies, proxies[GROUP]


def switch_node(name):
    encoded = urllib.parse.quote(GROUP, safe="")
    api_request(f"/proxies/{encoded}", method="PUT", payload={"name": name})


def group_delay(url):
    encoded_group = urllib.parse.quote(GROUP, safe="")
    encoded_url = urllib.parse.quote(url, safe="")
    timeout_sec = max(10, TIMEOUT_MS // 1000 + 5)
    return api_request(
        f"/group/{encoded_group}/delay?timeout={TIMEOUT_MS}&url={encoded_url}",
        timeout=timeout_sec,
    )


def verify_github_via_proxy():
    env = os.environ.copy()
    env.pop("ALL_PROXY", None)
    env.pop("all_proxy", None)
    cmd = [
        "curl", "-o", "/dev/null", "-sS", "-w", "%{time_total}",
        "-x", f"http://127.0.0.1:{PROXY_PORT}",
        "--connect-timeout", VERIFY_TIMEOUT,
        "--max-time", VERIFY_TIMEOUT,
        GITHUB_URL,
    ]
    proc = subprocess.run(cmd, env=env, capture_output=True, text=True)
    if proc.returncode == 0 and proc.stdout.strip():
        return int(float(proc.stdout.strip()) * 1000)
    return None


cmd = sys.argv[1] if len(sys.argv) > 1 else "status"
arg = sys.argv[2] if len(sys.argv) > 2 else ""

try:
    if cmd == "status":
        ver = api_request("/version").get("version", "unknown")
        _, grp = get_group()
        print(f"mihomo API: {API} (version {ver})")
        print(f"group: {GROUP}")
        print(f"current: {grp.get('now', '<unset>')}")

    elif cmd in ("list", "ls"):
        proxies, grp = get_group()
        now = grp.get("now", "")
        for name in grp.get("all", []):
            mark = "*" if name == now else " "
            history = proxies.get(name, {}).get("history") or []
            delay = f"{history[-1]['delay']} ms" if history and history[-1].get("delay") else "-"
            print(f" {mark} {name} ({delay})")

    elif cmd == "test":
        test_url = arg or GITHUB_URL
        delays = group_delay(test_url)
        if not delays:
            print(f"no available nodes for {test_url}")
            sys.exit(1)
        print(f"available nodes for {test_url} ({len(delays)}):")
        for name, ms in sorted(delays.items(), key=lambda x: x[1]):
            print(f"  {ms:>4} ms  {name}")

    elif cmd == "use":
        if not arg:
            print("usage: mihomo use <keyword>", file=sys.stderr)
            sys.exit(1)
        _, grp = get_group()
        nodes = grp.get("all", [])
        if arg in nodes:
            matches = [arg]
        else:
            q = arg.lower()
            matches = [n for n in nodes if q in n.lower()]
        if not matches:
            print(f"no node matching '{arg}' in {GROUP}", file=sys.stderr)
            sys.exit(1)
        if len(matches) > 1:
            print(f"multiple nodes match '{arg}':", file=sys.stderr)
            for m in matches:
                print(f"  {m}", file=sys.stderr)
            sys.exit(1)
        switch_node(matches[0])
        print(f"switched {GROUP} -> {matches[0]}")

    elif cmd == "auto":
        _, grp = get_group()
        prev = grp.get("now", "")
        delays = group_delay(GITHUB_URL)
        candidates = [(n, ms) for n, ms in sorted(delays.items(), key=lambda x: x[1]) if n not in ("DIRECT", "REJECT")]
        if arg:
            q = arg.lower()
            candidates = [(n, ms) for n, ms in candidates if q in n.lower()]
        if not candidates:
            print(f"no available nodes for GitHub" + (f" matching '{arg}'" if arg else ""), file=sys.stderr)
            sys.exit(1)

        for name, ms in candidates[:5]:
            switch_node(name)
            real_ms = verify_github_via_proxy()
            if real_ms is not None:
                print(f"switched {GROUP} -> {name} (api {ms} ms, curl {real_ms} ms)")
                sys.exit(0)
            print(f"skip {name} (api {ms} ms, curl verify timeout)", file=sys.stderr)

        if prev:
            switch_node(prev)
        print("all top candidates failed curl verification", file=sys.stderr)
        sys.exit(1)

    else:
        print(f"unknown subcommand: {cmd}", file=sys.stderr)
        sys.exit(1)

except urllib.error.URLError as e:
    print(f"mihomo API unreachable ({API}): {e.reason}", file=sys.stderr)
    sys.exit(1)
except Exception as e:
    print(f"mihomo error: {e}", file=sys.stderr)
    sys.exit(1)
PYEOF
}

mihomo() {
    local action="${1:-status}"
    case "$action" in
        -*)
            command mihomo "$@"
            ;;
        status)
            if command -v systemctl >/dev/null 2>&1; then
                local svc
                svc=$(systemctl --user is-active mihomo 2>/dev/null || echo "inactive")
                echo "service: $svc"
            fi
            _mihomo_py status
            ;;
        list|ls|test|use|auto)
            shift 2>/dev/null || true
            _mihomo_py "$action" "${1:-}"
            ;;
        logs)
            if command -v journalctl >/dev/null 2>&1; then
                journalctl --user -u mihomo -n "${2:-20}" --no-pager
            else
                echo "journalctl not available" >&2
                return 1
            fi
            ;;
        *)
            echo "usage: mihomo {status|list|test [url]|use <keyword>|auto [keyword]|logs [n]}" >&2
            return 1
            ;;
    esac
}
