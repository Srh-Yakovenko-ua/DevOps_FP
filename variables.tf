# ---------------------------------------------------------------------------
# Global
# ---------------------------------------------------------------------------
variable "aws_region" {
  description = "AWS region for all resources"
  type        = string
  default     = "us-west-2"
}

variable "project" {
  description = "Project name, used as a resource name prefix and in tags"
  type        = string
  default     = "devops-fp"
}

# ---------------------------------------------------------------------------
# Remote state backend
# ---------------------------------------------------------------------------
variable "state_bucket_name" {
  description = "S3 bucket for the Terraform state. Leave empty to derive a globally unique name from the account id."
  type        = string
  default     = ""
}

variable "lock_table_name" {
  description = "DynamoDB table name for state locking"
  type        = string
  default     = "terraform-locks"
}

# ---------------------------------------------------------------------------
# Network
# ---------------------------------------------------------------------------
variable "vpc_cidr_block" {
  description = "CIDR block for the VPC"
  type        = string
  default     = "10.0.0.0/16"
}

variable "public_subnet_cidrs" {
  description = "CIDR blocks for the public subnets, one per availability zone"
  type        = list(string)
  default     = ["10.0.1.0/24", "10.0.2.0/24", "10.0.3.0/24"]
}

variable "private_subnet_cidrs" {
  description = "CIDR blocks for the private subnets, one per availability zone"
  type        = list(string)
  default     = ["10.0.4.0/24", "10.0.5.0/24", "10.0.6.0/24"]
}

# ---------------------------------------------------------------------------
# ECR
# ---------------------------------------------------------------------------
variable "ecr_scan_on_push" {
  description = "Scan images for vulnerabilities on push"
  type        = bool
  default     = true
}

# ---------------------------------------------------------------------------
# EKS
# ---------------------------------------------------------------------------
# 1.34 is in standard support. Anything older than 1.33 has dropped into EKS
# extended support, which bills an extra hourly premium per cluster on top of
# the normal control-plane price - avoid it in a lab.
variable "kubernetes_version" {
  description = "Kubernetes control plane version for the EKS cluster (keep it in EKS standard support: extended support costs extra)"
  type        = string
  default     = "1.34"
}

variable "node_instance_types" {
  description = "EC2 instance types for the EKS worker nodes"
  type        = list(string)
  default     = ["t3.medium"]
}

variable "node_desired_size" {
  description = "Desired number of EKS worker nodes"
  type        = number
  default     = 2
}

variable "node_min_size" {
  description = "Minimum number of EKS worker nodes (also the Cluster Autoscaler's floor)"
  type        = number
  default     = 2
}

variable "node_max_size" {
  description = "Maximum number of EKS worker nodes (the headroom the Cluster Autoscaler may scale into)"
  type        = number
  default     = 4
}

# ---------------------------------------------------------------------------
# GitOps repository (the one Jenkins pushes to and Argo CD tracks)
# ---------------------------------------------------------------------------
# REQUIRED. The HTTPS URL of the Git repo that holds this project (Django/,
# charts/, modules/). Jenkins bumps charts/django-app/values.yaml here and Argo
# CD reconciles the cluster from it. Example:
#   https://github.com/<you>/DevOps_FP.git
variable "git_repo_url" {
  description = "HTTPS URL of the Git repo Jenkins pushes to and Argo CD tracks"
  type        = string
}

# "main" is the neutral default so a fork works unedited. This submission runs on
# the final-project branch, which terraform.tfvars.example sets explicitly -
# whatever branch holds the code is the branch Argo CD must track, so if you fork
# to a different one, say so there.
variable "gitops_branch" {
  description = "Branch the pipeline pushes to and Argo CD syncs from. Must be the branch that actually holds this code."
  type        = string
  default     = "main"
}

# Path of THIS project inside the repo. This project is submitted with its files
# at the repo ROOT (the structure the assignment prescribes), so the default is
# "". Set it only if you nest the project in a subdirectory.
variable "repo_path_prefix" {
  description = "Subdirectory of the project inside the Git repo (\"\" when the project is the repo root)"
  type        = string
  default     = ""
}

