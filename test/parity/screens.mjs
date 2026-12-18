// Visits every page of Rails Campfire's routes on Rails and on this port, signed in as the
// seed's admin, a member and a bot owner, at 1280×800 and 390×844. Saves each pair of
// screenshots and the visible text, and lists the pages whose title, status or text differ.
// Not run in CI. See README.md beside it.
import * as playwright from "playwright"
import fs from "node:fs"
import path from "node:path"
import { parseArgs } from "node:util"

const { values: opts } = parseArgs({ options: {
  rails: { type: "string", default: "http://127.0.0.1:3001" },
  ours: { type: "string", default: "http://127.0.0.1:3000" },
  seed: { type: "string" },
  browser: { type: "string", default: "chromium" },
  out: { type: "string", default: "tmp/parity" },
  only: { type: "string" }
} })
if (!opts.seed) throw new Error("--seed DIR (the folder bin/seed made, with labels.json) is required")

const labels = JSON.parse(fs.readFileSync(path.join(opts.seed, "labels.json"), "utf8"))
const id = key => labels[key] ?? (() => { throw new Error(`no label ${key}`) })()
const password = id("passwords.all")
const apps = { rails: opts.rails, ours: opts.ours }
const viewports = { desktop: { width: 1280, height: 800 }, mobile: { width: 390, height: 844 } }

const r = key => id(`rooms.${key}`)
const m = key => id(`messages.${key}`)
const u = key => id(`users.${key}`)

// Pages per person. Each is [name, path] or [name, path, { header, before }].
const signedOut = [
  [ "sign-in", "/session/new" ],
  [ "first-run-taken", "/first_run" ],
  [ "join", `/join/${id("join_codes.signal")}` ],
  [ "transfer", `/session/transfers/${id("transfers.david")}` ],
  [ "transfer-expired", `/session/transfers/${id("transfers.david_expired")}` ],
  [ "not-found", "/no-such-page" ],
  [ "manifest", "/webmanifest" ],
  [ "banned-sign-in", "/session/new", { header: { "X-Forwarded-For": id("ips.banned") } } ]
]

const everyone = [
  [ "home", "/" ],
  [ "room-designers", `/rooms/${r("designers")}` ],
  [ "room-watercooler", `/rooms/${r("watercooler")}` ],
  [ "room-at-message", `/rooms/${r("watercooler")}/@${m("bot_in_watercooler")}` ],
  [ "room-direct", `/rooms/${r("david_and_kevin")}` ],
  [ "room-settings", `/rooms/${r("designers")}/settings` ],
  [ "room-involvement", `/rooms/${r("designers")}/involvement` ],
  [ "room-messages", `/rooms/${r("watercooler")}/messages` ],
  [ "room-refresh", `/rooms/${r("designers")}/refresh` ],
  [ "new-open-room", "/rooms/opens/new" ],
  [ "new-closed-room", "/rooms/closeds/new" ],
  [ "new-direct", "/rooms/directs/new" ],
  [ "boosts", `/messages/${m("boosted_many")}/boosts` ],
  [ "new-boost", `/messages/${m("boosted_many")}/boosts/new` ],
  [ "message-edit", `/rooms/${r("designers")}/messages/${m("plain")}/edit` ],
  [ "search-empty", "/searches" ],
  [ "search", "/searches?q=launch" ],
  [ "search-none", "/searches?q=zzzznothing" ],
  [ "profile", "/users/me/profile" ],
  [ "user-jason", `/users/${u("jason")}` ],
  [ "user-bot", `/users/${u("bender")}` ],
  [ "sidebar", "/users/me/sidebar" ],
  [ "push-subscriptions", "/users/me/push_subscriptions" ],
  [ "account", "/account/edit" ],
  [ "account-users", "/account/users" ],
  [ "autocomplete", "/autocompletable/users?query=j" ],
  [ "qr-code", `/qr_code/${Buffer.from("https://example.com/join/" + id("join_codes.signal")).toString("base64url")}` ],
  [ "not-found-room", "/rooms/999999" ]
]

const admin = [
  [ "room-edit-open", `/rooms/opens/${r("designers")}/edit` ],
  [ "room-edit-closed", `/rooms/closeds/${r("quiet")}/edit` ],
  [ "room-unrenderable", `/rooms/${r("broken")}` ],
  [ "room-archive-invisible", `/rooms/${r("archive")}` ],
  [ "account-user-edit", `/account/users/${u("kevin")}/edit` ],
  [ "custom-styles", "/account/custom_styles/edit" ]
]

const botOwner = [
  [ "bots", "/account/bots" ],
  [ "new-bot", "/account/bots/new" ],
  [ "bot-edit", `/account/bots/${u("bender")}/edit` ],
  [ "bot-edit-deploy", `/account/bots/${u("deploy_bot")}/edit` ]
]

