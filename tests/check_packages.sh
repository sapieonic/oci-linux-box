#!/usr/bin/env bash
# shellcheck disable=SC1091,SC2015,SC2034 # sources the script under test; its variables are read by package_groups
# Checks that every Ubuntu package the setup script installs exists in the release that uses it:
# 24.04 (noble, xrdp) and 26.04 (resolute, GNOME Remote Desktop), arm64, main + universe.
# Downloads about 35 MB of package indexes.
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
missing=0

for release in noble:24.04 resolute:26.04; do
  codename=${release%%:*} version=${release#*:}
  index="$WORK/$codename.txt"
  for component in main universe; do
    curl -fsSL "http://ports.ubuntu.com/ubuntu-ports/dists/$codename/$component/binary-arm64/Packages.xz" | xz -dc
  done | awk '$1 == "Package:" {print $2}' | sort -u >"$index"

  packages=$(
    . "$ROOT/scripts/setup-desktop.sh"
    RDP_SERVER=$(rdp_server_for "$version") INSTALL_LIBREOFFICE=true EXTRA_PACKAGES=""
    package_groups | cut -d'|' -f2 | tr ' ' '\n' | grep -v '^$' | sort -u
  )
  echo "== Ubuntu $version ($codename): $(echo "$packages" | wc -l | tr -d ' ') packages"
  for p in $packages; do
    if ! grep -qx "$p" "$index"; then
      echo "  missing: $p"
      missing=$((missing + 1))
    fi
  done
done

[ "$missing" -eq 0 ] && echo "all packages exist" || { echo "$missing missing"; exit 1; }
