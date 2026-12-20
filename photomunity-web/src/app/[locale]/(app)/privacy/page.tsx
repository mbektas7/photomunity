import type { Metadata } from "next";
import { setRequestLocale } from "next-intl/server";
import { LegalPage } from "@/components/LegalPage";
import { legalDoc } from "@/lib/legal";
import { getLegalOwner } from "@/lib/site-info";

// Panelden girilen unvan/adres/e-posta en geç 5 dakikada yansır (yeniden derleme gerekmez)
export const revalidate = 300;

export async function generateMetadata({ params }: { params: Promise<{ locale: string }> }): Promise<Metadata> {
  const { locale } = await params;
  const d = legalDoc("privacy", locale);
  return { title: d.title, description: d.lead };
}

export default async function Page({ params }: { params: Promise<{ locale: string }> }) {
  const { locale } = await params;
  setRequestLocale(locale);
  return <LegalPage doc="privacy" locale={locale} owner={await getLegalOwner(locale)} />;
}
