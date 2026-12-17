# Campfire on Spin Road

An unofficial port of [37signals' Campfire](https://github.com/basecamp/once-campfire) to
[Spin Road](https://github.com/rubyspins/spin-road) and [Spinoff](https://github.com/rubyspins/spinoff).
The same source runs on CRuby and compiles to one native binary with Spinel. It uses
Campfire's Rails database schema.

**Work in progress.** Campfire's own interface is in place. Sign-in, rooms, direct
messages, mentions, boosts, search and live messages work behind it. Forms that edit or delete wait
for Road's form method override. Links to other pages, such as settings, lead nowhere until
their routes are ported.

## Build and test

Needs Ruby 4.0, SQLite, OpenSSL and libvips headers, and a Spinel checkout at the revision in `deps.env`.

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
SECRET_KEY_BASE=$(openssl rand -hex 32) PORT=3000 build/bin/campfire
```

`bin/campfire-cruby` takes the same settings. `DATABASE_PATH` defaults to
`storage/db/production.sqlite3`, `STORAGE_PATH` to the sibling `files` directory, and `PUBLIC_DIR`, which holds the assets, to `public`. There is no first-run setup yet, so a new database has no users.

## Layout

| Path | Holds |
| --- | --- |
| `campfire/routes/` | One file per area, with a matching file in `test/` |
| `campfire/store/` | SQL, schema and triggers |
| `campfire/cable/` | Action Cable protocol and channels |
| `campfire/ui/` | What templates read (`models.rb`) and call (`helpers.rb`). No queries |
| `views/` | Templates. `bin/views` compiles them into `campfire/views.rb`, which is committed |
| `frontend/` | Campfire's JavaScript. After a change, `bin/frontend` fingerprints it into `public/assets/` |

A new template needs a line in `test/templates.rb`, which renders each one on both runtimes.

In a route, don't call helpers such as `form` or `current_user_id` inside a nested block.
Natively that raises `NameError`. Read them into a local variable first.

[CONTRIBUTING.md](CONTRIBUTING.md) says how to take a task and what native builds allow.

## License

MIT. Campfire is copyright 37signals, LLC ([LICENSE-CAMPFIRE](LICENSE-CAMPFIRE)).
The port is copyright its contributors ([LICENSE](LICENSE)). Parts are adapted from other
MIT-licensed ports: see [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
