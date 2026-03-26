# ---------------------------------------------------------------------------
# Drazzle Server — Variables
# ---------------------------------------------------------------------------

variable "compartment_ocid" {
  description = "Compartment (auto-selected)"
  type        = string
}

variable "ssh_public_key" {
  description = "SSH public key (optional — leave blank if you don't have one)"
  type        = string
  default     = ""
}

variable "instance_shape" {
  description = "Compute shape"
  type        = string
  default     = "VM.Standard.A1.Flex"
}

variable "ocpus" {
  description = "Number of OCPUs"
  type        = number
  default     = 4
}

variable "memory_in_gbs" {
  description = "Memory in GB"
  type        = number
  default     = 24
}

variable "boot_volume_size_in_gbs" {
  description = "Boot volume size in GB"
  type        = number
  default     = 50
}
