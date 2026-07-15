# Makefile for the DevOps final project: a complete AWS environment built with
# Terraform (VPC, EKS, RDS, ECR), a Jenkins + Argo CD CI/CD loop and a
# Prometheus + Grafana monitoring stack. Run `make help` to list the targets.
#
# The project is account agnostic: the Terraform state bucket name is derived
# from the current AWS account id, so anyone can plug in their own credentials
# and deploy into their own account without editing a single file.
#
#   make bootstrap   first run, end to end   (backend -> infra -> platform)
#   make kubeconfig  point kubectl at the new cluster
#   make status      the three namespaces the assignment asks you to check
#   make destroy     tear it all down (do not skip this - the cluster bills hourly)
#
# CI/CD inputs (git_repo_url, github_username, github_token, ...) come from a
# terraform.tfvars file (copy terraform.tfvars.example) or TF_VAR_* env vars.

# Override on the command line, for example: make apply REGION=eu-central-1
PROJECT   ?= devops-fp
REGION    ?= us-west-2
CLUSTER   ?= $(PROJECT)-eks
RELEASE   ?= dealsbe
CHART     ?= charts/django-app

# Namespaces
JENKINS_NS    ?= jenkins
ARGOCD_NS     ?= argocd
MONITORING_NS ?= monitoring
APP_NS        ?= dealsbe
APP           ?= dealsbe

# The state bucket name is unique per account. The account id is resolved at
# recipe run time because it needs live AWS credentials.
BACKEND_CONFIG = -backend-config="bucket=$(PROJECT)-tfstate-$$(aws sts get-caller-identity --query Account --output text)" -backend-config="region=$(REGION)"
TF_VARS        = -var="aws_region=$(REGION)" -var="project=$(PROJECT)"

.DEFAULT_GOAL := help
.PHONY: help fmt validate lint init backend infra platform bootstrap plan apply destroy clean \
        db-only db-only-destroy db-endpoint db-password db-info \
        kubeconfig seed-image \
        jenkins-url jenkins-password jenkins-forward \
        argocd-url argocd-password argocd-forward argocd-app \
        grafana-password grafana-forward prometheus-forward \
        app-url status check

help: ## Show this help
	@grep -E '^[a-zA-Z_-]+:.*?## .*$$' $(MAKEFILE_LIST) | \
		awk 'BEGIN {FS = ":.*?## "}; {printf "  \033[36m%-18s\033[0m %s\n", $$1, $$2}'

# ---------------------------------------------------------------------------
# Terraform lifecycle
# ---------------------------------------------------------------------------
fmt: ## Format all Terraform files
	terraform fmt -recursive

validate: ## Validate the Terraform configuration without touching AWS
	terraform init -backend=false
	terraform validate

lint: validate ## Validate Terraform + lint both Helm charts (no AWS needed)
	helm lint charts/django-app
	helm lint modules/argo_cd/charts

init: ## Initialize Terraform against the remote backend
	terraform init $(BACKEND_CONFIG)

backend: ## Phase 1 (first run only): create the S3/DynamoDB backend and migrate state into it
	terraform init -backend=false
	terraform apply -target=module.s3_backend -auto-approve $(TF_VARS)
	terraform init -migrate-state -force-copy $(BACKEND_CONFIG)

infra: ## Phase 2: create the network + registry + cluster + database (VPC, ECR, EKS, RDS)
	terraform apply -auto-approve $(TF_VARS) \
		-target=module.vpc -target=module.ecr -target=module.eks -target=module.rds

platform: ## Phase 3: install the platform (StorageClass, metrics-server, autoscaler, Jenkins, Argo CD, monitoring)
	terraform apply -auto-approve $(TF_VARS)

bootstrap: backend infra platform ## First run: backend -> infra -> platform, end to end
	@echo ">> Bootstrap complete. Run 'make kubeconfig' then 'make status'."

plan: ## Show the execution plan (after bootstrap)
	terraform plan $(TF_VARS)

apply: ## Create/update everything in one shot (after the cluster exists)
	terraform apply $(TF_VARS)

# ---------------------------------------------------------------------------
# Database module
# ---------------------------------------------------------------------------
# Quick, cheap way to exercise the rds module on its own: uses a LOCAL state file
# (no S3 backend needed) and brings up only the VPC + database. Add DB_AURORA=true
# to build an Aurora cluster instead of a single instance.
#
# git_repo_url is required by the full config (jenkins/argo_cd) but those modules
# are NOT in this targeted graph, so a placeholder is passed and never used.
DB_ONLY_VARS = $(TF_VARS) -var="git_repo_url=https://example.com/placeholder.git" \
	$(if $(DB_AURORA),-var="db_use_aurora=$(DB_AURORA)")

db-only: ## Apply ONLY the VPC + rds module against a local state (no EKS/CI/CD)
	terraform init -backend=false
	terraform apply $(DB_ONLY_VARS) -target=module.vpc -target=module.rds

db-only-destroy: ## Destroy the db-only stack (local state)
	terraform destroy $(DB_ONLY_VARS) -target=module.rds -target=module.vpc

db-endpoint: ## Print the database endpoint and port
	@echo "$$(terraform output -raw db_endpoint):$$(terraform output -raw db_port)"

db-password: ## Print the generated database master password
	@terraform output -raw db_password; echo

db-info: ## Print the ready-to-run client connection command
	@terraform output -raw db_connection_command; echo

# ---------------------------------------------------------------------------
# Kubernetes / image
# ---------------------------------------------------------------------------
kubeconfig: ## Point kubectl at the cluster
	aws eks update-kubeconfig --name $(CLUSTER) --region $(REGION)

