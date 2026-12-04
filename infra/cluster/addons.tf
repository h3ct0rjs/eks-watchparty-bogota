# AWS Load Balancer Controller: crea el ALB de Bogotá (subnet explícita de la
# Local Zone) y el ALB regional a partir de los Ingress de k8s/.
resource "helm_release" "aws_load_balancer_controller" {
  name       = "aws-load-balancer-controller"
  repository = "https://aws.github.io/eks-charts"
  chart      = "aws-load-balancer-controller"
  version    = "3.7.1"
  namespace  = "kube-system"

  values = [yamlencode({
    clusterName  = module.eks.cluster_name
    region       = var.aws_region
    vpcId        = module.vpc.vpc_id # IMDS no es alcanzable desde pods (hop limit 1)
    replicaCount = 1                 # un solo nodo regional
    defaultTags  = { for k, v in local.tags : k => v if k != "terraform" }
    serviceAccount = {
      create = true
      name   = "aws-load-balancer-controller"
    }
  })]

  depends_on = [module.eks, module.lbc_pod_identity]
}

# external-dns: publica bog.<dominio> e iad.<dominio> apuntando a cada ALB.
resource "helm_release" "external_dns" {
  name             = "external-dns"
  repository       = "https://kubernetes-sigs.github.io/external-dns/"
  chart            = "external-dns"
  version          = "1.24.0"
  namespace        = "external-dns"
  create_namespace = true

  values = [yamlencode({
    provider      = { name = "aws" }
    sources       = ["ingress"]
    domainFilters = [local.domain]
    policy        = "sync" # borra los registros cuando se borra el Ingress
    registry      = "txt"
    txtOwnerId    = module.eks.cluster_name
    interval      = "30s"
    env = [
      { name = "AWS_DEFAULT_REGION", value = var.aws_region },
    ]
    serviceAccount = {
      create = true
      name   = "external-dns"
    }
  })]

  depends_on = [module.eks, module.external_dns_pod_identity]
}
