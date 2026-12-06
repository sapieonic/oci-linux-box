#!/usr/bin/env bash
# Turns a fresh Ubuntu 24.04 or newer (arm64 or amd64) VM into a GNOME desktop reachable over RDP.
# Runs once from cloud-init. Safe to re-run by hand: sudo /usr/local/sbin/setup-desktop.sh
# One failing download or package does not stop the rest; failures are listed at the end.

set -uo pipefail
export DEBIAN_FRONTEND=noninteractive
export HOME=/root

INSTALL_LIBREOFFICE=true
EXTRA_PACKAGES=""
# shellcheck disable=SC1091
[ -f /etc/desktop-setup.env ] && . /etc/desktop-setup.env

# GNOME can't run on Xorg from Ubuntu 25.10 on, so xrdp has no GNOME session to start there.
# Newer releases use GNOME's own RDP server (GNOME Remote Desktop) in Remote Login mode instead.
# Takes a VERSION_ID like 24.04 (YY.MM, so dropping the dot gives a comparable number).
rdp_server_for() {
  local v=${1/./}
  if [ "${v:-0}" -ge 2510 ] 2>/dev/null; then echo gnome; else echo xrdp; fi
}

ARCH=$(dpkg --print-architecture 2>/dev/null || uname -m)
# shellcheck disable=SC1091
UBUNTU=$([ -f /etc/os-release ] && . /etc/os-release && echo "$VERSION_ID")
RDP_SERVER=$(rdp_server_for "$UBUNTU")
STATE=/var/lib/desktop-setup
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
base tools|ca-certificates curl wget gnupg git vim nano htop tmux tree jq zip unzip 7zip build-essential net-tools bind9-dnsutils rsync openssl
Python 3|python3 python3-venv python3-pip python3-dev pipx
VLC|vlc
EOF
  if [ "$RDP_SERVER" = gnome ]; then
    # ubuntu-desktop-minimal already brings the terminal, editor, calculator and viewers here.
    echo "GNOME desktop + GNOME Remote Desktop|ubuntu-desktop-minimal gnome-remote-desktop gnome-tweaks gnome-keyring file-roller fonts-noto-color-emoji fonts-liberation"
  else
    echo "GNOME desktop + xrdp|ubuntu-desktop-minimal xrdp xorgxrdp dbus-x11 gnome-terminal gnome-tweaks gnome-keyring gnome-text-editor gnome-calculator evince eog file-roller fonts-noto-color-emoji fonts-liberation"
  fi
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

configure_remote_desktop() {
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

  # Library updates (libssl, perl, ...) arrive almost daily, and after each one needrestart
  # restarts every service using that library. Restarting the remote desktop service makes it
  # forget the open desktop session, so keep needrestart away from it. Updates to the remote
  # desktop packages themselves still install automatically; those are rare, and if one cuts
  # the session off, 'box reset' recovers it without a reboot.
  mkdir -p /etc/needrestart/conf.d
  cat >/etc/needrestart/conf.d/50-remote-desktop.conf <<'EOF'
# Restarting these ends or orphans the open desktop session.
$nrconf{override_rc}{qr(^xrdp)} = 0;
$nrconf{override_rc}{qr(^gnome-remote-desktop)} = 0;
EOF

  if [ "$RDP_SERVER" = gnome ]; then configure_gnome_rdp; else configure_xrdp; fi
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

  # xrdp only rejoins a running session when the colour depth matches, and clients sometimes
  # ask for 32-bit. Capping everything at 24-bit means every reconnect finds your session.
  sed -i 's/^max_bpp=.*/max_bpp=24/' /etc/xrdp/xrdp.ini

  # Restarting also restarts xrdp-sesman, so run this only when no desktop session is open
  # (first boot, or after 'box update' has closed it).
  systemctl enable xrdp && systemctl restart xrdp
}

