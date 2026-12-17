"use client";

import { useQuery } from "@tanstack/react-query";
import clsx from "clsx";
import { BellOff, ChevronRight, Inbox, MessageCircle, UserPlus, Users } from "lucide-react";
import { useLocale, useTranslations } from "next-intl";
import { Link, usePathname } from "@/i18n/navigation";
import { api } from "@/lib/api";
import { relativeTime } from "@/lib/relative-time";
import { isSystem } from "@/lib/chat-cache";
import type { Conversation, Group, MessageUnread } from "@/lib/types";
import { Avatar } from "./Avatar";
import { isCallRecord, useCallHistoryText } from "./calls";
import { GroupAvatar, GroupPreview, useGroupInvites, useGroups, useSystemText } from "./groups";

export function useMessageUnread(enabled = true) {
  return useQuery({
    queryKey: ["messages-unread"],
    enabled,
    queryFn: () => api<MessageUnread>("messages/unread-count"),
    refetchInterval: 60_000,
  });
}

/** Menüdeki mesaj rozeti: birebir gelen kutusu + istekler + gruplar + bekleyen grup davetleri. */
export function unreadTotal(d: MessageUnread | undefined) {
  return (d?.inbox ?? 0) + (d?.requests ?? 0) + (d?.groups ?? 0) + (d?.group_invites ?? 0);
}

export function MessagesLink() {
  const t = useTranslations("nav");
  const pathname = usePathname();
  const { data } = useMessageUnread();
  const count = unreadTotal(data);
  return (
    <Link
      href="/messages"
      aria-current={pathname.startsWith("/messages") ? "page" : undefined}
      aria-label={count ? t("messages_unread", { count }) : t("messages")}
      className="relative inline-flex h-11 w-11 items-center justify-center rounded-full text-ink hover:bg-surface md:bg-surface md:hover:bg-surface-2"
    >
      <MessageCircle className="h-[21px] w-[21px]" strokeWidth={1.8} aria-hidden />
      {count > 0 && (
        <span className="tnum absolute -right-0.5 -top-0.5 inline-flex min-w-[20px] items-center justify-center rounded-full border-2 border-bg bg-accent px-1 text-[11px] font-bold leading-4 text-accent-ink">
          {count > 99 ? "99+" : count}
        </span>
      )}
    </Link>
  );
}

export function preview(
  c: Conversation,
  meId: string | undefined,
  t: (k: string) => string,
  callText?: (m: NonNullable<Conversation["last_message"]>) => string,
  systemText?: (m: NonNullable<Conversation["last_message"]>) => string,
) {
  const m = c.last_message;
  if (!m) return "";
  // Arama kaydı (sistem mesajı): "Cevapsız görüntülü arama", "Sesli arama · 3 dk"
  if (isCallRecord(m)) return callText ? callText(m) : "";
  // Diğer sistem mesajları: "Ayşe bir mesajı sabitledi"
  if (isSystem(m)) return systemText ? systemText(m) : "";
  const prefix = m.sender_id === meId ? `${t("you")}: ` : "";
  return prefix + (m.body ?? (m.photo || m.image ? `📷 ${t("photo")}` : m.gif ? "GIF" : m.location ? `📍 ${t("location")}` : t("removed")));
}

const rowClass = (active: boolean) => clsx("flex items-center gap-3 px-4 py-3 transition-colors hover:bg-surface-2", active && "bg-accent-tint");

function UnreadBadge({ count, muted, label }: { count: number; muted?: boolean; label: string }) {
  if (count <= 0) return null;
  return (
    <span className={clsx("tnum h-5 min-w-5 shrink-0 rounded-full px-1.5 text-center text-[11px] font-semibold leading-5", muted ? "bg-surface-2 text-ink-muted" : "bg-accent text-accent-ink")}>
      <span className="sr-only">{label}</span>
      <span aria-hidden>{count > 99 ? "99+" : count}</span>
    </span>
  );
}

