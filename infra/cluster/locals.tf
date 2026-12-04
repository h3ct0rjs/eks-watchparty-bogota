# Datos de la cuenta y valores derivados que comparten los demás archivos.

data "aws_caller_identity" "current" {}

# Solo se usa si `regional_azs` está vacío. Para que el resultado no cambie si AWS
# agrega zonas, fija `regional_azs` en terraform.tfvars.
data "aws_availability_zones" "regional" {
  state = "available"

  filter {
    name   = "opt-in-status"
    values = ["opt-in-not-required"]
  }
}

# Falla en el plan si el nombre de la zona no existe: no se asume, se consulta.
data "aws_availability_zone" "bog" {
  name                   = var.local_zone_name
  all_availability_zones = true
}

locals {
  name   = var.project
  domain = "${var.dns_subdomain}.${var.root_domain_name}"

  azs    = length(var.regional_azs) > 0 ? var.regional_azs : slice(data.aws_availability_zones.regional.names, 0, 2)
  iad_az = local.azs[0]

  hosts = {
    bog = "bog.${local.domain}"
    iad = "iad.${local.domain}"
  }

  tags = {
    project   = var.project
    owner     = var.owner
    ttl       = var.ttl
    terraform = "true"
  }

  # Namespaces/ServiceAccount de la app (deben coincidir con k8s/).
  app_service_account = "app"
  app_namespaces      = ["demo", "datos", "datos-contraste"]
}
