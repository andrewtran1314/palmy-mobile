"use client";

import { useEffect } from "react";
import type { Language } from "@/lib/copy";
import { isVietnam, languageCode, languageCookie, languageParam, readCookie, visitorCookie } from "@/lib/visitor";

export function VisitorPreference({ language }: { language: Language }) {
  useEffect(() => {
    const url = new URL(window.location.href);
    const choice = languageCode(url.searchParams.get(languageParam));
    if (choice === language) {
      document.cookie = visitorCookie(languageCookie, choice, url.protocol === "https:");
      url.searchParams.delete(languageParam);
      window.history.replaceState(window.history.state, "", url);
      return;
    }
    if (url.pathname !== "/") return;
    const preference = languageCode(readCookie(document.cookie, languageCookie));
    const vietnam = isVietnam(document.cookie, Intl.DateTimeFormat().resolvedOptions().timeZone);
    if (preference === "vi" || (!preference && vietnam)) {
      url.pathname = "/vi/";
      window.location.replace(url);
    }
  }, [language]);
  return null;
}
