#!/usr/bin/env bash
# SPDX-License-Identifier: Apache-2.0
#
# Check one release archive on another Ubuntu release, with that release's own python3:
#
#   packaging/other-python-test.sh <archive.tar.gz> <ubuntu release, e.g. 26.04>
#
# Runs packaging/smoke-test.sh on the archive in a container of ubuntu:<release> (docker), so
# an archive built on one release is proved to run on every release whose Python it names
# (packaging/pythons.txt). The archive and this checkout's packaging/ are mounted read-only.
set -euo pipefail
archive="${1:?usage: packaging/other-python-test.sh <archive.tar.gz> <ubuntu release>}"
release="${2:?usage: packaging/other-python-test.sh <archive.tar.gz> <ubuntu release>}"
here="$(cd "$(dirname "$0")" && pwd)"
case "$release" in
  [0-9][0-9].[0-9][0-9]) ;;
  *) echo "other-python-test: not an Ubuntu release: $release" >&2; exit 2 ;;
esac
[ -f "$archive" ] || { echo "other-python-test: no archive $archive" >&2; exit 2; }
dir="$(cd "$(dirname "$archive")" && pwd)"
# CI=1 and CAP_SYS_ADMIN: smoke-test makes its network namespace with unshare, and fails
# rather than run the check with the network.
docker run --rm --cap-add SYS_ADMIN -e CI=1 \
  -v "$here:/packaging:ro" -v "$dir:/dist:ro" \
  "ubuntu:$release" bash -euc '
    apt-get update -qq >/dev/null
    DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends python3 >/dev/null
    echo "other-python-test: Ubuntu $1 with $(/usr/bin/python3 --version)"
    bash /packaging/smoke-test.sh "/dist/$2"
  ' other-python-test "$release" "$(basename "$archive")"
