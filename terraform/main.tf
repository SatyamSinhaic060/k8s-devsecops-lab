terraform {
  required_providers {
    kubernetes = {
      source  = "hashicorp/kubernetes"
      version = "~> 2.35" # Change to ">= 2.35.0, < 2.38.0" and run terraform init -upgrade if Identity Change returns
    }
    helm = {
      source  = "hashicorp/helm"
      version = "~> 3.3"
    }
  }
}

provider "kubernetes" {
  config_path    = "~/.kube/config"
  config_context = "kind-devsecops-lab"
}

provider "helm" {
  kubernetes = {
    config_path    = "~/.kube/config"
    config_context = "kind-devsecops-lab"
  }
}

# ==========================================
# 1. Hardened Application Namespace & Identity
# ==========================================
resource "kubernetes_namespace_v1" "app_ns" {
  metadata {
    name = "sec-lab"
    labels = {
      "pod-security.kubernetes.io/enforce" = "restricted"
      "pod-security.kubernetes.io/audit"   = "restricted"
      "pod-security.kubernetes.io/warn"    = "restricted"
    }
  }
}

resource "kubernetes_service_account_v1" "app_sa" {
  metadata {
    name      = "sec-app-sa"
    namespace = kubernetes_namespace_v1.app_ns.metadata[0].name
  }
  automount_service_account_token = false
}

# ==========================================
# 2. Zero-Trust Network Policies
# ==========================================
resource "kubernetes_network_policy_v1" "default_deny" {
  metadata {
    name      = "default-deny-all"
    namespace = kubernetes_namespace_v1.app_ns.metadata[0].name
  }
  spec {
    pod_selector {}
    policy_types = ["Ingress", "Egress"]
  }
}

resource "kubernetes_network_policy_v1" "allow_prometheus_scrape" {
  metadata {
    name      = "allow-prometheus-scrape"
    namespace = kubernetes_namespace_v1.app_ns.metadata[0].name
  }
  spec {
    pod_selector {
      match_labels = { app = "sec-app" }
    }
    policy_types = ["Ingress"]
    ingress {
      from {
        namespace_selector {
          match_labels = { name = "monitoring" }
        }
        pod_selector {
          match_labels = { "app.kubernetes.io/name" = "prometheus" }
        }
      }
      ports {
        protocol = "TCP"
        port     = "8080"
      }
    }
  }
}

# ==========================================
# 3. Hardened Deployment & Service
# ==========================================
resource "kubernetes_deployment_v1" "app" {
  #checkov:skip=CKV_K8S_15:Local Kind cluster loads image locally; IfNotPresent is required without a remote registry
  #checkov:skip=CKV_K8S_43:Local Docker build has no registry RepoDigest; pin sha256 digest when using ECR/GHCR in prod
  metadata {
    name      = "sec-app"
    namespace = kubernetes_namespace_v1.app_ns.metadata[0].name
    labels    = { app = "sec-app" }
  }

  spec {
    replicas = 2
    selector {
      match_labels = { app = "sec-app" }
    }
    template {
      metadata {
        labels = { app = "sec-app" }
      }
      spec {
        service_account_name            = kubernetes_service_account_v1.app_sa.metadata[0].name
        automount_service_account_token = false

        # Pod-level security_context
        security_context {
          run_as_non_root = true
          run_as_user     = 10001
          run_as_group    = 10001
          fs_group        = 10001
          seccomp_profile {
            type = "RuntimeDefault"
          }
        }

        container {
          name              = "sec-app"
          image             = "k8s-sec-app:1.1"
          image_pull_policy = "IfNotPresent"

          port {
            name           = "http"
            container_port = 8080
          }

          # Container-level security_context
          security_context {
            run_as_non_root            = true
            allow_privilege_escalation = false
            read_only_root_filesystem  = true
            capabilities {
              drop = ["ALL"]
            }
          }

          resources {
            requests = {
              cpu    = "50m"
              memory = "64Mi"
            }
            limits = {
              cpu    = "150m"
              memory = "128Mi"
            }
          }

          liveness_probe {
            http_get {
              path = "/health"
              port = 8080
            }
            initial_delay_seconds = 5
            period_seconds        = 10
          }

          readiness_probe {
            http_get {
              path = "/health"
              port = 8080
            }
            initial_delay_seconds = 3
            period_seconds        = 5
          }
        }
      }
    }
  }
}

resource "kubernetes_service_v1" "app_svc" {
  metadata {
    name      = "sec-app-svc"
    namespace = kubernetes_namespace_v1.app_ns.metadata[0].name
    labels    = { app = "sec-app" }
  }
  spec {
    type     = "ClusterIP"
    selector = { app = "sec-app" }
    port {
      name        = "http"
      port        = 80
      target_port = 8080
    }
  }
}

# ==========================================
# 4. Prometheus & Grafana Monitoring Stack
# ==========================================
resource "kubernetes_namespace_v1" "monitoring" {
  metadata {
    name = "monitoring"
    labels = {
      name = "monitoring"
    }
  }
}

resource "helm_release" "kube_prometheus_stack" {
  name       = "monitoring"
  repository = "oci://ghcr.io/prometheus-community/charts"
  chart      = "kube-prometheus-stack"
  version    = "96.5.0"
  namespace  = kubernetes_namespace_v1.monitoring.metadata[0].name
  timeout    = 600

  values = [
    yamlencode({
      alertmanager = { enabled = false }
      grafana = {
        adminPassword = "ChangeMeLocalLab!"
      }
      prometheus = {
        prometheusSpec = {
          serviceMonitorSelectorNilUsesHelmValues = false
        }
      }
    })
  ]
}

resource "kubernetes_manifest" "sec_app_servicemonitor" {
  depends_on = [helm_release.kube_prometheus_stack]

  manifest = {
    apiVersion = "monitoring.coreos.com/v1"
    kind       = "ServiceMonitor"
    metadata = {
      name      = "sec-app-monitor"
      namespace = kubernetes_namespace_v1.app_ns.metadata[0].name
    }
    spec = {
      selector = {
        matchLabels = { app = "sec-app" }
      }
      endpoints = [
        {
          port     = "http"
          path     = "/metrics"
          interval = "15s"
        }
      ]
    }
  }
}
