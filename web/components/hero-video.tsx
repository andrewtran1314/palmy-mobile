"use client";

import { useEffect, useRef, useState } from "react";

export function HeroVideo({ poster, label }: { poster: string; label: string }) {
  const video = useRef<HTMLVideoElement>(null);
  const [still, setStill] = useState(false);

  useEffect(() => {
    const reduce = window.matchMedia("(prefers-reduced-motion: reduce)");
    const apply = () => {
      const el = video.current;
      if (!el) return;
      if (reduce.matches) {
        el.pause();
        setStill(true);
      } else {
        setStill(false);
        el.play().catch(() => setStill(true));
      }
    };
    apply();
    reduce.addEventListener("change", apply);
    return () => reduce.removeEventListener("change", apply);
  }, []);

  return <video
    ref={video}
    src="/demo/hero.mp4"
    poster={poster}
    autoPlay
    muted
    loop
    playsInline
    preload="auto"
    controls={still}
    width={720}
    height={1566}
    aria-label={label}
  />;
}
