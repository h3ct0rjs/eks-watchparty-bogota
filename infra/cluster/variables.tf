# Todo lo que depende de la cuenta o del dominio entra por aquí.
# Los valores reales van en terraform.tfvars, que no se versiona.

# ── Cuenta ───────────────────────────────────────────────────────────────────
variable "aws_profile" {
  type        = string
  description = "Perfil de AWS CLI con el que se crea todo."
}

variable "aws_region" {
  type        = string
  default     = "us-east-1"
  description = "Región padre de la Local Zone. El control plane vive aquí."
}

# ── Tags comunes ─────────────────────────────────────────────────────────────
variable "project" {
  type        = string
  default     = "eks-2600m"
  description = "Tag `project` y prefijo de nombres."
}

variable "owner" {
  type        = string
  description = "Tag `owner`."
}

variable "ttl" {
  type        = string
  description = "Tag `ttl`: fecha (YYYY-MM-DD) a partir de la cual todo esto se puede borrar."

  validation {
    condition     = can(regex("^\\d{4}-\\d{2}-\\d{2}$", var.ttl))
    error_message = "ttl debe tener formato YYYY-MM-DD."
  }
}

# ── Local Zone (verificado en docs/hallazgos.md) ─────────────────────────────
variable "local_zone_name" {
  type        = string
  default     = "us-east-1-bog-1a"
  description = "Nombre de la Local Zone de Bogotá."
}

variable "local_zone_group" {
  type        = string
  default     = "us-east-1-bog-1"
  description = "Zone group de la Local Zone (para el opt-in)."
}

# ── Red ──────────────────────────────────────────────────────────────────────
variable "vpc_cidr" {
  type        = string
  default     = "10.0.0.0/16"
  description = "CIDR de la VPC. Todas las subnets de abajo deben caber dentro."

  validation {
    condition     = can(cidrhost(var.vpc_cidr, 0))
    error_message = "vpc_cidr debe ser un CIDR IPv4 válido."
  }
}

variable "regional_azs" {
  type        = list(string)
  default     = []
  description = "AZ regionales (mínimo 2). Vacío = las dos primeras de la región. El nodo `iad` va en la primera."

  validation {
    condition     = length(var.regional_azs) == 0 || length(var.regional_azs) >= 2
    error_message = "EKS necesita subnets en al menos dos AZ regionales."
  }
}

variable "regional_public_subnets" {
  type        = list(string)
  default     = ["10.0.0.0/24", "10.0.1.0/24"]
  description = "Subnets públicas regionales, una por AZ: NAT Gateway y ALB regional."
}

variable "regional_private_subnets" {
  type        = list(string)
  default     = ["10.0.16.0/20", "10.0.32.0/20"]
  description = "Subnets privadas regionales, una por AZ: ENI del control plane y nodo `iad`."
}

variable "bog_public_subnet" {
  type        = string
  default     = "10.0.100.0/24"
  description = "Subnet pública en la Local Zone: aquí vive el ALB de Bogotá."
}

variable "bog_private_subnet" {
  type        = string
  default     = "10.0.112.0/20"
  description = "Subnet privada en la Local Zone: aquí viven los nodos de Bogotá."
}

# ── Clúster ──────────────────────────────────────────────────────────────────
variable "kubernetes_version" {
  type        = string
  default     = "1.37"
  description = "Última versión soportada por EKS al 2026-12-04."
}

variable "allowed_cidrs" {
  type        = list(string)
  default     = ["0.0.0.0/0"]
  description = "CIDRs con acceso al endpoint público del API server. El valor por defecto lo deja abierto a internet (protegido solo por IAM): en un uso real pon tu IP/32."
}

variable "admin_principal_arns" {
  type        = list(string)
  default     = []
  description = "ARNs de IAM adicionales con acceso admin (access entries). Quien aplica ya queda como admin."
}

variable "enabled_log_types" {
  type        = list(string)
  default     = []
  description = "Logs del control plane a CloudWatch (regional). Vacío = sin costo ni logs."
}

variable "instance_type_iad" {
  type        = string
  default     = "c7i.large"
  description = "Tipo de instancia del nodo regional. Igual al de Bogotá para comparar con el mismo hardware."
}

variable "instance_type_bog" {
  type        = string
  default     = "c7i.large"
  description = "La más pequeña ofrecida en us-east-1-bog-1a (solo hay C7i, M7i y R7i)."
}

variable "bog_node_count" {
  type        = number
  default     = 1
  description = "Nodos en Bogotá. Cada c7i.large usa 2 vCPU de la cuota On-Demand Standard de la cuenta."

  validation {
    condition     = var.bog_node_count >= 1
    error_message = "La demo necesita al menos un nodo en Bogotá."
  }
}

variable "addon_versions" {
  type = map(string)
  default = {
    "vpc-cni"                = "v1.22.4-eksbuild.14"
    "coredns"                = "v1.14.7-eksbuild.35"
    "kube-proxy"             = "v1.37.0-eksbuild.39"
    "eks-pod-identity-agent" = "v1.4.1-eksbuild.3"
    "aws-ebs-csi-driver"     = "v1.69.0-eksbuild.1"
  }
  description = "Versiones por defecto de EKS para Kubernetes 1.37 (describe-addon-versions, 2026-12-04)."
}

# ── DNS ──────────────────────────────────────────────────────────────────────
variable "root_domain_name" {
  type        = string
  description = "Zona raíz (vive en Cloudflare). El stack infra/dns delega el subdominio."
}

variable "dns_subdomain" {
  type        = string
  description = "Subdominio delegado a Route53. Se crean bog.<sub>.<raíz> e iad.<sub>.<raíz>."
}
