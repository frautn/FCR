Fresh Ubuntu server install
----------------------------
From the repository root, run `sudo ./install.sh`. It installs Docker, writes
docker/.env (generating secrets with generate-keys.sh), prompts for the
Open WebUI (and optionally LTI gateway) domain(s) and TLS certificate paths,
starts this stack with start.sh, and starts nginx as a Docker container
(docker-compose-nginx.yml, see below) in front of it. Everything described
below this point happens automatically for the stock Open WebUI and LTI
gateway; read on for manual setups (CloudBeaver's public host, the LTI admin
activity) that install.sh does not configure.

When UFW is selected, the installer also handles the unconditional IPv4 INPUT
reject rule shipped with OCI Ubuntu images: it adds HTTP/HTTPS accepts before
that rule in the live firewall and, when present, /etc/iptables/rules.v4.
Those accepts bypass later UFW rules; remove them from both places if web
access is no longer wanted. Other host firewalls and cloud security lists or
network security groups still need their own ingress rules. Docker-published
ports can bypass UFW, so restrict them separately.

start.sh
--------
It starts Postgres, waits for it to become healthy, starts CloudBeaver, starts Open WebUI, optionally the LTI gateway, then the dockerized nginx front end. Set POSTGRES_USER, POSTGRES_PASSWORD, POSTGRES_DB, and OPENAI_API_KEY in the environment before running it; OPENAI_API_BASE_URL is configurable too.

For an external database, set START_POSTGRES=false and provide DATABASE_URL. Postgres credentials here configure the database; Open WebUI user accounts are created through its web interface.

START_POSTGRES=false also skips CloudBeaver.

START_NGINX=false skips the dockerized nginx front end (see "nginx (dockerized front end)" below); use this if nginx runs on the host instead. It defaults to true, and its config and TLS certificates must already be in place before start.sh is run (install.sh takes care of this).

stop.sh and remove.sh always stop/remove the nginx container regardless of START_NGINX; this is harmless when it was never started.

.env
Keep the file out of Git and restrict its permissions with chmod 600 docker/.env; it contains secrets.


Prerequisites
-------------


Generate keys
-------------
Run generate-keys.sh to populate the keys in .env


Local development
-----------------
Making this work completely local is hard work. The current setup is not suitable for local development, it only works with a machine accessible from the internet.


nginx (dockerized front end)
----------------------------
docker-compose-nginx.yml runs nginx:stable-alpine as a container
(fcr-nginx) with network_mode: host, so it reaches the other containers'
existing 127.0.0.1-published ports exactly like a host-installed nginx
would. It mounts two things read-only: docker/nginx/conf.d (the actual
site config, gitignored) and /etc/letsencrypt (TLS certificates; this
project does not request or renew them — provide them yourself, e.g. with
host certbot, and reload nginx after renewal).

install.sh renders docker/nginx/conf.d/owui.conf (and lti.conf, if the LTI
gateway is enabled) from nginx-owui.example.conf / nginx-lti.example.conf,
substituting the domain, certificate paths and ports you provide. To add
another site manually (e.g. CloudBeaver's public host or the LTI admin
activity below), render the matching *.example.conf the same way into
docker/nginx/conf.d/, then reload without restarting the container:

  docker exec fcr-nginx nginx -s reload

Per-site access_log/error_log directives pointing at a named file (as in
the *.example.conf templates) are written inside the container's writable
layer, not to `docker logs`, and are lost when the container is recreated;
install.sh strips those lines. Drop them yourself for conf files you add by
hand, or add your own log volume to docker-compose-nginx.yml. Likewise, any
file referenced by a conf you add manually (e.g. an htpasswd file) must be
reachable inside the container, so add a volume for it in
docker-compose-nginx.yml rather than relying on the default two mounts.

CloudBeaver (browser database administration)
--------------------------------------------
CloudBeaver starts with the local PostgreSQL stack in start.sh. 
To add it to an already-running database without recreating
PostgreSQL, run from the repository root:

  docker compose -f docker/docker-compose-postgres.yml up -d --no-deps cloudbeaver

For HTTPS access at https://pg.example.com (use your own url), use
nginx-pg.example.conf. It proxies to the local-only CloudBeaver port and
requires nginx Basic Auth in addition to CloudBeaver's own login. Complete
the first-run setup over the SSH tunnel first. Point the domain's DNS at the
server, and configure certificate/key paths in the example to use a
certificate covering pg.example.com.

If you're using the dockerized nginx front end (see above, the install.sh
default), create the htpasswd file and render the site config into
docker/nginx/conf.d/ instead of /etc/nginx, and reload the container, not
systemctl:

  sudo htpasswd -c docker/nginx/cloudbeaver.htpasswd dbadmin
  sudo sed 's|/etc/nginx/cloudbeaver.htpasswd|/etc/nginx/extra/cloudbeaver.htpasswd|' \
    docker/nginx-pg.example.conf > docker/nginx/conf.d/pg.conf
  # add a `- ./nginx/cloudbeaver.htpasswd:/etc/nginx/extra/cloudbeaver.htpasswd:ro`
  # volume to the nginx service in docker-compose-nginx.yml, then:
  docker compose -f docker/docker-compose-nginx.yml up -d
  docker exec fcr-nginx nginx -s reload

Use htpasswd without -c when adding users to an existing password file.

