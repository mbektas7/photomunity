"use client";

import { useMutation, useQueryClient } from "@tanstack/react-query";
import { useTranslations } from "next-intl";
import { useSearchParams } from "next/navigation";
import { Suspense, useEffect, useRef } from "react";
import { AuthHeading } from "@/components/AuthForms";
import { Notice, buttonClass } from "@/components/ui";
import { Link } from "@/i18n/navigation";
import { api } from "@/lib/api";

/** Haftalık özet e-postasındaki tek tıkla çıkış bağlantısı. Oturum gerekmez. */
function Unsubscribe() {
  const t = useTranslations("unsubscribe");
  const token = useSearchParams().get("token") ?? "";
  const qc = useQueryClient();
  const started = useRef(false);
  const run = useMutation({
    mutationFn: () => api("email/unsubscribe", { method: "POST", body: { token } }),
    onSuccess: () => qc.invalidateQueries({ queryKey: ["notification-settings"] }),
  });

  useEffect(() => {
    if (token && !started.current) {
      started.current = true;
      run.mutate();
    }
  }, [token, run]);

  if (run.isSuccess) {
    return (
      <>
        <Notice tone="success">{t("done")}</Notice>
        <p className="mt-4 text-[15px] text-ink-muted">{t("done_body")}</p>
        <div className="mt-6 flex flex-col gap-3">
          <Link href="/settings#notifications" className={buttonClass("secondary", "h-12 w-full text-base")}>
            {t("manage")}
          </Link>
          <Link href="/" className={buttonClass("ghost", "h-12 w-full text-base")}>
            {t("home")}
          </Link>
        </div>
      </>
    );
  }
  if (run.isError || !token) {
    return (
      <>
        <Notice tone="error">{t("invalid")}</Notice>
        <p className="mt-4 text-[15px] text-ink-muted">{t("invalid_body")}</p>
        <Link href="/settings#notifications" className={buttonClass("secondary", "mt-6 h-12 w-full text-base")}>
          {t("manage")}
        </Link>
      </>
    );
  }
  return (
    <p className="text-ink-muted" role="status" aria-busy>
      {t("working")}
    </p>
  );
}

export default function UnsubscribePage() {
  const t = useTranslations("unsubscribe");
  return (
    <>
      <AuthHeading title={t("title")} />
      <Suspense>
        <Unsubscribe />
      </Suspense>
    </>
  );
}
