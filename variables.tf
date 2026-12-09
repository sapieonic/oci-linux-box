# ---- Filled in automatically by OCI Resource Manager ----

variable "tenancy_ocid" {
  description = "OCID of your tenancy (Profile > Tenancy in the OCI console)."
  type        = string
}

variable "region" {
  description = "Your home region, e.g. ap-mumbai-1. Always Free resources only exist in the home region."
  type        = string
}

variable "compartment_ocid" {
  description = "Compartment to create everything in. Leave empty to use the root compartment."
  type        = string
  default     = ""
}

# ---- Access ----

variable "ssh_public_key" {
  description = "Your SSH public key (contents of ~/.ssh/id_ed25519.pub or similar)."
  type        = string
}

variable "allowed_ssh_cidr" {
  description = "Who may reach SSH (port 22). Use your office/home IP as x.x.x.x/32 for best security."
  type        = string
  default     = "0.0.0.0/0"
}

variable "allowed_rdp_cidrs" {
  description = "IPs or ranges that may connect to Remote Desktop (port 3389) directly, without an SSH tunnel, separated by commas, e.g. \"203.0.113.10, 198.51.100.0/24\". A plain IP means just that address. Leave empty to reach Remote Desktop only through the SSH tunnel."
  type        = string
  default     = ""

  validation {
    # An allowlist, not a way to open RDP to everyone: IPv4 only, nothing wider than a /16, and
    # written canonically (198.51.100.0/24, not 198.51.100.7/24, which reads like one address).
    # box checks the same rules in valid_rdp_cidr.
    # Terraform 1.5 (what Resource Manager runs) doesn't short-circuit && or ||, so every part
    # must be safe to evaluate: "${c}/32" gives a plain IP a /32 without a conditional.
    condition = alltrue([
      for c in [for s in split(",", var.allowed_rdp_cidrs) : trimspace(s) if trimspace(s) != ""] :
      try(
        length(split("/", c)) <= 2 && !strcontains(c, ":") &&
        cidrhost("${split("/", c)[0]}/${split("/", "${c}/32")[1]}", 0) == split("/", c)[0] &&
        tonumber(split("/", "${c}/32")[1]) >= 16 &&
        tostring(tonumber(split("/", "${c}/32")[1])) == split("/", "${c}/32")[1],
        false
      )
    ])
    error_message = "Use IPv4 addresses, or ranges of /16 or narrower written like 198.51.100.0/24, separated by commas, e.g. \"203.0.113.10, 198.51.100.0/24\"."
  }
}

# ---- Machine size (defaults = the full Always Free allowance) ----
# Keep these limits in step with the minimum/maximum in schema.yaml (the Resource Manager form).

variable "instance_name" {
  description = "Display name of the VM."
  type        = string
  default     = "team-desktop"
}

variable "ocpus" {
  description = "Ampere A1 OCPUs (cores). Always Free covers 1,500 OCPU-hours a month across all A1 VMs: 2 OCPUs running all month. More is billed on an upgraded account and refused on a free one."
  type        = number
  default     = 2

  validation {
    condition     = var.ocpus >= 1 && var.ocpus <= 4
    error_message = "Use 1 to 4 OCPUs. Always Free covers 2 running all month; above that it is billed."
  }
}

variable "memory_in_gbs" {
  description = "Memory in GB. Always Free covers 9,000 GB-hours a month across all A1 VMs: 12 GB running all month. More is billed on an upgraded account and refused on a free one."
  type        = number
  default     = 12

  validation {
    condition     = var.memory_in_gbs >= 6 && var.memory_in_gbs <= 24
    error_message = "Use 6 to 24 GB (GNOME needs at least ~6 GB to be comfortable). Always Free covers 12 GB running all month; above that it is billed."
  }
}

variable "boot_volume_size_gbs" {
  description = "Boot disk size in GB. Always Free covers 200 GB of block storage in total."
  type        = number
  default     = 100

  validation {
    condition     = var.boot_volume_size_gbs >= 50 && var.boot_volume_size_gbs <= 200
    error_message = "Use 50 to 200 GB to stay within the Always Free allowance."
  }
}

variable "availability_domain_index" {
  description = "Which availability domain to use (0, 1 or 2). If you get 'Out of host capacity', try another one."
  type        = number
  default     = 0
}

# ---- Software ----

variable "ubuntu_version" {
  description = "Ubuntu release, e.g. \"24.04\", or \"latest\" for the newest one OCI offers for Ampere A1. Only applies when the VM is created."
  type        = string
  default     = "latest"

  validation {
    condition     = can(regex("^(latest|[0-9]{2}\\.[0-9]{2})$", var.ubuntu_version))
    error_message = "Use \"latest\" or a release like \"24.04\"."
  }
}

variable "timezone" {
  description = "Time zone for the desktop."
  type        = string
  default     = "Asia/Kolkata"
}

variable "install_libreoffice" {
  description = "Install LibreOffice Writer, Calc and Impress."
  type        = bool
  default     = true
}

variable "extra_packages" {
  description = "Any extra Ubuntu packages to install, separated by spaces (e.g. \"gimp filezilla\")."
  type        = string
  default     = ""
}

# ---- Cost guard ----

variable "budget_alert_email" {
  description = "Email to alert if this account ever spends money. Leave empty to skip creating the budget alert."
  type        = string
  default     = ""
}

variable "budget_amount" {
  description = "Monthly budget in your account currency. You get an email once actual spend reaches it."
  type        = number
  default     = 1
}
