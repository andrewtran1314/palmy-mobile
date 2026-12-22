import type { ReactNode } from "react";
import { RootDocument } from "@/components/shell";

export default function Layout({ children }: { children: ReactNode }) {
  return <RootDocument language="en">{children}</RootDocument>;
}
