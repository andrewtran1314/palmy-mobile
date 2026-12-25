import { countryCode, countryCookie, languageCode, languageCookie, languageParam, readCookie, visitorCookie } from "../lib/visitor.ts";

type Context = { request: Request & { cf?: { country?: string } }; next: () => Promise<Response> };

/// Shareable clean paths for landing sections — `palmyapp.com/features`
/// reads better than `palmyapp.com/#features` when pasted elsewhere.
const sectionRedirects: Record<string, string> = {
  "/features": "/#features",
  "/plans": "/#plans",
  "/vi/features": "/vi/#features",
  "/vi/plans": "/vi/#plans",
};

export async function onRequest({ request, next }: Context) {
  if (request.method !== "GET" && request.method !== "HEAD") return next();
  const url = new URL(request.url);
  const section = sectionRedirects[url.pathname.replace(/\/+$/, "")];
  if (section) return Response.redirect(url.origin + section, 301);
  const home = url.pathname === "/";
  const routeLanguage = /^\/vi(?:\/|$)/.test(url.pathname) ? "vi" : "en";
  const cookies = request.headers.get("Cookie") ?? "";
  const country = countryCode(request.cf?.country);
  const requested = languageCode(url.searchParams.get(languageParam));
  const choice = requested === routeLanguage ? requested : undefined;
  const preference = choice ?? languageCode(readCookie(cookies, languageCookie));

  let response: Response;
  if (choice || (home && (preference === "vi" || (!preference && country === "VN")))) {
    if (!choice) url.pathname = "/vi/";
    url.searchParams.delete(languageParam);
    response = new Response(null, { status: 302, headers: { Location: url.href } });
  } else {
    response = await next();
  }

  const updatedCountry = country !== readCookie(cookies, countryCookie) ? country : undefined;
  if (!home && !choice && !updatedCountry) return response;

  const headers = new Headers(response.headers);
  if (choice) headers.append("Set-Cookie", visitorCookie(languageCookie, choice, url.protocol === "https:"));
  if (updatedCountry) headers.append("Set-Cookie", visitorCookie(countryCookie, updatedCountry, url.protocol === "https:"));
  headers.append("Vary", "CF-IPCountry, Cookie");
  headers.set("Cache-Control", "private, no-store");
  return new Response(response.body, { status: response.status, statusText: response.statusText, headers });
}
