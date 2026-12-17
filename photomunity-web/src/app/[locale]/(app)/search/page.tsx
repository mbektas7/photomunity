"use client";

import { useInfiniteQuery, useQuery } from "@tanstack/react-query";
import clsx from "clsx";
import { Search, X } from "lucide-react";
import { useTranslations } from "next-intl";
import { useSearchParams } from "next/navigation";
import { Suspense, useCallback, useEffect, useId, useRef, useState } from "react";
import { Avatar } from "@/components/Avatar";
import { JustifiedWall } from "@/components/JustifiedWall";
import { Link, useRouter } from "@/i18n/navigation";
import { ApiError, api } from "@/lib/api";
import { useLoadMore } from "@/lib/hooks";
import type { Page, PhotoCard, UserCard } from "@/lib/types";

type Tab = "photos" | "people";

/** Fotoğraf araması en az 2 karakter ister (API 422 query_too_short döner). */
const MIN_PHOTO_QUERY = 2;

export default function SearchPage() {
  return (
    <Suspense>
      <SearchView />
    </Suspense>
  );
}

function searchHref(q: string, tab: Tab) {
  const params = new URLSearchParams();
  if (q) params.set("q", q);
  if (tab === "people") params.set("tab", "people");
  const s = params.toString();
  return s ? `/search?${s}` : "/search";
}

