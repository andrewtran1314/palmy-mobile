import { mkdir } from "node:fs/promises";
import { fileURLToPath } from "node:url";
import sharp from "sharp";

const repo = new URL("../../", import.meta.url);
const out = new URL("../public/palmy/", import.meta.url);
await mkdir(out, { recursive: true });

const assets = new URL("Palmy/Assets.xcassets/", repo);
await sharp(fileURLToPath(new URL("mascot-launch.imageset/mascot-launch@3x.png", assets)))
  .trim().resize({ width: 144 }).webp().toFile(fileURLToPath(new URL("mascot.webp", out)));
await sharp(fileURLToPath(new URL("AppIcon.appiconset/icon-light.png", assets)))
  .resize(64, 64).png().toFile(fileURLToPath(new URL("icon.png", out)));
