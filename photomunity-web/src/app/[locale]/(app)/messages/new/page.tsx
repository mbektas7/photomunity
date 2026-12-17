"use client";

import { useQuery } from "@tanstack/react-query";
import { useTranslations } from "next-intl";
import { useSearchParams } from "next/navigation";
import { Suspense, useEffect, useId, useState } from "react";
import { Search } from "lucide-react";
import { Avatar } from "@/components/Avatar";
import { Header } from "@/components/groups";
import { Thread } from "@/components/Thread";
import { Notice } from "@/components/ui";
import { useRouter } from "@/i18n/navigation";
import { ApiError, api } from "@/lib/api";
import { useMe } from "@/lib/hooks";
import type { Conversation, Profile, UserCard } from "@/lib/types";

export default function NewMessagePage() {
  return (
    <Suspense>
      <NewMessage />
    </Suspense>
  );
}

function NewMessage() {
  const t = useTranslations("messages");
  const params = useSearchParams();
  const to = params.get("to") ?? "";
  // ?license=<fotoğraf id>: "Lisans iste" — ilk mesaj taslağı hazır gelir
  const license = params.get("license");
  const draft = license ? licenseDraft(t("license_request", { url: `${typeof window === "undefined" ? "" : window.location.origin}/p/${license}` })) : "";
  const router = useRouter();
  const { data: me } = useMe();
  const profile = useQuery({ queryKey: ["profile", to], enabled: !!to, queryFn: () => api<Profile>(`users/${to}`) });
  const existing = useQuery({ queryKey: ["conversation-with", to], enabled: !!to && !!me, queryFn: () => api<Conversation | null>(`conversations/with/${to}`) });

  useEffect(() => {
    if (existing.data) router.replace(license ? `/messages/${existing.data.id}?license=${encodeURIComponent(license)}` : `/messages/${existing.data.id}`);
  }, [existing.data, router, license]);

  // "Yeni mesaj" düğmesiyle (kişi seçilmeden) gelindi: önce kişi seçilir
  if (!to) return <PersonPicker />;
  if (profile.error) return <div className="p-6"><Notice tone="error">{profile.error instanceof ApiError && profile.error.message ? profile.error.message : t("error")}</Notice></div>;
  if (!me || !profile.data || existing.isLoading || existing.data) return <div className="h-full" aria-busy />;
  if (!profile.data.is_public) return <div className="p-6"><Notice>{t("private_cannot")}</Notice></div>;
  return <Thread conversation={null} other={profile.data} meId={me.id} initialText={draft} />;
}

const licenseDraft = (s: string) => s.slice(0, 2000);

/** Yeni mesaj: kullanıcı adı ya da ada göre kişi ara, seçince o kişiyle sohbete (varsa mevcut sohbete) geç. */
function PersonPicker() {
  const t = useTranslations("messages");
  const tg = useTranslations("groups");
  const router = useRouter();
  const id = useId();
  const [text, setText] = useState("");
  const [query, setQuery] = useState("");
  useEffect(() => {
    const h = setTimeout(() => setQuery(text.trim().replace(/^@/, "")), 250);
    return () => clearTimeout(h);
  }, [text]);
  const res = useQuery({
    queryKey: ["user-search", query],
    enabled: query.length >= 1,
    queryFn: () => api<UserCard[]>(`users/search?q=${encodeURIComponent(query)}&limit=12`),
    staleTime: 30_000,
  });
  const results = res.data ?? [];
  return (
    <div className="flex h-full flex-col">
      <Header title={t("new_message")} back="/messages" />
      <div className="flex min-h-0 flex-1 flex-col gap-3 overflow-y-auto px-4 py-4">
        <label htmlFor={id} className="text-[14px] font-semibold">{t("new_message_to")}</label>
        <div className="flex h-11 items-center gap-2 rounded-box border border-ring-idle bg-surface px-3.5 focus-within:border-accent">
          <Search className="h-4 w-4 shrink-0 text-ink-muted" aria-hidden />
          <input id={id} value={text} onChange={(e) => setText(e.target.value)} placeholder={tg("search_people")} autoComplete="off" autoFocus maxLength={50}
            className="min-w-0 flex-1 bg-transparent text-[15px] outline-none placeholder:text-ink-muted focus-visible:outline-none" />
        </div>
        {query && (
          <ul className="overflow-hidden rounded-box bg-surface" aria-busy={res.isFetching} aria-label={tg("search_results")}>
            {res.isSuccess && results.length === 0 && <li className="px-4 py-3 text-[14px] text-ink-muted">{tg("no_people")}</li>}
            {results.map((u) => (
              <li key={u.id}>
                <button type="button" onClick={() => router.push(`/messages/new?to=${encodeURIComponent(u.username)}`)}
                  className="flex w-full items-center gap-3 px-3.5 py-2.5 text-left hover:bg-surface-2">
                  <Avatar name={u.display_name} url={u.avatar_url} size={38} />
                  <span className="min-w-0 flex-1">
                    <span className="block truncate text-[15px] font-medium">{u.display_name}</span>
                    <span className="block truncate text-[13px] text-ink-muted">@{u.username}</span>
                  </span>
                </button>
              </li>
            ))}
          </ul>
        )}
      </div>
    </div>
  );
}
