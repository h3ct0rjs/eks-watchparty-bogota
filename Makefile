# EKS a 2.600 metros: todo se levanta y se destruye desde aquí.  `make help`
SHELL := /bin/bash
.SHELLFLAGS := -eu -o pipefail -c
.DEFAULT_GOAL := help

# El perfil se FUERZA: un AWS_PROFILE heredado del shell (p. ej. de otra cuenta) no
# cambia a dónde apunta la demo. Para usar otro: `make <target> PROFILE=otro`.
PROFILE ?= watchparty-ops
export AWS_PROFILE := $(PROFILE)
export DEMO_PROFILE := $(PROFILE)
export AWS_REGION ?= us-east-1
export AWS_DEFAULT_REGION := $(AWS_REGION)
export AWS_PAGER :=
export KUBECONFIG_ORIG := $(KUBECONFIG)
export KUBECONFIG := $(CURDIR)/.kube/config
export LOCAL_ZONE ?= us-east-1-bog-1a

PROJECT      ?= eks-2600m
AUTO_APPROVE ?= 0
TF_CLUSTER   := infra/cluster
TF_DNS       := infra/dns
BUILD        := .build
EVIDENCE     := docs/evidencia

# El bucket de estado lleva el ID de la cuenta; se calcula, no se escribe en el repo.
# GNU make 3.81 (el de macOS) no pasa las variables exportadas a $(shell ...):
# el perfil va explícito para no leer la cuenta del AWS_PROFILE del shell.
ACCOUNT_ID   := $(shell aws sts get-caller-identity --profile $(PROFILE) --query Account --output text 2>/dev/null)
STATE_BUCKET ?= $(ACCOUNT_ID)-$(PROJECT)-tf-state
BACKEND       = -backend-config=bucket=$(STATE_BUCKET) -backend-config=region=$(AWS_REGION) -backend-config=profile=$(AWS_PROFILE)
DNS_VARS      = -var aws_state_bucket=$(STATE_BUCKET) -var aws_state_profile=$(AWS_PROFILE) -var aws_state_region=$(AWS_REGION)

# La etiqueta de la imagen es un hash del contenido de app/: mismo código, misma imagen.
IMAGE_TAG = $(shell find app -type f -not -path '*/node_modules/*' -not -path '*/dist/*' -not -path '*/.venv/*' -not -path '*/__pycache__/*' -not -path '*/.*cache/*' | LC_ALL=C sort | xargs shasum | shasum | cut -c1-12)
LOCAL_IMAGE = $(PROJECT)-app:$(IMAGE_TAG)

# Carga .envrc (token de Cloudflare) si existe; nunca se versiona.
LOAD_ENV := if [ -f .envrc ]; then set -a; . ./.envrc; set +a; fi; export AWS_PROFILE=$(PROFILE)
TFO       = terraform -chdir=$(TF_CLUSTER) output -raw

define need_account
	@[ -n "$(ACCOUNT_ID)" ] || { echo "No pude obtener la cuenta del perfil $(PROFILE) (¿credenciales?)."; exit 1; }
endef

define confirm
	@if [ "$(AUTO_APPROVE)" != "1" ]; then \
	  read -r -p "$(1) Escribe 'si' para continuar: " ans; \
	  [ "$$ans" = "si" ] || { echo "Cancelado."; exit 1; }; \
	fi
endef

define need_cf_token
	@$(LOAD_ENV); [ -n "$${TF_VAR_cloudflare_api_token:-}" ] || { \
	  echo "Falta TF_VAR_cloudflare_api_token (ver .envrc.example)."; exit 1; }
endef

.PHONY: hooks kube-reset kube-forget kube-env undeploy replicas secrets-scan help check init plan apply kubeconfig build push deploy demo-latency demo-residency loadtest status destroy up down fmt test

help: ## Muestra esta ayuda
	@grep -hE '^[a-zA-Z_-]+:.*?## ' $(MAKEFILE_LIST) | awk 'BEGIN{FS=":.*?## "}{printf "  \033[36m%-16s\033[0m %s\n", $$1, $$2}'
	@echo; echo "  Variables: PROFILE=$(PROFILE) AWS_REGION=$(AWS_REGION) AUTO_APPROVE=0|1"

check: ## Verifica herramientas, credenciales y que la Local Zone esté habilitada
	@scripts/check.sh

