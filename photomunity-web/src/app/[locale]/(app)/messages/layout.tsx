"use client";

import clsx from "clsx";
import { AlertCircle, ArrowLeft, SquarePen, UsersRound, X } from "lucide-react";
import { useTranslations } from "next-intl";
import { useParams, useSearchParams } from "next/navigation";
import { Suspense, useEffect, useState } from "react";
import { GroupInvites } from "@/components/groups";
import { ConversationList, InboxList, useMessageUnread } from "@/components/messages";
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
  // Tek liste (sohbetler + gruplar). İstekler ve grup davetleri ayrı görünümde açılır.
  // Eski "?folder=groups" / "?folder=inbox" bağlantıları tek listeye düşer.
  const view: "all" | "requests" | "invites" = folderParam === "requests" ? "requests" : folderParam === "invites" ? "invites" : "all";
  const [toast, setToast] = useState<string | null>(null);
  const { data: me, isLoading } = useMe();
  const unread = useMessageUnread(!!me);
  const atRoot = pathname === "/messages";
  // Liste yalnızca istemcide çizilir: oturum bilgisi sunucuda yok, hidrasyon sırasında önbellekte olabilir (uyuşmazlık olmasın)
  const [mounted, setMounted] = useState(false);
  useEffect(() => setMounted(true), []);
  const user = mounted ? me : undefined;

  useEffect(() => {
    if (!isLoading && me === null) router.replace(`/login?next=${encodeURIComponent(pathname)}`);
  }, [me, isLoading, router, pathname]);

  // Açık olduğum gruptan çıkarıldıysam ya da grup silindiyse grup listesine dön ve uyar
  useEffect(() => {
    const onGone = (e: Event) => {
      const { groupId, reason } = (e as CustomEvent<GroupGoneDetail>).detail;
      if (!window.location.pathname.includes(`/messages/groups/${groupId}`)) return;
      setToast(reason === "deleted" ? tg("gone_deleted") : tg("gone_removed"));
      router.replace("/messages");
    };
    window.addEventListener(GROUP_GONE_EVENT, onGone);
    return () => window.removeEventListener(GROUP_GONE_EVENT, onGone);
  }, [router, tg]);

  useEffect(() => {
    if (!toast) return;
    const id = setTimeout(() => setToast(null), 6000);
    return () => clearTimeout(id);
  }, [toast]);

  return (
    <div data-fullbleed className="mx-auto grid h-[calc(100dvh-4rem-4.5rem)] max-w-[1200px] gap-4 px-0 pb-3 md:h-[calc(100dvh-5rem)] lg:grid-cols-[360px_minmax(0,1fr)] lg:px-6">
      <aside className={clsx("flex min-h-0 flex-col overflow-hidden lg:rounded-card lg:bg-surface", !atRoot && "hidden lg:flex")}>
        {view === "all" ? (
          <div className="flex items-center gap-2 px-4 pb-3 pt-6">
            <h1 className="flex min-w-0 flex-1 items-center gap-3 text-title">{t("title")} <HowItWorks module="messages" /></h1>
            <Link href="/messages/new" aria-label={t("new_message")} title={t("new_message")}
              className="inline-flex h-11 w-11 shrink-0 items-center justify-center rounded-full text-ink hover:bg-surface-2">
              <SquarePen className="h-5 w-5" strokeWidth={1.9} aria-hidden />
            </Link>
            <Link href="/messages/groups/new" aria-label={tg("new_group")} title={tg("new_group")}
              className="inline-flex h-11 w-11 shrink-0 items-center justify-center rounded-full text-ink hover:bg-surface-2">
              <UsersRound className="h-5 w-5" strokeWidth={1.9} aria-hidden />
            </Link>
          </div>
        ) : (
          <div className="flex items-center gap-2 px-2 pb-2 pt-5">
            <Link href="/messages" aria-label={t("back_to_messages")} className="inline-flex h-11 w-11 shrink-0 items-center justify-center rounded-full hover:bg-surface-2">
              <ArrowLeft className="h-5 w-5" strokeWidth={1.8} aria-hidden />
            </Link>
            <h1 className="min-w-0 flex-1 truncate text-[19px] font-bold">{view === "requests" ? t("requests") : tg("invites_heading")}</h1>
          </div>
        )}
        <div className="min-h-0 flex-1 overflow-y-auto">
          {user && view === "all" && <InboxList meId={user.id} activeId={params.id ?? params.gid} unreadRequests={unread.data?.requests ?? 0} />}
          {user && view === "requests" && <ConversationList folder="requests" meId={user.id} activeId={params.id} />}
          {user && view === "invites" && <GroupInvites />}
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