# ---------------------------------------------------------------------------
# GitHub credentials (used by Jenkins to push; optionally by Argo CD for a
# private repo). Prefer passing the token via the TF_VAR_github_token env var.
# ---------------------------------------------------------------------------
variable "github_username" {
  description = "GitHub username used by the pipeline to push the values bump"
  type        = string
  default     = ""
}

variable "github_token" {
  description = "GitHub Personal Access Token (repo scope). Set via TF_VAR_github_token."
  type        = string
  default     = ""
  sensitive   = true
}

variable "repo_private" {
  description = "Set true if the Git repo is private (Argo CD then gets a repository credential)"
  type        = bool
  default     = false
}

# ---------------------------------------------------------------------------
# Jenkins
# ---------------------------------------------------------------------------
variable "jenkins_namespace" {
  description = "Namespace Jenkins runs in"
  type        = string
  default     = "jenkins"
}

variable "jenkins_chart_version" {
  description = "Version of the jenkins/jenkins Helm chart"
  type        = string
  default     = "5.9.33"
}

variable "jenkins_service_type" {
  description = "Service type for the Jenkins UI (LoadBalancer / NodePort / ClusterIP)"
  type        = string
  default     = "LoadBalancer"
}

variable "jenkins_admin_user" {
  description = "Jenkins admin username"
  type        = string
  default     = "admin"
}

variable "jenkins_admin_password" {
  description = "Jenkins admin password. Empty = chart generates a random one (read it from the jenkins secret)."
  type        = string
  default     = ""
  sensitive   = true
}

# ---------------------------------------------------------------------------
# Argo CD
# ---------------------------------------------------------------------------
variable "argocd_namespace" {
  description = "Namespace Argo CD runs in"
  type        = string
  default     = "argocd"
}

variable "argocd_chart_version" {
  description = "Version of the argo/argo-cd Helm chart"
  type        = string
  default     = "10.1.3"
}

variable "argocd_service_type" {
  description = "Service type for the Argo CD server UI/API"
  type        = string
  default     = "LoadBalancer"
}

variable "app_namespace" {
  description = "Namespace the Dealsbe application is deployed into by Argo CD"
  type        = string
  default     = "dealsbe"
}

# ---------------------------------------------------------------------------
# Monitoring (modules/monitoring): Prometheus + Grafana
# ---------------------------------------------------------------------------
variable "monitoring_namespace" {
  description = "Namespace Prometheus and Grafana run in"
  type        = string
  default     = "monitoring"
}

variable "kube_prometheus_stack_chart_version" {
  description = "Version of the prometheus-community/kube-prometheus-stack Helm chart (Prometheus + Grafana + Alertmanager + exporters)"
  type        = string
  default     = "87.16.1"
}

variable "grafana_service_type" {
  description = "Service type for Grafana. ClusterIP keeps it private (reach it with kubectl port-forward); LoadBalancer gives it a public URL."
  type        = string
  default     = "ClusterIP"
}

variable "grafana_admin_user" {
  description = "Grafana admin username"
  type        = string
  default     = "admin"
}

variable "grafana_admin_password" {
  description = "Grafana admin password. Empty = the chart generates a random one (read it with `make grafana-password`)."
  type        = string
  default     = ""
  sensitive   = true
}

variable "prometheus_retention" {
  description = "How long Prometheus keeps scraped metrics"
  type        = string
  default     = "7d"
}

variable "prometheus_storage_size" {
  description = "Size of the Prometheus EBS volume"
  type        = string
  default     = "20Gi"
}

variable "grafana_storage_size" {
  description = "Size of the Grafana EBS volume (holds dashboards you create in the UI)"
  type        = string
  default     = "5Gi"
}

# ---------------------------------------------------------------------------
# Cluster platform add-ons
# ---------------------------------------------------------------------------
variable "metrics_server_chart_version" {
  description = "Version of the metrics-server Helm chart. Empty installs the latest."
  type        = string
  default     = ""
}