init: ## Crea el bucket de estado si no existe e inicializa los dos stacks
	@[ -n "$(ACCOUNT_ID)" ] || { echo "Sin credenciales válidas para el perfil $(PROFILE)."; exit 1; }
	@if aws s3api head-bucket --bucket $(STATE_BUCKET) >/dev/null 2>&1; then \
	  echo "Bucket de estado: existe"; \
	else \
	  echo "Creando bucket de estado (versionado, privado)"; \
	  aws s3api create-bucket --bucket $(STATE_BUCKET) --region $(AWS_REGION) >/dev/null; \
	  aws s3api put-bucket-encryption --bucket $(STATE_BUCKET) --server-side-encryption-configuration '{"Rules":[{"ApplyServerSideEncryptionByDefault":{"SSEAlgorithm":"AES256"},"BucketKeyEnabled":true}]}'; \
	  aws s3api put-bucket-versioning --bucket $(STATE_BUCKET) --versioning-configuration Status=Enabled; \
	  aws s3api put-public-access-block --bucket $(STATE_BUCKET) --public-access-block-configuration BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true; \
	  aws s3api put-bucket-tagging --bucket $(STATE_BUCKET) --tagging 'TagSet=[{Key=project,Value=$(PROJECT)}]'; \
	fi
	@[ -f $(TF_CLUSTER)/terraform.tfvars ] || { echo "Falta $(TF_CLUSTER)/terraform.tfvars (copia terraform.tfvars.example)."; exit 1; }
	terraform -chdir=$(TF_CLUSTER) init -input=false -reconfigure $(BACKEND)
	terraform -chdir=$(TF_DNS) init -input=false -reconfigure $(BACKEND)

plan: ## terraform plan de los dos stacks (no cambia nada)
	$(need_account)
	$(need_cf_token)
	terraform -chdir=$(TF_CLUSTER) plan -input=false
	@$(LOAD_ENV); terraform -chdir=$(TF_DNS) plan -input=false $(DNS_VARS)

apply: ## Muestra el plan, pide confirmación y crea la infraestructura (clúster, luego DNS)
	$(need_account)
	$(need_cf_token)
	terraform -chdir=$(TF_CLUSTER) plan -input=false -out=tfplan
	$(call confirm,Esto CREA recursos con costo (≈ $$0.42/h).)
	terraform -chdir=$(TF_CLUSTER) apply -input=false tfplan
	@rm -f $(TF_CLUSTER)/tfplan
	@$(LOAD_ENV); terraform -chdir=$(TF_DNS) plan -input=false $(DNS_VARS) -out=tfplan
	$(call confirm,Esto crea los registros NS de delegación en Cloudflare.)
	@$(LOAD_ENV); terraform -chdir=$(TF_DNS) apply -input=false tfplan
	@rm -f $(TF_DNS)/tfplan
	@mkdir -p $(BUILD)

# Kubeconfig que usa TU terminal: la lista de $$KUBECONFIG si la tienes, o ~/.kube/config.
# Con una lista, aws/kubectl escriben el contexto en el primer archivo.
USER_KUBECONFIG ?= $(if $(KUBECONFIG_ORIG),$(KUBECONFIG_ORIG),$(HOME)/.kube/config)
USER_KC_FIRST := $(firstword $(subst :, ,$(USER_KUBECONFIG)))
UK := KUBECONFIG="$(USER_KUBECONFIG)"

kubeconfig: ## Escribe .kube/config del repo y deja el kubectl de tu terminal apuntando al clúster
	@mkdir -p .kube $(BUILD)
	@aws eks update-kubeconfig --name "$$($(TFO) cluster_name)" --region $(AWS_REGION) --profile $(PROFILE) --kubeconfig $(KUBECONFIG) --alias $(PROJECT) >/dev/null
	@chmod 600 $(KUBECONFIG)
	@prev="$$($(UK) kubectl config current-context 2>/dev/null || true)"; \
	if [ -n "$$prev" ] && [ "$$prev" != "$(PROJECT)" ]; then echo "$$prev" > $(BUILD)/prev-context; fi
	@if [ -f "$(USER_KC_FIRST)" ]; then cp -p "$(USER_KC_FIRST)" "$(USER_KC_FIRST).bak-$(PROJECT)"; fi
	@name="$$($(TFO) cluster_name)"; $(UK) aws eks update-kubeconfig --name "$$name" --region $(AWS_REGION) --profile $(PROFILE) --alias $(PROJECT) >/dev/null
	@echo "kubectl apunta ahora al contexto '$$($(UK) kubectl config current-context)'."
	@echo "  Escrito en $(USER_KC_FIRST) (copia previa: .bak-$(PROJECT))"
	@if [ -f $(BUILD)/prev-context ]; then echo "  Para volver a '$$(cat $(BUILD)/prev-context)':  make kube-reset"; fi

