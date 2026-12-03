output "vpc_id" {
  description = "ID of the VPC"
  value       = aws_vpc.main.id
}

output "vpc_cidr" {
  description = "CIDR block of the VPC"
  value       = aws_vpc.main.cidr_block
}

output "public_subnet_ids" {
  description = "Public subnet IDs, ordered by AZ"
  value       = [for az in local.azs : aws_subnet.public[az].id]
}

output "private_subnet_ids" {
  description = "Private subnet IDs, ordered by AZ"
  value       = [for az in local.azs : aws_subnet.private[az].id]
}

output "availability_zones" {
  description = "AZs used by the subnets"
  value       = local.azs
}

output "nat_public_ips" {
  description = "Public IPs of the NAT gateways (the source IPs of all outbound traffic - allow-list these elsewhere)"
  value       = [for az in local.nat_azs : aws_eip.nat[az].public_ip]
}
