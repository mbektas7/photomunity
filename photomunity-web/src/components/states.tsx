"use client";

import clsx from "clsx";
import { useTranslations } from "next-intl";
import { Link } from "@/i18n/navigation";
import { ApiError } from "@/lib/api";
import { Button, buttonClass } from "./ui";

/** Hatanın gösterilecek metni: API'nin yerelleştirilmiş mesajı, yoksa verilen yedek metin. */
export function errorText(error: unknown, fallback: string) {
  return error instanceof ApiError && error.message ? error.message : fallback;
}

/** Yükleme hatası + "Tekrar dene" (akışlar, sonraki sayfa). */
export function LoadError({ onRetry, busy, error, className }: { onRetry: () => void; busy?: boolean; error?: unknown; className?: string }) {
  const t = useTranslations("ui");
  return (
    <div role="alert" className={clsx("flex flex-wrap items-center justify-between gap-3 rounded-box bg-danger/10 px-4 py-3 text-[15px] text-danger", className)}>
      <span>{errorText(error, t("load_error"))}</span>
      <Button type="button" variant="secondary" busy={busy} onClick={onRetry}>
        {t("retry")}
      </Button>
    </div>
  );
}

/** İlk yüklemede yer tutucu: akış kartları ya da fotoğraf duvarı (kırpma yok; yalnızca gri kutular). */
export function LoadingSkeleton({ variant }: { variant: "cards" | "wall" }) {
  const t = useTranslations("ui");
  return (
    <div aria-busy role="status" className={variant === "cards" ? "flex flex-col gap-[18px]" : "grid grid-cols-2 gap-1.5 sm:grid-cols-3 lg:grid-cols-4"}>
      <span className="sr-only">{t("loading")}</span>
      {variant === "cards"
        ? [0, 1].map((i) => (
            <div key={i} className="animate-pulse rounded-card bg-surface p-4">
              <div className="flex items-center gap-3">
                <div className="h-10 w-10 rounded-full bg-surface-2" />
                <div className="h-3.5 w-40 rounded-pill bg-surface-2" />
              </div>
              <div className="mt-4 aspect-[4/3] rounded-box bg-surface-2" />
            </div>
          ))
        : Array.from({ length: 8 }, (_, i) => <div key={i} className="aspect-[4/3] animate-pulse bg-surface" />)}
    </div>
  );
}

/** Bulunamadı: başlık + kısa açıklama + Keşfet'e dönüş. */
export function NotFoundState({ title, body }: { title: string; body?: string }) {
  const t = useTranslations("ui");
  return (
    <div className="mx-auto max-w-[680px] px-4 py-20">
      <div className="rounded-card bg-surface px-6 py-12">
        <h1 className="text-title">{title}</h1>
        <p className="mt-2 max-w-[48ch] text-ink-muted">{body ?? t("not_found_body")}</p>
        <div className="mt-6">
          <Link href="/explore" className={buttonClass("primary")}>
            {t("go_explore")}
          </Link>
        </div>
      </div>
    </div>
  );
}