variable "enable_cluster_autoscaler" {
  description = "Install the Cluster Autoscaler, which adds/removes worker nodes when pods cannot be scheduled. Pairs with the app's HPA (pod-level autoscaling)."
  type        = bool
  default     = true
}

variable "cluster_autoscaler_chart_version" {
  description = "Version of the autoscaler/cluster-autoscaler Helm chart"
  type        = string
  default     = "9.58.0"
}

# The Cluster Autoscaler tracks Kubernetes minor-for-minor: a 1.34 cluster wants
# a v1.34.x autoscaler. Leave this null and locals.tf derives the right tag from
# kubernetes_version, so the two can never drift apart by accident. Set it only
# to pin a specific patch, or to cover a Kubernetes version newer than the table
# in locals.tf.
variable "cluster_autoscaler_image_tag" {
  description = "Cluster Autoscaler image tag. Null derives it from kubernetes_version (recommended)."
  type        = string
  default     = null
}

# ---------------------------------------------------------------------------
# Application wiring
# ---------------------------------------------------------------------------
variable "app_use_rds" {
  description = "Point the Django app at the RDS database this project creates. Terraform writes the credentials into a Kubernetes Secret and Argo CD tells the chart to use it. Set false to leave the app on its built-in SQLite."
  type        = bool
  default     = true
}

variable "app_secret_name" {
  description = "Name of the Kubernetes Secret holding the Django SECRET_KEY and, when app_use_rds is on, the database credentials"
  type        = string
  default     = "dealsbe-app"
}

variable "app_django_secret_key" {
  description = "Django SECRET_KEY for the deployed app. Empty makes Terraform generate a strong random one."
  type        = string
  default     = ""
  sensitive   = true
}

# ---------------------------------------------------------------------------
# Database (modules/rds)
# ---------------------------------------------------------------------------
# These are thin pass-throughs to the reusable rds module. The module accepts
# many more inputs (see modules/rds/variables.tf and the README); the root
# exposes the ones you usually change. Switch engine or size here and the module
# derives the right parameter group family, port and defaults automatically.
variable "db_use_aurora" {
  description = "true builds an Aurora cluster, false a single RDS instance. Same module either way."
  type        = bool
  default     = false
}

variable "db_identifier" {
  description = "Base name for the database and its subnet/security/parameter groups"
  type        = string
  default     = "dealsbe-db"
}

variable "db_engine" {
  description = "Database engine: \"postgres\" or \"mysql\""
  type        = string
  default     = "postgres"
}

variable "db_engine_version" {
  description = "Engine major version (for example \"16\" for postgres, \"8.0\" for mysql)"
  type        = string
  default     = "16"
}

variable "db_instance_class" {
  description = "Instance class. Null lets the module pick db.t3.micro (RDS) / db.t3.medium (Aurora)."
  type        = string
  default     = null
}

variable "db_name" {
  description = "Name of the initial database created inside the engine"
  type        = string
  default     = "dealsbe"
}

variable "db_username" {
  description = "Master user name"
  type        = string
  default     = "dbadmin"
}

variable "db_password" {
  description = "Master password. Null makes the module generate a strong random one (read it from the db_password output)."
  type        = string
  default     = null
  sensitive   = true
}

variable "db_multi_az" {
  description = "Plain RDS only: run a standby in a second AZ"
  type        = bool
  default     = false
}

# Null lets the module pick a list that matches db_engine (PostgreSQL and MySQL
# have different parameter names, and a parameter group rejects names its engine
# does not have). Set this only to tune the database yourself.
variable "db_parameters" {
  description = "Parameters written into the database's parameter group. Null uses the module's per-engine defaults."
  type = list(object({
    name         = string
    value        = string
    apply_method = optional(string, "immediate")
  }))
  default = null
}

variable "db_aurora_instance_count" {
  description = "Aurora only: number of cluster members (1 writer, 2+ adds read replicas)"
  type        = number
  default     = 1
}
