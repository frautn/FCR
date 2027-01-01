#!/usr/bin/env bash
# Single-command installer for a fresh Ubuntu server: installs Docker, then
# brings up this project's stacks (PostgreSQL/CloudBeaver, Open WebUI,
# optionally the LTI gateway) and a dockerized nginx front end, all as
# containers. Run from inside a checkout of this repository:
#
#   sudo ./install.sh
#
# Re-running is safe: an existing docker/.env is kept as-is, and docker
# compose/apt steps are idempotent.
set -euo pipefail

log() { printf '\n==> %s\n' "$*"; }
die() { printf 'Error: %s\n' "$*" >&2; exit 1; }

[[ "$(id -u)" -eq 0 ]] || die "Run this script as root, e.g.: sudo ./install.sh"

script_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
docker_dir="$script_dir/docker"
[[ -d "$docker_dir" && -d "$script_dir/gateway" ]] || \
  die "docker/ and gateway/ not found next to this script; run it from inside the FCR repository checkout."

if [[ -r /etc/os-release ]]; then
  . /etc/os-release
fi
if [[ "${ID:-}" != "ubuntu" ]]; then
  read -r -p "This script targets Ubuntu; detected '${ID:-unknown}'. Continue anyway? [y/N] " ans
  [[ "$ans" =~ ^[Yy]$ ]] || exit 1
fi

# ---------------------------------------------------------------------------
# 1. Docker Engine + Compose plugin
# ---------------------------------------------------------------------------
log "Checking Docker installation"
if ! command -v docker >/dev/null 2>&1 || ! docker compose version >/dev/null 2>&1; then
  log "Installing Docker Engine and the Compose plugin"
  apt-get update -y
  apt-get install -y ca-certificates curl gnupg
  install -m 0755 -d /etc/apt/keyrings
  curl -fsSL https://download.docker.com/linux/ubuntu/gpg -o /etc/apt/keyrings/docker.asc
  chmod a+r /etc/apt/keyrings/docker.asc
  codename="$(. /etc/os-release && echo "$VERSION_CODENAME")"
  echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/ubuntu ${codename} stable" \
    > /etc/apt/sources.list.d/docker.list
  apt-get update -y
  apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
  systemctl enable --now docker
else
  log "Docker is already installed"
fi

if [[ -n "${SUDO_USER:-}" ]] && id "$SUDO_USER" >/dev/null 2>&1; then
  usermod -aG docker "$SUDO_USER" || true
  log "Added $SUDO_USER to the docker group (log out/in for it to take effect)"
fi

command -v openssl >/dev/null 2>&1 || apt-get install -y openssl

# ---------------------------------------------------------------------------
# 2. docker/.env
# ---------------------------------------------------------------------------
log "Setting up docker/.env"
if [[ ! -f "$docker_dir/.env" ]]; then
  cp "$docker_dir/.env.example" "$docker_dir/.env"
  chmod 600 "$docker_dir/.env"
  "$docker_dir/generate-keys.sh"
else
  log "docker/.env already exists; keeping it (review the values below afterwards if needed)"
fi

set_env() {
  local key="$1" value="$2"
  if grep -q "^${key}=" "$docker_dir/.env"; then
    sed -i "s|^${key}=.*|${key}='${value}'|" "$docker_dir/.env"
  else
    printf "%s='%s'\n" "$key" "$value" >> "$docker_dir/.env"
  fi
}

get_env() {
  grep "^${1}=" "$docker_dir/.env" 2>/dev/null | head -n1 | cut -d= -f2- | sed "s/^'//;s/'\$//"
}

# ---------------------------------------------------------------------------
# 3. Interactive configuration
# ---------------------------------------------------------------------------
log "Project configuration"

read -r -p "Domain for the admin/professor Open WebUI instance (e.g. owui.example.com): " OWUI_DOMAIN
[[ -n "$OWUI_DOMAIN" ]] || die "A domain is required."

default_base_url="$(get_env OPENAI_API_BASE_URL)"
read -r -p "OpenAI-compatible API base URL [${default_base_url}]: " input
OPENAI_API_BASE_URL="${input:-$default_base_url}"

read -r -s -p "OpenAI-compatible API key: " OPENAI_API_KEY
echo
[[ -n "$OPENAI_API_KEY" ]] || die "An API key is required."

ENABLE_LTI="no"
LTI_DOMAIN=""
read -r -p "Enable the Moodle LTI gateway (student-facing instance)? [y/N] " enable_lti
if [[ "$enable_lti" =~ ^[Yy]$ ]]; then
  ENABLE_LTI="yes"
  read -r -p "Domain for the LTI gateway / student instance (e.g. chat.example.com): " LTI_DOMAIN
  [[ -n "$LTI_DOMAIN" ]] || die "A domain is required for the LTI gateway."
fi

set_env OPENAI_API_BASE_URL "$OPENAI_API_BASE_URL"
set_env OPENAI_API_KEY "$OPENAI_API_KEY"
# This script always configures the dockerized nginx front end (see step 5
# below), so start.sh should always start it too.
set_env START_NGINX "true"
if [[ "$ENABLE_LTI" == "yes" ]]; then
  set_env START_LTI "true"
  set_env LTI_PUBLIC_URL "https://${LTI_DOMAIN}"
else
  set_env START_LTI "false"
fi

