# Free Ubuntu desktop on Oracle Cloud

Creates one Ubuntu GNOME desktop in your own OCI account, inside the Always Free allowance:
2 Ampere (ARM) cores, 12 GB RAM, 100 GB disk. You connect to it with any Remote Desktop app.
Up to 4 cores and 24 GB works too, but costs money beyond the free allowance (see
[Desktop size](#desktop-size)).

It uses the newest Ubuntu release OCI offers for Ampere machines. Today that is 24.04; Oracle
hasn't published 26.04 images yet, and new desktops will get 26.04 by themselves once it does.
To pin a release instead, set `BOX_UBUNTU_VERSION=24.04` (or `ubuntu_version` in Terraform).

Installed for you: Google Chrome, Claude Desktop (Linux beta), a terminal, VLC, Python
(the release's own `python3`, with venv, pip and pipx; 3.12 on 24.04, 3.14 on 26.04),
Node.js 24, LibreOffice, Git, build tools and the usual command-line utilities.

## Before you start (once)

1. **Sign up** at <https://signup.cloud.oracle.com>. Pick your home region carefully. It
   can't be changed, and Always Free VMs only run there.
2. **Upgrade to Pay As You Go** (Billing → Upgrade). Always Free resources stay free, but
   Oracle stops reclaiming VMs it thinks are idle, which a desktop often looks like.
3. **Set up the OCI CLI** so `oci iam region list` works: `oci setup config` (API key) or
   `oci session authenticate` (browser login). Also have `jq` installed.
   On Windows, run everything below from WSL (Ubuntu), with `jq` and `zip` installed there;
   `./box connect` then opens Windows' own Remote Desktop app. Git Bash may work but is untested
   and needs `zip` or `python3`.

## Create the desktop

```bash
./box up
```

That's it. `box` uses the OCI CLI to:

- find your home region and tenancy from your OCI CLI config;
- create an SSH key just for this desktop (`~/.ssh/oci-linux-box`) unless you pass `--ssh-key`;
- set up spend alerts to your OCI user's email;
- create a Resource Manager stack and apply it, so the Terraform state lives in OCI, not on
  your laptop. You don't need Terraform installed;
- if Oracle has no free ARM machines in one availability domain, try the next one.

Free ARM capacity is often short in busy regions. If every availability domain is full, run
`./box up --keep-trying` and it retries every 10 minutes until it gets a machine. With a browser
login it refreshes the login before each retry; once the login reaches its maximum age it stops,
and you log in again and re-run the command.

Useful options: `--cores 2 --memory 12` (see [Desktop size](#desktop-size)),
`--email you@example.com`, `--lock-ip` (only your current IP can reach SSH),
`--rdp-allow me,203.0.113.7` (Remote Desktop without the tunnel, see below),
`--ssh-key ~/.ssh/id_ed25519`. Run `./box help` for the full list.

## Use it

```bash
./box connect
```

On first boot this waits for the setup to finish (15–25 minutes) and shows its progress.
It asks you once for a desktop password, opens the SSH tunnel, and opens your Remote Desktop
app at `localhost:13389` with user `ubuntu`. Keep that terminal open while you work, and press
Ctrl+C when you are done.

Remote Desktop apps: Windows has one built in; on Mac install **Windows App** from the App
Store; on Linux use **Remmina**.

On Ubuntu 25.10 and newer, GNOME can no longer run on Xorg, so the desktop uses GNOME's own
RDP server instead of xrdp. You then sign in twice: first in the Remote Desktop prompt, then on
the Ubuntu login screen, with the same user and password both times. The `.rdp` file that
`./box connect` opens already has the setting Windows App on Mac needs for this.

Other commands:

| Command | What it does |
| --- | --- |
| `./box status` | VM state and setup progress |
| `./box ssh` | A shell on the desktop |
| `./box plan` | Shows what `./box up` would change on your desktop, without changing it. `./box plan --cores 2 --memory 12` previews a resize |
| `./box up` | Safe to run again: applies config changes without rebuilding the VM |
| `./box reset` | Closes a stuck desktop session without rebooting (asks first) |
| `./box update` | Re-runs the latest setup on an existing desktop, e.g. to get fixes (asks first) |
| `./box down` | Deletes the VM, its disk and network (asks you to confirm) |

**Disconnecting keeps your desktop running.** Close the Remote Desktop window (or press Ctrl+C
in the `box connect` terminal) and your apps keep running; `./box connect` takes you back to
them. If you ever can't get back in, run `./box reset` instead of rebooting the VM. Log out from
inside the desktop only when you want to close everything.

By default Remote Desktop is never open to the internet. Only SSH (key login only) is, and the
desktop travels inside that SSH connection.

### Desktop size

Oracle's Always Free allowance for ARM machines is 1,500 core-hours and 9,000 GB-hours a month,
which is **2 cores and 12 GB running all month**. Oracle halved it in mid-2026 (it used to be 4
cores and 24 GB), so new desktops get 2 cores and 12 GB. That runs GNOME, Chrome, Claude Desktop
and a terminal comfortably; big builds or many browser tabs want more.

You can ask for up to 4 cores and 24 GB with `./box up --cores 4 --memory 24`. `box` then prints
an **EXTRA CHARGES** warning with the hours that stay free and the cost if the desktop runs all
month, and reminds you again at the end:

- A **free account** can't run it: Oracle refuses or shuts down machines above the allowance.
- On an **upgraded (Pay As You Go) account** the extra is billed: about $27 a month for 4 cores and
  24 GB left on all month. Because the allowance counts hours, that size stays free if the desktop
  runs under 375 hours a month (stop it in the OCI console when you're not using it).

**Desktops made before 9 December 2026 have 4 cores and 24 GB** and keep that size: `./box up`
never resizes by itself. It warns you instead. To shrink one into the free allowance:

```bash
./box plan --cores 2 --memory 12   # preview: should say "1 to change, 0 to destroy"
./box up --cores 2 --memory 12     # asks first; add --yes to skip the question
```

Resizing keeps the same VM and disk, so your files, installed apps and password stay. Oracle
restarts the VM to apply it (a few minutes), which closes apps open on the desktop: save your work
first. Then `./box connect` as usual.

### Connect without the tunnel (allowed IPs only)

If you'd rather open Remote Desktop straight from your office or home, with no OCI CLI and no
terminal left open, allow those IPs:

```bash
./box up --rdp-allow me,203.0.113.7,198.51.100.0/24   # 'me' = your current public IP
```

Or, in the OCI console, edit the stack, fill in **Allow Remote Desktop directly from**, and
apply. Only port 3389 opens, and only for those addresses; everyone else is blocked by OCI's
network before reaching the VM. Changing the list takes about 2 minutes and doesn't touch the VM
or close your session.

Then, from an allowed IP, add a PC in your Remote Desktop app with the VM's public IP
(`./box status` or the stack's **Outputs** show it), user `ubuntu`. The first time, the app warns
that the certificate isn't trusted: the desktop uses its own self-signed one. Accept it. On Ubuntu
25.10+ with Windows App on Mac, also set `use redirection server name:i:1` in the connection's
`.rdp` file, as in the console steps below.

- **The password is now the only lock** for those addresses, and nothing slows down repeated
  guesses, so make it long (16+ characters) and keep the list narrow: single IPs, or ranges
  no wider than /16. Set it with `./box connect` once, or
  `ssh -t ubuntu@<ip> sudo set-desktop-password`.
- **Home IPs change.** If you can't connect any more, run `./box up --rdp-allow me` again.
- `./box up` keeps the current list when you leave the option out; `--rdp-allow none` closes it.
- Traffic is encrypted with TLS.
- **Desktops made before this option existed** also need port 3389 opened in the VM's own
  firewall once: run `./box update`.

<details>
<summary>Without the CLI: OCI console upload</summary>

1. Build the zip with `./box zip` (needs only `zip` or `python3`, not the OCI CLI).
2. In the OCI console, open **Developer Services → Resource Manager → Stacks → Create stack**,
   choose **My configuration → .Zip file** and upload `oci-desktop.zip`.
3. Fill in the form (SSH public key, email for spend alerts, and optionally the IPs allowed to
   use Remote Desktop without a tunnel), tick **Run apply**, click **Create**.
4. The job's **Outputs** tab has the commands to watch setup, set your password and open
   the tunnel. Then connect Remote Desktop to `localhost:13389`, user `ubuntu` (or, from an
   allowed IP, straight to the address in `remote_desktop_direct`). On Ubuntu
   25.10+ with Windows App on Mac, edit the connection's `.rdp` file and set
   `use redirection server name:i:1`, or the session closes right after you sign in.

If the job fails with **Out of host capacity**, edit the stack, pick another availability
domain, and apply again.
</details>

<details>
<summary>With Terraform on your laptop</summary>

The OCI provider reads your OCI CLI config (`~/.oci/config`), so nothing else is needed.

```bash
cp terraform.tfvars.example terraform.tfvars   # fill it in
terraform init
terraform apply
```

The Terraform state then lives on your laptop, not in OCI, so don't mix this with `./box`.
A desktop made with `./box up` is unknown to local Terraform: a local `terraform plan` shows it
being created again. Use `./box plan` to preview changes to that desktop.
</details>

## A copy for your team (box.conf)

To hand `box` to a team, make your own copy of this repo and commit a `box.conf` next to `box`
(start from `box.conf.example`). It holds settings everyone using that copy gets:

| Setting | What it does |
| --- | --- |
| `ALLOW_ONLY_FROM=203.0.113.7` | Only this IP or range (your company VPN) can reach the desktop, for SSH and Remote Desktop alike. `./box up` refuses `--rdp-allow` and `--lock-ip`, and `./box connect` / `./box ssh` stop with a clear message when you're not on the VPN. |

`box.conf` only applies to `./box`. Someone uploading `oci-desktop.zip` in the OCI console fills the
form themselves.

## Good to know

- **ARM machine.** Most Linux apps work, but a few are only built for Intel/AMD. Check
  for an `arm64` build before relying on a new app.
- **Claude Desktop** is a beta on Linux. Computer Use and Cowork don't work here
  (Cowork needs virtualization that this VM doesn't have). Chat and Claude Code work.
- **Video** plays over Remote Desktop but isn't smooth. It's fine for short clips, not
  for watching films.
- **Updates.** Security updates install automatically, including for the remote desktop
  service. Library updates no longer restart that service, which is what used to cut you off
  from your open session. A rare update to the remote desktop package itself still restarts
  it; if you then can't get back in, run `./box reset`. Chrome, Claude Desktop and Node update
  with everything else, or by hand with `sudo apt update && sudo apt upgrade`.
- **Desktops made before 6 December 2026** can lose their session after automatic updates and
  need a reboot to reconnect. Run `./box update` once to fix that.
- **Changing the password.** Run `sudo set-desktop-password` on the desktop (`./box ssh`).
- **Something failed to install?** `./box status` (and the SSH login message) tells you which
  step failed. Re-run `sudo /usr/local/sbin/setup-desktop.sh` on the desktop; it is safe to
  run again.
- **Ubuntu upgrades.** An existing desktop keeps the release it was created with; re-running
  `./box up` never rebuilds it. To move to a newer release, either run `./box down` and
  `./box up` (you lose what's on the disk), or upgrade in place with `sudo do-release-upgrade`.
  After an in-place upgrade, the first boot of the new release re-runs the desktop setup by
  itself (follow it with `./box status`). From 24.04 to 26.04 that swaps xrdp for GNOME Remote
  Desktop, so set the password again (`./box connect` asks). Desktops made before 9 December
  2026 need `./box update` once, before upgrading, to get this.
- **Staying free.** One desktop at 2 cores and 12 GB uses the whole free ARM allowance. A
  bigger desktop, a second VM, or more than 200 GB of disk in total costs money. The spend alert
  emails you once spend reaches 1 (in your account's currency). `box` finds your email from your
  OCI user, browser logins included; desktops made before 9 December 2026 with a browser login got
  no alert, so run `./box up` once to add it (or pass `--email you@example.com`).
- **Local files.** `box` keeps its small state (SSH known hosts, the `.rdp` file, a cached
  region) in `~/.oci-linux-box`.

## Checks

Every pull request and push to `main` runs these in GitHub Actions; you can run them locally too.

| Command | What it checks |
| --- | --- |
| `tests/check_terraform.sh` | `terraform fmt` and `validate` (CI uses 1.5.7, the version Resource Manager runs), the rendered cloud-init (valid YAML, under OCI's 32,000-byte metadata limit), `schema.yaml` matching `variables.tf` |
| `shellcheck box scripts/setup-desktop.sh tests/*.sh tests/mock-oci` | Shell scripts |
| `tests/box_test.sh` | `box` against a fake OCI CLI. CI also runs it with macOS's bash 3.2 (`BOX_BASH=/bin/bash`) |
| `tests/setup_test.sh` | The setup script's logic: release → RDP server, package groups, apt fallback, password helper |
| `tests/check_packages.sh` | Every apt package the setup installs exists in Ubuntu 24.04 and 26.04 (downloads ~35 MB) |

None of them touch a real OCI account or VM.
