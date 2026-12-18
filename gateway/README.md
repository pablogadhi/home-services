# commander.gadhi.one gateway

Nginx reverse proxy in Docker Compose, routing
`https://<service>.commander.gadhi.one/` to services running on the host.
Every service gets its own subdomain vhost and is served at the root of that
vhost, so login redirects, absolute asset paths and session cookies all
behave exactly as they would without a proxy.

## Layout

```
gateway/
├── docker-compose.yml             # gateway (nginx) + lego (certs, one-shot)
├── lego.env.example               # copy to lego.env (git-ignored)
├── scripts/certs.sh               # obtain/renew the Let's Encrypt cert
├── systemd/gateway-certs.*        # daily renewal timer (install to /etc/systemd/system)
└── nginx/
    ├── conf.d/gateway.conf        # routing rules
    ├── conf.d/tls.conf            # shared TLS settings
    ├── snippets/proxy_common.conf # shared proxy headers
    ├── html/index.html            # landing page at /
    ├── certs/                     # lego data + cert, git-ignored
    └── logs/                      # created on first run
```

## Start

The cert must exist before nginx starts (see HTTPS), or nginx won't start.

```bash
docker compose up -d
docker compose exec gateway nginx -t     # validate config
docker compose exec gateway nginx -s reload   # apply changes without restart
```

The gateway container uses `network_mode: host`, so it binds host ports 80
and 443 directly and reaches backends over `127.0.0.1:<port>`. A
commented-out bridge-networking alternative is in `docker-compose.yml`;
switching to it means changing every `127.0.0.1` in `gateway.conf` to
`host.docker.internal`.

## Per-service setup

Since routing is subdomain-based, every app is served at `/` and needs its
base-path/URL-base setting **cleared** (not set to a prefix) if it was ever
configured for one. One-time change, then a restart.

| Service | Vhost | Where to clear the base URL |
|---|---|---|
| FileGator | `filegator.commander.gadhi.one` | `configuration.php` → `'APP_URL' => '/'` |
| eWeLink | `ewelink.commander.gadhi.one` | app-specific base-path/`PUBLIC_URL` env var |
| Jellyfin | `jellyfin.commander.gadhi.one` | Dashboard → Networking → Base URL |
| Sonarr | `sonarr.commander.gadhi.one` | Settings → General → Host → URL Base |
| Radarr | `radarr.commander.gadhi.one` | Settings → General → Host → URL Base |
| Bazarr | `bazarr.commander.gadhi.one` | Settings → General → Base URL |
| Home Assistant | `homeassistant.commander.gadhi.one` / `ha.commander.gadhi.one` | n/a — no base-path option |
| AdGuard Home | `adguardhome.commander.gadhi.one` / `adguard.commander.gadhi.one` | n/a — no base-path option |
| qBittorrent | `qbittorrent.commander.gadhi.one` / `qbt.commander.gadhi.one` | Web UI → clear "Web UI Base URL" |
| Prowlarr | `prowlarr.commander.gadhi.one` | Settings → General → Host → URL Base |
| Syncthing | `syncthing.commander.gadhi.one` | n/a — no base-path option, but requires a Host-check exemption (see below) |
| Job Scout | `job-scout.commander.gadhi.one` | n/a — set `JOB_SCOUT_FEEDBACK__BASE_URL=https://job-scout.commander.gadhi.one` in `~/job-scout/.env` |
| Calibre-Web | `calibre.commander.gadhi.one` | n/a — no base-path option |
| CouchDB (Obsidian LiveSync) | `couchdb.commander.gadhi.one` | n/a — served at root; Fauxton at `/_utils/` |

### Home Assistant

HA has no base-path option and hardcodes `/api/`, `/auth/`,
`/frontend_latest/` at the root, so it was always going to need a subdomain
vhost. Add this to `configuration.yaml` or HA will reject the proxied
requests:

```yaml
http:
  use_x_forwarded_for: true
  trusted_proxies:
    - 127.0.0.1
    - ::1
```

