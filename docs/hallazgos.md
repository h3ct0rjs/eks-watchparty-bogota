# Hallazgos: Local Zone de Bogotá

**Fecha de verificación: 2026-12-04.** Perfil `watchparty-ops`, región `us-east-1`.
Todo salió de la API o de la documentación oficial de AWS ese día, no de memoria.
`make check` repite las comprobaciones de la zona en cualquier momento.

## Zona

```
aws ec2 describe-availability-zones --region us-east-1 --all-availability-zones \
  --filters Name=zone-name,Values='us-east-1-bog-*'
```

| Campo | Valor |
|---|---|
| ZoneName | `us-east-1-bog-1a` |
| ZoneId | `use1-bog1-az1` |
| GroupName (zone group, para el opt-in) | `us-east-1-bog-1` |
| NetworkBorderGroup (de aquí salen las IP públicas) | `us-east-1-bog-1` |
| ParentZoneId | `use1-az2` (en esta cuenta se llama `us-east-1b`; el nombre cambia por cuenta, el ID no) |
| OptInStatus | `opted-in` (ya estaba habilitada; Terraform igual declara el opt-in) |
| State | `available` |

El nombre resultó ser el esperado, pero quedó confirmado y no asumido. Es la única zona del group.

## Cómputo

`aws ec2 describe-instance-type-offerings --location-type availability-zone --filters Name=location,Values=us-east-1-bog-1a`

- 33 tipos, solo tres familias: **C7i, M7i, R7i**, de `.large` a `.metal-48xl`.
- No hay T3/T4g, ni Graviton, ni GPU.
- La más pequeña es `.large` (2 vCPU). Se eligió **`c7i.large`** (4 GiB) por ser la más barata.

| Tipo | Bogotá (USD/h) | N. Virginia (USD/h) | Diferencia |
|---|---:|---:|---:|
| c7i.large | 0.0984 | 0.08925 | +10 % |
| m7i.large | 0.11113 | 0.1008 | +10 % |
| r7i.large | 0.14587 | 0.1323 | +10 % |

Fuente: AWS Price List API (`regionCode=us-east-1-bog-1`), On-Demand, Linux.

## Almacenamiento

- Tipos de volumen EBS con precio publicado en la zona: **gp3** (0.1218 USD/GB-mes), **gp2** (0.1523), **io1** (0.1904 + IOPS). No hay io2, st1 ni sc1. Coincide con la tabla de *AWS Local Zones features* (“gp2, gp3, and io1 volume types, EBS Snapshots”).
- **EBS Local Snapshots: soportado.** La guía de EBS dice que los snapshots locales existen en las Local Zones que tienen S3; la zona tiene *S3 One Zone-Infrequent Access* y hay precio `BOG1-EBS:SnapshotUsage` (0.0769 USD/GB-mes). Se piden con `CreateSnapshot --location local`; el parámetro solo es válido para volúmenes en Local Zones y, si se omite, **el snapshot se va a la región**.
- Restricciones de los snapshots locales (documentación): sin Fast Snapshot Restore, sin EBS direct APIs, sin Recycle Bin, sin archivado. Si el último snapshot de un volumen es local, los siguientes también deben serlo.
- Pendiente de comprobar en vivo: que `DescribeSnapshots` devuelva `AvailabilityZone=us-east-1-bog-1a` para el snapshot creado. Lo muestra `make demo-residency`.

## Red y balanceadores

- **Solo Application Load Balancer.** No hay NLB en la zona (tabla de features: “ALB”). La API de precios no devuelve ninguna entrada de ELB para `us-east-1-bog-1`, así que el precio por hora del ALB en Bogotá no se pudo verificar.
- En subnets de Local Zone el ALB no admite AWS WAF, mTLS ni targets Lambda (documentación de ELB).
- **No hay NAT Gateway** en la zona (columna vacía en la tabla de features, sin precio publicado). Las subnets privadas de Bogotá salen por el NAT regional.
- IPv4 pública en la zona: 0.005 USD/h, igual que en la región.

## EKS

- Versión más reciente (`aws eks describe-cluster-versions`): **1.37**, en soporte estándar hasta 2027-12-01.
- Documentación de EKS en Local Zones, confirmada: el control plane siempre corre en la región; las subnets de la zona **no** se pasan al crear el clúster; se admiten managed node groups, nodos autogestionados, volúmenes EBS y ALB; no hay Fargate.
- Módulo `terraform-aws-modules/eks/aws`: última versión **v21.30.2** (2026-11-17). Requiere Terraform ≥ 1.5.7 y provider AWS ≥ 6.59. La v21 renombra variables (`cluster_name`→`name`, `cluster_version`→`kubernetes_version`, `cluster_addons`→`addons`, `cluster_endpoint_public_access`→`endpoint_public_access`) y elimina el submódulo `aws-auth`.
- Addons por defecto para 1.37: vpc-cni `v1.22.4-eksbuild.14`, coredns `v1.14.7-eksbuild.35`, kube-proxy `v1.37.0-eksbuild.39`, eks-pod-identity-agent `v1.4.1-eksbuild.3`, aws-ebs-csi-driver `v1.69.0-eksbuild.1`.
- El addon de CoreDNS acepta `topologySpreadConstraints`, `tolerations` y `trafficDistribution` (`PreferSameZone`) en su configuración.

## Cuenta

- Cuota de vCPU On-Demand Standard: **5**. Dos `c7i.large` usan 4, así que Bogotá queda con un solo nodo y no hay margen para un reemplazo rolling de nodos. Subirla es una solicitud gratuita en Service Quotas.
- La cuenta no tenía bucket de estado, hosted zones ni repositorios ECR.

## Decisiones que salen de estos hallazgos

| Hallazgo | Decisión |
|---|---|
| Sin NAT en la zona | Nodos de Bogotá en subnet privada con salida por el NAT regional |
| Sin NLB | ALB con subnet explícita de la zona, vía AWS Load Balancer Controller |
| Solo `.large` o más | `c7i.large` en ambos sitios, para comparar con el mismo hardware |
| Snapshot regional por defecto | La app pide `Location=local` y una política IAM niega el snapshot regional de volúmenes de la zona |
| Cuota de 5 vCPU | 1 nodo por sitio |
