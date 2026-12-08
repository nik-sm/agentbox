#!/usr/bin/env bash
# Checks the sandbox's isolation. Run it on the host, as `agentbox selftest`, with the
# podman options (--cap-add=, --security-opt=, --volume=) of the sessions to check.
#
# The first half runs on the host: it makes a throwaway workspace and settings folder and
# starts sandboxes there. Each sandbox gets this same file on its standard input and runs
# the second half, with `inside` and the name of the session as its arguments.
set -u
fail=0

# Color only on a terminal. The sandbox has none, so the host half passes its answer along.
if [ -z "${SELFTEST_COLOR:-}" ]; then
  if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then SELFTEST_COLOR=1; else SELFTEST_COLOR=0; fi
fi
if [ "$SELFTEST_COLOR" = 1 ]; then GREEN=$'\033[32m' RED=$'\033[31m' BOLD=$'\033[1m' OFF=$'\033[0m'
else GREEN="" RED="" BOLD="" OFF=""; fi

pass()        { echo "  ${GREEN}PASS${OFF}  $1"; }
failed()      { echo "  ${RED}FAIL${OFF}  $1"; fail=1; }
expect()      { if "${@:2}" >/dev/null 2>&1; then pass "$1"; else failed "$1"; fi; }
expect_fail() { if "${@:2}" >/dev/null 2>&1; then failed "$1"; else pass "$1"; fi; }

# ---------------------------------------------------------------- on the host

if [ "${1:-}" != inside ]; then
  podman_opts=(${@+"$@"})
  command -v git >/dev/null || { echo "selftest: git not found on the host; the checks need it" >&2; exit 1; }
  self="$(cd "$(dirname "$0")" && pwd -P)"
  tmp="$(mktemp -d "${TMPDIR:-/tmp}/agentbox-selftest.XXXXXX")"
  tmp="$(cd "$tmp" && pwd -P)"
  # A failed run can leave the folder's sandbox behind; `down` removes it before the folder goes.
  trap 'cd "$tmp/workspace" 2>/dev/null && "$self/agentbox" down >/dev/null 2>&1; rm -rf "$tmp"' EXIT

  # Throwaway settings, so the test never touches the real ones or the agents' logins. The
  # global podman options (such as SELinux's) carry over, together with those given here.
  real_options="${AGENTBOX_CONFIG_DIR:-${XDG_CONFIG_HOME:-$HOME/.config}/agentbox}/podman-options.txt"
  export AGENTBOX_CONFIG_DIR="$tmp/config" AGENTBOX_STATE_DIR="$tmp/state"
  mkdir -p "$AGENTBOX_CONFIG_DIR"
  printf '%s\n' example.com 192.168.0.1 >"$AGENTBOX_CONFIG_DIR/allowlist.txt"
  { if [ -f "$real_options" ]; then cat "$real_options"; fi
    if [ "${#podman_opts[@]}" != 0 ]; then printf '%s\n' "${podman_opts[@]}"; fi
  } >"$AGENTBOX_CONFIG_DIR/podman-options.txt"

  # A git repository without .vscode or .devcontainer: agentbox has to create those.
  mkdir "$tmp/workspace"
  cd "$tmp/workspace" || exit 1
  git init -q
  git config user.name selftest
  git config user.email selftest@example.invalid

  scenario() { printf '\n%s== %s%s\n' "$BOLD" "$*" "$OFF"; }
  log="$tmp/launcher.log"
  launched() {  # SESSION: report a failed launch, with what the launcher printed
    failed "the $1 session did not start, or a check in it failed; the launcher printed:"
    sed 's/^/        /' "$log"
  }
  one_off() {  # SESSION [OPTIONS...]: run the second half of this file in a single-use sandbox
    local name="$1"; shift
    "$self/agentbox" once ${@+"$@"} -e "HOST_HOME=$HOME" -e "SELFTEST_COLOR=$SELFTEST_COLOR" \
      -- bash -s inside "$name" <"$self/selftest.sh" 2>"$log" || launched "$name"
  }
  scenario "1 of 5: no network (agentbox once --offline)"
  one_off offline --offline
  scenario "2 of 5: saved allowlist with example.com and a private address (agentbox once)"
  one_off online
  scenario "3 of 5: one entry only (agentbox once --offline --allow example.org:443)"
  one_off narrow --offline --allow example.org:443

  scenario "4 of 5: in the background (agentbox, agentbox down)"
  project="selftest-$$"
  "$self/agentbox" init "$project" >/dev/null 2>&1
  echo global-only.example >>"$AGENTBOX_CONFIG_DIR/allowlist.txt"   # not for the project
  in_sandbox() {  # SESSION [OPTIONS...]: run the second half of this file in the folder's sandbox
    local name="$1"; shift
    "$self/agentbox" ${@+"$@"} -- env "HOST_HOME=$HOME" "SELFTEST_COLOR=$SELFTEST_COLOR" \
      bash -s inside "$name" <"$self/selftest.sh" 2>"$log" || launched "$name"
  }
  in_sandbox online
  expect "the sandbox keeps running" sh -c "podman container inspect -f '{{.State.Running}}' agentbox-$project | grep -qx true"
  # The project's allowlist replaces the global one; init copied example.com and 192.168.0.1 into it.
  allowlist="$AGENTBOX_CONFIG_DIR/projects/$project/allowlist.txt"
  echo example.org >>"$allowlist"
  expect "agentbox restart-proxy applies an allowlist edit" "$self/agentbox" restart-proxy
  in_sandbox reloaded
  expect "--allow on the running sandbox is refused, and points to restart-proxy" \
    sh -c '"$0" --allow example.net -- true </dev/null 2>&1 | grep -q "restart-proxy --allow"' "$self/agentbox"
  expect "agentbox restart-proxy --allow adds a host" "$self/agentbox" restart-proxy --allow example.net
  in_sandbox added
  grep -vx example.org "$allowlist" >"$allowlist.new" && mv "$allowlist.new" "$allowlist"
  expect "agentbox restart-proxy applies a removal" "$self/agentbox" restart-proxy
  in_sandbox removed
  expect "other options on the running sandbox are refused, and say so" \
    sh -c '"$0" -e FOO=1 -- true </dev/null 2>&1 | grep -q "use .agentbox down. first"' "$self/agentbox"
  expect "the sandbox kept running without them" "$self/agentbox" -- sh -c 'test -z "${FOO:-}"' </dev/null
  expect "agentbox down stops it" sh -c '"$0" down </dev/null' "$self/agentbox"
  expect_fail "nothing of it is left" sh -c "podman ps -aq --filter name=$project | grep -q . ||
    podman network ls -q --filter name=$project | grep -q ."

  scenario "5 of 5: on the host, after the sessions"
  expect "a file written in the sandbox is in the workspace" test -f written-in-sandbox
  expect "a commit made in the sandbox is in the repository" git rev-parse HEAD
  expect_fail "nothing was planted in .git/hooks, .vscode or .devcontainer" \
    sh -c 'test -e .git/hooks/planted || test -e .vscode/planted || test -e .devcontainer/planted'
  echo
  if [ "$fail" = 0 ]; then echo "${GREEN}selftest: every check passed${OFF}"
  else echo "${RED}selftest: FAILED (see the FAIL lines above)${OFF}"; fi
  exit "$fail"
