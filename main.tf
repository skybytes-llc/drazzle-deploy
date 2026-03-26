# ---------------------------------------------------------------------------
# Drazzle Server — Oracle Cloud Infrastructure (OCI)
# One-click deploy via OCI Resource Manager
# ---------------------------------------------------------------------------

terraform {
  required_version = ">= 1.0"
  required_providers {
    oci = {
      source  = "oracle/oci"
      version = ">= 5.0"
    }
  }
}

# Resource Manager auto-injects these
variable "tenancy_ocid" { type = string }
variable "region" { type = string }

provider "oci" {
  tenancy_ocid = var.tenancy_ocid
  region       = var.region
}

# ---------------------------------------------------------------------------
# Data Sources
# ---------------------------------------------------------------------------

data "oci_identity_availability_domains" "ads" {
  compartment_id = var.tenancy_ocid
}

data "oci_core_images" "ubuntu" {
  compartment_id           = var.compartment_ocid
  operating_system         = "Canonical Ubuntu"
  operating_system_version = "22.04"
  shape                    = var.instance_shape
  sort_by                  = "TIMECREATED"
  sort_order               = "DESC"

  filter {
    name   = "display_name"
    values = ["\\w*aarch64\\w*"]
    regex  = true
  }
}

# ---------------------------------------------------------------------------
# Networking
# ---------------------------------------------------------------------------

resource "oci_core_vcn" "drazzle" {
  compartment_id = var.compartment_ocid
  display_name   = "drazzle-vcn"
  cidr_blocks    = ["10.0.0.0/16"]
  dns_label      = "drazzlevcn"
}

resource "oci_core_internet_gateway" "drazzle" {
  compartment_id = var.compartment_ocid
  vcn_id         = oci_core_vcn.drazzle.id
  display_name   = "drazzle-igw"
  enabled        = true
}

resource "oci_core_route_table" "drazzle" {
  compartment_id = var.compartment_ocid
  vcn_id         = oci_core_vcn.drazzle.id
  display_name   = "drazzle-rt"
  route_rules {
    destination       = "0.0.0.0/0"
    destination_type  = "CIDR_BLOCK"
    network_entity_id = oci_core_internet_gateway.drazzle.id
  }
}

resource "oci_core_security_list" "drazzle" {
  compartment_id = var.compartment_ocid
  vcn_id         = oci_core_vcn.drazzle.id
  display_name   = "drazzle-sl"

  egress_security_rules {
    destination = "0.0.0.0/0"
    protocol    = "all"
  }
  ingress_security_rules {
    protocol = "6"
    source   = "0.0.0.0/0"
    tcp_options {
      min = 22
      max = 22
    }
  }
  ingress_security_rules {
    protocol = "6"
    source   = "0.0.0.0/0"
    tcp_options {
      min = 80
      max = 80
    }
  }
  ingress_security_rules {
    protocol = "6"
    source   = "0.0.0.0/0"
    tcp_options {
      min = 443
      max = 443
    }
  }
  ingress_security_rules {
    protocol = "6"
    source   = "0.0.0.0/0"
    tcp_options {
      min = 8420
      max = 8420
    }
  }
  ingress_security_rules {
    protocol = "1"
    source   = "0.0.0.0/0"
    icmp_options {
      type = 3
      code = 4
    }
  }
}

resource "oci_core_subnet" "drazzle" {
  compartment_id             = var.compartment_ocid
  vcn_id                     = oci_core_vcn.drazzle.id
  display_name               = "drazzle-subnet"
  cidr_block                 = "10.0.1.0/24"
  dns_label                  = "drazzlesub"
  route_table_id             = oci_core_route_table.drazzle.id
  security_list_ids          = [oci_core_security_list.drazzle.id]
  prohibit_public_ip_on_vnic = false
}

# ---------------------------------------------------------------------------
# Compute Instance
# ---------------------------------------------------------------------------

resource "oci_core_instance" "drazzle" {
  compartment_id      = var.compartment_ocid
  availability_domain = data.oci_identity_availability_domains.ads.availability_domains[0].name
  display_name        = "drazzle-server"
  shape               = var.instance_shape

  shape_config {
    ocpus         = var.ocpus
    memory_in_gbs = var.memory_in_gbs
  }

  source_details {
    source_type             = "image"
    source_id               = data.oci_core_images.ubuntu.images[0].id
    boot_volume_size_in_gbs = var.boot_volume_size_in_gbs
  }

  create_vnic_details {
    subnet_id        = oci_core_subnet.drazzle.id
    assign_public_ip = true
  }

  metadata = {
    ssh_authorized_keys = var.ssh_public_key
    user_data           = base64encode(file("${path.module}/cloud-init.sh"))
  }

  freeform_tags = { "app" = "drazzle" }
}