seed-image: ## Build & push the initial :latest image so Argo CD has something to pull
	./scripts/push-to-ecr.sh $(REGION) $(PROJECT)-ecr latest

# ---------------------------------------------------------------------------
# Access helpers
# ---------------------------------------------------------------------------
# The *-forward targets are the access path the assignment documents. They work
# whatever the Service type is, and need no public load balancer.
jenkins-forward: ## Jenkins on http://localhost:8080
	kubectl port-forward svc/jenkins 8080:8080 -n $(JENKINS_NS)

jenkins-url: ## Print the Jenkins LoadBalancer URL (if service type is LoadBalancer)
	@echo "http://$$(kubectl -n $(JENKINS_NS) get svc jenkins -o jsonpath='{.status.loadBalancer.ingress[0].hostname}')/"

jenkins-password: ## Print the Jenkins admin password
	@kubectl -n $(JENKINS_NS) get secret jenkins -o jsonpath='{.data.jenkins-admin-password}' | base64 -d; echo

argocd-forward: ## Argo CD on http://localhost:8081  (http, not https: the server runs in insecure mode behind the LB)
	kubectl port-forward svc/argocd-server 8081:443 -n $(ARGOCD_NS)

argocd-url: ## Print the Argo CD LoadBalancer URL
	@echo "http://$$(kubectl -n $(ARGOCD_NS) get svc argocd-server -o jsonpath='{.status.loadBalancer.ingress[0].hostname}')/"

argocd-password: ## Print the Argo CD initial admin password (user: admin)
	@kubectl -n $(ARGOCD_NS) get secret argocd-initial-admin-secret -o jsonpath='{.data.password}' | base64 -d; echo

argocd-app: ## Show the Argo CD Application sync/health status
	kubectl -n $(ARGOCD_NS) get application $(APP) -o wide

grafana-forward: ## Grafana on http://localhost:3000 (user: admin)
	kubectl port-forward svc/grafana 3000:80 -n $(MONITORING_NS)

grafana-password: ## Print the Grafana admin password
	@kubectl -n $(MONITORING_NS) get secret grafana -o jsonpath='{.data.admin-password}' | base64 -d; echo

prometheus-forward: ## Prometheus UI on http://localhost:9090
	kubectl port-forward svc/monitoring-kube-prometheus-prometheus 9090:9090 -n $(MONITORING_NS)

app-url: ## Print the Dealsbe app URL (once Argo CD has synced it)
	@echo "http://$$(kubectl -n $(APP_NS) get svc $(APP) -o jsonpath='{.status.loadBalancer.ingress[0].hostname}')/"

# ---------------------------------------------------------------------------
# Verification
# ---------------------------------------------------------------------------
status: ## Show everything across jenkins, argocd, monitoring and the app namespace
	@echo "== jenkins ==";    kubectl get all -n $(JENKINS_NS)
	@echo "== argocd ==";     kubectl get all -n $(ARGOCD_NS)
	@echo "== monitoring =="; kubectl get all -n $(MONITORING_NS)
	@echo "== $(APP_NS) ==";  kubectl get all -n $(APP_NS)
	@echo "== hpa ==";        kubectl get hpa -n $(APP_NS)

check: ## Quick health summary: nodes, autoscaling, app database connection
	@echo "== nodes =="; kubectl get nodes -o wide
	@echo "== node autoscaling =="; kubectl -n kube-system get deploy cluster-autoscaler-aws-cluster-autoscaler 2>/dev/null || \
		kubectl -n kube-system get deploy -l app.kubernetes.io/name=aws-cluster-autoscaler
	@echo "== pod autoscaling =="; kubectl get hpa -n $(APP_NS)
	@echo "== app -> database =="; kubectl -n $(APP_NS) exec deploy/$(APP) -- \
		python manage.py shell -c "from django.db import connection; connection.ensure_connection(); print('vendor:', connection.vendor, '| connected:', connection.is_usable())"

# ---------------------------------------------------------------------------
# Teardown  (mind the order: LoadBalancers before the VPC, backend last)
# ---------------------------------------------------------------------------
destroy: ## Destroy everything safely (prunes the app LB, then infra, then the backend)
	@echo ">> 1/3 Letting Argo CD prune the app (removes its LoadBalancer)..."
	-kubectl -n $(ARGOCD_NS) delete application $(APP) --ignore-not-found --wait --timeout=180s
	@echo ">> 2/3 Destroying platform + infrastructure (keeping the S3 backend)..."
	terraform destroy -auto-approve $(TF_VARS) \
		-target=module.jenkins -target=module.argo_cd -target=module.monitoring \
		-target=helm_release.metrics_server -target=helm_release.cluster_autoscaler \
		-target=kubernetes_secret.app_db -target=kubernetes_namespace.app \
		-target=kubernetes_storage_class.gp3 \
		-target=module.eks -target=module.rds -target=module.vpc -target=module.ecr
	@echo ">> 3/3 Destroying the S3/DynamoDB backend (state moved local first)..."
	terraform state pull > terraform.tfstate
	terraform init -reconfigure -backend=false -input=false
	terraform destroy -auto-approve $(TF_VARS)
	rm -f terraform.tfstate terraform.tfstate.backup
	@echo ">> Gone. The next deploy starts from 'make bootstrap' again (it recreates the backend)."

clean: ## Remove local Terraform working files
	rm -rf .terraform terraform.tfstate terraform.tfstate.backup
