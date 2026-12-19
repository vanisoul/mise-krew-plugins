#!/usr/bin/env bash
# Isolated end-to-end tests: a throwaway mise home, HOME and Krew root, and
# a fake `kubectl-krew` on PATH that works on Krew's real directory layout.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

mkdir -p "$TMP/bin" "$TMP/proj" "$TMP/cfg" "$TMP/home"
ln -s "$ROOT/tests/fake-kubectl-krew" "$TMP/bin/kubectl-krew"

export HOME="$TMP/home"
export MISE_DATA_DIR="$TMP/data" MISE_STATE_DIR="$TMP/state" MISE_CACHE_DIR="$TMP/cache"
export MISE_CONFIG_DIR="$TMP/cfg" MISE_GLOBAL_CONFIG_FILE="$TMP/cfg/config.toml"
export MISE_SYSTEM_CONFIG_DIR="$TMP/system" MISE_ENV_CACHE=0
export MISE_TRUSTED_CONFIG_PATHS="$TMP/proj" MISE_YES=1
unset MISE_SAFE MISE_DISABLE_BACKENDS MISE_ENV
export KREW_ROOT="$TMP/krew"
export FAKE_KREW_LOG="$TMP/krew.log" FAKE_KREW_ROOT_LOG="$TMP/krew-root.log"
export FAKE_KREW_REMOTE="$TMP/remote.json"
export PATH="$TMP/bin:$PATH"
unset FAKE_KREW_FAIL FAKE_KREW_FAIL_PLUGIN

PASS=0
FAIL=0

ok() { PASS=$((PASS + 1)); printf 'ok   %s\n' "$1"; }
fail() { FAIL=$((FAIL + 1)); printf 'FAIL %s\n' "$1"; }

check() {
  local name="$1"
  shift
  if "$@"; then ok "$name"; else fail "$name"; fi
}

check_fails() {
  local name="$1"
  shift
  if "$@" >"$TMP/out" 2>&1; then fail "$name"; else ok "$name"; fi
}

quiet() { "$@" >"$TMP/out" 2>&1; }
log_has() { grep -qxF -- "$1" "$FAKE_KREW_LOG"; }
log_lacks() { ! grep -qF -- "$1" "$FAKE_KREW_LOG"; }
log_empty() { ! test -s "$FAKE_KREW_LOG"; }
log_count() { grep -c -- "$1" "$FAKE_KREW_LOG" || true; }
out_has() { grep -qF -- "$1" "$TMP/out"; }
reset_log() { : >"$FAKE_KREW_LOG"; : >"$FAKE_KREW_ROOT_LOG"; }

# A listing and digest of every path under the Krew root, to prove that a
# command wrote nothing at all.
snapshot() {
  python3 - "$1" <<'PY'
import hashlib, os, sys
root = sys.argv[1]
for base, dirs, files in sorted(os.walk(root)):
    dirs.sort()
    print("d", os.path.relpath(base, root))
    for f in sorted(files):
        p = os.path.join(base, f)
        print("f", os.path.relpath(p, root), hashlib.sha256(open(p, "rb").read()).hexdigest())
PY
}
unchanged_since() { test "$(snapshot "$KREW_ROOT")" = "$1"; }

receipt_index() {
  sed -n '/^status:/,$s/^    name: //p' "$KREW_ROOT/receipts/$1.yaml"
}
receipt_version() {
  sed -n 's/^  version: "\{0,1\}\([^"]*\)"\{0,1\}$/\1/p' "$KREW_ROOT/receipts/$1.yaml" | head -n 1
}

remote() { printf '%s\n' "$1" >"$FAKE_KREW_REMOTE"; }

# A Krew root that already holds a plugin installed outside mise, and a
# custom index added with `kubectl krew index add`.
seed_root() {
  rm -rf "$KREW_ROOT"
  mkdir -p "$KREW_ROOT/index/default/plugins" "$KREW_ROOT/index/custom/plugins" "$KREW_ROOT/receipts"
  cat >"$KREW_ROOT/receipts/pre-existing.yaml" <<'YAML'
apiVersion: krew.googlecontainertools.github.com/v1alpha2
kind: Plugin
metadata:
  creationTimestamp: "2026-07-19T05:09:01Z"
  name: pre-existing
spec:
  description: |
    Installed by hand.
    version: v9.9.9
  platforms:
  - bin: kubectl-pre-existing
    selector:
      matchLabels:
        os: linux
    version: v8.8.8
  version: v0.3.0
status:
  source:
    name: default
YAML
}

