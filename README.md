# Free Ubuntu desktop on Oracle Cloud

Creates one Ubuntu 24.04 GNOME desktop in your own OCI account, inside the Always Free allowance:
4 Ampere (ARM) cores, 24 GB RAM, 100 GB disk. You connect to it with any Remote Desktop app.

Installed for you: Google Chrome, Claude Desktop (Linux beta), GNOME Terminal, VLC,
Python 3.12 (with venv, pip, pipx), Node.js 24, LibreOffice, Git, build tools and the usual
command-line utilities.

## Before you start (once)

1. **Sign up** at <https://signup.cloud.oracle.com>. Pick your home region carefully. It
   can't be changed, and Always Free VMs only run there.
2. **Upgrade to Pay As You Go** (Billing → Upgrade). Always Free resources stay free, but
   Oracle stops reclaiming VMs it thinks are idle, which a desktop often looks like.
3. **Set up the OCI CLI** so `oci iam region list` works: `oci setup config` (API key) or
   `oci session authenticate` (browser login). Also have `jq` installed.
   On Windows, run everything below from Git Bash or WSL.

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
`./box up --keep-trying` and it retries every 10 minutes until it gets a machine.

Useful options: `--email you@example.com`, `--lock-ip` (only your current IP can reach SSH),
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

Other commands:

| Command | What it does |
| --- | --- |
| `./box status` | VM state and setup progress |
| `./box ssh` | A shell on the desktop |
| `./box up` | Safe to run again: applies config changes without rebuilding the VM |
| `./box down` | Deletes the VM, its disk and network (asks you to confirm) |

Remote desktop is never open to the internet. Only SSH (key login only) is, and the desktop
travels inside that SSH connection.

<details>
<summary>Without the CLI: OCI console upload</summary>

1. Build the zip with `./box zip` (needs only `zip` or `python3`, not the OCI CLI).
2. In the OCI console, open **Developer Services → Resource Manager → Stacks → Create stack**,
   choose **My configuration → .Zip file** and upload `oci-desktop.zip`.
3. Fill in the form (SSH public key, email for spend alerts), tick **Run apply**, click
   **Create**.
4. The job's **Outputs** tab has the commands to watch setup, set your password and open
   the tunnel. Then connect Remote Desktop to `localhost:13389`, user `ubuntu`.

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
</details>

## Good to know

- **ARM machine.** Most Linux apps work, but a few are only built for Intel/AMD. Check
  for an `arm64` build before relying on a new app.
- **Claude Desktop** is a beta on Linux. Computer Use and Cowork don't work here
  (Cowork needs virtualization that this VM doesn't have). Chat and Claude Code work.
- **Video** plays over Remote Desktop but isn't smooth. It's fine for short clips, not
  for watching films.
- **Updates.** Security updates install automatically. Chrome, Claude Desktop and Node
  update with `sudo apt update && sudo apt upgrade`.
- **Something failed to install?** `./box status` (and the SSH login message) tells you which
  step failed. Re-run `sudo /usr/local/sbin/setup-desktop.sh` on the desktop; it is safe to
  run again.
- **Staying free.** One of these desktops uses the whole free ARM allowance. A second VM,
  or more than 200 GB of disk in total, costs money. The spend alert emails you if that
  ever happens.
- **Local files.** `box` keeps its small state (SSH known hosts, the `.rdp` file, a cached
  region) in `~/.oci-linux-box`.
