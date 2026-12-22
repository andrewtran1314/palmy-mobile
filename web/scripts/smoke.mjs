import assert from "node:assert/strict";
import { createServer } from "node:http";
import { readFile, mkdir } from "node:fs/promises";
import { extname, resolve, sep, join } from "node:path";
import { chromium, expect } from "@playwright/test";
import { onRequest } from "../functions/_middleware.ts";

const output = resolve("out");
const functionRoutes = JSON.parse(await readFile(join(output, "_routes.json"), "utf8"));
const mime = {
  ".html": "text/html; charset=utf-8", ".js": "text/javascript",
  ".css": "text/css", ".webp": "image/webp", ".png": "image/png",
  ".ttf": "font/ttf", ".woff2": "font/woff2", ".txt": "text/plain; charset=utf-8",
  ".xml": "application/xml; charset=utf-8",
};
const server = createServer(async (req, res) => {
  const url = new URL(req.url ?? "/", `http://${req.headers.host}`);
  const path = url.pathname;
  const route = resolve(output, `.${decodeURIComponent(path)}`);
  const target = extname(route) ? route : join(route, "index.html");
  const next = async () => {
    if (!target.startsWith(output + sep)) return new Response(null, { status: 404 });
    try {
      const data = await readFile(target);
      if (!extname(route) && !path.endsWith("/")) return Response.redirect(new URL(`${path}/${url.search}`, url), 308);
      return new Response(req.method === "HEAD" ? null : data, { headers: { "content-type": mime[extname(target)] ?? "application/octet-stream" } });
    } catch {
      return new Response(null, { status: 404 });
    }
  };
  // Inject country metadata only in the local test server, never from a production request header.
  const country = req.headers["x-palmy-test-country"];
  const response = country && functionRoutes.include.includes(path)
    ? await onRequest({ request: Object.assign(new Request(url, { method: req.method, headers: req.headers }), { cf: { country } }), next })
    : await next();
  const { headers } = response;
  for (const [name, value] of headers) if (name !== "set-cookie") res.setHeader(name, value);
  if (headers.has("set-cookie")) res.setHeader("Set-Cookie", headers.getSetCookie());
  res.writeHead(response.status).end(Buffer.from(await response.arrayBuffer()));
});

const screens = process.env.PALMY_SCREENSHOT_DIR;
if (screens) await mkdir(screens, { recursive: true });
await new Promise((done) => server.listen(0, "127.0.0.1", done));
const origin = `http://127.0.0.1:${server.address().port}`;
let browser;
let passes = 0;
const errors = [];
const modes = [
  { width: 375, height: 812, colorScheme: "light" },
  { width: 375, height: 812, colorScheme: "dark" },
  { width: 768, height: 1024, colorScheme: "light" },
  { width: 1280, height: 900, colorScheme: "light" },
  { width: 1920, height: 1080, colorScheme: "dark" },
];

function recordErrors(page) {
  page.on("pageerror", (error) => errors.push(error.message));
  page.on("console", (message) => {
    if (message.type() === "error") errors.push(`${page.url()}: ${message.text()}`);
  });
  page.on("response", (response) => {
    if (response.status() >= 400) errors.push(`${response.status()}: ${response.url()}`);
  });
  page.on("requestfailed", (request) => {
    if (request.url().startsWith(origin)) errors.push(`Request failed: ${request.url()}`);
  });
}

