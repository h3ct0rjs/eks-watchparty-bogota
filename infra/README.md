# Infraestructura

Dos stacks de Terraform con estado remoto en S3 (locking nativo con `use_lockfile`). Se aplican en
orden y se destruyen en orden inverso; `make apply` y `make destroy` lo hacen por ti.

| Stack | Qué crea | Depende de |
|---|---|---|
| [`cluster/`](cluster) | VPC, subnets de la Local Zone, EKS, node groups, addons, controladores, Route 53, ACM, ECR, DynamoDB | — |
| [`dns/`](dns) | Registros NS en Cloudflare que delegan el subdominio a Route 53 | outputs de `cluster/` (remote state) |

El backend es parcial: bucket, región y perfil llegan por `-backend-config` desde el Makefile, así
que el repo no contiene ningún ID de cuenta.

## `cluster/`

| Archivo | Contenido |
|---|---|
| `versions.tf`, `backend.tf`, `providers.tf` | Versiones fijadas, backend S3, providers `aws` y `helm` |
| `variables.tf` | Entradas, todas con descripción; las que no tienen valor por defecto son obligatorias |
| `locals.tf` | Nombres, dominio, tags comunes y comprobación de que la Local Zone existe |
| `network.tf` | VPC regional, opt-in del zone group, subnets pública y privada en Bogotá |
| `eks.tf` | Clúster, addons (CoreDNS repartido por zona) y node groups `iad` y `bog` |
| `iam.tf` | Roles de Pod Identity: EBS CSI, LB Controller, external-dns y la app |
| `addons.tf` | Charts de Helm: AWS Load Balancer Controller y external-dns |
| `dns.tf` | Zona Route 53 delegada, certificado ACM y sus registros de validación |
| `app.tf` | ECR y la tabla DynamoDB de `/regional` |
| `outputs.tf` | Lo que consumen `scripts/env.sh` y el stack `dns/` |

Variables obligatorias (van en `terraform.tfvars`, que no se versiona; hay un `.example`):

| Variable | Para qué |
|---|---|
| `aws_profile` | Perfil de AWS CLI |
| `owner`, `ttl` | Tags comunes (`ttl` en formato `YYYY-MM-DD`) |
| `root_domain_name`, `dns_subdomain` | Zona raíz en Cloudflare y subdominio a delegar |

Las demás (CIDR, zona, tipos de instancia, versiones de addons, `allowed_cidrs`) tienen valores por
defecto documentados en `variables.tf`. Para ver el detalle generado:
`terraform-docs markdown table infra/cluster`.

## `dns/`

Lee los nameservers de la zona con `terraform_remote_state` y crea un registro NS por cada uno.
El token de Cloudflare (*Zone:Read* y *DNS:Edit*) entra **solo** por la variable de entorno
`TF_VAR_cloudflare_api_token`; está marcado como `sensitive` y nunca se escribe en un archivo versionado.

## Decisiones de seguridad de una demo

Están tomadas a propósito para una demo de corta vida; cámbialas antes de reutilizar esto en serio.

| Decisión | Riesgo | Cómo endurecer |
|---|---|---|
| Endpoint del API server público (`allowed_cidrs = 0.0.0.0/0`) | Expuesto a internet, protegido solo por IAM | Poner tu IP/32 en `terraform.tfvars` |
| Sin logs del control plane (`enabled_log_types = []`) | Sin auditoría | `["api", "audit", "authenticator"]` |
| Secrets cifrados con la llave administrada por AWS | Sin control propio de la llave | `create_kms_key = true` en `eks.tf` |
| Un solo NAT Gateway y un nodo por sitio | Sin alta disponibilidad | `single_nat_gateway = false`, más nodos |
| ECR y DynamoDB con cifrado por defecto de AWS, sin PITR | Sin llave propia ni recuperación | KMS propio y `point_in_time_recovery` |
| Zona Route 53 sin DNSSEC ni query logging | — | Habilitarlos si el dominio es permanente |
| Módulos fijados por versión exacta, no por commit | Confianza en el registry | Fijar por hash de commit |
