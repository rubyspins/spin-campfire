# Working on this repo

Read [README.md](README.md) for the layout. Each task comes as a handoff that says what to build, how to check it and which files it owns.

## Set up

Linux or macOS with Ruby 4.0, the SQLite, libpq, OpenSSL and libvips headers, `ffmpeg` and `pdftoppm` (`libsqlite3-dev libpq-dev libssl-dev libvips-dev ffmpeg poppler-utils`). Set `LANG=en_US.UTF-8`.

```sh
bundle install
bin/test cruby
```

To run the tests on PostgreSQL, give them a server they may create databases on:

```sh
podman run -d --name campfire-postgres -p 127.0.0.1:55440:5432 -e POSTGRES_USER=campfire -e POSTGRES_PASSWORD=campfire \
  docker.io/library/postgres:16 -c max_connections=400
CAMPFIRE_TEST_POSTGRES=postgres://campfire:campfire@127.0.0.1:55440/campfire bin/test cruby
```

The native build needs Spinel, which takes over 10 minutes to compile. You don't need it: CI builds and tests the native binary for every pull request.

## Change a gem

Our gems are pinned twice, and `bin/lint` fails when the two differ:

- `bundle update spin-road` moves `Gemfile.lock` to the newest commit.
- Delete its entry from `spin.lock` and run `$SPINEL_ROOT/bin/spin lock` for native builds.
- With a new Road, set `SPINEL_REV` in `deps.env` to its `Road::SPINEL`: `road build` refuses another compiler.

To try a local checkout, use `path:` in `Gemfile` and `path =` in `spin.toml`, and don't commit it.

## Take a task

1. Claim it by pushing a branch named after the handoff, such as `handoff/accounts`:

   ```sh
   git switch -c handoff/accounts
   git commit --allow-empty -m "Start accounts"
   git push -u origin handoff/accounts
   ```

   If the push is refused, someone has the task. Take another one.
2. Open a draft pull request into `main` and link the handoff.
3. Edit only the files your handoff owns. Keep changes to shared files small: `bin/campfire.rb`, `views/layouts`, `Gemfile`, `spin.toml`, `spec/support/server.rb`.
4. Push when `bin/test cruby` and `bin/lint` pass. `bin/lint -a` fixes what RuboCop safely can; `.rubocop_todo.yml` and the `exclude` lists in `.reek.yml` only shrink. Wait for CI, because native failures show up only there.
5. When CI is green, update the README if it is out of date, mark the pull request ready and stop. The owner merges.

To compare a page with Rails Campfire, see [test/parity/README.md](test/parity/README.md).

`campfire/views.rb` and `campfire/ui/assets.rb` are generated, not in Git. After editing a template, run `bin/generate` before starting the app.

## Style

- No `# frozen_string_literal` comments: string literals are always frozen in Spinel, and `bin/test` and `bin/campfire-cruby` run CRuby with `--enable-frozen-string-literal`. Use `+""` for a buffer.
- Plain `def`s, no `def self.`: a module starts with `extend self`. Route helpers go in a module above the routes, which `App` takes with `extend`.
- Queries use Spinoff: `Store[:users].where(id: id).update(name: name)`. One that runs for every request or message is a constant, built once: `BY_ID = Spinoff.from(:users).where(id: ARG).query`, then `BY_ID.first(Store.db, id)`. A list of ids is `where(id: LIST)`. The same code runs on SQLite and PostgreSQL, so raw SQL has to suit both: only `store/sqlite.rb` and `store/postgres.rb` may differ.

## What native builds don't allow

- `method_missing`, `define_method`, `instance_exec`, computed `send`.
- A bare helper call (`form`, `query`, `session`, `current_user_id`) in a block nested inside a route's block. It compiles, then raises `NameError` when it runs. Read the value into a local first.
- Request bodies over 64 KiB, unless the route sets `max_body`.

So every branch of your code needs a test over HTTP.

A `require` compiles the whole library, so check `bin/build` in the CI log after adding one. `uri`, `zlib` and `fileutils` together made up a third of the generated C.

## Rules

- No AI attribution in commits or pull requests.
- Keep docs and comments short. Remove what your change makes outdated.
- Keep the 37signals copyright. Never call this an official port. Code copied from a new source needs a row in `THIRD_PARTY_NOTICES.md`.
- Nothing private in the repo: no local paths, account files or unrelated project names.
- Ask the owner before opening issues or pull requests in other repositories.
