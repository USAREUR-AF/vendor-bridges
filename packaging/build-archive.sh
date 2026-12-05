#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
#
# Build one bridge's release archive for this machine's architecture:
#
#   packaging/build-archive.sh <bridge> [<output directory>]     (default: dist)
#
# <bridge> is a directory under vendors/ whose SDK may be redistributed (RELEASING.md).
# The archive is vendor-bridges-<bridge>_<version>_linux_<arch>.tar.gz, with one top
# directory of the same name holding:
#   lib/<X.Y>/    for each Python in packaging/pythons.txt: the core, its senders, the bridge
#                 and every dependency, installed from the hash-locked requirements files
#                 (wheels only, for that CPython and this machine)
#   bin/open-entity-gateway   the command, run with the system's python3 (-I)
#   share/        the mapping files and the example configuration
#   systemd/      the service unit; install.sh installs it
#   licenses/     every distribution's licence files, and THIRD_PARTY.txt naming each one
#   PYTHON        the Pythons it carries a lib/ for, one a line
#   VERSION, BRIDGE   what it was built for
#   install.sh, INSTALL.md
# The native wheels are for one CPython each, so the archive carries one lib/ per Python of
# the Ubuntu releases it supports; the command loads the one for the python3 it runs with and
# refuses a Python it has none for. No network is needed to run it.
set -euo pipefail

bridge="${1:?usage: packaging/build-archive.sh <bridge> [<output directory>]}"
out="${2:-dist}"
root="$(cd "$(dirname "$0")/.." && pwd)"
case "$bridge" in
  */* | .* | "") echo "build-archive: not a bridge name: $bridge" >&2; exit 2 ;;
esac
[ -f "$root/vendors/$bridge/pyproject.toml" ] || { echo "build-archive: no vendors/$bridge/pyproject.toml" >&2; exit 2; }
grep -qx "$bridge" "$root/packaging/redistributable.txt" || { echo "build-archive: $bridge is not in packaging/redistributable.txt" >&2; exit 2; }
[ -f "$root/vendors/$bridge/requirements.txt" ] || { echo "build-archive: no vendors/$bridge/requirements.txt (a hash-locked SDK)" >&2; exit 2; }

py=python3
version="$("$py" -c 'import sys, tomllib; print(tomllib.load(open(sys.argv[1], "rb"))["project"]["version"])' "$root/vendors/$bridge/pyproject.toml")"
pythons="$(grep -Ev '^(#|$)' "$root/packaging/pythons.txt" || true)"
[ -n "$pythons" ] || { echo "build-archive: packaging/pythons.txt names no Python" >&2; exit 2; }
printf '%s\n' "$pythons" | grep -Eqvx '3\.[0-9]+' && { echo "build-archive: packaging/pythons.txt holds a line that is not a Python X.Y" >&2; exit 2; }
case "$(uname -m)" in
  x86_64) arch=amd64 ;;
  aarch64) arch=arm64 ;;
  *) echo "build-archive: unsupported machine $(uname -m)" >&2; exit 2 ;;
esac
name="vendor-bridges-${bridge}_${version}_linux_${arch}"

work="$(mktemp -d)"
cleanup() { case "$work" in /*/tmp.*) rm -rf -- "$work" ;; esac; }
trap cleanup EXIT

echo "build-archive: $name for Python $(printf '%s\n' "$pythons" | paste -sd, -)"
# The commit's time names every file, so a build of one commit gives the same bytes.
SOURCE_DATE_EPOCH="$(git -C "$root" log -1 --format=%ct 2>/dev/null || echo 0)"
export SOURCE_DATE_EPOCH
"$py" -m venv "$work/build"
"$work/build/bin/python" -m pip install -q --require-hashes -r "$root/requirements/build.txt" -r "$root/requirements/tools.txt"
(cd "$root" && "$work/build/bin/python" tools/fetch-sapient-proto.py)
for package in "$root" "$root/vendors/$bridge"; do
  "$work/build/bin/python" -m build -q --no-isolation --wheel --outdir "$work/wheels" "$package"
done