const demoLabels = {
  en: {
    edits: "Edits", clean: "Clean note", filler: "Filler removed", correction: "Correction applied",
    formats: ["Daily standup", "To-do list", "Email recap", "Custom"],
    sections: ["Outcomes", "Progress", "Blockers", "Action items"],
    special: "Example instructions: Put risks first, then list owners.",
    questions: ["How much was the electricity bill?", "Where was the beach photo taken?", "What’s blocking the demo?"],
    answers: [/\$68\.40/, /Cannon Beach/, /staging login/],
  },
  vi: {
    edits: "Chỉnh sửa", clean: "Ghi chú", filler: "Bỏ từ đệm", correction: "Giữ ý đã sửa",
    formats: ["Họp hằng ngày", "Việc cần làm", "Tóm tắt qua email", "Tùy chỉnh"],
    sections: ["Kết quả", "Tiến độ", "Vướng mắc", "Việc cần làm"],
    special: "Yêu cầu mẫu: Nêu rủi ro trước, rồi liệt kê người phụ trách.",
    questions: ["Hóa đơn tiền điện bao nhiêu?", "Ảnh bãi biển chụp ở đâu?", "Buổi demo đang vướng gì?"],
    answers: [/486\.000 ₫/, /bãi biển Mỹ Khê/, /môi trường thử nghiệm/],
  },
};

async function checkDemos(page, language, width, colorScheme) {
  const t = demoLabels[language];
  const capture = page.locator('[data-demo="capture"]');
  const meeting = page.locator('[data-demo="meeting"]');
  const ask = page.locator('[data-demo="ask"]');
  await expect(page.locator("[data-scroll-active]")).toHaveCount(0);
  await expect(capture).toHaveCSS("transform", "none");
  await expect(page.locator(".phone-frame")).toHaveCSS("transform", "none");
  const shot = async (target, name) => {
    if (screens) await target.screenshot({
      path: join(screens, `web-demo-${name}-${language}-${width}-${colorScheme}.png`),
      style: ".site-header, .skip-link { visibility: hidden !important; }",
    });
  };
  const edits = capture.getByRole("button", { name: t.edits, exact: true });
  await expect(capture.locator(".speech-toggle")).toBeHidden();
  await edits.focus();
  await page.keyboard.press("Enter");
  await expect(edits).toHaveAttribute("aria-pressed", "true");
  await expect(capture.getByText(t.filler)).toBeVisible();
  await expect(capture.getByText(t.correction)).toBeVisible();
  await shot(capture, "speech-edits");
  await capture.getByRole("button", { name: t.clean, exact: true }).click();
  await expect(capture.locator(".speech-clean")).toBeVisible();
  await expect(capture.locator(".speech-clean")).not.toContainText(/Um,|Thursday|ừm|thứ Năm/);

  const meetingHeight = (await meeting.boundingBox()).height;
  for (const section of t.sections) await expect(meeting.getByRole("heading", { name: section, exact: true })).toBeVisible();
  await shot(meeting, "standup");
  for (const label of t.formats.slice(1)) {
    const format = meeting.getByRole("button", { name: label, exact: true });
    await format.click();
    await expect(format).toHaveAttribute("aria-pressed", "true");
    assert.equal(await meeting.locator('.meeting-sheet[data-selected="true"] .demo-word').first().evaluate((el) => getComputedStyle(el).animationName), "none");
  }
  await expect(meeting.getByText(t.special)).toBeVisible();
  assert.equal((await meeting.boundingBox()).height, meetingHeight, "Summary format switching should not move the surrounding content");

  for (const [i, label] of t.questions.entries()) {
    await ask.getByRole("button", { name: label, exact: true }).click();
    await expect(ask.locator('.ask-sheet[data-selected="true"]')).toHaveText(t.answers[i]);
    const source = ask.locator("summary");
    await source.focus();
    await page.keyboard.press("Enter");
    await expect(ask.locator("blockquote")).toBeVisible();
    assert.equal(await ask.locator(".demo-citation").textContent(), [
      language === "en" ? "p. 1" : "Trang 1", language === "en" ? "Location" : "Vị trí", "[02:14]",
    ][i]);
    if (i === 0) await shot(ask, "ask");
  }

  const contrast = await page.evaluate(() => {
    const palette = getComputedStyle(document.documentElement);
    const color = (token) => {
      const raw = palette.getPropertyValue(token).trim().slice(1);
      const hex = raw.length === 3 ? [...raw].map((c) => c.repeat(2)).join("") : raw;
      return [0, 2, 4].map((start) => parseInt(hex.slice(start, start + 2), 16) / 255)
        .map((v) => v <= .04045 ? v / 12.92 : ((v + .055) / 1.055) ** 2.4)
        .reduce((total, v, i) => total + v * [.2126, .7152, .0722][i], 0);
    };
    return [["--fg", "--accent-soft"], ["--fg-muted", "--surface-inset"], ["--fg-muted", "--surface"]].map(([a, b]) => {
      const [light, dark] = [color(a), color(b)].sort((x, y) => y - x);
      return (light + .05) / (dark + .05);
    });
  });
  assert(contrast.every((ratio) => ratio >= 4.5), `Demo text fails AA contrast: ${contrast.join(", ")}`);
}

