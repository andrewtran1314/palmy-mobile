"use client";

import Image from "next/image";
import { useEffect, useRef } from "react";

/// The site companion: lazily chases the cursor along the bottom edge,
/// hops when the page scrolls, bobs when idle. One rAF loop driving
/// transform-only physics; inert under prefers-reduced-motion.
export function MascotBuddy() {
  const ref = useRef<HTMLDivElement>(null);
  const faceRef = useRef<HTMLDivElement>(null);

  useEffect(() => {
    const el = ref.current;
    const face = faceRef.current;
    if (!el || !face) return;
    if (matchMedia("(prefers-reduced-motion: reduce)").matches) return;

    const clampX = (v: number) =>
      Math.min(window.innerWidth - 64, Math.max(8, v));

    let x = window.innerWidth + 80;        // walks in from offscreen
    let vx = 0;
    let target = clampX(window.innerWidth - 110);
    let hopY = 0;
    let hopV = 0;
    let tilt = 0;
    let facing = -1;
    let lastScrollY = window.scrollY;
    let raf = 0;

    const onMove = (e: MouseEvent) => { target = clampX(e.clientX - 28); };
    const onScroll = () => {
      const dy = Math.abs(window.scrollY - lastScrollY);
      lastScrollY = window.scrollY;
      hopV = Math.min(hopV + dy * 0.07, 11);
    };
    const onResize = () => { target = clampX(target); x = clampX(x); };

    if (!matchMedia("(pointer: coarse)").matches) {
      window.addEventListener("mousemove", onMove, { passive: true });
    }
    window.addEventListener("scroll", onScroll, { passive: true });
    window.addEventListener("resize", onResize);

    const step = () => {
      // Chase: damped spring toward the cursor's x.
      vx += (target - x) * 0.028;
      vx *= 0.87;
      x += vx;
      if (vx > 0.6) facing = 1;
      else if (vx < -0.6) facing = -1;

      // Hop: scroll kicks it up; gravity + floor bounce settle it.
      hopV -= 0.6;
      hopY += hopV;
      if (hopY <= 0) {
        hopY = 0;
        hopV = hopV < -1.4 ? -hopV * 0.42 : 0;
      }

      // Lean into movement; ease back to upright.
      tilt += (vx * 1.5 - tilt) * 0.16;
      const rot = Math.max(-15, Math.min(15, tilt));

      el.style.transform = `translate3d(${x}px, ${-hopY}px, 0) rotate(${rot}deg)`;
      face.style.transform = `scaleX(${facing})`;
      raf = requestAnimationFrame(step);
    };
    raf = requestAnimationFrame(step);

    return () => {
      cancelAnimationFrame(raf);
      window.removeEventListener("mousemove", onMove);
      window.removeEventListener("scroll", onScroll);
      window.removeEventListener("resize", onResize);
    };
  }, []);

  return <div ref={ref} className="mascot-buddy" aria-hidden="true">
    <div ref={faceRef} className="mascot-buddy-face">
      <Image src="/palmy/mascot.webp" alt="" width={52} height={58} priority={false} />
    </div>
  </div>;
}