Restart HA afterwards.

### AdGuard Home

Same limitation — the admin UI assumes it's mounted at `/`. Served at
`adguardhome.commander.gadhi.one` / `adguard.commander.gadhi.one`.

### qBittorrent

Settings → Web UI: clear "Web UI Base URL" and untick "Enable Host header
validation", then restart. Without that untick every request 401s, because
qBittorrent compares the Host header against its own bind address.

## DNS

The names resolve only on the LAN: no public A records for them. In AdGuard
Home → Filters → DNS rewrites, add:

```
commander.gadhi.one      → <server IP>
*.commander.gadhi.one    → <server IP>
```

The wildcard covers every current and future service. Devices that bypass
AdGuard (Android "Private DNS", browser "Secure DNS"/DoH) won't resolve them.

## HTTPS

Every vhost is served over HTTPS on :443. Port 80 redirects to HTTPS (308,
which keeps the method and body), except `/healthz` for the container
healthcheck.

The cert is a Let's Encrypt wildcard for `commander.gadhi.one` +
`*.commander.gadhi.one`, so every device and app trusts it with no setup.
The server isn't reachable from the internet, so it is validated with
DNS-01: [lego](https://go-acme.github.io/lego/) (the `lego` compose service,
profile `certs`, never started by `up`) adds a TXT record through the
Porkbun API. Only the wildcard shows up in public Certificate Transparency
logs, not the individual service names.

One-time setup:

1. Porkbun → Domain Management → `gadhi.one` → Details → enable **API Access**.
2. Porkbun → Account → API Access → create an API key and secret.
3. `cp lego.env.example lego.env && chmod 600 lego.env`, then fill it in.

```bash
STAGING=1 ./scripts/certs.sh   # optional dry run against LE staging
./scripts/certs.sh             # obtain (first run) or renew (when due)
```

The same command renews: lego does nothing and exits 0 until the cert is in
its renewal window (about the last third of its lifetime). The script then
reloads nginx if it's running. A systemd timer runs it daily (around 04:17,
and at next boot if the server was off then):

```bash
sudo install -m 644 systemd/gateway-certs.{service,timer} /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable --now gateway-certs.timer

systemctl list-timers gateway-certs.timer     # next run
journalctl -u gateway-certs.service           # logs
```

After editing the unit files in the repo, re-run the `install` and
`daemon-reload` lines.

Files: `nginx/certs/certificates/commander.gadhi.one.{crt,key}` (the `.crt`
is the full chain), plus the ACME account under `nginx/certs/accounts/`.
They're written by the container as root. Shared TLS settings are in
`nginx/conf.d/tls.conf`. Backends get `X-Forwarded-Proto: https` from
`proxy_common.conf`.

## If services move to a shared Docker network

Cleaner long-term than host networking: put the containerised services and the
gateway on one user-defined bridge network and proxy to container names
(`http://jellyfin:8096`). Only the systemd services would still need
`host.docker.internal`. That also lets you stop publishing each service's port
on the host, so the gateway becomes the only way in.

## Troubleshooting

- **502 Bad Gateway** — backend down, or bound to a specific interface rather
  than `0.0.0.0`/`127.0.0.1`. Check with `ss -tlnp | grep <port>`.
- **Blank page / 404s on assets** — the app's base URL isn't cleared. Open dev
  tools and look at where the failing requests point.
- **Login loops** — usually a missing `X-Forwarded-Proto` or an untrusted
  proxy on the app side.
- **Live updates not working** — websocket upgrade; confirm the `map` block at
  the top of `gateway.conf` is present.
- **Gateway won't start / `nginx -t` fails on `certificates/...crt`** — the
  cert hasn't been obtained yet; run `./scripts/certs.sh`.
- **lego fails with a Porkbun auth error** — API Access isn't enabled on the
  `gadhi.one` domain itself (step 1), or the key/secret are swapped.