async function checkMotion(page, language, width) {
  const place = (scene, fraction) => scene.evaluate((node, f) => {
    window.scrollBy(0, node.getBoundingClientRect().top - window.innerHeight * f);
    return new Promise((done) => requestAnimationFrame(() => requestAnimationFrame(done)));
  }, fraction);
  const transformed = (element) => element.evaluate((node) => getComputedStyle(node).transform);
  await page.evaluate(async () => {
    const images = [...document.images];
    for (const image of images) image.loading = "eager";
    await Promise.all([...images.map((image) => image.decode()), document.fonts.ready]);
  });
  await checkStreamScene("meeting", [1, 2, 0, 1, 3], '[data-format="custom"]');

  const hero = page.locator(".hero-desk");
  await place(hero, .62);
  await expect(hero).toHaveAttribute("data-scroll-active", "");
  const phone = hero.locator(".phone-frame");
  const phoneBefore = await transformed(phone);
  await page.mouse.wheel(0, 140);
  await expect.poll(() => transformed(phone)).not.toBe(phoneBefore);

  for (const [id, child] of [["bills", ".file-examples"], ["reminders", ".reminder-example li:last-child"]]) {
    const anchor = page.locator(`#${id}`);
    const layer = anchor.locator(child);
    await place(anchor, .81);
    await expect(anchor).toHaveAttribute("data-scroll-active", "");
    await expect.poll(() => anchor.evaluate((node) => Number(node.style.getPropertyValue("--p")))).toBeLessThan(.5);
    const before = await transformed(layer);
    const position = () => anchor.evaluate((el) => el.getBoundingClientRect().top + window.scrollY);
    const anchorY = await position();
    await place(anchor, .28);
    await expect.poll(() => transformed(layer)).not.toBe(before);
    assert.equal(await position(), anchorY, `${id} motion must not move its layout anchor`);
  }

  const captureScene = page.locator('[data-scroll-scene="capture"]');
  const capture = page.locator('[data-demo="capture"]');
  const sheet = page.locator("#speech-example");
  const pause = capture.locator(".speech-toggle");
  await place(captureScene, .92);
  await expect(captureScene).toHaveAttribute("data-scroll-step", "0");
  await expect(sheet).toHaveAttribute("data-stage", "0");
  await page.mouse.wheel(0, 240);
  await expect(sheet).toHaveAttribute("data-stage", "1");
  const raw = sheet.locator(".speech-line").first();
  await expect.poll(() => transformed(raw)).not.toBe("none");
  await place(captureScene, .27);
  await expect(sheet).toHaveAttribute("data-stage", "2");
  await place(captureScene, .69);
  await expect(sheet).toHaveAttribute("data-stage", "1");
  if (screens) await page.screenshot({ path: join(screens, `web-scroll-speech-${language}-${width}.png`) });
  await pause.click();
  const stoppedStage = await sheet.getAttribute("data-stage");
  await place(captureScene, .27);
  await expect(captureScene).toHaveAttribute("data-scroll-step", "2");
  await expect(sheet).toHaveAttribute("data-stage", stoppedStage);
  await pause.click();
  await page.locator("#plans").scrollIntoViewIfNeeded();
  await expect(captureScene).not.toHaveAttribute("data-scroll-active", "");
  await page.waitForTimeout(3900);
  await expect(sheet).toHaveAttribute("data-stage", stoppedStage);
  await capture.scrollIntoViewIfNeeded();
  await expect(sheet).not.toHaveAttribute("data-stage", stoppedStage, { timeout: 5100 });
  await pause.click();

  await checkStreamScene("ask", [2, 1, 0, 2, 1], '[data-answer="photo"]');

  async function checkStreamScene(kind, ids, selector) {
    const scene = page.locator(`[data-scroll-scene="${kind}"]`);
    const panel = scene.locator(".feature-demo");
    const selected = panel.locator('.demo-sheet[data-selected="true"]');
    await expect(scene).not.toHaveAttribute("data-scroll-entered", "");
    await place(scene, .87);
    await expect(scene).toHaveAttribute("data-scroll-pending", "");
    await expect(selected).toHaveAttribute("data-reveal", "false");
    const before = await transformed(panel);
    await place(scene, .28);
    await expect(scene).toHaveAttribute("data-scroll-entered", "");
    await expect(selected).toHaveAttribute("data-reveal", "true");
    await expect.poll(() => transformed(panel)).not.toBe(before);
    const word = selected.locator(".demo-word").last();
    await expect(word).toHaveCSS("animation-name", "demo-ink");
    await expect(word).toHaveCSS("opacity", "1", { timeout: 4500 });
    if (screens) await page.screenshot({ path: join(screens, `web-scroll-${kind}-${language}-${width}.png`) });
    await page.locator("#plans").scrollIntoViewIfNeeded();
    await expect(scene).not.toHaveAttribute("data-scroll-active", "");
    await place(scene, .28);
    await expect(word).toHaveCSS("opacity", "1");
    await panel.locator(".demo-options").evaluate(async (group, sequence) => {
      for (const id of sequence) {
        group.querySelectorAll("button")[id].click();
        await new Promise((resolve) => setTimeout(resolve, 85));
      }
    }, ids);
    const result = panel.locator(selector);
    await expect(result).toHaveAttribute("aria-hidden", "false");
    const lastWord = result.locator(".demo-word").last();
    await expect(lastWord).toHaveCSS("animation-name", "demo-ink");
    await expect(lastWord).toHaveCSS("opacity", "1", { timeout: 4500 });
    assert.equal(await panel.locator('.demo-sheet[data-selected="true"]').count(), 1, language);
  }

  await page.emulateMedia({ reducedMotion: "reduce" });
  await expect(page.locator("[data-scroll-active]")).toHaveCount(0);
  await expect(page.locator('.demo-ask .demo-sheet[data-selected="true"] .demo-word').first()).toHaveCSS("animation-name", "none");
  await place(captureScene, .7);
  await expect(raw).toHaveCSS("transform", "none");
}

