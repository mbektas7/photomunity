"use client";

import clsx from "clsx";
import { AlertCircle, X } from "lucide-react";
import { useTranslations } from "next-intl";
import { useParams, useSearchParams } from "next/navigation";
import { Suspense, useEffect, useState } from "react";
import { GroupList } from "@/components/groups";
import { ConversationList, RequestsBanner, useMessageUnread } from "@/components/messages";
import { Link, usePathname, useRouter } from "@/i18n/navigation";
import { useMe } from "@/lib/hooks";
import { HowItWorks } from "@/components/intro";
import { GROUP_GONE_EVENT, type GroupGoneDetail } from "@/lib/realtime";

/** İki panelli düzen: masaüstünde liste solda, sohbet sağda; mobilde ikisi ayrı ekran. */
export default function MessagesLayout({ children }: { children: React.ReactNode }) {
  return (
    <Suspense>
      <Shell>{children}</Shell>
    </Suspense>
  );
}

function Shell({ children }: { children: React.ReactNode }) {
  const t = useTranslations("messages");
  const tg = useTranslations("groups");
  const pathname = usePathname();
  const router = useRouter();
  const params = useParams<{ id?: string; gid?: string }>();
  const folderParam = useSearchParams().get("folder");
  // Grup ekranındayken liste varsayılan olarak "Gruplar" sekmesini gösterir
  const folder: "inbox" | "requests" | "groups" =
    folderParam === "requests" ? "requests" : folderParam === "groups" || (!folderParam && pathname.startsWith("/messages/groups")) ? "groups" : "inbox";
  const [toast, setToast] = useState<string | null>(null);
  const { data: me, isLoading } = useMe();
  const unread = useMessageUnread(!!me);
  const atRoot = pathname === "/messages";

  useEffect(() => {
    if (!isLoading && !me) router.replace(`/login?next=${encodeURIComponent(pathname)}`);
  }, [me, isLoading, router, pathname]);

  // Açık olduğum gruptan çıkarıldıysam ya da grup silindiyse grup listesine dön ve uyar
  useEffect(() => {
    const onGone = (e: Event) => {
      const { groupId, reason } = (e as CustomEvent<GroupGoneDetail>).detail;
      if (!window.location.pathname.includes(`/messages/groups/${groupId}`)) return;
      setToast(reason === "deleted" ? tg("gone_deleted") : tg("gone_removed"));
      router.replace("/messages?folder=groups");
    };
    window.addEventListener(GROUP_GONE_EVENT, onGone);
    return () => window.removeEventListener(GROUP_GONE_EVENT, onGone);
  }, [router, tg]);

  useEffect(() => {
    if (!toast) return;
    const id = setTimeout(() => setToast(null), 6000);
    return () => clearTimeout(id);
  }, [toast]);

  const groupBadge = (unread.data?.groups ?? 0) + (unread.data?.group_invites ?? 0);

  return (
    <div data-fullbleed className="mx-auto grid h-[calc(100dvh-4rem-4.5rem)] max-w-[1200px] gap-4 px-0 pb-3 md:h-[calc(100dvh-5rem)] lg:grid-cols-[360px_minmax(0,1fr)] lg:px-6">
      <aside className={clsx("flex min-h-0 flex-col overflow-hidden lg:rounded-card lg:bg-surface", !atRoot && "hidden lg:flex")}>
        <div className="px-4 pb-3 pt-6">
          <h1 className="flex items-center gap-3 text-title">{t("title")} <HowItWorks module="messages" /></h1>
          <div className="mt-4 flex gap-1">
            {(["inbox", "requests", "groups"] as const).map((f) => (
              <Link
                key={f}
                href={f === "inbox" ? `${pathname}?folder=inbox` : `${pathname}?folder=${f}`}
                aria-current={folder === f ? "page" : undefined}
                className={clsx("flex h-11 items-center gap-1.5 rounded-pill px-4 text-[14.5px] font-semibold", folder === f ? "bg-accent-tint text-accent-text" : "text-ink-muted hover:text-ink")}
              >
                {t(f)}
                {f === "requests" && (unread.data?.requests ?? 0) > 0 && (
                  <span className={clsx("rounded-full px-1.5 text-[11px] font-semibold", "bg-accent text-accent-ink")}>{unread.data?.requests}</span>
                )}
                {f === "groups" && groupBadge > 0 && (
                  <span className="rounded-full bg-accent px-1.5 text-[11px] font-semibold text-accent-ink">{groupBadge}</span>
                )}
              </Link>
            ))}
          </div>
        </div>
        <div className="min-h-0 flex-1 overflow-y-auto">
          {me && folder === "inbox" && <RequestsBanner unreadRequests={unread.data?.requests ?? 0} />}
          {me && folder !== "groups" && <ConversationList folder={folder} meId={me.id} activeId={params.id} />}
          {me && folder === "groups" && <GroupList meId={me.id} activeId={params.gid} />}
        </div>
      </aside>
      <section className={clsx("min-h-0 overflow-hidden bg-bg lg:rounded-card", atRoot && "hidden lg:block")}>{children}</section>
      {toast && (
        <div role="alert" className="fixed inset-x-4 bottom-24 z-50 mx-auto flex max-w-sm items-center gap-2 rounded-box bg-ink px-4 py-3 text-[14.5px] text-bg shadow-float">
          <AlertCircle className="h-4 w-4 shrink-0" strokeWidth={2} aria-hidden />
          <span className="min-w-0 flex-1">{toast}</span>
          <button type="button" onClick={() => setToast(null)} aria-label={t("close")} className="inline-flex h-8 w-8 shrink-0 items-center justify-center rounded-full hover:bg-white/10">
            <X className="h-4 w-4" />
          </button>
        </div>
      )}
    </div>
  );
}
