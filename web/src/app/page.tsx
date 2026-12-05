import { Icon, type IconName } from "@/components/Icon";
import { Mascot } from "@/components/Mascot";
import { Phone } from "@/components/Phone";
import { Pricing } from "@/components/Pricing";
import { StoreButton } from "@/components/StoreButton";

const nav = [
  { href: "#how", label: "How it works" },
  { href: "#features", label: "Features" },
  { href: "#pricing", label: "Pricing" },
  { href: "#faq", label: "FAQ" },
];

const captures: { icon: IconName; label: string }[] = [
  { icon: "scanner-2", label: "Scan" },
  { icon: "gallery", label: "Photos" },
  { icon: "clipboard", label: "Paste" },
  { icon: "microphone", label: "Voice" },
];

const faqs = [
  {
    q: "Where are my things stored?",
    a: "On your iPhone. Palmy sends a document out only while it reads it, to pull out the amount, date and tags.",
  },
  {
    q: "What counts as an AI read?",
    a: "Each scan, photo, file or voice note Palmy reads for you. Search, tags you edit yourself and reminders never use AI reads.",
  },
  {
    q: "What happens after 50 reads on Free?",
    a: "Nothing is lost. New items wait in line and Palmy reads them the next day. Plus removes the daily limit.",
  },
  {
    q: "Does Palmy understand Vietnamese?",
    a: "Yes. The app is in English and Tiếng Việt, and Palmy reads documents in either language. Tags follow the language of the document.",
  },
  {
    q: "Is there an Android version?",
    a: "Not yet. Palmy is built for iPhone first.",
  },
];

