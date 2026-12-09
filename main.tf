locals {
  compartment_id = coalesce(var.compartment_ocid, var.tenancy_ocid)
  shape          = "VM.Standard.A1.Flex"

  ads = data.oci_identity_availability_domains.ads.availability_domains
  ad  = local.ads[var.availability_domain_index % length(local.ads)].name

  # Newest Ubuntu release OCI offers for A1 (YY.MM sorts correctly as text), unless pinned.
  ubuntu_versions = sort(distinct([for i in data.oci_core_images.ubuntu.images : i.operating_system_version]))
  ubuntu_version  = var.ubuntu_version != "latest" ? var.ubuntu_version : try(local.ubuntu_versions[length(local.ubuntu_versions) - 1], "none")
  ubuntu_images   = [for i in data.oci_core_images.ubuntu.images : i if i.operating_system_version == local.ubuntu_version]

  # "203.0.113.10, 198.51.100.0/24" -> ["203.0.113.10/32", "198.51.100.0/24"]
  rdp_cidrs = [
    for s in split(",", var.allowed_rdp_cidrs) :
    strcontains(trimspace(s), "/") ? trimspace(s) : "${trimspace(s)}/32" if trimspace(s) != ""
  ]

  user_data = templatefile("${path.module}/cloud-init.yaml.tftpl", {
    timezone            = var.timezone
    install_libreoffice = var.install_libreoffice
    extra_packages      = var.extra_packages
    setup_script_gz_b64 = base64gzip(file("${path.module}/scripts/setup-desktop.sh"))
  })
}

data "oci_identity_availability_domains" "ads" {
  compartment_id = var.tenancy_ocid
}

# Every Ubuntu (full, not Minimal) image for Ampere A1, newest build first.
data "oci_core_images" "ubuntu" {
  compartment_id   = local.compartment_id
  operating_system = "Canonical Ubuntu"
  shape            = local.shape
  sort_by          = "TIMECREATED"
  sort_order       = "DESC"

  filter {
    name   = "display_name"
    values = ["^Canonical-Ubuntu-[0-9]{2}\\.[0-9]{2}-aarch64-"]
    regex  = true
  }
}

# ---------------------------------------------------------------- network

resource "oci_core_vcn" "desktop" {
  compartment_id = local.compartment_id
  display_name   = "${var.instance_name}-vcn"
  cidr_blocks    = ["10.0.0.0/16"]
  dns_label      = "desktopvcn"
}

resource "oci_core_internet_gateway" "desktop" {
  compartment_id = local.compartment_id
  vcn_id         = oci_core_vcn.desktop.id
  display_name   = "${var.instance_name}-igw"
  enabled        = true
}

resource "oci_core_route_table" "desktop" {
  compartment_id = local.compartment_id
  vcn_id         = oci_core_vcn.desktop.id
  display_name   = "${var.instance_name}-rt"

  route_rules {
    destination       = "0.0.0.0/0"
    destination_type  = "CIDR_BLOCK"
    network_entity_id = oci_core_internet_gateway.desktop.id
  }
}

# SSH is open (key login only). Remote desktop (3389) is reached through an SSH tunnel, and
# directly only from the addresses in allowed_rdp_cidrs. The VM's own firewall lets 3389 in
# (setup-desktop.sh), so this list alone decides who gets through, and changing it never
# touches the VM.
resource "oci_core_security_list" "desktop" {
  compartment_id = local.compartment_id
  vcn_id         = oci_core_vcn.desktop.id
  display_name   = "${var.instance_name}-sl"

  egress_security_rules {
    destination = "0.0.0.0/0"
    protocol    = "all"
  }

  ingress_security_rules {
    description = "SSH"
    source      = var.allowed_ssh_cidr
    protocol    = "6"
    tcp_options {
      min = 22
      max = 22
    }
  }

  dynamic "ingress_security_rules" {
    for_each = local.rdp_cidrs
    content {
      description = "Remote Desktop"
      source      = ingress_security_rules.value
      protocol    = "6"
      tcp_options {
        min = 3389
        max = 3389
      }
    }
  }

  ingress_security_rules {
    description = "Path MTU discovery"
    source      = "0.0.0.0/0"
    protocol    = "1"
    icmp_options {
      type = 3
      code = 4
    }
  }
}

resource "oci_core_subnet" "desktop" {
  compartment_id    = local.compartment_id
  vcn_id            = oci_core_vcn.desktop.id
  display_name      = "${var.instance_name}-subnet"
  cidr_block        = "10.0.1.0/24"
  dns_label         = "desktop"
  route_table_id    = oci_core_route_table.desktop.id
  security_list_ids = [oci_core_security_list.desktop.id]
}

# ---------------------------------------------------------------- VM

resource "oci_core_instance" "desktop" {
  compartment_id      = local.compartment_id
  availability_domain = local.ad
  display_name        = var.instance_name
  shape               = local.shape

  shape_config {
    ocpus         = var.ocpus
    memory_in_gbs = var.memory_in_gbs
  }

  create_vnic_details {
    subnet_id        = oci_core_subnet.desktop.id
    assign_public_ip = true
    hostname_label   = "desktop"
  }

  source_details {
    source_type             = "image"
    source_id               = try(local.ubuntu_images[0].id, "")
    boot_volume_size_in_gbs = var.boot_volume_size_gbs
  }

  metadata = {
    ssh_authorized_keys = var.ssh_public_key
    user_data           = base64encode(local.user_data)
  }

  lifecycle {
    # A newer Ubuntu release or build, an edited setup script or a different availability
    # domain (only used to find capacity at creation) must never rebuild a
    # desktop someone is using. To get a fresh VM on purpose, destroy it first.
    ignore_changes = [availability_domain, source_details[0].source_id, metadata]

    precondition {
      condition     = length(local.ubuntu_images) > 0
      error_message = "No Ubuntu ${local.ubuntu_version} aarch64 image for VM.Standard.A1.Flex in this region. Available: ${join(", ", local.ubuntu_versions)}."
    }
  }
}
