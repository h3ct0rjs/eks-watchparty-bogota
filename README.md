# EKS a 2.600 metros

Demo reproducible para una charla de 30 minutos: un clúster de Amazon EKS con el control plane en
`us-east-1` y el data plane repartido entre N. Virginia y la **AWS Local Zone de Bogotá**
(`us-east-1-bog-1a`). Muestra dos cosas:

1. **Latencia**: la misma imagen respondiendo desde Bogotá y desde N. Virginia, lado a lado.
2. **Residencia de datos**: un dato que se escribe en Colombia y se queda en Colombia, con evidencia
   tomada de la API de EC2, y lo que honestamente **no** se queda.

> La infraestructura cuesta ≈ 0.42 USD/h, así que solo está encendida durante la charla.
> Las URL de ejemplo de este README no responden el resto del tiempo: levanta la tuya con `make up`.

Lo verificado sobre la zona (instancias, EBS, balanceadores) está en [`docs/hallazgos.md`](docs/hallazgos.md).

## Arquitectura

```mermaid
flowchart LR
  user([Público / celular]) -->|bog.DOMINIO| albb
  user -->|iad.DOMINIO| albi
  cf[Cloudflare<br/>zona raíz] -. NS .-> r53[Route 53<br/>zona delegada]

  subgraph region[us-east-1 · N. Virginia]
    cp[Control plane EKS 1.37<br/>etcd]
    albi[ALB regional]
    subgraph iad[Node group iad · 1× c7i.large]
      appi[app-iad]
      dnsi[CoreDNS]
      ctl[LB Controller · external-dns · EBS CSI]
      sti[datos-iad + EBS gp3<br/>contraste]
    end
    ddb[(DynamoDB)]
    nat[NAT Gateway]
    reg[ECR · ACM · KMS · CloudWatch]
  end

  subgraph lz[us-east-1-bog-1a · Local Zone Bogotá]
    albb[ALB en la zona]
    subgraph bog[Node group bog · 1× c7i.large · taint site=bogota]
      appb[app-bog]
      dnsb[CoreDNS]
      stb[datos-bog + EBS gp3 local]
    end
    snap[(Snapshot local<br/>S3 en la zona)]
  end

  albb --> appb
  albi --> appi
  appb <-->|/cross| appi
  appb -->|/regional| ddb
  appi -->|/regional| ddb
  stb --> snap
  cp -. kubelet .- bog
  bog -. salida a internet .-> nat
```

- Una VPC `10.0.0.0/16`. Subnets regionales en dos AZ y una subnet pública y otra privada en la Local Zone.
- Las subnets de la zona **no** se pasan al clúster: solo las usan el node group `bog` y el ALB de Bogotá.
- CoreDNS corre con una réplica por zona (`topologySpreadConstraints`) y el Service usa
  `trafficDistribution: PreferSameZone`: un pod de Bogotá resuelve DNS en Bogotá.
- Permisos de pods con EKS Pod Identity; acceso al clúster con access entries.
- DNS: la zona `SUBDOMINIO.RAIZ` vive en Route 53 y se delega desde Cloudflare con un stack aparte
  (`infra/dns`) que lee los NS por `terraform_remote_state`.

## Estructura

| Ruta | Contenido |
|---|---|
| `infra/cluster/` | VPC, subnets de la Local Zone, EKS, node groups, addons, LB Controller, external-dns, Route 53, ACM, ECR, DynamoDB |
| `infra/dns/` | Delegación NS en Cloudflare. Ambos stacks están documentados en [`infra/README.md`](infra/README.md) |
| `app/backend/` | API en FastAPI (Python 3.14, uv) |
| `app/web/` | Página en TypeScript (Vite), servida por la misma imagen |
| `k8s/` | Manifiestos (plantillas `envsubst`), guardarraíl y prueba de carga k6 |
| `scripts/` | Lo que ejecutan los targets de `make` |
| `docs/hallazgos.md` | Verificación de la Local Zone, con fecha |
| `docs/evidencia/` | Salidas de `make status`, `demo-latency` y `demo-residency`. Se generan en local y no se versionan |

