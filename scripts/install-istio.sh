#!/usr/bin/env bash
# =============================================================================
# install-istio.sh - Install Istio service mesh and deploy microservices
# =============================================================================
# Usage: ./scripts/install-istio.sh [OPTIONS]
# Options:
#   --istio-version   Istio version to install (default: 1.21.0)
#   --profile         Istio installation profile (default: demo)
#   --namespace       Application namespace    (default: microservices)
#   --dry-run         Print commands without executing
#   --skip-istio      Skip Istio install (only deploy manifests)
# =============================================================================
set -euo pipefail

# ─── Colour helpers ──────────────────────────────────────────────────────────
RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'
BLUE='\033[0;34m'; CYAN='\033[0;36m'; NC='\033[0m'

log_info()    { echo -e "${BLUE}[INFO]${NC}    $*"; }
log_success() { echo -e "${GREEN}[SUCCESS]${NC} $*"; }
log_warn()    { echo -e "${YELLOW}[WARN]${NC}    $*"; }
log_error()   { echo -e "${RED}[ERROR]${NC}   $*" >&2; }
log_step()    { echo -e "\n${CYAN}══════════════════════════════════════════${NC}"; echo -e "${CYAN}  STEP: $*${NC}"; echo -e "${CYAN}══════════════════════════════════════════${NC}"; }

# ─── Defaults ────────────────────────────────────────────────────────────────
ISTIO_VERSION="1.21.0"
ISTIO_PROFILE="demo"
NAMESPACE="microservices"
DRY_RUN=false
SKIP_ISTIO=false
ISTIO_INSTALL_DIR="${HOME}/.istio"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

# ─── Argument parsing ────────────────────────────────────────────────────────
while [[ $# -gt 0 ]]; do
  case $1 in
    --istio-version) ISTIO_VERSION="$2";  shift 2 ;;
    --profile)       ISTIO_PROFILE="$2";  shift 2 ;;
    --namespace)     NAMESPACE="$2";      shift 2 ;;
    --dry-run)       DRY_RUN=true;        shift   ;;
    --skip-istio)    SKIP_ISTIO=true;     shift   ;;
    *)               log_error "Unknown option: $1"; exit 1 ;;
  esac
done

run() {
  if $DRY_RUN; then
    log_warn "[DRY-RUN] Would run: $*"
  else
    eval "$@"
  fi
}

# ─── Prerequisite checks ─────────────────────────────────────────────────────
log_step "Checking prerequisites"

check_cmd() {
  if ! command -v "$1" &>/dev/null; then
    log_error "Required command not found: $1"
    exit 1
  fi
  log_info "$1: $(command -v "$1")"
}

check_cmd kubectl
check_cmd curl
check_cmd tar

if ! kubectl cluster-info &>/dev/null; then
  log_error "Cannot connect to Kubernetes cluster. Check KUBECONFIG."
  exit 1
fi

CLUSTER=$(kubectl config current-context)
log_success "Connected to cluster: ${CLUSTER}"

K8S_VERSION=$(kubectl version --client -o json | python3 -c \
  "import sys, json; v=json.load(sys.stdin)['clientVersion']; print(f\"{v['major']}.{v['minor']}\")" 2>/dev/null || echo "unknown")
log_info "kubectl client version: ${K8S_VERSION}"

