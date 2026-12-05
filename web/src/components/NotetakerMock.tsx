import { Icon } from "./Icon";
import { Mascot } from "./Mascot";

const todos = [
  { text: "Send the Q1 budget to Lan", due: "Fri" },
  { text: "Book the venue for the offsite", due: "Mon" },
  { text: "Share slides with the team", due: "Today" },
];

const stats = [
  { value: "12", label: "meetings" },
  { value: "9 h 40 m", label: "recorded" },
  { value: "31", label: "to-dos" },
];

export function NotetakerMock() {
  return (
    <figure
      aria-label="Palmy Notetaker: meeting notes with a summary, to-dos and monthly stats"
      className="relative mx-auto w-full max-w-[400px] rounded-sheet border border-border bg-bg p-4 shadow-float sm:p-5"
    >
      <div className="flex items-center justify-between">
        <div className="flex items-center gap-2">
          <Mascot mood="listen" size={36} />
          <span className="font-display text-xl font-bold tracking-tight">Notetaker</span>
        </div>
        <span className="flex items-center gap-1.5 text-xs text-fg-muted">
          <span aria-hidden className="size-2 rounded-full bg-accent" />
          Thu, 3 Dec · 42 min
        </span>
      </div>

      <div className="mt-4 rounded-card border border-border bg-surface p-4 shadow-card">
        <p className="text-xs text-fg-muted">Weekly sync</p>
        <p className="mt-1 font-semibold">Summary</p>
        <p className="mt-1 text-sm leading-relaxed text-fg-muted">
          Q1 budget is approved. The offsite moves to March. Lan owns the vendor list.
        </p>

        <p className="mt-4 font-semibold">To-dos</p>
        <ul className="mt-2 space-y-2">
          {todos.map((t) => (
            <li key={t.text} className="flex items-center gap-3 text-sm">
              <span aria-hidden className="size-4 shrink-0 rounded-[5px] border border-border" />
              <span className="flex-1">{t.text}</span>
              <span className="rounded-control bg-accent-soft px-2 py-0.5 text-xs">{t.due}</span>
            </li>
          ))}
        </ul>

        <div className="mt-4 flex items-center gap-2 border-t border-border pt-3 text-xs text-fg-muted">
          <Icon name="soundwave" size={16} />
          <span className="truncate">“…so let&apos;s lock the budget before Friday.”</span>
        </div>
      </div>

      <div className="mt-3 rounded-card border border-border bg-surface p-4 shadow-card">
        <div className="flex items-center justify-between text-xs text-fg-muted">
          <span>December so far</span>
          <Icon name="chart-2" size={16} />
        </div>
        <dl className="mt-2 grid grid-cols-3 gap-2">
          {stats.map((s) => (
            <div key={s.label}>
              <dt className="sr-only">{s.label}</dt>
              <dd className="font-display text-lg font-bold tabular-nums">{s.value}</dd>
              <dd className="text-xs text-fg-muted">{s.label}</dd>
            </div>
          ))}
        </dl>
      </div>
    </figure>
  );
}
