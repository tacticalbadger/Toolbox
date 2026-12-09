#!/usr/bin/env bash
# Relaunches build/Toolbox.app against the fixture, with the Touch ID step
# skipped for the run and a separate Keychain item for the vault key:
#   tools/e2e/launch.sh [--fixture dir] [app args…]
#   tools/e2e/launch.sh --connect echo --connect echo-1p
# App args: --connect <id>, --files <id>, --local-terminal (repeatable,
# each session a tab of the pane in focus), --demo-type <text>
# [--demo-type-after <secs>],
# --demo-drop <tab number|connection id> <pane> <left|right|top|bottom|center|strip>,
# --demo-drag-out <n>, --demo-select-tab <n>
# [--demo-select-tab-stay], --demo-next-tab, --demo-control-tab,
# --demo-close-tab <n>, --demo-new-workspace, --demo-move-tab <n>,
# --demo-search <text> [--demo-search-open],
# --demo-key <letter>, --demo-filter-paste <id>, --demo-pointer,
# --demo-rdp-keys, --demo-reconnect <secs>, --demo-files-open <name>,
# --demo-detach-tab <n>, --demo-terminal-from <n>, --demo-toggle-sidebar <n>,
# --demo-rejoin-tabs <n>, --demo-menus, --expand-all,
# --demo-close, --demo-split, --demo-window-size <w> <h>,
# --edit-connection <id|new>,
# --edit-provider <id|new>, --edit-credential <id|new>,
# --demo-secrets <connection|credential|provider>,
# --demo-provider-rename <id> <name>,
# --demo-folder-rename <path> <new path>,
# --set-folder-credential <path>, --unlock-vault,
# --snapshot <dir> [--snapshot-after <secs>], --assume-keyboard,
# -demoCredentialSearch <text>, -demoShowSecrets YES, -demoHideSecrets YES.
# This quits any Toolbox that is running. To leave one alone, start a second
# instance by hand: open -n build/Toolbox.app --env … --args … (see below).
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
DIR="$ROOT/build/e2e"
if [[ "${1:-}" == "--fixture" ]]; then DIR="$2"; shift 2; fi
[[ -f "$DIR/store.json" ]] || { echo "no fixture at $DIR; run tools/e2e/make-fixture.sh first" >&2; exit 1; }
[[ -d "$ROOT/build/Toolbox.app" ]] || { echo "no app bundle; run make app first" >&2; exit 1; }

pkill -x Toolbox 2>/dev/null || true
sleep 1
open -n "$ROOT/build/Toolbox.app" \
  --env TOOLBOX_STORE_PATH="$DIR/store.json" \
  --env TOOLBOX_KNOWN_HOSTS="$DIR/known_hosts" \
  --env TOOLBOX_VAULT_PATH="$DIR/vault.json" \
  --env TOOLBOX_KEYCHAIN_SERVICE=com.dobbs.Toolbox.vault-key.e2e \
  --args "$@" -vaultRequiresAuth NO
echo "launched with: $*"
