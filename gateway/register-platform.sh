#!/usr/bin/env bash
# Interactively registers (or updates) a Moodle LTI 1.3 platform/tool in
# platforms.json, as described in gateway/README.md, "Deploy" step 4, then
# deploys the result to the running lti-gateway container (docker cp +
# restart). Safe to re-run: existing registrations for other issuers, or
# other clients on the same issuer, are preserved (see the "Shared-admin
# users-overview activity" section of the README for registering a second
# client on an issuer already in use).
set -euo pipefail

script_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
platforms_file="${PLATFORMS_FILE:-$script_dir/platforms.json}"
container="${GATEWAY_CONTAINER:-lti-gateway}"

command -v python3 >/dev/null 2>&1 || { printf 'python3 is required.\n' >&2; exit 1; }
command -v docker >/dev/null 2>&1 || { printf 'docker is required.\n' >&2; exit 1; }

prompt() {
  # prompt <var_name> <question> [default]
  local __var="$1" __question="$2" __default="${3:-}" __answer
  if [[ -n "$__default" ]]; then
    read -r -p "$__question [$__default]: " __answer
    __answer="${__answer:-$__default}"
  else
    while true; do
      read -r -p "$__question: " __answer
      [[ -n "$__answer" ]] && break
      printf '  This value is required.\n'
    done
  fi
  printf -v "$__var" '%s' "$__answer"
}

cat <<'EOF'
Register a Moodle LTI 1.3 platform/tool with the gateway (gateway/README.md,
"Deploy" step 4). Get these values from Moodle after saving the
manually-configured external tool: Site administration > Plugins > Activity
modules > External tool > Manage tools > the key/info icon next to your tool
("View configuration details").

EOF

# Seed the local file from the running container first, so we never clobber
# registrations that only exist there (e.g. from a previous run on another
# machine, or manual edits).
if [[ ! -f "$platforms_file" ]] && docker inspect --type=container "$container" >/dev/null 2>&1; then
  docker cp "$container:/data/platforms.json" "$platforms_file" 2>/dev/null || true
fi
[[ -f "$platforms_file" ]] || printf '{}' > "$platforms_file"

python3 -c "import json,sys; json.load(open(sys.argv[1]))" "$platforms_file" \
  || { printf '%s is not valid JSON; fix or remove it before continuing.\n' "$platforms_file" >&2; exit 1; }

prompt issuer "Platform ID / issuer (Moodle site URL, e.g. https://moodle.example.com)"
issuer="${issuer%/}"
case "$issuer" in
  http://*|https://*) ;;
  *)
    printf 'Platform ID must start with http:// or https://\n' >&2
    exit 1
    ;;
esac

prompt client_id "Client ID"
prompt deployment_ids_raw "Deployment ID(s) (comma-separated if more than one)"

default_auth_login_url="$issuer/mod/lti/auth.php"
default_auth_token_url="$issuer/mod/lti/token.php"
default_key_set_url="$issuer/mod/lti/certs.php"

read -r -p "Does Moodle use the default LTI endpoint paths under the Platform ID? [Y/n] " use_default
if [[ "$use_default" =~ ^[Nn]$ ]]; then
  prompt auth_login_url "Authentication request URL (auth.php)" "$default_auth_login_url"
  prompt auth_token_url "Access token URL (token.php)" "$default_auth_token_url"
  prompt key_set_url "Public keyset URL (certs.php)" "$default_key_set_url"
else
  auth_login_url="$default_auth_login_url"
  auth_token_url="$default_auth_token_url"
  key_set_url="$default_key_set_url"
fi

printf '\nAbout to register:\n'
printf '  Platform ID (issuer): %s\n' "$issuer"
printf '  Client ID:            %s\n' "$client_id"
printf '  Deployment ID(s):     %s\n' "$deployment_ids_raw"
printf '  Auth login URL:       %s\n' "$auth_login_url"
printf '  Auth token URL:       %s\n' "$auth_token_url"
printf '  Public keyset URL:    %s\n\n' "$key_set_url"
read -r -p "Write this to $platforms_file? [Y/n] " confirm
[[ "$confirm" =~ ^[Nn]$ ]] && { printf 'Aborted.\n'; exit 1; }

PLATFORMS_FILE="$platforms_file" \
REG_ISSUER="$issuer" \
REG_CLIENT_ID="$client_id" \
REG_DEPLOYMENT_IDS_RAW="$deployment_ids_raw" \
REG_AUTH_LOGIN_URL="$auth_login_url" \
REG_AUTH_TOKEN_URL="$auth_token_url" \
REG_KEY_SET_URL="$key_set_url" \
python3 - <<'PYEOF'
import json
import os
import sys

path = os.environ["PLATFORMS_FILE"]
issuer = os.environ["REG_ISSUER"]

deployment_ids = [d.strip() for d in os.environ["REG_DEPLOYMENT_IDS_RAW"].split(",") if d.strip()]
if not deployment_ids:
    sys.exit("At least one deployment ID is required")

new_reg = {
    "client_id": os.environ["REG_CLIENT_ID"],
    "auth_login_url": os.environ["REG_AUTH_LOGIN_URL"],
    "auth_token_url": os.environ["REG_AUTH_TOKEN_URL"],
    "key_set_url": os.environ["REG_KEY_SET_URL"],
    "deployment_ids": deployment_ids,
}

try:
    with open(path) as f:
        data = json.load(f)
except FileNotFoundError:
    data = {}

if not isinstance(data, dict):
    sys.exit(f"{path} must contain a JSON object at the top level")

current = data.get(issuer)
action = "Added"
if current is None:
    data[issuer] = new_reg
elif isinstance(current, list):
    for i, entry in enumerate(current):
        if entry.get("client_id") == new_reg["client_id"]:
            current[i] = new_reg
            action = "Updated"
            break
    else:
        current.append(new_reg)
elif isinstance(current, dict):
    if current.get("client_id") == new_reg["client_id"]:
        data[issuer] = new_reg
        action = "Updated"
    else:
        data[issuer] = [current, new_reg]
else:
    sys.exit(f"Existing entry for {issuer} in {path} is not an object or a list")

with open(path, "w") as f:
    json.dump(data, f, indent=2)
    f.write("\n")

print(f"{action} registration for {issuer} (client_id={new_reg['client_id']})")
PYEOF

printf 'Wrote %s\n' "$platforms_file"

if docker inspect --type=container "$container" >/dev/null 2>&1; then
  docker cp "$platforms_file" "$container:/data/platforms.json"
  docker restart "$container" >/dev/null
  printf 'Deployed to the running %s container and restarted it.\n' "$container"
else
  printf 'Container %s not found; once it exists, run:\n' "$container"
  printf '  docker cp %s %s:/data/platforms.json\n' "$platforms_file" "$container"
  printf '  docker restart %s\n' "$container"
fi

printf '\nTest by launching the activity from Moodle. If it still fails, check:\n'
printf '  docker logs %s\n' "$container"
