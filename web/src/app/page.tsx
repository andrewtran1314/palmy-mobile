import { Icon, type IconName } from "@/components/Icon";
import { Mascot } from "@/components/Mascot";
import { Phone } from "@/components/Phone";
import { NotetakerMock } from "@/components/NotetakerMock";
import { Pricing } from "@/components/Pricing";
import { StoreButton } from "@/components/StoreButton";

const nav = [
  { href: "#ai", label: "Why Palmy" },
  { href: "#features", label: "Features" },
  { href: "#notetaker", label: "Notetaker" },
  { href: "#pricing", label: "Pricing" },
  { href: "#faq", label: "FAQ" },
];

const captures: { icon: IconName; label: string }[] = [
  { icon: "scanner-2", label: "Scan" },
  { icon: "gallery", label: "Photos" },
  { icon: "document", label: "Files" },
  { icon: "microphone", label: "Voice" },
];

const pillars: { icon: IconName; title: string; body: string }[] = [
  {
    icon: "magic-stick-3",
    title: "Understands context",
    body: "A photo of a bill, a forwarded booking, a voice note. Palmy works out what it is, how much, when, and what it belongs to.",
  },
  {
    icon: "card-search",
    title: "Search by meaning",
    body: "Type “dinner with the team” and find the restaurant receipt, even when those words never appear on it.",
  },
  {
    icon: "chat-round-dots",
    title: "Ask in your own words",
    body: "“How much did I spend on coffee in November?” Palmy answers from your own things and shows what it used.",
  },
  {
    icon: "history",
    title: "Never forgets",
    body: "Every bill, ticket, note and meeting stays findable, and Palmy brings it back right before it matters.",
  },
];