## Requisitos

- Terraform ≥ 1.10, AWS CLI v2, kubectl, Helm, Docker (buildx), jq, envsubst, k6, Python 3, dig, openssl.
- Un perfil de AWS con permisos de administración. El Makefile **fuerza** `PROFILE=watchparty-ops`
  aunque el shell tenga otro `AWS_PROFILE`; para cambiarlo: `make <target> PROFILE=otro`.
- La zona raíz del dominio en Cloudflare y un token con *Zone:Read* y *DNS:Edit*.
- Cuota de al menos 4 vCPU On-Demand Standard en `us-east-1`.

`make check` valida todo esto sin crear nada.

## Cómo correrlo

```bash
git clone https://github.com/h3ct0rjs/eks-watchparty-bogota.git && cd eks-watchparty-bogota
make hooks                                   # bloquea commits con secretos

cp .envrc.example .envrc                     # pon el token de Cloudflare; no se versiona
cp infra/cluster/terraform.tfvars.example infra/cluster/terraform.tfvars   # dominio, owner, ttl

make check      # herramientas, credenciales, zona habilitada
make up         # init → apply → kubeconfig → build → push → deploy → status   (≈ 25 min)
make down       # borra ALB, volúmenes y snapshots; luego destruye todo
```

`make up` y `make down` muestran el plan y piden escribir `si`. `AUTO_APPROVE=1` salta la pregunta.
Cada target se puede correr solo y repetir: `make help` los lista.

| Target | Qué hace |
|---|---|
| `check` | Herramientas, credenciales, zona habilitada, cuota |
| `init` | Crea el bucket de estado si falta e inicializa los dos stacks |
| `plan` / `apply` | Plan y creación (clúster, luego DNS) |
| `kubeconfig` | Escribe `.kube/config` en el repo y deja el `kubectl` de tu terminal en el contexto `eks-2600m` (respeta tu `$KUBECONFIG`; deja copia `.bak-eks-2600m`). `make kube-reset` vuelve al anterior; `make destroy` lo quita |
| `kube-env` | Deja `kubectl` apuntando al clúster en tu terminal: `eval "$(make -s kube-env)"` |
| `build` / `push` | Imagen `linux/amd64`, etiquetada por hash del contenido y desplegada por digest |
| `deploy` | Espera el certificado, aplica `k8s/` y espera a que ambos sitios respondan |
| `demo-latency` | «Ping» HTTP/TCP y percentiles contra los dos sitios |
| `demo-residency` | Escritura, evidencia, snapshot local, contraste y guardarraíl |
| `loadtest` | k6 contra ambos sitios; deja `reports/loadtest.md` con p95 y p99 |
| `status` | Nodos por sitio, pods, ALB, volúmenes y costo acumulado |
| `replicas` | Réplicas deseadas y listas de todo el clúster, y en qué zona corre cada una |
| `undeploy` | Baja solo la app (pods, ALB, volúmenes, snapshots); el clúster queda corriendo. `make deploy` la vuelve a subir |
| `destroy` | Limpieza de recursos creados por Kubernetes y `terraform destroy` |

## Costo estimado

| Recurso | USD/h |
|---|---:|
| Control plane EKS | 0.100 |
| Nodo `iad` (c7i.large, us-east-1) | 0.089 |
| Nodo `bog` (c7i.large, Bogotá) | 0.098 |
| NAT Gateway (más $0.045/GB) | 0.045 |
| ALB regional | 0.023 |
| ALB en Bogotá | ~0.03 (sin precio publicado en la API; estimado) |
| 4 direcciones IPv4 públicas | 0.020 |
| EBS, DynamoDB on-demand, Route 53, ECR | ~0.01 |
| **Total** | **≈ 0.42 USD/h (≈ 10 USD/día)** |

