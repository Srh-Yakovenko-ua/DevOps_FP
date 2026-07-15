# This module only talks to the cluster. The providers themselves are
# configured at the root (provider.tf) and passed in by the module block, the
# same way the jenkins and argo_cd modules take them.
terraform {
  required_providers {
    helm = {
      source = "hashicorp/helm"
    }
    kubernetes = {
      source = "hashicorp/kubernetes"
    }
  }
}
