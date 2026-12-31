
Run the first two commands **on your local machine**, from the directory containing the files. Replace the server username and address:

```bash
ssh YOUR_USER@YOUR_SERVER 'umask 077 && mkdir -p ~/cert-upload'
scp domain.cert.pem private.key.pem YOUR_USER@YOUR_SERVER:cert-upload/
```

Then SSH to the server and run:

```bash
DOMAIN=example.com
DIR="/etc/letsencrypt/manual/$DOMAIN"

sudo install -d -o root -g root -m 700 "$DIR"
sudo install -o root -g root -m 644 "$HOME/cert-upload/domain.cert.pem" "$DIR/fullchain.pem"
sudo install -o root -g root -m 600 "$HOME/cert-upload/private.key.pem" "$DIR/privkey.pem"
```

In the installer, use these paths for the certificate and private key:

```text
/etc/letsencrypt/manual/example.com/fullchain.pem

/etc/letsencrypt/manual/retag.lat/fullchain.pem

/etc/letsencrypt/manual/example.com/privkey.pem
/etc/letsencrypt/manual/retag.lat/privkey.pem
```

If `domain.cert.pem` doesn’t include the issuer’s intermediate certificate(s), add them to `fullchain.pem` after the domain certificate. You don’t need to upload `public.key.pem`.


Everything looks complete and validated. Here's a summary of what I built:

## Summary

**New `install.sh`** (repo root) — the single install script for a fresh Ubuntu server. It:
1. Installs Docker Engine + Compose plugin (official apt repo) if missing, and adds the invoking user to the `docker` group.
2. Sets up `docker/.env` from the example, generating secrets via the existing `generate-keys.sh`.
3. Interactively asks for the Open WebUI domain, your OpenAI-compatible API base URL/key, and (optionally) the LTI gateway domain.
4. Asks for TLS certificate/key paths per domain (defaults to standard `/etc/letsencrypt/live/<domain>/...` paths) — it doesn't obtain/renew certs itself, matching your "manual mount" choice.
5. Renders `nginx-owui.example.conf`/`nginx-lti.example.conf` into `docker/nginx/conf.d/` with the real domains/cert paths/ports substituted.
6. Starts everything via the existing `docker/start.sh`, then brings up the new nginx container.
7. Optionally locks down UFW to SSH/80/443.

**New `docker/docker-compose-nginx.yml`** — runs `nginx:stable-alpine` as a container using `network_mode: host`, so it reaches the existing `127.0.0.1`-published container ports exactly like the old host-installed nginx did, requiring **no changes** to the other compose files. It mounts the generated `conf.d` and `/etc/letsencrypt` read-only.

**Updated `docker/stop.sh` / `docker/remove.sh`** to also manage the nginx stack, and `.gitignore`/docs (`docker/readme.txt`, `gateway/README.md`) to describe the new dockerized nginx workflow and how to add further manual sites (CloudBeaver public host, LTI admin) to it.

**Validated**: syntax-checked all scripts, linted with `shellcheck` (clean), validated `docker-compose-nginx.yml` with `docker compose config`, dry-ran the template rendering against both real example confs, and confirmed the rendered config passes `nginx -t` and actually serves (301 redirect + correct proxy_pass) in a live container test.

One thing worth double-checking on your end before running this on a real server: CloudBeaver's public exposure and the LTI shared-admin activity remain manual/advanced paths (as you specified) — documented in `docker/readme.txt` but not automated by `install.sh`.