remote '{"default": {"pre-existing": "v0.3.0", "alpha": "v1.0.0", "beta": "v2.0.0", "gamma": "v1.0.0"},
         "custom": {"tool": "v0.1.0", "other": "v1.0.0"}}'
seed_root

# Run every mise command from the throwaway project: mise also reads
# DIR/.config/mise/config.toml in each parent of the working directory,
# so running from the checkout would pick up and track the user's config.
cd "$TMP/proj"
mise plugins link krew "$ROOT" >/dev/null 2>&1

# Empty config: Krew is never run.
reset_log
mise bootstrap packages status >/dev/null 2>&1 || true
check "empty config never runs kubectl-krew" log_empty

cat >mise.toml <<'TOML'
[bootstrap.packages]
"krew:pre-existing" = "latest"
"krew:alpha" = "latest"
"krew:custom/tool" = "latest"
TOML

reset_log
before="$(snapshot "$KREW_ROOT")"
mise bootstrap packages status >"$TMP/out" 2>&1
check "status never runs kubectl-krew" log_empty
check "status writes nothing under KREW_ROOT" unchanged_since "$before"
check "status reports existing package with receipt version" grep -qE 'pre-existing +v0\.3\.0 +installed' "$TMP/out"
check "status reports missing default-index package" grep -qE 'alpha +missing' "$TMP/out"
check "status reports missing custom-index package" grep -qE 'custom/tool +missing' "$TMP/out"

reset_log
mise bootstrap packages apply --dry-run >"$TMP/out" 2>&1
check "apply --dry-run never runs kubectl-krew" log_empty
check "apply --dry-run writes nothing under KREW_ROOT" unchanged_since "$before"
check "apply --dry-run previews the installs" out_has "would install custom/tool"

reset_log
mise bootstrap packages apply >"$TMP/out" 2>&1
check "apply updates the indexes once" test "$(log_count '^update$')" = 1
check "apply installs default-index package by name" log_has "install --no-update-index -- alpha"
check "apply installs custom-index package as INDEX/NAME" log_has "install --no-update-index -- custom/tool"
check "apply skips already-installed package" log_lacks "pre-existing"
check "apply passes the same KREW_ROOT to Krew" test "$(sort -u "$FAKE_KREW_ROOT_LOG")" = "$KREW_ROOT"
check "receipt records the custom index" test "$(receipt_index tool)" = custom
check "receipt records the default index" test "$(receipt_index alpha)" = default

reset_log
before="$(snapshot "$KREW_ROOT")"
mise bootstrap packages apply >/dev/null 2>&1
check "second apply never runs kubectl-krew" log_empty
check "second apply writes nothing" unchanged_since "$before"
mise bootstrap packages status >"$TMP/out" 2>&1
check "status after apply reports custom-index version" grep -qE 'custom/tool +v0\.1\.0 +installed' "$TMP/out"

# Upgrade: only plugins whose index lists another version are upgraded.
remote '{"default": {"pre-existing": "v0.4.0", "alpha": "v1.1.0", "beta": "v2.0.0", "gamma": "v1.0.0"},
         "custom": {"tool": "v0.1.0", "other": "v1.0.0"}}'

reset_log
before="$(snapshot "$KREW_ROOT")"
mise bootstrap packages upgrade --dry-run >"$TMP/out" 2>&1
check "upgrade --dry-run never runs kubectl-krew" log_empty
check "upgrade --dry-run writes nothing" unchanged_since "$before"

reset_log
mise bootstrap packages upgrade krew:alpha >"$TMP/out" 2>&1
check "upgrade subset upgrades only that plugin" log_has "upgrade --no-update-index -- alpha"
check "upgrade subset leaves others alone" bash -c "! grep -qE 'tool|pre-existing' '$FAKE_KREW_LOG'"
check "upgrade records the new version" test "$(receipt_version alpha)" = v1.1.0

reset_log
mise bootstrap packages upgrade >"$TMP/out" 2>&1
check "upgrade updates the indexes once" test "$(log_count '^update$')" = 1
check "upgrade upgrades a plugin installed outside mise" log_has "upgrade --no-update-index -- pre-existing"
check "upgrade skips current plugins" bash -c "! grep -qE '^upgrade .*(alpha|tool)' '$FAKE_KREW_LOG'"
check "upgrade passes plugin name, not INDEX/NAME" log_lacks "upgrade --no-update-index -- custom/tool"
check "upgrade reports current plugins" out_has "skipping custom/tool: v0.1.0 is current"

# An index that lists an older version than the one installed: Krew
# refuses, which is not a failure.
remote '{"default": {"pre-existing": "v0.4.0", "alpha": "v1.0.5", "beta": "v2.0.0", "gamma": "v1.0.0"},
         "custom": {"tool": "v0.1.0", "other": "v1.0.0"}}'
