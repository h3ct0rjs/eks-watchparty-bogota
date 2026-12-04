# Red: una VPC regional más dos subnets dentro de la Local Zone de Bogotá.

module "vpc" {
  source  = "terraform-aws-modules/vpc/aws"
  version = "6.9.0"

  name = local.name
  cidr = var.vpc_cidr

  azs             = local.azs
  public_subnets  = var.regional_public_subnets
  private_subnets = var.regional_private_subnets

  enable_nat_gateway   = true
  single_nat_gateway   = true # demo: un solo NAT
  enable_dns_hostnames = true
  enable_dns_support   = true

  public_subnet_tags = {
    "kubernetes.io/role/elb" = "1"
  }
  private_subnet_tags = {
    "kubernetes.io/role/internal-elb" = "1"
  }
}

# S3 gateway endpoint: gratis, saca del NAT las capas de imágenes de ECR.
resource "aws_vpc_endpoint" "s3" {
  vpc_id            = module.vpc.vpc_id
  service_name      = "com.amazonaws.${var.aws_region}.s3"
  vpc_endpoint_type = "Gateway"
  route_table_ids   = module.vpc.private_route_table_ids

  tags = { Name = "${local.name}-s3" }
}

# ── Local Zone de Bogotá ─────────────────────────────────────────────────────
# Opt-in del zone group. Es idempotente si ya está habilitado. Destruir este
# recurso NO deshabilita la zona (el opt-out se pide a AWS Support).
resource "aws_ec2_availability_zone_group" "bog" {
  group_name    = var.local_zone_group
  opt_in_status = "opted-in"
}

# Las subnets de la Local Zone NO se pasan al clúster (EKS no puede poner sus
# ENI del control plane ahí). Solo las usan el node group `bog` y el ALB.
resource "aws_subnet" "bog_public" {
  vpc_id            = module.vpc.vpc_id
  cidr_block        = var.bog_public_subnet
  availability_zone = var.local_zone_name

  # Sin tag kubernetes.io/role/elb a propósito: el ALB de Bogotá recibe esta
  # subnet de forma explícita y el ALB regional nunca debe descubrirla.
  tags = { Name = "${local.name}-bog-public" }

  depends_on = [aws_ec2_availability_zone_group.bog]
}

resource "aws_subnet" "bog_private" {
  vpc_id            = module.vpc.vpc_id
  cidr_block        = var.bog_private_subnet
  availability_zone = var.local_zone_name

  tags = { Name = "${local.name}-bog-private" }

  depends_on = [aws_ec2_availability_zone_group.bog]
}

# Pública: sale por el Internet Gateway con IP del network border group de la zona.
resource "aws_route_table_association" "bog_public" {
  subnet_id      = aws_subnet.bog_public.id
  route_table_id = module.vpc.public_route_table_ids[0]
}

# Privada: NAT Gateway no existe en la Local Zone de Bogotá, así que la salida a
# internet de los nodos (ECR, APIs de AWS) va por el NAT regional en N. Virginia.
resource "aws_route_table_association" "bog_private" {
  subnet_id      = aws_subnet.bog_private.id
  route_table_id = module.vpc.private_route_table_ids[0]
}
