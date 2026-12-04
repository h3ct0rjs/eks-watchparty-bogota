# Versiones fijadas. El módulo EKS v21 exige Terraform >= 1.5.7 y AWS >= 6.59;
# `use_lockfile` del backend S3 exige Terraform >= 1.10.

terraform {
  required_version = ">= 1.10"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 6.75"
    }
    helm = {
      source  = "hashicorp/helm"
      version = "~> 3.3"
    }
  }
}
