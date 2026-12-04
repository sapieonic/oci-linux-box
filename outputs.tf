output "public_ip" {
  value = oci_core_instance.desktop.public_ip
}

output "step1_watch_setup" {
  description = "Setup takes about 15-25 minutes after the VM starts. Watch it with this."
  value       = "ssh ubuntu@${oci_core_instance.desktop.public_ip} 'tail -f /var/log/desktop-setup.log'"
}

output "step2_set_password" {
  description = "Run once to set the password you will type in Remote Desktop."
  value       = "ssh -t ubuntu@${oci_core_instance.desktop.public_ip} 'sudo passwd ubuntu'"
}

output "step3_open_tunnel" {
  description = "Keep this running, then connect Remote Desktop to localhost:13389 as user 'ubuntu'."
  value       = "ssh -N -L 13389:localhost:3389 ubuntu@${oci_core_instance.desktop.public_ip}"
}
