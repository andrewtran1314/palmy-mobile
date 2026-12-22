import type { Metadata } from "next";
import { legalContent } from "../../backend/src/legal";
import { copy, pathFor, type Language, type Section } from "./copy";

export const origin = process.env.PALMY_SITE_URL || "https://palmy.app";

function appStoreUrl() {
  try {
    const url = new URL(process.env.PALMY_APP_STORE_URL ?? "");
    return url.origin === "https://apps.apple.com" && /\/id\d+\/?$/.test(url.pathname)
      ? url.href : undefined;
  } catch {
    return undefined;
  }
}

export const appStore = appStoreUrl();
const contact = process.env.PALMY_SUPPORT_EMAIL?.trim();
export const supportEmail = contact && /^[a-z0-9._+-]+@[a-z0-9.-]+\.[a-z]{2,}$/i.test(contact)
  ? contact
  : undefined;

export function metadataFor(language: Language, section?: Section): Metadata {
  const t = copy[language];
  const title = section === "privacy" || section === "terms"
    ? legalContent(section, language).title
    : section === "support" ? t.support : t.title;
  const canonical = pathFor(language, section);
  const description = section === "support" ? t.supportBody : section ? undefined : t.metaDescription;
  return {
    metadataBase: new URL(origin),
    title: `Palmy — ${title}`,
    description,
    icons: { icon: "/palmy/icon.png", apple: "/palmy/icon.png" },
    alternates: {
      canonical,
      languages: { en: pathFor("en", section), vi: pathFor("vi", section), "x-default": pathFor("en", section) },
    },
    openGraph: {
      type: "website", title: `Palmy — ${title}`, description, url: canonical,
      siteName: "Palmy", locale: language === "vi" ? "vi_VN" : "en_US",
      alternateLocale: language === "vi" ? "en_US" : "vi_VN",
    },
  };
}
