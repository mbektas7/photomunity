import { LEGAL_UPDATED, legalDoc, legalIncomplete, type LegalDoc, type LegalOwner } from "@/lib/legal";
import { Link } from "@/i18n/navigation";

/** Gizlilik politikası / kullanım koşulları: bg üzerinde surface kart, okunabilir satır uzunluğu.
 *  owner: yönetim panelinden (GET /site-info) gelen, yoksa ortam değişkenlerine düşen sahip bilgisi. */
export function LegalPage({ doc, locale, owner }: { doc: LegalDoc; locale: string; owner: LegalOwner }) {
  const d = legalDoc(doc, locale, owner);
  const tr = locale === "tr";
  const date = new Date(LEGAL_UPDATED).toLocaleDateString(tr ? "tr-TR" : "en-GB", { day: "numeric", month: "long", year: "numeric" });
  const other = doc === "privacy" ? "/terms" : "/privacy";
  return (
    <div className="mx-auto max-w-[760px] px-4 pt-8 sm:px-6 sm:pt-12">
      <h1 className="text-[clamp(2rem,4.5vw,3rem)] font-bold leading-none tracking-[-0.04em]">{d.title}</h1>
      <p className="mt-3 text-ink-muted">{d.lead}</p>
      <p className="mt-2 text-sm text-ink-muted">{d.updated}: {date}</p>
      {legalIncomplete(owner) && (
        // Yayın öncesi uyarı: unvan ve iletişim adresi tanımlanmadan bu metin eksiktir.
        <p role="note" className="mt-6 rounded-box bg-danger/10 px-4 py-3 text-sm text-danger">
          {tr
            ? "Yayın öncesi: şirket unvanı, adres veya iletişim e-postası tanımlanmadı (Yönetim → Entegrasyonlar → Yasal ve iletişim)"
            : "Before launch: company name, address or contact email is not set (Admin → Integrations → Legal & contact)"}
        </p>
      )}
      <div className="mt-8 space-y-3">
        {d.sections.map((s) => (
          <section key={s.h} className="rounded-card bg-surface px-5 py-5 sm:px-6">
            <h2 className="text-[18px] font-bold leading-6">{s.h}</h2>
            {s.p.map((p, i) => (
              <p key={i} className="mt-2.5 leading-relaxed text-ink-muted">{p}</p>
            ))}
          </section>
        ))}
      </div>
      <p className="mt-6 flex flex-wrap gap-x-6 gap-y-2 text-sm">
        <Link href={other} className="font-semibold text-accent-text hover:underline">
          {legalDoc(doc === "privacy" ? "terms" : "privacy", locale, owner).title}
        </Link>
        <Link href="/support" className="font-semibold text-accent-text hover:underline">
          {tr ? "Yardım ve destek" : "Help & support"}
        </Link>
      </p>
    </div>
  );
}
