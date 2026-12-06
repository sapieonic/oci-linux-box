#!/usr/bin/env bash
# shellcheck disable=SC1090,SC1091,SC2015,SC2016,SC2034,SC2329 # sources the script under test; its variables and fakes are used by the sourced functions
# Tests for the logic in scripts/setup-desktop.sh. Sources the script (which does not run its
# main part when sourced) and replaces apt, chpasswd and grdctl with fakes.
set -uo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
SCRIPT="$ROOT/scripts/setup-desktop.sh"
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT
PASS=0
FAIL=0
ok() { PASS=$((PASS + 1)); echo "  ok   $1"; }
bad() { FAIL=$((FAIL + 1)); echo "  FAIL $1"; }
check() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (got '$2', wanted '$3')"; fi; }
has() { case " $2 " in *" $3 "*) ok "$1" ;; *) bad "$1 ('$3' missing)" ;; esac; }
lacks() { case " $2 " in *" $3 "*) bad "$1 ('$3' present)" ;; *) ok "$1" ;; esac; }

# Package list for one RDP server, as one line of package names.
packages_for() {
  (
    . "$SCRIPT"
    RDP_SERVER=$1 INSTALL_LIBREOFFICE=${2:-true} EXTRA_PACKAGES=${3:-}
    package_groups | cut -d'|' -f2 | tr '\n' ' '
  )
}

echo "remote desktop server per Ubuntu release"
for pair in 22.04:xrdp 24.04:xrdp 25.04:xrdp 25.10:gnome 26.04:gnome 26.10:gnome :xrdp; do
  v=${pair%%:*} want=${pair#*:}
  check "${v:-unknown} -> $want" "$(. "$SCRIPT" && rdp_server_for "$v")" "$want"
done

echo "package groups"
xrdp_pkgs=$(packages_for xrdp)
gnome_pkgs=$(packages_for gnome)
has "xrdp: installs xrdp" "$xrdp_pkgs" xrdp
has "xrdp: installs xorgxrdp" "$xrdp_pkgs" xorgxrdp
lacks "xrdp: no GNOME Remote Desktop" "$xrdp_pkgs" gnome-remote-desktop
has "gnome: installs GNOME Remote Desktop" "$gnome_pkgs" gnome-remote-desktop
lacks "gnome: no xrdp" "$gnome_pkgs" xrdp
for p in ubuntu-desktop-minimal vlc python3 pipx git 7zip bind9-dnsutils; do
  has "both: $p" "$xrdp_pkgs $gnome_pkgs" "$p"
done
has "LibreOffice when enabled" "$(packages_for xrdp true)" libreoffice-calc
lacks "no LibreOffice when disabled" "$(packages_for xrdp false)" libreoffice-calc
has "extra packages" "$(packages_for xrdp true 'gimp filezilla')" filezilla

echo "install_packages"
(
  . "$SCRIPT"
  RDP_SERVER=xrdp EXTRA_PACKAGES=""
  apt_get() { echo "$*" >>"$WORK/apt.log"; }
  install_packages >/dev/null
  check "one apt install when it works" "$(grep -c '^install' "$WORK/apt.log")" 1
  check "one apt update" "$(grep -c '^update' "$WORK/apt.log")" 1
) || bad "install_packages (success) crashed"
(
  . "$SCRIPT"
  RDP_SERVER=xrdp EXTRA_PACKAGES="broken-pkg"
  apt_get() { case "$*" in *broken-pkg*) return 100 ;; esac; }
  install_packages >/dev/null
  check "falls back and blames only the broken group" "${FAILED[*]:-}" "extra packages"
) || bad "install_packages (fallback) crashed"

echo "set-desktop-password"
mkdir -p "$WORK/bin" "$WORK/state"
printf '#!/bin/bash\necho 0\n' >"$WORK/bin/id"
printf '#!/bin/bash\necho "argv=[$*] stdin=[$(cat)]" >>"%s/chpasswd.log"\n' "$WORK" >"$WORK/bin/chpasswd"
printf '#!/bin/bash\necho "argv=[$*] stdin=[$(cat)]" >>"%s/grdctl.log"\n' "$WORK" >"$WORK/bin/grdctl"
printf '#!/bin/bash\n' >"$WORK/bin/touch"
chmod +x "$WORK/bin/"*
(. "$SCRIPT" && password_helper_script) |
  sed "s#/var/lib/desktop-setup/rdp-server#$WORK/state/rdp-server#" >"$WORK/helper.sh"
echo gnome >"$WORK/state/rdp-server"
printf 'Secret-pass-1\nSecret-pass-1\n' | PATH="$WORK/bin:$PATH" bash "$WORK/helper.sh" >/dev/null 2>&1
check "chpasswd gets it on stdin" "$(cat "$WORK/chpasswd.log")" "argv=[] stdin=[ubuntu:Secret-pass-1]"
check "grdctl gets it on stdin, not argv" "$(cat "$WORK/grdctl.log")" \
  "argv=[--system rdp set-credentials ubuntu] stdin=[Secret-pass-1]"
rm -f "$WORK/grdctl.log"
echo xrdp >"$WORK/state/rdp-server"
printf 'Secret-pass-1\nSecret-pass-1\n' | PATH="$WORK/bin:$PATH" bash "$WORK/helper.sh" >/dev/null 2>&1
[ -f "$WORK/grdctl.log" ] && bad "xrdp: leaves grdctl alone" || ok "xrdp: leaves grdctl alone"
out=$(printf 'aaaaaaaa\nbbbbbbbb\n' | PATH="$WORK/bin:$PATH" bash "$WORK/helper.sh" 2>&1)
case $out in *"don't match"*) ok "rejects mismatched passwords" ;; *) bad "rejects mismatched passwords" ;; esac
out=$(printf 'short\nshort\n' | PATH="$WORK/bin:$PATH" bash "$WORK/helper.sh" 2>&1)
case $out in *"at least 8"*) ok "rejects short passwords" ;; *) bad "rejects short passwords" ;; esac

echo "needrestart override"
sed -n "/50-remote-desktop.conf <<'EOF'/,/^EOF/p" "$SCRIPT" | sed '1d;$d' >"$WORK/nr.conf"
if command -v perl >/dev/null; then
  result=$(perl -e 'our %nrconf; $nrconf{override_rc} = {}; do $ARGV[0]; die "load: $@" if $@;
    for my $s (qw(xrdp.service xrdp-sesman.service gnome-remote-desktop.service ssh.service)) {
      print "$s=", (grep { $s =~ /$_/ } keys %{$nrconf{override_rc}}) ? "kept" : "restart", " " }' "$WORK/nr.conf")
  check "needrestart skips only the RDP services" "$result" \
    "xrdp.service=kept xrdp-sesman.service=kept gnome-remote-desktop.service=kept ssh.service=restart "
else
  echo "  skip needrestart check (no perl)"
fi

echo
echo "$PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
