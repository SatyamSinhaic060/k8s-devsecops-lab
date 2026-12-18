# Kubernetes DevSecOps Lab (`k8s-devsecops-lab`)

A local, production-style Kubernetes DevSecOps lab built on **WSL2 + Kind**, **Terraform**, **Prometheus/Grafana**, and **shift-left security scanning**. It demonstrates defense-in-depth from commit to runtime at zero cloud cost—using the same Kubernetes APIs and hardening controls deployed on managed platforms like Amazon EKS.

---

## Architecture & Security Layers

Every layer enforces a distinct control boundary:

| Layer | Implementation | Purpose |
| :--- | :--- | :--- |
| **Shift-Left Scanning** | `pre-commit` (Gitleaks, Semgrep, Checkov) + GitHub Actions | Blocks hardcoded secrets, SAST findings, and IaC/Dockerfile misconfigurations before merge |
| **Infrastructure as Code** | Terraform (`kubernetes` & `helm` providers) | Declarative, drift-checked provisioning of namespaces, RBAC/SA, NetworkPolicies, app, and monitoring |
| **Admission Control** | Pod Security Admission (`restricted` enforce level on `sec-lab`) | Rejects unhardened or root workloads at the Kubernetes API server |
| **Workload Hardening** | Pod & container `securityContext` + minimal `ServiceAccount` | Non-root execution (UID/GID `10001`), read-only root FS, `ALL` capabilities dropped, `RuntimeDefault` seccomp, no SA token mount |
| **Network Isolation** | Kubernetes `NetworkPolicy` (`default-deny-all` + scoped allow rule) | Drops all unauthorized traffic to `sec-lab` while permitting Prometheus scrapes from `monitoring` |
| **Observability** | `kube-prometheus-stack` + `ServiceMonitor` | Scrapes custom app metrics (`sec_app_requests_total`) across both replicas and charts them in Grafana |

---

## Repository Structure

```text
k8s-devsecops-lab/
├── .github/
│   └── workflows/
│       └── devsecops-ci.yml      # Automated CI pipeline verification
├── .gitignore                    # Excludes Terraform state, backups, and local artifacts
├── .pre-commit-config.yaml       # Gitleaks, Semgrep, and Checkov local hooks
├── README.md
├── app/
│   ├── Dockerfile                # Hardened non-root container build with HEALTHCHECK
│   └── app.py                    # HTTP service exposing /health, /info, and /metrics
├── docs/
│   └── screenshots/              # Portfolio verification proofs (optional)
└── terraform/
    ├── .terraform.lock.hcl       # Pinned provider dependency lockfile
    └── main.tf                   # Namespaces, NetworkPolicies, Deployment, Service, Monitoring
```

---

## Deployed Resources & Endpoints

### Kubernetes Resources
* **`sec-lab` namespace** (enforces Pod Security Admission `restricted`)
  * `sec-app-sa` (`ServiceAccount` with `automount_service_account_token = false`)
  * `sec-app` (`Deployment`, 2 replicas, image `k8s-sec-app:1.1`, `IfNotPresent`)
  * `sec-app-svc` (`Service`, port `80` → container port `8080`)
  * `default-deny-all` (`NetworkPolicy` blocking ingress by default)
  * `allow-prometheus-scrape` (`NetworkPolicy` allowing scrapes from Prometheus)
  * `sec-app-monitor` (`ServiceMonitor` registering `sec-app` with Prometheus Operator)
* **`monitoring` namespace**
  * `kube-prometheus-stack` Helm release (Prometheus, Grafana, and Kubernetes exporters)

### Hardening Configuration
* **Pod-level:** `runAsNonRoot: true`, `runAsUser: 10001`, `runAsGroup: 10001`, `fsGroup: 10001`, `seccompProfile.type: RuntimeDefault`, host namespaces (`hostNetwork`, `hostPID`, `hostIPC`, `shareProcessNamespace`) disabled.
* **Container-level:** `allowPrivilegeEscalation: false`, `privileged: false`, `readOnlyRootFilesystem: true`, `runAsNonRoot: true`, `capabilities.drop: ["ALL"]`.
* **Reliability & Resource Bounds:** CPU `50m` request / `150m` limit, Memory `64Mi` request / `128Mi` limit, HTTP readiness & liveness probes on `/health:8080`.

