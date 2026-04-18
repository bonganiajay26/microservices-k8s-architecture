# 06 - Microservices Architecture with Istio Service Mesh

A production-grade microservices deployment on Kubernetes with Istio providing mTLS encryption, traffic management, circuit breaking, observability, and canary deployments.

---

## Architecture Overview

```
  ┌──────────────────────────────────────────────────────────────────────────┐
  │                  Microservices with Istio Service Mesh                   │
  └──────────────────────────────────────────────────────────────────────────┘

  External Client
       │
       │ HTTP/HTTPS
       ▼
  ┌─────────────────────┐
  │   Istio Gateway     │  ← Terminates TLS, enforces ingress policy
  │   (port 80 / 443)   │
  └─────────┬───────────┘
            │
            │ VirtualService routing
            ▼
  ┌─────────────────────┐
  │   API Gateway       │  ← nginx reverse proxy, routes by URL prefix
  │   (nginx:1.25)      │
  └──────┬──────┬───────┘
         │      │        │
    /users  /orders  /products
         │      │        │
  ┌──────▼──┐ ┌─▼──────┐ ┌▼────────────┐
  │  User   │ │ Order  │ │  Product    │
  │ Service │ │Service │ │  Service    │
  │(py:3.11)│ │(py:311)│ │  (py:3.11) │
  └─────────┘ └────────┘ └────────────┘
       ↕ mTLS    ↕ mTLS       ↕ mTLS
  ─────────────────────────────────────
       Envoy Sidecar Proxies (Istio)
  ─────────────────────────────────────
  All inter-service traffic is:
    • Mutually authenticated (mTLS STRICT)
    • Encrypted (TLS 1.3)
    • Observable (distributed tracing + metrics)
    • Circuit-broken (outlierDetection)
    • Retry-able (VirtualService retries)

  ┌──────────────────────────────────────────┐
  │         Istio Control Plane              │
  │  istiod: Pilot + Citadel + Galley        │
  │  Certificate authority for mTLS certs    │
  └──────────────────────────────────────────┘

  ┌──────────────────────────────────────────┐
  │           Observability Stack            │
  │  Kiali (mesh topology)                   │
  │  Jaeger (distributed tracing)            │
  │  Prometheus (metrics)                    │
  │  Grafana (dashboards)                    │
  └──────────────────────────────────────────┘
```

---

## Prerequisites

| Tool       | Version    | Purpose                              | Install                                            |
|------------|------------|--------------------------------------|----------------------------------------------------|
| kubectl    | >= 1.28    | Kubernetes CLI                       | https://kubernetes.io/docs/tasks/tools/            |
| Helm       | >= 3.12    | Kubernetes package manager           | https://helm.sh/docs/intro/install/                |
| istioctl   | >= 1.21    | Istio CLI                            | Installed by script (see Step 1)                   |
| Docker     | >= 24.0    | Container runtime                    | https://docs.docker.com/get-docker/                |
| curl       | any        | HTTP testing                         | Pre-installed on most systems                      |
| Kubernetes | >= 1.28    | Cluster (minikube/kind/GKE/EKS/AKS) | https://kubernetes.io/docs/setup/                  |

Minimum cluster resources: **4 CPU cores, 8 GB RAM** (Istio control plane + 4 services).

---

## Step 1: Install Istio

```bash
# Make the install script executable
chmod +x scripts/install-istio.sh

# Install Istio and deploy all services (automated)
./scripts/install-istio.sh

# Install with custom options
./scripts/install-istio.sh \
  --istio-version 1.21.0 \
  --profile demo \
  --namespace microservices

# Dry run — see what would happen without executing
./scripts/install-istio.sh --dry-run

# Manual installation (if you prefer step-by-step)
# 1. Download istioctl
curl -sL https://istio.io/downloadIstio | ISTIO_VERSION=1.21.0 sh -
export PATH="$PWD/istio-1.21.0/bin:$PATH"

# 2. Pre-install checks
istioctl x precheck

# 3. Install with demo profile (includes Kiali, Jaeger, Prometheus, Grafana)
istioctl install --set profile=demo -y

# 4. Verify installation
kubectl get pods -n istio-system
istioctl version
```

---

## Step 2: Enable Sidecar Injection

```bash
# The namespace.yaml already includes the istio-injection: enabled label.
# Apply it, then verify:
kubectl apply -f k8s/namespace.yaml

# Verify label is set
kubectl get namespace microservices --show-labels

# Expected output contains: istio-injection=enabled

# If you need to add the label manually:
kubectl label namespace microservices istio-injection=enabled --overwrite

# Verify Istio is configured to inject into this namespace
istioctl analyze -n microservices
```

---

## Step 3: Deploy Services

