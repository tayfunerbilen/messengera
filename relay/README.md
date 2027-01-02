# Messengera relay

The small server between the `era` service on the Mac and the iPhone app. It carries messages and files while the two devices are on different networks, and keeps them for at most 7 days when the other side is offline. The content is end to end encrypted: the relay sees envelopes and cannot read them.

It is a single Bun process. The data lives in SQLite and a folder of files; no other service or package is needed. The contract is in [docs/PROTOCOL.md](../docs/PROTOCOL.md), section 1.

## Settings

| Variable | Required | Default | Meaning |
|---|---|---|---|
| `ERA_RELAY_SECRET` | yes | | The password for starting a new pairing, at least 24 characters. |
| `PORT` | no | `8787` | The port to listen on. |
| `ERA_DATA_DIR` | no | `./data` | The folder for permanent data. |
| `ERA_TRUST_PROXY` | no | off | With `1` the client address is taken from the last value of the `X-Forwarded-For` header. |

To make a password: `openssl rand -base64 32`

## Run it on your computer

You need Bun 1.3 or newer. There are no packages to install.

```sh
ERA_RELAY_SECRET="$(openssl rand -base64 32)" bun start
curl http://127.0.0.1:8787/healthz     # {"ok":true}
bun test
```

If the port is taken, set another one, such as `PORT=8788`.

## Run it on a server

### With Docker Compose

This starts the relay and [Caddy](https://caddyserver.com), which gets the certificate for HTTPS and renews it. The server needs Docker, a domain that points to it, and the ports 80 and 443 open and free.

```sh
cp .env.example .env && chmod 600 .env    # then write your domain and a password into it
docker compose up -d
curl https://relay.example.com/healthz   # {"ok":true}
```

To update, run `git pull` and `docker compose up -d --build`. `docker compose down` stops both and keeps the data; with `-v` it deletes the data too, and you have to pair the phone again.

### With a proxy of your own

```sh
docker build -t era-relay .
docker run -d --name era-relay --restart unless-stopped \
  -p 127.0.0.1:8787:8787 -v era-relay:/data \
  --env-file era-relay.env era-relay
```

The file `era-relay.env` holds `ERA_RELAY_SECRET=…` and `ERA_TRUST_PROXY=1`. Only you should be able to read it (`chmod 600 era-relay.env`).

The relay speaks plain HTTP. **The server in front of it has to provide TLS.** With Caddy this is enough:

```
relay.example.com {
	reverse_proxy 127.0.0.1:8787
}
```

With nginx:

```nginx
location / {
    proxy_pass http://127.0.0.1:8787;
    proxy_http_version 1.1;
    proxy_set_header Upgrade $http_upgrade;
    proxy_set_header Connection "upgrade";
    proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;
    proxy_read_timeout 120s;
    client_max_body_size 16m;
}
```

Platforms that run containers for you work as well. Mind these points:

- **Run one copy only.** The connections live in the memory of the process. A second process that opens the same data folder does not start. Set the number of copies to 1 and switch off deployments that overlap (zero downtime).
- **`/data` has to be a permanent disk.** If it is lost, you have to pair the phone again. Do not use a network disk (NFS, SMB), because of SQLite.
- **Write permission:** the container runs as the user `bun` (uid 1000), not as root. If you mount a folder of your own, run `chown 1000 folder`. On platforms that mount the disk for root you may have to run the container with uid 0.
- **Set `ERA_TRUST_PROXY=1` only when a proxy is in front of it.** Without one, everybody could make up their address. If there is a proxy and the setting is off, all clients count as one address and share its limits.
- **Request bodies need a length.** Uploads without `Content-Length` (chunked) are refused with 400, so the proxy must not turn bodies into chunked ones.

## Good to know

- A restart is safe: the hashes of the tokens, the queue, its order and the files are on disk. After `SIGTERM` running requests get up to 5 seconds to finish.
- Everything that has expired is deleted every 10 minutes.
- Live pictures in a call go through a connection of their own and are never stored. They need at most about 4.5 Mbit/s in and the same out, 34 MB each way per minute, and next to nothing while both devices are in the same network.
- The log holds no content, passwords, tokens or complete room ids.
- For a backup, stop the process and copy the `/data` folder. While it runs, `sqlite3` cannot open the database, because the file is locked.
