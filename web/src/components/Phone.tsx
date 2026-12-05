import Image from "next/image";

type Props = {
  light: string;
  dark?: string;
  alt: string;
  priority?: boolean;
  className?: string;
};

/** An iPhone-shaped frame around a real app screenshot (1206×2622). */
export function Phone({ light, dark, alt, priority, className }: Props) {
  return (
    <div
      className={`relative aspect-[1206/2622] rounded-[2.75rem] border border-border bg-surface p-2 shadow-float ${className ?? ""}`}
    >
      <div className="relative h-full w-full overflow-hidden rounded-[2.25rem] bg-bg">
        {dark ? (
          <picture>
            <source srcSet={dark} media="(prefers-color-scheme: dark)" />
            <img src={light} alt={alt} width={603} height={1311} className="h-full w-full object-cover" fetchPriority={priority ? "high" : "auto"} />
          </picture>
        ) : (
          <Image src={light} alt={alt} width={603} height={1311} priority={priority} className="h-full w-full object-cover" />
        )}
      </div>
    </div>
  );
}
