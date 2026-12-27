# Running Campfire

## Settings

All are environment variables. `SECRET_KEY_BASE` is the only one that must be set.

| Variable | Default | Meaning |
| --- | --- | --- |
| `SECRET_KEY_BASE` | | Signs sessions and links |
| `HTTP_PORT` | `80` | The port inside the container |
| `PORT`, `BIND` | `4592`, `127.0.0.1` | The same without the container |
| `WORKERS` | `1` | Processes that serve requests. `WEB_CONCURRENCY`, as Rails reads it, works in the container |
| `THREADS` | `4`, or `0` without the container | Requests each process serves at once |
| `SPINEL_FIBER_STACK` | `1M` in the container | A native thread's stack. Set `1M` yourself outside it: 256 KB runs out under load |
| `SPINEL_WORKERS` | `3` in the container | System threads each native process runs Ruby on. More takes memory and answers no faster here |
| `SPINEL_GC_HEADROOM_KB` | `512` in the container | New garbage a native process collects after, in KB for each of those threads. Less saves a little memory, but search slows down. `0` waits for as much as is in use |
| `DISABLE_SSL` | | `true` when nothing in front handles HTTPS: cookies are `Secure` otherwise |
| `MAX_ATTACHMENT_SIZE` | `25MB` | As Rails reads it. `0` keeps the default. `MAX_UPLOAD_BYTES`, in bytes, wins over it |
| `VAPID_PUBLIC_KEY`, `VAPID_PRIVATE_KEY` | | Turn on push notifications |
| `CAMPFIRE_RESPONSE_CACHE_MB` | `64` | Rendered pages kept by each process. `0` keeps none |
| `DATABASE_PATH` | `storage/db/production.sqlite3` | A SQLite file, or a PostgreSQL URL. In the container, the file is always in the volume |
| `STORAGE_PATH` | `files` beside `db` | Outside the container |
| `PUBLIC_DIR` | `public` | Outside the container |

Without the container:

```sh
SECRET_KEY_BASE=$(openssl rand -hex 32) PORT=3000 THREADS=4 SPINEL_FIBER_STACK=1M DISABLE_SSL=true build/bin/campfire
```

One more process runs jobs: bots' webhooks, push notifications, email, and stills for videos (with `ffmpeg`) and
PDFs (with `pdftoppm`). Jobs wait in the database, so they survive a restart. Without those two programs a
video has no still and a PDF is a link.

## PostgreSQL

Set `DATABASE_PATH` to `postgres://user:password@host/campfire`. The first start makes the tables. Each process
keeps a connection per thread and one more for its caches. Uploads stay in `STORAGE_PATH`.
A Rails Campfire's SQLite database can't be moved over yet, and Rails can't open this one.

## HTTPS

There is no TLS inside, and `TLS_DOMAIN` does nothing. Put a proxy in front that handles HTTPS and sets
`X-Forwarded-For` and `X-Forwarded-Proto`. Sign-in limits and bans go by the client's address, taken from
`X-Forwarded-For` only when the connection comes from a private or loopback address.

## Push notifications

Browsers allow push only over HTTPS or on `localhost`. To make a key pair:

```sh
openssl ecparam -name prime256v1 -genkey -noout -out vapid.pem
openssl ec -in vapid.pem -pubout -outform DER | tail -c 65 | base64 | tr '+/' '-_' | tr -d '=\n'  # VAPID_PUBLIC_KEY
openssl ec -in vapid.pem -outform DER | tail -c +8 | head -c 32 | base64 | tr '+/' '-_' | tr -d '=\n'  # VAPID_PRIVATE_KEY
```

## Email

With email set up, the sign-in page offers "Forgot your password?". The link works once, for 15 minutes. Set:

| Variable | Default | Meaning |
| --- | --- | --- |
| `SMTP_ADDRESS` | | The mail server |
| `MAILER_FROM_ADDRESS` | | The sender, like `Campfire <campfire@chat.example.com>` |
| `BASE_URL` | `https://` and the first `TLS_DOMAIN` | Campfire's public address, for the links |
| `SMTP_PORT` | `587` | |
| `SMTP_USERNAME`, `SMTP_PASSWORD` | | Leave out for a server without a login |
| `SMTP_TLS` | | STARTTLS, always. `true` for TLS from the start (port 465). `none` for a server without TLS or login on your own network |
| `SMTP_DOMAIN` | `localhost` | The name to give the server |
| `SMTP_ENABLED` | | `false` turns email off |

These are Rails Campfire's settings, but a server must have a valid certificate (`SMTP_SSL_VERIFY_MODE=none` keeps email off) and
take a plain login. The log says why email is off when `SMTP_ADDRESS` is set. Email for new members, changed addresses and
missed messages isn't in yet.

## Bots

A bot hears messages that mention it, and all of them in a direct room. Its webhook has 7 seconds and 1 MB to
answer, as text or a file. Bots can also list messages 40 at a time, post, edit and delete their own, and boost,
with their key in the path (`/rooms/ID/KEY/messages`) or as a bearer token (`/rooms/ID/bot/messages`).

## Switching from Rails Campfire

No image is published: build it as the README says. Then stop the Rails container and start this one with the
same flags and volume. Everything made in Rails is there, and Rails opens the volume again afterwards,
including installs on newer upstream versions. Everyone signs in again, since Rails' cookies don't carry over.
Email covers [password resets](#email) only.
