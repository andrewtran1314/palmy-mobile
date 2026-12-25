import { readFileSync } from "node:fs";
import { resolve } from "node:path";
import type { Language } from "./copy";

type Subscription = { id: string; displayPrice: string };

export type ReferencePrice = {
  free: string;
  monthly: string;
  yearly: string;
  yearlyMonthly?: string;
  savings: number;
};

export function referencePrices(language: Language) {
  const store = JSON.parse(readFileSync(resolve("..", "Palmy", "Palmy.storekit"), "utf8")) as {
    settings: { _storefront: string };
    subscriptionGroups: { subscriptions: Subscription[] }[];
  };
  const subscriptions = store.subscriptionGroups.flatMap((group) => group.subscriptions);
  const cents = (period: "monthly" | "yearly") => {
    const price = subscriptions.find(({ id }) => id === `palmy.pro.${period}`)?.displayPrice;
    if (!price || !/^\d+\.\d{2}$/.test(price)) throw new Error(`Missing reference StoreKit price: ${period}`);
    return Number(price.replace(".", ""));
  };
  if (store.settings._storefront !== "USA") throw new Error("Expected U.S. StoreKit reference prices");
  const monthly = cents("monthly");
  const yearly = cents("yearly");
  const format = new Intl.NumberFormat(language === "vi" ? "vi-VN" : "en-US", {
    style: "currency", currency: "USD", currencyDisplay: language === "vi" ? "code" : "symbol",
  });
  const usd = (cents: number) => format.format(cents / 100);
  const vnd = (amount: number) => `${new Intl.NumberFormat(language === "vi" ? "vi-VN" : "en-US").format(amount)} ₫`;
  const vndMonthly = 59_000;
  const vndYearly = 499_000;
  const savings = (perMonth: number, perYear: number) => Math.max(0, Math.round((1 - perYear / (perMonth * 12)) * 100));
  const prices: Record<"US" | "VN", ReferencePrice> = {
    US: { free: language === "vi" ? "0 USD" : "$0", monthly: usd(monthly), yearly: usd(yearly), savings: savings(monthly, yearly) },
    VN: { free: vnd(0), monthly: vnd(vndMonthly), yearly: vnd(vndYearly), yearlyMonthly: vnd(Math.round(vndYearly / 12)), savings: savings(vndMonthly, vndYearly) },
  };
  return prices;
}
