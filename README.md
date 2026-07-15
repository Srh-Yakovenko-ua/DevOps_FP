# DevOps final project — Dealsbe on AWS

A complete, production-shaped AWS environment built entirely with Terraform: a
private network, a Kubernetes cluster, a managed database, a container
registry, a Jenkins → Argo CD CI/CD loop, and a Prometheus + Grafana monitoring
stack — with the [Dealsbe](https://dealsbe.com/) application deployed on top and
autoscaling at both the pod and the node level.

> **Nothing here is hard-coded to an account.** The Terraform state bucket name
> is derived from whatever AWS account you authenticate as, the availability
> zones are read from whatever region you pick, and every credential comes from
> a variable. Plug in your own AWS keys, set one variable (`git_repo_url`), and
> `make bootstrap` builds the whole thing from nothing.

**About the application.** [Dealsbe](https://dealsbe.com/) is a curated directory
of AI tools for real work: it catalogs AI products across categories (writing,
design, coding, video, research, marketing) and lets founders, marketers,
developers and creators search them, save favorites and follow new additions.
Here it is a Django app, packaged as `charts/django-app`, storing its data in the
PostgreSQL database the `rds` module provisions.

## Table of contents

1. [Architecture](#architecture)
2. [Project structure](#project-structure)
3. [Prerequisites](#prerequisites)
4. [Step 1 — prepare the environment](#step-1--prepare-the-environment)
5. [Step 2 — deploy the infrastructure](#step-2--deploy-the-infrastructure)
6. [Step 3 — check availability](#step-3--check-availability)
7. [Step 4 — monitoring and metrics](#step-4--monitoring-and-metrics)
8. [Security](#security)
9. [The CI/CD loop](#the-cicd-loop)
10. [Autoscaling](#autoscaling)
11. [The database module](#the-database-module)
12. [Local development](#local-development)
13. [Configuration reference](#configuration-reference)
14. [Teardown](#teardown)
15. [How grading maps to this repo](#how-grading-maps-to-this-repo)

## Architecture

Everything lives inside one VPC. Only two things are reachable from the
internet — the load balancers and the Kubernetes API — and everything that
holds data or runs code sits in private subnets.

```mermaid
flowchart TB
    dev["Developer<br/>git push"] --> gh["GitHub repo<br/>(Django/, charts/, modules/)"]

    subgraph aws["AWS account · one VPC (10.0.0.0/16) · 3 AZs"]
        subgraph public["Public subnets"]
            lb["Load Balancers<br/>app · Jenkins · Argo CD"]
            nat["NAT Gateway"]
        end

        subgraph private["Private subnets"]
            subgraph eks["EKS cluster — managed node group (2→4 nodes)"]
                app["dealsbe ns<br/>Django pods + HPA (2→6)"]
                jenkins["jenkins ns<br/>controller + Kaniko agents"]
                argo["argocd ns<br/>Argo CD"]
                mon["monitoring ns<br/>Prometheus + Grafana"]
                ca["kube-system<br/>Cluster Autoscaler + metrics-server"]
            end
            rds[("RDS PostgreSQL<br/>no public endpoint")]
        end

        ecr["ECR<br/>container images"]
        s3[("S3 + DynamoDB<br/>Terraform state + lock")]
    end

    gh -- "poll SCM" --> jenkins
    jenkins -- "1. Kaniko build<br/>push image (IRSA)" --> ecr
    jenkins -- "2. bump image.tag<br/>[skip ci]" --> gh
    gh -- "3. detect drift" --> argo
    argo -- "4. sync" --> app
    app -- "5432, VPC-internal only" --> rds
    ecr -- "kubelet pulls" --> app
    mon -. "scrape" .-> app
    mon -. "scrape" .-> eks
    ca -- "scale nodes" --> eks
    lb --> app
    private --> nat --> lb
```

| Component | Module | What it is |
|-----------|--------|------------|
| Remote state | `modules/s3-backend` | S3 bucket (versioned, encrypted, public access blocked) + DynamoDB lock table |
| Network | `modules/vpc` | VPC, 3 public + 3 private subnets, IGW, NAT Gateway, route tables |
| Registry | `modules/ecr` | ECR repository with scan-on-push and a lifecycle policy |
| Cluster | `modules/eks` | EKS control plane, managed node group, IAM, OIDC/IRSA, EBS CSI driver |
| Database | `modules/rds` | RDS **or** Aurora (one `use_aurora` flag), subnet group, security group, parameter group |
| CI | `modules/jenkins` | Jenkins via Helm, configured as code (JCasC) |
| CD | `modules/argo_cd` | Argo CD via Helm + an app-of-apps chart declaring the Dealsbe Application |
| Monitoring | `modules/monitoring` | kube-prometheus-stack: Prometheus, Grafana, Alertmanager, kube-state-metrics, node-exporter |

## Project structure

```
.
├── main.tf                  # Wires every module together
├── backend.tf               # Remote state (S3 + DynamoDB)
├── outputs.tf               # Aggregated outputs from all modules
├── variables.tf             # Every input, typed and documented
├── locals.tf                # Tags, AZs, account-derived names, in-repo paths
├── provider.tf              # aws + kubernetes + helm (exec auth to EKS)
├── versions.tf              # Terraform + provider pins
├── platform.tf              # gp3 StorageClass, metrics-server, Cluster Autoscaler
├── app.tf                   # App namespace + the Secret that connects it to RDS
├── Makefile                 # Bootstrap, access helpers, safe teardown
├── terraform.tfvars.example
│
├── modules/
│   ├── s3-backend/          # s3.tf · dynamodb.tf · variables.tf · outputs.tf
│   ├── vpc/                 # vpc.tf · routes.tf · variables.tf · outputs.tf
│   ├── ecr/                 # ecr.tf · variables.tf · outputs.tf
│   ├── eks/                 # eks.tf · aws_ebs_csi_driver.tf · iam.tf · oidc.tf · variables.tf · outputs.tf
│   ├── rds/                 # rds.tf · aurora.tf · shared.tf · variables.tf · outputs.tf
│   ├── jenkins/             # jenkins.tf · providers.tf · values.yaml · variables.tf · outputs.tf
│   ├── argo_cd/             # jenkins.tf · providers.tf · values.yaml · variables.tf · outputs.tf
│   │   └── charts/          #   app-of-apps: Chart.yaml · values.yaml
│   │       └── templates/   #   application.yaml · repository.yaml
│   └── monitoring/          # monitoring.tf · providers.tf · values.yaml · variables.tf · outputs.tf
│       └── dashboards/      #   dealsbe.json (shipped as code, not clicked in the UI)
│
├── charts/
│   └── django-app/          # The Dealsbe chart
│       ├── Chart.yaml
│       ├── values.yaml      # ConfigMap env vars, image, HPA, resources
│       └── templates/       # deployment · service · configmap · hpa · ingress · serviceaccount
│
├── Django/                  # The application and its build
│   ├── app/                 #   Django source (config/, manage.py, requirements.txt, entrypoint.sh)
│   ├── Dockerfile           #   build context is this folder
│   ├── Jenkinsfile          #   the CI/CD pipeline
│   └── docker-compose.yaml  #   local dev: the same image against a local Postgres
│
└── scripts/
    └── push-to-ecr.sh       # Seed the first :latest image
```

> **A note on `modules/argo_cd/jenkins.tf`.** The file holds the Argo CD
> resources; the name matches the structure the assignment prescribes.
> Terraform loads every `.tf` file in a module regardless of its name, so this
> is purely structural parity.

## Prerequisites

| Tool | Why | Check |
|------|-----|-------|
| Terraform ≥ 1.5 | builds everything | `terraform version` |
| AWS CLI v2 | credentials + `kubeconfig` + resolving the state bucket name | `aws sts get-caller-identity` |
| kubectl | inspecting the cluster | `kubectl version --client` |
| make | every command below is a make target | `make --version` |
| git | cloning, and the pipeline pushes here | `git --version` |
| helm | linting the charts locally (optional) | `helm version` |
| docker | seeding the first image (optional) | `docker --version` |

You also need a **GitHub Personal Access Token** with `repo` (Contents:
read/write) scope — Jenkins pushes the image-tag bump back to Git with it.

**Cost warning.** This stack bills by the hour: an EKS control plane, 2+ EC2
nodes, an RDS instance, a NAT Gateway and up to three load balancers. Do not
leave it running. [Tear it down](#teardown) the moment you are done.

## Step 1 — prepare the environment

```bash
# 1. Authenticate. Everything below derives from whichever account this returns.
aws configure
aws sts get-caller-identity

# 2. Fill in the one required variable (and the GitHub credentials).
cp terraform.tfvars.example terraform.tfvars
$EDITOR terraform.tfvars          # set git_repo_url to YOUR fork
export TF_VAR_github_token=ghp_xxx   # never commit this

# 3. Sanity-check the configuration without touching AWS.
make lint      # terraform init -backend=false && validate && helm lint both charts
```

`make lint` needs no AWS account and no network beyond the provider download —
it is the fastest way to confirm the checkout is intact.

## Step 2 — deploy the infrastructure

```bash
make bootstrap
```

That is the whole deploy. It takes roughly **20–25 minutes**, most of it EKS and
RDS. It runs three phases, and the phases exist for a real reason:

```
make backend    # 1. Create the S3 bucket + DynamoDB table, then migrate state into them.
make infra      # 2. terraform apply -target=… VPC, ECR, EKS, RDS      (~15 min)
make platform   # 3. terraform apply — StorageClass, metrics-server, Cluster Autoscaler,
                #    Jenkins, Argo CD, Prometheus + Grafana
```

> **Why phased?** The `kubernetes` and `helm` providers are configured from the
> EKS cluster's endpoint and CA certificate. On the very first run those values
> do not exist yet, and Terraform cannot configure a provider from an unknown
> value. Phase 2 brings the cluster into existence; by phase 3 the endpoint is
> known and the providers configure cleanly. **After the first run this is all
> behind you** — a plain `terraform apply` (`make apply`) reconciles everything
> in one shot.

Then point `kubectl` at the new cluster:

```bash
make kubeconfig      # aws eks update-kubeconfig --name devops-fp-eks --region us-west-2
```

### Seeding the first image

Argo CD syncs immediately, but ECR is empty until Jenkins has built something,
so the first pods sit in `ImagePullBackOff`. Either run the Jenkins job once
(`make jenkins-forward`, open the `dealsbe-cicd` job, **Build Now**) or push a
seed image yourself:

```bash
make seed-image      # builds Django/ and pushes :latest to your ECR
```

## Step 3 — check availability

Check the resources are up:

```bash
kubectl get all -n jenkins
kubectl get all -n argocd
kubectl get all -n monitoring
```

or all of them at once, plus the app and its HPA:

```bash
make status
```

Reach the UIs. Port-forwarding works regardless of Service type and needs no
public load balancer:

```bash
# Jenkins -> http://localhost:8080
kubectl port-forward svc/jenkins 8080:8080 -n jenkins
make jenkins-password      # the admin password (user: admin)

# Argo CD -> http://localhost:8081
kubectl port-forward svc/argocd-server 8081:443 -n argocd
make argocd-password       # the initial admin password (user: admin)
```

> **Argo CD is `http://localhost:8081`, not `https://`.** The server runs in
> `insecure` mode (TLS is terminated at the load balancer in front of it), so
> port 443 of the Service carries plain HTTP. Hitting it with `https://` fails
> the TLS handshake — this is configuration, not a fault.

Jenkins and Argo CD are also exposed as `LoadBalancer` Services by default, so
you can skip port-forwarding entirely:

```bash
make jenkins-url
make argocd-url
make app-url        # the Dealsbe application itself
```

Open the app URL: the landing page reports the pod serving it and its **live
database connection status**, which is the quickest end-to-end proof that the
app, the cluster and RDS are all wired together.

## Step 4 — monitoring and metrics

```bash
# Grafana -> http://localhost:3000
kubectl port-forward svc/grafana 3000:80 -n monitoring
make grafana-password      # the admin password (user: admin)
```

Grafana arrives with the datasource already wired to Prometheus and dashboards
already loaded — there is nothing to configure by hand:

* **`Dealsbe - Application`** — shipped with this repo as
  `modules/monitoring/dashboards/dealsbe.json` and installed as a ConfigMap that
  Grafana's sidecar imports. Ready pods, HPA current/desired/min/max replicas,
  CPU and memory per pod, container restarts, and CPU utilisation against the
  HPA's target.
* **The standard Kubernetes set** — cluster, node, namespace and workload
  dashboards that ship with kube-prometheus-stack.

Prometheus itself, if you want to run raw queries:

```bash
kubectl port-forward svc/monitoring-kube-prometheus-prometheus 9090:9090 -n monitoring
```

Its **Status → Targets** page should show the API server, CoreDNS, the kubelets,
node-exporter and kube-state-metrics all `UP`.

> **On the scheduler / controller-manager / etcd targets:** they are switched
> off on purpose in `modules/monitoring/values.yaml`. EKS runs the control plane
> on AWS's side of the fence, and those components have no endpoint you can
> reach; kube-proxy binds its metrics to localhost. Leaving them enabled would
> produce targets that are permanently red and alerts that never clear. This is
> expected on a managed cluster, not a gap in the setup.

### Seeing autoscaling actually happen

```bash
# Watch from one terminal
kubectl get hpa -n dealsbe -w
kubectl get pods -n dealsbe -w
kubectl get nodes -w

# Generate load from another
kubectl run load --rm -it --image=busybox:1.36 --restart=Never -n dealsbe -- \
  /bin/sh -c "while true; do wget -q -O- http://dealsbe/; done"
```

CPU climbs past 70%, the HPA adds pods (up to 6), and if those pods outgrow the
two nodes, the Cluster Autoscaler adds nodes (up to 4). The
`Dealsbe - Application` dashboard shows the whole sequence.

## Security

Worth stating explicitly, since it is 20 of the 100 points.

**Network (VPC)**
* Everything that runs code or holds data is in **private subnets** — worker
  nodes and the RDS instance included. They reach the internet only outbound,
  through a NAT Gateway.
* **The database has no public endpoint** (`publicly_accessible = false`) and
  its security group opens **only** the engine port (5432), **only** to the VPC
  CIDR. Nothing outside the VPC can even attempt a connection.
* Public subnets carry nothing but the NAT Gateway and the load balancers.
* Subnets are tagged (`kubernetes.io/role/elb`, `internal-elb`) so EKS places
  internet-facing and internal load balancers correctly rather than guessing.

**Identity (IAM)**
* Every in-cluster component that talks to AWS uses **IRSA** — a role assumed
  via the cluster's OIDC provider with a short-lived web identity token. There
  is **not a single static access key** anywhere in this project.
* Policies are scoped. The Jenkins agent's ECR policy grants
  `GetAuthorizationToken` on `*` (the API accepts nothing narrower) but every
  push/pull action only on **this project's repository ARN**. The Cluster
  Autoscaler can read scaling state account-wide, but `SetDesiredCapacity` and
  `TerminateInstanceInAutoScalingGroup` are conditioned on
  `aws:ResourceTag/k8s.io/cluster-autoscaler/<cluster> = owned` — it cannot
  touch another cluster's nodes.
* The EKS cluster uses `API_AND_CONFIG_MAP` auth with the creator bootstrapped
  as admin, rather than hand-editing `aws-auth`.

**Secrets**
* The database password and the Django `SECRET_KEY` live in a **Kubernetes
  Secret** that Terraform writes from the `rds` module's outputs (`app.tf`).
  They are never in `values.yaml`, never in the ConfigMap, and never in Git.
* Argo CD is told the Secret's **name** only. The Application manifest carries no
  credential.
* Both passwords are **generated** (`random_password`) unless you pin them, so a
  default install has no default credentials.
* Terraform state itself is encrypted at rest in S3, versioned, and has all
  public access blocked — it contains those generated secrets.
* `terraform.tfvars` is gitignored; the GitHub token is meant to travel as
  `TF_VAR_github_token`.

**Workload**
* The container runs as an **unprivileged user** (`appuser`), not root.
* Images are scanned on push to ECR.
* EBS volumes are encrypted (the gp3 StorageClass sets `encrypted: "true"`), as
  is RDS storage.
* Control-plane logs (`api`, `audit`, `authenticator`) ship to CloudWatch.

**Known trade-offs, deliberately made for a lab.** The Kubernetes API endpoint
is public and open to `0.0.0.0/0` (`public_access_cidrs`) so `kubectl` works
from anywhere — narrow it to your IP for anything real. Jenkins and Argo CD are
exposed via public load balancers over HTTP; in production they would sit behind
an ingress with TLS, or stay `ClusterIP` and be reached only by port-forward
(Grafana already defaults to `ClusterIP` for exactly this reason). There is one
NAT Gateway rather than one per AZ — cheaper, but a single point of failure.

## The CI/CD loop

No one runs `kubectl apply` or `helm upgrade` by hand. Git is the source of
truth; Jenkins writes to it and Argo CD reads from it.

```
git push  ──▶  Jenkins (pollSCM, every 5 min)
                  │
                  ├─ Kaniko: build Django/ → push ECR:<sha>-<build> and :latest
                  │          (daemonless, authenticated by IRSA — no docker creds)
                  │
                  └─ yq: set image.tag in charts/django-app/values.yaml
                         git commit -m "... [skip ci]" && git push
                                  │
                                  ▼
                        Argo CD (auto-sync: prune + selfHeal)
                                  │
                                  ▼
                        Deployment rolls in the dealsbe namespace
```

Details worth knowing:

* **Jenkins is configured as code.** The Kubernetes agent cloud, the GitHub
  credential, the pipeline job — all created by JCasC on startup
  (`modules/jenkins/values.yaml`). A fresh install is immediately usable with
  zero clicking.
* **The `Jenkinsfile` is 100% generic.** Every account-specific value
  (`ECR_REPO`, `GIT_REPO_URL`, `VALUES_PATH`, `APP_CONTEXT`, …) is injected as a
  global env var by JCasC, so the file can be committed as-is to any account's
  repo.
* **`[skip ci]` breaks the loop.** The pipeline's own GitOps commit would
  otherwise trigger the next poll, which would build, which would commit… The
  `Prepare` stage reads the last commit message and skips the build if it finds
  the marker.
  *Known limitation:* the guard looks only at the branch tip. If you push while
  a build is pushing its bump and the bump lands last, the next poll sees the
  `[skip ci]` tip and skips — your commit waits for the next push rather than
  building immediately. It is not lost (the following build includes it), but it
  is the price of `pollSCM`. A GitHub webhook with a path filter is the
  production answer.
* **Tags are immutable and traceable**: `<8-char-sha>-<build-number>`. Argo CD
  needs the tag to actually change to detect drift, which is why `:latest` alone
  would not work.
* **Argo CD injects `image.repository`** as a Helm parameter at sync time, so the
  `values.yaml` tracked in Git only ever carries the tag — the one field the
  pipeline owns.
* Jenkins never touches `kubectl` or `helm`. Its only write to the cluster is
  indirect, through Git.

## Autoscaling

Two independent loops, which is what makes it actually work:

| Level | What | Where | Range |
|-------|------|-------|-------|
| **Pods** | HorizontalPodAutoscaler on CPU | `charts/django-app/templates/hpa.yaml` | 2 → 6 pods, target 70% CPU |
| **Nodes** | Cluster Autoscaler | `platform.tf` | 2 → 4 nodes |

The HPA reads CPU from **metrics-server** (`platform.tf` — EKS does not bundle
it, and Prometheus does not serve the resource metrics API, so it is required
even with the monitoring stack installed). It measures usage against the CPU
**request**, which is why `resources.requests.cpu` is set in the chart: without
a request there is no percentage to compute and the HPA reports `<unknown>`.

The HPA alone hits a wall: once the pods fill the nodes, new pods just sit
`Pending` and nothing adds capacity. The Cluster Autoscaler closes that loop —
it watches for unschedulable pods, grows the node group's Auto Scaling group,
and scales back down after 5 minutes of a node being under-used.

It finds the ASG by tag (`k8s.io/cluster-autoscaler/enabled` and
`k8s.io/cluster-autoscaler/<cluster>`). **The `eks` module sets those tags
explicitly** rather than trusting EKS to do it: managed node groups are
documented to be tagged automatically, but that reliably happens for
`eksctl`-created groups, and Terraform-created ones have turned up without them.
The failure mode is silent — the autoscaler simply discovers nothing and never
scales — so two `aws_autoscaling_group_tag` resources make it deterministic.

The node group's `desired_size` carries `ignore_changes`, so a later
`terraform apply` never resets a count the autoscaler chose.

## The database module

`modules/rds` builds **either** a plain RDS instance **or** an Aurora cluster,
decided by one flag:

```hcl
module "rds" {
  source     = "./modules/rds"
  identifier = "dealsbe-db"
  use_aurora = false          # flip to true for an Aurora cluster

  vpc_id     = module.vpc.vpc_id
  subnet_ids = module.vpc.private_subnet_ids
}
```

| Resource | `use_aurora = false` | `use_aurora = true` |
|----------|----------------------|---------------------|
| Compute | `aws_db_instance` | `aws_rds_cluster` + `aws_rds_cluster_instance` (writer, plus readers) |
| Parameter group | `aws_db_parameter_group` | `aws_rds_cluster_parameter_group` |
| Subnet group | `aws_db_subnet_group` | same |
| Security group | `aws_security_group` + rules | same |

Both shapes are toggled with `count`, so exactly one is ever created, and the
outputs read the live one with `one(resource[*]…)` so the unused branch never
errors. Conveniences built in: `engine` is the friendly `postgres`/`mysql` and is
mapped to `aurora-postgresql`/`aurora-mysql` automatically; the parameter group
family is derived from engine + version (`postgres16`); `instance_class = null`
picks `db.t3.micro` for RDS and `db.t3.medium` for Aurora (Aurora has no micro);
`master_password = null` generates a strong random one; `port = null` derives
5432/3306.

Switch the whole project to Aurora with one line in `terraform.tfvars`:

```hcl
db_use_aurora = true
```

To exercise the module on its own — no cluster, no CI/CD, local state, quick and
cheap:

```bash
make db-only                 # just the VPC + a Postgres RDS
make db-only DB_AURORA=true  # …or an Aurora cluster instead
make db-endpoint             # host:port
make db-password             # the generated master password
make db-only-destroy
```

### How the app reaches it

`app.tf` creates the `dealsbe` namespace and writes a `dealsbe-app` Secret into
it from the module's outputs (endpoint, port, database, user, password) plus a
generated Django `SECRET_KEY`. Argo CD then sets two Helm parameters at sync
time — `config.USE_SQLITE=0` and `database.existingSecret=dealsbe-app` — and the
chart mounts the Secret with `envFrom`, **after** the ConfigMap, so its keys win.

The chart keeps working standalone: leave `database.existingSecret` empty and
the app falls back to its built-in SQLite, so `helm install` needs no database
at all. Set `app_use_rds = false` to deploy that way on purpose — the Secret is
still created and still carries a generated `SECRET_KEY`, it just holds no
`POSTGRES_*` keys. That matters: the app is published through a public load
balancer either way, and without the Secret it would fall back to the insecure
placeholder key committed in `settings.py`, which anyone reading this repo could
use to forge session cookies.

## Local development

The same image the cluster runs, against a local PostgreSQL:

```bash
cd Django
docker compose up --build      # -> http://localhost:8000
docker compose down -v         # stop and drop the database volume
```

The compose file drives the container through the identical environment
variables the ConfigMap and Secret supply in Kubernetes — the image never knows
the difference.

## Configuration reference

Only **`git_repo_url` is required**. Everything below has a working default.

| Variable | Default | What it does |
|----------|---------|--------------|
| Variable | Default | What it does |
|----------|---------|--------------|
| `git_repo_url` | *(required)* | Repo Jenkins pushes to and Argo CD tracks |
| `gitops_branch` | `main` | Branch the loop follows. **Must be the branch that holds the code** — `terraform.tfvars.example` sets it to `final-project`, this submission's branch |
| `repo_path_prefix` | `""` | Subdirectory of the project in the repo (empty = repo root) |
| `github_username` / `github_token` | `""` | PAT the pipeline pushes with (`TF_VAR_github_token`) |
| `kubernetes_version` | `1.34` | Keep it in EKS **standard** support — extended support bills extra |
| `node_min_size` / `node_max_size` | `2` / `4` | Node group range = the Cluster Autoscaler's range |
| `enable_cluster_autoscaler` | `true` | Node-level autoscaling |
| `cluster_autoscaler_image_tag` | `null` | Null derives the tag from `kubernetes_version`, so the two cannot drift |
| `app_use_rds` | `true` | Point the app at RDS (false = its built-in SQLite) |
| `app_django_secret_key` | `""` | Empty = generated |
| `app_secret_name` | `dealsbe-app` | Secret holding the SECRET_KEY and the DB credentials |
| `db_use_aurora` | `false` | `true` builds an Aurora cluster instead |
| `db_engine` / `db_engine_version` | `postgres` / `16` | `mysql` / `8.0` also supported |
| `db_instance_class` | `null` | Null = `db.t3.micro` (RDS) / `db.t3.medium` (Aurora) |
| `db_parameters` | `null` | Null = parameters matching `db_engine` (the two engines share no parameter names) |
| `db_multi_az` | `false` | Plain RDS: standby in a second AZ |
| `grafana_service_type` | `ClusterIP` | `LoadBalancer` gives Grafana a public URL |
| `grafana_admin_password` | `""` | Empty = chart generates one |
| `prometheus_retention` | `7d` | How long metrics are kept |
| `jenkins_service_type` / `argocd_service_type` | `LoadBalancer` | `ClusterIP` to keep them private |

**Region and project name are set on the make command line, not in
`terraform.tfvars`:**

```bash
make bootstrap REGION=eu-central-1 PROJECT=my-stack
```

The Makefile has to know both *before* Terraform runs — it builds the state
bucket name (`<project>-tfstate-<account-id>`) into the `-backend-config` flags,
and it cannot look that up from the state it is about to create. So it passes
them with `-var`, which outranks a tfvars file; setting `project` or
`aws_region` in `terraform.tfvars` would be silently ignored. Every later
command needs the same override, since they all have to agree on the bucket.

**Namespaces live in two places.** `variables.tf` tells Terraform where to
install things; the Makefile's `JENKINS_NS`/`ARGOCD_NS`/`MONITORING_NS`/`APP_NS`
tell `kubectl` where to look. Terraform does not read the Makefile and the
Makefile does not read the state, so change a namespace in one and you must
change it in the other — or override per call (`make status MONITORING_NS=obs`).
Nothing errors on a mismatch; `kubectl` just says "No resources found".

Full list with types and descriptions: `variables.tf` (root) and each module's
`variables.tf`.

## Teardown

**Do this.** The stack bills hourly and is not free.

```bash
make destroy
```

It runs in a deliberate order, because a naive `terraform destroy` gets stuck:

1. **Delete the Argo CD Application first.** Its finalizer cascades to the app's
   resources, which removes the app's LoadBalancer. A load balancer Kubernetes
   created is invisible to Terraform, and AWS refuses to delete a VPC while an
   ENI from that load balancer still exists — skip this step and the destroy
   hangs on the VPC until you clean it up by hand.
2. **Destroy the platform and infrastructure**, keeping the state backend.
3. **Destroy the backend last**, after pulling state to a local file — otherwise
   Terraform deletes the bucket it is currently reading its own state from.

> ⚠️ **Remember the start-up order after a destroy.** `make destroy` also removes
> the S3 bucket and the DynamoDB table that hold the Terraform state. The next
> deploy therefore starts from `make bootstrap` again (which recreates them),
> **not** from `terraform apply` — there is no state and no backend to apply
> against.

If you only ran the quick database path: `make db-only-destroy`.

Afterwards, confirm nothing lingers — load balancers, EBS volumes and Elastic
IPs are the usual survivors of an interrupted destroy:

```bash
aws elbv2 describe-load-balancers --region us-west-2 --query 'LoadBalancers[].LoadBalancerName'
aws ec2 describe-volumes --region us-west-2 --filters Name=status,Values=available --query 'Volumes[].VolumeId'
aws ec2 describe-addresses --region us-west-2 --query 'Addresses[].PublicIp'
```

## How grading maps to this repo

| Criterion (points) | Where |
|--------------------|-------|
| Correct architecture (20) | `main.tf` wires 8 modules; VPC → EKS → RDS in one network, phased bootstrap, remote state with locking |
| Security: VPC, IAM, Security Groups (20) | [Security](#security) · private subnets, DB with no public endpoint, IRSA everywhere (zero static keys), scoped IAM policies, credentials in a Secret |
| Application deployed with CI/CD (30) | [The CI/CD loop](#the-cicd-loop) · `Django/Jenkinsfile`, `modules/jenkins`, `modules/argo_cd`, `charts/django-app`, app connected to RDS |
| Monitoring and autoscaling (20) | [Step 4](#step-4--monitoring-and-metrics) + [Autoscaling](#autoscaling) · `modules/monitoring` (Prometheus + Grafana + custom dashboard), HPA (pods) + Cluster Autoscaler (nodes) |
| Documentation (10) | This file |
