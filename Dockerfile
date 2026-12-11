# Base image: python 3.13.18-slim, pinned by digest (index digest, multi-arch), the same as
# webapp_nuki. build_image.sh builds without --build-arg, so this default is what releases
# use. It must equal ALIVE_PYTHON_IMAGE in compose.pins.env (tests/run.sh checks that).
# To update: docker buildx imagetools inspect python:3.13-slim, change both, then recompile
# the lock file with scripts/compile_lock.py (see README.md, "Release").
ARG PYTHON_IMAGE=python:3.13.18-slim@sha256:e48f59cdba69a3cbd9ed2cf0f348d90d45a8d350d98134cf1070bc106ee9ed90
FROM ${PYTHON_IMAGE}

ENV DASH_DEBUG_MODE=False

# The plotly user and group, uid/gid 30000 (owner of the data folder on the host). No sudo.
# /web_data holds the SQLite database alive_info.db, which the app creates on the first
# message. In production it is a bind mount that must be writable for uid 30000; the folder
# in the image only serves a container started without that mount.
ARG USER_UID=30000
RUN groupadd --gid "$USER_UID" plotly \
    && useradd --uid "$USER_UID" --gid "$USER_UID" --no-create-home --shell /usr/sbin/nologin plotly \
    && mkdir -p /web_data \
    && chown "$USER_UID:$USER_UID" /web_data

# The python packages from the hash lock (written by scripts/compile_lock.py from
# app/requirements.in). Before COPY ./app, so a code change does not reinstall packages.
COPY ./app/requirements.txt ./requirements.txt
RUN set -ex && \
    pip install --no-cache-dir --require-hashes -r ./requirements.txt

USER plotly
WORKDIR /var/www/app
COPY --chown=plotly:plotly ./app /var/www/app/

EXPOSE 8050
# The Dash page, served by the app itself (it does not open the database), checked with the
# image's own python (the image has no curl). --start-interval makes a fresh container
# healthy within seconds of gunicorn being ready (docker compose up --wait).
HEALTHCHECK --interval=30s --timeout=10s --start-period=60s --start-interval=2s --retries=3 \
    CMD ["python", "-c", "import urllib.request; urllib.request.urlopen('http://127.0.0.1:8050/app/alive/', timeout=8)"]
# gunicorn settings as before (defaults: 1 sync worker, 30 s timeout); no --reload.
CMD ["gunicorn", "-b", "0.0.0.0:8050", "app:server"]