`make status` muestra el tiempo arriba y el costo acumulado aproximado. Todo lleva los tags
`project`, `owner` y `ttl`. Después de `make down` solo quedan el bucket de estado y el opt-in de la zona.

## La app

La misma imagen corre en los dos sitios; lo único que cambia es dónde se programa el pod.

| Endpoint | Qué responde |
|---|---|
| `GET /whoami` | Sitio, zona del nodo, nodo, pod y tipo de instancia |
| `GET /ping` | Respuesta mínima, para medir ida y vuelta |
| `GET /local` | Trabajo solo en memoria |
| `GET /regional` | Llama a DynamoDB en us-east-1 y desglosa DNS, TCP, TLS y la llamada |
| `GET /cross` | Llama al pod del otro sitio por la VPC y devuelve el tiempo entre zonas |
| `GET /metrics` | Histogramas Prometheus por endpoint |
| `POST /data/records`, `GET /data/evidence` | Residencia: escribir y ver dónde quedó (solo en los StatefulSet) |
| `POST /data/snapshot` | Crea un snapshot; exige el token del presentador |

**Sobre el «ping»**: los ALB no responden ICMP. La página y `make demo-latency` miden por HTTPS el
tiempo de conexión (TCP + TLS) y el tiempo de respuesta, y lo dicen así en pantalla.

La página es pública mientras la demo esté arriba. Las escrituras están acotadas (200 caracteres,
5 por segundo, 500 registros) y crear snapshots requiere un token que solo vive en un Secret del clúster.

## Residencia de datos

Lo que **sí** queda en Colombia:

- Los bytes del registro: un volumen EBS gp3 cifrado, creado en `us-east-1-bog-1a`.
- El snapshot de ese volumen, pedido con `Location=local` (EBS Local Snapshots, S3 dentro de la zona).
- El pod que lo procesa y el ALB que termina TLS.

Tres guardarraíles lo sostienen:

1. `StorageClass ebs-bogota` con `WaitForFirstConsumer` y `allowedTopologies` de la zona.
2. `ValidatingAdmissionPolicy` en el namespace `datos`: los PVC solo pueden usar `ebs-bogota`, los pods
   deben llevar `nodeSelector site=bogota`, y nadie puede redefinir esa StorageClass hacia otra zona.
3. Política IAM en el rol de la app: se niega `CreateSnapshot` regional para volúmenes de la zona.

### Lo que NO queda en Colombia

| Qué | Dónde vive | Por qué importa |
|---|---|---|
| Control plane de EKS y etcd | us-east-1 | Todos los objetos de Kubernetes, incluidos Secrets y ConfigMaps. No pongas datos regulados ahí |
| Imágenes de contenedor | ECR, us-east-1 | El código y lo que se hornee en la imagen |
| Certificado TLS | ACM, us-east-1 | La llave privada la custodia un servicio regional |
| Llave de cifrado de EBS | KMS, us-east-1 | El volumen está en Bogotá; su llave, no |
| Llamadas a la API de EC2/EBS, CloudTrail | us-east-1 | Los metadatos (IDs, tags, nombres) son regionales |
| Logs y métricas | CloudWatch, us-east-1 | Desactivados por defecto (`enabled_log_types = []`). Si los activas, o envías logs de la app, salen del país |
| DynamoDB de `/regional` | us-east-1 | Es justamente el ejemplo de servicio regional |
| DNS | Route 53 (global) y Cloudflare | Nombres de host |
| Salida a internet de los nodos | NAT Gateway regional | No hay NAT en la zona |
| Tráfico de gestión | Enlace zona–región | kubelet, CNI y Pod Identity hablan con la región |

Además, Bogotá es **una sola zona**: sin la región no hay control plane, y no hay segunda zona local
para alta disponibilidad. Residencia y resiliencia tiran en direcciones distintas; dilo en la charla.

## Guion de demo (5 minutos)

