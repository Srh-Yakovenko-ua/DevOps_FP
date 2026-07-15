# Root module: wires every module of the final project together.
#
#   s3_backend -> remote state (S3 + DynamoDB)
#   vpc        -> the network everything else lives in
#   ecr        -> registry for the Dealsbe image
#   eks        -> the Kubernetes cluster
#   rds        -> the application database (plain RDS or Aurora)
#   jenkins    -> CI  (build the image, push to ECR, bump Git)
#   argo_cd    -> CD  (sync the cluster from Git)
#   monitoring -> Prometheus + Grafana
#
# The infrastructure modules (s3-backend, vpc, ecr, eks, rds) have sensible
# defaults; the platform modules (jenkins, argo_cd, monitoring) only require
# git_repo_url. See the README for the phased bootstrap that brings the cluster
# up before installing the platform tools on top of it.

# Remote state storage: S3 bucket plus a DynamoDB table for locking.
module "s3_backend" {
  source      = "./modules/s3-backend"
  bucket_name = local.state_bucket_name
  table_name  = var.lock_table_name
}

# Network layer: VPC with public and private subnets across the region AZs.
# The cluster name is passed so the subnets get tagged for EKS load balancer
# discovery. This is the same VPC the EKS cluster and the database run in.
module "vpc" {
  source             = "./modules/vpc"
  vpc_name           = "${var.project}-vpc"
  vpc_cidr_block     = var.vpc_cidr_block
  public_subnets     = var.public_subnet_cidrs
  private_subnets    = var.private_subnet_cidrs
  availability_zones = local.azs
  cluster_name       = local.cluster_name
}

# Container registry for the Django Docker image.
module "ecr" {
  source       = "./modules/ecr"
  ecr_name     = "${var.project}-ecr"
  scan_on_push = var.ecr_scan_on_push
}

# Kubernetes cluster (EKS) running inside the VPC above. The control plane
# spans every subnet; the worker nodes run in the private subnets and reach
# the internet through the VPC's NAT Gateway.
module "eks" {
  source     = "./modules/eks"
  aws_region = var.aws_region

  cluster_name       = local.cluster_name
  kubernetes_version = var.kubernetes_version

  subnet_ids      = concat(module.vpc.public_subnet_ids, module.vpc.private_subnet_ids)
  node_subnet_ids = module.vpc.private_subnet_ids

  node_instance_types = var.node_instance_types
  node_desired_size   = var.node_desired_size
  node_min_size       = var.node_min_size
  node_max_size       = var.node_max_size

  # Tag the node group's Auto Scaling group so the Cluster Autoscaler can
  # discover it (see platform.tf).
  tag_asg_for_cluster_autoscaler = var.enable_cluster_autoscaler
}

# ---------------------------------------------------------------------------
# Database: the reusable rds module
# ---------------------------------------------------------------------------
# One module, two shapes: use_aurora=false builds a single aws_db_instance,
# use_aurora=true builds an aws_rds_cluster with members. It lives in the VPC's
# private subnets and only accepts traffic from inside the VPC (the EKS pods),
# so the Django app reaches it without any public endpoint. It depends on
# nothing in the cluster, so `terraform apply -target=module.rds` brings it up
# on its own (see `make db-only`).
module "rds" {
  source = "./modules/rds"

  use_aurora     = var.db_use_aurora
  identifier     = var.db_identifier
  engine         = var.db_engine
  engine_version = var.db_engine_version
  instance_class = var.db_instance_class

  database_name   = var.db_name
  master_username = var.db_username
  master_password = var.db_password

  multi_az              = var.db_multi_az
  aurora_instance_count = var.db_aurora_instance_count

  # Null lets the module choose parameters that match the engine.
  parameters = var.db_parameters

  # Network: private subnets of the shared VPC, reachable only from inside it.
  vpc_id              = module.vpc.vpc_id
  subnet_ids          = module.vpc.private_subnet_ids
  allowed_cidr_blocks = [var.vpc_cidr_block]

