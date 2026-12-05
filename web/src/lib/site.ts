/** Set when the App Store listing is live; until then CTAs show "Coming soon". */
export const APP_STORE_URL = "";

export type Billing = "monthly" | "yearly";

export const plans = {
  free: {
    name: "Free",
    blurb: "Try every feature, with limits.",
    price: { monthly: "0 ₫", yearly: "0 ₫" },
    note: { monthly: "No payment needed", yearly: "No payment needed" },
    features: [
      "Every feature, including Ask Palmy and Notetaker",
      "50 AI reads a day",
      "Notetaker: 200 words a week",
      "Your things are kept for 7 days",
      "Search by meaning in 60+ languages",
    ],
  },
  plus: {
    name: "Plus",
    blurb: "Palmy remembers everything, for good.",
    price: { monthly: "49,000 ₫", yearly: "399,000 ₫" },
    note: { monthly: "per month", yearly: "per year · about 33,000 ₫ a month" },
    features: [
      "Unlimited AI reads and questions",
      "Everything kept, forever",
      "Unlimited Notetaker for every meeting",
      "Long-term stats across all your meetings",
      "Reminders for every due date and to-do",
    ],
  },
} as const;
