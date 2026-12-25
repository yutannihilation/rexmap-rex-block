#!/bin/sh
# Copies the map block into Rex's configuration folder, installs ml2drender, and declares the plugin in init.lua.
# You can run it again after you change a file.
set -eu
src=$(cd "$(dirname "$0")" && pwd -P)
config="${XDG_CONFIG_HOME:-$HOME/.config}/rex"
dest="$config/rexmap"

command -v node >/dev/null 2>&1 || { echo "node is not in PATH. Install a Node.js that ml2drender supports first (see README.md)." >&2; exit 1; }
command -v bun >/dev/null 2>&1 || { echo "bun is not in PATH. It installs ml2drender in the versions of bun.lock. Install bun first." >&2; exit 1; }
command -v curl >/dev/null 2>&1 || echo "curl is not in PATH: the block will work, but each picture will start node again." >&2

mkdir -p "$dest"
cp "$src/rexmap/viewer.lua" "$src/rexmap/mapd.mjs" "$src/rexmap/package.json" "$src/rexmap/bun.lock" "$dest/"
# The versions that bun.lock names, and no install scripts.
(cd "$dest" && bun install --frozen-lockfile --production --ignore-scripts)

# node runs ml2drender, and bun does not look at the Node.js that ml2drender asks for: check it here,
# before the plugin is declared.
(cd "$dest" && NODE_VERSION=$(node -p process.versions.node) bun -e '
const range = require("./node_modules/@ml2drender/node/package.json").engines?.node;
if (range && !Bun.semver.satisfies(process.env.NODE_VERSION, range)) {
  console.error(`node ${process.env.NODE_VERSION} is not a Node.js that ml2drender supports (${range}). Install one and run this again.`);
  process.exit(1);
}')

# A warm server keeps the mapd.mjs it started with. Ask it to stop: the next picture starts the new one.
sock="${XDG_CACHE_HOME:-$HOME/.cache}/rexmap/mapd.sock"
if [ -S "$sock" ] && command -v curl >/dev/null 2>&1; then
  curl -s --max-time 2 --unix-socket "$sock" http://localhost/stop >/dev/null 2>&1 || true
fi

init="$config/init.lua"
touch "$init"
# A line that is commented out does not count.
if ! grep -v "^[[:space:]]*--" "$init" | grep -Eq "rex\.plugin.*rexmap\.viewer"; then
  [ -z "$(tail -c 1 "$init")" ] || echo >> "$init"
  echo 'rex.plugin { name = "rexmap", module = "rexmap.viewer" }' >> "$init"
  echo "added the plugin to $init"
fi

if command -v rex >/dev/null 2>&1; then
  # On two lines: under "set -e", a check that fails in "check && reload" would not stop the script.
  rex config check
  rex config reload
  echo "Open a map with: rex block new mierune.map.viewer"
else
  echo "rex is not in PATH. Run in a Rex terminal: rex config check && rex config reload"
fi
