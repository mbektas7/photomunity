import type { InfiniteData, QueryClient } from "@tanstack/react-query";
import { ApiError } from "./api";
import type { ChatMessage, Conversation, Group, MessagePageData, Pinned, Reaction } from "./types";

/** Sohbet önbelleğinde tek mesajın tepkilerini günceller (yanıt ya da WebSocket olayı). */
export function setMessageReactions(qc: QueryClient, cid: string, mid: string, reactions: Reaction[]) {
  qc.setQueryData<InfiniteData<MessagePageData>>(["messages", cid], (data) => {
    if (!data) return data;
    return {
      ...data,
      pages: data.pages.map((p) =>
        p.items.some((x) => x.id === mid) ? { ...p, items: p.items.map((x) => (x.id === mid ? { ...x, reactions } : x)) } : p,
      ),
    };
  });
}

/** Yeni mesajı ilk (en yeni) sayfanın sonuna ekler; zaten varsa dokunmaz. */
export function appendMessage(qc: QueryClient, cid: string, m: ChatMessage) {
  qc.setQueryData<InfiniteData<MessagePageData>>(["messages", cid], (data) => {
    if (!data || data.pages[0]?.items.some((x) => x.id === m.id)) return data;
    const [first, ...rest] = data.pages;
    return { ...data, pages: [{ ...first!, items: [...first!.items, m] }, ...rest] };
  });
}

/**
 * Herkesten silinen mesajları sohbet önbelleğinden çıkarır; onlara verilen cevaplardaki alıntı "silindi" olarak işaretlenir.
 * Hem kendi silme isteğimizin yanıtında hem de WebSocket "messages_deleted" olayında kullanılır.
 */
export function removeMessages(qc: QueryClient, cid: string, ids: string[]) {
  if (!ids.length) return;
  const gone = new Set(ids);
  qc.setQueryData<InfiniteData<MessagePageData>>(["messages", cid], (data) => {
    if (!data) return data;
    return {
      ...data,
      pages: data.pages.map((p) => ({
        ...p,
        items: p.items
          .filter((x) => !gone.has(x.id))
          .map((x) => (x.reply_to && gone.has(x.reply_to.id) ? { ...x, reply_to: { ...x.reply_to, kind: "deleted" as const, preview: null } } : x)),
      })),
    };
  });
  // Sabitlenmiş mesaj silindiyse sabitleme kalkar (sunucu da kaldırır ve olay yollar)
  const unpin = <T extends { pinned?: Pinned | null }>(x: T | undefined) => (x?.pinned && gone.has(x.pinned.message.id) ? { ...x, pinned: null } : x);
  qc.setQueryData<Conversation>(["conversation", cid], unpin);
  qc.setQueryData<Group>(["group", cid], unpin);
}

/** Sohbetin/grubun sabitlenmiş mesajını önbellekte günceller (yanıt ya da "pinned"/"group_pinned" olayı). */
export function setPinned(qc: QueryClient, cid: string, pinned: Pinned | null) {
  const set = <T extends { pinned?: Pinned | null }>(x: T | undefined) => (x ? { ...x, pinned } : x);
  qc.setQueryData<Conversation>(["conversation", cid], set);
  qc.setQueryData<Group>(["group", cid], set);
}

/** Gövdesi, fotoğrafı, görseli, GIF'i ve konumu olmayan mesaj moderasyonla kaldırılmıştır. */
export function isRemoved(m: ChatMessage) {
  if (isSystem(m)) return false;
  return !m.body && !m.photo && !m.image && !m.gif && !m.location;
}

/** Grup sistem mesajı ("Ayşe gruba katıldı"): tepki, cevap ve silme yok; ortada küçük metin olarak gösterilir. */
export function isSystem(m: Pick<ChatMessage, "kind" | "system">) {
  return m.kind === "system" || !!m.system;
}

/** Grup önbelleğini kaldırır (gruptan çıkarıldım, grup silindi): mesajlar ve geçici mesajlar dahil. */
export function forgetGroup(qc: QueryClient, gid: string) {
  qc.removeQueries({ queryKey: ["messages", gid] });
  qc.removeQueries({ queryKey: ["group", gid] });
  qc.removeQueries({ queryKey: ["group-members", gid] });
}

// ---------- Anında gönderim ----------
// Gönderilen mesaj, sunucu yanıtı gelmeden ayrı bir önbellek girdisinde ("messages-pending") tutulur.
// Sohbet sorgusu her yenilendiğinde sayfalar sunucudan gelenle değiştiği için geçici mesajlar oraya yazılmaz;
// böylece "gönderilemedi" durumundaki mesaj da yenilemede kaybolmaz.

export type PendingStatus = "sending" | "failed";
export type PendingMessage = ChatMessage & {
  status: PendingStatus;
  /** Gönderim anında sohbetteki son sunucu mesajı; WebSocket yankısını eşlemek için */
  after_id: string | null;
  /** Hata yanıtındaki açıklama (ör. istek sınırı) */
  error?: string | null;
};