### Application Endpoints

| Path | Sample Response / Purpose |
| :--- | :--- |
| `GET /health` | `{"status": "healthy"}` (used by Kubernetes liveness & readiness probes) |
| `GET /info` | `{"uid": 10001, "gid": 10001, "root_fs": "read-only (HARDENED)"}` |
| `GET /metrics` | Prometheus exposition format with `sec_app_requests_total{path="..."}` counter |

---

## Shift-Left Security Gates

Local `pre-commit` configuration runs three scanners against staged/tracked files:

| Tool | Version | Scope | Notes |
| :--- | :--- | :--- | :--- |
| **Gitleaks** | `v8.21.2` | Repo-wide | Detects accidentally committed tokens, keys, or passwords |
| **Semgrep** | `v1.99.0` | `p/python`, `p/dockerfile`, `p/terraform` | Fails on findings (`--error`); pins `setuptools<81` for Python 3.12 compatibility |
| **Checkov** | `3.2.340` | `dockerfile`, `terraform` | Runs with `pass_filenames: false` to avoid duplicate scans |

### Documented Checkov Baseline & Local Exceptions
* **Dockerfile:** 26/26 checks passed, 0 failed.
* **Terraform:** 29 checks passed, 2 intentionally skipped on `kubernetes_deployment_v1.app` via inline `#checkov:skip` justifications:
  * `CKV_K8S_15` (`imagePullPolicy: Always`) — Local Kind loads `k8s-sec-app:1.1` directly without a remote registry, so `IfNotPresent` is required to avoid `ImagePullBackOff`.
  * `CKV_K8S_43` (pin image by digest) — Local Docker builds do not have a remote registry `RepoDigest`; pin immutable `sha256` digests when publishing to ECR/GHCR in production.

---

## Quickstart & Verification

### Prerequisites
* WSL2 / Linux with Docker, Kind, `kubectl`, Terraform, Python 3, and `pre-commit`

### 1. Build & Load the Image into Kind
```bash
docker build -t k8s-sec-app:1.1 app/
kind load docker-image k8s-sec-app:1.1 --name devsecops-lab
```

### 2. Provision with Terraform & Confirm Zero Drift
```bash
cd terraform
terraform init
terraform apply -auto-approve
terraform plan
kubectl get pods -n sec-lab
```
Expected: both `sec-app` pods report `1/1 Running` with `0` restarts, and `terraform plan` reports `No changes. Your infrastructure matches the configuration.`

### 3. Verify Runtime Hardening & Endpoints
```bash
kubectl -n sec-lab port-forward svc/sec-app-svc 8080:80 > /dev/null 2>&1 &
sleep 2
curl -s http://localhost:8080/health && echo ""
curl -s http://localhost:8080/info && echo ""
curl -s http://localhost:8080/metrics | head -n 15
```
Expected: `/info` confirms `"uid": 10001`, `"gid": 10001`, and `"root_fs": "read-only (HARDENED)"`.

### 4. Verify Pod Security Admission (`restricted`) Enforcement
```bash
kubectl -n sec-lab run rogue-root-pod --image=alpine:3.20 -- sleep 3600
```
Expected: immediate `Error from server (Forbidden)` citing `PodSecurity "restricted:latest"` violations (`allowPrivilegeEscalation`, `capabilities.drop`, `runAsNonRoot`, and `seccompProfile`).

### 5. Verify Zero-Trust NetworkPolicy Isolation
```bash
kubectl run netpol-test --rm -i --restart=Never --image=curlimages/curl -- \
  curl -v -m 3 [http://sec-app-svc.sec-lab.svc.cluster.local/health](http://sec-app-svc.sec-lab.svc.cluster.local/health)
```
Expected: DNS resolves the Service IP, then traffic is dropped (`curl: (28) Connection timed out after 3000 milliseconds`).

