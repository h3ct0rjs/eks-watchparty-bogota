# Outputs: los consumen scripts/env.sh (despliegue) e infra/dns (remote state).

output "cluster_name" {
  description = "Nombre del clúster EKS (para `aws eks update-kubeconfig`)."
  value       = module.eks.cluster_name
}

output "aws_region" {
  description = "Región del control plane."
  value       = var.aws_region
}

output "project" {
  description = "Valor del tag `project`; los scripts lo usan para encontrar y limpiar recursos."
  value       = var.project
}

output "owner" {
  description = "Valor del tag `owner`."
  value       = var.owner
}

output "ttl" {
  description = "Valor del tag `ttl`."
  value       = var.ttl
}

output "domain" {
  description = "Zona delegada en Route53."
  value       = local.domain
}

output "host_bog" {
  description = "FQDN del sitio de Bogotá (ALB dentro de la Local Zone)."
  value       = local.hosts.bog
}

output "host_iad" {
  description = "FQDN del sitio de N. Virginia (ALB regional)."
  value       = local.hosts.iad
}

output "certificate_arn" {
  description = "ARN del certificado ACM que usan los dos ALB."
  value       = aws_acm_certificate.this.arn
}

output "local_zone_name" {
  description = "Nombre de la Local Zone; lo usan la StorageClass y el guardarraíl."
  value       = var.local_zone_name
}

output "local_zone_info" {
  description = "Lo que AWS dice de la zona (no lo que asumimos)."
  value = {
    zone_id              = data.aws_availability_zone.bog.zone_id
    group_name           = data.aws_availability_zone.bog.group_name
    network_border_group = data.aws_availability_zone.bog.network_border_group
    parent_zone_name     = data.aws_availability_zone.bog.parent_zone_name
    opt_in_status        = aws_ec2_availability_zone_group.bog.opt_in_status
  }
}

output "iad_az" {
  description = "AZ regional del nodo `iad` y del volumen de contraste."
  value       = local.iad_az
}

output "bog_public_subnet_id" {
  description = "Subnet explícita del ALB de Bogotá."
  value       = aws_subnet.bog_public.id
}

output "regional_public_subnet_ids" {
  description = "Subnets del ALB regional."
  value       = module.vpc.public_subnets
}

output "ecr_repository_url" {
  description = "Repositorio ECR de la imagen de la app."
  value       = aws_ecr_repository.app.repository_url
}

output "dynamodb_table" {
  description = "Tabla DynamoDB regional que consulta GET /regional."
  value       = aws_dynamodb_table.demo.name
}

# ── Consumidos por infra/dns vía terraform_remote_state ─────────────────────
output "zone_nameservers" {
  description = "NS de la zona Route 53. Los publica infra/dns en Cloudflare."
  value       = aws_route53_zone.this.name_servers
}

output "dns_subdomain" {
  description = "Subdominio delegado, sin la zona raíz."
  value       = var.dns_subdomain
}

output "root_domain_name" {
  description = "Zona raíz en Cloudflare."
  value       = var.root_domain_name
}
