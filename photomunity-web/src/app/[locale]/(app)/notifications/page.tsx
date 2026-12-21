"use client";

import { useInfiniteQuery, useQueryClient } from "@tanstack/react-query";
import { Image as ImageIcon } from "lucide-react";
import clsx from "clsx";
import { useLocale, useTranslations } from "next-intl";
import { useCallback, useEffect, useRef } from "react";
import { Avatar } from "@/components/Avatar";
import { Link, useRouter } from "@/i18n/navigation";
import { api } from "@/lib/api";
import { buttonClass } from "@/lib/button-class";
import { useLoadMore, useLoginHref, useMe } from "@/lib/hooks";
import { relativeTime } from "@/lib/relative-time";
import type { AppNotification, NotificationPage } from "@/lib/types";

const CHANGE_FIELDS = ["title", "description", "rules", "submission_deadline", "voting_end", "results_at", "prizes"] as const;

/** contest_updated bildiriminde değişen alanlar (data.changed). */
function changedFields(n: AppNotification) {
  const raw = (n.data as unknown as { changed?: unknown }).changed;
  return Array.isArray(raw) ? raw.filter((f): f is (typeof CHANGE_FIELDS)[number] => (CHANGE_FIELDS as readonly string[]).includes(f)) : [];
}

function target(n: AppNotification) {
  // Yeni şikâyet (yalnız site yöneticilerine gider): yönetim panelindeki şikâyet kuyruğu
  if (n.type === "report_new") return "/admin/reports";
  // Mesaj isteği: istekler klasöründeki sohbete gider
  if (n.type === "message_request" && n.data.conversation_id) return `/messages/${n.data.conversation_id}?folder=requests`;
  // Grup daveti: bekleyen davetlerin listelendiği "Gruplar" sekmesi (kabul edilince grup açılır)
  if (n.type === "group_invite") return "/messages?folder=invites";
  // Cevapsız arama: aramanın yapıldığı sohbet (oradan geri aranabilir)
  if (n.type === "call_missed" && n.data.conversation_id) return `/messages/${n.data.conversation_id}`;
  if (n.type === "new_group_message" && n.data.group_id) return `/messages/groups/${n.data.group_id}`;
  // Yönetim duyurusu kendi uygulama içi yolunu taşır
  if (typeof n.data.link === "string" && n.data.link.startsWith("/")) return n.data.link;
  // Revizyon 7: tema, eleştiri, etkinlik ve çekim planı bildirimleri
  if (n.type === "theme_won" && n.data.theme_id) return `/themes/${n.data.theme_id}`;
  if (n.type === "critique_new" && (n.data.photo_id || n.photo)) return `/p/${n.data.photo_id ?? n.photo!.id}#critique-title`;
  if (n.type.startsWith("event_") && n.data.event_id) return `/events/${n.data.event_id}`;
  // plan_reminder, plan_weather, plan_join: /plans/{id} sahibine düzenlemeyi, katılımcıya paylaşılan görünümü açar
  if (n.type.startsWith("plan_") && n.data.plan_id) return `/plans/${n.data.plan_id}`;
  if (n.data.contest_id) return `/contests/${n.data.contest_id}`;
  if (n.data.community_slug) return `/c/${n.data.community_slug}`;
  if (n.photo) return `/p/${n.photo.id}`;
  if (n.actor) return `/u/${n.actor.username}`;
  return "/feed";
}

export default function NotificationsPage() {
  const t = useTranslations("notifications");
  const locale = useLocale();
  const router = useRouter();
  const qc = useQueryClient();
  const { data: me, isLoading } = useMe();
  const loginHref = useLoginHref();
  const marked = useRef(false);

  const q = useInfiniteQuery({
    queryKey: ["notifications", "list"],
    enabled: !!me,
    initialPageParam: null as string | null,
    queryFn: ({ pageParam }) => api<NotificationPage>(pageParam ? `notifications?before=${encodeURIComponent(pageParam)}` : "notifications"),
    getNextPageParam: (last) => last.next_cursor,
  });
  const { fetchNextPage, hasNextPage, isFetchingNextPage } = q;
  const loadMore = useCallback(() => !isFetchingNextPage && fetchNextPage(), [fetchNextPage, isFetchingNextPage]);
  const sentinel = useLoadMore(loadMore, !!hasNextPage);

  useEffect(() => {
    if (!isLoading && me === null) router.replace(loginHref);
  }, [me, isLoading, router, loginHref]);

  // Sayfa açıldığında okunmamışlar okundu sayılır; listede vurgu bu ziyaret boyunca kalır
  useEffect(() => {
    if (q.isSuccess && !marked.current && (q.data.pages[0]?.unread_count ?? 0) > 0) {
      marked.current = true;
      api("notifications/read", { method: "POST", body: {} }).then(() =>
        qc.setQueryData(["notifications", "unread"], { count: 0 }),
      );
    }
  }, [q.isSuccess, q.data, qc]);

  const items = q.data?.pages.flatMap((p) => p.items) ?? [];

  return (
    <div className="mx-auto max-w-[680px] px-4 pt-8 sm:pt-12">
      <h1 className="text-[clamp(2rem,4.5vw,3rem)] font-bold leading-none tracking-[-0.04em]">{t("title")}</h1>
      {q.isSuccess && items.length === 0 && <p className="mt-8 text-ink-muted">{t("empty")}</p>}
      <ul className="mt-8 divide-y divide-line overflow-hidden rounded-card bg-surface">
        {items.map((n) => (
          <li key={n.id}>
            <Link href={target(n)} className={clsx("flex items-center gap-3.5 py-3.5 pr-1", !n.read && "bg-accent/[0.06]")}>
              <span className="relative pl-4">
                {!n.read && <span aria-hidden className="absolute left-1.5 top-1/2 h-1.5 w-1.5 -translate-y-1/2 rounded-full bg-accent" />}
                {n.actor ? (
                  <Avatar name={n.actor.display_name} url={n.actor.avatar_url} size={40} />
                ) : (
                  <span className="inline-flex h-10 w-10 items-center justify-center rounded-full bg-ink text-surface" aria-hidden>
                    <ImageIcon className="h-[18px] w-[18px]" />
                  </span>
                )}
              </span>
              <span className="min-w-0 flex-1">
                <span className="block text-[15px] leading-snug">{n.text}</span>
                {n.type === "contest_updated" && changedFields(n).length > 0 && (
                  <span className="mt-0.5 block text-[14px] text-ink-muted">
                    {t("changed", { fields: changedFields(n).map((f) => t(`field_${f}`)).join(", ") })}
                  </span>
                )}
                {n.type === "message_request" && n.data.preview && (
                  <span className="mt-0.5 block truncate text-[14px] text-ink-muted">“{n.data.preview}”</span>
                )}
                <span className="mt-0.5 block text-[13px] text-ink-muted">{relativeTime(n.created_at, locale)}</span>
              </span>
              {n.type === "message_request" && n.data.conversation_id && (
                // Satırın tamamı bağlantı; bu yalnızca görsel düğme
                <span className={buttonClass("primary", "mr-3 h-9 min-h-9 shrink-0 px-4 text-[14px]")}>{t("view")}</span>
              )}
              {n.photo?.thumb_url && (
                // eslint-disable-next-line @next/next/no-img-element
                <img src={n.photo.thumb_url} alt="" className="h-12 w-12 shrink-0 object-cover" />
              )}
            </Link>
          </li>
        ))}
      </ul>
      <div ref={sentinel} className="h-px" />
    </div>
  );
}
