output "delegated_zone" {
  description = "FQDN delegado a Route 53."
  value       = "${local.subdomain}.${local.root_domain}"
}

output "nameservers" {
  description = "Nameservers de Route 53 publicados como registros NS en Cloudflare."
  value       = local.nameservers
}

output "verify_command" {
  description = "Comando para comprobar que la delegación ya propagó."
  value       = "dig +short NS ${local.subdomain}.${local.root_domain} @1.1.1.1"
}
