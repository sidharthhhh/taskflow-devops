# =============================================================================
#  VPC module
#
#  - Subnets are DERIVED from vpc_cidr with cidrsubnet() and spread across the
#    first `az_count` available AZs, so changing az_count scales the network
#    without hand-editing CIDR lists.
#        public  : /24 each  (load balancers, NAT)         10.0.0.0/24, 10.0.1.0/24 ...
#        private : /20 each  (nodes + pods; the AWS VPC CNI gives every pod a VPC
#                             IP, so private subnets must be large)
#                                                          10.0.16.0/20, 10.0.32.0/20 ...
#  - NAT: ONE shared gateway (cheap, single point of failure for egress) or one
#    per AZ (HA) via `single_nat_gateway`. Private route tables are always per-AZ,
#    so flipping the switch never recreates routing.
#  - S3 gateway endpoint (free): image-layer and S3 traffic bypasses the NAT.
#  - Default security group has NO rules (nothing can use it by accident).
#  - VPC flow logs to CloudWatch (optional) for network forensics.
# =============================================================================

data "aws_availability_zones" "available" {
  state = "available"

  filter {
    name   = "opt-in-status"
    values = ["opt-in-not-required"] # excludes Local/Wavelength zones
  }
}

locals {
  azs = slice(data.aws_availability_zones.available.names, 0, var.az_count)

  # index map keeps for_each keys stable (keyed by AZ name)
  az_index = { for i, az in local.azs : az => i }

  public_cidrs  = { for az, i in local.az_index : az => cidrsubnet(var.vpc_cidr, 8, i) }
  private_cidrs = { for az, i in local.az_index : az => cidrsubnet(var.vpc_cidr, 4, i + 1) }

  # AZs that get a NAT gateway: just the first one, or all of them
  nat_azs = var.single_nat_gateway ? slice(local.azs, 0, 1) : local.azs

  name = "${var.project_name}-${var.environment}"
}

# -----------------------------------------------------------------------------
# VPC + Internet Gateway
# -----------------------------------------------------------------------------
resource "aws_vpc" "main" {
  cidr_block           = var.vpc_cidr
  enable_dns_support   = true
  enable_dns_hostnames = true

  tags = {
    Name = "${local.name}-vpc"
  }
}

resource "aws_internet_gateway" "igw" {
  vpc_id = aws_vpc.main.id

  tags = {
    Name = "${local.name}-igw"
  }
}

# Nothing may use the default SG: it has no rules.
resource "aws_default_security_group" "default" {
  vpc_id = aws_vpc.main.id

  tags = {
    Name = "${local.name}-default-sg-no-rules"
  }
}

# -----------------------------------------------------------------------------
# Subnets
# -----------------------------------------------------------------------------
resource "aws_subnet" "public" {
  for_each = local.public_cidrs

  vpc_id                  = aws_vpc.main.id
  cidr_block              = each.value
  availability_zone       = each.key
  map_public_ip_on_launch = false # nothing in here needs an auto-assigned public IP

  tags = {
    Name                                        = "${local.name}-public-${each.key}"
    Type                                        = "Public"
    "kubernetes.io/role/elb"                    = "1"
    "kubernetes.io/cluster/${var.cluster_name}" = "shared"
  }
}

resource "aws_subnet" "private" {
  for_each = local.private_cidrs

  vpc_id            = aws_vpc.main.id
  cidr_block        = each.value
  availability_zone = each.key

  tags = {
    Name                                        = "${local.name}-private-${each.key}"
    Type                                        = "Private"
    "kubernetes.io/role/internal-elb"           = "1"
    "kubernetes.io/cluster/${var.cluster_name}" = "shared"
  }
}

# -----------------------------------------------------------------------------
# NAT gateway(s)
# -----------------------------------------------------------------------------
resource "aws_eip" "nat" {
  for_each = toset(local.nat_azs)

  domain = "vpc"

  tags = {
    Name = "${local.name}-nat-eip-${each.key}"
  }

  depends_on = [aws_internet_gateway.igw]
}