### 6. Verify Prometheus Scraping & Grafana Visualization
```bash
kubectl -n monitoring port-forward svc/monitoring-kube-prometheus-prometheus 9090:9090 > /dev/null 2>&1 &
sleep 2
curl -s http://localhost:9090/api/v1/targets | python3 -c "import sys,json; [print(t['scrapePool'], '->', t['health']) for t in json.load(sys.stdin)['data']['activeTargets'] if 'sec-app' in t['scrapePool']]"
```
Expected: two `serviceMonitor/sec-lab/sec-app-monitor/0 -> up` lines.

To view metrics in Grafana:
```bash
kubectl -n monitoring port-forward svc/monitoring-grafana 3000:80
```
Open `http://localhost:3000`, log in with your configured Grafana credentials (`admin` and the local password configured in your Terraform Helm values), go to **Explore → Prometheus → Code**, and run:
```promql
sum by (path) (sec_app_requests_total)
```

Clean up background tunnels when finished:
```bash
pkill -f "port-forward" || true
```

### 7. Run Shift-Left Security Scans
```bash
cd ~/k8s-devsecops-lab
pre-commit run --all-files
```
Expected: Gitleaks, Semgrep, and Checkov all report `Passed`.

---

## Verification Evidence

Save screenshots under `docs/screenshots/` to populate this gallery on GitHub:

| # | Proof | Screenshot |
| :--- | :--- | :--- |
| 01 | Terraform zero-drift plan & healthy `sec-lab` resources | `docs/screenshots/01-terraform-and-cluster.png` |
| 02 | Hardened runtime responses (`/health`, `/info`, `/metrics`) & `securityContext` | `docs/screenshots/02-runtime-hardening.png` |
| 03 | Pod Security Admission blocking `rogue-root-pod` | `docs/screenshots/03-psa-blocking.png` |
| 04 | `pre-commit` passing Gitleaks, Semgrep, and Checkov | `docs/screenshots/04-precommit-scans.png` |
| 05 | Prometheus targets showing both `sec-app` replicas `UP` | `docs/screenshots/05-prometheus-targets.png` |
| 06 | Grafana Explore charting `sum by (path) (sec_app_requests_total)` | `docs/screenshots/06-grafana-metrics.png` |
| 07 | `default-deny-all` NetworkPolicy dropping cross-namespace curl | `docs/screenshots/07-netpol-blocked.png` |
| 08 | GitHub Actions CI run (`devsecops-ci.yml`) passing | `docs/screenshots/08-github-actions-ci.png` |

---

## Local-to-Cloud Mapping (AWS Production Path)

This lab runs locally with zero AWS dependency, but maps cleanly to production cloud infrastructure:

| Local Lab | Production AWS Equivalent |
| :--- | :--- |
| Kind (`kind-devsecops-lab`) | Amazon EKS |
| Local Docker image (`IfNotPresent`) | Amazon ECR with pinned `sha256` digests (`imagePullPolicy: Always`) |
| Local `terraform.tfstate` | Encrypted S3 backend with state locking |
| Inline Helm admin password | AWS Secrets Manager / Kubernetes `Secret` via Terraform sensitive variable |

<img width="1915" height="786" alt="Screenshot 2026-12-18 154513" src="https://github.com/user-attachments/assets/c2f9a3f0-6160-4bed-9fb1-69fcab3b3291" />
<img width="1917" height="782" alt="Screenshot 2026-12-18 155149" src="https://github.com/user-attachments/assets/42bbe924-05fe-47ff-9212-2f06a5d23c6f" />
<img width="1915" height="797" alt="Screenshot 2026-12-18 155206" src="https://github.com/user-attachments/assets/a5611774-eaff-4104-8046-994c17181f0f" />
<img width="1917" height="887" alt="Screenshot 2026-12-18 160443" src="https://github.com/user-attachments/assets/f890dc11-998a-4aba-857f-9aa63c932c26" />
<img width="1917" height="975" alt="Screenshot 2026-12-18 160523" src="https://github.com/user-attachments/assets/bdd7c806-5e97-4d31-8391-6e7156d6a937" />
<img width="1917" height="967" alt="Screenshot 2026-12-18 160620" src="https://github.com/user-attachments/assets/4bec1320-5fd6-4e5a-bb3e-299a427b6cc0" />
<img width="1912" height="481" alt="Screenshot 2026-12-18 161113" src="https://github.com/user-attachments/assets/55eadfef-2968-4bdd-9b6f-bf2448798e70" />