export const pendingKey = (cid: string) => ["messages-pending", cid] as const;

/** Geçici mesajın sunucuya gönderim işi; "Tekrar dene" aynı işi yeniden çalıştırır. Sayfa değişse de kalır. */
const senders = new Map<string, () => Promise<ChatMessage>>();
/** Geçici mesaja özel hata işleyicisi; true dönerse mesaj "gönderilemedi" olarak kalmaz, listeden çıkarılır (ör. küfür engeli). */
const rejecters = new Map<string, (e: unknown) => boolean>();

export function getPending(qc: QueryClient, cid: string) {
  return qc.getQueryData<PendingMessage[]>(pendingKey(cid)) ?? [];
}

function setPending(qc: QueryClient, cid: string, fn: (list: PendingMessage[]) => PendingMessage[]) {
  qc.setQueryData<PendingMessage[]>(pendingKey(cid), (list) => fn(list ?? []));
}

function release(m: PendingMessage | undefined) {
  if (m?.image?.url.startsWith("blob:")) URL.revokeObjectURL(m.image.url);
}

// Gönderilen görselin yerel önizlemesi, sunucudaki görsel yüklenene kadar sunucu mesajında gösterilir (titreme olmasın).
const localImages = new Map<string, string>();

/** Geçici mesajın yerel görselini sunucu mesajına devreder; en geç 2 dakika sonra bırakılır. */
function handOffImage(serverId: string, p: PendingMessage | undefined) {
  const url = p?.image?.url;
  if (!url?.startsWith("blob:") || localImages.has(serverId)) return;
  localImages.set(serverId, url);
  setTimeout(() => releaseLocalImage(serverId), 120_000);
}

/** Sunucu mesajı için hâlâ tutulan yerel önizleme (yoksa undefined). */
export function localImageOf(serverId: string) {
  return localImages.get(serverId);
}

/** Sunucudaki görsel yüklendi: yerel önizleme bırakılır. */
export function releaseLocalImage(serverId: string) {
  const url = localImages.get(serverId);
  if (!url) return;
  localImages.delete(serverId);
  // Aynı karede hâlâ çiziliyor olabilir; biraz sonra bırak
  setTimeout(() => URL.revokeObjectURL(url), 1000);
}

/** Geçici mesajı gönderir (ya da yeniden dener). Başarıda sunucu mesajıyla değiştirir; WebSocket yankısı appendMessage'da tekilleşir. */
async function run(qc: QueryClient, cid: string, tempId: string) {
  const send = senders.get(tempId);
  if (!send) return;
  setPending(qc, cid, (list) => list.map((x) => (x.id === tempId ? { ...x, status: "sending", error: null } : x)));
  try {
    const m = await send();
    const done = getPending(qc, cid).find((x) => x.id === tempId);
    senders.delete(tempId);
    rejecters.delete(tempId);
    // Yerel görsel önizlemesi sunucu mesajına devredilir (WebSocket yankısı daha önce devralmış olabilir)
    if (m.image) handOffImage(m.id, done);
    else release(done);
    setPending(qc, cid, (list) => list.filter((x) => x.id !== tempId));
    appendMessage(qc, cid, m);
  } catch (e) {
    if (rejecters.get(tempId)?.(e)) {
      discardPending(qc, cid, tempId);
      return;
    }
    // İstemci hatalarında (ör. istek sınırı, engel) sunucunun açıklaması gösterilir; ağ hatasında yalnızca "Tekrar dene"
    const error = e instanceof ApiError && e.status >= 400 && e.status < 500 && e.message ? e.message : null;
    setPending(qc, cid, (list) => list.map((x) => (x.id === tempId ? { ...x, status: "failed", error } : x)));
  }
}

/** Mesajı anında sohbete ekler ve arka planda gönderir. */
export function sendOptimistic(qc: QueryClient, cid: string, draft: Omit<PendingMessage, "id" | "status" | "after_id" | "created_at" | "conversation_id">, send: () => Promise<ChatMessage>, onReject?: (e: unknown) => boolean) {
  const id = `tmp-${typeof crypto !== "undefined" && "randomUUID" in crypto ? crypto.randomUUID() : Date.now().toString(36) + Math.random().toString(36).slice(2)}`;
  const pages = qc.getQueryData<InfiniteData<MessagePageData>>(["messages", cid])?.pages;
  const after = pages?.[0]?.items.at(-1)?.id ?? null;
  senders.set(id, send);
  if (onReject) rejecters.set(id, onReject);
  setPending(qc, cid, (list) => [
    ...list,
    { ...draft, id, conversation_id: cid, created_at: new Date().toISOString(), status: "sending", after_id: after },
  ]);
  void run(qc, cid, id);
}

export function retryPending(qc: QueryClient, cid: string, tempId: string) {
  void run(qc, cid, tempId);
}

export function discardPending(qc: QueryClient, cid: string, tempId: string) {
  release(getPending(qc, cid).find((x) => x.id === tempId));
  senders.delete(tempId);
  rejecters.delete(tempId);
  setPending(qc, cid, (list) => list.filter((x) => x.id !== tempId));
}

