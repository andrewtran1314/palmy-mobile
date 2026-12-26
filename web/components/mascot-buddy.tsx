"use client";

import Image from "next/image";
import { useEffect, useRef } from "react";

/// The site companion: lazily chases the cursor along the bottom edge,
/// hops when the page scrolls, bobs when idle — and refuses to be caught.
/// Get the cursor close and it scurries off; land a click on it and it
/// startles into a tumble and dashes away. pointer-events stays `none`:
/// input is read at document level so clicks still land on the page.
export function MascotBuddy() {
  const ref = useRef<HTMLDivElement>(null);
  const faceRef = useRef<HTMLDivElement>(null);

  useEffect(() => {
    const el = ref.current;
    const face = faceRef.current;
    if (!el || !face) return;
    if (matchMedia("(prefers-reduced-motion: reduce)").matches) return;

    const W = 56; // sprite box
    const clampX = (v: number) =>
      Math.min(window.innerWidth - 64, Math.max(8, v));
    const farSpot = () => {
      // Pick a spot at least ~40% of the viewport away from where it is.
      const w = window.innerWidth;
      for (let i = 0; i < 6; i++) {
        const t = clampX(70 + Math.random() * (w - 200));
        if (Math.abs(t - x) > w * 0.4) return t;
      }
      return clampX(x < w / 2 ? w - 160 : 60);
    };

    let x = window.innerWidth + 80;        // walks in from offscreen
    let vx = 0;
    let target = clampX(window.innerWidth - 110);
    let hopY = 0;
    let hopV = 0;
    let tilt = 0;
    let spin = 0;                          // extra tumble rotation (deg)
    let facing = -1;
    let scaredUntil = 0;                   // while fleeing, ignore the cursor
    let lastScrollY = window.scrollY;
    let raf = 0;
    const coarse = matchMedia("(pointer: coarse)").matches;

    const floorY = () => window.innerHeight - 14 - W; // rough sprite top

    const onMove = (e: MouseEvent) => {
      const now = performance.now();
      if (now < scaredUntil) return;
      // Too close to catch it — dart away.
      const nearX = Math.abs(e.clientX - (x + W / 2)) < 95;
      const nearY = e.clientY > floorY() - 60;
      if (!coarse && nearX && nearY && Math.abs(vx) < 8) {
        scaredUntil = now + 700;
        hopV = Math.max(hopV, 7);
        target = farSpot();
        return;
      }
      target = clampX(e.clientX - W / 2);
    };
    const onScroll = () => {
      const dy = Math.abs(window.scrollY - lastScrollY);
      lastScrollY = window.scrollY;
      hopV = Math.min(hopV + dy * 0.07, 11);
    };
    const onPointerDown = (e: PointerEvent) => {
      // Caught it: startle, tumble, and bolt. Account for hop height.
      const top = floorY() - hopY;
      const inX = e.clientX >= x - 6 && e.clientX <= x + W + 6;
      const inY = e.clientY >= top - 10 && e.clientY <= top + W + 10;
      if (!inX || !inY) return;
      scaredUntil = performance.now() + 900;
      hopV = 12;
      spin = e.clientX < x + W / 2 ? 420 : -420;
      target = farSpot();
      vx = (target - x) * 0.06; // launch
    };
    const onResize = () => { target = clampX(target); x = clampX(x); };

    if (!coarse) window.addEventListener("mousemove", onMove, { passive: true });
    window.addEventListener("scroll", onScroll, { passive: true });
    window.addEventListener("resize", onResize);
    document.addEventListener("pointerdown", onPointerDown, { passive: true });

    const step = () => {
      const fleeing = performance.now() < scaredUntil;
      // Chase: damped spring toward the target — faster while fleeing.
      const k = fleeing ? 0.075 : 0.028;
      vx += (target - x) * k;
      vx *= fleeing ? 0.90 : 0.87;
      x += vx;
      if (vx > 0.6) facing = 1;
      else if (vx < -0.6) facing = -1;

      // Hop: impulses lift it; gravity + floor bounce settle it.
      hopV -= 0.6;
      hopY += hopV;
      if (hopY <= 0) {
        hopY = 0;
        hopV = hopV < -1.4 ? -hopV * 0.42 : 0;
      }

      // Lean into movement; decay the startle tumble.
      spin *= 0.94;
      if (Math.abs(spin) < 1) spin = 0;
      tilt += (vx * 1.5 - tilt) * 0.16;
      const rot = Math.max(-15, Math.min(15, tilt)) + spin;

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
      document.removeEventListener("pointerdown", onPointerDown);
    };
  }, []);

  return <div ref={ref} className="mascot-buddy" aria-hidden="true">
    <div ref={faceRef} className="mascot-buddy-face">
      <Image src="/palmy/mascot.webp" alt="" width={52} height={58} priority={false} />
    </div>
  </div>;
}
