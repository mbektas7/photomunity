import { CallProvider } from "@/components/calls";
import { Header, MobileTabBar } from "@/components/Shell";
import { RealtimeBridge } from "@/lib/realtime";

export default function AppLayout({ children }: { children: React.ReactNode }) {
  return (
    // Arama katmanı: gelen arama her sayfada çalar, görüşme sayfa değişince sürer
    <CallProvider>
      <Header />
      <RealtimeBridge />
      <main className="pb-28 md:pb-16 [&:has([data-fullbleed])]:pb-0">{children}</main>
      <MobileTabBar />
    </CallProvider>
  );
}
