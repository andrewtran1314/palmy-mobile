import Image from "next/image";
import { CalendarDays, ScanLine, AudioLines, Search, ChevronDown, ChevronRight, FileText, MapPin, Mic, Smartphone, CloudUpload, Sparkles } from "lucide-react";
import { copy, type Language } from "@/lib/copy";
import { referencePrices } from "@/lib/pricing";
import { DownloadLink, Shell } from "./shell";
import { FeatureDemo } from "./feature-demo";
import { HeroVideo } from "./hero-video";
import { PlanPricing } from "./plan-pricing";
import { ScrollShowcase } from "./scroll-showcase";
import { MascotBuddy } from "./mascot-buddy";
import home from "@/assets/screenshots/home.webp";
import homeGlobal from "@/assets/screenshots/home-global.webp";
import capture from "@/assets/screenshots/capture.webp";
import ask from "@/assets/screenshots/ask.webp";
import askGlobal from "@/assets/screenshots/ask-global.webp";

export function Landing({ language }: { language: Language }) {
  const t = copy[language];
  const [meeting, ...otherWorkflows] = t.workflows;
  return <Shell language={language}>
    <ScrollShowcase />
    <MascotBuddy />
    <section className="wrap hero" aria-labelledby="hero-title">
      <div className="hero-copy">
        <h1 id="hero-title">{t.title}</h1>
        <p className="hero-intro">{t.description}</p>
        <DownloadLink language={language} fallback="#features" />
        <p className="compatibility"><Smartphone size={15} aria-hidden="true" />{t.compatibility}</p>
        <ul className="hero-index" aria-label={t.features}>
          {t.featureLinks.map(([id, label]) => <li key={id}><a href={`#${id}`}>{label}</a></li>)}
        </ul>
      </div>
      <figure className="hero-desk" data-scroll-scene="hero">
        <div className="phone-frame">
          <HeroVideo poster={(language === "en" ? homeGlobal : home).src} label={t.homeAlt} />
        </div>
        <div className="desk-label" aria-hidden="true">
          <CalendarDays size={24} strokeWidth={1.6} />
          <strong>{t.heroNote}</strong>
          <span>{t.heroNoteBody}</span>
        </div>
        <figcaption>{t.preview}<span>{t.sampleLanguage}</span></figcaption>
      </figure>
    </section>

    <section id="features" className="wrap feature-section" aria-labelledby="feature-title">
      <div className="feature-heading">
        <h2 className="section-title" id="feature-title">{t.featureTitle}</h2>
        <p>{t.featureIntro}</p>
      </div>
      <Workflow language={language} feature={meeting} />
      <EverydayFeatures language={language} />
      {otherWorkflows.map((feature) => <Workflow key={feature.id} language={language} feature={feature} />)}
    </section>

    <section className="offline-section" aria-labelledby="offline-title">
      <div className="wrap offline-grid">
        <div>
          <h2 className="section-title" id="offline-title">{t.offlineTitle}</h2>
          <p>{t.offlineBody}</p>
        </div>
        <div className="offline-card">
          <h3>{t.offlineLabel}</h3>
          <ol>
            {t.offlineSteps.map((step, i) => {
              const Icon = [Mic, CloudUpload, Sparkles][i];
              return <li key={step}>
                <Icon size={20} strokeWidth={1.7} aria-hidden="true" /> {step}
                {i < t.offlineSteps.length - 1 && <ChevronRight size={16} aria-hidden="true" className="step-chevron" />}
              </li>;
            })}
          </ol>
          <p className="offline-card-note">{t.offlineCardNote}</p>
        </div>
      </div>
    </section>

    <section id="plans" className="pricing" aria-labelledby="pricing-title">
      <div className="wrap">
        <div className="feature-heading">
          <h2 className="section-title" id="pricing-title">{t.pricingTitle}</h2>
          <p>{t.pricingBody}</p>
        </div>
        <PlanPricing language={language} prices={referencePrices(language)} />
      </div>
    </section>

    <section id="faq" className="wrap faq" aria-labelledby="faq-title">
      <div className="feature-heading">
        <h2 className="section-title" id="faq-title">{t.faqTitle}</h2>
      </div>
      <div className="faq-list">
        {t.faqItems.map(([question, answer]) => <details key={question}>
          <summary><strong>{question}</strong><ChevronDown size={15} aria-hidden="true" /></summary>
          <p>{answer}</p>
        </details>)}
      </div>
    </section>

    <section className="wrap closing" aria-labelledby="closing-title">
      <div>
        <h2 className="section-title" id="closing-title">{t.closingTitle}</h2>
        <p>{t.closingBody}</p>
        <DownloadLink language={language} fallback="#features" />
      </div>
      <Image className="closing-mascot" src="/palmy/mascot.webp" alt="" width={104} height={116} />
    </section>
  </Shell>;
}

