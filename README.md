# Campfire on Spin Road

An unofficial port of [37signals' Campfire](https://github.com/basecamp/once-campfire) to
[Spin Road](https://github.com/rubyspins/spin-road) and [Spinoff](https://github.com/rubyspins/spinoff).
The same source runs on CRuby and compiles to one native binary with Spinel.

It opens the database and files of a Rails Campfire as they are, and Rails can open them again
([switching](docs/running.md#switching-from-rails-campfire)).

**Work in progress.** Everything in Campfire at
[`90b3300`](https://github.com/basecamp/once-campfire/tree/90b3300) works, and every page has been
compared with Rails on the same data (`test/parity/`). Newer upstream work (custom emoji,
imports, most email) isn't in yet, apart from password resets by email, the light and dark mode choice,
the answers to bots whose webhook fails and the database changes up to
[`b48ff19`](https://github.com/basecamp/once-campfire/tree/b48ff19).

## Run

With Podman or Docker:

```sh
podman build -t campfire .
podman run -p 3000:80 -v campfire:/rails/storage -e DISABLE_SSL=true -e SECRET_KEY_BASE=$(openssl rand -hex 32) campfire
```

Then open http://localhost:3000. The first visit creates the account and its administrator. Keep the
same `SECRET_KEY_BASE` afterwards: a new one signs everyone out. [docs/running.md](docs/running.md) has
the settings, HTTPS, push notifications and bots.

It keeps everything in one SQLite file, as Rails Campfire does, or on a PostgreSQL server: set `DATABASE_PATH`
to its URL ([PostgreSQL](docs/running.md#postgresql)).

## Build and test

Needs Ruby 4.0, the SQLite, libpq, OpenSSL and libvips headers, `ffmpeg` and `pdftoppm`, and for native builds a
Spinel checkout at the commit in `deps.env`.

```sh
bundle install
bin/test cruby                   # or one file: bin/test cruby spec/rooms_spec.rb
export SPINEL_ROOT=/path/to/spinel
bin/build                        # build/bin/campfire
bin/test                         # both runtimes
```

`bin/campfire-cruby` runs the app without compiling it. CRuby takes its gems from `Gemfile.lock`, native
builds from `spin.lock`, which `bin/build` fetches.

## Layout

| Path | Holds |
| --- | --- |
| `campfire/routes/` | One file per area |
| `campfire/store/` | Queries and the schema. `sqlite.rb` and `postgres.rb` hold what differs: search, triggers and opening |
| `campfire/jobs/` | Bot webhooks, push and previews, run by the server's jobs process |
| `campfire/cable/` | Action Cable protocol and channels. Routes tell open pages what changed through `Live` |
| `campfire/ui/` | What templates read (`models.rb`) and call (`helpers.rb`). No queries |
| `views/` | Templates. `bin/generate` compiles them into `campfire/views.rb`; build and test run it |
| `frontend/` | Campfire's JavaScript. After a change, `bin/frontend` fingerprints it into `public/assets/`: commit both |
| `spec/` | Specs over HTTP, the same for both runtimes. `templates.rb` renders each template: add new ones there |

[CONTRIBUTING.md](CONTRIBUTING.md) says how to take a task and what native builds allow.

## License

MIT. Campfire is copyright 37signals, LLC ([LICENSE-CAMPFIRE](LICENSE-CAMPFIRE)).
The port is copyright its contributors ([LICENSE](LICENSE)). Parts are adapted from other
MIT-licensed ports: see [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
