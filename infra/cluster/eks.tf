# Clúster EKS: control plane en la región y dos managed node groups,
# uno en una AZ de us-east-1 (`iad`) y otro en la Local Zone de Bogotá (`bog`).

module "eks" {
  source  = "terraform-aws-modules/eks/aws"
  version = "21.30.2"

  name               = local.name
  kubernetes_version = var.kubernetes_version

  endpoint_public_access       = true
  endpoint_public_access_cidrs = var.allowed_cidrs

  # Solo access entries (sin aws-auth ConfigMap).
  authentication_mode                      = "API"
  enable_cluster_creator_admin_permissions = true
  access_entries = {
    for arn in var.admin_principal_arns : arn => {
      principal_arn = arn
      policy_associations = {
        admin = {
          policy_arn   = "arn:aws:eks::aws:cluster-access-policy/AmazonEKSClusterAdminPolicy"
          access_scope = { type = "cluster" }
        }
      }
    }
  }

  vpc_id = module.vpc.vpc_id
  # Control plane: SOLO subnets regionales. Las de la Local Zone no van aquí.
  subnet_ids = module.vpc.private_subnets

  # Todo usa Pod Identity: no se crea el proveedor OIDC de IRSA.
  enable_irsa = false

  # EKS ya cifra los secrets con una llave administrada por AWS; no creamos KMS propio.
  create_kms_key    = false
  encryption_config = null

  enabled_log_types           = var.enabled_log_types
  create_cloudwatch_log_group = length(var.enabled_log_types) > 0

  addons = {
    vpc-cni = {
      addon_version  = var.addon_versions["vpc-cni"]
      before_compute = true
    }
    eks-pod-identity-agent = {
      addon_version  = var.addon_versions["eks-pod-identity-agent"]
      before_compute = true
    }
    kube-proxy = {
      addon_version = var.addon_versions["kube-proxy"]
    }
    coredns = {
      addon_version = var.addon_versions["coredns"]
      # Una réplica por sitio y el Service prefiere el endpoint de la misma zona:
      # un pod en Bogotá resuelve DNS en Bogotá, sin cruzar a N. Virginia.
      configuration_values = jsonencode({
        replicaCount        = 2
        trafficDistribution = "PreferSameZone"
        tolerations = [
          { key = "CriticalAddonsOnly", operator = "Exists" },
          { key = "node-role.kubernetes.io/control-plane", effect = "NoSchedule" },
          { key = "site", operator = "Equal", value = "bogota", effect = "NoSchedule" },
        ]
        topologySpreadConstraints = [
          {
            maxSkew           = 1
            topologyKey       = "topology.kubernetes.io/zone"
            whenUnsatisfiable = "DoNotSchedule"
            labelSelector     = { matchLabels = { "k8s-app" = "kube-dns" } }
          },
        ]
      })
    }
    aws-ebs-csi-driver = {
      addon_version = var.addon_versions["aws-ebs-csi-driver"]
      pod_identity_association = [
        {
          role_arn        = aws_iam_role.ebs_csi.arn
          service_account = "ebs-csi-controller-sa"
        },
      ]
      configuration_values = jsonencode({
        controller = {
          extraVolumeTags = { for k, v in local.tags : k => v if k != "terraform" }
        }
      })
    }
  }

  eks_managed_node_groups = {
    # 1 nodo en una AZ de us-east-1.
    iad = {
      subnet_ids     = [module.vpc.private_subnets[0]]
      instance_types = [var.instance_type_iad]
      min_size       = 1
      max_size       = 1
      desired_size   = 1

      labels = { site = "virginia" }
    }

    # Nodos en la subnet de la Local Zone. topology.kubernetes.io/zone lo pone
    # AWS (us-east-1-bog-1a); `site` y el taint son nuestros.
    bog = {
      # Se referencia la asociación (no la subnet) para que los nodos solo se
      # creen cuando la subnet ya tiene ruta de salida por el NAT regional.
      subnet_ids     = [aws_route_table_association.bog_private.subnet_id]
      instance_types = [var.instance_type_bog]
      min_size       = var.bog_node_count
      max_size       = var.bog_node_count
      desired_size   = var.bog_node_count

      labels = { site = "bogota" }
      taints = {
        site = {
          key    = "site"
          value  = "bogota"
          effect = "NO_SCHEDULE"
        }
      }
    }
  }
}