function signature(m: ChatMessage) {
  return [m.body?.trim() ?? "", m.gif?.id ?? "", m.photo?.id ?? "", m.location ? "loc" : "", m.image ? "img" : ""].join("|");
}

/**
 * Ekranda gösterilecek geçici mesajlar. Sunucu kendi mesajımızı WebSocket ile de yolladığı için yanıt gelmeden
 * önce yankı düşebilir: gönderim anından sonra gelen, aynı içerikli kendi mesajımız varsa geçici kopya gizlenir.
 */
export function visiblePending(server: ChatMessage[], pending: PendingMessage[]) {
  const claimed = new Set<string>();
  return pending.filter((p) => {
    if (p.status !== "sending") return true;
    const start = p.after_id ? server.findIndex((m) => m.id === p.after_id) + 1 : 0;
    const sig = signature(p);
    const hit = server.slice(start).find((m) => m.sender_id === p.sender_id && !claimed.has(m.id) && signature(m) === sig);
    if (!hit) return true;
    claimed.add(hit.id);
    // Yankı geldi, yanıt henüz gelmedi: sunucu mesajı yüklenene kadar yerel önizlemeyi göstersin
    if (hit.image) handOffImage(hit.id, p);
    return false;
  });
}

// ---------- Düzenleme ----------

/** Gönderildikten sonra mesajın düzenlenebildiği süre (sunucu da denetler). */
export const EDIT_WINDOW_MS = 15 * 60_000;

/** Kendi, metni olan, sistem/arama kaydı olmayan, silinmemiş, sunucudaki ve süresi geçmemiş mesaj düzenlenebilir. */
export function canEdit(m: ChatMessage, meId: string, now = Date.now()) {
  if ("status" in m || m.id.startsWith("tmp-")) return false;
  if (m.sender_id !== meId || isSystem(m) || isRemoved(m) || !m.body) return false;
  return now - new Date(m.created_at).getTime() < EDIT_WINDOW_MS;
}

type Listed = { last_message: ChatMessage | null };

/**
 * Düzenlenen mesajı önbellekte yerinde değiştirir (sıra korunur); ona verilen cevaplardaki alıntı önizlemesi,
 * gönderilmeyi bekleyen cevaplar ve son mesajsa sohbet/grup listesindeki önizleme de güncellenir.
 * Hem kendi düzenleme isteğimizde (iyimser ve yanıt) hem de WebSocket "message_edited" olayında kullanılır.
 */
export function replaceMessage(qc: QueryClient, cid: string, m: ChatMessage) {
  const preview = (m.body ?? "").slice(0, 140) || null;
  const quote = <T extends ChatMessage>(x: T): T =>
    x.reply_to && x.reply_to.id === m.id && x.reply_to.kind !== "deleted" ? { ...x, reply_to: { ...x.reply_to, preview } } : x;
  qc.setQueryData<InfiniteData<MessagePageData>>(["messages", cid], (data) => {
    if (!data) return data;
    return {
      ...data,
      // Tepkiler ayrı olayla güncellenir; yanıttaki liste daha eskiyse önbellektekini koru
      pages: data.pages.map((p) => ({ ...p, items: p.items.map((x) => (x.id === m.id ? { ...m, reactions: m.reactions ?? x.reactions } : quote(x))) })),
    };
  });
  qc.setQueryData<PendingMessage[]>(pendingKey(cid), (list) => list?.map(quote));
  const patch = <T extends Listed>(x: T): T => (x.last_message?.id === m.id ? { ...x, last_message: { ...x.last_message, ...m } } : x);
  const patchAny = (d: unknown) => (Array.isArray(d) ? d.map((x) => (x && typeof x === "object" && "last_message" in x ? patch(x as Listed) : x)) : d && typeof d === "object" && "last_message" in d ? patch(d as Listed) : d);
  for (const key of [["conversations"], ["conversation", cid], ["groups"], ["group", cid]]) qc.setQueriesData({ queryKey: key }, patchAny);
  // Sabitlenmiş mesaj düzenlendiyse sabit şerit de güncellenir
  const pin = <T extends { pinned?: Pinned | null }>(x: T | undefined) =>
    x?.pinned && x.pinned.message.id === m.id ? { ...x, pinned: { ...x.pinned, message: { ...x.pinned.message, ...m } } } : x;
  qc.setQueryData<Conversation>(["conversation", cid], pin);
  qc.setQueryData<Group>(["group", cid], pin);
}

/** Önbellekteki mesajı kimliğiyle bulur (düzenleme hatasında geri almak için). */
export function findMessage(qc: QueryClient, cid: string, mid: string) {
  const data = qc.getQueryData<InfiniteData<MessagePageData>>(["messages", cid]);
  for (const p of data?.pages ?? []) {
    const hit = p.items.find((x) => x.id === mid);
    if (hit) return hit;
  }
  return undefined;
}