kube-reset: ## Devuelve tu kubectl al contexto que tenías antes de `make kubeconfig`
	@[ -f $(BUILD)/prev-context ] || { echo "No hay contexto anterior guardado."; exit 0; }; \
	$(UK) kubectl config use-context "$$(cat $(BUILD)/prev-context)"

kube-forget: ## Quita el contexto del clúster de tu kubeconfig (lo usa destroy)
	@export $(UK); \
	if kubectl config get-contexts -o name 2>/dev/null | grep -qx "$(PROJECT)"; then \
	  cl="$$(kubectl config view -o jsonpath='{.contexts[?(@.name=="$(PROJECT)")].context.cluster}')"; \
	  us="$$(kubectl config view -o jsonpath='{.contexts[?(@.name=="$(PROJECT)")].context.user}')"; \
	  cur="$$(kubectl config current-context 2>/dev/null || true)"; \
	  if [ "$$cur" = "$(PROJECT)" ]; then if [ -f $(BUILD)/prev-context ]; then kubectl config use-context "$$(cat $(BUILD)/prev-context)" >/dev/null; else kubectl config unset current-context >/dev/null; fi; fi; \
	  kubectl config delete-context "$(PROJECT)" >/dev/null; \
	  [ -z "$$cl" ] || kubectl config delete-cluster "$$cl" >/dev/null 2>&1 || true; \
	  [ -z "$$us" ] || kubectl config delete-user "$$us" >/dev/null 2>&1 || true; \
	  echo "Contexto '$(PROJECT)' quitado de tu kubeconfig."; fi

kube-env: ## Sesión de kubectl en tu shell:  eval "$$(make -s kube-env)"
	@[ -f $(KUBECONFIG) ] || $(MAKE) -s kubeconfig >&2
	@echo 'export KUBECONFIG="$(KUBECONFIG)"'
	@echo 'export AWS_PROFILE="$(PROFILE)" AWS_REGION="$(AWS_REGION)"'
	@echo '# Ejecuta:  eval "$$(make -s kube-env)"   y luego usa kubectl con normalidad' >&2

build: ## Construye la imagen (linux/amd64) de la app
	@if docker image inspect $(LOCAL_IMAGE) >/dev/null 2>&1; then echo "Imagen $(LOCAL_IMAGE): ya construida"; \
	else docker buildx build --platform linux/amd64 --load -t $(LOCAL_IMAGE) app; fi

push: build ## Publica la imagen en ECR y guarda su digest en .build/image
	@mkdir -p $(BUILD); repo="$$($(TFO) ecr_repository_url)"; name="$${repo#*/}"; \
	if ! aws ecr describe-images --repository-name "$$name" --image-ids imageTag=$(IMAGE_TAG) >/dev/null 2>&1; then \
	  aws ecr get-login-password | docker login --username AWS --password-stdin "$${repo%%/*}" >/dev/null; \
	  docker tag $(LOCAL_IMAGE) "$$repo:$(IMAGE_TAG)"; docker push "$$repo:$(IMAGE_TAG)"; \
	else echo "ECR ya tiene la etiqueta $(IMAGE_TAG)"; fi; \
	digest="$$(aws ecr describe-images --repository-name "$$name" --image-ids imageTag=$(IMAGE_TAG) --query 'imageDetails[0].imageDigest' --output text)"; \
	echo "$$repo@$$digest" > $(BUILD)/image; echo "Imagen fijada por digest: $$(cat $(BUILD)/image | sed -E 's/[0-9]{8}([0-9]{4})\./********\1./')"

deploy: kubeconfig ## Aplica k8s/ y espera a que bog.<dominio> e iad.<dominio> respondan
	@scripts/deploy.sh