/** Birebir sohbet satırı */
function ConversationRow({ c, meId, active, href }: { c: Conversation; meId?: string; active: boolean; href: string }) {
  const t = useTranslations("messages");
  const tg = useTranslations("groups");
  const locale = useLocale();
  const callText = useCallHistoryText(meId);
  const systemText = useSystemText(meId);
  return (
    <Link href={href} aria-current={active ? "page" : undefined} className={rowClass(active)}>
      <Avatar name={c.other.display_name} url={c.other.avatar_url} size={46} />
      <span className="min-w-0 flex-1">
        <span className="flex items-baseline justify-between gap-2">
          <span className={clsx("truncate text-[15px]", c.unread ? "font-semibold" : "font-medium")}>{c.other.display_name}</span>
          <span className="shrink-0 text-xs text-ink-muted">{relativeTime(c.last_message_at, locale)}</span>
        </span>
        <span className="flex items-center gap-2">
          <span className={clsx("min-w-0 flex-1 truncate text-sm", c.unread ? "text-ink" : "text-ink-muted")}>
            {c.status === "request" && !c.is_request_to_me ? `${t("pending")} · ` : ""}
            {preview(c, meId, t, callText, systemText)}
          </span>
          <UnreadBadge count={c.unread} label={tg("unread_sr", { count: c.unread })} />
        </span>
      </span>
    </Link>
  );
}

/** Grup satırı: grup fotoğrafı/baş harfler + grup simgesi, üye sayısı, sessiz simgesi */
function GroupRow({ g, meId, active }: { g: Group; meId?: string; active: boolean }) {
  const tg = useTranslations("groups");
  const locale = useLocale();
  return (
    <Link href={`/messages/groups/${g.id}`} aria-current={active ? "page" : undefined} className={rowClass(active)}>
      <span className="relative shrink-0">
        <GroupAvatar group={g} size={46} />
        <span aria-hidden className="absolute -bottom-1 -right-1 inline-flex h-5 w-5 items-center justify-center rounded-full border-2 border-surface bg-surface-2 text-ink-muted">
          <Users className="h-3 w-3" strokeWidth={2.2} />
        </span>
      </span>
      <span className="min-w-0 flex-1">
        <span className="flex items-baseline justify-between gap-2">
          <span className={clsx("flex min-w-0 items-center gap-1.5 text-[15px]", g.unread ? "font-semibold" : "font-medium")}>
            <span className="sr-only">{tg("group_sr")}: </span>
            <span className="truncate">{g.name}</span>
            {g.muted && <BellOff className="h-3.5 w-3.5 shrink-0 text-ink-muted" aria-label={tg("muted")} />}
            <span className="shrink-0 text-[12px] font-normal text-ink-muted">· {tg("member_count", { count: g.member_count })}</span>
          </span>
          <span className="shrink-0 text-xs text-ink-muted">{relativeTime(g.last_message_at, locale)}</span>
        </span>
        <span className="flex items-center gap-2">
          <span className={clsx("min-w-0 flex-1 truncate text-sm", g.unread ? "text-ink" : "text-ink-muted")}>
            <GroupPreview g={g} meId={meId} />
          </span>
          <UnreadBadge count={g.unread} muted={g.muted} label={tg("unread_sr", { count: g.unread })} />
        </span>
      </span>
    </Link>
  );
}

/** Mesaj istekleri listesi (İstekler görünümü) */
export function ConversationList({ folder, meId, activeId }: { folder: "inbox" | "requests"; meId?: string; activeId?: string }) {
  const t = useTranslations("messages");
  const q = useConversations(folder);
  if (q.isSuccess && q.data.length === 0) {
    return <p className="px-4 py-10 text-[15px] text-ink-muted">{folder === "requests" ? t("no_requests") : t("empty")}</p>;
  }
  return (
    <ul aria-busy={q.isLoading}>
      {q.data?.map((c) => (
        <li key={c.id}>
          <ConversationRow c={c} meId={meId} active={activeId === c.id} href={folder === "requests" ? `/messages/${c.id}?folder=requests` : `/messages/${c.id}`} />
        </li>
      ))}
    </ul>
  );
}

