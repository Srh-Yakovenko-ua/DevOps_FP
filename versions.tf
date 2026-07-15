# Terraform and provider version constraints for the whole project.
#
#   * aws        - all cloud infrastructure (VPC, ECR, EKS, RDS, IAM, S3/DynamoDB).
#     Pinned >= 5.40 because the EKS module uses the access_config block
#     (authentication_mode / cluster creator admin) added in that release.
#   * kubernetes - the gp3 StorageClass, the namespaces created in-cluster and
#     the app's database Secret.
#   * helm       - installs metrics-server, the Cluster Autoscaler, Jenkins,
#     Argo CD and the Prometheus/Grafana stack from their charts.
#     Pinned to the 2.x line: its provider config uses the nested `kubernetes {}`
#     block, which 3.x replaced.
#   * tls        - reads the EKS OIDC issuer thumbprint for the IRSA provider.
#   * random     - generates the RDS master password and the Django SECRET_KEY
#     when none is supplied.
terraform {
  required_version = ">= 1.5"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 5.40, < 6.0"
    }
    random = {
      source  = "hashicorp/random"
      version = ">= 3.4"
    }
    kubernetes = {
      source  = "hashicorp/kubernetes"
      version = ">= 2.30, < 3.0"
    }
    helm = {
      source  = "hashicorp/helm"
      version = ">= 2.12, < 3.0"
    }
    tls = {
      source  = "hashicorp/tls"
      version = ">= 4.0"
    }
  }
}
