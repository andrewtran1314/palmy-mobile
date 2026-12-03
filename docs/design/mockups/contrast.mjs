// WCAG contrast check for the three directions. Run: node contrast.mjs
const D = {
  A: {
    light: { bg: "#F6F7F9", surface: "#FFFFFF", fg: "#12151B", fgMuted: "#5B6270", accent: "#2350E8", onAccent: "#FFFFFF", danger: "#C8321F" },
    dark: { bg: "#0F1115", surface: "#171A20", fg: "#E7E9EE", fgMuted: "#9AA1AE", accent: "#6E8FFF", onAccent: "#0F1115", danger: "#FF7A66" },
  },
  B: {
    light: { bg: "#FAF9F7", surface: "#FFFFFF", fg: "#1A1814", fgMuted: "#625D55", accent: "#F2A900", onAccent: "#1A1814", danger: "#C4321C" },
    dark: { bg: "#121110", surface: "#1B1A18", fg: "#EDEAE4", fgMuted: "#A39E95", accent: "#FFC233", onAccent: "#1A1814", danger: "#FF7B63" },
  },
  C: {
    light: { bg: "#FFFFFF", surface: "#F6F5F7", fg: "#141317", fgMuted: "#5E5B66", accent: "#C81E5B", onAccent: "#FFFFFF", danger: "#B54708" },
    dark: { bg: "#101012", surface: "#19181C", fg: "#ECEBEF", fgMuted: "#A09DA8", accent: "#FF6B9A", onAccent: "#101012", danger: "#FF9A52" },
  },
};

function lum(hex) {
  const c = [1, 3, 5].map((i) => parseInt(hex.slice(i, i + 2), 16) / 255)
    .map((v) => (v <= 0.03928 ? v / 12.92 : ((v + 0.055) / 1.055) ** 2.4));
  return 0.2126 * c[0] + 0.7152 * c[1] + 0.0722 * c[2];
}
const ratio = (a, b) => {
  const [l1, l2] = [lum(a), lum(b)].sort((x, y) => y - x);
  return (l1 + 0.05) / (l2 + 0.05);
};

const rows = [];
for (const [dir, themes] of Object.entries(D)) {
  for (const [mode, t] of Object.entries(themes)) {
    const pairs = [
      ["fg/bg", t.fg, t.bg],
      ["fgMuted/bg", t.fgMuted, t.bg],
      ["fgMuted/surface", t.fgMuted, t.surface],
      dir === "B" ? ["onAccent/accent*", t.onAccent, t.accent] : ["accent/bg", t.accent, t.bg],
      ["onAccent/accent", t.onAccent, t.accent],
      ["danger/surface", t.danger, t.surface],
    ];
    for (const [name, a, b] of pairs) {
      const r = ratio(a, b);
      rows.push({ dir, mode, name, a, b, r: r.toFixed(2), aa: r >= 4.5 });
    }
  }
}

console.log("dir mode  pair              ratio   AA");
for (const r of rows) {
  console.log(
    `${r.dir}   ${r.mode.padEnd(5)} ${r.name.padEnd(17)} ${r.r.padEnd(7)} ${r.aa ? "PASS" : "** FAIL **"}`
  );
}
