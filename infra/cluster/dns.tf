# Zona delegada. Los NS los publica el stack infra/dns en Cloudflare, igual que
# en la implementación de referencia (lab/ → lab-dns/).
resource "aws_route53_zone" "this" {
  name          = local.domain
  force_destroy = true # external-dns deja registros; el destroy no debe atascarse
}

# Un certificado para los dos sitios. ACM es regional (us-east-1) aunque el ALB
# de Bogotá termine TLS dentro de la Local Zone.
resource "aws_acm_certificate" "this" {
  domain_name               = local.hosts.bog
  subject_alternative_names = [local.hosts.iad]
  validation_method         = "DNS"

  lifecycle {
    create_before_destroy = true
  }
}

# Registros de validación. No se usa aws_acm_certificate_validation: el
# certificado solo se emite cuando la delegación NS (infra/dns) ya propagó, y
# eso ocurre después de este apply. `make deploy` espera a que esté ISSUED.
resource "aws_route53_record" "acm_validation" {
  for_each = {
    for o in aws_acm_certificate.this.domain_validation_options : o.domain_name => {
      name   = o.resource_record_name
      type   = o.resource_record_type
      record = o.resource_record_value
    }
  }

  zone_id         = aws_route53_zone.this.zone_id
  name            = each.value.name
  type            = each.value.type
  records         = [each.value.record]
  ttl             = 60
  allow_overwrite = true
}