const faqs = [
  {
    q: "How does Palmy understand what I save?",
    a: "Palmy's AI reads each scan, photo, file or voice note and works out what it is: a bill, a ticket, a note. It pulls out the amount, the dates and the tags, so you can find it later by what it means, not by exact words.",
  },
  {
    q: "What can I ask Palmy?",
    a: "Anything about what you've saved, the way you'd ask a friend. “When does my passport expire?” or “How much did I spend on coffee in November?” Palmy answers and shows the items behind the answer.",
  },
  {
    q: "Which languages does Palmy support?",
    a: "More than 60. Palmy reads documents, understands questions and answers in your language, including English and Tiếng Việt.",
  },
  {
    q: "What's included in Free?",
    a: "Every feature, with limits: 50 AI reads a day, 200 Notetaker words a week, and your things are kept for 7 days. Plus removes the limits and keeps everything for good.",
  },
  {
    q: "Where are my things stored?",
    a: "On your iPhone. When you sign in, your items and files are backed up to Palmy Cloud so you can restore them. To understand a document, its text is sent to an AI service and deleted right away.",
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
              Save it once. Palmy never forgets.
            </h1>
            <p className="hero-in hero-in-2 mt-6 max-w-[34rem] text-lg leading-relaxed text-fg-muted">
              Palmy is the AI that reads your bills, tickets, notes and meetings, understands what they mean, and answers when you ask in your own words.
            </p>
            <div className="hero-in hero-in-3 mt-8 flex flex-wrap items-center gap-3">
              <StoreButton />
              <a href="#ai" className="inline-flex min-h-12 items-center rounded-control px-4 font-semibold transition-colors duration-150 hover:bg-surface">
                Why Palmy
              </a>
            </div>
            <ul className="hero-in hero-in-3 mt-10 flex flex-wrap gap-x-6 gap-y-2 text-sm text-fg-muted">
              <li className="flex items-center gap-2"><Icon name="smartphone" size={18} />For iPhone</li>
              <li className="flex items-center gap-2"><Icon name="global" size={18} />60+ languages</li>
              <li className="flex items-center gap-2"><Icon name="magic-stick-3" size={18} />AI that gets context</li>
            </ul>
          </div>

          <div className="relative mx-auto w-full max-w-[340px] md:mr-0">
            <Phone light="/shots/home-light.webp" dark="/shots/home-dark.webp" alt="Palmy Home: a reminder that the water bill was due Thursday, and this week's bills" priority className="hero-phone" />
            <div className="hero-drop absolute -bottom-6 -left-6 flex max-w-[260px] items-end gap-2 sm:-left-16">
              <Mascot mood="happy" size={64} className="shrink-0" />
              <div className="rounded-sheet rounded-bl-md border border-border bg-surface-raised px-4 py-3 shadow-float">
                <p className="text-sm text-fg-muted">“When does my passport expire?”</p>
                <p className="mt-1 font-display text-[15px] leading-snug font-semibold">12 March 2029. I&apos;ll remind you well before.</p>
              </div>
            </div>
          </div>
        </section>

        {/* AI */}
        <section id="ai" className="scroll-mt-16 border-y border-border bg-surface">
          <div className="mx-auto max-w-6xl px-5 py-20 md:px-8 md:py-32">
            <div className="flex items-end justify-between gap-6">
              <div>
                <h2 className="max-w-2xl text-3xl font-bold md:text-5xl md:leading-[1.08]">Not a folder. A memory that understands.</h2>
                <p className="mt-4 max-w-xl text-lg text-fg-muted">
                  Other apps store files. Palmy knows what&apos;s inside them, so you can ask instead of dig.
                </p>
              </div>
              <Mascot mood="read" size={96} className="hidden shrink-0 md:block" />
            </div>
            <ul className="mt-12 grid border-t border-border sm:grid-cols-2">
              {pillars.map((p, i) => (
                <li
                  key={p.title}
                  className={`border-b border-border py-8 sm:py-10 ${i % 2 === 0 ? "sm:border-r sm:pr-10" : "sm:pl-10"}`}
                >
                  <span className="grid size-11 place-items-center rounded-full bg-accent-soft text-fg">
                    <Icon name={p.icon} size={22} />
                  </span>
                  <h3 className="mt-5 text-xl font-semibold">{p.title}</h3>
                  <p className="mt-2 max-w-[30rem] text-fg-muted">{p.body}</p>
                </li>
              ))}
            </ul>
          </div>
        </section>

        {/* How it works */}
        <section id="how" className="scroll-mt-16 mx-auto max-w-6xl px-5 py-20 md:px-8 md:py-32">
          <h2 className="max-w-2xl text-3xl font-bold md:text-5xl md:leading-[1.08]">Drop it in. Palmy does the rest.</h2>
          <ol className="mt-12 grid gap-4 md:grid-cols-3">
            <li className="flex flex-col rounded-sheet border border-border bg-surface p-6">
              <span className="text-sm text-fg-muted">Step 1</span>
              <h3 className="mt-1 text-xl font-semibold">Save it your way</h3>
              <p className="mt-2 text-fg-muted">Scan a paper, pick a photo or file, or hold the mic and talk.</p>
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
              <h3 className="mt-1 text-xl font-semibold">Palmy understands it</h3>
              <p className="mt-2 text-fg-muted">AI finds the amount, the date and what it&apos;s about, in any of 60+ languages.</p>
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
              <h3 className="mt-1 text-xl font-semibold">Ask, find, get reminded</h3>
              <p className="mt-2 text-fg-muted">Ask about it any time, and Palmy nudges you before it&apos;s due.</p>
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
        <section id="features" className="scroll-mt-16 border-t border-border bg-surface">
          <div className="mx-auto max-w-6xl space-y-24 px-5 py-20 md:space-y-36 md:px-8 md:py-32">
            <Feature
              title="Ask anything you've saved"
              body="Type or say a question the way you'd ask a friend. Palmy understands what you mean, finds the right receipts, tickets or notes, and does the maths for you."
              points={[
                { icon: "chat-round-dots", text: "Natural questions, in 60+ languages" },
                { icon: "check-read", text: "Shows the items behind every answer" },
              ]}
              shot={{ light: "/shots/ask-light.webp", alt: "Ask Palmy answering “Coffee spending in November” with 5 receipts, 412,000 ₫ in total" }}
            />
            <Feature
              reverse
              title="Find it by meaning, not by keyword"
              body="Search “coffee” and get every café receipt, even the ones that only say Katinat or Phúc Long. Narrow by day, type or tag when you want to."
              points={[
                { icon: "card-search", text: "Semantic search across everything" },
                { icon: "tag", text: "Tags written for you, editable by you" },
              ]}
              shot={{ light: "/shots/library-light.webp", alt: "Library grouped by day with search, filters and tagged items" }}
            />
            <Feature
              title="Never miss what's due"
              body="Home opens with what needs you: an overdue bill, this week's payments, the trip on Tuesday. Palmy asks if you've paid, and one tap marks it done."
              points={[
                { icon: "calendar", text: "This week, sorted by what's due first" },
                { icon: "bell", text: "A nudge before every due date" },
              ]}
              shot={{ light: "/shots/home-light.webp", dark: "/shots/home-dark.webp", alt: "Home with this week's bills and an overdue reminder" }}
            />
          </div>
        </section>

        {/* Notetaker */}
        <section id="notetaker" className="scroll-mt-16 mx-auto max-w-6xl px-5 py-20 md:px-8 md:py-32">
          <div className="grid grid-cols-1 items-center gap-12 md:grid-cols-2 md:gap-16">
            <div>
              <span className="inline-flex items-center gap-2 rounded-control bg-accent-soft px-2.5 py-1 text-sm font-semibold">
                <Icon name="soundwave" size={16} />
                Notetaker
              </span>
              <h2 className="mt-5 text-3xl font-bold md:text-5xl md:leading-[1.08]">Every meeting, kept.</h2>
              <p className="mt-4 max-w-[34rem] text-lg leading-relaxed text-fg-muted">
                Tap record and put your phone down. Palmy writes the transcript, the summary and the to-dos, then keeps every meeting so you can look back across months.
              </p>
              <ul className="mt-8 space-y-3">
                {([
                  { icon: "list-check", text: "Summary, decisions and to-dos, written for you" },
                  { icon: "chart-2", text: "Long-term stats across all your meetings" },
                  { icon: "chat-round-dots", text: "Ask what was decided, weeks later" },
                ] as { icon: IconName; text: string }[]).map((p) => (
                  <li key={p.text} className="flex items-center gap-3">
                    <Icon name={p.icon} size={22} className="text-fg-muted" />
                    {p.text}
                  </li>
                ))}
              </ul>
            </div>
            <NotetakerMock />
          </div>
        </section>

        {/* Pricing */}
        <section id="pricing" className="scroll-mt-16 border-t border-border bg-surface">
          <div className="mx-auto max-w-6xl px-5 py-20 md:px-8 md:py-32">
            <h2 className="text-3xl font-bold md:text-5xl md:leading-[1.08]">Try everything free.</h2>
            <p className="mt-4 max-w-xl text-lg text-fg-muted">
              Every feature is in Free, with limits. Go Plus to remove them and keep everything for good.
            </p>
            <div className="mt-10">
              <Pricing />
            </div>
          </div>
        </section>

        {/* FAQ */}
        <section id="faq" className="scroll-mt-16 border-t border-border">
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
              <h2 className="max-w-md text-2xl font-bold md:text-[2rem] md:leading-tight">Let Palmy remember, so you don&apos;t have to.</h2>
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
