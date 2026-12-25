# TaskFlow on AWS EKS: the end-to-end learning guide

This guide explains **what** gets built, **why** each piece exists, **how** a code change reaches
the cluster, and **what to do when it breaks**. Read it top to bottom once, then use it as a reference.

Related docs: [README](../README.md) (project overview) · [terraform/README.md](../terraform/README.md) (Terraform layers) ·
[GITOPS-NOTES.md](../GITOPS-NOTES.md) (Helm + ArgoCD + Grafana, local k3d) · [.github/README.md](../.github/README.md) (CI/CD)

Contents
1. [The big picture](#1-the-big-picture)
2. [Concepts in plain words](#2-concepts-in-plain-words)
3. [Repository map](#3-repository-map)
4. [Terraform: three layers, one file at a time](#4-terraform-three-layers-one-file-at-a-time)
5. [Kubernetes side: Helm chart and ArgoCD](#5-kubernetes-side-helm-chart-and-argocd)
6. [The life of one code change (CI/CD)](#6-the-life-of-one-code-change-cicd)
7. [Deploy it yourself, step by step](#7-deploy-it-yourself-step-by-step)
8. [Verify every layer](#8-verify-every-layer)
9. [Day-2 operations: scale, update, roll back, rotate](#9-day-2-operations)
10. [Security model and the reason for each control](#10-security-model)
11. [Cost](#11-cost)
12. [Destroy safely](#12-destroy-safely)
13. [Troubleshooting: real errors we hit and how they were solved](#13-troubleshooting-real-errors)
14. [Debugging command cheat-sheet](#14-debugging-command-cheat-sheet)
15. [Known limits and what to learn next](#15-known-limits-and-what-to-learn-next)
16. [Glossary](#16-glossary)

---

## 1. The big picture

```text
 Developer                 GitHub                          Docker Hub              AWS (ap-southeast-2)
 ─────────                 ──────                          ──────────              ────────────────────
 git push (PR) ─────────►  CI: tests, lint, validate
                           merge to main ───► CD: build 7 images ───► :<git-sha>
                                              CD: PR bumps image.tag in
                                              helm/taskflow/values.yaml
                                              (merged automatically)
                                                     │
                                                     ▼  ArgoCD polls main every ~60 s
                                              ┌──────────────────────────── EKS cluster ───────────────────────────┐
                                              │ ArgoCD ──renders Helm──► taskflow namespace (9 workloads)           │
                                              │        └──────────────► monitoring namespace (Prometheus, Grafana)  │
                                              │ External Secrets ◄── AWS Secrets Manager (DB + JWT credentials)     │
                                              └─────────────────────────────────────────────────────────────────────┘
 Browser ───────────────────────► Load Balancer (public) ─► frontend ─► task / auth / analytics / ... ─► Postgres, Redis
 You (kubectl port-forward) ────► ArgoCD UI, Grafana (private, never public)
```

Three ideas run through the whole project:

| Idea | Meaning here |
|---|---|
| **Infrastructure as Code** | Terraform creates the network, cluster and IAM. Nothing is clicked in the console. |
| **GitOps** | Git is the source of truth for what runs. ArgoCD makes the cluster match Git. CI never holds cluster credentials. |
| **Least privilege / no secrets in git** | Pods get only the AWS permissions they need (Pod Identity). Passwords live in Secrets Manager, not in the repo. |

## 2. Concepts in plain words

| Term | What it is | Where it appears |
|---|---|---|
| **VPC** | Your private network in AWS | `terraform/modules/vpc` |
| **Public / private subnet** | Public can reach the internet directly (load balancers). Private cannot be reached from the internet (servers). | VPC module |
| **NAT gateway** | Lets private servers make outbound calls (pull images) without being reachable | VPC module |
| **EKS** | AWS-managed Kubernetes control plane (API server, scheduler). You never see those servers. | `modules/eks` |
| **Managed node group** | The EC2 servers that actually run your pods, auto-replaced by AWS | `modules/eks` |
| **Add-on** | AWS-maintained cluster components: CoreDNS, kube-proxy, VPC CNI, EBS CSI, metrics-server, Pod Identity agent | `modules/eks` |
| **VPC CNI** | Gives every pod a real VPC IP. Also enforces NetworkPolicies. | add-on `vpc-cni` |
| **EBS CSI driver** | Lets Kubernetes create AWS disks for PersistentVolumeClaims | add-on `aws-ebs-csi-driver` |
| **metrics-server** | Supplies CPU/memory numbers; the HPA and `kubectl top` need it | add-on |
| **Pod Identity** | Lets one pod assume one IAM role, without static keys. Replaces IRSA (blocked in this account by an org policy). | `modules/eks`, `secrets.tf` |
| **Access entry** | The modern way to say which IAM user/role is a cluster admin (replaces the `aws-auth` ConfigMap) | `modules/eks` |
| **KMS** | Encryption keys. One for Kubernetes Secrets, one for Terraform state, one for Secrets Manager. | several |
| **Helm** | Templating for Kubernetes YAML: one chart + values files = manifests | `helm/taskflow` |
| **ArgoCD** | Controller that continuously applies what is in Git to the cluster and reverts drift | `argocd/`, `helm/argocd-bootstrap` |
| **External Secrets Operator (ESO)** | Copies a value from AWS Secrets Manager into a normal Kubernetes Secret | `terraform/platform`, `externalsecret.yaml` |
| **HPA** | Adds or removes pods based on CPU | `microservices.yaml` |
| **PDB** | Promises "at most N pods of this app are down during maintenance" | `microservices.yaml` |
| **NetworkPolicy** | Pod-level firewall | `networkpolicy.yaml` |
| **StorageClass `gp3`** | The recipe for creating encrypted AWS disks | `terraform/platform/argocd.tf` |

## 3. Repository map

```text
taskflow-devops/
├── services/ , frontend/        Application code (Java, Node, Go, Rust, Next.js) + Dockerfiles
├── docker-compose.yml           Run everything locally with Docker only
├── helm/
│   ├── taskflow/                THE chart ArgoCD deploys
│   │   ├── values.yaml          shared defaults (CI bumps image.tag here)
│   │   ├── values-local.yaml    overrides for local k3d
│   │   ├── values-eks.yaml      overrides for EKS (secrets from AWS, NetworkPolicy, LoadBalancer, gp3)
│   │   └── templates/           microservices.yaml (one loop for all services), datastores.yaml,
│   │                            config.yaml, externalsecret.yaml, networkpolicy.yaml, monitoring.yaml
│   └── argocd-bootstrap/        tiny chart that creates the ArgoCD AppProject + 2 Applications
├── argocd/
│   ├── install/argocd-values-eks.yaml    how ArgoCD itself is installed on EKS
│   └── applications/ , project.yaml      LOCAL k3d only (EKS uses helm/argocd-bootstrap)
├── monitoring/kube-prometheus-stack-values-eks.yaml   Prometheus + Grafana settings
├── terraform/
│   ├── bootstrap/               Layer 0: state bucket
│   ├── (root *.tf)              Layer 1: VPC, EKS, secrets, backups, budget
│   ├── platform/                Layer 2: gp3 class, External Secrets, ArgoCD
│   └── modules/                 vpc, eks, ecr
├── .github/workflows/           ci-*.yml (tests/validation), cd-deploy.yml (build + GitOps bump)
├── k8s/                         OLD plain-YAML path (kustomize). Superseded by Helm + ArgoCD.
└── scripts/                     local k3d helpers and smoke test
```

## 4. Terraform: three layers, one file at a time

Why three layers (each with its **own state file**)?
- **Blast radius:** a mistake in the platform layer cannot touch the VPC or cluster.
- **Provider timing:** the `kubernetes`/`helm` providers need a *running cluster*. Keeping them in layer 2 means layer 1 can always be created and destroyed without a cluster.
- **Speed:** small states plan faster.

### Layer 0: `terraform/bootstrap/` (run once)
Chicken-and-egg: Terraform wants a remote state bucket, but a bucket must be created first. This layer creates it using local state.
- `main.tf`: KMS key (rotating, `prevent_destroy`), S3 bucket (versioned, SSE-KMS, public access blocked, TLS-only policy, old versions expire after 90 days).
- Locking uses S3's built-in `use_lockfile`; no DynamoDB table needed (Terraform >= 1.10).
- Outputs `backend_config` / `platform_backend_config`: ready-made `backend.hcl` files for layers 1 and 2.

### Layer 1: `terraform/` root (infra)
| File | What it creates | Learn this |
|---|---|---|
| `versions.tf` | Terraform >= 1.10, AWS provider `~> 6.0`, **empty** `backend "s3" {}` | Partial backend: values arrive via `-backend-config=backend.hcl`, so no account IDs in git |
| `providers.tf` | AWS provider + default tags on everything | `default_tags` makes cost allocation easy |
| `variables.tf` | Inputs with **validation** (no `0.0.0.0/0`, real email, valid env) | Fail early with a clear message |
| `main.tf` | Calls the `vpc`, `eks`, `ecr` modules | Modules = reusable building blocks |
| `secrets.tf` | KMS key, Secrets Manager secret (random DB + JWT values), ESO IAM role + Pod Identity link | Passwords are generated, never typed |
| `backup.tf` | Private versioned S3 bucket + write-only role for a Postgres backup job | The job itself is not deployed yet |
| `budget.tf` | Monthly budget with 80 % actual / 100 % forecast email alerts | Confirm the subscription email |
| `outputs.tf` | Cluster name, subnets, kubectl command | |

**`modules/vpc`**
- Subnets are *calculated* with `cidrsubnet()` from `vpc_cidr` and `az_count`. Change `az_count = 3` and you get a third AZ with no CIDR editing.
- Public subnets are small `/24`s (load balancers, NAT). Private subnets are big `/20`s because every pod takes a VPC IP.
- `single_nat_gateway = true` is cheap (one NAT); `false` gives one per AZ (survives an AZ outage, costs more). Route tables are always per-AZ, so flipping the switch never rebuilds routing.
- S3 gateway endpoint (free) keeps S3 traffic off the NAT. Flow logs record only REJECTed traffic. The default security group has no rules.

**`modules/eks`**
- `authentication_mode = "API"`: access entries only. Whoever runs `terraform apply` becomes cluster admin automatically; extra admins go in `admin_principal_arns`.
- API endpoint: public **but restricted to `admin_cidrs`** (your IP /32) plus a private endpoint. A built-in check refuses an empty list, because AWS treats an empty list as "open to the world".
- Secrets encryption with your own KMS key; all control-plane log types to CloudWatch (30 days).
- `upgrade_policy = STANDARD`: avoids the 6x price of extended support. Default version `1.36`.
- Node group in private subnets, launch template with **IMDSv2 required + hop limit 1** (a pod cannot steal the node's credentials) and an encrypted gp3 root disk. `desired_size` is ignored after creation so an autoscaler can own it.
- Add-ons: `eks-pod-identity-agent`, `vpc-cni` (with NetworkPolicy enforcement on), `kube-proxy`, `coredns`, `metrics-server`, `aws-ebs-csi-driver` (its IAM role attached via Pod Identity).

### Layer 2: `terraform/platform/` (in-cluster)
`argocd.tf` runs, in order:
1. `gp3` StorageClass (default, encrypted, `WaitForFirstConsumer` so the disk is created in the same AZ as the pod) and demotes the built-in `gp2` so there is exactly one default.
2. **External Secrets Operator** (Helm, chart 2.15.0) in namespace `external-secrets`, service account `external-secrets`. Layer 1 already linked that service account to an IAM role via Pod Identity.
3. **ArgoCD** (chart 10.18.2) using `argocd/install/argocd-values-eks.yaml` (ClusterIP only).
4. **`argocd-bootstrap`** local chart: creates the AppProject and two Applications (`taskflow`, `monitoring`). From here on ArgoCD does the work.

How layers find each other: layer 2 looks the cluster up by **name** (`data.aws_eks_cluster`), and authenticates with `aws eks get-token` (fresh token every call).

## 5. Kubernetes side: Helm chart and ArgoCD

### The chart (`helm/taskflow`)
- **One loop, all services.** `templates/microservices.yaml` loops over `.Values.services`; adding a service = adding a block in `values.yaml`, no new template. For each service it emits Deployment + Service, and optionally PVC, HPA, PDB.
- **Values layering:** ArgoCD passes `values.yaml` then `values-eks.yaml`; later files win. That is how one chart serves local and EKS.
- **Hardening applied to every container:** `allowPrivilegeEscalation: false`, all Linux capabilities dropped, seccomp `RuntimeDefault`, no service-account token mounted, replicas spread across nodes.
- **EKS-specific behaviour (`values-eks.yaml`):**
  - `secret.create: false` + `externalSecret.enabled: true`: the `taskflow-secret` Secret is created by ESO from AWS.
  - `networkPolicy.enabled: true`: default-deny ingress, then allow same-namespace, Prometheus scraping, and the public frontend.
  - Frontend: `LoadBalancer` on port 80 -> container 3000, 2 replicas. Task service: HPA 2-6 pods at 75 % CPU. Auth: 2 replicas. PDB `maxUnavailable: 1` (so node drains are never blocked).
  - Postgres and audit data on `gp3` disks. The audit Deployment uses `Recreate` because an EBS disk attaches to one node at a time.
- **Config rollouts:** pods carry a `checksum/config` annotation, so editing a ConfigMap restarts the pods that use it.

### ArgoCD
- **AppProject `taskflow`:** which repos and namespaces ArgoCD may deploy to.
- **Application `taskflow`:** source = this repo, path `helm/taskflow`, files `values.yaml` + `values-eks.yaml`, branch `main`. `automated.prune` deletes what you remove from Git; `selfHeal` reverts manual `kubectl` edits.
- **Application `monitoring`:** two sources: the `kube-prometheus-stack` chart and this repo (for `monitoring/kube-prometheus-stack-values-eks.yaml`). Uses server-side apply because its CRDs are huge.
- **Retries:** the app may first fail because the Prometheus CRDs or the ExternalSecret are not ready; ArgoCD retries with backoff until they are.
- ArgoCD and Grafana have **no public address**. You reach them with `kubectl port-forward`.

## 6. The life of one code change (CI/CD)

1. You edit code on a branch and open a **PR to `main`**. `main` is protected: no direct commits.
2. **CI workflows** run (`ci-task-service`, `ci-node-services`, `ci-go-notification`, `ci-rust-audit`, `ci-frontend`, `ci-infra-k8s`, `ci-pr-smoke-gate`): unit tests, builds, Terraform `fmt`/`validate`, Helm lint + render + schema check, `docker compose` smoke test.
3. You merge the PR. `cd-deploy.yml` fires (only for changes under `services/**` or `frontend/**`).
4. CD builds the 7 images and pushes `docker.io/<user>/<name>:<git-sha>` (and `:latest`).
5. CD edits only `image.tag` in `helm/taskflow/values.yaml`, pushes a `deploy/bump-<sha>` branch, opens a PR and squash-merges it (the branch protection forbids a direct push).
   - Needs: *Settings → Actions → General → "Allow GitHub Actions to create and approve pull requests"*.
   - The bump touches only `helm/`, which does not match CD's path filter, so there is no infinite loop.
6. ArgoCD sees the new commit (poll interval 60 s), renders the chart, and Kubernetes does a **rolling update**: new pods start, pass readiness probes, then old pods stop.
7. **Rollback** = revert the bump commit through a PR. ArgoCD syncs the old tag.

Why no `kubectl` in CI? The cluster pulls changes in. CI has no cluster credentials, so a leaked CI token cannot touch production.

## 7. Deploy it yourself, step by step

Prerequisites: AWS CLI v2 logged in (`aws sts get-caller-identity` shows the right account), Terraform >= 1.10, kubectl, Helm (optional).
Cost: about USD 240/month while running. Destroy when done ([section 12](#12-destroy-safely)).

> **Always run Terraform from inside the right folder.** Running `terraform apply` in the repo root fails with "No configuration files".

### 7.0 Free-plan accounts
If your AWS account is on the Free plan, EC2 only launches free-tier instance types and `t3.medium` is rejected ("not eligible for Free Tier"). List yours:
```bash
aws ec2 describe-instance-types --region ap-southeast-2 --filters Name=free-tier-eligible,Values=true --query "InstanceTypes[].[InstanceType,MemoryInfo.SizeInMiB]" --output text
```
This stack needs `m7i-flex.large` (8 GiB). `t3.micro` / `t3.small` hold only 4 / 11 pods per node, which is too few.

### 7.1 Layer 0: state bucket (once)
```powershell
cd terraform\bootstrap
terraform init
terraform apply
terraform output -raw backend_config          | Out-File -Encoding ascii ..\backend.hcl
terraform output -raw platform_backend_config | Out-File -Encoding ascii ..\platform\backend.hcl
```
Use `Out-File -Encoding ascii`: PowerShell's `>` writes UTF-16, which Terraform cannot read.

### 7.2 Layer 1: infrastructure (about 15-20 minutes)
```powershell
cd ..                                        # now in terraform\
copy terraform.tfvars.example terraform.tfvars
(Invoke-RestMethod -Uri "https://api.ipify.org")      # your public IPv4
```
Edit `terraform.tfvars`:
```hcl
admin_cidrs          = ["<your-ip>/32"]
budget_alert_email   = "<a real address you read>"
node_instance_types  = ["m7i-flex.large"]    # free-plan accounts
node_desired_size    = 2
node_max_size        = 4
```
Then:
```powershell
terraform init -backend-config="backend.hcl"      # quotes are required in PowerShell
terraform plan -out tfplan
terraform apply tfplan
aws eks update-kubeconfig --region ap-southeast-2 --name taskflow-prod-cluster
kubectl get nodes                                  # wait for Ready
```
Confirm the budget email subscription when AWS mails you.

### 7.3 Layer 2: platform (about 10 minutes)
```powershell
cd platform
terraform init -backend-config="backend.hcl"
terraform apply
```
ArgoCD then pulls `main` and deploys the app and monitoring by itself. Give it 5-10 minutes.
Important: ArgoCD deploys what is on **GitHub `main`**, not your local files. Merge your PRs first.

### 7.4 Log in and look around
```powershell
# ArgoCD admin password
kubectl -n argocd get secret argocd-initial-admin-secret -o jsonpath="{.data.password}" | % { [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($_)) }
kubectl -n argocd port-forward svc/argocd-server 8080:80          # http://localhost:8080  user: admin

# Grafana admin password (generated by the chart, not stored in git)
kubectl -n monitoring get secret monitoring-grafana -o jsonpath="{.data.admin-password}" | % { [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($_)) }
kubectl -n monitoring port-forward svc/monitoring-grafana 3000:80  # http://localhost:3000  user: admin

# The app (public)
kubectl -n taskflow get svc frontend-service        # EXTERNAL-IP / hostname -> http://<hostname>
```
Bash users can pipe to `base64 -d` instead of the PowerShell decode.

## 8. Verify every layer

| Layer | Command | Healthy result |
|---|---|---|
| State | `aws s3 ls s3://taskflow-prod-tfstate-<account-id>/taskflow/prod/` | `infra.tfstate`, `platform.tfstate` |
| Cluster | `aws eks describe-cluster --name taskflow-prod-cluster --region ap-southeast-2 --query cluster.[status,version]` | `ACTIVE`, `1.36` |
| Nodes | `kubectl get nodes -o wide` | all `Ready`, private IPs |
| Add-ons | `aws eks list-addons --cluster-name taskflow-prod-cluster --region ap-southeast-2` | 6 add-ons |
| Metrics | `kubectl top nodes` | CPU/memory numbers (proves metrics-server) |
| Storage | `kubectl get storageclass` | `gp3 (default)`, gp2 not default |
| Secrets | `kubectl -n taskflow get externalsecret` | `SecretSynced` |
| ArgoCD | `kubectl -n argocd get applications` | `taskflow` and `monitoring` `Synced / Healthy` |
| Pods | `kubectl -n taskflow get pods` | all `Running`, `READY n/n` |
| HPA | `kubectl -n taskflow get hpa` | real CPU %, not `<unknown>` |
| Network | `kubectl -n taskflow get networkpolicy` | 4 policies |
| Public entry | open the `frontend-service` hostname | the TaskFlow UI |

## 9. Day-2 operations

| Task | How |
|---|---|
| **Ship code** | PR -> merge to `main` -> CD does the rest (section 6) |
| **Scale a service** | Change `replicas` (or the `autoscaling` block) in `helm/taskflow/values-eks.yaml`, PR, merge. ArgoCD applies it. Do not `kubectl scale`: `selfHeal` reverts it. |
| **Resize nodes** | `node_desired_size` / `node_max_size` / `node_instance_types` in `terraform.tfvars`, then `terraform apply` in `terraform/` |
| **Add an AZ** | `az_count = 3`, apply. Add NAT per AZ with `single_nat_gateway = false` |
| **Roll back** | Revert the `deploy: bump image tag` commit via PR |
| **Force a sync now** | `kubectl -n argocd annotate application taskflow argocd.argoproj.io/refresh=hard --overwrite` |
| **Rotate the DB password** | Change the secret in AWS Secrets Manager (or taint `random_password.db_password` and apply). ESO refreshes the K8s Secret within `refreshInterval` (1 h); restart pods to pick it up. The Postgres user's actual password must also be changed. |
| **Upgrade Kubernetes** | Bump `cluster_version` one minor at a time, apply, then upgrade the node group; keep within STANDARD support |
| **Your IP changed** | Update `admin_cidrs`, `terraform apply` in `terraform/`. Otherwise `kubectl` times out. |
| **Add an admin** | Put the IAM ARN in `admin_principal_arns`, apply |

## 10. Security model

| Control | Why |
|---|---|
| Private subnets for nodes | Nothing on the internet can connect to a server |
| API restricted to your IP, `0.0.0.0/0` rejected | The Kubernetes API is the most valuable target |
| Access entries instead of `aws-auth` | Auditable, no hand-edited ConfigMap |
| Secrets encrypted with a KMS key you own | Etcd-at-rest protection; revocable |
| Passwords generated by Terraform, kept in Secrets Manager, synced by ESO | None in git, none in Helm values |
| Pod Identity, one role per workload | A hacked pod gets only its own small permission set |
| IMDSv2 + hop limit 1 | A compromised pod cannot read the node's IAM credentials |
| NetworkPolicies (default deny ingress) | Limits lateral movement between pods |
| Container `securityContext`, no service-account token | Smaller privilege surface |
| ArgoCD/Grafana ClusterIP only | The admin UIs are never exposed to the internet |
| `main` protected, CD uses PRs | Every change is reviewable and traceable |
| State bucket: KMS, versioning, TLS-only, `prevent_destroy` | State contains secrets (e.g. generated passwords) |
| `STANDARD` support policy + budget alerts | Avoids surprise bills |

Remember the org-level policy that blocks creating an IAM OIDC provider: that is why **Pod Identity** is used instead of IRSA, and why GitHub Actions cannot assume an AWS role without static keys (the GitOps flow needs no AWS keys in CI at all).

## 11. Cost

Approximate monthly cost in Sydney with the default tfvars (2 x `m7i-flex.large` on a Free plan may be covered by credits; on a paid plan expect roughly this):

| Item | About |
|---|---|
| EKS control plane (standard support) | USD 73 |
| 2-3 worker nodes | USD 100-170 depending on type/count |
| NAT gateway (1) + data | USD 35-45 |
| Classic load balancer | USD 20 |
| EBS volumes, logs, KMS, Secrets Manager | USD 5-15 |

Savings: `node_capacity_type = "SPOT"` (-70 % on nodes, can be interrupted), fewer nodes, destroy when not studying. The budget alert at 80 % actual / 100 % forecast is your safety net: it **alerts**, it does not stop spending.

## 12. Destroy safely

Order matters. The cluster creates AWS resources Terraform does not know about (load balancers, EBS disks). If you destroy the VPC first, deletion hangs on dependent network interfaces.
```powershell
cd terraform\platform ; terraform destroy      # removes ArgoCD and, through it, the LB and disks
# wait 2-3 minutes for AWS to release the load balancer
cd .. ; terraform destroy                       # cluster, nodes, VPC, secrets
```
If the frontend load balancer is still around: `kubectl delete svc frontend-service -n taskflow` first.
The state bucket has `prevent_destroy` on purpose. Secrets Manager keeps a deleted secret for 7 days by default; if you recreate with the same name inside that window you will get an error. Clean up leftovers with:
```bash
aws secretsmanager delete-secret --secret-id taskflow/prod/db-credentials --force-delete-without-recovery --region ap-southeast-2
```
Also check for orphans afterwards: EC2 -> Load Balancers, Volumes, Elastic IPs, NAT gateways, CloudWatch log groups (`/aws/eks/...`).

## 13. Troubleshooting: real errors

These all happened while building this project. Pattern: read the **first** error line, find the layer it belongs to.

| Symptom | Cause | Fix |
|---|---|---|
| `terraform apply` -> "No configuration files" | Ran in the repo root | `cd terraform` (or `terraform\platform`) first |
| `terraform init -backend-config=backend.hcl` -> "Too many command line arguments" | PowerShell splits the argument at the `.` | Quote it: `-backend-config="backend.hcl"` |
| `init` fails reading `backend.hcl` (garbled text) | PowerShell `>` wrote UTF-16 | Recreate with `Out-File -Encoding ascii` |
| `curl -s ifconfig.me` asks for a URI | In PowerShell `curl` is an alias of `Invoke-WebRequest` | `curl.exe -4 -s ifconfig.me` or `Invoke-RestMethod https://api.ipify.org` |
| "CloudWatch Log Group already exists" | EKS auto-creates `/aws/eks/<cluster>/cluster`; a previous cluster left it behind | `terraform import module.eks.aws_cloudwatch_log_group.cluster /aws/eks/taskflow-prod-cluster/cluster` (in Git Bash set `MSYS_NO_PATHCONV=1`, which stops it rewriting the leading `/`) |
| Node group stuck `CREATING` for an hour, then timeout | EC2 could not launch: "instance type not eligible for Free Tier" | Use a free-tier type, e.g. `m7i-flex.large`. Find the real reason: `aws eks describe-nodegroup ... --query nodegroup.health.issues` |
| "Failed to save state ... no such host" and an `errored.tfstate` file | Internet dropped while Terraform wrote the state to S3 | Do **not** re-run apply. Compare serials (local newer, same lineage), `terraform force-unlock <LOCK_ID>` if a lock is stuck (check no Terraform is running), then `terraform state push errored.tfstate` |
| "Error acquiring the state lock" | A previous run crashed | Read the lock: `aws s3 cp s3://<bucket>/<key>.tflock -`; if nobody is running Terraform, `terraform force-unlock <ID>` |
| `terraform plan` fails on `admin_cidrs` / email | Validation working as designed | Put your /32 IP and a real, non-`example.com` email |
| `kubectl` / platform apply times out | Your public IP changed (or a VPN is active) | Update `admin_cidrs`, apply layer 1 |
| Pod `CreateContainerConfigError`: secret `taskflow-secret` not found | ESO has not synced yet | `kubectl -n taskflow describe externalsecret taskflow-secret`; check ESO pods and the Pod Identity link |
| ExternalSecret `SecretSyncedError: AccessDenied` / no credentials | Pod Identity association missing or the ESO service-account name differs | `aws eks list-pod-identity-associations --cluster-name taskflow-prod-cluster`; namespace must be `external-secrets`, SA `external-secrets` |
| ArgoCD app `OutOfSync` / `ComparisonError` right after install | CRDs (ServiceMonitor, ExternalSecret) not ready yet | Wait; automatic retry. Check `kubectl -n argocd describe application taskflow` |
| ArgoCD app can't find `values-eks.yaml` | The file is not on GitHub `main` yet | Merge the PR; ArgoCD reads GitHub, not your laptop |
| PVC `Pending` | No default StorageClass, or EBS CSI not healthy | `kubectl get sc`; `kubectl -n kube-system get pods -l app=ebs-csi-controller`; check the Pod Identity role |
| Audit pod stuck `ContainerCreating` on update with "Multi-Attach error" | RWO disk still attached to the old pod's node | Chart uses `Recreate` strategy for persistent services; check you are on the fixed chart |
| HPA shows `<unknown>/75%` | metrics-server missing or unhealthy | `kubectl -n kube-system get deploy metrics-server`; `kubectl top nodes` |
| `ImagePullBackOff` | Wrong tag, or Docker Hub rate limit (all nodes share one NAT IP) | `kubectl describe pod`; confirm the tag exists on Docker Hub; retry later |
| Pods `Pending`: "Too many pods" or "Insufficient cpu" | Node pod/CPU limit reached | Bigger node type, more nodes, or fewer replicas |
| LoadBalancer `<pending>` for minutes | Subnet tags missing or service quota | `kubectl describe svc frontend-service`; subnets need `kubernetes.io/role/elb=1` (module sets it) |
| `docker compose` job: one container `unhealthy` (audit) | Health check used `localhost`, which can resolve to IPv6 while the Rust service listens on IPv4 only | Use `127.0.0.1` in the health check |
| CI: "Unable to resolve action ...@0.28.0" | Action tags are `v0.28.0` (with a `v`) | Pin the exact tag that exists, or remove the optional step |
| CD fails to push to `main` | Branch protection blocks direct pushes | CD opens a PR; enable "Allow GitHub Actions to create and approve pull requests" |
| `terraform destroy` hangs on VPC/subnets | A Kubernetes-created load balancer or ENI still exists | Destroy the platform layer first, delete `frontend-service`, wait 2-3 minutes |

## 14. Debugging command cheat-sheet

```bash
# --- AWS / Terraform ---
aws sts get-caller-identity                                  # which account am I?
terraform state list | wc -l                                  # what does Terraform think it owns?
terraform plan -refresh-only                                  # drift check, changes nothing
terraform output                                              # useful names/commands
aws eks describe-cluster --name taskflow-prod-cluster --region ap-southeast-2
aws eks describe-nodegroup --cluster-name taskflow-prod-cluster --nodegroup-name taskflow-prod-main --region ap-southeast-2 --query nodegroup.health
aws logs tail /aws/eks/taskflow-prod-cluster/cluster --follow --region ap-southeast-2     # control-plane logs
aws secretsmanager get-secret-value --secret-id taskflow/prod/db-credentials --region ap-southeast-2 --query SecretString --output text

# --- Kubernetes ---
kubectl get pods -A                                           # everything, every namespace
kubectl -n taskflow get pods -o wide                          # which node?
kubectl -n taskflow describe pod <pod>                        # events at the bottom explain most problems
kubectl -n taskflow logs deploy/taskflow-app --tail=100 -f
kubectl -n taskflow logs <pod> --previous                     # why did it crash?
kubectl get events -A --sort-by=.lastTimestamp | tail -30
kubectl top nodes ; kubectl top pods -A
kubectl -n taskflow exec -it deploy/auth-service -- sh        # shell inside a pod
kubectl -n taskflow get endpoints                             # does a Service have pods behind it?

# --- ArgoCD ---
kubectl -n argocd get applications
kubectl -n argocd describe application taskflow               # sync errors appear here
kubectl -n argocd logs deploy/argocd-repo-server --tail=50    # Helm render problems

# --- Helm (render locally before pushing) ---
helm lint helm/taskflow -f helm/taskflow/values.yaml -f helm/taskflow/values-eks.yaml
helm template t helm/taskflow -f helm/taskflow/values.yaml -f helm/taskflow/values-eks.yaml | less
```

A method that works for almost everything: **start at the symptom, then walk down**: Application (ArgoCD) -> Deployment -> ReplicaSet -> Pod -> `describe pod` events -> container logs -> node -> AWS resource.

## 15. Known limits and what to learn next

Honest list of what this setup does **not** do, in rough priority order:

1. **Frontend is plain HTTP.** Next step: AWS Load Balancer Controller + ALB Ingress + ACM certificate + Route 53 (+ WAF).
2. **Postgres runs in a pod** on one EBS disk (single point of failure). Production answer: RDS Multi-AZ; a backup CronJob into the S3 bucket is prepared but not deployed.
3. **No node autoscaling.** Pods scale (HPA); nodes do not. Learn Karpenter or Cluster Autoscaler.
4. **Single NAT gateway** (an AZ outage loses egress). Set `single_nat_gateway = false` for HA.
5. **Docker Hub rate limits.** Mirror images to ECR (`enable_ecr = true`) and pull through it.
6. **Terraform `kubernetes`/`helm` providers are 2.x**; 3.x has different syntax. Upgrade as a separate change.
7. **No image signing / vulnerability gating** in CI (Trivy/Cosign are good next steps).
8. **The old `k8s/` kustomize folder** is legacy; Helm + ArgoCD replaced it.

Suggested learning path: run it locally (GITOPS-NOTES) -> read the chart -> deploy to EKS following section 7 -> break things on purpose (delete a pod, scale to 0, push a bad tag, `kubectl edit` a Deployment and watch ArgoCD revert it) -> fix them with section 14.

## 16. Glossary

**AZ** availability zone, one data centre group in a region · **CRD** custom resource definition, extends the Kubernetes API (e.g. ServiceMonitor, ExternalSecret) · **DaemonSet** one pod per node · **Deployment** keeps N identical pods running · **StatefulSet** like Deployment for pods that need stable identity/storage · **PVC/PV** request for / piece of storage · **Probe** health check (readiness = can receive traffic; liveness = restart if failing) · **Drift** the live cluster differs from Git · **Reconcile** a controller moving the live state toward the desired state · **Lineage/serial** identifiers inside a Terraform state file; the higher serial with the same lineage is newer · **Taint (Terraform)** mark a resource to be replaced on the next apply · **SCP** organization-level policy that can forbid actions even for admins.
