# Servicios REGIONALES que usa la app. Nada de esto vive en Colombia.
resource "aws_ecr_repository" "app" {
  name                 = "${local.name}/app"
  image_tag_mutability = "IMMUTABLE"
  force_delete         = true

  image_scanning_configuration {
    scan_on_push = true
  }
}

# Tabla para GET /regional: una llamada a un servicio que solo existe en us-east-1.
resource "aws_dynamodb_table" "demo" {
  name         = "${local.name}-regional"
  billing_mode = "PAY_PER_REQUEST"
  hash_key     = "pk"

  attribute {
    name = "pk"
    type = "S"
  }
}
