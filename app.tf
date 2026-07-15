# Application wiring: the namespace Argo CD deploys Dealsbe into, and the Secret
# that connects the app to the RDS database this project creates.
#
# Why a Secret and not the chart's ConfigMap: the database password and the
# Django SECRET_KEY are credentials. A ConfigMap is world-readable to anything
# that can list ConfigMaps in the namespace, is dumped in plain text by
# `kubectl get cm -o yaml`, and would end up committed in values.yaml. Argo CD
# is told the Secret's NAME only (a Helm parameter, visible in the Application
# manifest); the values themselves never leave Terraform state and the Secret.

# Django SECRET_KEY. Generated unless the caller pins one, so a fresh deploy
# never runs on the insecure default baked into settings.py.
resource "random_password" "django_secret_key" {
  count = var.app_use_rds && var.app_django_secret_key == "" ? 1 : 0

  length           = 50
  special          = true
  override_special = "!@#%^&*()-_=+[]{}<>?"
}

locals {
  django_secret_key = var.app_django_secret_key != "" ? var.app_django_secret_key : try(random_password.django_secret_key[0].result, null)

  # Helm parameters Argo CD injects into the django-app chart at sync time.
  # These flip the app off SQLite and attach the Secret below. Everything else
  # (the image tag) stays in Git where the Jenkins pipeline can bump it.
  app_helm_parameters = var.app_use_rds ? [
    {
      name  = "config.USE_SQLITE"
      value = "0"
    },
    {
      name  = "database.existingSecret"
      value = var.app_secret_name
    },
  ] : []
}

# The application namespace. Argo CD would create it on first sync
# (CreateNamespace=true), but the Secret has to exist before the pods start, so
# Terraform owns it. Argo CD then simply deploys into it.
resource "kubernetes_namespace" "app" {
  count = var.app_use_rds ? 1 : 0

  metadata {
    name = var.app_namespace
    labels = {
      "app.kubernetes.io/part-of" = "dealsbe"
    }
  }

  depends_on = [module.eks]
}

# Database credentials + Django SECRET_KEY, read straight out of the rds
# module's outputs. The chart mounts this with envFrom, after the ConfigMap, so
# these keys win over any placeholder the ConfigMap carries.
resource "kubernetes_secret" "app_db" {
  count = var.app_use_rds ? 1 : 0

  metadata {
    name      = var.app_secret_name
    namespace = kubernetes_namespace.app[0].metadata[0].name
    labels = {
      "app.kubernetes.io/part-of" = "dealsbe"
    }
  }

  type = "Opaque"

  data = {
    POSTGRES_HOST     = module.rds.endpoint
    POSTGRES_PORT     = tostring(module.rds.port)
    POSTGRES_DB       = module.rds.database_name
    POSTGRES_USER     = module.rds.master_username
    POSTGRES_PASSWORD = module.rds.master_password
    SECRET_KEY        = local.django_secret_key
  }
}
