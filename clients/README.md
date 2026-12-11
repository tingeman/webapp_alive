# clients/send_alive.py

A small client that sends an "alive" message to this app's `/submit_data` endpoint. The
messages are listed on the page `/app/alive/`.

## History

- The script lived in the infrastructure repository of the DTU SUS web server
  (file `send_alive.py` in its root) and ran from cron on the web server itself. It posted to the host port `127.0.0.1:8050`, which the old compose
  project published for the alive container. (The page itself is titled "Alive messages
  from RPi control boxes"; whatever runs on those boxes is not part of this repository.)
- In 2026 (a refactoring of the infrastructure repository) the app was moved to the standard release
  path and the host port 8050 was removed: the app is now only reachable on the Docker
  network (`webapp_alive:8050`), and nginx forwards only `/app/alive/` to it, not
  `/submit_data`. The script was moved here, unchanged except for the options below, and is
  **not installed** on the web server since.

## What it reports

One POST of a JSON object to `<url>/submit_data`, after a check that `<url>/info` answers
(up to 5 tries, 1 s apart). The app stores one row per key, with the client name and the
message id:

| key | content | option |
|---|---|---|
| `public_ip` | the answer of `http://ifconfig.me` | `-i` (or default) |
| `eth0_addr` | the local address used for outgoing traffic (UDP connect to 8.8.8.8, no packet sent) | `-i` (or default) |
| `sys_time` | the system time, `YYYY-mm-dd HH:MM:SS <zone>` | `-t` (or default) |
| `message` | the text of `-m` (or the first unknown argument), plus notes on what failed | `-m TEXT` |
| `client` | `socket.gethostname()` (stored as the row's client, not as a key) | always |
| `id` | the message id (stored as the row's message_id) | `--id`, default 999 |

Without `-a`, `-i` or `-t` everything is collected (`-a`). `-v` prints the payload and the
response; after a failed submit with `-v` it stops in `ipdb` (the only use of ipdb, imported
there, so ipdb is not needed otherwise).

Options added in 2026 (defaults = the old behaviour):

- `--url URL` or env `ALIVE_URL`: base URL of the app, default `http://127.0.0.1:8050`.
- `--id ID` or env `ALIVE_MESSAGE_ID`: message id, default `999`.

## Known bug: the fixed message id 999

The script always sends `id = 999` unless `--id` is given. The app stores a message only if
its `message_id` is not yet in the database (`app/app.py`, `submit_data`), so on any one
database only the **first** run was ever stored; every later run got `200 Payload processed`
but stored nothing. The bug is documented, not fixed, so the default behaviour stays as it
was. To store every run, give a unique id, e.g. `--id "$(hostname)-$(date -u +%Y%m%dT%H%M%SZ)"`
(the page shows the first 13 characters of the id).

## Requirements

Python 3 with `pip install -r clients/requirements.txt` (requests, netifaces, pytz; netifaces
is imported but not used).

## Running it on the web server again

Neither way is set up. Both need a change in the infrastructure repository (deployed
with its playbooks) and the fix of the message id above, or the runs will not be stored.

`/submit_data` has **no authentication**: anyone who can reach it can write to the
database. Never publish it on a public address, and never add an nginx location for it
without an address allowlist.

**(a) cron on the host plus a loopback-only port.** In the app's compose file
([DEPLOY.md](../DEPLOY.md), section 4) add to the `webapp_alive` service

```yaml
    ports:
      - "127.0.0.1:8050:8050"
```

so the port is reachable from the host only, then install the script and its packages in a
virtualenv on the host and add a cron entry, e.g.

```cron
*/30 * * * * /path/to/send_alive/venv/bin/python /path/to/send_alive/send_alive.py -a --id "$(hostname)-$(date -u +\%Y\%m\%dT\%H\%M\%SZ)"
```

This is closest to the old setup, but brings back a host port and a script outside the
release path.

**(b) a small container on the proxy network.** A container (or a scheduled `docker run`)
of an image with Python and the three packages, on the reverse proxy's network, running
`send_alive.py --url http://webapp_alive:8050 --id <unique id>` on a schedule. No host port
is needed. Note that `public_ip` and `eth0_addr` then describe the container's view
(the host's public address, the container's own address), and `client` is the container's
hostname unless it is set (`hostname:` in compose).

## Tests

`tests/run.sh` runs the script against a test container of the app image (unique `--id`, the
container's URL) and checks that the message arrives in the database and the page's table.
