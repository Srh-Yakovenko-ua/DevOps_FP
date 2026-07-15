# Cluster-wide platform pieces that sit between the raw EKS cluster and the
# CI/CD tooling. They need the Kubernetes/Helm providers, so they live at the
# root (where those providers are configured) rather than inside the eks module.

# ---------------------------------------------------------------------------
# Default StorageClass (gp3)
# ---------------------------------------------------------------------------
# EKS ships no default StorageClass once you use the EBS CSI driver, so a PVC
# (Jenkins' JENKINS_HOME, Prometheus' TSDB, Grafana's database) would stay
# Pending. This marks gp3 as the default and provisions encrypted volumes
# through the driver installed by the eks module.
resource "kubernetes_storage_class" "gp3" {
  metadata {
    name = "gp3"
    annotations = {
      "storageclass.kubernetes.io/is-default-class" = "true"
    }
  }
  storage_provisioner    = "ebs.csi.aws.com"
  reclaim_policy         = "Delete"
  volume_binding_mode    = "WaitForFirstConsumer"
  allow_volume_expansion = true
  parameters = {
    type      = "gp3"
    encrypted = "true"
  }

  depends_on = [module.eks]
}

# ---------------------------------------------------------------------------
# metrics-server
# ---------------------------------------------------------------------------
# Supplies the CPU/memory metrics the django-app HorizontalPodAutoscaler reads
# (and what `kubectl top` reports). EKS does not bundle it, and Prometheus does
# not serve the resource metrics API, so this is required even with the
# monitoring stack installed.
resource "helm_release" "metrics_server" {
  name       = "metrics-server"
  repository = "https://kubernetes-sigs.github.io/metrics-server/"
  chart      = "metrics-server"
  version    = var.metrics_server_chart_version != "" ? var.metrics_server_chart_version : null
  namespace  = "kube-system"

  # Avoid the occasional kubelet serving-cert SAN mismatch on EKS.
  set {
    name  = "args[0]"
    value = "--kubelet-insecure-tls"
  }

  depends_on = [module.eks]
}

# ---------------------------------------------------------------------------
# Cluster Autoscaler (node-level autoscaling)
# ---------------------------------------------------------------------------
# The HPA in charts/django-app scales PODS. Once those pods exhaust the two
# nodes, new pods just sit Pending - nothing adds capacity. The Cluster
# Autoscaler closes that loop: it watches for unschedulable pods and grows the
# managed node group's Auto Scaling group (up to node_max_size), then scales
# back down when the nodes go idle. Together they give autoscaling at both
# levels.
#
# It finds the ASG by tag (k8s.io/cluster-autoscaler/enabled and
# k8s.io/cluster-autoscaler/<cluster-name>), which the eks module puts there
# explicitly - see modules/eks/eks.tf for why we do not rely on EKS doing it.

# IRSA role: the autoscaler pod authenticates to the EC2 Auto Scaling API with a
# web identity token from its ServiceAccount. No access keys anywhere.
resource "aws_iam_role" "cluster_autoscaler" {
  count = var.enable_cluster_autoscaler ? 1 : 0

  name = "${local.cluster_name}-cluster-autoscaler"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Federated = module.eks.oidc_provider_arn }
      Action    = "sts:AssumeRoleWithWebIdentity"
      Condition = {
        StringEquals = {
          "${module.eks.oidc_provider_url}:sub" = "system:serviceaccount:kube-system:${local.cluster_autoscaler_sa}"
          "${module.eks.oidc_provider_url}:aud" = "sts.amazonaws.com"
        }
      }
    }]
  })

  tags = { Name = "${local.cluster_name}-cluster-autoscaler" }
}

# Least privilege: the Describe* calls are account-wide (the API does not accept
# a narrower resource), but the two actions that actually change capacity are
# restricted to Auto Scaling groups tagged as owned by THIS cluster.
resource "aws_iam_role_policy" "cluster_autoscaler" {
  count = var.enable_cluster_autoscaler ? 1 : 0

  name = "${local.cluster_name}-cluster-autoscaler"
  role = aws_iam_role.cluster_autoscaler[0].id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid    = "ReadScalingState"
        Effect = "Allow"
        Action = [
          "autoscaling:DescribeAutoScalingGroups",
          "autoscaling:DescribeAutoScalingInstances",
          "autoscaling:DescribeLaunchConfigurations",
          "autoscaling:DescribeScalingActivities",
          "autoscaling:DescribeTags",
          "ec2:DescribeImages",
          "ec2:DescribeInstanceTypes",
          "ec2:DescribeLaunchTemplateVersions",
          "ec2:GetInstanceTypesFromInstanceRequirements",
          "eks:DescribeNodegroup",
        ]
        Resource = "*"
      },
      {
        Sid    = "ChangeCapacityOfThisClusterOnly"
        Effect = "Allow"
        Action = [
          "autoscaling:SetDesiredCapacity",
          "autoscaling:TerminateInstanceInAutoScalingGroup",
        ]
        Resource = "*"
        Condition = {
          StringEquals = {
            "aws:ResourceTag/k8s.io/cluster-autoscaler/${local.cluster_name}" = "owned"
          }
        }
      },
    ]
  })
}

resource "helm_release" "cluster_autoscaler" {
  count = var.enable_cluster_autoscaler ? 1 : 0

  name       = "cluster-autoscaler"
  repository = "https://kubernetes.github.io/autoscaler"
  chart      = "cluster-autoscaler"
  version    = var.cluster_autoscaler_chart_version
  namespace  = "kube-system"

  # The autoscaler is versioned in lockstep with Kubernetes: run the release
  # that matches the control plane's minor version. Derived from
  # kubernetes_version unless explicitly pinned - see locals.tf.
  set {
    name  = "image.tag"
    value = local.cluster_autoscaler_image_tag
  }

  set {
    name  = "cloudProvider"
    value = "aws"
  }

  set {
    name  = "awsRegion"
    value = var.aws_region
  }

  # Discover the node group's ASG by the cluster tag rather than naming it, so
  # nothing breaks when the node group is replaced.
  set {
    name  = "autoDiscovery.clusterName"
    value = local.cluster_name
  }

  # Pin the ServiceAccount name so the IRSA trust condition above is exact.
  set {
    name  = "rbac.serviceAccount.name"
    value = local.cluster_autoscaler_sa
  }

  set {
    name  = "rbac.serviceAccount.annotations.eks\\.amazonaws\\.com/role-arn"
    value = aws_iam_role.cluster_autoscaler[0].arn
  }

  # Scale a node down once it has been under-used for 5 minutes (the default is
  # 10). Keeps a lab cluster from paying for idle nodes for too long.
  set {
    name  = "extraArgs.scale-down-unneeded-time"
    value = "5m"
  }

  set {
    name  = "extraArgs.skip-nodes-with-local-storage"
    value = "false"
  }

  depends_on = [
    module.eks,
    aws_iam_role_policy.cluster_autoscaler,
  ]
}