type WorkflowFeature = (typeof copy)[Language]["workflows"][number];

function Workflow({ language, feature }: { language: Language; feature: WorkflowFeature }) {
  const Icon = feature.image === "capture" ? Mic : feature.image === "ask" ? Search : AudioLines;
  const images = { capture, ask: language === "en" ? askGlobal : ask };
  return <article id={feature.id} className={`workflow workflow-${feature.image}`} aria-labelledby={`${feature.id}-title`}>
    <div className="workflow-content">
      <div className="workflow-copy">
        <p className="feature-name"><Icon size={22} strokeWidth={1.65} aria-hidden="true" />{feature.name}</p>
        <h3 id={`${feature.id}-title`}>{feature.title}</h3>
        <p>{feature.body}</p>
        {"points" in feature && <ul className="workflow-points">
          {feature.points.map((point) => <li key={point}>{point}</li>)}
        </ul>}
      </div>
      {feature.image !== "meeting" && <FeatureDemo language={language} kind={feature.image} />}
    </div>
    {feature.image === "meeting" ? <FeatureDemo language={language} kind="meeting" /> : <figure className="feature-figure" data-scroll-scene="photo">
      <Image src={images[feature.image]} alt={feature.alt} />
      <figcaption>{feature.caption}</figcaption>
    </figure>}
  </article>;
}

function EverydayFeatures({ language }: { language: Language }) {
  const { everyday: { bills, reminders, sample } } = copy[language];
  return <div className="everyday-grid">
    <article className="everyday-feature" id="bills" aria-labelledby="bills-title" data-scroll-scene="files">
      <div className="workflow-copy">
        <p className="feature-name"><ScanLine size={22} strokeWidth={1.65} aria-hidden="true" />{bills.name}</p>
        <h3 id="bills-title">{bills.title}</h3>
        <p>{bills.body}</p>
      </div>
      <div className="file-examples">
        <p>{sample}</p>
        {bills.entries.map(({ title, detail, fields }, index) => {
          const Icon = index === 0 ? FileText : MapPin;
          return <details key={title} open={index === 0}>
            <summary><Icon size={17} strokeWidth={1.65} aria-hidden="true" /><strong>{title}</strong>
              <span>{detail}</span><ChevronDown size={15} aria-hidden="true" /></summary>
            <dl>{fields.map(([label, value]) => <div key={label}><dt>{label}</dt><dd>{value}</dd></div>)}</dl>
          </details>;
        })}
      </div>
    </article>
    <article className="everyday-feature" id="reminders" aria-labelledby="reminders-title" data-scroll-scene="reminders">
      <div className="workflow-copy">
        <p className="feature-name"><CalendarDays size={22} strokeWidth={1.65} aria-hidden="true" />{reminders.name}</p>
        <h3 id="reminders-title">{reminders.title}</h3>
        <p>{reminders.body}</p>
      </div>
      <div className="reminder-example">
        <header><strong>{reminders.example}</strong><span>{sample}</span></header>
        <ul>{reminders.entries.map(([date, task, time]) =>
          <li key={task}><span>{date}</span><strong>{task}</strong><span>{time}</span></li>)}</ul>
      </div>
    </article>
  </div>;
}