demo-latency: ## «Ping» HTTP/TCP y percentiles contra Bogotá y N. Virginia
	@mkdir -p $(EVIDENCE)
	@python3 scripts/latency.py -n $${N:-200} "bogota=https://$$($(TFO) host_bog)" "virginia=https://$$($(TFO) host_iad)" | tee $(EVIDENCE)/demo-latency.txt

demo-residency: ## Escribe un dato, muestra dónde quedó, snapshot local, contraste y guardarraíl
	@mkdir -p $(EVIDENCE)
	@scripts/residency.sh 2>&1 | tee $(EVIDENCE)/demo-residency.txt

loadtest: ## Prueba de carga con k6 contra ambos sitios; reporte con p95/p99 en reports/
	@mkdir -p reports
	@URL_BOG="https://$$($(TFO) host_bog)" URL_IAD="https://$$($(TFO) host_iad)" REPORT_DIR=reports \
	  k6 run --quiet -e VUS=$${VUS:-10} -e DURATION=$${DURATION:-30s} -e ENDPOINT=$${ENDPOINT:-/ping} k8s/loadtest/k6.js
	@echo "Reporte: reports/loadtest.md y reports/loadtest.json"

status: ## Nodos por sitio, pods, ALB, volúmenes y costo acumulado
	@mkdir -p $(EVIDENCE)
	@scripts/status.sh 2>&1 | tee $(EVIDENCE)/status.txt

replicas: ## Estado global de las réplicas: deseadas/listas por workload y pods por zona
	@scripts/replicas.sh

undeploy: ## Baja la app (pods, ALB, volúmenes, snapshots, guardarraíl); el clúster sigue corriendo
	$(call confirm,Esto baja la app de la demo: pods / ALB / volúmenes y snapshots (se pierden los registros). El clúster NO se toca.)
	@scripts/teardown-k8s.sh
	@echo; echo "App abajo. El clúster sigue corriendo (y costando). Para volver a subirla: make deploy"

destroy: ## Borra ALB/volúmenes/snapshots, muestra el plan, pide confirmación y destruye todo
	$(need_account)
	$(need_cf_token)
	$(call confirm,Esto BORRA la demo: ALB / volúmenes / snapshots y luego toda la infraestructura.)
	@scripts/teardown-k8s.sh
	@$(LOAD_ENV); terraform -chdir=$(TF_DNS) plan -destroy -input=false $(DNS_VARS) -out=tfplan
	@$(LOAD_ENV); terraform -chdir=$(TF_DNS) apply -input=false tfplan; rm -f $(TF_DNS)/tfplan
	terraform -chdir=$(TF_CLUSTER) plan -destroy -input=false -out=tfplan
	$(call confirm,Último aviso: se destruye el clúster y la red.)
	terraform -chdir=$(TF_CLUSTER) apply -input=false tfplan
	@$(MAKE) -s kube-forget
	@rm -f $(TF_CLUSTER)/tfplan $(BUILD)/started $(BUILD)/image $(KUBECONFIG)
	@PROJECT=$(PROJECT) scripts/leftovers.sh

up: check init apply kubeconfig push deploy status ## Todo en orden: de cero a demo funcionando

down: destroy ## Destruye todo (alias de destroy)

hooks: ## Instala el hook de git que bloquea commits con secretos o archivos sensibles
	@git config core.hooksPath scripts/hooks && echo 'Hook pre-commit activo (scripts/hooks/pre-commit).'

secrets-scan: ## Busca secretos en lo que se publicaría (gitleaks; sin instalar: detect-secrets vía uvx)
	@if command -v gitleaks >/dev/null; then gitleaks dir . --redact --no-banner; \
	else git ls-files -co --exclude-standard | grep -vE 'package-lock.json|uv.lock|\.terraform\.lock\.hcl' | xargs uvx -q detect-secrets scan | jq -e '.results == {}' >/dev/null \
	  && echo 'Sin secretos detectados.' || { echo 'Posibles secretos: revisa con detect-secrets scan'; exit 1; }; fi

fmt: ## Formatea Terraform y Python
	terraform fmt -recursive infra
	cd app/backend && uv run -q ruff format -q . && uv run -q ruff check -q .

test: ## Pruebas del backend y typecheck de la web
	cd app/backend && env -u AWS_PROFILE uv run -q pytest -q
	cd app/web && npm run -s typecheck
