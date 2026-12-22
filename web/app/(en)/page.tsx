import { Landing } from "@/components/landing";
import { metadataFor } from "@/lib/site";

export const metadata = metadataFor("en");
export default function Page() { return <Landing language="en" />; }