export default function Home() {
  return (
    <>
      <a href="#main" className="sr-only focus:not-sr-only focus:fixed focus:top-3 focus:left-3 focus:z-50 focus:rounded-control focus:bg-surface focus:px-3 focus:py-2">
        Skip to content
      </a>

      <header className="sticky top-0 z-40 border-b border-border bg-bg/90 backdrop-saturate-150 supports-[backdrop-filter]:bg-bg/80">
        <div className="mx-auto flex h-16 max-w-6xl items-center justify-between px-5 md:px-8">
          <a href="#top" className="flex items-center gap-2 rounded-control" aria-label="Palmy home">
            <Mascot size={36} />
            <span className="font-display text-xl font-bold tracking-tight">Palmy</span>
          </a>
          <nav aria-label="Main" className="hidden md:block">
            <ul className="flex items-center gap-1">
              {nav.map((n) => (
                <li key={n.href}>
                  <a href={n.href} className="rounded-control px-3 py-2 text-[15px] text-fg-muted transition-colors duration-150 hover:text-fg">
                    {n.label}
                  </a>
                </li>
              ))}
            </ul>
          </nav>
          <a
            href="#pricing"
            className="inline-flex min-h-10 items-center rounded-control bg-accent px-4 text-[15px] font-semibold text-on-accent transition-[transform,background-color] duration-150 ease-out hover:bg-accent-foot active:scale-[0.98]"
          >
            See pricing
          </a>
        </div>
      </header>

      <main id="main">
        {/* Hero */}
        <section id="top" className="mx-auto grid max-w-6xl items-center gap-12 px-5 pt-12 pb-20 md:grid-cols-[1.1fr_1fr] md:gap-8 md:px-8 md:pt-20 md:pb-28">
          <div>
            <h1 className="hero-in text-[2.5rem] leading-[1.05] font-bold tracking-[-0.03em] sm:text-5xl md:text-display">
              Bills, tickets and papers. Palmy remembers them for you.
            </h1>
            <p className="hero-in hero-in-2 mt-6 max-w-[34rem] text-lg leading-relaxed text-fg-muted">
              Snap a receipt, paste a booking or just say it out loud. Palmy reads it, files it and reminds you before anything is due.
            </p>
            <div className="hero-in hero-in-3 mt-8 flex flex-wrap items-center gap-3">
              <StoreButton />
              <a href="#how" className="inline-flex min-h-12 items-center rounded-control px-4 font-semibold transition-colors duration-150 hover:bg-surface">
                How it works
              </a>
            </div>
            <ul className="hero-in hero-in-3 mt-10 flex flex-wrap gap-x-6 gap-y-2 text-sm text-fg-muted">
              <li className="flex items-center gap-2"><Icon name="smartphone" size={18} />For iPhone</li>
              <li className="flex items-center gap-2"><Icon name="translation" size={18} />English and Tiếng Việt</li>
              <li className="flex items-center gap-2"><Icon name="lock-keyhole-minimalistic" size={18} />Stored on your phone</li>
            </ul>
          </div>

          <div className="relative mx-auto w-full max-w-[340px] md:mr-0">
            <Phone light="/shots/home-light.webp" dark="/shots/home-dark.webp" alt="Palmy Home: a reminder that the water bill was due Tuesday, and this week's bills" priority className="hero-phone" />
            <div className="hero-drop absolute -bottom-6 -left-6 flex max-w-[260px] items-end gap-2 sm:-left-16">
              <Mascot mood="happy" size={64} className="shrink-0" />
              <div className="rounded-sheet rounded-bl-md border border-border bg-surface-raised px-4 py-3 shadow-float">
                <p className="font-display text-[15px] leading-snug font-semibold">Saved. I&apos;ll remind you Fri, 11 Dec at 09:00.</p>
              </div>
            </div>
          </div>
        </section>

        {/* Problem */}
        <section className="border-y border-border bg-surface">
          <div className="mx-auto max-w-6xl px-5 py-16 md:px-8 md:py-24">
            <p className="max-w-4xl font-display text-2xl leading-snug font-semibold tracking-tight md:text-[2rem] md:leading-tight">
              The water bill is a photo. The flight is buried in email. The warranty is in a drawer somewhere.{" "}
              <span className="text-fg-muted">Palmy keeps all of it in one pocket and taps you on the shoulder when it matters.</span>
            </p>
          </div>
        </section>

        {/* How it works */}
        <section id="how" className="mx-auto max-w-6xl px-5 py-20 md:px-8 md:py-32">
          <h2 className="max-w-2xl text-3xl font-bold md:text-5xl md:leading-[1.08]">Drop it in. Palmy does the rest.</h2>
          <ol className="mt-12 grid gap-4 md:grid-cols-3">
            <li className="flex flex-col rounded-sheet border border-border bg-surface p-6">
              <span className="text-sm text-fg-muted">Step 1</span>
              <h3 className="mt-1 text-xl font-semibold">Save it your way</h3>
              <p className="mt-2 text-fg-muted">Scan a paper, pick a photo or file, paste a message, or hold the mic and talk.</p>
              <div className="mt-auto grid grid-cols-4 gap-2 pt-8">
                {captures.map((c) => (
                  <div key={c.label} className="flex flex-col items-center gap-2 text-xs text-fg-muted">
                    <span className={`grid size-12 place-items-center rounded-full ${c.icon === "microphone" ? "bg-accent text-on-accent" : "border border-border text-fg"}`}>
                      <Icon name={c.icon} size={22} />
                    </span>
                    {c.label}
                  </div>
                ))}
              </div>
            </li>

            <li className="flex flex-col rounded-sheet border border-border bg-surface p-6">
              <span className="text-sm text-fg-muted">Step 2</span>
              <h3 className="mt-1 text-xl font-semibold">Palmy reads it</h3>
              <p className="mt-2 text-fg-muted">It finds the amount, the due date and a few tags. You can change any of them.</p>
              <div className="mt-auto flex items-end gap-3 pt-8">
                <Mascot mood="read" size={64} className="shrink-0" />
                <div className="flex-1 rounded-card border border-border bg-surface-raised p-3 shadow-card">
                  <div className="flex items-baseline justify-between gap-2">
                    <span className="font-semibold">Highlands Coffee</span>
                    <span className="font-display font-semibold tabular-nums">89,000 ₫</span>
                  </div>
                  <div className="mt-2 flex items-center gap-2 text-xs">
                    <span className="rounded-control bg-accent-soft px-2 py-0.5">coffee</span>
                    <span className="text-fg-muted">Today, 08:12</span>
                  </div>
                </div>
              </div>
            </li>

            <li className="flex flex-col rounded-sheet border border-border bg-surface p-6">
              <span className="text-sm text-fg-muted">Step 3</span>
              <h3 className="mt-1 text-xl font-semibold">You get a nudge in time</h3>
              <p className="mt-2 text-fg-muted">Overdue and due-this-week things wait for you on Home. Every date is yours to change.</p>
              <div className="mt-auto pt-8">
                <div className="rounded-card border border-border bg-surface-raised p-3 shadow-card">
                  <div className="flex items-center gap-2 text-xs text-fg-muted"><Icon name="bill-list" size={16} />Bill</div>
                  <div className="mt-1 font-semibold">Water bill</div>
                  <div className="mt-1 flex items-center justify-between gap-2">
                    <span className="font-display text-2xl font-bold tabular-nums">186,000 ₫</span>
                    <span className="rounded-control bg-danger-soft px-2 py-0.5 text-xs font-semibold text-danger">Overdue · 2 days</span>
                  </div>
                </div>
              </div>
            </li>
          </ol>
        </section>

        {/* Features */}
        <section id="features" className="border-t border-border bg-surface">
          <div className="mx-auto max-w-6xl space-y-24 px-5 py-20 md:space-y-36 md:px-8 md:py-32">
            <Feature
              title="See what's due before it's late"
              body="Home opens with what needs you: an overdue bill, this week's payments, the trip on Tuesday. Palmy asks if you've paid, and one tap marks it done."
              points={[
                { icon: "calendar", text: "This week, sorted by what's due first" },
                { icon: "bell", text: "Overdue items stand out in red" },
              ]}
              shot={{ light: "/shots/home-light.webp", dark: "/shots/home-dark.webp", alt: "Home with this week's bills and an overdue reminder" }}
            />
            <Feature
              reverse
              title="Find anything in a second"
              body="Your whole Library in one list. Search as you type, even offline, then narrow by date, type or tag. Rather ask? Hand the question to Palmy."
              points={[
                { icon: "magnifer", text: "Instant search on your phone" },
                { icon: "tag", text: "Tags written for you, editable by you" },
              ]}
              shot={{ light: "/shots/library-light.webp", alt: "Library with search, filters and saved items" }}
            />
            <Feature
              title="Say it once. Palmy takes it from there."
              body="Hold the mic and say “Pay internet tomorrow.” Palmy turns it into a reminder with a real date and time, and shows you before it saves."
              points={[
                { icon: "microphone", text: "Talk, type or paste" },
                { icon: "check-read", text: "You confirm before anything is saved" },
              ]}
              shot={{ light: "/shots/session-reminder-light.webp", alt: "Voice capture turning “Pay internet tomorrow” into a reminder" }}
            />
          </div>
        </section>

        {/* Pricing */}
        <section id="pricing" className="mx-auto max-w-6xl px-5 py-20 md:px-8 md:py-32">
          <div className="grid gap-6 md:grid-cols-[1fr_auto] md:items-end">
            <div>
              <h2 className="text-3xl font-bold md:text-5xl md:leading-[1.08]">Free for everyday life.</h2>
              <p className="mt-4 max-w-xl text-lg text-fg-muted">
                Start free with everything you need. Go Plus when you save more than Palmy can read in a day.
              </p>
            </div>
          </div>
          <div className="mt-10">
            <Pricing />
          </div>
        </section>

        {/* FAQ */}
        <section id="faq" className="border-t border-border bg-surface">
          <div className="mx-auto grid max-w-6xl gap-10 px-5 py-20 md:grid-cols-[1fr_1.6fr] md:px-8 md:py-32">
            <div>
              <h2 className="text-3xl font-bold md:text-4xl">Questions</h2>
              <p className="mt-4 text-fg-muted">Short answers to what people ask first.</p>
            </div>
            <div className="divide-y divide-border border-y border-border">
              {faqs.map((f) => (
                <details key={f.q} className="group">
                  <summary className="flex min-h-14 cursor-pointer list-none items-center justify-between gap-4 py-4 text-lg font-semibold transition-colors duration-150 hover:text-fg-muted [&::-webkit-details-marker]:hidden">
                    {f.q}
                    <Icon name="alt-arrow-down" size={20} className="shrink-0 text-fg-muted transition-transform duration-200 ease-out group-open:rotate-180" />
                  </summary>
                  <p className="max-w-[60ch] pb-5 text-fg-muted">{f.a}</p>
                </details>
              ))}
            </div>
          </div>
        </section>

        {/* Closing */}
        <section className="mx-auto max-w-6xl px-5 py-20 md:px-8 md:py-28">
          <div className="flex flex-col items-start gap-8 rounded-sheet bg-accent-soft p-8 md:flex-row md:items-center md:justify-between md:p-12">
            <div className="flex items-center gap-5">
              <Mascot mood="idle" size={88} className="shrink-0" />
              <h2 className="max-w-md text-2xl font-bold md:text-[2rem] md:leading-tight">Put the drawer of papers in your pocket.</h2>
            </div>
            <StoreButton />
          </div>
        </section>
      </main>

      <footer className="border-t border-border">
        <div className="mx-auto flex max-w-6xl flex-col gap-6 px-5 py-10 text-sm text-fg-muted md:flex-row md:items-center md:justify-between md:px-8">
          <div className="flex items-center gap-2">
            <Mascot size={28} />
            <span>© 2026 Palmy</span>
          </div>
          <nav aria-label="Footer">
            <ul className="flex flex-wrap gap-x-6 gap-y-2">
              {nav.map((n) => (
                <li key={n.href}><a href={n.href} className="transition-colors duration-150 hover:text-fg">{n.label}</a></li>
              ))}
              <li>Icons: Solar by 480 Design, CC BY 4.0</li>
            </ul>
          </nav>
        </div>
      </footer>
    </>
  );
}

function Feature({
  title,
  body,
  points,
  shot,
  reverse,
}: {
  title: string;
  body: string;
  points: { icon: IconName; text: string }[];
  shot: { light: string; dark?: string; alt: string };
  reverse?: boolean;
}) {
  return (
    <div className="grid items-center gap-10 md:grid-cols-2 md:gap-16">
      <div className={reverse ? "md:order-2" : ""}>
        <h3 className="text-3xl font-bold md:text-[2.5rem] md:leading-[1.1]">{title}</h3>
        <p className="mt-4 max-w-[34rem] text-lg leading-relaxed text-fg-muted">{body}</p>
        <ul className="mt-8 space-y-3">
          {points.map((p) => (
            <li key={p.text} className="flex items-center gap-3">
              <Icon name={p.icon} size={22} className="text-fg-muted" />
              {p.text}
            </li>
          ))}
        </ul>
      </div>
      <div className={`mx-auto w-full max-w-[300px] ${reverse ? "md:order-1" : ""}`}>
        <Phone light={shot.light} dark={shot.dark} alt={shot.alt} />
      </div>
    </div>
  );
}
