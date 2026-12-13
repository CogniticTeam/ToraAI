#!/bin/sh
# Run rotate-binding.mjs on the API server over SSH. Nothing about the server is built in:
# set the variables below (e.g. in a git-ignored env file you source) or pass them inline.
#
#   ROTATE_SSH_TARGET      ssh destination, e.g. an alias from ~/.ssh/config        (required)
#   ROTATE_BINDINGS_FILE   bindings.json path on the server                          (required)
#   ROTATE_RESTART_CMD     restart command on the server                             (required)
#   ROTATE_HEALTH_URL      health URL reachable from the server, or ROTATE_HEALTH_CMD (one required)
#   ROTATE_EXPECT_EDITION  optional edition the health JSON must report
#   ROTATE_REMOTE_NODE     node binary on the server (default: node)
#   ROTATE_REMOTE_PREFIX   optional prefix such as "sudo -n" (must not ask for a password)
#   ROTATE_SSH_OPTS        optional extra ssh/scp options
#
# Usage: rotate-binding.sh VARIABLE_NAME [--dry-run] [--allow-new]
# The new value is typed at a hidden prompt, or piped:  printf %s "$VALUE" | rotate-binding.sh NAME
set -eu
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
: "${ROTATE_SSH_TARGET:?set ROTATE_SSH_TARGET}" "${ROTATE_BINDINGS_FILE:?set ROTATE_BINDINGS_FILE}" "${ROTATE_RESTART_CMD:?set ROTATE_RESTART_CMD}"
if [ -z "${ROTATE_HEALTH_URL:-}" ] && [ -z "${ROTATE_HEALTH_CMD:-}" ]; then echo "set ROTATE_HEALTH_URL or ROTATE_HEALTH_CMD" >&2; exit 2; fi
[ $# -ge 1 ] || { sed -n '2,17p' "$0" | sed 's/^# \{0,1\}//' >&2; exit 2; }
for arg in "$@"; do case "$arg" in
  --dry-run|--allow-new) ;;
  -*) echo "unsupported option: $arg" >&2; exit 2 ;;
esac; done

# Quote one argument for the remote shell.
q() { printf "'%s'" "$(printf %s "$1" | sed "s/'/'\\\\''/g")"; }
ssh_opts=${ROTATE_SSH_OPTS:-}
# -n: these helper calls must not swallow a value piped to this script.
remote_dir=$(ssh -n $ssh_opts -- "$ROTATE_SSH_TARGET" 'umask 077 && mktemp -d "${TMPDIR:-/tmp}/rotate-binding.XXXXXX"')
case "$remote_dir" in /*) ;; *) echo "could not create a temporary directory on the server" >&2; exit 1 ;; esac
cleanup() { ssh -n $ssh_opts -- "$ROTATE_SSH_TARGET" "rm -rf $(q "$remote_dir")" >/dev/null 2>&1 || true; }
trap cleanup EXIT INT TERM
scp -q $ssh_opts -- "$here/rotate-binding.mjs" "$ROTATE_SSH_TARGET:$remote_dir/rotate-binding.mjs"

cmd="${ROTATE_REMOTE_PREFIX:-} $(q "${ROTATE_REMOTE_NODE:-node}") $(q "$remote_dir/rotate-binding.mjs")"
for arg in "$@"; do cmd="$cmd $(q "$arg")"; done
cmd="$cmd --bindings $(q "$ROTATE_BINDINGS_FILE") --restart-cmd $(q "$ROTATE_RESTART_CMD")"
[ -n "${ROTATE_HEALTH_URL:-}" ] && cmd="$cmd --health-url $(q "$ROTATE_HEALTH_URL")"
[ -n "${ROTATE_HEALTH_CMD:-}" ] && cmd="$cmd --health-cmd $(q "$ROTATE_HEALTH_CMD")"
[ -n "${ROTATE_EXPECT_EDITION:-}" ] && cmd="$cmd --expect-edition $(q "$ROTATE_EXPECT_EDITION")"

# A terminal gets a hidden prompt on the server (-t); piped input is streamed over the SSH channel.
# Either way the value never appears in an argument, a log or shell history.
if [ -t 0 ]; then ssh -t $ssh_opts -- "$ROTATE_SSH_TARGET" "$cmd"; else ssh -T $ssh_opts -- "$ROTATE_SSH_TARGET" "$cmd"; fi
