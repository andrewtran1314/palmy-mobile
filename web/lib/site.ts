import type { Metadata } from "next";
import { legalContent } from "../../backend/src/legal";
import { copy, pathFor, type Language, type Section } from "./copy";

export const origin = process.env.PALMY_SITE_URL || "https://palmyapp.com";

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
      images: [{ url: "/palmy/og.png", width: 1200, height: 630,
        alt: `Palmy — ${title}` }],
    },
    twitter: {
      card: "summary_large_image", title: `Palmy — ${title}`, description,
      images: ["/palmy/og.png"],
    },
  };
}

/// JSON-LD for the home page — the real product, marked up once.
export function jsonLd(language: Language) {
  const t = copy[language];
  return [
    {
      "@context": "https://schema.org", "@type": "SoftwareApplication",
      name: "Palmy", operatingSystem: "iOS",
      applicationCategory: "ProductivityApplication",
      description: t.metaDescription, url: pathFor(language),
      inLanguage: language === "vi" ? "vi" : "en",
      offers: { "@type": "Offer", price: "0", priceCurrency: "USD" },
      ...(appStore ? { downloadUrl: appStore } : {}),
    },
    {
      "@context": "https://schema.org", "@type": "Organization",
      name: "Palmy", url: origin,
      logo: new URL("/palmy/icon.png", origin).href,
      ...(supportEmail ? { email: supportEmail } : {}),
    },
    {
      "@context": "https://schema.org", "@type": "FAQPage",
      mainEntity: t.faqItems.map(([question, answer]) => ({
        "@type": "Question", name: question,
        acceptedAnswer: { "@type": "Answer", text: answer },
      })),
    },
  ];
}
