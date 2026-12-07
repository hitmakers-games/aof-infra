locals {
  site_labels = { app = "hitmakers-site" }
}

resource "kubernetes_secret_v1" "site_registry" {
  count = var.public_sites_enabled ? 1 : 0
  metadata {
    name      = "hitmakers-registry"
    namespace = kubernetes_namespace.public_sites[0].metadata[0].name
  }
  type = "kubernetes.io/dockerconfigjson"
  data = {
    ".dockerconfigjson" = jsonencode({ auths = {
      (var.registry_server) = { auth = base64encode("${var.registry_username}:${var.registry_password}") }
    } })
  }
}

resource "kubernetes_deployment_v1" "hitmakers_site" {
  count = var.public_sites_enabled ? 1 : 0
  metadata {
    name      = "hitmakers-site"
    namespace = kubernetes_namespace.public_sites[0].metadata[0].name
  }
  spec {
    replicas = 2
    selector {
      match_labels = local.site_labels
    }
    template {
      metadata {
        labels = local.site_labels
      }
      spec {
        automount_service_account_token = false
        image_pull_secrets {
          name = kubernetes_secret_v1.site_registry[0].metadata[0].name
        }
        container {
          name  = "nginx"
          image = "cr.selcloud.ru/aof-registry/hitmakers-site@sha256:96804fe33cf4b6fb1ddb5a844acbeba39685169c6d36931b59e3520b9939cb06"
          port {
            container_port = 8080
          }
          readiness_probe {
            http_get {
              path = "/"
              port = 8080
            }
          }
          resources {
            requests = { cpu = "20m", memory = "24Mi" }
            limits   = { memory = "96Mi" }
          }
        }
      }
    }
  }
}

resource "kubernetes_service_v1" "hitmakers_site" {
  count = var.public_sites_enabled ? 1 : 0
  metadata {
    name      = "hitmakers-site"
    namespace = kubernetes_namespace.public_sites[0].metadata[0].name
  }
  spec {
    selector = local.site_labels
    port {
      port        = 80
      target_port = 8080
    }
  }
}
