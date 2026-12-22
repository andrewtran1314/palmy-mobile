import { DocumentPage } from "@/components/documents";
import { sections, type Section } from "@/lib/copy";
import { metadataFor } from "@/lib/site";

type Props = { params: Promise<{ section: Section }> };
export const dynamicParams = false;
export function generateStaticParams() { return sections.map((section) => ({ section })); }
export async function generateMetadata({ params }: Props) { return metadataFor("en", (await params).section); }
export default async function Page({ params }: Props) {
  return <DocumentPage language="en" section={(await params).section} />;
}
