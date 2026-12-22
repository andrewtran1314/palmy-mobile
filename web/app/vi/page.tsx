import { Landing } from "@/components/landing";
import { metadataFor } from "@/lib/site";

export const metadata = metadataFor("vi");
export default function Page() { return <Landing language="vi" />; }
