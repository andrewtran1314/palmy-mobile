// Generates public/palmy/og.png — 1200×630 share card.
// Run: node scripts/og.mjs
import { readFileSync, writeFileSync } from "node:fs";
import sharp from "sharp";

const icon = readFileSync("public/palmy/icon.png").toString("base64");

const svg = `<svg width="1200" height="630" xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink">
  <rect width="1200" height="630" fill="#faf9f7"/>
  <rect x="60" y="60" width="1080" height="510" rx="28" fill="#ffffff" stroke="#ded9cf" stroke-width="2"/>
  <image xlink:href="data:image/png;base64,${icon}" x="110" y="105" width="72" height="72"/>
  <text x="196" y="154" font-family="-apple-system, 'Segoe UI', Arial, sans-serif" font-size="40" font-weight="700" fill="#1a1814">Palmy</text>
  <text x="110" y="300" font-family="-apple-system, 'Segoe UI', Arial, sans-serif" font-size="78" font-weight="800" fill="#1a1814" letter-spacing="-2">Less to remember.</text>
  <text x="110" y="368" font-family="-apple-system, 'Segoe UI', Arial, sans-serif" font-size="30" fill="#6b6660">Notes, bills, meetings &amp; reminders —</text>
  <text x="110" y="410" font-family="-apple-system, 'Segoe UI', Arial, sans-serif" font-size="30" fill="#6b6660">saved once, found anytime.</text>
  <rect x="110" y="460" width="270" height="58" rx="29" fill="#1a1814"/>
  <text x="245" y="497" font-family="-apple-system, 'Segoe UI', Arial, sans-serif" font-size="24" font-weight="600" fill="#faf9f7" text-anchor="middle">Download on iPhone</text>
  <circle cx="905" cy="295" r="185" fill="#f2a900" opacity="0.14"/>
  <text x="905" y="465" font-family="-apple-system, 'Segoe UI', Arial, sans-serif" font-size="26" font-weight="600" fill="#f2a900" text-anchor="middle">palmyapp.com</text>
</svg>`;

const mascotPng = await sharp("public/palmy/mascot.webp")
  .resize(215, 249, { fit: "contain" }).png().toBuffer();

await sharp(Buffer.from(svg))
  .composite([{ input: mascotPng, left: 798, top: 135 }])
  .png().toFile("public/palmy/og.png");
console.log("public/palmy/og.png written");
