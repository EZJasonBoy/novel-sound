#!/usr/bin/env bash
# Run after flutter build linux. Requires Xvfb, xauth, xdotool and dbus-run-session.
set -eu
binary=${1:-build/linux/x64/release/bundle/fqapp}
test -x "$binary" || { echo "Missing Linux executable: $binary" >&2; exit 1; }
export HOME
HOME=$(mktemp -d /tmp/desk1103-XXXXXXXX)
trap 'rm -rf "$HOME"' EXIT
export XDG_DATA_HOME="$HOME/data" XDG_CONFIG_HOME="$HOME/config"
export XDG_CACHE_HOME="$HOME/cache" XDG_RUNTIME_DIR="$HOME/runtime"
mkdir -m 700 "$XDG_RUNTIME_DIR" "$XDG_CONFIG_HOME" "$HOME/Documents"
echo 'XDG_DOCUMENTS_DIR="$HOME/Documents"' > "$XDG_CONFIG_HOME/user-dirs.dirs"
unset WAYLAND_DISPLAY DBUS_SESSION_BUS_ADDRESS GNOME_KEYRING_CONTROL FLUTTER_LINUX_RENDERER
export GDK_BACKEND=x11 LIBGL_ALWAYS_SOFTWARE=1
for renderer in default software; do
  if [[ $renderer == software ]]; then export FLUTTER_LINUX_RENDERER=software; fi
  echo "Launching $renderer renderer"
  xvfb-run -a -s '-screen 0 1440x1000x24' dbus-run-session -- bash -eu -s -- "$binary" <<'DRIVER'
ulimit -c 0
"$1" &
pid=$!
trap 'kill "$pid" 2>/dev/null || true; wait "$pid" 2>/dev/null || true' EXIT
# The Linux runner shows the toplevel from its first-frame callback.
for ((n=0; n<300; n++)); do
  kill -0 "$pid" || exit 1
  if xdotool search --onlyvisible --pid "$pid" >/dev/null; then
    sleep 1
    kill -0 "$pid"
    exit 0
  fi
  sleep .1
done
echo "No visible app window within 30 seconds" >&2
exit 1
DRIVER
done