function SearchView() {
  const t = useTranslations("search");
  const params = useSearchParams();
  const router = useRouter();
  const inputId = useId();
  const q = (params.get("q") ?? "").trim();
  const tab: Tab = params.get("tab") === "people" ? "people" : "photos";

  // Yazılan metin yereldir; adres çubuğundaki ?q= kısa bir gecikmeyle güncellenir.
  const [text, setText] = useState(q);
  const lastPushed = useRef(q);
  useEffect(() => {
    // Dışarıdan gelen değişiklik (etiket bağlantısı, geri tuşu) metni de günceller
    if (q !== lastPushed.current) {
      lastPushed.current = q;
      setText(q);
    }
  }, [q]);
  useEffect(() => {
    const next = text.trim();
    if (next === lastPushed.current) return;
    const h = setTimeout(() => {
      lastPushed.current = next;
      router.replace(searchHref(next, tab), { scroll: false });
    }, 300);
    return () => clearTimeout(h);
  }, [text, tab, router]);

  const photos = useInfiniteQuery({
    queryKey: ["search", "photos", q],
    enabled: q.length >= MIN_PHOTO_QUERY,
    initialPageParam: null as string | null,
    queryFn: async ({ pageParam }) => {
      try {
        return await api<Page<PhotoCard>>(
          `search/photos?q=${encodeURIComponent(q)}&limit=24${pageParam ? `&cursor=${encodeURIComponent(pageParam)}` : ""}`,
        );
      } catch (e) {
        // Çok kısa sorgu sessizce boş sonuç sayılır
        if (e instanceof ApiError && e.status === 422) return { items: [], next_cursor: null } as Page<PhotoCard>;
        throw e;
      }
    },
    getNextPageParam: (last) => last.next_cursor,
    staleTime: 30_000,
  });
  const people = useQuery({
    queryKey: ["user-search", q, 24],
    enabled: q.length >= 1,
    queryFn: () => api<UserCard[]>(`users/search?q=${encodeURIComponent(q.replace(/^@/, ""))}&limit=24`),
    staleTime: 30_000,
  });

  const { fetchNextPage, hasNextPage, isFetchingNextPage } = photos;
  const loadMore = useCallback(() => !isFetchingNextPage && fetchNextPage(), [fetchNextPage, isFetchingNextPage]);
  const sentinel = useLoadMore(loadMore, tab === "photos" && !!hasNextPage);
  const items = photos.data?.pages.flatMap((p) => p.items) ?? [];
  const users = people.data ?? [];
  const examples = t.raw("examples") as string[];

  const tabs: { key: Tab; label: string }[] = [
    { key: "photos", label: t("photos") },
    { key: "people", label: t("people") },
  ];

  return (
    <div className="mx-auto max-w-[1440px] px-3 sm:px-6 lg:px-10">
      <div className="pb-5 pt-2 sm:pt-4">
        <h1 className="text-[34px] font-bold leading-none tracking-[-0.04em] sm:text-[44px]">{t("title")}</h1>
        <p className="mt-3 max-w-[60ch] text-ink-muted">{t("lead")}</p>
      </div>

      <form
        role="search"
        className="max-w-[720px]"
        onSubmit={(e) => {
          e.preventDefault();
          const next = text.trim();
          lastPushed.current = next;
          router.replace(searchHref(next, tab), { scroll: false });
        }}
      >
        <label htmlFor={inputId} className="sr-only">{t("label")}</label>
        <div className="flex h-12 items-center gap-2.5 rounded-box border border-ring-idle bg-surface px-4 focus-within:border-accent">
          <Search className="h-[18px] w-[18px] shrink-0 text-ink-muted" aria-hidden />
          <input
            id={inputId}
            type="search"
            value={text}
            onChange={(e) => setText(e.target.value)}
            placeholder={t("placeholder")}
            autoComplete="off"
            enterKeyHint="search"
            maxLength={100}
            autoFocus={!q}
            className="min-w-0 flex-1 bg-transparent text-[16px] outline-none placeholder:text-ink-muted focus-visible:outline-none [&::-webkit-search-cancel-button]:hidden"
          />
          {text && (
            <button
              type="button"
              onClick={() => setText("")}
              aria-label={t("clear")}
              className="grid h-8 w-8 shrink-0 place-items-center rounded-full text-ink-muted hover:bg-surface-2 hover:text-ink"
            >
              <X className="h-4 w-4" aria-hidden />
            </button>
          )}
        </div>
      </form>

      {!q ? (
        <section aria-labelledby="search-examples" className="mt-6">
          <h2 id="search-examples" className="text-[14px] font-semibold text-ink-muted">{t("try")}</h2>
          <ul className="mt-2.5 flex flex-wrap gap-2">
            {examples.map((ex) => (
              <li key={ex}>
                <Link
                  href={searchHref(ex, "photos")}
                  scroll={false}
                  className="inline-flex h-10 items-center rounded-pill bg-surface px-4 text-[15px] font-medium hover:bg-surface-2"
                >
                  {ex}
                </Link>
              </li>
            ))}
          </ul>
          <p className="mt-4 max-w-[60ch] text-sm text-ink-muted">{t("hint")}</p>
        </section>
      ) : (
        <>
          <nav className="mb-5 mt-6 flex gap-2" aria-label={t("tabs")}>
            {tabs.map(({ key, label }) => (
              <Link
                key={key}
                href={searchHref(q, key)}
                scroll={false}
                replace
                aria-current={tab === key ? "page" : undefined}
                className={clsx("inline-flex h-10 items-center rounded-pill px-4 text-[15px] font-semibold", tab === key ? "bg-ink text-bg" : "bg-surface hover:bg-surface-2")}
              >
                {label}
              </Link>
            ))}
          </nav>

          {tab === "photos" ? (
            <section aria-label={t("photos")} aria-busy={photos.isFetching}>
              {users.length > 0 && (
                <div className="mb-6">
                  <div className="mb-2 flex items-center justify-between gap-3">
                    <h2 className="text-[15px] font-semibold">{t("people")}</h2>
                    <Link href={searchHref(q, "people")} scroll={false} replace className="inline-flex min-h-11 items-center text-[14.5px] font-semibold text-accent-text hover:underline">
                      {t("see_all_people")}
                    </Link>
                  </div>
                  <ul className="flex gap-2 overflow-x-auto pb-1">
                    {users.slice(0, 8).map((u) => (
                      <li key={u.id} className="shrink-0">
                        <Link href={`/u/${u.username}`} className="flex items-center gap-2.5 rounded-pill bg-surface py-1.5 pl-1.5 pr-4 hover:bg-surface-2">
                          <Avatar name={u.display_name} url={u.avatar_url} size={32} />
                          <span className="max-w-[160px] truncate text-[14.5px] font-medium">{u.display_name}</span>
                        </Link>
                      </li>
                    ))}
                  </ul>
                </div>
              )}
              {q.length < MIN_PHOTO_QUERY ? (
                <p className="py-10 text-ink-muted">{t("too_short")}</p>
              ) : photos.isError ? (
                <p className="py-10 text-ink-muted" role="alert">{t("error")}</p>
              ) : photos.isSuccess && items.length === 0 ? (
                <p className="py-10 text-ink-muted" role="status">{t("no_photos", { q })}</p>
              ) : (
                <>
                  {photos.isSuccess && <p className="sr-only" role="status">{t("results_ready")}</p>}
                  <JustifiedWall photos={items} />
                </>
              )}
              {photos.isPending && q.length >= MIN_PHOTO_QUERY && <p className="py-10 text-center text-sm text-ink-muted">{t("loading")}</p>}
              <div ref={sentinel} className="h-px" />
              {isFetchingNextPage && <p className="py-8 text-center text-sm text-ink-muted">{t("loading")}</p>}
            </section>
          ) : (
            <section aria-label={t("people")} aria-busy={people.isFetching}>
              {people.isSuccess && users.length === 0 ? (
                <p className="py-10 text-ink-muted" role="status">{t("no_people", { q })}</p>
              ) : (
                <ul className="grid gap-2 sm:grid-cols-2 lg:grid-cols-3">
                  {users.map((u) => (
                    <li key={u.id}>
                      <Link href={`/u/${u.username}`} className="flex items-center gap-3 rounded-box bg-surface px-3.5 py-3 hover:bg-surface-2">
                        <Avatar name={u.display_name} url={u.avatar_url} size={44} />
                        <span className="min-w-0 flex-1">
                          <span className="block truncate text-[15px] font-semibold">{u.display_name}</span>
                          <span className="block truncate text-[13px] text-ink-muted">@{u.username}</span>
                        </span>
                      </Link>
                    </li>
                  ))}
                </ul>
              )}
              {people.isPending && <p className="py-10 text-center text-sm text-ink-muted">{t("loading")}</p>}
            </section>
          )}
        </>
      )}
    </div>
  );
}