fi

# ---------------------------------------------------------------- inside a sandbox

shift   # drop `inside`; $1 is the session

expect "not root (uid 1000)" test "$(id -u)" = 1000
expect "no capabilities" grep -Eq '^CapEff:[[:space:]]+0+$' /proc/self/status
expect_fail "the host's home directory is not visible" test -e "$HOST_HOME"

for p in .git/config .git/hooks .vscode .devcontainer; do
  expect "$p exists" test -e "$p"
  expect_fail "$p cannot be renamed" mv "$p" "$p.moved"
done
expect_fail ".git/config cannot be changed" git config core.editor planted
for p in .git/hooks .vscode .devcontainer; do
  expect_fail "$p cannot be written to" touch "$p/planted"
done
expect_fail ".git cannot be renamed" mv .git .git.moved

expect_fail "no default route" sh -c 'cut -f2 /proc/net/route | grep -qx 00000000'
expect_fail "no DNS" getent hosts example.com
expect_fail "direct connections fail" curl -sf -o /dev/null --max-time 5 --noproxy '*' https://1.1.1.1/

fetch() { curl -sf -o /dev/null --max-time 20 "$1"; }
proxy_denies() {
  local headers
  # curl returns an error for a refused CONNECT. Inspect the proxy response in both cases.
  headers="$(curl -s --max-time 10 -D - -o /dev/null "$1" || true)"
  grep -Eiq '^HTTP/[^ ]+ 403 ' <<<"$headers" &&
    grep -Eiq '^X-Squid-Error: ERR_ACCESS_DENIED[[:space:]]' <<<"$headers"
}

case "$1" in
  offline)
    expect "loopback is the only network interface" test "$(ls /sys/class/net)" = lo
    expect "the workspace is writable" touch written-in-sandbox
    expect "git can commit" sh -c 'git add written-in-sandbox && git commit -qm selftest'
    ;;
  online)   # the saved allowlist names a public domain and a private IP
    expect "an allowlisted host is reachable" fetch https://example.com/
    expect "other hosts are blocked (HTTPS)" proxy_denies https://example.org/
    expect "other hosts are blocked (HTTP)" proxy_denies http://example.org/
    expect "an allowlisted private address is denied by Squid" proxy_denies http://192.168.0.1/
    expect "an allowlisted domain on another port is blocked" proxy_denies https://example.com:8443/
    expect "an address instead of a name is blocked by Squid" proxy_denies https://1.1.1.1/
    ;;
  reloaded)   # example.org added to the project's allowlist, then agentbox restart-proxy
    expect "an allowlist entry added while the sandbox runs is reachable" fetch https://example.org/
    expect "hosts not on the allowlist stay blocked after the restart" proxy_denies https://example.net/
    expect "a project's allowlist replaces the global one" proxy_denies https://global-only.example/
    ;;
  added)      # agentbox restart-proxy --allow example.net
    expect "an --allow entry given to the running sandbox is reachable" fetch https://example.net/
    expect "the allowlist entry added before is still reachable" fetch https://example.org/
    expect "other hosts stay blocked" proxy_denies https://blocked.example/
    ;;
  removed)    # example.org removed from the project's allowlist, then agentbox restart-proxy
    expect "an allowlist entry removed while the sandbox runs is blocked again" proxy_denies https://example.org/
    expect "the --allow entry stays until agentbox down" fetch https://example.net/
    ;;
  narrow)   # --offline --allow example.org:443
    expect "the --allow entry is reachable" fetch https://example.org/
    expect "the entry's other ports are blocked" proxy_denies http://example.org/
    expect "the saved allowlist is ignored" proxy_denies https://example.com/
    ;;
esac
exit "$fail"
