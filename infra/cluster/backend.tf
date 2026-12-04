# Backend parcial: bucket, región y perfil llegan por -backend-config desde el
# Makefile (`make init`), así no queda ningún ID de cuenta en el repo.
# El locking es nativo de S3 (use_lockfile, Terraform >= 1.10): no hay DynamoDB.
terraform {
  backend "s3" {
    key          = "eks-2600m/cluster.tfstate"
    use_lockfile = true
    encrypt      = true
  }
}