async function checkPrices(page, market, language) {
  await expect(page.locator(".plan-grid")).toHaveAttribute("data-market", market);
  if (market === "VN") {
    await expect(page.locator('[data-price="free"]')).toHaveText("0 ₫");
    await expect(page.locator('[data-price="monthly"]')).toHaveText(language === "en" ? "40,000 ₫" : "40.000 ₫");
    await expect(page.locator('[data-price="yearly-monthly"]')).toHaveText(language === "en" ? "30,000 ₫" : "30.000 ₫");
    await expect(page.locator('[data-price="yearly"]')).toHaveText(language === "en" ? "360,000 ₫ billed yearly" : "Thanh toán 360.000 ₫ mỗi năm");
    await expect(page.locator(".plan-pro small")).toContainText("25%");
    await expect(page.locator(".price-note")).toContainText(language === "en" ? "reference prices in VND" : "Giá App Store tham khảo tại Việt Nam");
  } else {
    await expect(page.locator('[data-price="free"]')).toHaveText(language === "en" ? "$0" : "0 USD");
    await expect(page.locator('[data-price="monthly"]')).toHaveText(language === "en" ? /^\$4\.99$/ : /^4,99\sUSD$/);
    await expect(page.locator('[data-price="yearly"]')).toHaveText(language === "en" ? /^\$39\.99$/ : /^39,99\sUSD$/);
    await expect(page.locator(".plan-pro small")).toContainText("33%");
    await expect(page.locator(".price-note")).toContainText(language === "en" ? "U.S. App Store reference prices" : "Giá App Store tham khảo tại Mỹ");
  }
}

