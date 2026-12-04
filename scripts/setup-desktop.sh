#!/usr/bin/env bash
# Turns a fresh Ubuntu 24.04 (arm64 or amd64) VM into a GNOME desktop reachable over RDP.
# Runs once from cloud-init. Safe to re-run by hand: sudo /usr/local/sbin/setup-desktop.sh
# One failing download or package does not stop the rest; failures are listed at the end.

set -uo pipefail
export DEBIAN_FRONTEND=noninteractive
export HOME=/root

INSTALL_LIBREOFFICE=true
EXTRA_PACKAGES=""
# shellcheck disable=SC1091
[ -f /etc/desktop-setup.env ] && . /etc/desktop-setup.env

ARCH=$(dpkg --print-architecture)
DESKTOP_USER=ubuntu
CLAUDE_KEY_FPR=31DDDE24DDFAB679F42D7BD2BAA929FF1A7ECACE
FAILED=()

log() { echo "==> [$(date '+%F %T')] $*"; }

step() {
  local name=$1
  shift
  log "START $name"
  if "$@"; then
    log "OK    $name"
  else
    log "FAIL  $name"
    FAILED+=("$name")
  fi
}

# Wait for the first-boot unattended-upgrades run instead of failing on the dpkg lock.
apt_get() { apt-get -o DPkg::Lock::Timeout=900 -o Dpkg::Options::=--force-confold "$@"; }
apt_install() { apt_get install -y "$@"; }

# ------------------------------------------------------------------ steps

# Apt package groups: "<name>|<packages>". All of them go in one apt transaction
# (one dependency solve, one round of dpkg triggers); groups only matter if that fails.
package_groups() {
  cat <<EOF
base tools|ca-certificates curl wget gnupg git vim nano htop tmux tree jq zip unzip p7zip-full build-essential net-tools dnsutils rsync
GNOME desktop + xrdp|ubuntu-desktop-minimal xrdp xorgxrdp dbus-x11 gnome-terminal gnome-tweaks gnome-keyring gnome-text-editor gnome-calculator evince eog file-roller fonts-noto-color-emoji fonts-liberation
Python 3.12|python3 python3-venv python3-pip python3-dev pipx
VLC|vlc
EOF
  [ "$INSTALL_LIBREOFFICE" = "true" ] &&
    echo "LibreOffice|libreoffice-writer libreoffice-calc libreoffice-impress libreoffice-gtk3"
  [ -f /etc/apt/sources.list.d/nodesource.list ] && echo "Node.js 24|nodejs"
  [ -f /etc/apt/sources.list.d/claude-desktop.list ] && echo "Claude Desktop|claude-desktop"
  [ -n "$EXTRA_PACKAGES" ] && echo "extra packages|$EXTRA_PACKAGES"
  return 0
}

add_node_repo() {
  install -d -m 0755 /etc/apt/keyrings &&
    curl -fsSL https://deb.nodesource.com/gpgkey/nodesource-repo.gpg.key |
    gpg --dearmor --yes -o /etc/apt/keyrings/nodesource.gpg &&
    echo "deb [signed-by=/etc/apt/keyrings/nodesource.gpg] https://deb.nodesource.com/node_24.x nodistro main" \
      >/etc/apt/sources.list.d/nodesource.list
}

add_claude_repo() {
  # Official beta for Ubuntu/Debian: https://code.claude.com/docs/en/desktop-linux
  local key=/usr/share/keyrings/claude-desktop-archive-keyring.asc fpr
  curl -fsSLo "$key" https://downloads.claude.ai/claude-desktop/key.asc || return 1
  fpr=$(gpg --show-keys --with-colons "$key" 2>/dev/null | awk -F: '/^fpr/ {print $10; exit}')
  if [ "$fpr" != "$CLAUDE_KEY_FPR" ]; then
    echo "Claude signing key fingerprint mismatch: got '$fpr'"
    rm -f "$key"
    return 1
  fi
  echo "deb [arch=amd64,arm64 signed-by=$key] https://downloads.claude.ai/claude-desktop/apt/stable stable main" \
    >/etc/apt/sources.list.d/claude-desktop.list
}

