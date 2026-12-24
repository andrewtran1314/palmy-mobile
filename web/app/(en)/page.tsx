import { Landing } from "@/components/landing";
import { jsonLd, metadataFor } from "@/lib/site";

export const metadata = metadataFor("en");
export default function Page() {
  return <>
    <script type="application/ld+json"
      dangerouslySetInnerHTML={{ __html: JSON.stringify(jsonLd("en")) }} />
    <Landing language="en" />
  </>;
}
