import Image from "next/image";
import localFont from "next/font/local";
import { ArrowRight, Smartphone } from "lucide-react";
import type { ReactNode } from "react";
import { copy, pathFor, type Language, type Section } from "@/lib/copy";
import { appStore } from "@/lib/site";
import { languageParam } from "@/lib/visitor";
import { VisitorPreference } from "./visitor-preference";
import "@/app/globals.css";

const display = localFont({
  src: "../../Palmy/Fonts/BeVietnamPro-Bold.ttf",
  display: "swap",
  weight: "700",
  variable: "--font-brand",
});

export function RootDocument({ language, children }: { language: Language; children: ReactNode }) {
  return <html lang={language} className={display.variable}><body>{children}</body></html>;
}

export function DownloadLink({ language, fallback }: { language: Language; fallback: string }) {
  const t = copy[language];
  return <a className="primary-button" href={appStore ?? fallback}>
    {appStore ? <Smartphone size={18} aria-hidden="true" /> : null}
    {appStore ? t.install : t.explore}
    {!appStore && <ArrowRight size={17} aria-hidden="true" />}
  </a>;
}

function Wordmark({ language }: { language: Language }) {
  return <a className="wordmark" href={pathFor(language)}>
    <Image src="/palmy/mascot.webp" alt="" width={29} height={32} /> Palmy
  </a>;
}

export function Shell({ language, section, children }: {
  language: Language; section?: Section; children: ReactNode;
}) {
  const t = copy[language];
  const home = pathFor(language);

  return <>
    <VisitorPreference language={language} />
    <a className="skip-link" href="#main">{t.skip}</a>
    <header className="site-header">
      <nav className="wrap header-grid" aria-label={t.navigation}>
        <Wordmark language={language} />
        <ul className="nav-links">
          <li><a href={`${home}#features`}>{t.features}</a></li>
          <li><a href={`${home}#plans`}>{t.plans}</a></li>
          <li><a aria-current={section === "support" ? "page" : undefined} href={pathFor(language, "support")}>{t.support}</a></li>
        </ul>
        <div className="language-links" role="group" aria-label={language === "en" ? "Language" : "Ngôn ngữ"}>
          <a href={`${pathFor("en", section)}?${languageParam}=en`} hrefLang="en" lang="en" aria-current={language === "en" ? "true" : undefined} aria-label="EN — English">EN</a>
          <a href={`${pathFor("vi", section)}?${languageParam}=vi`} hrefLang="vi" lang="vi" aria-current={language === "vi" ? "true" : undefined} aria-label="VI — Tiếng Việt">VI</a>
        </div>
      </nav>
    </header>
    <main id="main" tabIndex={-1}>{children}</main>
    <footer className="site-footer">
      <div className="wrap footer-grid">
        <div>
          <Wordmark language={language} />
          <p>{t.compatibility}</p>
        </div>
        <nav aria-label={language === "en" ? "Help and policies" : "Hỗ trợ và chính sách"}>
          <a href={pathFor(language, "support")}>{t.support}</a>
          <a href={pathFor(language, "privacy")}>{t.privacy}</a>
          <a href={pathFor(language, "terms")}>{t.terms}</a>
        </nav>
      </div>
    </footer>
  </>;
}
