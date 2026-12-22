import type { MetadataRoute } from "next";
import { pathFor, sections } from "@/lib/copy";
import { origin } from "@/lib/site";

export const dynamic = "force-static";

export default function sitemap(): MetadataRoute.Sitemap {
  return [undefined, ...sections].flatMap((section) =>
    (["en", "vi"] as const).map((lang) => ({
      url: new URL(pathFor(lang, section), origin).href,
      alternates: { languages: {
        en: new URL(pathFor("en", section), origin).href,
        vi: new URL(pathFor("vi", section), origin).href,
      } },
    })),
  );
}
