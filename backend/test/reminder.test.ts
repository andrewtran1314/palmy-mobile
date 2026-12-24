import { describe, it, expect } from "vitest";
import { isReminder, isSubscriptionParse } from "../src/schema";

describe("isReminder", () => {
  it("accepts a note-only draft (all schedule fields null)", () => {
    expect(isReminder({
      title: "Mua sữa cho mẹ",
      anchorFieldKey: null,
      offsetSeconds: null,
      fireAt: null,
    })).toBe(true);
  });

  it("accepts an anchored reminder", () => {
    expect(isReminder({
      title: "Check in",
      anchorFieldKey: "flightAt",
      offsetSeconds: -86400,
      fireAt: null,
    })).toBe(true);
  });

  it("accepts an absolute reminder", () => {
    expect(isReminder({
      title: "Pay internet",
      anchorFieldKey: null,
      offsetSeconds: null,
      fireAt: "2026-12-11T09:00:00+07:00",
    })).toBe(true);
  });

  it("still requires a title", () => {
    expect(isReminder({ anchorFieldKey: null, offsetSeconds: null, fireAt: null })).toBe(false);
    expect(isReminder({ title: 42, anchorFieldKey: null, offsetSeconds: null, fireAt: null })).toBe(false);
  });
});

describe("isSubscriptionParse", () => {
  it("accepts a full parsed subscription", () => {
    expect(isSubscriptionParse({
      name: "Netflix",
      amount: 260000,
      currency: "VND",
      cycle: "month",
      intervalCount: 1,
      nextRenewal: "2027-01-15",
      trialEndsAt: null,
    })).toBe(true);
  });

  it("accepts a bare name (amount and dates unknown)", () => {
    expect(isSubscriptionParse({
      name: "Gym",
      amount: null,
      currency: null,
      cycle: "month",
      intervalCount: null,
      nextRenewal: null,
      trialEndsAt: null,
    })).toBe(true);
  });

  it("rejects bad cycles and missing names", () => {
    expect(isSubscriptionParse({ name: "X", amount: null, currency: null, cycle: "daily", intervalCount: null, nextRenewal: null, trialEndsAt: null })).toBe(false);
    expect(isSubscriptionParse({ amount: 10, currency: "USD", cycle: "month", intervalCount: null, nextRenewal: null, trialEndsAt: null })).toBe(false);
    expect(isSubscriptionParse({ name: "X", amount: "10", currency: "USD", cycle: "month", intervalCount: null, nextRenewal: null, trialEndsAt: null })).toBe(false);
  });
});