# ─── Download istioctl ───────────────────────────────────────────────────────
if ! $SKIP_ISTIO; then
  log_step "Downloading istioctl v${ISTIO_VERSION}"

  ISTIO_DIR="${ISTIO_INSTALL_DIR}/istio-${ISTIO_VERSION}"
  ISTIOCTL="${ISTIO_DIR}/bin/istioctl"

  if [[ -f "$ISTIOCTL" ]]; then
    log_info "istioctl already downloaded: $ISTIOCTL"
  else
    mkdir -p "${ISTIO_INSTALL_DIR}"
    ISTIO_TARBALL="istio-${ISTIO_VERSION}-linux-amd64.tar.gz"
    DOWNLOAD_URL="https://github.com/istio/istio/releases/download/${ISTIO_VERSION}/${ISTIO_TARBALL}"

    log_info "Downloading from: ${DOWNLOAD_URL}"
    run curl -sL "${DOWNLOAD_URL}" -o "/tmp/${ISTIO_TARBALL}"
    run tar -xzf "/tmp/${ISTIO_TARBALL}" -C "${ISTIO_INSTALL_DIR}"
    run rm -f "/tmp/${ISTIO_TARBALL}"

    log_success "istioctl downloaded to: ${ISTIOCTL}"
  fi

  # Add to PATH for this session
  export PATH="${ISTIO_DIR}/bin:${PATH}"

  # Verify
  run istioctl version --remote=false

  # ─── Install Istio ─────────────────────────────────────────────────────────
  log_step "Installing Istio (profile: ${ISTIO_PROFILE})"

  log_info "Running pre-install checks..."
  run istioctl x precheck || true

  log_info "Installing Istio with profile: ${ISTIO_PROFILE}"
  run istioctl install \
    --set profile="${ISTIO_PROFILE}" \
    --set values.global.proxy.resources.requests.cpu=100m \
    --set values.global.proxy.resources.requests.memory=128Mi \
    --set values.global.proxy.resources.limits.cpu=500m \
    --set values.global.proxy.resources.limits.memory=256Mi \
    --set values.pilot.resources.requests.cpu=200m \
    --set values.pilot.resources.requests.memory=256Mi \
    -y

  log_info "Waiting for Istio control plane to be ready..."
  run kubectl wait \
    --for=condition=Available \
    --timeout=300s \
    -n istio-system \
    deployment/istiod

  run kubectl get pods -n istio-system
  log_success "Istio control plane installed successfully"
fi

# ─── Label namespace for sidecar injection ───────────────────────────────────
log_step "Creating and labelling application namespace: ${NAMESPACE}"

run kubectl create namespace "${NAMESPACE}" \
  --dry-run=client -o yaml | kubectl apply -f -

run kubectl label namespace "${NAMESPACE}" \
  istio-injection=enabled \
  name="${NAMESPACE}" \
  --overwrite

INJECTION_STATUS=$(kubectl get namespace "${NAMESPACE}" \
  -o jsonpath='{.metadata.labels.istio-injection}' 2>/dev/null || echo "none")
log_info "Namespace ${NAMESPACE} istio-injection label: ${INJECTION_STATUS}"

# ─── Apply Kubernetes manifests ──────────────────────────────────────────────
log_step "Applying Kubernetes manifests"

K8S_DIR="${REPO_ROOT}/k8s"
ISTIO_DIR_MANIFESTS="${REPO_ROOT}/istio"

if [[ ! -d "$K8S_DIR" ]]; then
  log_error "k8s/ directory not found at: ${K8S_DIR}"
  exit 1
fi

log_info "Applying K8s manifests from: ${K8S_DIR}"
run kubectl apply -f "${K8S_DIR}/namespace.yaml"
run kubectl apply -f "${K8S_DIR}/api-gateway.yaml"
run kubectl apply -f "${K8S_DIR}/user-service.yaml"
run kubectl apply -f "${K8S_DIR}/order-service.yaml"
run kubectl apply -f "${K8S_DIR}/product-service.yaml"

log_info "Waiting for application deployments to be ready..."
for deploy in api-gateway user-service order-service product-service; do
  run kubectl rollout status deployment/"${deploy}" \
    -n "${NAMESPACE}" \
    --timeout=300s || log_warn "Deployment ${deploy} rollout check failed - check manually"
done

# ─── Apply Istio configuration ───────────────────────────────────────────────
log_step "Applying Istio configuration"

if [[ ! -d "$ISTIO_DIR_MANIFESTS" ]]; then
  log_warn "istio/ directory not found at: ${ISTIO_DIR_MANIFESTS} — skipping Istio config"
else
  log_info "Applying Istio manifests from: ${ISTIO_DIR_MANIFESTS}"
  run kubectl apply -f "${ISTIO_DIR_MANIFESTS}/gateway.yaml"
  run kubectl apply -f "${ISTIO_DIR_MANIFESTS}/virtual-service.yaml"
  run kubectl apply -f "${ISTIO_DIR_MANIFESTS}/destination-rule.yaml"
  run kubectl apply -f "${ISTIO_DIR_MANIFESTS}/peer-authentication.yaml"
  run kubectl apply -f "${ISTIO_DIR_MANIFESTS}/circuit-breaker.yaml"
  log_success "Istio configuration applied"
