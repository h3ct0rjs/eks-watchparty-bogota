# Mismo bucket que infra/cluster, key distinta. Bucket/región/perfil por -backend-config.
terraform {
  backend "s3" {
    key          = "eks-2600m/dns.tfstate"
    use_lockfile = true
    encrypt      = true
  }
}

provider "cloudflare" {
  api_token = var.cloudflare_api_token
}
