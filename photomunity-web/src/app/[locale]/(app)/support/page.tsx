import type { Metadata } from "next";
import { Mail } from "lucide-react";
import { getTranslations, setRequestLocale } from "next-intl/server";
import { Link } from "@/i18n/navigation";
import { buttonClass } from "@/lib/button-class";
import { getLegalOwner } from "@/lib/site-info";

// Destek e-postası yönetim panelinden (GET /site-info) gelir; değişiklik en geç 5 dakikada yansır
export const revalidate = 300;

const FAQ = ["delete", "report", "block", "messages", "privacy", "contests", "password"] as const;

export async function generateMetadata({ params }: { params: Promise<{ locale: string }> }): Promise<Metadata> {
  const { locale } = await params;
  const t = await getTranslations({ locale, namespace: "support" });
  return { title: t("title"), description: t("lead") };
}

/** Yardım ve destek: giriş yapmamış ziyaretçilere de açık (App Store destek adresi). LegalPage ile aynı görünüm. */
export default async function SupportPage({ params }: { params: Promise<{ locale: string }> }) {
  const { locale } = await params;
  setRequestLocale(locale);
  const t = await getTranslations({ locale, namespace: "support" });
  const { supportEmail } = await getLegalOwner(locale);
  return (
    <div className="mx-auto max-w-[760px] px-4 pt-8 sm:px-6 sm:pt-12">
      <h1 className="text-[clamp(2rem,4.5vw,3rem)] font-bold leading-none tracking-[-0.04em]">{t("title")}</h1>
      <p className="mt-3 text-ink-muted">{t("lead")}</p>

      <section aria-labelledby="support-contact" className="mt-8 rounded-card bg-surface px-5 py-5 sm:px-6">
        <h2 id="support-contact" className="text-[18px] font-bold leading-6">{t("contact_title")}</h2>
        <p className="mt-2.5 leading-relaxed text-ink-muted">{t("contact_body")}</p>
        {supportEmail ? (
          <a
            href={`mailto:${supportEmail}`}
            className={buttonClass("primary", "mt-4 gap-2 break-all")}
          >
            <Mail className="h-4 w-4" aria-hidden /> {supportEmail}
          </a>
        ) : (
          <p role="note" className="mt-4 rounded-box bg-danger/10 px-4 py-3 text-sm text-danger">{t("contact_missing")}</p>
        )}
      </section>

      <h2 className="mt-10 text-[22px] font-bold tracking-[-0.02em]">{t("faq_title")}</h2>
      <div className="mt-4 space-y-3">
        {FAQ.map((k) => (
          <section key={k} className="rounded-card bg-surface px-5 py-5 sm:px-6">
            <h3 className="text-[18px] font-bold leading-6">{t(`faq.${k}_q`)}</h3>
            <p className="mt-2.5 leading-relaxed text-ink-muted">{t(`faq.${k}_a`)}</p>
          </section>
        ))}
      </div>

      <section aria-labelledby="support-legal" className="mt-3 rounded-card bg-surface px-5 py-5 sm:px-6">
        <h2 id="support-legal" className="text-[18px] font-bold leading-6">{t("legal_title")}</h2>
        <p className="mt-2.5 flex flex-wrap gap-x-6 gap-y-2">
          <Link href="/privacy" className="font-semibold text-accent-text hover:underline">{t("privacy")}</Link>
          <Link href="/terms" className="font-semibold text-accent-text hover:underline">{t("terms")}</Link>
        </p>
      </section>
    </div>
  );
}