```bash
# Apply all Kubernetes manifests
kubectl apply -f k8s/namespace.yaml
kubectl apply -f k8s/api-gateway.yaml
kubectl apply -f k8s/user-service.yaml
kubectl apply -f k8s/order-service.yaml
kubectl apply -f k8s/product-service.yaml

# Verify all pods are running with Istio sidecars (2/2 containers)
kubectl get pods -n microservices

# Expected output:
# NAME                              READY   STATUS    RESTARTS   AGE
# api-gateway-xxx-yyy               2/2     Running   0          30s
# user-service-xxx-yyy              2/2     Running   0          30s
# order-service-xxx-yyy             2/2     Running   0          30s
# product-service-xxx-yyy           2/2     Running   0          30s

# Each pod should show 2/2 (app + istio-proxy sidecar)

# Check pod logs
kubectl logs -n microservices -l app=user-service -c user-service --tail=20
kubectl logs -n microservices -l app=user-service -c istio-proxy --tail=20
```

---

## Step 4: Apply Istio Configuration

```bash
# Apply Gateway, VirtualServices, DestinationRules, PeerAuthentication, CircuitBreaker
kubectl apply -f istio/gateway.yaml
kubectl apply -f istio/virtual-service.yaml
kubectl apply -f istio/destination-rule.yaml
kubectl apply -f istio/peer-authentication.yaml
kubectl apply -f istio/circuit-breaker.yaml

# Verify all Istio resources
kubectl get gateway,virtualservice,destinationrule,peerauthentication \
  -n microservices

# Validate configuration with istioctl
istioctl analyze -n microservices

# Check proxy sync status
istioctl proxy-status -n microservices
```

---

## Step 5: Test Traffic Routing

```bash
# Get the Istio Ingress Gateway address
INGRESS_IP=$(kubectl get svc istio-ingressgateway -n istio-system \
  -o jsonpath='{.status.loadBalancer.ingress[0].ip}')

# If using minikube:
# INGRESS_IP=$(minikube ip)
# INGRESS_PORT=$(kubectl get svc istio-ingressgateway -n istio-system \
#   -o jsonpath='{.spec.ports[?(@.name=="http2")].nodePort}')

# Test all service routes
echo "Testing /users endpoint:"
curl -s http://${INGRESS_IP}/users | python3 -m json.tool

echo "Testing /orders endpoint:"
curl -s http://${INGRESS_IP}/orders | python3 -m json.tool

echo "Testing /products endpoint:"
curl -s http://${INGRESS_IP}/products | python3 -m json.tool

# Test specific resources
curl -s http://${INGRESS_IP}/users/1    | python3 -m json.tool
curl -s http://${INGRESS_IP}/orders/1001 | python3 -m json.tool
curl -s http://${INGRESS_IP}/products/201 | python3 -m json.tool

# Test health endpoints
curl -s http://${INGRESS_IP}/health

# Load test to generate traffic (requires hey or wrk)
# hey -n 1000 -c 10 http://${INGRESS_IP}/users
# wrk -t4 -c10 -d30s http://${INGRESS_IP}/products
```

---

## Step 6: Observe with Kiali Dashboard

```bash
# Port-forward Kiali (service mesh topology)
kubectl port-forward svc/kiali -n istio-system 20001:20001 &
open http://localhost:20001
# Login: admin / admin (demo profile)

# Port-forward Jaeger (distributed tracing)
kubectl port-forward svc/tracing -n istio-system 16686:80 &
open http://localhost:16686

# Port-forward Prometheus (metrics)
kubectl port-forward svc/prometheus -n istio-system 9090:9090 &
open http://localhost:9090

# Port-forward Grafana (dashboards)
kubectl port-forward svc/grafana -n istio-system 3000:3000 &
open http://localhost:3000

# In Kiali:
# 1. Click "Graph" → select namespace "microservices"
# 2. Generate traffic to see live traffic flow
# 3. View mTLS locks on each connection (padlock icons)
# 4. Check "Applications" tab for service health
```

---

## Testing

### Test mTLS

```bash
# Verify mTLS is enforced between services
istioctl authn tls-check \
  $(kubectl get pod -n microservices -l app=api-gateway -o name | head -1).microservices \
  user-service.microservices.svc.cluster.local

# Expected: MODE=STRICT, STATUS=OK

# Check certificate details
istioctl proxy-config secret \
  $(kubectl get pod -n microservices -l app=user-service -o name | head -1).microservices

# Verify plain-text traffic is rejected (should fail)
# Run a test pod WITHOUT a sidecar
kubectl run test-no-mesh \
  --image=curlimages/curl:latest \
  --restart=Never \
  -n default \
  -- curl http://user-service.microservices:8080/users
# Expected: connection refused (STRICT mTLS rejects non-mesh traffic)

# Clean up
kubectl delete pod test-no-mesh -n default
```

