# El token nunca va en tfvars: se exporta como TF_VAR_cloudflare_api_token.

variable "cloudflare_api_token" {
  type        = string
  sensitive   = true
  description = "Token con Zone:Read + DNS:Edit sobre la zona raíz. Exportar como TF_VAR_cloudflare_api_token."
}

variable "aws_state_bucket" {
  type        = string
  description = "Bucket S3 con el state de infra/cluster."
}

variable "aws_state_profile" {
  type        = string
  description = "Perfil de AWS para leer ese state."
}

variable "aws_state_region" {
  type        = string
  default     = "us-east-1"
  description = "Región del bucket de estado."
}

variable "aws_state_key" {
  type        = string
  default     = "eks-2600m/cluster.tfstate"
  description = "Key del state de infra/cluster (debe coincidir con su backend.tf)."
}
