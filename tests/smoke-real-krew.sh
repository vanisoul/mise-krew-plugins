#!/usr/bin/env bash
# Smoke test against the real `kubectl-krew` and the network: installs
# resource-capacity from Krew's default index into an empty, throwaway
# KREW_ROOT, with a throwaway HOME and mise home. Never touches ~/.krew.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PLUGIN="${SMOKE_KREW_PLUGIN:-resource-capacity}"

command -v kubectl-krew >/dev/null || { echo "kubectl-krew is not on PATH" >&2; exit 2; }
command -v git >/dev/null || { echo "git is not on PATH (Krew clones its index with it)" >&2; exit 2; }

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$TMP/proj" "$TMP/cfg" "$TMP/home"

export HOME="$TMP/home"
export MISE_DATA_DIR="$TMP/data" MISE_STATE_DIR="$TMP/state" MISE_CACHE_DIR="$TMP/cache"
export MISE_CONFIG_DIR="$TMP/cfg" MISE_GLOBAL_CONFIG_FILE="$TMP/cfg/config.toml"
export MISE_SYSTEM_CONFIG_DIR="$TMP/system" MISE_ENV_CACHE=0
export MISE_TRUSTED_CONFIG_PATHS="$TMP/proj" MISE_YES=1
unset MISE_SAFE MISE_DISABLE_BACKENDS MISE_ENV
export KREW_ROOT="$TMP/krew" KREW_NO_UPGRADE_CHECK=1

PASS=0
FAIL=0
ok() { PASS=$((PASS + 1)); printf 'ok   %s\n' "$1"; }
fail() { FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$1"; sed 's/^/     | /' "$TMP/out"; }
check() {
  local name="$1"
  shift
  if "$@"; then ok "$name"; else fail "$name"; fi
}
run() { "$@" >"$TMP/out" 2>&1; }
out_has() { grep -qE -- "$1" "$TMP/out"; }
receipt="$KREW_ROOT/receipts/$PLUGIN.yaml"

kubectl-krew version 2>/dev/null | grep -E 'GitTag|DetectedPlatform' || true
# `kubectl-krew version` would create KREW_ROOT, so it ran before this point
# only to print the version: start from an empty root.
rm -rf "$KREW_ROOT"

# Run every mise command from the throwaway project: mise also reads
# DIR/.config/mise/config.toml in each parent of the working directory,
# so running from the checkout would pick up and track the user's config.
cd "$TMP/proj"
mise plugins link krew "$ROOT" >/dev/null 2>&1
printf '[bootstrap.packages]\n"krew:%s" = "latest"\n' "$PLUGIN" >mise.toml

check "status on an empty root succeeds" run mise bootstrap packages status
check "status reports missing" out_has "$PLUGIN +missing"
check "status does not create KREW_ROOT" test ! -e "$KREW_ROOT"

check "apply --dry-run succeeds" run mise bootstrap packages apply --dry-run
check "apply --dry-run previews the install" out_has "would install $PLUGIN"
check "apply --dry-run does not create KREW_ROOT" test ! -e "$KREW_ROOT"

check "apply installs with real Krew" run mise bootstrap packages apply
check "receipt is written" test -f "$receipt"
check "receipt records the default index" grep -qE '^    name: default$' "$receipt"
check "plugin binary is linked" bash -c "ls '$KREW_ROOT/bin/' | grep -q '^kubectl-'"
check "Krew lists the plugin" bash -c "kubectl-krew list 2>/dev/null | grep -qx '$PLUGIN'"

check "status reports installed with a version" run mise bootstrap packages status
check "status shows the receipt version" out_has "$PLUGIN +v[0-9][^ ]* +installed"

before="$(cat "$receipt")"
check "second apply succeeds" run mise bootstrap packages apply
check "second apply changes nothing" test "$(cat "$receipt")" = "$before"

check "upgrade succeeds on a current plugin" run mise bootstrap packages upgrade
check "upgrade skips the current plugin" out_has "skipping $PLUGIN: .* is current"
check "upgrade --dry-run succeeds" run mise bootstrap packages upgrade --dry-run

: >mise.toml
check "prune --dry-run succeeds" run mise bootstrap packages prune --manager krew --dry-run
check "prune --dry-run keeps the plugin" test -f "$receipt"
check "prune succeeds" run mise bootstrap packages prune --manager krew
check "prune removes the plugin it installed" test ! -e "$receipt"

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
