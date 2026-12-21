{
  pkgs,
  lib,
  config,
  agenix,
  agenix-template,
  homelab,
  ...
}:
let
  autheliaPort = 9092;
  domain = "home.yawn.io";
  lanSubnets = [
    "192.168.1.0/24"
    # The ISP's delegation, so it changes if they renumber.
    "2a02:169:ea::/64"
  ];
  cfg = config.bjackman.iap;
in
{
  imports = [
    agenix.nixosModules.default
    ./derived-secrets.nix
    ./impermanence.nix
    ./users.nix
  ];

  options.bjackman.iap = {
    host = lib.mkOption {
      type = lib.types.bool;
      description = ''
        Whether this configuration hosts the proxy itself. This should only be
        set on one node. Other nodes can then import this module and define
        services without actually running the proxy.
      '';
      default = false;
    };
    services = lib.mkOption {
      type =
        with lib.types;
        attrsOf (
          submodule (
            { config, ... }:
            {
              options = {
                name = lib.mkOption {
                  type = str;
                  default = config._module.args.name;
                  description = "Name of the service";
                };
                subdomain = lib.mkOption {
                  type = str;
                  default = config._module.args.name;
                  description = "Subdomain to proxy the service under";
                };
                port = lib.mkOption {
                  type = nullOr int;
                  default = null;
                  description = "Port the service exposes";
                };
                socketPath = lib.mkOption {
                  type = nullOr str;
                  default = null;
                  description = ''
                    Unix socket the service listens on instead of a port, for a
                    service that must only be reached through the proxy. Only
                    for services on the proxy's own host.
                  '';
                };
                oidc = {
                  enable = lib.mkOption {
                    type = bool;
                    description = ''
                      Service authenticates its own requests via OIDC rather
                      than trusting the proxy.

                      By default this also turns off forward_auth, so the
                      service is directly reverse-proxied by Caddy and its login
                      page is exposed. Set forwardAuth back to true to keep both,
                      for a service whose pre-auth surface you don't want facing
                      the internet.
                    '';
                    default = false;
                  };
                  autheliaConfig = lib.mkOption {
                    type = attrs;
                    description = ''
                      Client configuration to add to Athelia's client list for
                      this service.

                      https://www.authelia.com/configuration/identity-providers/openid-connect/clients/
                    '';
                  };
                };
                forwardAuth = lib.mkOption {
                  type = bool;
                  default = !config.oidc.enable;
                  defaultText = "!config.oidc.enable";
                  description = ''
                    Require an Authelia session at the proxy before the request
                    reaches the service at all.

                    Combining this with oidc.enable means the user passes
                    Authelia twice - once for the cookie, once for the service's
                    own login - but the service sees no unauthenticated traffic
                    and still trusts no headers, which is the only combination
                    that survives a pre-auth bug in the service itself.
                  '';
                };
                allowedUsers = lib.mkOption {
                  type = with lib.types; nullOr (listOf str);
                  default = null;
                  description = ''
                    List of users allowed to access this service.

                    If null, all authenticated users can access it. Enforced by
                    the forward_auth rule, so it requires forwardAuth.
                  '';
                };
                apiToken = lib.mkOption {
                  default = null;
                  description = ''
                    Lets clients that can't log in to Authelia reach part of the
                    service by sending a fixed token as `Authorization: Bearer`.
                    The proxy checks the token, so the service itself needn't.
                    Any other request still goes through forwardAuth.
                  '';
                  type = nullOr (submodule {
                    options = {
                      encryptedFilePath = lib.mkOption {
                        type = path;
                        description = "Agenix file containing the token.";
                      };
                      path = lib.mkOption {
                        type = str;
                        description = "Caddy path matcher for what the token gives access to.";
                        example = "/api/*";
                      };
                    };
                  });
                };
                fqdn = lib.mkOption {
                  type = str;
                  readOnly = true;
                  description = "Hostname the service is served under";
                  default = "${config.subdomain}.${domain}";
                };
                url = lib.mkOption {
                  type = str;
                  readOnly = true;
                  description = "URL where the service is available via the proxy";
                  default = "https://${config.fqdn}";
                };
              };
            }
          )
        );
      default = { };
    };
    autheliaUrl = lib.mkOption {
      type = lib.types.str;
      default = "https://auth.home.yawn.io";
      readOnly = true;
    };
  };

  config =
    let
      # Given a node configuration, produce a list of the service definitions
      # for that node. We also merge in a "host" attribute to each service
      # definition that identifies the host the service is on.
      # Note this assumes all of the homelab.nodes import the module so that
      # the bjackman.iap.services module exists.
      nodeServices =
        nodeConfig:
        lib.mapAttrsToList (
          name: service:
          # Hack: see if the hostname is the same as the current
          # configuration's hostname, if it is then use "localhost". Otherwise
          # we assume we can directly access the host by its name.
          let
            localHost = config.networking.hostName;
            remoteHost = nodeConfig.networking.hostName;
            host = if remoteHost == localHost then "localhost" else remoteHost;
          in
          service // { inherit host; }
        ) nodeConfig.bjackman.iap.services;
      allServices = lib.concatMap nodeServices (builtins.attrValues homelab.nodes);
      tokenServices = lib.filter (service: service.apiToken != null) allServices;
      tokenSecretName = service: "iap-${service.name}-api-token";
      tokenEnvVar = service: "IAP_TOKEN_${lib.toUpper (lib.replaceStrings [ "-" ] [ "_" ] service.name)}";

      upstream =
        service:
        if service.socketPath != null then
          "unix/${service.socketPath}"
        else
          "${service.host}:${builtins.toString service.port}";

      # The token is a runtime placeholder rather than {$...}, which would put it
      # in the config that Caddy's admin API serves to any local user.
      #
      # Browsers never attach the token by themselves, so there is no CSRF to
      # guard against here. Embedded webviews do look cross-site though, so drop
      # the headers that would make a service reject them.
      #
      # Remote-* is dropped because services trust it to come from Authelia.
      tokenRoute = service: ''
        @${service.subdomain}_token {
            path ${service.apiToken.path}
            header Authorization "Bearer {env.${tokenEnvVar service}}"
        }
        handle @${service.subdomain}_token {
            reverse_proxy ${upstream service} {
                header_up -Origin
                header_up -Referer
                header_up -Sec-Fetch-*
                header_up -Remote-*
            }
        }
      '';

      # Proxy this service with header-based authentication.  Gemini
      # generated the actual config and seems to have been cribbing
      # from https://www.authelia.com/integration/proxies/caddy/. As
      # per that doc this corresponds to the default configuration of
      # Authelia's ForwardAuth Authz implementation.
      #
      # This makes a query to Authelia to get the auth state. If not
      # authenticated it redirects to the Authelia UI. If
      # authenticated, it adds the Remote-* headers to the request and
      # forward it to the app.
      #
      # It's important that all the headers that are of security
      # relevance are included here, so that if the user sets them in
      # their own request, that doesn't get forwarded directly to the
      # app (allowing users to spoof stuff).
      #
      # To be honest, I do now know exactly how the redirection part
      # happens, presumably Caddy does not know the URL of the
      # Authelia UI, so I guess Authelia must somehow (via the cookie
      # config...?) know that URL and inform Caddy about it.
      forwardAuth = ''
        forward_auth 127.0.0.1:${builtins.toString autheliaPort} {
            uri /api/authz/forward-auth
            copy_headers Remote-User Remote-Groups Remote-Name Remote-Email
        }
      '';
    in
    lib.mkIf cfg.host {
      assertions =
        lib.mapAttrsToList (name: service: {
          assertion = service.allowedUsers == null || service.forwardAuth;
          message = ''
            IAP Service '${name}' sets `allowedUsers` but not `forwardAuth`, so the
            Authelia rule carrying that restriction is never consulted. Either turn
            on forwardAuth or configure the restriction via oidc.autheliaConfig
            instead (I dunno how).
          '';
        }) cfg.services
        ++ lib.concatMap (service: [
          {
            assertion = (service.port == null) != (service.socketPath == null);
            message = "IAP service '${service.name}' must set exactly one of `port` and `socketPath`.";
          }
          {
            assertion = service.socketPath == null || service.host == "localhost";
            message = "IAP service '${service.name}' sets `socketPath` but isn't on the proxy's host.";
          }
          {
            assertion = service.apiToken == null || service.forwardAuth;
            message = "IAP service '${service.name}' sets `apiToken` but not `forwardAuth`, so the token restricts nothing.";
          }
        ]) allServices;

      services.caddy = {
        enable = true;
        package = pkgs.caddy.withPlugins {
          plugins = [ "github.com/caddy-dns/cloudflare@v0.2.2" ];
          # https://github.com/NixOS/nixpkgs/issues/450289
          # Have to update this every time Caddy is updated :(
          hash = "sha256-4QbLyUaZ+5P+ZOotM6D3w275RDD/NaprzMS2orX7I6I=";
        };
        # This configures Caddy to do the special dance with Cloudflare to get a
        # Lets Encrypt certificate. Because we want a wildcard certificate we need
        # to do the DNS-01 challenge, this supports that.
        globalConfig = ''
          acme_dns cloudflare {$CLOUDFLARE_API_TOKEN}
        '';
        virtualHosts."*.${domain}, ${domain}".extraConfig = ''
          tls {
              dns cloudflare {$CLOUDFLARE_API_TOKEN}
          }

          # This is the Authelia UI. It doesn't get configured via
          # bjackman.iap.services since a) it shouldn't have a forward_auth rule
          # in Caddy and b) it shouldn't have an access control rule in Authelia.
          @auth host auth.${domain}
          handle @auth {
            reverse_proxy 127.0.0.1:${builtins.toString autheliaPort}
          }

          @home host ${domain}
          handle @home {
            ${forwardAuth}
            handle /pebble-watchface.pbw {
              root * ${pkgs.bjackman.pebble-watchface}
              # The type of download that Android's Pebble app offers to open.
              header Content-Type application/octet-stream
              file_server
            }
            handle {
              root * ${pkgs.bjackman.homepage}
              file_server
            }
          }

          # Says whether the client is at home. No forward_auth, for clients
          # that can't log in.
          @at-home host at-home.${domain}
          handle @at-home {
            @lan remote_ip ${lib.concatStringsSep " " lanSubnets}
            header Access-Control-Allow-Origin *
            header Cache-Control no-store
            respond @lan yes
            respond no
          }

          ${lib.concatStringsSep "\n" (
            builtins.map (service: ''
              @${service.subdomain} host ${service.fqdn}
              handle @${service.subdomain} {
                ${lib.optionalString (service.apiToken != null) (tokenRoute service)}
                handle {
                  ${lib.optionalString service.forwardAuth forwardAuth}
                  reverse_proxy ${upstream service}
                }
              }
            '') allServices
          )}
        '';
      };
      bjackman.derived-secrets.envFiles.caddy.vars = {
        CLOUDFLARE_API_TOKEN = config.age.secrets.cloudflare-dns-api-token.path;
      }
      // lib.listToAttrs (
        map (
          service: lib.nameValuePair (tokenEnvVar service) config.age.secrets.${tokenSecretName service}.path
        ) tokenServices
      );
      systemd.services.caddy = {
        serviceConfig.EnvironmentFile = [
          config.bjackman.derived-secrets.envFiles.caddy.path
        ];
        # A reload doesn't update the environment that the tokens are read from.
        restartTriggers = map (service: service.apiToken.encryptedFilePath) tokenServices;
      };
      networking.firewall.allowedTCPPorts = [
        80
        443
      ];
      # QUIC
      networking.firewall.allowedUDPPorts = [ 443 ];

      age.secrets =
        let
          mkSecret = name: {
            file = ../secrets/authelia + "/${name}.age";
            mode = "440";
            group = config.services.authelia.instances.main.group;
          };
        in
        {
          authelia-jwt-secret = mkSecret "jwt-secret";
          authelia-storage-encryption-key = mkSecret "storage-encryption-key";
          authelia-session-secret = mkSecret "session-secret";
          authelia-passwords-json = mkSecret "passwords.json";
          authelia-hmac-secret = mkSecret "hmac-secret";
          authelia-oidc-privkey = mkSecret "oidc-priv.pem";
        }
        // lib.listToAttrs (
          map (
            service: lib.nameValuePair (tokenSecretName service) { file = service.apiToken.encryptedFilePath; }
          ) tokenServices
        );
      bjackman.derived-secrets.files."authelia_users.json" = {
        script = ''
          "${lib.getExe pkgs.jq}" -n \
            --argjson users ${lib.escapeShellArg (builtins.toJSON config.bjackman.homelab.users)} \
            --argjson passwords "$(cat "${config.age.secrets.authelia-passwords-json.path}")" \
            '{
              users: ($users | map({
                key: .name,
                value: {
                  password: $passwords[.name],
                  displayname: .displayName,
                  email: .email,
                  groups: .groups
                }
              }) | from_entries)
            }'
        '';
        mode = "440";
        group = config.services.authelia.instances.main.group;
      };

      services.authelia.instances.main = with config.age.secrets; {
        enable = true;

        # These options are higher-level functionality provided by the nixpkgs
        # packaging, this doesn't directly correspond to the Authelia secrets
        # system it just populates some other settings values in a nice way.
        secrets = with config.age.secrets; {
          jwtSecretFile = authelia-jwt-secret.path;
          storageEncryptionKeyFile = authelia-storage-encryption-key.path;
          sessionSecretFile = authelia-session-secret.path;
          oidcHmacSecretFile = authelia-hmac-secret.path;
          oidcIssuerPrivateKeyFile = authelia-oidc-privkey.path;
        };

        settings = {
          server.address = "tcp://:${builtins.toString autheliaPort}/";

          authentication_backend = {
            password_reset.disable = true;
            # Authelia has nice ways to read files/env vars and then do templating
            # on them. So you'd think we'd be able to define the users in Nix and
            # then just inject the password hashes as secrets. But, the user
            # config file is a kinda static resource that doesn't support that.
            # So we use a more fancy technique where the file is generated at
            # runtime.
            file.path = config.bjackman.derived-secrets.files."authelia_users.json".path;
          };

          storage.local.path = "/var/lib/authelia-main/db.sqlite3";

          access_control = {
            default_policy = "deny";
            rules = [
              {
                domain = [ "${domain}" ];
                policy = "one_factor";
              }
            ]
            ++ builtins.map (service: {
              domain = [ service.fqdn ];
              # Without the ForwardAuth middleware in front there's nothing to
              # authorize here; the service does its own auth over OIDC.
              policy = if service.forwardAuth then "one_factor" else "bypass";
              # If allowedUsers is set then apply this rule only to those users;
              # other users will fall back to the default_policy and be blocked.
              subject = if service.allowedUsers != null then map (u: "user:${u}") service.allowedUsers else null;
            }) allServices;
          };

          session = {
            # This cookie is set for the whole domain, so it lands on every
            # service's origin. A generic name collides with whatever the
            # service calls its own session cookie - Forgejo's is "session" -
            # and the service then reads Authelia's opaque ID instead of its
            # own, since both arrive under one name in the Cookie header.
            name = "authelia_session";
            cookies = [
              {
                domain = "${domain}";
                authelia_url = "https://auth.${domain}";
              }
            ];
          };

          identity_providers.oidc.clients = lib.concatMap (
            s: lib.optional s.oidc.enable s.oidc.autheliaConfig
          ) allServices;

          # This is a dummy for sending email notifications. It's required for the
          # configuration to validate. I think for the way I've set this up (e.g. no
          # password reset flow), this is unused.
          notifier.filesystem.filename = "/var/lib/authelia-main/notification.txt";
        };
      };

      systemd.services."authelia-main" = {
        # Reload the service when the secret changes - since its path is fixed
        # (/run/agenix/authelia-passwords-json) changes to this won't actually change
        # the content of the Authelia config itself so we need to be explicit here.
        # The same applies to the derived users file, whose content depends on
        # bjackman.homelab.users as well as the encrypted passwords.
        restartTriggers = [
          config.age.secrets.authelia-passwords-json.file
          config.bjackman.derived-secrets.files."authelia_users.json".script
        ];
        # https://www.authelia.com/configuration/methods/files/#file-filters
        environment.X_AUTHELIA_CONFIG_FILTERS = "template";
      };

      bjackman.impermanence.extraPersistence.directories = [
        # Actually only need to persist db.sqlite3 but having symlinks to individual
        # files like that is awkward with systemd sandboxing. So just persist the
        # whole directory.
        {
          directory = "/var/lib/authelia-main";
          mode = "0700";
          user = "authelia-main";
          group = "authelia-main";
        }
        # Persist certificates so we don't get rate-limited by Let's Encrypt.
        (
          let
            service = config.systemd.services.caddy.serviceConfig;
          in
          {
            directory = "/var/lib/caddy";
            mode = "0700";
            user = service.User;
          }
        )
      ];
    };
}