reset_log
check "upgrade tolerates an index listing an older version" quiet mise bootstrap packages upgrade krew:alpha
check "older index version keeps the installed one" test "$(receipt_version alpha)" = v1.1.0

# A failing upgrade surfaces Krew's diagnostic.
remote '{"default": {"pre-existing": "v0.5.0", "alpha": "v1.2.0", "beta": "v2.0.0", "gamma": "v1.0.0"},
         "custom": {"tool": "v0.1.0", "other": "v1.0.0"}}'
export FAKE_KREW_FAIL_PLUGIN=alpha
reset_log
check_fails "failing upgrade exits non-zero" mise bootstrap packages upgrade
check "failing upgrade reports Krew's error" out_has "fake download failed for alpha"
check "failing upgrade still upgrades the rest" test "$(receipt_version pre-existing)" = v0.5.0
unset FAKE_KREW_FAIL_PLUGIN

# A pinned version is skipped by mise; Krew cannot install one.
printf '[bootstrap.packages]\n"krew:beta" = "2.0.0"\n' >mise.toml
reset_log
mise bootstrap packages apply >"$TMP/out" 2>&1 || true
check "pinned version never runs kubectl-krew" log_empty
check "pinned version is reported as skipped" grep -qi 'pinned' "$TMP/out"

# A batch with one failing install: the others still install, and the
# failure names the plugin and Krew's reason.
cat >mise.toml <<'TOML'
[bootstrap.packages]
"krew:beta" = "latest"
"krew:gamma" = "latest"
"krew:custom/other" = "latest"
TOML
export FAKE_KREW_FAIL_PLUGIN=gamma
reset_log
check_fails "failing install exits non-zero" mise bootstrap packages apply
check "failing install reports Krew's error" out_has "fake download failed for gamma"
check "failing install names the plugin" out_has "gamma:"
check "earlier package in a failing batch installs" test -f "$KREW_ROOT/receipts/beta.yaml"
check "later package in a failing batch installs" test -f "$KREW_ROOT/receipts/other.yaml"
check "failing package has no receipt" test ! -e "$KREW_ROOT/receipts/gamma.yaml"
unset FAKE_KREW_FAIL_PLUGIN

# An index update failure installs nothing and says why.
export FAKE_KREW_FAIL=update
reset_log
check_fails "failing index update exits non-zero" mise bootstrap packages apply
check "failing index update is diagnosed" out_has "kubectl krew update\` failed"
check "failing index update is attempted once" test "$(log_count '^update$')" = 1
check "failing index update installs nothing" log_lacks "install"
unset FAKE_KREW_FAIL

# A subset named on the command line touches only that package.
rm -f "$KREW_ROOT/receipts/beta.yaml"
reset_log
mise bootstrap packages apply krew:beta >/dev/null 2>&1
check "apply subset installs only the named package" log_has "install --no-update-index -- beta"
check "apply subset leaves others alone" log_lacks "gamma"

# Invalid names, a plugin missing from its index and an index that was
# never added: each fails with its reason, the rest of the batch installs,
# and status still reports every package.
cat >mise.toml <<'TOML'
[bootstrap.packages]
"krew:default/gamma" = "latest"
"krew:a/b/c" = "latest"
"krew:bad.name" = "latest"
"krew:nul" = "latest"
"krew:detached/x" = "latest"
"krew:no-such-plugin" = "latest"
"krew:unknown-index/thing" = "latest"
"krew:gamma" = "latest"
TOML
reset_log
mise bootstrap packages status >"$TMP/out" 2>&1
check "invalid names never run kubectl-krew in status" log_empty
check "invalid name is reported missing" grep -qE 'default/gamma +missing' "$TMP/out"
check "valid package keeps its status beside invalid ones" grep -qE '^krew +gamma +missing' "$TMP/out"
reset_log
check_fails "invalid names fail apply" mise bootstrap packages apply
check "default/ prefix is rejected with the right spelling" out_has "write default-index plugins without a prefix, as 'gamma'"
check "nested path is rejected" out_has "invalid krew package 'a/b/c'"
check "unsafe plugin name is rejected" out_has "invalid krew package 'bad.name'"
check "reserved device name is rejected" out_has "invalid krew package 'nul'"
check "detached pseudo-index is rejected" out_has "invalid krew package 'detached/x'"
check "plugin missing from its index is diagnosed" out_has "plugin 'no-such-plugin' does not exist in Krew index 'default'"
check "index never added is diagnosed" out_has "Krew index 'unknown-index' is not added"
check "invalid entries are never passed to Krew" bash -c "! grep -qE 'install .*(default/gamma|a/b/c|bad\\.name|nul|detached|no-such|unknown-index)' '$FAKE_KREW_LOG'"
check "valid package in a failing batch installs" log_has "install --no-update-index -- gamma"

