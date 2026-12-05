import { APP_STORE_URL } from "@/lib/site";

function AppleMark() {
  return (
    <svg width="18" height="18" viewBox="0 0 24 24" aria-hidden="true" fill="currentColor">
      <path d="M16.36 12.77c-.02-2.2 1.8-3.26 1.88-3.31-1.03-1.5-2.62-1.7-3.18-1.73-1.35-.14-2.64.8-3.33.8-.69 0-1.74-.78-2.86-.76-1.47.02-2.83.86-3.59 2.17-1.53 2.65-.39 6.58 1.1 8.73.73 1.05 1.6 2.23 2.73 2.19 1.1-.04 1.51-.71 2.84-.71 1.32 0 1.7.71 2.86.69 1.18-.02 1.93-1.07 2.65-2.13.84-1.22 1.18-2.4 1.2-2.46-.03-.01-2.28-.88-2.3-3.48ZM14.18 6.3c.6-.73 1.01-1.75.9-2.76-.87.04-1.92.58-2.54 1.31-.56.65-1.05 1.68-.92 2.68.97.07 1.96-.5 2.56-1.23Z" />
    </svg>
  );
}

export function StoreButton({ className }: { className?: string }) {
  const base =
    "inline-flex min-h-12 items-center gap-2 rounded-control px-5 text-base font-semibold transition-[transform,background-color] duration-150 ease-out";
  if (APP_STORE_URL) {
    return (
      <a
        href={APP_STORE_URL}
        className={`${base} bg-accent text-on-accent hover:bg-accent-foot active:scale-[0.98] ${className ?? ""}`}
      >
        <AppleMark />
        Download on the App Store
      </a>
    );
  }
  return (
    <span
      aria-disabled="true"
      className={`${base} cursor-default border border-border bg-surface text-fg ${className ?? ""}`}
    >
      <AppleMark />
      Coming soon to the App Store
    </span>
  );
}