If nginx instead runs on the host (not via docker-compose-nginx.yml), use the
traditional sites-available/sites-enabled layout:

  sudo htpasswd -c /etc/nginx/cloudbeaver.htpasswd dbadmin
  sudo chown root:www-data /etc/nginx/cloudbeaver.htpasswd
  sudo chmod 640 /etc/nginx/cloudbeaver.htpasswd
  sudo cp docker/nginx-pg.example.conf /etc/nginx/sites-available/pg.example.com
  sudo ln -s /etc/nginx/sites-available/pg.example.com /etc/nginx/sites-enabled/
  sudo nginx -t && sudo systemctl reload nginx

The htpasswd utility is provided by apache2-utils on Ubuntu; install it if
missing. Use your nginx worker group instead of www-data on other distributions.
If CLOUDBEAVER_PORT is customized, update proxy_pass in the nginx example too.

Create a PostgreSQL connection with:
- Host: postgres (the Docker service name, not localhost)
- Port: 5432 (internal port, regardless of POSTGRES_PORT)
- Database: the POSTGRES_DB value in docker/.env (default: webui_db)
- Username/password: the existing database credentials configured by
  POSTGRES_USER / POSTGRES_PASSWORD. Do not change those values to connect to
  an existing database; changing environment variables does not reset its users.

Use Test Connection before saving. A read-only query such as SELECT current_database(),
current_user; verifies which database and role you are using. Prefer read-only
queries when inspecting Open WebUI settings; direct edits can bypass application
validation and may require restarting both Open WebUI instances.

CLOUDBEAVER_PORT overrides the host port (default 8978); adjust the tunnel to
match. CLOUDBEAVER_IMAGE overrides the image (default dbeaver/cloudbeaver:latest);
pin an explicit release tag for controlled upgrades.
CloudBeaver accounts and saved connection settings persist in the
cloudbeaver-workspace volume. The existing stop/remove scripts include
CloudBeaver; remove.sh --volumes and remove-dev.sh --volumes also delete its
workspace, as well as the databases and other project data.


LTI gateway
-----------
See ../gateway/README.md. Set START_LTI=true plus the LTI_* variables in docker/.env;
start.sh then builds and starts docker-compose-lti.yml (the lti-gateway service and
the student-facing openwebui-lti instance). install.sh renders nginx-lti.example.conf
as the public front end automatically if you enable the LTI gateway during setup;
see "nginx (dockerized front end)" above to add or re-render it manually.

Moodle 5.3 External tool (LTI 1.3) settings for https://lti.fcr.lat:
- Tool URL:                 https://lti.fcr.lat/lti/launch
- Public keyset:            https://lti.fcr.lat/lti/jwks
- Initiate login URL:       https://lti.fcr.lat/lti/login
- Redirection URI(s):       https://lti.fcr.lat/lti/launch
                            https://lti.fcr.lat/lti/deeplink
- Content selection URL:    https://lti.fcr.lat/lti/launch

Set the public key type to "JWK keyset" and enable Deep Linking. These URLs are
also available from https://lti.fcr.lat/lti/config.

Running both Open WebUI instances
---------------------------------
The stock (admin/professor) and LTI (student) instances share Postgres and one
data volume (uploads, vector store), and must share WEBUI_SECRET_KEY. Pin
OPENWEBUI_IMAGE to the same explicit version tag for both and upgrade by
restarting one instance first so DB migrations don't race. Persistent settings
(e.g. ENABLE_SIGNUP, DEFAULT_USER_ROLE) live in the DB and apply to both.

To delete the containers: ./remove.sh (keeps data); ./remove.sh --volumes also deletes all data.

Default title, follow-up and tag generation preferences
------------------------------------------------------
Both Open WebUI Compose services default the personal automatic-title,
follow-up and tag generation toggles to off using DEFAULT_INTERFACE_SETTINGS:

  {"language": "es-ES", "title": {"auto": false}, "autoFollowUps": false, "autoTags": false}

There is no enclosing "ui" key in this variable. DEFAULT_USER_SETTINGS is not
read by the installed Open WebUI versions (v0.12.2 and v0.12.3). If docker/.env
sets DEFAULT_INTERFACE_SETTINGS, include title.auto, autoFollowUps and autoTags
there too: that value replaces the Compose default rather than merging with it.

ENABLE_TITLE_GENERATION=false controls the server-side title-generation task;
ENABLE_FOLLOW_UP_GENERATION=false controls the server-side follow-up task.
ENABLE_TAGS_GENERATION=false controls the server-side tag-generation task.
These variables do not set the user's personal toggles.

On an existing installation, saved database configuration takes precedence over
these environment defaults. In the administrator's default Interface settings,
turn off automatic title, follow-up and tag generation and save. This updates
ui.default_interface_settings; rebuilding images or recreating containers alone
does not replace that saved value. Both instances share it through PostgreSQL.
For existing installations, also disable follow-up and tag generation in the
admin task settings (task.follow_up.enable and task.tags.enable); their saved
values override the environment too.
Users without a personal override (including new users) inherit the default;
an explicit personal choice is preserved. Reload the page to fetch new defaults.
Do not delete volumes or disable all persistent configuration to apply this change.


Update openwebui:
-----------------
docker compose -f docker-compose-openwebui.yml pull