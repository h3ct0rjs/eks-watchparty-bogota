# Delegación del subdominio: registros NS en Cloudflare que apuntan a Route 53.

# Lee los NS de la zona Route53 creada por infra/cluster.
data "terraform_remote_state" "cluster" {
  backend = "s3"
  config = {
    bucket  = var.aws_state_bucket
    key     = var.aws_state_key
    region  = var.aws_state_region
    profile = var.aws_state_profile
  }
}

locals {
  # try(): permite `plan` aunque infra/cluster aún no se haya aplicado (0 cambios).
  nameservers = try(data.terraform_remote_state.cluster.outputs.zone_nameservers, [])
  subdomain   = try(data.terraform_remote_state.cluster.outputs.dns_subdomain, "")
  root_domain = try(data.terraform_remote_state.cluster.outputs.root_domain_name, "")
}

data "cloudflare_zone" "root" {
  count = local.root_domain == "" ? 0 : 1
  name  = local.root_domain
}

# 4 registros NS en Cloudflare que delegan <sub>.<raíz> a Route53.
resource "cloudflare_record" "ns_delegation" {
  for_each = toset(local.nameservers)

  zone_id = data.cloudflare_zone.root[0].id
  name    = local.subdomain
  type    = "NS"
  content = each.value
  ttl     = 60
  proxied = false
  comment = "Delegación a Route53 (eks-2600m) - gestionado por Terraform"
}
