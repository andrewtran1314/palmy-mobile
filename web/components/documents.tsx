import { ChevronDown, Mail } from "lucide-react";
import { legalContent } from "../../backend/src/legal";
import { copy, type Language, type Section } from "@/lib/copy";
import { supportEmail } from "@/lib/site";
import { Shell } from "./shell";

export function DocumentPage({ language, section }: { language: Language; section: Section }) {
  const t = copy[language];
  if (section === "support") {
    return <Shell language={language} section={section}>
      <div className="wrap document support">
        <h1>{t.supportTitle}</h1>
        <p className="document-lead">{t.supportBody}</p>
        <div className="help-list">
          {t.help.map(([question, answer]) => <details key={question}>
            <summary>{question}<ChevronDown size={20} aria-hidden="true" /></summary>
            <p>{answer}</p>
          </details>)}
        </div>
        {supportEmail && <aside className="contact">
          <h2>{t.contactTitle}</h2><p>{t.contactBody}</p>
          <a className="inline-link" href={`mailto:${supportEmail}`}><Mail size={17} aria-hidden="true" />{supportEmail}</a>
        </aside>}
        <a className="inline-link" href="https://support.apple.com/billing">{t.billing}</a>
      </div>
    </Shell>;
  }
  const legal = legalContent(section, language);
  return <Shell language={language} section={section}>
    <article className="wrap document">
      <h1>{legal.title}</h1>
      <p className="document-date">{legal.updated}: <time dateTime={legal.updatedAt}>{legal.updatedAt}</time></p>
      <div className="legal-copy" dangerouslySetInnerHTML={{ __html: legal.body }} />
      {supportEmail && <p className="legal-contact">{legal.contact} <a className="inline-link" href={`mailto:${supportEmail}`}>{supportEmail}</a>.</p>}
    </article>
  </Shell>;
}
