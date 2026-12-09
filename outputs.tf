output "public_ip" {
  value = oci_core_instance.desktop.public_ip
}

output "ubuntu_version" {
  description = "Ubuntu release chosen for a new VM. An existing VM keeps the release it was created with."
  value       = local.ubuntu_version
}

output "step1_watch_setup" {
  description = "Setup takes about 15-25 minutes after the VM starts. Watch it with this."
  value       = "ssh ubuntu@${oci_core_instance.desktop.public_ip} 'tail -f /var/log/desktop-setup.log'"
}

output "step2_set_password" {
  description = "Run once (after setup finishes) to set the password you will type in Remote Desktop."
  value       = "ssh -t ubuntu@${oci_core_instance.desktop.public_ip} sudo set-desktop-password"
}

output "remote_desktop_direct" {
  description = "Connect Remote Desktop straight to this address (user 'ubuntu') from the allowed IPs, no tunnel needed."
  value = length(local.rdp_cidrs) > 0 ? "${oci_core_instance.desktop.public_ip} (user ubuntu), allowed from ${join(", ", local.rdp_cidrs)}" : (
  "Off: use the SSH tunnel below, or set allowed_rdp_cidrs.")
}

output "step3_open_tunnel" {
  description = "Keep this running, then connect Remote Desktop to localhost:13389 as user 'ubuntu'."
  value       = "ssh -N -L 13389:localhost:3389 ubuntu@${oci_core_instance.desktop.public_ip}"
}