const member = [
  [ "closed-room-not-in", `/rooms/${r("broken")}` ],
  [ "account-forbidden", "/account/edit" ],
  [ "bots-forbidden", "/account/bots" ],
  [ "custom-styles-forbidden", "/account/custom_styles/edit" ]
]

const people = [
  { who: "signed-out", pages: signedOut },
  { who: "admin", email: "david@37signals.com", pages: [ ...everyone, ...admin ] },
  { who: "member", email: "kevin@37signals.com", pages: [ ...everyone, ...member ] },
  { who: "bot-owner", email: "jason@37signals.com", pages: botOwner },
  { who: "no-rooms", email: id("emails.loner"), pages: [ [ "welcome", "/" ] ] }
]

async function signIn(page, base, person) {
  await page.goto(`${base}/session/new`)
  await page.locator('[name="email_address"]').fill(person.email)
  await page.locator('[name="password"]').fill(password)
  await Promise.all([ page.waitForURL(url => !url.pathname.startsWith("/session")), page.locator('form [type="submit"]').first().click() ])
}

async function capture(page, base, [ name, pathname, extra = {} ], dir) {
  if (extra.header) await page.setExtraHTTPHeaders(extra.header)
  const response = await page.goto(base + pathname, { waitUntil: "load" }).catch(error => ({ error }))
  // A page that keeps a request open (the transfer page's PUT) never goes idle, so wait a while at most.
  await page.waitForLoadState("networkidle", { timeout: 5000 }).catch(() => {})
  if (extra.header) await page.setExtraHTTPHeaders({})
  await page.waitForTimeout(300) // let Stimulus settle: times, unread marks, scroll position
  const status = response?.error ? `error: ${response.error.message.split("\n")[0]}` : response?.status()
  const title = await page.title().catch(() => "")
  const text = await page.evaluate(() => document.body?.innerText ?? document.documentElement.textContent).catch(() => "")
  await page.screenshot({ path: path.join(dir, `${name}.png`), fullPage: true }).catch(() => {})
  fs.writeFileSync(path.join(dir, `${name}.txt`), text)
  return { status, title, url: new URL(page.url()).pathname, text }
}

// Masks what differs by design: the host in links, times, ids and per-run tokens.
const normalize = (text, base) => text.replaceAll(base, "BASE").replace(/\b\d{1,2}:\d{2}\s?(am|pm)?/gi, "TIME").replace(/[A-Za-z0-9_-]{24,}/g, "TOKEN").split("\n").map(l => l.trim()).filter(Boolean)

function lineDiff(a, b) {
  const setB = new Set(b), setA = new Set(a)
  return { onlyRails: a.filter(l => !setB.has(l)), onlyOurs: b.filter(l => !setA.has(l)) }
}

const browser = await playwright[opts.browser].launch()
const report = []
for (const [ size, viewport ] of Object.entries(viewports)) {
  for (const person of people) {
    const results = {}
    for (const [ app, base ] of Object.entries(apps)) {
      const dir = path.join(opts.out, size, person.who, app)
      fs.mkdirSync(dir, { recursive: true })
      const context = await browser.newContext({ viewport, isMobile: size === "mobile", hasTouch: size === "mobile", timezoneId: "UTC", locale: "en-US" })
      const page = await context.newPage()
      if (person.email) await signIn(page, base, person)
      results[app] = {}
      for (const entry of person.pages) {
        if (opts.only && !entry[0].includes(opts.only)) continue
        results[app][entry[0]] = await capture(page, base, entry, dir)
      }
      await context.close()
    }
    for (const name of Object.keys(results.rails)) {
      const a = results.rails[name], b = results.ours[name]
      const { onlyRails, onlyOurs } = lineDiff(normalize(a.text, apps.rails), normalize(b.text, apps.ours))
      const differs = a.status !== b.status || a.title !== b.title || a.url !== b.url || onlyRails.length || onlyOurs.length
      if (differs) report.push({ size, who: person.who, name, rails: { status: a.status, title: a.title, url: a.url }, ours: { status: b.status, title: b.title, url: b.url }, onlyRails, onlyOurs })
    }
  }
}
await browser.close()

fs.writeFileSync(path.join(opts.out, "report.json"), JSON.stringify(report, null, 2))
for (const row of report) {
  console.log(`\n${row.size} ${row.who} ${row.name}`)
  for (const key of [ "status", "title", "url" ]) if (row.rails[key] !== row.ours[key]) console.log(`  ${key}: rails ${JSON.stringify(row.rails[key])}, ours ${JSON.stringify(row.ours[key])}`)
  for (const line of row.onlyRails.slice(0, 8)) console.log(`  - ${line}`)
  for (const line of row.onlyOurs.slice(0, 8)) console.log(`  + ${line}`)
}
console.log(`\n${report.length} pages differ. Screenshots and text: ${opts.out}`)