Antes de empezar: `make status` en una terminal y `https://bog.DOMINIO` en el navegador.

**0:00 · Un clúster, dos sitios**

```bash
kubectl get nodes -L site,topology.kubernetes.io/zone,node.kubernetes.io/instance-type
```

Debe verse un nodo con `site=virginia` en una AZ `us-east-1x` y otro con `site=bogota` en
`us-east-1-bog-1a`. Un solo control plane. El label de zona lo puso AWS.

**0:45 · La misma app, dos lugares**

```bash
curl -s https://bog.DOMINIO/whoami | jq
curl -s https://iad.DOMINIO/whoami | jq
```

Misma imagen, distinto `zone`. Pide al público abrir `https://bog.DOMINIO` en el celular.

**1:30 · Latencia**

En la página: **Lanzar** con `/ping`. Las dos tarjetas se llenan a la vez y el histograma muestra dos
grupos separados: Bogotá a la izquierda. Luego, en la terminal:

```bash
make demo-latency
```

Debe verse la tabla con TCP connect, TLS, p50, p95 y p99 por sitio y la frase final
«bogota responde N× más rápido». Aclara que es un ping HTTP, no ICMP.

**2:30 · Lo que la zona no arregla**

En la página: **/regional** y **/cross**. Desde Bogotá, llegar a DynamoDB cuesta el viaje a Virginia;
desde Virginia es casi cero. `/cross` muestra ese mismo viaje entre pods. Mensaje: la Local Zone
acerca el cómputo al usuario, no acerca los servicios regionales.

**3:15 · Residencia**

```bash
make demo-residency
```

Debe verse, en orden: el registro escrito; la evidencia con `zona_del_volumen_segun_EC2:
us-east-1-bog-1a`; el snapshot con su zona de almacenamiento en la tabla de `describe-snapshots`;
el contraste con un volumen en `us-east-1a` y snapshot regional; y el rechazo del API server:

```
The persistentvolumeclaims "fuga-a-virginia" is invalid: : ValidatingAdmissionPolicy 'residencia-pvc'
... denied request: Residencia de datos: en este namespace los PVC deben usar la StorageClass 'ebs-bogota' ...
```

**4:30 · Honestidad**

El script termina con la lista de lo que no queda en Colombia. Ciérralo con la tabla de arriba.

Plan B si el Wi-Fi falla: corre los targets antes de la charla; `docs/evidencia/` guarda sus salidas en tu máquina (no se versiona) y `reports/loadtest.md` los percentiles.

## Antes de publicar o contribuir

Este repo no contiene secretos, IDs de cuenta ni estado de Terraform, y está armado para que siga así:

- `.gitignore` excluye `terraform.tfvars`, `*.tfstate`, planes, `.envrc`, `.kube/` y `.build/`.
- El token de Cloudflare entra solo por `TF_VAR_cloudflare_api_token`; el bucket de estado y el perfil,
  por `-backend-config`. El token del presentador se genera dentro del clúster.
- `make hooks` instala un hook de git (`scripts/hooks/pre-commit`) que bloquea el commit si hay archivos
  sensibles, el token real, llaves o ARN con ID de cuenta, y corre gitleaks. `make secrets-scan` revisa
  lo que se publicaría. [`.pre-commit-config.yaml`](.pre-commit-config.yaml) ofrece lo mismo para quien use `pre-commit`.
- En GitHub, activa *Secret scanning* y *Push protection* (gratis en repos públicos).

Las concesiones de seguridad propias de una demo están en [`infra/README.md`](infra/README.md).

## Limitaciones conocidas

- Un nodo por sitio (cuota de 5 vCPU de la cuenta). Sin redundancia.
- El endpoint del API server queda público; limita `allowed_cidrs` a tu IP en `terraform.tfvars`.
- La latencia que ve el público depende de su red, no solo de AWS.
- El precio por hora del ALB en Bogotá es una estimación.

## Licencia

[MIT](LICENSE).
