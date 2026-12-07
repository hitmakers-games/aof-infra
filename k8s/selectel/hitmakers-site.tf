locals {
  site_image_digest = "sha256:96804fe33cf4b6fb1ddb5a844acbeba39685169c6d36931b59e3520b9939cb06"
  # The registry was unavailable for website commit 813940d. A later image
  # contains the page itself and automatically drops the two file mounts.
  site_home_override = local.site_image_digest == "sha256:96804fe33cf4b6fb1ddb5a844acbeba39685169c6d36931b59e3520b9939cb06"
  site_labels        = { app = "hitmakers-site" }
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

# Adopt the immutable page published while the state backend was unavailable.
import {
  for_each = var.public_sites_enabled && local.site_home_override ? { homepage = 0 } : {}
  to       = kubernetes_config_map_v1.site_home_813940d[each.value]
  id       = "public-sites/hitmakers-home-813940d"
}

resource "kubernetes_config_map_v1" "site_home_813940d" {
  count = var.public_sites_enabled && local.site_home_override ? 1 : 0
  metadata {
    name      = "hitmakers-home-813940d"
    namespace = kubernetes_namespace.public_sites[0].metadata[0].name
  }
  immutable   = true
  data        = { "index.html" = file("${path.module}/hitmakers-home-813940d.html") }
  binary_data = { "index.html.gz" = base64gzip(file("${path.module}/hitmakers-home-813940d.html")) }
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
        dynamic "volume" {
          for_each = kubernetes_config_map_v1.site_home_813940d
          content {
            name = "homepage"
            config_map {
              name = volume.value.metadata[0].name
            }
          }
        }
        container {
          name  = "nginx"
          image = "cr.selcloud.ru/aof-registry/hitmakers-site@${local.site_image_digest}"
          dynamic "volume_mount" {
            for_each = local.site_home_override ? toset(["index.html", "index.html.gz"]) : toset([])
            content {
              name       = "homepage"
              mount_path = "/srv/hitmakers/${volume_mount.value}"
              sub_path   = volume_mount.value
              read_only  = true
            }
          }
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
