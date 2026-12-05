type Mood = "idle" | "happy" | "read" | "listen";

const body = "M60 26 C82 26 99 40 102 62 C104 80 98 94 84 100 C76 103.5 44 103.5 36 100 C22 94 16 80 18 62 C21 40 38 26 60 26 Z";

const arms: Record<Mood, [number, number, number, number, number][]> = {
  idle: [[22, 80, 8, 12, 18], [98, 80, 8, 12, -18]],
  read: [[24, 80, 7, 11, 20], [96, 80, 7, 11, -20]],
  listen: [[30, 80, 7, 11, 32], [90, 80, 7, 11, -32]],
  happy: [[18, 72, 7, 12, 55], [102, 72, 7, 12, -55]],
};

/** Palmy, ported from the approved SVG in docs/design/mockups/v3-pocket.html. */
export function Mascot({ mood = "idle", size = 120, className, title }: { mood?: Mood; size?: number; className?: string; title?: string }) {
  const label = title ? { role: "img", "aria-label": title } : { "aria-hidden": true };
  return (
    <svg viewBox="0 0 120 120" width={size} height={size} className={`anim-${mood} ${className ?? ""}`} {...label}>
      <g className="m-body">
        <path d={body} fill="var(--accent)" />
        <ellipse cx="42" cy="103" rx="9" ry="4" fill="var(--accent-foot)" />
        <ellipse cx="78" cy="103" rx="9" ry="4" fill="var(--accent-foot)" />
        {arms[mood].map(([cx, cy, rx, ry, r]) => (
          <ellipse key={cx} cx={cx} cy={cy} rx={rx} ry={ry} fill="var(--accent)" transform={`rotate(${r} ${cx} ${cy})`} />
        ))}
        {mood === "idle" && (
          <g>
            <rect x="46" y="78" width="28" height="22" rx="3" fill="var(--surface-raised)" stroke="var(--border)" />
            <path d="M50 85h20M50 89.5h14M50 94h17" stroke="var(--fg-muted)" strokeWidth="1.4" strokeLinecap="round" />
          </g>
        )}
        {mood === "read" && (
          <g>
            <rect x="40" y="80" width="30" height="24" rx="3" fill="var(--surface-raised)" stroke="var(--border)" />
            <path d="M44 87h22M44 91.5h15M44 96h19" stroke="var(--fg-muted)" strokeWidth="1.4" strokeLinecap="round" />
            <rect className="m-scan" x="42" y="88" width="26" height="2.5" rx="1.2" fill="var(--accent-foot)" />
            <circle cx="82" cy="74" r="11" fill="var(--surface-raised)" stroke="var(--fg)" strokeWidth="1.75" opacity="0.9" />
            <path d="M90 82l8 8" stroke="var(--fg)" strokeWidth="2.5" strokeLinecap="round" />
          </g>
        )}
        {mood === "listen" && (
          <g>
            <circle cx="60" cy="88" r="9" fill="var(--surface-raised)" stroke="var(--fg)" strokeWidth="1.75" />
            <path d="M60 97v6M55 103h10" stroke="var(--fg)" strokeWidth="1.75" strokeLinecap="round" />
            {[0, 1, 2].map((i) => (
              <circle key={i} className="m-ring" cx="60" cy="88" r="14" fill="none" stroke="var(--accent)" strokeWidth="1.5" />
            ))}
          </g>
        )}
      </g>
      <g className="m-sprout">
        <path d="M60 26 C59 21 57 17 54 13" stroke="var(--fg)" strokeWidth="3" fill="none" strokeLinecap="round" />
        <path d="M54 14 C45 7 32 9 24 20 C35 24 50 21 54 14 Z" fill="var(--accent)" stroke="var(--fg)" strokeWidth="1.5" />
      </g>
      <g className="m-eyes">
        {mood === "happy" ? (
          <>
            <path d="M40 62 Q46 53 52 62" stroke="var(--fg)" strokeWidth="3" fill="none" strokeLinecap="round" />
            <path d="M68 62 Q74 53 80 62" stroke="var(--fg)" strokeWidth="3" fill="none" strokeLinecap="round" />
          </>
        ) : (
          <>
            <ellipse cx="46" cy="57" rx="5.5" ry="7.5" fill="var(--fg)" />
            <ellipse cx="74" cy="57" rx="5.5" ry="7.5" fill="var(--fg)" />
            <circle cx="44" cy="54" r="1.8" fill="var(--surface)" />
            <circle cx="72" cy="54" r="1.8" fill="var(--surface)" />
          </>
        )}
      </g>
      {mood === "listen" ? (
        <ellipse cx="60" cy="75" rx="3.2" ry="4" fill="var(--fg)" />
      ) : (
        <path
          d={mood === "happy" ? "M52 70 Q60 78 68 70" : mood === "read" ? "M54 74 Q60 76 66 74" : "M54 73 Q60 77.5 66 73"}
          stroke="var(--fg)"
          strokeWidth="2.5"
          fill="none"
          strokeLinecap="round"
        />
      )}
      <ellipse cx="35" cy="68" rx="6.5" ry="3.8" fill="var(--danger)" opacity="0.25" />
      <ellipse cx="85" cy="68" rx="6.5" ry="3.8" fill="var(--danger)" opacity="0.25" />
    </svg>
  );
}