install_packages() {
  local name pkgs all=""
  apt_get update
  while IFS='|' read -r name pkgs; do all="$all $pkgs"; done < <(package_groups)
  # shellcheck disable=SC2086 # word splitting is intended: one package per word
  if apt_install $all; then
    while IFS='|' read -r name pkgs; do log "OK    $name"; done < <(package_groups)
    return 0
  fi
  log "Combined install failed; installing each group on its own"
  while IFS='|' read -r name pkgs; do
    # shellcheck disable=SC2086
    step "$name" apt_install $pkgs
  done < <(package_groups)
}

configure_xrdp() {
  dpkg -s xrdp >/dev/null 2>&1 || return 1
  adduser xrdp ssl-cert

  # Start the normal Ubuntu-flavoured GNOME session inside xrdp.
  local rc=/etc/skel/.xsessionrc
  cat >"$rc" <<'EOF'
export GNOME_SHELL_SESSION_MODE=ubuntu
export XDG_CURRENT_DESKTOP=ubuntu:GNOME
export XDG_CONFIG_DIRS=/etc/xdg/xdg-ubuntu:/etc/xdg
EOF
  install -o "$DESKTOP_USER" -g "$DESKTOP_USER" -m 0644 "$rc" "/home/$DESKTOP_USER/.xsessionrc"

  # Stop the "Authentication required" pop-ups GNOME shows in remote sessions
  # (colour profiles and the package-list refresh).
  cat >/etc/polkit-1/rules.d/45-remote-desktop.rules <<'EOF'
polkit.addRule(function (action, subject) {
  if (action.id.indexOf("org.freedesktop.color-manager.") === 0) {
    return polkit.Result.YES;
  }
  if (action.id === "org.freedesktop.packagekit.system-sources-refresh" &&
      subject.isInGroup("sudo")) {
    return polkit.Result.YES;
  }
});
EOF

  systemctl enable --now xrdp
}

check_versions() {
  python3 -c 'import sys; assert sys.version_info[:2] == (3, 12), sys.version' &&
    node --version | grep -q '^v24\.'
}

install_chrome() {
  # Google's .deb registers its own apt repo, so Chrome updates with apt afterwards.
  local deb=/tmp/google-chrome.deb rc
  curl -fsSLo "$deb" "https://dl.google.com/linux/direct/google-chrome-stable_current_${ARCH}.deb" &&
    apt_install "$deb"
  rc=$?
  rm -f "$deb"
  return $rc
}

set_desktop_defaults() {
  # Dock favourites: only apps that actually got installed.
  local apps=() f claude_file
  claude_file=$(grep -lis '^Name=Claude' /usr/share/applications/*.desktop | head -n1)
  for f in google-chrome.desktop org.gnome.Terminal.desktop org.gnome.Nautilus.desktop \
    "$(basename "${claude_file:-none}")" vlc.desktop libreoffice-calc.desktop libreoffice-writer.desktop; do
    [ -f "/usr/share/applications/$f" ] && apps+=("'$f'")
  done
  local favourites
  favourites=$(
    IFS=,
    echo "${apps[*]}"
  )

  mkdir -p /etc/dconf/profile /etc/dconf/db/local.d
  printf 'user-db:user\nsystem-db:local\n' >/etc/dconf/profile/user
  cat >/etc/dconf/db/local.d/00-remote-desktop <<EOF
[org/gnome/shell]
favorite-apps=[$favourites]

[org/gnome/desktop/interface]
enable-animations=false

[org/gnome/desktop/screensaver]
lock-enabled=true
EOF
  dconf update
}

# ------------------------------------------------------------------ run

log "Desktop setup starting on $ARCH"
step "Node.js apt repo" add_node_repo
step "Claude Desktop apt repo" add_claude_repo
install_packages
step "xrdp setup" configure_xrdp
step "Python 3.12 / Node.js 24 versions" check_versions
step "Google Chrome" install_chrome
step "desktop defaults" set_desktop_defaults

mkdir -p /var/lib/desktop-setup
if [ ${#FAILED[@]} -eq 0 ]; then
  msg="Desktop setup finished OK at $(date '+%F %T')."
else
  msg="Desktop setup finished with failures at $(date '+%F %T'): ${FAILED[*]}. See /var/log/desktop-setup.log and re-run: sudo /usr/local/sbin/setup-desktop.sh"
fi
echo "$msg" | tee /var/lib/desktop-setup/status
echo "$msg" >/etc/motd
log "DONE"