async function checkMarkets() {
  const edgeCases = [
    ["VN", "", "/", 302, "/vi/"],
    ["US", "", "/", 200, null],
    ["GB", "", "/", 200, null],
    ["VN", "palmy_lang=en", "/", 200, null],
    ["US", "palmy_lang=vi", "/", 302, "/vi/"],
    ["VN", "palmy_lang=vi", "/?lang=en&ref=launch", 302, "/?ref=launch"],
    ["VN", "", "/vi/", 200, null],
    ["VN", "palmy_lang=en", "/vi/privacy/?lang=vi", 302, "/vi/privacy/"],
  ];
  for (const [country, cookie, path, status, location] of edgeCases) {
    const response = await fetch(`${origin}${path}`, {
      headers: { "X-Palmy-Test-Country": country, Cookie: cookie }, redirect: "manual",
    });
    assert.equal(response.status, status, `${country} ${path} with ${cookie}`);
    assert.equal(response.headers.get("location"), location && `${origin}${location}`);
    assert.match(response.headers.get("vary"), /CF-IPCountry, Cookie/i);
    assert.match(response.headers.get("cache-control"), /private, no-store/i);
    assert(response.headers.getSetCookie().some((value) => value.startsWith(`palmy_country=${country};`) && !value.includes("HttpOnly")));
    if (path.includes("lang=")) {
      const lang = new URL(`${origin}${path}`).searchParams.get("lang");
      assert(response.headers.getSetCookie().some((value) => value.startsWith(`palmy_lang=${lang};`)));
    }
  }

  const cases = [
    // Edge beats time zone, and switching language does not change market.
    { country: "VN", zone: "America/New_York", first: "vi", market: "VN", width: 375 },
    { country: "US", zone: "Asia/Ho_Chi_Minh", first: "en", market: "US", width: 1280 },
    { zone: "Asia/Saigon", first: "vi", market: "VN", width: 375 },
    { zone: "America/New_York", first: "en", market: "US", width: 1280 },
  ];
  for (const { country, zone, first, market, width } of cases) {
    const context = await browser.newContext({
      extraHTTPHeaders: country ? { "X-Palmy-Test-Country": country } : {},
      timezoneId: zone, viewport: { width, height: 850 }, colorScheme: width === 375 ? "dark" : "light",
    });
    try {
      const page = await context.newPage();
      recordErrors(page);
      await page.goto(`${origin}/`);
      await expect(page.locator("html")).toHaveAttribute("lang", first);
      await checkPrices(page, market, first);
      const marketShot = async (lang) => {
        if (screens && country) await page.locator("#plans").screenshot({
          path: join(screens, `web-market-${market}-${lang}.png`),
          style: ".site-header, .skip-link { visibility: hidden !important; }",
        });
      };
      await marketShot(first);
      const other = first === "en" ? "vi" : "en";
      await page.locator(`.language-links a[hreflang=${other}]`).click();
      await expect(page.locator("html")).toHaveAttribute("lang", other);
      const target = other === "vi" ? "/vi/" : "/";
      await expect(page).toHaveURL(`${origin}${target}`);
      assert((await context.cookies()).some(({ name, value }) => name === "palmy_lang" && value === other));
      await page.goto(`${origin}/`);
      await expect(page).toHaveURL(`${origin}${target}`);
      await checkPrices(page, market, other);
      await marketShot(other);
      assert(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth));
    } finally {
      await context.close();
    }
  }
}

