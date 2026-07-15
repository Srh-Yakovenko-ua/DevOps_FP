# Application wiring: the namespace Argo CD deploys Dealsbe into, and the Secret
# that carries everything the app must not read from Git - its Django SECRET_KEY
# and, when app_use_rds is on, the RDS connection details.
#
# Why a Secret and not the chart's ConfigMap: these are credentials. A ConfigMap
# is plain text in Git, is readable by anything that can list ConfigMaps in the
# namespace, and is dumped verbatim by `kubectl get cm -o yaml`. Argo CD is told
# the Secret's NAME only (a Helm parameter, visible in the Application manifest);
# the values themselves never leave Terraform state and the Secret.

# Django SECRET_KEY. Generated unless the caller pins one - and generated
# regardless of app_use_rds, because settings.py otherwise falls back to the
# insecure placeholder committed in this repo, and the app is published through
# a public LoadBalancer. Anyone reading the repo could forge session cookies and
# password-reset tokens.
resource "random_password" "django_secret_key" {
  count = var.app_django_secret_key == "" ? 1 : 0

  length           = 50
  special          = true
  override_special = "!@#%^&*()-_=+[]{}<>?"
}

locals {
  django_secret_key = var.app_django_secret_key != "" ? var.app_django_secret_key : random_password.django_secret_key[0].result

  # The database half of the Secret. Empty when the app stays on SQLite, so the
  # Secret then carries the SECRET_KEY alone.
  app_db_secret_data = var.app_use_rds ? {
    POSTGRES_HOST     = module.rds.endpoint
    POSTGRES_PORT     = tostring(module.rds.port)
    POSTGRES_DB       = module.rds.database_name
    POSTGRES_USER     = module.rds.master_username
    POSTGRES_PASSWORD = module.rds.master_password
  } : {}

  # Helm parameters Argo CD injects into the django-app chart at sync time. The
  # Secret is always attached (it always holds the SECRET_KEY); USE_SQLITE is
  # only flipped when there is a real database to point at. Everything else (the
  # image tag) stays in Git, where the Jenkins pipeline can bump it.
  app_helm_parameters = concat(
    [{
      name  = "database.existingSecret"
      value = var.app_secret_name
    }],
    var.app_use_rds ? [{
      name  = "config.USE_SQLITE"
      value = "0"
    }] : [],
  )
}

# The application namespace. Argo CD would create it on first sync
# (CreateNamespace=true), but the Secret has to exist before the pods start, so
# Terraform owns it. Argo CD then simply deploys into it.
resource "kubernetes_namespace" "app" {
  metadata {
    name = var.app_namespace
    labels = {
      "app.kubernetes.io/part-of" = "dealsbe"
    }
  }

  depends_on = [module.eks]
}

# The app's secrets. Database values are read straight out of the rds module's
# outputs. The chart mounts this with envFrom, after the ConfigMap, so these
# keys win over any placeholder the ConfigMap carries.
resource "kubernetes_secret" "app" {
  metadata {
    name      = var.app_secret_name
    namespace = kubernetes_namespace.app.metadata[0].name
    labels = {
      "app.kubernetes.io/part-of" = "dealsbe"
    }
  }

  type = "Opaque"

  data = merge(
    { SECRET_KEY = local.django_secret_key },
    local.app_db_secret_data,
  )
}
