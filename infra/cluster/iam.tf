# Todos los permisos de pods usan EKS Pod Identity (sin IRSA ni OIDC provider).
data "aws_iam_policy_document" "pod_identity_trust" {
  statement {
    actions = ["sts:AssumeRole", "sts:TagSession"]
    principals {
      type        = "Service"
      identifiers = ["pods.eks.amazonaws.com"]
    }
  }
}

# ── EBS CSI driver ───────────────────────────────────────────────────────────
resource "aws_iam_role" "ebs_csi" {
  name_prefix        = "${local.name}-ebs-csi-"
  assume_role_policy = data.aws_iam_policy_document.pod_identity_trust.json
}

resource "aws_iam_role_policy_attachment" "ebs_csi" {
  role       = aws_iam_role.ebs_csi.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonEBSCSIDriverPolicyV2"
}

# ── AWS Load Balancer Controller ─────────────────────────────────────────────
module "lbc_pod_identity" {
  source  = "terraform-aws-modules/eks-pod-identity/aws"
  version = "2.12.0"

  name                            = "${local.name}-lbc"
  attach_aws_lb_controller_policy = true

  associations = {
    this = {
      cluster_name    = module.eks.cluster_name
      namespace       = "kube-system"
      service_account = "aws-load-balancer-controller"
    }
  }
}

# ── external-dns ─────────────────────────────────────────────────────────────
module "external_dns_pod_identity" {
  source  = "terraform-aws-modules/eks-pod-identity/aws"
  version = "2.12.0"

  name                          = "${local.name}-external-dns"
  attach_external_dns_policy    = true
  external_dns_hosted_zone_arns = [aws_route53_zone.this.arn]

  associations = {
    this = {
      cluster_name    = module.eks.cluster_name
      namespace       = "external-dns"
      service_account = "external-dns"
    }
  }
}

# ── App de demo ──────────────────────────────────────────────────────────────
resource "aws_iam_role" "app" {
  name_prefix        = "${local.name}-app-"
  assume_role_policy = data.aws_iam_policy_document.pod_identity_trust.json
}

data "aws_iam_policy_document" "app" {
  statement {
    sid       = "RegionalDynamo"
    actions   = ["dynamodb:GetItem", "dynamodb:PutItem"]
    resources = [aws_dynamodb_table.demo.arn]
  }

  statement {
    sid       = "EvidenciaSoloLectura"
    actions   = ["ec2:DescribeVolumes", "ec2:DescribeSnapshots"]
    resources = ["*"]
  }

  statement {
    sid       = "SnapshotDeVolumenesDelProyecto"
    actions   = ["ec2:CreateSnapshot"]
    resources = ["arn:aws:ec2:${var.aws_region}:${data.aws_caller_identity.current.account_id}:volume/*"]
    condition {
      test     = "StringEquals"
      variable = "aws:ResourceTag/project"
      values   = [var.project]
    }
  }

  statement {
    sid       = "SnapshotEtiquetado"
    actions   = ["ec2:CreateSnapshot"]
    resources = ["arn:aws:ec2:${var.aws_region}::snapshot/*"]
    condition {
      test     = "StringEquals"
      variable = "aws:RequestTag/project"
      values   = [var.project]
    }
  }

  statement {
    sid       = "TagsAlCrearSnapshot"
    actions   = ["ec2:CreateTags"]
    resources = ["arn:aws:ec2:${var.aws_region}::snapshot/*"]
    condition {
      test     = "StringEquals"
      variable = "ec2:CreateAction"
      values   = ["CreateSnapshot"]
    }
  }

  # Guardarraíl en IAM (patrón de la guía de EBS Local Snapshots): un volumen de
  # la Local Zone no puede producir un snapshot regional. Aunque el código de la
  # app pidiera `Location=regional`, EC2 lo niega.
  statement {
    sid       = "NegarSnapshotRegionalDeVolumenEnBogota"
    effect    = "Deny"
    actions   = ["ec2:CreateSnapshot", "ec2:CreateSnapshots"]
    resources = ["*"]
    condition {
      test     = "StringEquals"
      variable = "ec2:Location"
      values   = ["regional"]
    }
    condition {
      test     = "StringEquals"
      variable = "ec2:SourceAvailabilityZone"
      values   = [var.local_zone_name]
    }
  }
}

resource "aws_iam_role_policy" "app" {
  name   = "app"
  role   = aws_iam_role.app.id
  policy = data.aws_iam_policy_document.app.json
}

resource "aws_eks_pod_identity_association" "app" {
  for_each = toset(local.app_namespaces)

  cluster_name    = module.eks.cluster_name
  namespace       = each.value
  service_account = local.app_service_account
  role_arn        = aws_iam_role.app.arn
}
