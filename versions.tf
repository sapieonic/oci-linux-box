terraform {
  required_version = ">= 1.2"

  required_providers {
    oci = {
      source  = "oracle/oci"
      version = ">= 5.0"
    }
  }
}

# In OCI Resource Manager, authentication is automatic.
# Locally, the provider reads ~/.oci/config (profile DEFAULT) for credentials.
provider "oci" {
  region = var.region
}
