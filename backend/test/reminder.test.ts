import { describe, it, expect } from "vitest";
import { isReminder } from "../src/schema";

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
