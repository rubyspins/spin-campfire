// Does the same things on Rails Campfire and on this port, signed in as the seed's admin in the
// designers room: send, edit, boost, attach a file, search, notifications bell. Prints what each step showed.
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
  out: { type: "string", default: "tmp/interactions" }
} })
if (!opts.seed) throw new Error("--seed DIR (the folder bin/seed made, with labels.json) is required")

const labels = JSON.parse(fs.readFileSync(path.join(opts.seed, "labels.json"), "utf8"))
const room = labels["rooms.designers"]
const word = `Parity${Date.now().toString(36)}`
const png = Buffer.from("iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==", "base64")

const lastMessage = page => page.locator(`.message:has-text("${word}")`).last()

const steps = [
  [ "send", async page => {
    const editor = page.locator(".composer [contenteditable=true]").first()
    await editor.click()
    await page.keyboard.type(`${word} one`)
    await page.keyboard.press("Enter")
    await lastMessage(page).waitFor({ timeout: 5000 })
    await page.reload()
    return (await lastMessage(page).innerText()).includes(`${word} one`) ? "sent, still there after reload" : "missing after reload"
  } ],
  [ "edit", async page => {
    const message = lastMessage(page)
    await message.hover()
    await message.locator(".message__options-btn").click()
    await message.locator(".message__edit-btn").click()
    const editor = message.locator("[contenteditable=true]").first()
    await editor.waitFor({ timeout: 5000 })
    await editor.click()
    await page.keyboard.press("ControlOrMeta+a")
    await page.keyboard.type(`${word} edited`)
    await message.locator('[type="submit"]').first().click()
    await page.locator(`.message:has-text("${word} edited")`).waitFor({ timeout: 5000 })
    return "edited"
  } ],
  [ "quick boost", async page => {
    const message = lastMessage(page)
    await message.hover()
    await message.locator(".message__options-btn").click()
    const emoji = await message.locator("[data-emoji]").first().getAttribute("data-emoji")
    await message.locator("[data-emoji]").first().click()
    await message.locator(`.boosts:has-text("${emoji}")`).waitFor({ timeout: 5000 })
    return `boosted ${emoji}`
  } ],
  [ "typed boost", async page => {
    const message = lastMessage(page)
    await message.locator(".boost__action").click()
    const input = message.locator(".input--boost")
    await input.waitFor({ timeout: 5000 })
    await input.fill("nice")
    await input.press("Enter")
    await message.locator('.boosts:has-text("nice")').waitFor({ timeout: 5000 })
    return "boosted nice"
  } ],
  [ "attach", async page => {
    await page.locator('.composer input[type="file"]').setInputFiles({ name: `${word}.png`, mimeType: "image/png", buffer: png })
    await page.locator(".composer [type=submit]").first().click()
    // The upload shows its file name, then the stored message replaces it with the image.
    await page.locator(".message").last().locator("img.message__attachment").waitFor({ timeout: 10000 })
    await page.reload()
    return await page.locator(".message").last().locator("img.message__attachment").count() ? "image shown, still there after reload" : "missing after reload"
  } ],
  [ "search", async page => {
    await page.goto(new URL(`/searches?q=${word}`, page.url()).href)
    const results = await page.locator(`.message:has-text("${word} edited")`).count()
    return `${results} result(s)`
  } ],
  [ "bell", async page => {
    await page.goto(new URL(`/rooms/${room}`, page.url()).href)
    const bell = page.locator(".button_to_change_notifying")
    await bell.locator("button").first().click({ force: true }) // it pulses, so it never holds still
    await page.waitForTimeout(1500)
    const notice = await bell.locator("dialog[open]").count() ? "not-allowed notice open" : "no notice"
    const label = async () => (await bell.locator("turbo-frame").innerText()).replace(/\s+/g, " ").trim()
    const before = await label()
    const next = bell.locator("turbo-frame button, turbo-frame a").first()
    if (await next.count()) { await next.click({ force: true }); await page.waitForTimeout(800) }
    return `${notice}; ${before || "(empty)"} → ${(await label()) || "(empty)"}`
  } ]
]

const browser = await playwright[opts.browser].launch()
const results = {}
for (const [ app, base ] of Object.entries({ rails: opts.rails, ours: opts.ours })) {
  const context = await browser.newContext({ viewport: { width: 1280, height: 800 }, timezoneId: "UTC", locale: "en-US", permissions: [ "notifications" ] })
  const page = await context.newPage()
  const errors = []
  let current = "sign in"
  page.on("pageerror", error => { errors.push(`${current}: ${error.message}`); if (process.env.STACKS) console.log(error.stack) })
  await page.goto(`${base}/session/new`)
  await page.locator('[name="email_address"]').fill("david@37signals.com")
  await page.locator('[name="password"]').fill(labels["passwords.all"])
  await Promise.all([ page.waitForURL(url => !url.pathname.startsWith("/session")), page.locator('form [type="submit"]').first().click() ])
  await page.goto(`${base}/rooms/${room}`)
  results[app] = {}
  for (const [ name, step ] of steps) {
    current = name
    results[app][name] = await step(page).catch(error => `FAILED: ${error.message.split("\n")[0]}`)
    fs.mkdirSync(path.join(opts.out, app), { recursive: true })
    await page.screenshot({ path: path.join(opts.out, app, `${name.replace(/ /g, "-")}.png`) }).catch(() => {})
  }
  results[app]["script errors"] = errors.length ? errors.join("; ") : "none"
  await context.close()
}
await browser.close()

for (const name of Object.keys(results.rails)) {
  const same = results.rails[name] === results.ours[name]
  console.log(`${same ? " " : "≠"} ${name}\n    rails: ${results.rails[name]}\n    ours:  ${results.ours[name]}`)
}
