# =============================================================================
#  Layer 2: cluster platform
#   1. gp3 default StorageClass (gp2 demoted)
#   2. External Secrets Operator  (AWS Secrets Manager -> K8s Secret, Pod Identity)
#   3. ArgoCD
#   4. ArgoCD bootstrap (AppProject + taskflow + monitoring Applications)
# =============================================================================

resource "kubernetes_storage_class_v1" "gp3" {
  metadata {
    name = "gp3"
    annotations = {
      "storageclass.kubernetes.io/is-default-class" = "true"
    }
  }

  storage_provisioner    = "ebs.csi.aws.com"
  volume_binding_mode    = "WaitForFirstConsumer"
  allow_volume_expansion = true
  reclaim_policy         = "Delete"

  parameters = {
    type      = "gp3"
    fsType    = "ext4"
    encrypted = "true"
  }
}

# Two default classes make PVC binding ambiguous: demote the built-in gp2.
resource "kubernetes_annotations" "gp2_not_default" {
  api_version = "storage.k8s.io/v1"
  kind        = "StorageClass"

  metadata {
    name = "gp2"
  }

  annotations = {
    "storageclass.kubernetes.io/is-default-class" = "false"
  }

  force = true

  depends_on = [kubernetes_storage_class_v1.gp3]
}

# IAM for this release is created in the infra layer (aws_eks_pod_identity_association
# for namespace external-secrets / serviceaccount external-secrets).
resource "helm_release" "external_secrets" {
  name             = "external-secrets"
  repository       = "https://charts.external-secrets.io"
  chart            = "external-secrets"
  version          = var.external_secrets_chart_version
  namespace        = "external-secrets"
  create_namespace = true
  wait             = true
  timeout          = 600

  set {
    name  = "installCRDs"
    value = "true"
  }

  set {
    name  = "serviceAccount.name"
    value = "external-secrets"
  }
}

resource "helm_release" "argocd" {
  name             = "argocd"
  repository       = "https://argoproj.github.io/argo-helm"
  chart            = "argo-cd"
  version          = var.argocd_chart_version
  namespace        = "argocd"
  create_namespace = true
  wait             = true
  timeout          = 600

  values = [
    file("${path.module}/../../argocd/install/argocd-values-eks.yaml")
  ]
}

# Local chart so the ArgoCD CRDs are only needed at apply time, not at plan time.
resource "helm_release" "argocd_bootstrap" {
  name      = "argocd-bootstrap"
  chart     = "${path.module}/../../helm/argocd-bootstrap"
  namespace = "argocd"
  wait      = true
  timeout   = 300

  values = [
    yamlencode({
      repoURL        = "https://github.com/${var.github_repo}.git"
      targetRevision = var.argocd_target_revision
      taskflow = {
        enabled    = true
        valueFiles = ["values.yaml", "values-eks.yaml"]
      }
      monitoring = {
        enabled      = var.enable_monitoring
        chartVersion = var.monitoring_chart_version
        valuesFile   = "monitoring/kube-prometheus-stack-values-eks.yaml"
      }
    })
  ]

  depends_on = [
    helm_release.argocd,
    helm_release.external_secrets,
    kubernetes_storage_class_v1.gp3,
  ]
}