stage="$work/$name"
mkdir -p "$stage/lib" "$stage/bin" "$stage/share" "$stage/systemd" "$stage/licenses"
# The wheels a host of that release can load: CPython X.Y, its stable ABI or none, and a
# manylinux glibc no newer than Ubuntu 24.04's (2.39), the oldest release supported.
platforms=()
for g in $(seq 39 -1 17); do platforms+=(--platform "manylinux_2_${g}_$(uname -m)"); done
platforms+=(--platform "manylinux2014_$(uname -m)")
for v in $pythons; do
  target=(--target "$stage/lib/$v" --no-compile --no-deps --only-binary :all: --implementation cp
    --python-version "$v" --abi "cp${v/./}" --abi abi3 --abi none "${platforms[@]}")
  # Every dependency from the hash-locked files, as wheels for that Python and this machine.
  "$work/build/bin/python" -m pip install -q "${target[@]}" --require-hashes \
    -r "$root/requirements/runtime.txt" -r "$root/vendors/$bridge/requirements.txt"
  # The core and the bridge, built here from this commit (pure Python).
  "$work/build/bin/python" -m pip install -q "${target[@]}" --no-index "$work"/wheels/*.whl
done
find "$stage/lib" -name '__pycache__' -prune -exec rm -rf {} +
# Console scripts pip writes name the build environment's interpreter: bin/ replaces them.
# direct_url.json names the build's temporary directory. Neither ships, and RECORD drops them,
# so a build of one commit gives the same bytes.
rm -rf "$stage"/lib/*/bin
find "$stage/lib" -path '*.dist-info/direct_url.json' -delete
"$py" -I - "$stage/lib" <<'PY'
import pathlib, sys
for record in pathlib.Path(sys.argv[1]).glob("*/*.dist-info/RECORD"):
    keep = [l for l in record.read_text(encoding="utf-8").splitlines(keepends=True)
            if not l.startswith("../../bin/") and not l.split(",", 1)[0].endswith(".dist-info/direct_url.json")]
    record.write_text("".join(keep), encoding="utf-8")
PY
for v in $pythons; do
  [ -f "$stage/lib/$v/open_entity_gateway/adapters/sapient/_generated/LICENCE.txt" ] || { echo "build-archive: the SAPIENT bindings are missing for Python $v" >&2; exit 1; }
done

cp "$root/packaging/open-entity-gateway" "$stage/bin/open-entity-gateway"
chmod 0755 "$stage/bin/open-entity-gateway"
cp -R "$root/mappings" "$stage/share/mappings"
cp "$root/examples/gateway.yml" "$stage/share/gateway.example.yml"
sed "s/@BRIDGE@/$bridge/g" "$root/packaging/vendor-bridges.service.in" > "$stage/systemd/vendor-bridges-$bridge.service"
cp "$root/packaging/install.sh" "$stage/install.sh"
chmod 0755 "$stage/install.sh"
cp "$root/packaging/INSTALL.md" "$stage/INSTALL.md"
printf '%s\n' "$pythons" > "$stage/PYTHON"
printf '%s\n' "$version" > "$stage/VERSION"
printf '%s\n' "$bridge" > "$stage/BRIDGE"
cp "$root/LICENSE" "$root/NOTICE" "$stage/licenses/"
# One licence list for the archive: every lib/ carries the same distributions at the same
# versions with the same licence files, so each one's list must be the first one's. A wheel's
# own SBOM (PEP 770, .dist-info/sboms/) describes that wheel's build, so it differs between
# Pythons: each lib/'s goes in licenses/<distribution>/sboms-<X.Y>/.
first=""
for v in $pythons; do
  mkdir "$work/licenses-$v"
  cp "$stage/licenses/LICENSE" "$stage/licenses/NOTICE" "$work/licenses-$v/"
  "$py" -I "$root/packaging/third_party.py" "$stage/lib/$v" "$work/licenses-$v" >/dev/null
  if [ -z "$first" ]; then
    first="$v"
  else
    diff -rq -x sboms "$work/licenses-$first" "$work/licenses-$v" >&2 \
      || { echo "build-archive: lib/$v carries other distributions or licences than lib/$first" >&2; exit 1; }
  fi
done
cp -R "$work/licenses-$first/." "$stage/licenses/"
find "$stage/licenses" -mindepth 2 -maxdepth 2 -type d -name sboms -exec rm -r {} +
for v in $pythons; do
  for sbom in "$work/licenses-$v"/*/sboms; do
    [ -d "$sbom" ] || continue
    cp -R "$sbom" "$stage/licenses/$(basename "$(dirname "$sbom")")/sboms-$v"
  done
done
echo "third_party: $(grep -c '^  licence: ' "$stage/licenses/THIRD_PARTY.txt") entries"

mkdir -p "$out"
epoch="$SOURCE_DATE_EPOCH"
find "$stage" -exec touch -h -d "@$epoch" {} +
(cd "$work" && tar --sort=name --mtime="@$epoch" --owner=0 --group=0 --numeric-owner --mode='u+rwX,go+rX,go-w' -cf - "$name") \
  | gzip -n -9 > "$out/$name.tar.gz"
echo "build-archive: $out/$name.tar.gz ($(wc -c < "$out/$name.tar.gz" | tr -d ' ') bytes)"
