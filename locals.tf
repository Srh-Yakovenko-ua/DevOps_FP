# Current region availability zones and the caller AWS account.
data "aws_availability_zones" "available" {
  state = "available"
}

data "aws_caller_identity" "current" {}

locals {
  # Global tags applied to every resource through the provider default_tags.
  common_tags = {
    Project   = var.project
    ManagedBy = "Terraform"
  }

  # Pick AZs straight from the current region, so the project is not tied to
  # hardcoded zone names. We want one per subnet (using whichever of the
  # public/private lists is longer, so an uneven split still gets enough), but
  # never more than the region actually has: the default 3 subnets against a
  # 2-AZ region like us-west-1 would otherwise make slice() fail at plan time
  # with "end index must not be greater than the length of the list".
  # The vpc module spreads its subnets over whatever this returns, round-robin.
  azs = slice(
    data.aws_availability_zones.available.names,
    0,
    min(
      length(data.aws_availability_zones.available.names),
      max(length(var.public_subnet_cidrs), length(var.private_subnet_cidrs)),
    ),
  )

  # When state_bucket_name is left empty, build a globally unique name from the
  # project and the current AWS account id. This lets any account deploy the
  # project without editing the code.
  state_bucket_name = var.state_bucket_name != "" ? var.state_bucket_name : "${var.project}-tfstate-${data.aws_caller_identity.current.account_id}"

  # Static cluster name derived from the project. Computed here so it can be
  # passed to both the VPC module (for subnet tags) and the EKS module without
  # creating a dependency cycle.
  cluster_name = "${var.project}-eks"

  # ServiceAccount the Cluster Autoscaler runs as. Pinned (rather than left to
  # the chart's generated fullname) so the IRSA trust policy in platform.tf can
  # name it exactly.
  cluster_autoscaler_sa = "cluster-autoscaler"

  # The Cluster Autoscaler is released in lockstep with Kubernetes: a 1.34
  # cluster wants a v1.34.x autoscaler. Deriving the tag from kubernetes_version
  # means bumping the cluster cannot silently leave a mismatched autoscaler
  # behind - one variable, not two that must be remembered together.
  # Extend this table when you move to a Kubernetes version it does not cover,
  # or set cluster_autoscaler_image_tag to override it outright.
  cluster_autoscaler_image_tags = {
    "1.33" = "v1.33.5"
    "1.34" = "v1.34.4"
    "1.35" = "v1.35.1"
    "1.36" = "v1.36.0"
  }

  cluster_autoscaler_image_tag = coalesce(
    var.cluster_autoscaler_image_tag,
    lookup(local.cluster_autoscaler_image_tags, var.kubernetes_version, "v${var.kubernetes_version}.0"),
  )

  # In-repo paths that Jenkins and Argo CD need. This project's files sit at the
  # ROOT of the Git repo (the structure the assignment prescribes), so
  # repo_path_prefix is "" and the paths below resolve to exactly that layout:
  # the Docker build context is Django/, the pipeline is Django/Jenkinsfile.
  # Nesting the project in a subdirectory only needs repo_path_prefix set.
  repo_prefix        = var.repo_path_prefix == "" ? "" : "${trimsuffix(var.repo_path_prefix, "/")}/"
  gitops_values_path = "${local.repo_prefix}charts/django-app/values.yaml"
  gitops_chart_path  = "${local.repo_prefix}charts/django-app"
  gitops_jenkinsfile = "${local.repo_prefix}Django/Jenkinsfile"
  gitops_app_context = "${local.repo_prefix}Django"
}