### Test Circuit Breaker

```bash
# Install fortio load testing tool
kubectl apply -f https://raw.githubusercontent.com/istio/istio/release-1.21/samples/httpbin/sample-client/fortio-deploy.yaml -n microservices

# Get fortio pod name
FORTIO_POD=$(kubectl get pod -n microservices -l app=fortio -o name | head -1)

# Send 20 requests with 3 concurrent connections (should succeed)
kubectl exec -n microservices "$FORTIO_POD" -- \
  fortio load -c 3 -qps 0 -n 20 \
  http://user-service:8080/users

# Overwhelm the circuit breaker (200 concurrent connections)
kubectl exec -n microservices "$FORTIO_POD" -- \
  fortio load -c 200 -qps 0 -n 500 \
  http://user-service:8080/users

# Some requests will return 503 (circuit open) — check the stats
# Look for "503" responses in the output

# Check Envoy stats for circuit breaker trips
kubectl exec -n microservices "$FORTIO_POD" -c istio-proxy -- \
  pilot-agent request GET stats | grep "overflow"
```

### Test Traffic Splitting (Canary Deployment)

```bash
# To demonstrate canary: create a v2 version of user-service
# 1. Edit k8s/user-service.yaml and add a v2 Deployment with label version: v2
# 2. Update istio/virtual-service.yaml to split traffic:
#
#   route:
#     - destination:
#         host: user-service
#         subset: v1
#       weight: 90
#     - destination:
#         host: user-service
#         subset: v2
#       weight: 10
#
# 3. Apply the changes
kubectl apply -f istio/virtual-service.yaml

# 4. Send 100 requests and observe the split
for i in $(seq 1 100); do
  curl -s http://${INGRESS_IP}/users | python3 -c \
    "import sys, json; d=json.load(sys.stdin); print(d.get('pod','?'))"
done | sort | uniq -c

# You should see ~90 requests to v1 pods and ~10 to v2 pods
```

---

## Cleanup

```bash
# Remove Istio configuration
kubectl delete -f istio/ --ignore-not-found

# Remove application manifests
kubectl delete -f k8s/ --ignore-not-found

# Delete the namespace (removes everything inside)
kubectl delete namespace microservices

# Uninstall Istio
istioctl uninstall --purge -y
kubectl delete namespace istio-system

# Remove istioctl binary
rm -rf ~/.istio/
```

---

## Files Reference

| File                               | Purpose                                                      |
|------------------------------------|--------------------------------------------------------------|
| `k8s/namespace.yaml`               | Namespace `microservices` with `istio-injection: enabled`    |
| `k8s/api-gateway.yaml`             | nginx Deployment + ConfigMap (proxy rules) + LoadBalancer    |
| `k8s/user-service.yaml`            | User microservice Deployment + ClusterIP + HPA + PDB         |
| `k8s/order-service.yaml`           | Order microservice Deployment + ClusterIP + HPA + PDB        |
| `k8s/product-service.yaml`         | Product microservice Deployment + ClusterIP + HPA + PDB      |
| `istio/gateway.yaml`               | Istio Gateway on ports 80 and 443                            |
| `istio/virtual-service.yaml`       | Traffic routing rules with retries and timeouts              |
| `istio/destination-rule.yaml`      | Connection pool + circuit breaker per service                |
| `istio/peer-authentication.yaml`   | STRICT mTLS + AuthorizationPolicies                          |
| `istio/circuit-breaker.yaml`       | Dedicated circuit breaker DestinationRules + EnvoyFilter     |
| `scripts/install-istio.sh`         | Automated Istio install + manifest deployment script         |
| `.github/workflows/validate.yml`   | GitHub Actions: yaml-lint, kubeval, checkov, istio-validate  |

---

## Troubleshooting

```bash
# Pods stuck in Init or not showing 2/2 containers
kubectl describe pod -n microservices <pod-name>
# Check: is istio-injection label on namespace?
kubectl get ns microservices --show-labels

# Istio sidecar not injecting
kubectl get mutatingwebhookconfigurations istio-sidecar-injector
istioctl analyze -n microservices

# 503 errors from services
# Check circuit breaker stats
kubectl exec -n microservices -l app=api-gateway -c istio-proxy -- \
  pilot-agent request GET stats | grep "circuit_breakers"

# mTLS handshake failures
# Check cert expiry and issuance
istioctl proxy-config secret -n microservices <pod-name>

# VirtualService not routing correctly
istioctl proxy-config routes -n microservices \
  $(kubectl get pod -n microservices -l app=api-gateway -o name | head -1)

# General Istio issues
kubectl logs -n istio-system -l app=istiod --tail=50
istioctl proxy-status

# Check Envoy access logs (enable in mesh config)
kubectl logs -n microservices <pod-name> -c istio-proxy --tail=50
```
