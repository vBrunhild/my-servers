{
  flake.modules.nixos.craig = {config, ...}: let
    inherit (config) kubectl;
    inherit (config.age) secrets;

    namespace = "craig";
    downloadDomain = "craig.brunhild.org";
    applicationId = "1562613445302419576";

    rewardTiers = {
      "0" = {
        recordHours = 24;
        downloadExpiryHours = 720;
        features = ["mix" "auto" "glowers" "eccontinuous" "ecflac" "mp3"];
        sizeLimitMult = 5;
      };
    };

    env = name: value: {inherit name value;};

    security = import ./_security.nix;

    image = "ghcr.io/craigchat/craig:master@sha256:e9ce273bf1150a0741f59b1c90856f6b5f22eb03a43bfa6da419f91fcf9f3ddf";

    craigEnv = [
      {
        name = "POSTGRES_PASSWORD";
        valueFrom = kubectl.secrets.craig-postgres-password.valueFrom;
      }
      (env "DATABASE_URL" "postgresql://craig:$(POSTGRES_PASSWORD)@craig-postgres:5432/craig?schema=public")
      (env "REDIS_HOST" "craig-redis")
      (env "REDIS_PORT" "6379")
      (env "KITCHEN_URL" "http://127.0.0.1:9000")

      {
        name = "BOT_TOKEN";
        valueFrom = kubectl.secrets.craig-bot-token.valueFrom;
      }
      (env "BOT_APPLICATION_ID" applicationId)
      (env "PUBLIC_DISCORD_CLIENT_ID" applicationId)
      (env "BOT_STATUS_TEXT" "Recording VCs")
      (env "LOGGER_LEVEL" "info")

      (env "DOWNLOAD_PROTOCOL" "https")
      (env "DOWNLOAD_DOMAIN" downloadDomain)
      (env "DOWNLOAD_URL" "https://${downloadDomain}")
      (env "FERRET_ORIGIN" "https://${downloadDomain}")
      (env "PUBLIC_HOSTNAME" downloadDomain)
      (env "PUBLIC_ENNUIZEL_API_HOSTNAME" downloadDomain)
      (env "WEBAPP_ENABLED" "false")

      (env "REWARD_TIERS_JSON" (builtins.toJSON rewardTiers))
      (env "TASKS_TIMEZONE" "America/Sao_Paulo")
    ];

    craigContainer = {
      service,
      memory,
      memoryLimit,
      health ? null,
    }:
      {
        name = service;
        inherit image;
        args = [service];
        securityContext = security.container;
        env = craigEnv;
        resources = {
          requests = {
            cpu = "50m";
            inherit memory;
          };
          limits.memory = memoryLimit;
        };
        volumeMounts = [
          {
            name = "data";
            mountPath = "/data";
          }
        ];
      }
      // (
        if health == null
        then {}
        else {
          ports = [{containerPort = health.port;}];
          readinessProbe = {
            httpGet = health;
            initialDelaySeconds = 10;
            periodSeconds = 10;
          };
          livenessProbe = {
            httpGet = health;
            initialDelaySeconds = 60;
            periodSeconds = 30;
          };
        }
      );
  in {
    kubectl.secrets.craig-bot-token = {
      inherit namespace;
      file = secrets.craig-bot-token.path;
    };

    kubectl.secrets.craig-postgres-password = {
      inherit namespace;
      file = secrets.craig-postgres-password.path;
    };

    services.k3s.manifests.craig-namespace = {
      enable = true;
      content = {
        apiVersion = "v1";
        kind = "Namespace";
        metadata = {
          name = namespace;
          labels = security.namespaceLabels;
        };
      };
    };

    services.k3s.manifests.craig-postgres-pvc = {
      enable = true;
      content = {
        apiVersion = "v1";
        kind = "PersistentVolumeClaim";
        metadata = {
          name = "craig-postgres-data";
          inherit namespace;
        };
        spec = {
          accessModes = ["ReadWriteOnce"];
          storageClassName = "local-path";
          resources.requests.storage = "1Gi";
        };
      };
    };

    services.k3s.manifests.craig-data-pvc = {
      enable = true;
      content = {
        apiVersion = "v1";
        kind = "PersistentVolumeClaim";
        metadata = {
          name = "craig-data";
          inherit namespace;
        };
        spec = {
          accessModes = ["ReadWriteOnce"];
          storageClassName = "local-path";
          resources.requests.storage = "20Gi";
        };
      };
    };

    services.k3s.manifests.craig-postgres-deployment = {
      enable = true;
      content = {
        apiVersion = "apps/v1";
        kind = "Deployment";
        metadata = {
          name = "craig-postgres";
          inherit namespace;
          annotations = security.ignoreChecks ["readOnlyRootFs"];
        };
        spec = {
          replicas = 1;
          strategy.type = "Recreate";
          selector.matchLabels.app = "craig-postgres";
          template = {
            metadata.labels.app = "craig-postgres";
            spec = {
              automountServiceAccountToken = false;
              securityContext = security.pod;

              containers = [
                {
                  name = "postgres";
                  image = "postgres:17.12-bookworm";
                  ports = [{containerPort = 5432;}];

                  securityContext = security.container // security.nonRoot 999;

                  resources = {
                    requests = {
                      cpu = "50m";
                      memory = "64Mi";
                    };
                    limits.memory = "512Mi";
                  };

                  env = [
                    (env "POSTGRES_USER" "craig")
                    (env "POSTGRES_DB" "craig")
                    (env "PGDATA" "/var/lib/postgresql/data/pgdata")
                    {
                      name = "POSTGRES_PASSWORD";
                      valueFrom = kubectl.secrets.craig-postgres-password.valueFrom;
                    }
                  ];

                  volumeMounts = [
                    {
                      name = "data";
                      mountPath = "/var/lib/postgresql/data";
                    }
                  ];

                  readinessProbe = {
                    exec.command = ["pg_isready" "-U" "craig" "-d" "craig"];
                    initialDelaySeconds = 5;
                    periodSeconds = 10;
                  };

                  livenessProbe = {
                    exec.command = ["pg_isready" "-U" "craig" "-d" "craig"];
                    initialDelaySeconds = 30;
                    periodSeconds = 30;
                    timeoutSeconds = 5;
                  };
                }
              ];

              volumes = [
                {
                  name = "data";
                  persistentVolumeClaim.claimName = "craig-postgres-data";
                }
              ];
            };
          };
        };
      };
    };

    services.k3s.manifests.craig-postgres-service = {
      enable = true;
      content = {
        apiVersion = "v1";
        kind = "Service";
        metadata = {
          name = "craig-postgres";
          inherit namespace;
        };
        spec = {
          selector.app = "craig-postgres";
          ports = [{port = 5432;}];
        };
      };
    };

    services.k3s.manifests.craig-redis-deployment = {
      enable = true;
      content = {
        apiVersion = "apps/v1";
        kind = "Deployment";
        metadata = {
          name = "craig-redis";
          inherit namespace;
          annotations = security.ignoreChecks ["readOnlyRootFs"];
        };
        spec = {
          replicas = 1;
          selector.matchLabels.app = "craig-redis";
          template = {
            metadata.labels.app = "craig-redis";
            spec = {
              automountServiceAccountToken = false;
              securityContext = security.pod;

              containers = [
                {
                  name = "redis";
                  image = "redis:8.4.0-bookworm";
                  ports = [{containerPort = 6379;}];

                  securityContext = security.container // security.nonRoot 999;

                  resources = {
                    requests = {
                      cpu = "50m";
                      memory = "64Mi";
                    };
                    limits.memory = "256Mi";
                  };

                  readinessProbe = {
                    exec.command = ["redis-cli" "ping"];
                    initialDelaySeconds = 5;
                    periodSeconds = 10;
                  };

                  livenessProbe = {
                    exec.command = ["redis-cli" "ping"];
                    initialDelaySeconds = 15;
                    periodSeconds = 30;
                    timeoutSeconds = 5;
                  };
                }
              ];
            };
          };
        };
      };
    };

    services.k3s.manifests.craig-redis-service = {
      enable = true;
      content = {
        apiVersion = "v1";
        kind = "Service";
        metadata = {
          name = "craig-redis";
          inherit namespace;
        };
        spec = {
          selector.app = "craig-redis";
          ports = [{port = 6379;}];
        };
      };
    };

    services.k3s.manifests.craig-deployment = {
      enable = true;
      content = {
        apiVersion = "apps/v1";
        kind = "Deployment";
        metadata = {
          name = "craig";
          inherit namespace;
          annotations = security.ignoreChecks ["readOnlyRootFs" "runAsRoot"];
        };
        spec = {
          replicas = 1;
          strategy.type = "Recreate";
          selector.matchLabels.app = "craig";
          template = {
            metadata.labels.app = "craig";
            spec = {
              enableServiceLinks = false;

              automountServiceAccountToken = false;
              securityContext = security.pod;

              initContainers = [
                (craigContainer {
                  service = "migrate";
                  memory = "128Mi";
                  memoryLimit = "512Mi";
                })
              ];

              containers = [
                (craigContainer {
                  service = "bot";
                  memory = "256Mi";
                  memoryLimit = "1Gi";
                })
                (craigContainer {
                  service = "kitchen";
                  memory = "256Mi";
                  memoryLimit = "1Gi";
                  health = {
                    path = "/health";
                    port = 9000;
                  };
                })
                (craigContainer {
                  service = "ferret";
                  memory = "128Mi";
                  memoryLimit = "512Mi";
                  health = {
                    path = "/api/health";
                    port = 9100;
                  };
                })
                (craigContainer {
                  service = "ennuizel-streamer";
                  memory = "128Mi";
                  memoryLimit = "512Mi";
                  health = {
                    path = "/health";
                    port = 9001;
                  };
                })
                (craigContainer {
                  service = "tasks";
                  memory = "64Mi";
                  memoryLimit = "256Mi";
                })
              ];

              volumes = [
                {
                  name = "data";
                  persistentVolumeClaim.claimName = "craig-data";
                }
              ];
            };
          };
        };
      };
    };

    services.k3s.manifests.craig-service = {
      enable = true;
      content = {
        apiVersion = "v1";
        kind = "Service";
        metadata = {
          name = "craig";
          inherit namespace;
        };
        spec = {
          selector.app = "craig";
          ports = [
            {
              name = "ferret";
              port = 9100;
              targetPort = 9100;
            }
            {
              name = "ennuizel";
              port = 9001;
              targetPort = 9001;
            }
          ];
        };
      };
    };

    services.k3s.manifests.craig-root-not-found = {
      enable = true;
      content = {
        apiVersion = "traefik.io/v1alpha1";
        kind = "Middleware";
        metadata = {
          name = "craig-root-not-found";
          inherit namespace;
        };
        spec.replacePath.path = "/404";
      };
    };

    services.k3s.manifests.craig-ingress-route = let
      route = match: port: middlewares: {
        inherit match middlewares;
        kind = "Rule";
        services = [
          {
            name = "craig";
            inherit port;
          }
        ];
      };
    in {
      enable = true;
      content = {
        apiVersion = "traefik.io/v1alpha1";
        kind = "IngressRoute";
        metadata = {
          name = "craig";
          inherit namespace;
        };
        spec = {
          entryPoints = ["websecure"];
          routes = [
            (route "Host(`${downloadDomain}`)" 9100 [])
            (route "Host(`${downloadDomain}`) && Path(`/`)" 9100 [{name = "craig-root-not-found";}])
            (route "Host(`${downloadDomain}`) && Path(`/api/ennuizel`)" 9001 [])
          ];
          tls.certResolver = "cloudflare";
        };
      };
    };
  };
}