fi

# ─── Verify with istioctl analyze ────────────────────────────────────────────
log_step "Verifying Istio configuration with istioctl analyze"

if command -v istioctl &>/dev/null; then
  log_info "Running istioctl analyze..."
  run istioctl analyze -n "${NAMESPACE}" --suppress "IST0102" || {
    log_warn "istioctl analyze found issues — review above output"
  }
  log_success "Istio analysis complete"
else
  log_warn "istioctl not in PATH — skipping analysis"
fi

# ─── Get access details ───────────────────────────────────────────────────────
log_step "Retrieving service access information"

if ! $DRY_RUN; then
  log_info "Istio Ingress Gateway:"
  kubectl get svc istio-ingressgateway -n istio-system 2>/dev/null || true

  log_info "Application pods:"
  kubectl get pods -n "${NAMESPACE}" -o wide

  log_info "Istio config status:"
  kubectl get gateway,virtualservice,destinationrule,peerauthentication \
    -n "${NAMESPACE}" 2>/dev/null || true

  INGRESS_IP=$(kubectl get svc istio-ingressgateway -n istio-system \
    -o jsonpath='{.status.loadBalancer.ingress[0].ip}' 2>/dev/null || true)
  INGRESS_HOSTNAME=$(kubectl get svc istio-ingressgateway -n istio-system \
    -o jsonpath='{.status.loadBalancer.ingress[0].hostname}' 2>/dev/null || true)
  INGRESS_PORT=$(kubectl get svc istio-ingressgateway -n istio-system \
    -o jsonpath='{.spec.ports[?(@.name=="http2")].port}' 2>/dev/null || echo "80")

  INGRESS_HOST="${INGRESS_IP:-${INGRESS_HOSTNAME:-<PENDING>}}"

  cat <<ACCESS

$(echo -e "${GREEN}╔══════════════════════════════════════════════════════════════╗${NC}")
$(echo -e "${GREEN}║        MICROSERVICES INSTALLATION COMPLETE                    ║${NC}")
$(echo -e "${GREEN}╚══════════════════════════════════════════════════════════════╝${NC}")

$(echo -e "${CYAN}Access Endpoints (via Istio Ingress Gateway):${NC}")
  Base URL:         http://${INGRESS_HOST}:${INGRESS_PORT}
  Users API:        http://${INGRESS_HOST}:${INGRESS_PORT}/users
  Orders API:       http://${INGRESS_HOST}:${INGRESS_PORT}/orders
  Products API:     http://${INGRESS_HOST}:${INGRESS_PORT}/products

$(echo -e "${CYAN}Test the services:${NC}")
  curl http://${INGRESS_HOST}:${INGRESS_PORT}/users
  curl http://${INGRESS_HOST}:${INGRESS_PORT}/orders
  curl http://${INGRESS_HOST}:${INGRESS_PORT}/products

$(echo -e "${CYAN}Kiali Dashboard (service mesh observability):${NC}")
  # Port-forward Kiali
  kubectl port-forward svc/kiali -n istio-system 20001:20001 &
  # Open: http://localhost:20001

$(echo -e "${CYAN}Distributed Tracing (Jaeger):${NC}")
  kubectl port-forward svc/jaeger -n istio-system 16686:16686 &
  # Open: http://localhost:16686

$(echo -e "${CYAN}Metrics (Prometheus):${NC}")
  kubectl port-forward svc/prometheus -n istio-system 9090:9090 &
  # Open: http://localhost:9090

$(echo -e "${CYAN}Verify mTLS:${NC}")
  istioctl authn tls-check user-service.${NAMESPACE}.svc.cluster.local

$(echo -e "${CYAN}Useful Commands:${NC}")
  # Check proxy status for all pods
  istioctl proxy-status -n ${NAMESPACE}

  # Inspect Envoy config for a pod
  istioctl proxy-config cluster \$(kubectl get pod -n ${NAMESPACE} -l app=api-gateway -o name | head -1) -n ${NAMESPACE}

  # Watch service mesh traffic
  kubectl logs -n ${NAMESPACE} -l app=api-gateway -c istio-proxy --tail=20 -f

ACCESS
fi

log_success "Istio installation and configuration completed."
