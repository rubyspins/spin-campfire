# Campfire on Spin Road

An unofficial port of [37signals' Campfire](https://github.com/basecamp/once-campfire) to
[Spin Road](https://github.com/rubyspins/spin-road) and [Spinoff](https://github.com/rubyspins/spinoff).
The same source runs on CRuby and compiles to one native binary with Spinel. It uses
Campfire's Rails database schema.

It matches Campfire at revision [`90b3300`](https://github.com/basecamp/once-campfire/tree/90b3300).
Its database is at upstream [`b48ff19`](https://github.com/basecamp/once-campfire/tree/b48ff19), and it
brings an older one up to it as Rails does. Newer upstream work (email, custom emoji, imports)
isn't in yet, apart from the light and dark mode choice and upstream's answers to bots whose
webhook fails.

**Work in progress.** Campfire's own interface is in place. Sign-in, rooms, direct
messages, mentions, boosts, search and files work behind it, and open pages follow
messages, typing, unread rooms and the sidebar live. Profiles, account settings, custom
styles, bans, chat bots and their API, push notifications, link previews, stills for videos
and PDFs, and session transfer by QR code work too. Every page has been compared with Rails
Campfire on the same data (`test/parity/`).

Not done yet: a security review, load and benchmark numbers, checks in Safari, Firefox and on
an iPhone (CI's browser run uses Chromium), and a published image.

## Build and test

Needs Ruby 4.0, SQLite, OpenSSL and libvips headers, `ffmpeg` and `pdftoppm` for the preview
tests, and a Spinel checkout at the revision in `deps.env`.

```sh
bin/setup                        # dependencies into vendor/
bundle install
export SPINEL_ROOT=/path/to/spinel
bin/build                        # build/bin/campfire
bin/test                         # both runtimes; or: bin/test cruby test/rooms_test.rb
```

`ROAD_SRC=/path/to/spin-road bin/setup` uses a local Road checkout.

## Run

```sh
SECRET_KEY_BASE=$(openssl rand -hex 32) PORT=3000 THREADS=4 SPINEL_FIBER_STACK=1M build/bin/campfire
```

`WORKERS` (default 1) is how many processes serve requests.
`THREADS` (default 0, 4 in the container) lets each serve more than one request at a time.

Beside its `WORKERS`, the server runs one more process that calls chat bots' webhooks, when
someone mentions a bot or writes to it in a direct room. The jobs wait in the database, so
they survive a restart. A bot has 7 seconds and 1 MB to answer, as text or a file.

The same process sends push notifications when `VAPID_PUBLIC_KEY` and `VAPID_PRIVATE_KEY`
hold a P-256 key pair, base64url. Without them the bell only sets what a room notifies about.
Browsers allow push only over HTTPS or on `localhost`. To make a pair:

```sh
openssl ecparam -name prime256v1 -genkey -noout -out vapid.pem
openssl ec -in vapid.pem -pubout -outform DER | tail -c 65 | base64 | tr '+/' '-_' | tr -d '=\n'  # VAPID_PUBLIC_KEY
openssl ec -in vapid.pem -outform DER | tail -c +8 | head -c 32 | base64 | tr '+/' '-_' | tr -d '=\n'  # VAPID_PRIVATE_KEY
```

Bots use Rails' bot API with their key in the path (`/rooms/ID/KEY/messages`) or as a bearer token
(`/rooms/ID/bot/messages`): list messages 40 at a time, post, edit and delete their own, and boost.

That jobs process also makes stills for videos (with `ffmpeg`) and PDFs (with `pdftoppm`, from
poppler-utils). Both are optional: without them a video plays with no still and a PDF is a link.

Or in a container (Podman or Docker), with its data in a volume. `HTTP_PORT` changes the port inside from 80:

```sh
podman build -t campfire .
podman run -p 3000:80 -v campfire:/rails/storage -e SECRET_KEY_BASE=$(openssl rand -hex 32) campfire
```

### Switching from Rails Campfire

Stop the Rails container and start this image with the same `podman run` flags and volume; only
the image name changes. Everything made in Rails is there, and Rails opens the volume again
afterwards, including installs on newer upstream versions. Everyone signs in again: Rails'
cookies don't carry over. With [ONCE](https://github.com/basecamp/once), use
`once deploy ghcr.io/rubyspins/spin-campfire --host chat.example.com`.

It reads Rails' `SECRET_KEY_BASE`, `VAPID_PUBLIC_KEY`, `VAPID_PRIVATE_KEY`, `DISABLE_SSL`,
`MAX_ATTACHMENT_SIZE` (here `0` keeps the 25 MiB default) and `WEB_CONCURRENCY` (as `WORKERS`),
and ignores the rest. There is no TLS inside, so `TLS_DOMAIN` does nothing: put a proxy that
handles HTTPS in front. Email (`SMTP_*`) isn't supported yet.

`bin/campfire-cruby` takes the same settings. `DATABASE_PATH` defaults to
`storage/db/production.sqlite3`, `STORAGE_PATH` to the `files` directory beside `db`, and
`PUBLIC_DIR`, which holds the assets, to `public`. `MAX_UPLOAD_BYTES` is 25 MiB, or `MAX_ATTACHMENT_SIZE` as Rails reads it. On a new database, `/first_run` creates the account and its administrator, who invites people with the
account's join link. The session cookie is `Secure`: without TLS in front, set `DISABLE_SSL=true`.

A link preview waits up to 5 seconds on the linked site. With `THREADS=4`, the container's
default, each worker serves other requests meanwhile. Natively give threads a 1 MB stack
(`SPINEL_FIBER_STACK=1M`, also the container's default): 256 KB runs out under load.

Run it behind a proxy that sets `X-Forwarded-For` and `X-Forwarded-Proto`. Sign-in limits and
bans go by the client's address: the connection's own, or `X-Forwarded-For` when the connection
comes from a private or loopback address, as a proxy's does.

## Layout

| Path | Holds |
| --- | --- |
| `campfire/routes/` | One file per area, tested over HTTP in `test/` |
| `campfire/store/` | Queries, schema and triggers |
| `campfire/jobs/` | Bot webhooks, push and previews, run by the server's jobs process |
| `campfire/cable/` | Action Cable protocol and channels. Routes tell open pages what changed through `Live` |
| `campfire/ui/` | What templates read (`models.rb`) and call (`helpers.rb`). No queries |
| `views/` | Templates. `bin/generate` compiles them into `campfire/views.rb`, and setup, build and test run it |
| `frontend/` | Campfire's JavaScript. After a change, `bin/frontend` fingerprints it into `public/assets/`: commit both |

A new template needs a line in `test/templates.rb`, which renders each one on both runtimes.

In a route, don't call helpers such as `form` or `current_user_id` inside a nested block.
Natively that raises `NameError`. Read them into a local variable first.

[CONTRIBUTING.md](CONTRIBUTING.md) says how to take a task and what native builds allow.

## License

MIT. Campfire is copyright 37signals, LLC ([LICENSE-CAMPFIRE](LICENSE-CAMPFIRE)).
The port is copyright its contributors ([LICENSE](LICENSE)). Parts are adapted from other
MIT-licensed ports: see [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