try {
  browser = await chromium.launch({ channel: process.env.PALMY_BROWSER_CHANNEL });
  for (const { width, height, colorScheme } of modes) {
    const page = await browser.newPage({ viewport: { width, height }, colorScheme, reducedMotion: "reduce", timezoneId: "America/New_York" });
    recordErrors(page);
    for (const language of ["en", "vi"]) {
      const base = language === "en" ? "/" : "/vi/";
      const headings = language === "en"
        ? { home: "Less to remember.", privacy: "Privacy Policy", terms: "Terms of Use", support: "How can we help?" }
        : { home: "Nhẹ đầu hơn mỗi ngày.", privacy: "Chính sách quyền riêng tư", terms: "Điều khoản sử dụng", support: "Bạn cần giúp gì?" };
      const routes = colorScheme === "light" && (width === 375 || width === 1280) ? Object.keys(headings) : ["home"];
      for (const route of routes) {
        const path = `${base}${route === "home" ? "" : `${route}/`}`;
        assert.equal((await page.goto(`${origin}${path}`))?.status(), 200, path);
        assert.equal(await page.locator("html").getAttribute("lang"), language);
        assert.equal(await page.locator("h1").count(), 1);
        assert.equal(await page.locator("h1").textContent(), headings[route]);
        assert.equal(await page.locator("link[rel=alternate][hreflang=vi]").count(), 1);
        for (const link of await page.locator(".language-links a").all()) {
          assert((await link.getAttribute("aria-label")).startsWith(await link.textContent()));
        }
        await page.evaluate(async () => {
          for (const image of document.images) image.loading = "eager";
          await Promise.all([...document.images].map((image) => image.decode()));
          await document.fonts.ready;
        });
        assert(await page.evaluate(() => document.documentElement.scrollWidth <= innerWidth), `${path} overflows at ${width}px`);
        await page.keyboard.press("Tab");
        assert.equal(await page.evaluate(() => document.activeElement?.getAttribute("href")), "#main");
        await page.keyboard.press("Enter");
        assert.equal(await page.evaluate(() => document.activeElement?.id), "main");
        await page.evaluate(() => { document.activeElement?.blur(); window.scrollTo(0, 0); });
        if (screens) await page.screenshot({ path: join(screens, `web-${route}-${language}-${width}-${colorScheme}.png`), fullPage: true });
        if (route === "home") {
          const mainCopy = await page.locator("main").textContent();
          if (language === "en") {
            assert.doesNotMatch(mainCopy, /Vietnam(?:ese)?|[À-ỹ]|Tiếng Việt|Mỹ Khê|Linh|Minh|Đà Nẵng/i);
            assert.doesNotMatch(await page.locator('meta[name="description"]').getAttribute("content"), /Vietnam(?:ese)?/i);
          }
          await expect(page.locator(".hero .compatibility")).toHaveText(
            language === "en" ? "Free to start on iPhone" : "Bắt đầu miễn phí trên iPhone");
          assert.deepEqual(await page.locator("#features article[id]").evaluateAll((articles) => articles.map(({ id }) => id)),
            ["meetings", "bills", "reminders", "notes", "search"]);
          assert.deepEqual(await page.locator(".hero-index a").evaluateAll((links) => links.map(({ hash }) => hash)),
            ["#meetings", "#bills", "#notes", "#reminders", "#search"]);
          const photo = page.locator("#bills details").last();
          await photo.locator("summary").focus();
          await page.keyboard.press("Enter");
          await expect(photo.locator("dd")).toHaveText(language === "en" ? "Cannon Beach, Oregon" : "Bãi biển Mỹ Khê, Đà Nẵng");
          await checkDemos(page, language, width, colorScheme);
          for (const id of ["features", "plans", "offline-title"]) assert.equal(await page.locator(`#${id}`).count(), 1);
          assert.equal(await page.locator(".plan-card").count(), 2);
          const plans = await page.locator("#plans").innerText();
          await checkPrices(page, "US", language);
          assert.doesNotMatch(await page.locator(".plan-pro").innerText(), /1[.,]000|200[.,]000|20 (?:hr|giờ)|25 MB/);
          assert.match(await page.locator(".plan-pro").innerText(), language === "en" ? /Unlimited for everyday use/ : /Không giới hạn khi dùng thông thường/);
          assert.match(await page.locator(".price-note").innerText(), language === "en" ? /fair-use limits/ : /giới hạn sử dụng hợp lý/);
          assert.match(plans, language === "en" ? /50 uses\/week/ : /50 lượt\/tuần/);
          assert.match(await page.locator(".plan-free").innerText(), /10 MB/);
          if (screens) {
            await page.locator("#plans").screenshot({
              path: join(screens, `web-plans-${language}-${width}-${colorScheme}.png`),
              style: ".site-header, .skip-link { visibility: hidden !important; }",
            });
          }
          await page.locator(".hero .primary-button").evaluate((link) => {
            if (link.getAttribute("href") === "#features") link.click();
            else if (!link.href.startsWith("https://apps.apple.com/")) throw new Error("Invalid App Store URL");
          });
          if ((await page.locator(".hero .primary-button").getAttribute("href")) === "#features") {
            assert.equal(new URL(page.url()).hash, "#features");
          }
        }
        if (route === "privacy") {
          const policy = await page.locator(".legal-copy").innerText();
          assert.match(policy, language === "en" ? /third-party AI providers/ : /dịch vụ AI bên thứ ba/);
          assert.doesNotMatch(policy, /\b(?:DeepSeek|Alibaba|Qwen|Cloudflare|Gemini|Deepgram|Soniox|Whisper|RevenueCat)\b/i);
        }
        if (route === "support") {
          const first = page.locator("summary").first();
          await first.focus();
          await page.keyboard.press("Enter");
          assert(await first.locator("..").getAttribute("open") !== null, "Support disclosure should open with Enter");
        }
        const other = language === "en" ? "vi" : "en";
        await page.locator(`.language-links a[hreflang=${other}]`).click();
        assert.equal(await page.locator("html").getAttribute("lang"), other);
        assert.equal(new URL(page.url()).pathname, `${other === "en" ? "/" : "/vi/"}${route === "home" ? "" : `${route}/`}`);
        await expect.poll(() => page.evaluate(() => document.cookie)).toContain(`palmy_lang=${other}`);
        passes++;
      }
    }
    await page.close();
  }
  await Promise.all([["en", 1280], ["vi", 375]].map(async ([language, width]) => {
    const page = await browser.newPage({ viewport: { width, height: 850 }, colorScheme: width === 375 ? "dark" : "light", reducedMotion: "no-preference", timezoneId: "America/New_York" });
    recordErrors(page);
    await page.goto(`${origin}${language === "vi" ? "/vi/" : "/"}`);
    await checkMotion(page, language, width);
    await page.close();
  }));
  await checkMarkets();
  for (const file of ["sitemap.xml", "robots.txt"]) assert.equal((await fetch(`${origin}/${file}`)).status, 200);
  for (const route of ["privacy", "terms", "support"]) assert.equal((await fetch(`${origin}/${route}`)).status, 200);
  assert.deepEqual(errors, []);
  console.log(`${passes} viewport/locale/route checks, 2 live-motion checks, 8 edge cases, and 4 browser-market checks passed; zero browser console, page or asset errors.`);
} finally {
  await browser?.close();
  server.close();
}
