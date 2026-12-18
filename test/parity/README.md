# Parity screens

Compares every page of Rails Campfire's routes with this port, on the same seed, as the
seed's admin (David), a member (Kevin), a bot owner (Jason), someone in no rooms and signed out,
at 1280×800 and 390×844. Not run in CI.

Needs Podman (or Docker), Node 22 and a checkout of
[once-campfire-verification](https://github.com/roundhouse-rb/once-campfire-verification) beside this one.

```sh
(cd ../once-campfire-verification && npm ci && bin/seed --output tmp/parity-seed)
podman build -t campfire .
test/parity/start ../once-campfire-verification/tmp/parity-seed
cd test/parity && npm install && npx playwright install chromium
node screens.mjs --seed ../../../once-campfire-verification/tmp/parity-seed --out ../../tmp/parity
```

It prints the pages whose status, title, address or visible text differ, and writes
`tmp/parity/report.json` and a pair of screenshots per page under `tmp/parity/SIZE/PERSON/`.
`--only NAME` checks the pages whose name contains NAME. Times and tokens are masked.
`--browser firefox` or `--browser webkit` runs it in another engine (`npx playwright install firefox webkit` first).

`interactions.mjs` takes the same options and does the same things on both apps as David in
Designers: sends a message, edits it, boosts it twice, attaches an image, searches for it and
presses the notifications bell. It prints what each step showed and any script errors, side by side.
