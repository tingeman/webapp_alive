# Deploying webapp_alive

How to run this app: the runtime contract, how to build an image, a ready compose file, the
reverse proxy config, and how to run it with plain Docker.

## 1. Status

- **Retired** from its production server on 2026-12-11.
- **The last release is tag `2026.1`.** Build the image from the tag (section 3).
- Operators of the original deployment find the server-specific steps (release location,
  data location, deployment files) in the private infrastructure repository.

## 2. Runtime contract

- The image runs gunicorn on port **8050** as user `plotly`, **uid/gid 30000**.
- **`/web_data` must be a folder writable by uid 30000.** The app keeps
  `/web_data/alive_info.db` there, and SQLite writes its journal next to it, so both the
  folder and the file must be writable. A bind mount of a folder owned by uid 30000 works.
- **If the database file is missing, the app creates an empty one** on the first request
  (the HEALTHCHECK makes one right after start). Check that the right folder is mounted and
  `alive_info.db` is in it *before* starting the container, or the history seems lost.
- No secrets, no env files, no environment variables needed.
- HEALTHCHECK (in the image) on `http://127.0.0.1:8050/app/alive/`.
- The URL prefix **`/app/alive/` is fixed** in `app/app.py`; the proxy must pass
  `/app/alive/` unchanged (no prefix stripping).
- **`/submit_data` and `/info` sit at the root**, not under the prefix, and have **no
  authentication**: anyone who reaches `/submit_data` can write to the database. Never
  expose them publicly. Clients reach them directly on the Docker network or through a
  loopback-only port; see [clients/README.md](clients/README.md).

## 3. Building an image

From a checkout of the tag (x86_64, Docker):

```bash
git checkout 2026.1
docker build -t webapp_alive:2026.1 .
bash tests/run.sh webapp_alive:2026.1
```

`tests/run.sh` must pass before the image is used (see its header and README.md, "Build and
test locally"). To move the image to a host without building there, save it as a release
bundle and keep a checksum with it:

```bash
docker save webapp_alive:2026.1 | gzip > webapp_alive-2026.1.tar.gz
sha256sum webapp_alive-2026.1.tar.gz > webapp_alive-2026.1.tar.gz.sha256
```

A release script that does this should build from the tag, run `tests/run.sh`, and write
the bundle only if the tests pass. Never overwrite a published version; tag a new one
(`<year>.<n>`).

## 4. Compose file

Complete, ready to copy (e.g. as `compose_alive.yml`). Replace the network name `proxy` with
the network your reverse proxy is on, and `/path/to/alive-data` with your data folder.

```yaml
name: alive

services:
  webapp_alive:
    # The reverse proxy reaches the app by this name: webapp_alive:8050.
    container_name: webapp_alive
    image: webapp_alive:${WEBAPP_ALIVE_VERSION:?set WEBAPP_ALIVE_VERSION, e.g. 2026.1}
    # Built locally or loaded from a release bundle (docker load), never pulled.
    pull_policy: never
    # Healthcheck: the image's own HEALTHCHECK on /app/alive/.
    volumes:
      # Folder with alive_info.db, writable for uid 30000. create_host_path false: a missing
      # folder (e.g. a share not mounted) stops compose instead of creating an empty one.
      - type: bind
        source: /path/to/alive-data
        target: /web_data
        bind:
          create_host_path: false
    networks:
      - proxy
    # No published port: the proxy is the only way in. Only for clients/send_alive.py run
    # on the host itself, add a loopback-only port:
    # ports:
    #   - "127.0.0.1:8050:8050"
    restart: unless-stopped

networks:
  proxy:
    # The network your reverse proxy is on, created outside this file.
    name: proxy
    external: true

# Logs: docker logs webapp_alive
```

## 5. Reverse proxy (nginx)

nginx must be on the same Docker network and have Docker's DNS as resolver in the `http`
block:

```nginx
resolver 127.0.0.11 valid=30s;  # Docker's internal DNS resolver
```

The location blocks, in the `server` block of your site (e.g. `example.org`):

```nginx
location /app/alive/ {
    # Use variable to enable dynamic resolution
    set $upstream_alive webapp_alive:8050;
    proxy_pass http://$upstream_alive;
    proxy_set_header Host $host;
    proxy_set_header X-Real-IP $remote_addr;
    proxy_set_header X-Forwarded-For $remote_addr;
    proxy_redirect off;
    proxy_http_version 1.1;
    proxy_set_header Upgrade $http_upgrade;
    proxy_set_header Connection "upgrade";
    proxy_next_upstream error timeout invalid_header http_500 http_502 http_503 http_504;

    # Handle upstream errors gracefully
    proxy_intercept_errors on;
    error_page 502 503 504 = @alive_unavailable;
}

location @alive_unavailable {
    return 503 "Alive service is temporarily unavailable";
    add_header Content-Type text/plain;
}
```

Why this pattern: with the upstream in a variable, nginx resolves `webapp_alive` **per
request** (through the resolver) instead of once at start-up. nginx therefore starts and
reloads without the app, and picks up a recreated container without a reload. When the app
is down or not resolvable, the `error_page` sends the request to `@alive_unavailable`, which
answers a plain 503 instead of an nginx error page. `proxy_pass` has no URI part, so the path
`/app/alive/...` reaches the app unchanged. Do **not** add locations for `/submit_data` or
`/info`.

## 6. Running it with plain Docker

On any Docker host (x86_64) behind a reverse proxy. In a folder with the compose file of
section 4 (and the bundle files of section 3, if the image was not built on this host):

```bash
sha256sum -c webapp_alive-2026.1.tar.gz.sha256   # only with a bundle
docker load < webapp_alive-2026.1.tar.gz         # only with a bundle
docker network create proxy                      # only if the proxy's network does not exist yet
sudo mkdir -p /path/to/alive-data && sudo chown 30000:30000 /path/to/alive-data  # data folder, if new
WEBAPP_ALIVE_VERSION=2026.1 docker compose -f compose_alive.yml up -d --wait
docker logs webapp_alive
```

Copy an existing `alive_info.db` into the data folder (owned by 30000) to keep the history.
Add the proxy config of section 5, then check:

- `https://example.org/app/alive/` answers 200 through the proxy. The page's date range
  defaults to the last month (computed when the app starts); move it back to see older
  messages.
- `docker logs webapp_alive` shows gunicorn started, no errors.
- `/submit_data` and `/info` are **not** reachable through the proxy.

## 7. Upgrading packages later

See README.md, "Dependencies (lock file)": the lock holds the 2025 production versions
(`app/constraints-production-2025.txt`); upgrading (dash 4, pandas 3, ...) is a separate,
deliberate release with its own tag and `tests/run.sh` run.
