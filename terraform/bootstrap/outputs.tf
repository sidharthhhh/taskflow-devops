output "state_bucket_name" {
  description = "S3 bucket that stores the Terraform state of the other layers"
  value       = aws_s3_bucket.state.id
}

output "state_kms_key_arn" {
  description = "KMS key that encrypts the state bucket"
  value       = aws_kms_key.state.arn
}

output "backend_config" {
  description = "Ready-to-use backend.hcl for the infra layer (copy to terraform/backend.hcl)"
  value       = <<-EOT
    bucket       = "${aws_s3_bucket.state.id}"
    key          = "${var.project_name}/${var.environment}/infra.tfstate"
    region       = "${var.aws_region}"
    encrypt      = true
    kms_key_id   = "${aws_kms_key.state.arn}"
    use_lockfile = true
  EOT
}

output "platform_backend_config" {
  description = "Ready-to-use backend.hcl for the platform layer (copy to terraform/platform/backend.hcl)"
  value       = <<-EOT
    bucket       = "${aws_s3_bucket.state.id}"
    key          = "${var.project_name}/${var.environment}/platform.tfstate"
    region       = "${var.aws_region}"
    encrypt      = true
    kms_key_id   = "${aws_kms_key.state.arn}"
    use_lockfile = true
  EOT
}
