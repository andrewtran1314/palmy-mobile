"use client";

import { useState } from "react";
import { plans, type Billing } from "@/lib/site";
import { Icon } from "./Icon";

const options: { value: Billing; label: string }[] = [
  { value: "monthly", label: "Monthly" },
  { value: "yearly", label: "Yearly" },
];

export function Pricing() {
  const [billing, setBilling] = useState<Billing>("yearly");

  return (
    <div>
      <fieldset className="inline-flex rounded-sheet border border-border bg-surface p-1">
        <legend className="sr-only">Billing period</legend>
        {options.map((o) => (
          <label
            key={o.value}
            className="relative cursor-pointer rounded-[14px] px-4 py-2 text-sm font-medium text-fg-muted transition-colors duration-150 has-[:checked]:bg-accent-soft has-[:checked]:text-fg has-[:focus-visible]:outline-2 has-[:focus-visible]:outline-fg hover:text-fg"
          >
            <input
              type="radio"
              name="billing"
              value={o.value}
              checked={billing === o.value}
              onChange={() => setBilling(o.value)}
              className="sr-only"
            />
            {o.label}
            {o.value === "yearly" && <span className="ml-1.5 text-fg-muted">· save 32%</span>}
          </label>
        ))}
      </fieldset>

      <div className="mt-8 grid gap-4 md:grid-cols-[1fr_1.15fr] md:items-stretch">
        <article className="flex flex-col rounded-sheet border border-border bg-surface p-6 md:p-8">
          <h3 className="text-xl font-semibold">{plans.free.name}</h3>
          <p className="mt-1 text-fg-muted">{plans.free.blurb}</p>
          <p className="mt-6 font-display text-[2.5rem] leading-none font-bold tabular-nums tracking-tight">
            {plans.free.price[billing]}
          </p>
          <p className="mt-2 text-sm text-fg-muted">{plans.free.note[billing]}</p>
          <FeatureList items={plans.free.features} />
        </article>

        <article className="relative flex flex-col overflow-hidden rounded-sheet border border-border bg-surface-raised p-6 shadow-float md:p-8">
          <div className="flex items-center gap-3">
            <h3 className="text-xl font-semibold">{plans.plus.name}</h3>
            <span className="rounded-control bg-accent-soft px-2 py-0.5 text-xs font-semibold">For heavy savers</span>
          </div>
          <p className="mt-1 text-fg-muted">{plans.plus.blurb}</p>
          <p className="mt-6 font-display text-[2.5rem] leading-none font-bold tabular-nums tracking-tight">
            {plans.plus.price[billing]}
          </p>
          <p className="mt-2 text-sm text-fg-muted">{plans.plus.note[billing]}</p>
          <FeatureList items={plans.plus.features} />
          <p className="mt-auto pt-8 text-sm text-fg-muted">Upgrade any time inside the app. Cancel from your Apple ID settings.</p>
        </article>
      </div>
    </div>
  );
}

function FeatureList({ items }: { items: readonly string[] }) {
  return (
    <ul className="mt-6 space-y-3 border-t border-border pt-6">
      {items.map((f) => (
        <li key={f} className="flex gap-3">
          <Icon name="check-read" size={20} className="mt-0.5 shrink-0 text-fg-muted" />
          <span>{f}</span>
        </li>
      ))}
    </ul>
  );
}
