"use client";

import { useEffect, useRef, useState } from "react";

const viewportEvent = "palmy:showcase-viewport";
const initialViewport = { visible: false, entered: false, step: 0 };
const clamp = (value: number) => Math.min(1, Math.max(0, value));

export function useShowcaseViewport() {
  const scene = useRef<HTMLDivElement>(null);
  const [viewport, setViewport] = useState(initialViewport);
  useEffect(() => {
    const node = scene.current;
    if (!node) return;
    const update = () => setViewport({
      visible: node.hasAttribute("data-scroll-active"),
      entered: node.hasAttribute("data-scroll-entered"),
      step: Number(node.dataset.scrollStep ?? 0),
    });
    node.addEventListener(viewportEvent, update);
    update();
    return () => node.removeEventListener(viewportEvent, update);
  }, []);
  return { scene, viewport };
}

export function ScrollShowcase() {
  useEffect(() => {
    if (!("IntersectionObserver" in window)) return;
    const scenes = [...document.querySelectorAll<HTMLElement>("[data-scroll-scene]")];
    const motion = window.matchMedia("(prefers-reduced-motion: reduce)");
    const active = new Set<HTMLElement>();
    const leaving = new Set<HTMLElement>();
    let frame = 0;

    function deactivate(node: HTMLElement) {
      if (node.hasAttribute("data-scroll-active")) {
        node.removeAttribute("data-scroll-active");
        node.dispatchEvent(new Event(viewportEvent));
      }
    }

    function paint() {
      frame = 0;
      const height = window.innerHeight;
      // Read the untransformed anchors together before writing to their presentation layers.
      const measurements = [...active].map((node) => ({ node, rect: node.getBoundingClientRect() }));
      for (const node of leaving) deactivate(node);
      leaving.clear();
      for (const { node, rect } of measurements) {
        if (rect.bottom <= 0 || rect.top >= height) {
          deactivate(node);
          continue;
        }
        const distance = Math.min(height * .7, Math.max(rect.height, height * .43));
        const progress = clamp((height * .96 - rect.top) / distance);
        const ease = progress * progress * (3 - 2 * progress);
        const drift = 2 * clamp((rect.top + rect.height / 2) / height) - 1;
        const p = ease.toFixed(3);
        const d = drift.toFixed(3);
        if (node.style.getPropertyValue("--p") !== p) node.style.setProperty("--p", p);
        if (node.style.getPropertyValue("--drift") !== d) node.style.setProperty("--drift", d);

        let changed = !node.hasAttribute("data-scroll-active");
        if (changed) node.setAttribute("data-scroll-active", "");
        if (node.dataset.scrollScene === "capture") {
          const step = progress < .31 ? "0" : progress < .78 ? "1" : "2";
          if (node.dataset.scrollStep !== step) {
            node.dataset.scrollStep = step;
            changed = true;
          }
        } else if (node.hasAttribute("data-scroll-pending") && progress >= .46) {
          node.removeAttribute("data-scroll-pending");
          node.setAttribute("data-scroll-entered", "");
          changed = true;
        }
        if (changed) node.dispatchEvent(new Event(viewportEvent));
      }
    }

    function schedule() {
      if (!frame && !motion.matches && !document.hidden && (active.size || leaving.size)) {
        frame = window.requestAnimationFrame(paint);
      }
    }

    const observer = new IntersectionObserver((entries) => {
      for (const { target, isIntersecting } of entries) {
        const node = target as HTMLElement;
        if (isIntersecting) {
          active.add(node);
          leaving.delete(node);
        } else if (active.delete(node)) {
          leaving.add(node);
        }
      }
      schedule();
    });
    const resize = "ResizeObserver" in window ? new ResizeObserver(schedule) : undefined;
    function syncMotion() {
      observer.disconnect();
      resize?.disconnect();
      window.cancelAnimationFrame(frame);
      frame = 0;
      active.clear();
      leaving.clear();
      for (const node of scenes) {
        if (motion.matches || document.hidden) {
          node.removeAttribute("data-scroll-pending");
          node.style.removeProperty("--p");
          node.style.removeProperty("--drift");
          deactivate(node);
        } else {
          const kind = node.dataset.scrollScene;
          if ((kind === "meeting" || kind === "ask") && !node.hasAttribute("data-scroll-entered")) {
            node.setAttribute("data-scroll-pending", "");
          }
          observer.observe(node);
          resize?.observe(node);
        }
      }
    }
    syncMotion();
    motion.addEventListener("change", syncMotion);
    document.addEventListener("visibilitychange", syncMotion);
    window.addEventListener("scroll", schedule, { passive: true });
    window.addEventListener("resize", schedule);
    return () => {
      observer.disconnect();
      resize?.disconnect();
      window.cancelAnimationFrame(frame);
      motion.removeEventListener("change", syncMotion);
      document.removeEventListener("visibilitychange", syncMotion);
      window.removeEventListener("scroll", schedule);
      window.removeEventListener("resize", schedule);
      for (const node of scenes) {
        for (const attr of ["active", "entered", "pending", "step"]) node.removeAttribute(`data-scroll-${attr}`);
        node.style.removeProperty("--p");
        node.style.removeProperty("--drift");
      }
    };
  }, []);
  return null;
}