# ---------------------------------------------------------------------------
# 4. TLS certificates (not obtained by this script; see docker/readme.txt)
# ---------------------------------------------------------------------------
log "TLS certificates"
printf 'nginx runs as a Docker container and only mounts certificates read-only;\n'
printf 'this script does not request or renew them. Keep them under /etc/letsencrypt\n'
printf '(or edit the volumes in docker/docker-compose-nginx.yml for another location).\n'

declare -A CERT_FULLCHAIN
declare -A CERT_PRIVKEY

ask_cert() {
  local domain="$1"
  local default_full="/etc/letsencrypt/live/${domain}/fullchain.pem"
  local default_key="/etc/letsencrypt/live/${domain}/privkey.pem"
  local full key
  read -r -p "  Fullchain/certificate path for ${domain} [${default_full}]: " full
  full="${full:-$default_full}"
  read -r -p "  Private key path for ${domain} [${default_key}]: " key
  key="${key:-$default_key}"
  if [[ ! -f "$full" || ! -f "$key" ]]; then
    printf '  Warning: one or both files do not exist yet. Place them there before nginx starts,\n'
    printf '  or re-run this script later once they do.\n'
  fi
  CERT_FULLCHAIN["$domain"]="$full"
  CERT_PRIVKEY["$domain"]="$key"
}

ask_cert "$OWUI_DOMAIN"
[[ "$ENABLE_LTI" == "yes" ]] && ask_cert "$LTI_DOMAIN"

# ---------------------------------------------------------------------------
# 5. Render nginx config from the example templates
# ---------------------------------------------------------------------------
log "Rendering nginx configuration"
nginx_conf_dir="$docker_dir/nginx/conf.d"
mkdir -p "$nginx_conf_dir"
rm -f "$nginx_conf_dir"/*.conf

webui_port="$(get_env WEBUI_PORT)"; webui_port="${webui_port:-3000}"
lti_gw_port="$(get_env LTI_GATEWAY_PORT)"; lti_gw_port="${lti_gw_port:-8090}"
lti_webui_port="$(get_env LTI_WEBUI_PORT)"; lti_webui_port="${lti_webui_port:-3001}"

# Custom per-site log file directives are dropped so output falls back to the
# image's default access/error log, which are symlinked to stdout/stderr
# (viewable with `docker logs fcr-nginx`); named files would otherwise be
# written inside the container's ephemeral filesystem and lost on recreate.
sed \
  -e "s|owui.example.com|${OWUI_DOMAIN}|g" \
  -e "s|/etc/ssl/certs/domain-example.cert.pem|${CERT_FULLCHAIN[$OWUI_DOMAIN]}|" \
  -e "s|/etc/ssl/private/private-example.key.pem|${CERT_PRIVKEY[$OWUI_DOMAIN]}|" \
  -e "s|127.0.0.1:3000|127.0.0.1:${webui_port}|" \
  -e "/^\s*access_log \/var\/log\/nginx\//d" \
  -e "/^\s*error_log\s*\/var\/log\/nginx\//d" \
  "$docker_dir/nginx-owui.example.conf" > "$nginx_conf_dir/owui.conf"

if [[ "$ENABLE_LTI" == "yes" ]]; then
  sed \
    -e "s|chat.example.com|${LTI_DOMAIN}|g" \
    -e "s|/etc/ssl/certs/domain-example.cert.pem|${CERT_FULLCHAIN[$LTI_DOMAIN]}|" \
    -e "s|/etc/ssl/private/private-example.key.pem|${CERT_PRIVKEY[$LTI_DOMAIN]}|" \
    -e "s|127.0.0.1:8090|127.0.0.1:${lti_gw_port}|g" \
    -e "s|127.0.0.1:3001|127.0.0.1:${lti_webui_port}|" \
    -e "/^\s*access_log \/var\/log\/nginx\//d" \
    -e "/^\s*error_log\s*\/var\/log\/nginx\//d" \
    "$docker_dir/nginx-lti.example.conf" > "$nginx_conf_dir/lti.conf"
fi

# ---------------------------------------------------------------------------
# 6. Bring everything up
# ---------------------------------------------------------------------------
log "Starting application containers and nginx"
"$docker_dir/start.sh"

# ---------------------------------------------------------------------------
# 7. Optional firewall
# ---------------------------------------------------------------------------
read -r -p "Configure UFW to allow SSH, HTTP and HTTPS? [Y/n] " fw
if [[ ! "$fw" =~ ^[Nn]$ ]]; then
  command -v ufw >/dev/null 2>&1 || apt-get install -y ufw
  ufw allow OpenSSH
  ufw allow 80/tcp
  ufw allow 443/tcp
  ufw --force enable
  bash "$script_dir/docker/configure-oci-firewall.sh" /etc/iptables/rules.v4
fi

log "Done"
cat <<SUMMARY

Open WebUI (admin):  https://${OWUI_DOMAIN}
$( [[ "$ENABLE_LTI" == "yes" ]] && echo "LTI gateway:         https://${LTI_DOMAIN}  (config: https://${LTI_DOMAIN}/lti/config)" )

Next steps:
- Point DNS for the domain(s) above at this server if you haven't already.
- If any certificate warnings were shown, place the certificate/key files at
  the given paths, then run: docker compose -f docker/docker-compose-nginx.yml restart
$( [[ "$ENABLE_LTI" == "yes" ]] && echo "- Register the gateway as an LTI 1.3 tool in Moodle; see gateway/README.md." )
- Manage the stacks with docker/start.sh, docker/stop.sh and docker/remove.sh.
SUMMARY
