/** Set when the App Store listing is live; until then CTAs show "Coming soon". */
export const APP_STORE_URL = "";

export type Billing = "monthly" | "yearly";

export const plans = {
  free: {
    name: "Free",
    blurb: "Everything you need to stop missing bills.",
    price: { monthly: "0 ₫", yearly: "0 ₫" },
    note: { monthly: "Free forever", yearly: "Free forever" },
    features: [
      "Unlimited items, stored on your iPhone",
      "Scan, photos, files, paste and voice",
      "Reminders before anything is due",
      "Instant search, tags and filters",
      "50 AI reads a day",
    ],
  },
  plus: {
    name: "Plus",
    blurb: "For people who save a lot, every day.",
    price: { monthly: "49,000 ₫", yearly: "399,000 ₫" },
    note: { monthly: "per month", yearly: "per year · about 33,000 ₫ a month" },
    features: [
      "Everything in Free",
      "Unlimited AI reads",
      "Ask Palmy about all your things",
      "Meeting notes when they launch",
    ],
  },
} as const;
