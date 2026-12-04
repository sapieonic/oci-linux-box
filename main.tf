locals {
  compartment_id = coalesce(var.compartment_ocid, var.tenancy_ocid)
  shape          = "VM.Standard.A1.Flex"

  ads = data.oci_identity_availability_domains.ads.availability_domains
  ad  = local.ads[var.availability_domain_index % length(local.ads)].name

  user_data = templatefile("${path.module}/cloud-init.yaml.tftpl", {
    timezone            = var.timezone
    install_libreoffice = var.install_libreoffice
    extra_packages      = var.extra_packages
    setup_script_b64    = filebase64("${path.module}/scripts/setup-desktop.sh")
  })
}

data "oci_identity_availability_domains" "ads" {
  compartment_id = var.tenancy_ocid
}

# Latest Ubuntu 24.04 (full, not Minimal) image for Ampere A1.
data "oci_core_images" "ubuntu" {
  compartment_id           = local.compartment_id
  operating_system         = "Canonical Ubuntu"
  operating_system_version = "24.04"
  shape                    = local.shape
  sort_by                  = "TIMECREATED"
  sort_order               = "DESC"

  filter {
    name   = "display_name"
    values = ["^Canonical-Ubuntu-24\\.04-aarch64-"]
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

# Only SSH is open. Remote desktop (3389) is reached through an SSH tunnel.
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
    source_id               = data.oci_core_images.ubuntu.images[0].id
    boot_volume_size_in_gbs = var.boot_volume_size_gbs
  }

  metadata = {
    ssh_authorized_keys = var.ssh_public_key
    user_data           = base64encode(local.user_data)
  }

  lifecycle {
    # A newer Ubuntu image, an edited setup script or a different availability
    # domain (only used to find capacity at creation) must never rebuild a
    # desktop someone is using. To get a fresh VM on purpose, destroy it first.
    ignore_changes = [availability_domain, source_details[0].source_id, metadata]

    precondition {
      condition     = length(data.oci_core_images.ubuntu.images) > 0
      error_message = "No Ubuntu 24.04 aarch64 image found for VM.Standard.A1.Flex in this region."
    }
  }
}
