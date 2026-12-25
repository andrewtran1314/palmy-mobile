"use client";

import { useSyncExternalStore } from "react";
import { copy, type Language } from "@/lib/copy";
import type { ReferencePrice } from "@/lib/pricing";
import { isVietnam } from "@/lib/visitor";

function subscribe(onChange: () => void) {
  window.addEventListener("pageshow", onChange);
  return () => window.removeEventListener("pageshow", onChange);
}

const browserMarket = () => isVietnam(document.cookie, Intl.DateTimeFormat().resolvedOptions().timeZone) ? "VN" as const : "US" as const;
const staticMarket = () => "US" as const;

export function PlanPricing({ language, prices }: {
  language: Language; prices: Record<"US" | "VN", ReferencePrice>;
}) {
  const t = copy[language];
  const market = useSyncExternalStore(subscribe, browserMarket, staticMarket);
  const price = prices[market];

  return <>
    <div className="plan-grid" data-market={market}>
      {(["free", "pro"] as const).map((plan) => {
        const pro = plan === "pro";
        return <article key={plan} className={`plan-card plan-${plan}`} aria-labelledby={`plan-${plan}-title`}>
          <header className="plan-heading">
            <h3 id={`plan-${plan}-title`}>{t[plan]}</h3>
            <p>{pro ? t.proPitch : t.freePitch}</p>
          </header>
          {pro ? <div className="plan-rates">
            <div className="plan-rate">
              <span className="plan-rate-name">{t.monthlyPlan}</span>
              <strong data-price="monthly">{price.monthly}</strong>
              <span>{t.monthly}</span>
            </div>
            <div className="plan-rate plan-rate-yearly">
              <span className="plan-rate-name">{t.yearlyPlan}</span>
              {price.yearlyMonthly ? <>
                <strong data-price="yearly-monthly">{price.yearlyMonthly}</strong>
                <span>{t.monthly}</span>
                <span className="annual-total" data-price="yearly">{t.billedYearly(price.yearly)}</span>
              </> : <>
                <strong data-price="yearly">{price.yearly}</strong>
                <span>{t.yearly}</span>
              </>}
              {price.savings > 0 && <small className="plan-rate-save">{t.annualSavings(price.savings)}</small>}
            </div>
          </div> : <div className="plan-rates">
            <div className="plan-rate">
              <strong data-price="free">{price.free}</strong>
              <span>{t.freePeriod}</span>
            </div>
          </div>}
          <dl className="plan-details">
            {t.planRows.map(([label, free, paid]) =>
              <div key={label}><dt>{label}</dt><dd>{pro ? paid : free}</dd></div>)}
          </dl>
        </article>;
      })}
    </div>
    <div className="price-note">
      <p>{t.priceNote[market]} {t.billingNote}</p>
      <p>{t.planNote}</p>
    </div>
  </>;
}