# The same plugin name from two indexes is a config error, in either order.
for order in "a b" "b a"; do
  if [ "$order" = "a b" ]; then
    printf '[bootstrap.packages]\n"krew:dup" = "latest"\n"krew:custom/dup" = "latest"\n' >mise.toml
  else
    printf '[bootstrap.packages]\n"krew:custom/dup" = "latest"\n"krew:dup" = "latest"\n' >mise.toml
  fi
  reset_log
  check_fails "same plugin from two indexes fails status ($order)" mise bootstrap packages status
  check "conflict names both declarations ($order)" out_has "custom/dup"
  check_fails "same plugin from two indexes fails apply ($order)" mise bootstrap packages apply
  check "conflict never runs kubectl-krew ($order)" log_empty
done

# A plugin already installed from another index is not the one declared.
printf '[bootstrap.packages]\n"krew:tool" = "latest"\n' >mise.toml
reset_log
before="$(snapshot "$KREW_ROOT")"
mise bootstrap packages status >"$TMP/out" 2>&1
check "plugin from another index is reported missing" grep -qE 'tool +missing' "$TMP/out"
check_fails "plugin from another index fails apply" mise bootstrap packages apply
check "index mismatch is diagnosed" out_has "tool is already installed from index 'custom', not index 'default'"
check "index mismatch never runs kubectl-krew" log_empty
check "index mismatch leaves the receipt alone" unchanged_since "$before"
check_fails "plugin from another index fails apply --dry-run" mise bootstrap packages apply --dry-run

# Prune removes only what mise installed and is no longer declared.
printf '[bootstrap.packages]\n"krew:alpha" = "latest"\n' >mise.toml
reset_log
before="$(snapshot "$KREW_ROOT")"
mise bootstrap packages prune --manager krew --dry-run >/dev/null 2>&1
check "prune --dry-run never runs kubectl-krew" log_empty
check "prune --dry-run writes nothing" unchanged_since "$before"

# Simulate switching `other` to the default index outside mise: prune must
# not remove a plugin that is no longer the one mise installed. (mise sees
# custom/other as missing and does not send it; PackageUninstall would also
# skip it.)
sed -i.bak 's/^    name: custom$/    name: default/' "$KREW_ROOT/receipts/other.yaml"
rm -f "$KREW_ROOT/receipts/other.yaml.bak"
reset_log
mise bootstrap packages prune --manager krew >"$TMP/out" 2>&1
check "prune uninstalls mise-installed default-index plugin" log_has "uninstall -- beta"
check "prune uninstalls mise-installed custom-index plugin by name" log_has "uninstall -- tool"
check "prune keeps pre-existing plugin" log_lacks "pre-existing"
check "prune keeps declared plugin" log_lacks "alpha"
check "prune keeps plugin now from another index" log_lacks "other"
check "receipts after prune" bash -c "cd '$KREW_ROOT/receipts' && test ! -e beta.yaml && test ! -e tool.yaml && test -e pre-existing.yaml && test -e alpha.yaml && test -e other.yaml"

# Without KREW_ROOT, Krew's default root under HOME is used everywhere.
unset KREW_ROOT
printf '[bootstrap.packages]\n"krew:beta" = "latest"\n' >mise.toml
reset_log
mise bootstrap packages status >"$TMP/out" 2>&1
check "default root: status reads HOME/.krew without running Krew" log_empty
mise bootstrap packages apply >/dev/null 2>&1
check "default root: Krew runs with HOME/.krew" test "$(sort -u "$FAKE_KREW_ROOT_LOG")" = "$HOME/.krew"
check "default root: receipt lands under HOME/.krew" test -f "$HOME/.krew/receipts/beta.yaml"
mise bootstrap packages status >"$TMP/out" 2>&1
check "default root: status sees the install" grep -qE 'beta +v2\.0\.0 +installed' "$TMP/out"

# A relative KREW_ROOT would resolve differently for Krew and for the
# hooks, so it is refused.
export KREW_ROOT="relative/krew"
reset_log
check_fails "relative KREW_ROOT fails status" mise bootstrap packages status
check "relative KREW_ROOT is diagnosed" out_has "KREW_ROOT must be an absolute path"
check "relative KREW_ROOT never runs kubectl-krew" log_empty
export KREW_ROOT="$TMP/krew"

printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
