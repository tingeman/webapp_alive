# webapp_alive

A small Dash/Flask app that stores "alive" messages posted to `/submit_data` in the SQLite
database `/web_data/alive_info.db` and lists them on the page `/app/alive/`. Deployed on the
DTU SUS web server by the infrastructure repository `dtu_sus_web_server`
(`docker/compose_alive.yml`, `ansible/playbook_install_webapp_alive.yml`).

- `app/`: the app (`app.py`; `index.py`, `init_db.py`, `get_unique_server_ips.py` and
  `schema.sql` are old helpers, not used by the image). `app/read_me.txt` is an old note.
- `clients/send_alive.py`: a client that posts a message; history and how to run it again in
  [`clients/README.md`](clients/README.md).
- The image: `python:3.13.18-slim` pinned by digest, user `plotly` (uid/gid 30000, no sudo),
  gunicorn on port 8050 (1 sync worker, no `--reload`), HEALTHCHECK on `/app/alive/`.
  `/web_data` must be writable for uid 30000 (a bind mount in production); the app creates
  the database on the first message. No host port: nginx forwards `/app/alive/` only.
  `/submit_data` has no authentication and must never be reachable from the internet.

## Release

Releases are built from a tag by `scripts/build_image.sh` of `dtu_sus_web_server`, in WSL,
from that repository's root:

```bash
bash scripts/build_image.sh webapp_alive https://github.com/tingeman/webapp_alive.git 2026.1
```

It clones the tag, runs a plain `docker build`, then `bash tests/run.sh <image>` in the
checkout, and writes the release bundle only if the tests pass. Tags are CalVer:
`<year>.<n>` (`2026.1`, `2026.2`, ...). The version and the bundle's sha256 then go into
`ansible/vars/releases.yml` of `dtu_sus_web_server`, which deploys the bundle.

### Build and test locally

```bash
docker build -t webapp_alive:local .
bash tests/run.sh webapp_alive:local
```

`tests/run.sh` (see its header) checks the base image pin, the image (user, no sudo,
command, HEALTHCHECK, `pip check`), and starts the image with an empty temporary
`/web_data` on a private network: healthy, `/app/alive/` is 200, `/info` answers,
`clients/send_alive.py` posts a message with a unique id and the message is in the database
and the page's table. No network access, no secrets; everything is removed afterwards.

### Dependencies (lock file)

- Direct dependencies: `app/requirements.in`. Lock: `app/requirements.txt`, all transitive
  packages with hashes; the Dockerfile installs it with `pip install --require-hashes`.
- The lock holds the versions that ran in production on 2026-12-11 (pip freeze of the
  running container, Python 3.12.11), kept in `app/constraints-production-2025.txt`, so
  the first release behaves as before. Recompile it with
  `python scripts/compile_lock.py --constraints app/constraints-production-2025.txt`;
  the lock must equal that file.
- Upgrading (dash 4, pandas 3, gunicorn 26, ...) is a separate, deliberate release: raise the
  bounds in `requirements.in`, compile with `--upgrade --exclude-newer <date>` (the
  constraints file is not used then), run `tests/run.sh`, check the app, tag a new version.
  Then delete the constraints file or keep it as the record of the old versions.
- Compile the lock after editing `requirements.in` (needs Docker and Python 3.8+; uv runs in
  a container of the pinned Python image, versions from `compose.pins.env`):

```bash
python scripts/compile_lock.py                    # keep the locked versions, add/remove what changed
python scripts/compile_lock.py --package dash     # upgrade one package (repeatable)
python scripts/compile_lock.py --upgrade --exclude-newer 2026-11-01   # upgrade all, with a cooldown
```

- Base image: `ARG PYTHON_IMAGE` in the Dockerfile and `ALIVE_PYTHON_IMAGE` in
  `compose.pins.env` hold the same `python:<version>-slim@sha256:<digest>` (a test checks
  it). To update, change both (`docker buildx imagetools inspect python:3.13-slim`) and
  recompile the lock.