configure_gnome_rdp() {
  # Remote Login mode: each RDP connection gets the GDM login screen and its own
  # headless GNOME session, so nobody needs to be logged in on the VM.
  dpkg -s gnome-remote-desktop >/dev/null 2>&1 || return 1
  local dir=/var/lib/gnome-remote-desktop
  install -d -o gnome-remote-desktop -g gnome-remote-desktop -m 0700 "$dir"
  if [ ! -f "$dir/rdp-tls.crt" ]; then
    openssl req -newkey rsa:2048 -nodes -x509 -days 3650 -subj "/CN=$(hostname)" \
      -keyout "$dir/rdp-tls.key" -out "$dir/rdp-tls.crt" || return 1
    chown gnome-remote-desktop:gnome-remote-desktop "$dir/rdp-tls.key" "$dir/rdp-tls.crt"
  fi
  systemctl set-default graphical.target
  systemctl start display-manager
  systemctl enable --now gnome-remote-desktop.service &&
    grdctl --system rdp set-tls-key "$dir/rdp-tls.key" &&
    grdctl --system rdp set-tls-cert "$dir/rdp-tls.crt" &&
    grdctl --system rdp enable &&
    systemctl restart gnome-remote-desktop.service
  # Login credentials are set by set-desktop-password.
}

password_helper_script() {
  cat <<'EOF'
#!/usr/bin/env bash
# Sets the password you type in Remote Desktop (user ubuntu). Run: sudo set-desktop-password
set -euo pipefail
[ "$(id -u)" = 0 ] || exec sudo "$0" "$@"
read -rsp "New desktop password for 'ubuntu': " pw; echo
read -rsp "Type it again: " pw2; echo
[ "$pw" = "$pw2" ] || { echo "The passwords don't match."; exit 1; }
[ "${#pw}" -ge 8 ] || { echo "Use at least 8 characters."; exit 1; }
# The password goes in on stdin (echo/printf are shell builtins), never on a command line
# where other processes could read it.
echo "ubuntu:$pw" | chpasswd
# GNOME Remote Desktop asks for its own login before the Ubuntu login screen; keep both the same.
# Given only the username, grdctl reads the password from stdin.
if [ "$(cat /var/lib/desktop-setup/rdp-server 2>/dev/null)" = gnome ]; then
  printf '%s\n' "$pw" | grdctl --system rdp set-credentials ubuntu
fi
touch /var/lib/desktop-setup/password-set
echo "Done. Log in to Remote Desktop as 'ubuntu' with this password."
EOF
}

install_password_helper() {
  password_helper_script >/usr/local/sbin/set-desktop-password &&
    chmod 0755 /usr/local/sbin/set-desktop-password
}

check_versions() {
  python3 --version && node --version | grep -q '^v24\.'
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
  for f in google-chrome.desktop org.gnome.Ptyxis.desktop org.gnome.Terminal.desktop org.gnome.Nautilus.desktop \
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

main() {
  log "Desktop setup starting: Ubuntu $UBUNTU on $ARCH, remote desktop via $RDP_SERVER"
  mkdir -p "$STATE"
  echo "$RDP_SERVER" >"$STATE/rdp-server"
  step "Node.js apt repo" add_node_repo
  step "Claude Desktop apt repo" add_claude_repo
  install_packages
  step "remote desktop ($RDP_SERVER)" configure_remote_desktop
  step "password helper" install_password_helper
  step "Python / Node.js 24 versions" check_versions
  step "Google Chrome" install_chrome
  step "desktop defaults" set_desktop_defaults

  if [ ${#FAILED[@]} -eq 0 ]; then
    msg="Desktop setup finished OK at $(date '+%F %T')."
  else
    msg="Desktop setup finished with failures at $(date '+%F %T'): ${FAILED[*]}. See /var/log/desktop-setup.log and re-run: sudo /usr/local/sbin/setup-desktop.sh"
  fi
  echo "$msg" | tee "$STATE/status"
  echo "$msg" >/etc/motd
  log "DONE"
}

# Run only when executed (cloud-init, 'box update'), not when the tests source this file.
if [ "${BASH_SOURCE[0]}" = "$0" ]; then main "$@"; fi
