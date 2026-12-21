"use client";

import { useInfiniteQuery, useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { useEffect, useRef } from "react";
import { usePathname, useRouter } from "@/i18n/navigation";
import { ApiError, api } from "./api";
import type { Me, Page, PhotoCard, PhotoDetail } from "./types";

/** Giriş sayfasına, girişten sonra bu sayfaya dönecek şekilde bağlantı (dil öneki olmadan). */
export function useLoginHref() {
  const pathname = usePathname();
  return pathname && pathname !== "/" && !pathname.startsWith("/login") && !pathname.startsWith("/register")
    ? `/login?next=${encodeURIComponent(pathname)}`
    : "/login";
}

/** Oturum gerektiren sayfalar: yalnızca oturumun gerçekten olmadığı (401 → null) durumda girişe yönlendirir.
 *  Ağ/sunucu hatasında (me undefined) giriş yapmış kullanıcı dışarı atılmaz. */
export function useRequireLogin() {
  const q = useMe();
  const loginHref = useLoginHref();
  const router = useRouter();
  useEffect(() => {
    if (q.data === null) router.replace(loginHref);
  }, [q.data, loginHref, router]);
  return q;
}

export function useMe() {
  return useQuery({
    queryKey: ["me"],
    queryFn: async () => {
      try {
        return await api<Me>("me");
      } catch (e) {
        if (e instanceof ApiError && e.status === 401) return null;
        throw e;
      }
    },
    staleTime: 60_000,
  });
}

/** cursorParam: eski listeler `before`, Revizyon 7 listeleri opak `cursor` alır. */
export function usePhotoPages(key: unknown[], path: string, enabled = true, cursorParam: "before" | "cursor" = "before") {
  return useInfiniteQuery({
    queryKey: key,
    enabled,
    initialPageParam: null as string | null,
    queryFn: ({ pageParam }) =>
      api<Page<PhotoCard>>(pageParam ? `${path}${path.includes("?") ? "&" : "?"}${cursorParam}=${encodeURIComponent(pageParam)}` : path),
    getNextPageParam: (last) => last.next_cursor,
  });
}

/** Görünür olduğunda bir sonraki sayfayı yükleyen gözlemci. */
export function useLoadMore(onVisible: () => void, active: boolean) {
  const ref = useRef<HTMLDivElement>(null);
  useEffect(() => {
    const el = ref.current;
    if (!el || !active) return;
    const io = new IntersectionObserver((entries) => entries[0]?.isIntersecting && onVisible(), { rootMargin: "800px" });
    io.observe(el);
    return () => io.disconnect();
  }, [onVisible, active]);
  return ref;
}

type LikeTarget = Pick<PhotoCard, "id" | "liked_by_me" | "like_count">;

function patchLike<T extends LikeTarget>(item: T, id: string, liked: boolean): T {
  if (item.id !== id || item.liked_by_me === liked) return item;
  return { ...item, liked_by_me: liked, like_count: item.like_count + (liked ? 1 : -1) };
}

function patchQueryLike(data: unknown, id: string, liked: boolean): unknown {
  if (!data || typeof data !== "object") return data;
  const d = data as { pages?: unknown; id?: unknown; liked_by_me?: unknown };
  if (Array.isArray(d.pages)) {
    let changed = false;
    const pages = d.pages.map((p: unknown) => {
      const page = p as { items?: unknown };
      if (!page || !Array.isArray(page.items)) return p;
      const items = (page.items as PhotoCard[]).map((i) => (i && i.id === id ? patchLike(i, id, liked) : i));
      if (items.some((i, n) => i !== (page.items as PhotoCard[])[n])) changed = true;
      return { ...page, items };
    });
    return changed ? { ...(data as object), pages } : data;
  }
  if (d.id === id && "liked_by_me" in d) return patchLike(data as PhotoDetail, id, liked);
  return data;
}

/** İyimser beğeni: tüm akışlardaki ve detaydaki kopyayı anında günceller, hata olursa geri alır. */
export function useLike() {
  const qc = useQueryClient();
  return useMutation({
    mutationFn: ({ id, liked }: { id: string; liked: boolean }) =>
      api(`photos/${id}/like`, { method: liked ? "POST" : "DELETE" }),
    onMutate: async ({ id, liked }) => {
      // Yalnızca bu fotoğrafı içeren sorgular güncellenir ve geri alınır (GIF seçici gibi başka biçimdeki
      // sorgular atlanır; eskiden onların sayfalarında .items olmadığı için beğeni tümden çöküyordu).
      const touched: [readonly unknown[], unknown][] = [];
      for (const [key, data] of qc.getQueriesData<unknown>({})) {
        const next = patchQueryLike(data, id, liked);
        if (next !== data) {
          touched.push([key, data]);
          qc.setQueryData(key, next);
        }
      }
      return { touched };
    },
    onError: (_e, _v, ctx) => ctx?.touched.forEach(([key, value]) => qc.setQueryData(key, value)),
  });
}
