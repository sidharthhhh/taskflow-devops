# -----------------------------------------------------------------------------
# Application secrets in AWS Secrets Manager (encrypted with a dedicated CMK).
# External Secrets Operator (platform layer) syncs them into the cluster, so
# no credential ever lives in git. ESO authenticates with EKS Pod Identity.
# -----------------------------------------------------------------------------

resource "aws_kms_key" "secrets" {
  description             = "${var.project_name}-${var.environment} Secrets Manager encryption"
  enable_key_rotation     = true
  deletion_window_in_days = 30
}

resource "aws_kms_alias" "secrets" {
  name          = "alias/${var.project_name}-${var.environment}-secrets"
  target_key_id = aws_kms_key.secrets.key_id
}

resource "random_password" "db_password" {
  length           = 32
  special          = true
  override_special = "-_.~" # URL-safe: survives being embedded in connection strings
}

resource "random_password" "jwt_secret" {
  length  = 64
  special = false
}

resource "aws_secretsmanager_secret" "db_credentials" {
  name                    = "${var.project_name}/${var.environment}/db-credentials"
  description             = "PostgreSQL and JWT credentials for TaskFlow microservices"
  kms_key_id              = aws_kms_key.secrets.arn
  recovery_window_in_days = var.secret_recovery_window_days
}

resource "aws_secretsmanager_secret_version" "db_credentials" {
  secret_id = aws_secretsmanager_secret.db_credentials.id

  secret_string = jsonencode({
    username   = "taskflow"
    password   = random_password.db_password.result
    dbname     = "taskflowdb"
    port       = 5432
    host       = "postgres-service.taskflow.svc.cluster.local"
    jwt_secret = random_password.jwt_secret.result
    redis_url  = "redis://redis-service.taskflow.svc.cluster.local:6379"
  })
}

# -----------------------------------------------------------------------------
# External Secrets Operator -> read ONLY this secret (least privilege)
# -----------------------------------------------------------------------------
data "aws_iam_policy_document" "eso_assume" {
  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRole", "sts:TagSession"]

    principals {
      type        = "Service"
      identifiers = ["pods.eks.amazonaws.com"]
    }
  }
}

data "aws_iam_policy_document" "eso_read" {
  statement {
    effect    = "Allow"
    actions   = ["secretsmanager:GetSecretValue", "secretsmanager:DescribeSecret"]
    resources = [aws_secretsmanager_secret.db_credentials.arn]
  }

  statement {
    effect    = "Allow"
    actions   = ["kms:Decrypt"]
    resources = [aws_kms_key.secrets.arn]
  }
}

resource "aws_iam_role" "external_secrets" {
  name               = "${var.project_name}-${var.environment}-external-secrets"
  assume_role_policy = data.aws_iam_policy_document.eso_assume.json
}

resource "aws_iam_role_policy" "external_secrets" {
  name   = "read-db-credentials"
  role   = aws_iam_role.external_secrets.id
  policy = data.aws_iam_policy_document.eso_read.json
}

resource "aws_eks_pod_identity_association" "external_secrets" {
  cluster_name    = module.eks.cluster_name
  namespace       = "external-secrets"
  service_account = "external-secrets"
  role_arn        = aws_iam_role.external_secrets.arn
}
