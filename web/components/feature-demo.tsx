"use client";

import { AudioLines, BookOpen, Check, ChevronDown, FileText, ListChecks, MapPin, MessageCircle, Pause, Play } from "lucide-react";
import { useEffect, useState, type CSSProperties } from "react";
import type { Language } from "@/lib/copy";
import { demoCopy } from "@/lib/demo-copy";
import { useShowcaseViewport } from "./scroll-showcase";

type DemoProps = { language: Language; kind: "capture" | "meeting" | "ask" };

export function FeatureDemo({ language, kind }: DemoProps) {
  const t = demoCopy[language];
  const title = kind === "capture" ? t.speech.title : t[kind].title;
  const Icon = kind === "capture" ? AudioLines : kind === "meeting" ? FileText : MessageCircle;
  const { scene, viewport } = useShowcaseViewport();
  return <div className="demo-scene" ref={scene} data-scroll-scene={kind}>
    <section className={`feature-demo demo-${kind}`} aria-labelledby={`${kind}-demo-title`} data-demo={kind}>
      <header className="demo-header">
        <Icon size={19} strokeWidth={1.6} aria-hidden="true" />
        <div><p>{t.sample}</p><h4 id={`${kind}-demo-title`}>{title}</h4></div>
      </header>
      {kind === "capture" ? <SpeechDemo language={language} scrollStep={viewport.step} visible={viewport.visible} />
        : kind === "meeting" ? <MeetingDemo language={language} autoReveal={viewport.entered} />
          : <AskDemo language={language} autoReveal={viewport.entered} />}
    </section>
  </div>;
}

function SpeechDemo({ language, scrollStep, visible }: { language: Language; scrollStep: number; visible: boolean }) {
  const t = demoCopy[language].speech;
  const [mode, setMode] = useState<"scroll" | "paused" | "playing">("scroll");
  const [manualStep, setManualStep] = useState(0);
  const stage = mode === "scroll" ? scrollStep : manualStep;
  const paused = mode === "paused";
  const pause = (step: number) => {
    setMode("paused");
    setManualStep(step);
  };

  useEffect(() => {
    if (mode !== "playing" || !visible) return;
    const timer = window.setTimeout(() => setManualStep((step) => (step + 1) % 3), [2700, 3100, 3800][manualStep]);
    return () => window.clearTimeout(timer);
  }, [mode, manualStep, visible]);

  return <div data-speech-mode={mode}>
    <div className="demo-controls speech-controls">
      <div className="demo-options" role="group" aria-labelledby="capture-demo-title">
        {t.stages.map((label, i) => <button key={label} type="button" aria-pressed={stage === i}
          aria-controls="speech-example" onFocus={() => pause(stage)}
          onClick={() => pause(i)}>{label}</button>)}
      </div>
      <button className="speech-toggle" type="button" onClick={() => paused ? setMode("playing") : pause(stage)}
        aria-label={paused ? t.play : t.pause} title={paused ? t.play : t.pause}>
        {paused ? <Play size={16} strokeWidth={1.7} aria-hidden="true" /> : <Pause size={16} strokeWidth={1.7} aria-hidden="true" />}
      </button>
    </div>
    <div className="speech-sheet" id="speech-example" data-stage={stage}>
      <p className="speech-line" aria-hidden={stage === 2}>
        {t.raw.map((part) => "edit" in part
          ? <mark key={part.text} className={`speech-${part.edit}`}>{part.text}</mark>
          : <span key={part.text}>{part.text}</span>)}
      </p>
      <p className="speech-line speech-clean" aria-hidden={stage !== 2}>{t.clean}</p>
      <p className="speech-edits" aria-hidden={stage !== 0}>{t.caption}</p>
      <div className="speech-edits" aria-hidden={stage !== 1}>
        <span>{t.filler}</span><span>{t.correction}</span>
      </div>
      <p className="speech-edits speech-saved" aria-hidden={stage !== 2}><Check size={14} aria-hidden="true" />{t.saved}</p>
    </div>
  </div>;
}

function wordReveal() {
  let index = 0;
  const delay = () => ({ "--word-delay": `${index * 29}ms` }) as CSSProperties;
  const words = (text: string) => text.split(/(\s+)/u).map((token, i) => {
    if (/\s/u.test(token)) return token;
    const style = delay();
    index++;
    return <span key={i} className="demo-word" style={style}>{token}</span>;
  });
  return { delay, words };
}

function MeetingDemo({ language, autoReveal }: { language: Language; autoReveal: boolean }) {
  const t = demoCopy[language].meeting;
  const [selection, setSelection] = useState("daily");
  const [animate, setAnimate] = useState(false);
  return <>
    <div className="demo-controls">
      <div className="demo-options meeting-options" role="group" aria-label={t.formats}>
        {t.styles.map(({ id, label }) => <button key={id} type="button" aria-pressed={selection === id}
          aria-controls="meeting-example" onClick={() => { setAnimate(true); setSelection(id); }}>{label}</button>)}
      </div>
    </div>
    <div className="demo-sheets meeting-sheets" id="meeting-example">
      {t.styles.map(({ id, sections }) => {
        const reveal = wordReveal();
        return <div key={id} className="demo-sheet meeting-sheet" aria-hidden={selection !== id}
          data-selected={selection === id} data-reveal={(animate || autoReveal) && selection === id} data-format={id}>
          {id === "custom" && <p className="custom-instructions">{t.custom}</p>}
          {sections.map((section) => <section className="demo-summary-section" key={section.heading}>
            <h5>{reveal.words(section.heading)}</h5>
            {"bullets" in section ? <ul>{section.lines.map((line) =>
              <li key={line} style={reveal.delay()}>{reveal.words(line)}</li>)}</ul>
              : section.lines.map((line) => <p key={line}>{reveal.words(line)}</p>)}
          </section>)}
        </div>;
      })}
    </div>
  </>;
}

const sourceIcons = { blocker: BookOpen, bill: ListChecks, photo: MapPin };

function AskDemo({ language, autoReveal }: { language: Language; autoReveal: boolean }) {
  const t = demoCopy[language].ask;
  const [selection, setSelection] = useState<(typeof t.examples)[number]["id"]>("bill");
  const [animate, setAnimate] = useState(false);

  return <>
    <div className="demo-controls">
      <div className="demo-options ask-options" role="group" aria-label={t.questions}>
        {t.examples.map(({ id, question }) => <button key={id} type="button" aria-pressed={selection === id}
          aria-controls="ask-example" onClick={() => { setAnimate(true); setSelection(id); }}>{question}</button>)}
      </div>
    </div>
    <div id="ask-example">
      <div className="demo-sheets ask-sheets">
        {t.examples.map(({ id, answer }) => <p key={id} className="demo-sheet ask-sheet" aria-hidden={selection !== id}
          data-selected={selection === id} data-reveal={(animate || autoReveal) && selection === id} data-answer={id}>
          {wordReveal().words(answer)}
        </p>)}
      </div>
      {t.examples.map(({ id, file, cite, excerpt }) => {
        if (selection !== id) return null;
        const Icon = sourceIcons[id];
        return <details className="demo-source" key={id}>
          <summary aria-label={`${t.source}: ${file} ${cite}`}>
            <Icon size={16} strokeWidth={1.7} aria-hidden="true" />
            <span>{file}</span><span className="demo-citation">{cite}</span>
            <ChevronDown className="source-chevron" size={14} strokeWidth={1.7} aria-hidden="true" />
          </summary>
          <blockquote>{excerpt}</blockquote>
        </details>;
      })}
    </div>
  </>;
}