  tags = local.common_tags
}

# ---------------------------------------------------------------------------
# CI: Jenkins (build + push to ECR + bump Git)
# ---------------------------------------------------------------------------
# Installed with Helm, configured as code. Its build agents assume an IRSA role
# to push images to the ECR repository above. The pipeline it creates pushes a
# values bump back to Git, which Argo CD (below) then reconciles.
module "jenkins" {
  source = "./modules/jenkins"
  providers = {
    aws        = aws
    helm       = helm
    kubernetes = kubernetes
  }

  namespace     = var.jenkins_namespace
  chart_version = var.jenkins_chart_version
  service_type  = var.jenkins_service_type
  storage_class = kubernetes_storage_class.gp3.metadata[0].name

  aws_region         = var.aws_region
  account_id         = data.aws_caller_identity.current.account_id
  ecr_repository_url = module.ecr.repository_url
  ecr_repository_arn = module.ecr.repository_arn
  oidc_provider_arn  = module.eks.oidc_provider_arn
  oidc_provider_url  = module.eks.oidc_provider_url

  git_repo_url     = var.git_repo_url
  gitops_branch    = var.gitops_branch
  jenkinsfile_path = local.gitops_jenkinsfile
  values_path      = local.gitops_values_path
  app_context_path = local.gitops_app_context

  github_username = var.github_username
  github_token    = var.github_token
  admin_user      = var.jenkins_admin_user
  admin_password  = var.jenkins_admin_password

  depends_on = [module.eks, kubernetes_storage_class.gp3]
}

# ---------------------------------------------------------------------------
# CD: Argo CD (GitOps sync of the Dealsbe chart)
# ---------------------------------------------------------------------------
# app_helm_parameters are injected into the Argo CD Application at render time.
# image.repository is always injected (so values.yaml in Git only carries the
# tag Jenkins bumps); the database parameters are added when app_use_rds is on,
# and point the chart at the Secret app.tf writes - the password itself never
# travels through a Helm parameter or the Application manifest.
module "argo_cd" {
  source = "./modules/argo_cd"
  providers = {
    helm       = helm
    kubernetes = kubernetes
  }

  namespace           = var.argocd_namespace
  chart_version       = var.argocd_chart_version
  server_service_type = var.argocd_service_type

  git_repo_url       = var.git_repo_url
  gitops_branch      = var.gitops_branch
  argo_chart_path    = local.gitops_chart_path
  app_namespace      = var.app_namespace
  ecr_repository_url = module.ecr.repository_url

  app_helm_parameters = local.app_helm_parameters

  repo_private    = var.repo_private
  github_username = var.github_username
  github_token    = var.github_token

  depends_on = [module.eks, kubernetes_secret.app]
}

# ---------------------------------------------------------------------------
# Monitoring: Prometheus + Grafana (kube-prometheus-stack)
# ---------------------------------------------------------------------------
# Prometheus scrapes the cluster (nodes, kubelet/cAdvisor, kube-state-metrics)
# and Grafana renders it, including a Dealsbe dashboard shipped with the module
# that shows the app's pod count, CPU/memory and HPA behaviour.
module "monitoring" {
  source = "./modules/monitoring"
  providers = {
    helm       = helm
    kubernetes = kubernetes
  }

  namespace     = var.monitoring_namespace
  chart_version = var.kube_prometheus_stack_chart_version
  storage_class = kubernetes_storage_class.gp3.metadata[0].name

  grafana_service_type   = var.grafana_service_type
  grafana_admin_user     = var.grafana_admin_user
  grafana_admin_password = var.grafana_admin_password
  grafana_storage_size   = var.grafana_storage_size

  prometheus_retention    = var.prometheus_retention
  prometheus_storage_size = var.prometheus_storage_size

  app_namespace = var.app_namespace

  depends_on = [module.eks, kubernetes_storage_class.gp3]
}
