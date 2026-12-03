# TaskFlow on AWS (Terraform, ap-southeast-2 / Sydney)

Three independent layers, each with its own state file. Splitting them keeps the
`kubernetes`/`helm` providers out of the cluster's state, so `destroy` never needs
a reachable cluster, and a mistake in one layer cannot touch another.

```text
terraform/
├── bootstrap/   Layer 0  state bucket (S3 + KMS, native locking, no DynamoDB)
├── (root)       Layer 1  infra: VPC, EKS, Pod Identity roles, Secrets Manager, backups, budget
├── platform/    Layer 2  in-cluster: gp3 StorageClass, External Secrets Operator, ArgoCD (+ app bootstrap)
└── modules/     vpc, eks, ecr
```

## Security design

| Area | What is enforced |
|---|---|
| State | Private S3 bucket, SSE-KMS, versioning, TLS-only policy, `prevent_destroy`, S3 native locking |
| API access | Access entries only (no `aws-auth`); public endpoint restricted to `admin_cidrs` (`0.0.0.0/0` is rejected by validation); private endpoint on |
| Secrets | K8s Secrets envelope-encrypted with a KMS CMK; app credentials live in Secrets Manager (CMK) and reach pods through External Secrets Operator, never git |
| Pod IAM | EKS **Pod Identity** (the org SCP blocks `iam:CreateOpenIDConnectProvider`, so IRSA/GitHub OIDC are not possible). Roles are least privilege |
| Nodes | Private subnets only, IMDSv2 required with hop limit 1, encrypted gp3 root volume |
| Network | Default SG has no rules, VPC flow logs (REJECT), S3 gateway endpoint, NetworkPolicies enforced by the VPC CNI |
| Admin UIs | ArgoCD and Grafana are ClusterIP only: use `kubectl port-forward` |
| Cost | `upgrade_policy = STANDARD` (extended support bills the control plane 6x), budget alerts |

## Scaling knobs

| Need | Change |
|---|---|
| More AZs | `az_count = 3` (subnets are derived with `cidrsubnet`) |
| Egress HA | `single_nat_gateway = false` |
| More nodes / bigger nodes | `node_max_size`, `node_instance_types` (t3.medium = 17 pods/node) |
| Cheaper dev | `node_capacity_type = "SPOT"` |
| Pods autoscale | HPA is in the Helm chart; node autoscaling needs Karpenter or Cluster Autoscaler (not included yet) |

## Deploy (nothing here is applied automatically; the stack costs roughly USD 240/month)

Prerequisites: Terraform >= 1.10, AWS CLI v2 authenticated to account/region, kubectl.

```bash
# Layer 0: state backend (once)
cd terraform/bootstrap
terraform init && terraform apply
terraform output -raw backend_config > ../backend.hcl
terraform output -raw platform_backend_config > ../platform/backend.hcl

# Layer 1: infra (~15 min)
cd ..
cp terraform.tfvars.example terraform.tfvars   # set admin_cidrs (your /32) and a REAL budget_alert_email
terraform init -backend-config=backend.hcl
terraform plan -out tfplan && terraform apply tfplan
$(terraform output -raw configure_kubectl_command)

# Layer 2: platform (ArgoCD, External Secrets, app bootstrap)
cd platform
terraform init -backend-config=backend.hcl
terraform apply
```

Access (both UIs are private):

```bash
kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath="{.data.password}" | base64 -d
kubectl -n argocd port-forward svc/argocd-server 8080:80            # http://localhost:8080
kubectl -n monitoring get secret monitoring-grafana -o jsonpath="{.data.admin-password}" | base64 -d
kubectl -n monitoring port-forward svc/monitoring-grafana 3000:80   # http://localhost:3000
kubectl -n taskflow get svc frontend-service                        # public LoadBalancer hostname
```

## Destroy (reverse order)

```bash
cd terraform/platform && terraform destroy     # first: removes LoadBalancers/EBS volumes created by the cluster
cd .. && terraform destroy
# bootstrap is protected by prevent_destroy on purpose
```

## Notes and known follow-ups

- Docker Hub images are used today; `enable_ecr = true` creates immutable-tag ECR repos if you switch.
- The in-cluster Postgres is a single pod on an EBS volume with a pg_dump backup bucket. For production use RDS (Multi-AZ).
- The frontend is plain HTTP on a LoadBalancer. Add an ALB + ACM certificate + WAF (or CloudFront) before real users.
- `kubernetes`/`helm` providers are pinned to 2.x; 3.x changes provider syntax and should be a separate upgrade.
- Trivy config scan in CI is report-only until its findings are triaged.