resource "aws_nat_gateway" "nat" {
  for_each = toset(local.nat_azs)

  allocation_id = aws_eip.nat[each.key].id
  subnet_id     = aws_subnet.public[each.key].id

  tags = {
    Name = "${local.name}-nat-${each.key}"
  }

  depends_on = [aws_internet_gateway.igw]
}

# -----------------------------------------------------------------------------
# Routing
# -----------------------------------------------------------------------------
resource "aws_route_table" "public" {
  vpc_id = aws_vpc.main.id

  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.igw.id
  }

  tags = {
    Name = "${local.name}-public-rt"
  }
}

resource "aws_route_table_association" "public" {
  for_each = aws_subnet.public

  subnet_id      = each.value.id
  route_table_id = aws_route_table.public.id
}

# One private route table per AZ; each points at its own NAT, or the shared one.
resource "aws_route_table" "private" {
  for_each = aws_subnet.private

  vpc_id = aws_vpc.main.id

  route {
    cidr_block     = "0.0.0.0/0"
    nat_gateway_id = aws_nat_gateway.nat[var.single_nat_gateway ? local.azs[0] : each.key].id
  }

  tags = {
    Name = "${local.name}-private-rt-${each.key}"
  }
}

resource "aws_route_table_association" "private" {
  for_each = aws_subnet.private

  subnet_id      = each.value.id
  route_table_id = aws_route_table.private[each.key].id
}

# -----------------------------------------------------------------------------
# S3 gateway endpoint (free) - keeps S3/ECR-layer traffic off the NAT gateway
# -----------------------------------------------------------------------------
data "aws_region" "current" {}

resource "aws_vpc_endpoint" "s3" {
  vpc_id            = aws_vpc.main.id
  service_name      = "com.amazonaws.${data.aws_region.current.region}.s3"
  vpc_endpoint_type = "Gateway"

  route_table_ids = concat(
    [aws_route_table.public.id],
    [for rt in aws_route_table.private : rt.id],
  )

  tags = {
    Name = "${local.name}-s3-endpoint"
  }
}

# -----------------------------------------------------------------------------
# VPC flow logs -> CloudWatch (optional)
# -----------------------------------------------------------------------------
resource "aws_cloudwatch_log_group" "flow_logs" {
  count = var.enable_flow_logs ? 1 : 0

  name              = "/aws/vpc/${local.name}/flow-logs"
  retention_in_days = var.flow_logs_retention_days
}

data "aws_iam_policy_document" "flow_logs_assume" {
  count = var.enable_flow_logs ? 1 : 0

  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRole"]

    principals {
      type        = "Service"
      identifiers = ["vpc-flow-logs.amazonaws.com"]
    }
  }
}

data "aws_iam_policy_document" "flow_logs_write" {
  count = var.enable_flow_logs ? 1 : 0

  statement {
    effect = "Allow"
    actions = [
      "logs:CreateLogStream",
      "logs:PutLogEvents",
      "logs:DescribeLogStreams",
    ]
    resources = ["${aws_cloudwatch_log_group.flow_logs[0].arn}:*"]
  }
}

resource "aws_iam_role" "flow_logs" {
  count = var.enable_flow_logs ? 1 : 0

  name               = "${local.name}-vpc-flow-logs"
  assume_role_policy = data.aws_iam_policy_document.flow_logs_assume[0].json
}

resource "aws_iam_role_policy" "flow_logs" {
  count = var.enable_flow_logs ? 1 : 0

  name   = "write-flow-logs"
  role   = aws_iam_role.flow_logs[0].id
  policy = data.aws_iam_policy_document.flow_logs_write[0].json
}

resource "aws_flow_log" "vpc" {
  count = var.enable_flow_logs ? 1 : 0

  vpc_id                   = aws_vpc.main.id
  traffic_type             = "REJECT" # only dropped traffic: the useful part, ~10x cheaper than ALL
  log_destination_type     = "cloud-watch-logs"
  log_destination          = aws_cloudwatch_log_group.flow_logs[0].arn
  iam_role_arn             = aws_iam_role.flow_logs[0].arn
  max_aggregation_interval = 600
}
