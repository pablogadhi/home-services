#!/usr/bin/env bash
# Obtain or renew the Let's Encrypt wildcard cert for the gateway:
#   commander.gadhi.one + *.commander.gadhi.one
#
# Uses lego (compose service "lego") with the DNS-01 challenge through the
# Porkbun API. The same command does both jobs: it obtains the cert on the
# first run, and later runs renew it only when it is due (exit 0 otherwise),
# so it's safe to run from cron. Afterwards it reloads nginx if it is running.
#
#   ./scripts/certs.sh              # production
#   STAGING=1 ./scripts/certs.sh    # dry run against LE staging (untrusted
#                                   # cert, separate dir; nginx untouched)
#
# Output: nginx/certs/certificates/commander.gadhi.one.{crt,key}
set -euo pipefail
cd "$(dirname "$0")/.."

if [[ ! -s lego.env ]]; then
    echo "lego.env missing: cp lego.env.example lego.env and fill it in" >&2
    exit 1
fi

# --dns.resolvers: check propagation with public resolvers, not the LAN's
# AdGuard, whose *.commander.gadhi.one rewrite could get in the way of the
# _acme-challenge TXT lookups.
args=(
    run
    --accept-tos
    --dns porkbun
    --dns.resolvers 1.1.1.1:53 --dns.resolvers 9.9.9.9:53
    -d commander.gadhi.one
    -d '*.commander.gadhi.one'
)

if [[ "${STAGING:-0}" == 1 ]]; then
    args+=(--server letsencrypt-staging --path /data/staging)
else
    args+=(--path /data)
fi

docker compose run --rm -T lego "${args[@]}"

[[ "${STAGING:-0}" == 1 ]] && exit 0

# Cheap and safe even when nothing was renewed: reload is graceful.
if docker compose ps --status running --services | grep -qx gateway; then
    docker compose exec -T gateway nginx -t
    docker compose exec -T gateway nginx -s reload
    echo "nginx reloaded"
fi
