terraform {
  required_version = ">= 1.10"

  required_providers {
    cloudflare = {
      source  = "cloudflare/cloudflare"
      version = "~> 4.52" # v5 renombra cloudflare_record; se mantiene el patrón de referencia
    }
  }
}
