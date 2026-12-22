export const countryCookie = "palmy_country";
export const languageCookie = "palmy_lang";
export const languageParam = "lang";

export function readCookie(cookies: string, name: string) {
  const prefix = `${name}=`;
  return cookies.split(";").map((entry) => entry.trim()).find((entry) => entry.startsWith(prefix))?.slice(prefix.length);
}

export function countryCode(value?: string) {
  return value && /^[A-Z]{2}$/.test(value) && value !== "XX" ? value : undefined;
}

export function languageCode(value?: string | null) {
  return value === "en" || value === "vi" ? value : undefined;
}

export function visitorCookie(name: string, value: string, secure: boolean) {
  const age = name === countryCookie ? 86_400 : 31_536_000;
  return `${name}=${value}; Path=/; Max-Age=${age}; SameSite=Lax${secure ? "; Secure" : ""}`;
}

export function isVietnam(cookies: string, timeZone?: string) {
  const country = countryCode(readCookie(cookies, countryCookie));
  return country ? country === "VN" : timeZone === "Asia/Ho_Chi_Minh" || timeZone === "Asia/Saigon";
}