function useConversations(folder: "inbox" | "requests", enabled = true) {
  return useQuery({
    queryKey: ["conversations", folder],
    enabled,
    queryFn: () => api<Conversation[]>(`conversations?folder=${folder}`),
    refetchInterval: 30_000,
  });
}

/** Liste başındaki küçük giriş satırı: "İstekler (2)", "Grup davetleri (1)" */
function EntryRow({ href, icon, label, unread, unreadLabel }: { href: string; icon: React.ReactNode; label: string; unread: number; unreadLabel: string }) {
  return (
    <Link href={href} className="flex min-h-11 items-center gap-3 px-4 py-2 text-[14.5px] font-semibold transition-colors hover:bg-surface-2">
      <span aria-hidden className="inline-flex h-8 w-8 shrink-0 items-center justify-center rounded-full bg-accent-tint text-accent-text">{icon}</span>
      <span className="min-w-0 flex-1 truncate">{label}</span>
      <UnreadBadge count={unread} label={unreadLabel} />
      <ChevronRight className="h-4 w-4 shrink-0 text-ink-muted" aria-hidden />
    </Link>
  );
}

type Item = { kind: "dm"; at: string; c: Conversation } | { kind: "group"; at: string; g: Group };

/**
 * Tek liste: birebir sohbetler ve gruplar son etkinliğe göre sıralı. Mesaj istekleri ve grup davetleri
 * en üstte küçük giriş satırlarıyla açılır.
 */
export function InboxList({ meId, activeId, unreadRequests }: { meId?: string; activeId?: string; unreadRequests: number }) {
  const t = useTranslations("messages");
  const tg = useTranslations("groups");
  const dms = useConversations("inbox");
  const requests = useConversations("requests");
  const groups = useGroups();
  const invites = useGroupInvites();
  const items: Item[] = [
    ...(dms.data ?? []).map((c): Item => ({ kind: "dm", at: c.last_message_at, c })),
    ...(groups.data ?? []).map((g): Item => ({ kind: "group", at: g.last_message_at, g })),
  ].sort((a, b) => new Date(b.at).getTime() - new Date(a.at).getTime());
  const reqCount = requests.data?.length ?? 0;
  const invCount = invites.data?.length ?? 0;
  const loaded = dms.isSuccess && groups.isSuccess;
  return (
    <div>
      {(reqCount > 0 || invCount > 0) && (
        <div className="border-b border-line pb-1">
          {reqCount > 0 && (
            <EntryRow href="/messages?folder=requests" icon={<Inbox className="h-4 w-4" strokeWidth={2} />}
              label={t("requests_entry", { count: reqCount })} unread={unreadRequests} unreadLabel={tg("unread_sr", { count: unreadRequests })} />
          )}
          {invCount > 0 && (
            <EntryRow href="/messages?folder=invites" icon={<UserPlus className="h-4 w-4" strokeWidth={2} />}
              label={tg("invites_title", { count: invCount })} unread={invCount} unreadLabel={tg("invites_sr", { count: invCount })} />
          )}
        </div>
      )}
      {loaded && items.length === 0 && <p className="px-4 py-10 text-[15px] text-ink-muted">{t("empty")}</p>}
      <ul aria-busy={!loaded}>
        {items.map((it) =>
          it.kind === "dm" ? (
            <li key={`c-${it.c.id}`}><ConversationRow c={it.c} meId={meId} active={activeId === it.c.id} href={`/messages/${it.c.id}`} /></li>
          ) : (
            <li key={`g-${it.g.id}`}><GroupRow g={it.g} meId={meId} active={activeId === it.g.id} /></li>
          ),
        )}
      </ul>
    </div>
  );
}
