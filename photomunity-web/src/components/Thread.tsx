"use client";

import { useInfiniteQuery, useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import clsx from "clsx";
import { AlertCircle, Aperture, ArrowLeft, BellOff, Check, Clock3, Images, Info, LocateFixed, MapPin, MoreHorizontal, Pencil, Pin, Plus, SendHorizontal, Smile, SmilePlus, Trash2, X } from "lucide-react";
import { useLocale, useTranslations } from "next-intl";
import { useCallback, useEffect, useLayoutEffect, useRef, useState } from "react";
import { Link, useRouter } from "@/i18n/navigation";
import { ApiError, api, uploadToStorage } from "@/lib/api";
import { emoticonOnSend, emoticonOnType } from "@/lib/emoticons";
import {
  type PendingMessage, appendMessage, canEdit, discardPending, findMessage, isRemoved, isSystem, localImageOf, pendingKey, releaseLocalImage, removeMessages, replaceMessage,
  retryPending, sendOptimistic, setMessageReactions, setPinned, visiblePending,
} from "@/lib/chat-cache";
import type { ChatMessage, Conversation, Gif, Group, GroupMember, ImageVariant, MessagePageData, MessageQuote, Reaction, UserCard } from "@/lib/types";
import { Avatar } from "./Avatar";
import { CallButtons, CallHistoryRow, isCallRecord, useCalls } from "./calls";
import { ConfirmDialog, GifPicker, MessageMenu, ReactionPills } from "./chat-extras";
import { GroupAvatar, useSystemText } from "./groups";
import { MyPhotoPicker } from "./community";
import { ReportDialog } from "./ReportDialog";
import { Button, Notice, buttonClass } from "./ui";

function dayLabel(iso: string, locale: string) {
  const d = new Date(iso);
  const today = new Date();
  const y = new Date(); y.setDate(today.getDate() - 1);
  const same = (a: Date, b: Date) => a.toDateString() === b.toDateString();
  if (same(d, today)) return locale === "tr" ? "Bugün" : "Today";
  if (same(d, y)) return locale === "tr" ? "Dün" : "Yesterday";
  return new Intl.DateTimeFormat(locale, { day: "numeric", month: "long", year: d.getFullYear() === today.getFullYear() ? undefined : "numeric" }).format(d);
}

const IMAGE_TYPES = "image/jpeg,image/png,image/webp,image/heic,image/heif,.heic";
/** Yapıştırma/sürükle-bırakta kabul edilen görsel türleri (galeri düğmesiyle aynı) */
const IMAGE_MIME = ["image/jpeg", "image/png", "image/webp", "image/heic", "image/heif"];
const isHeic = (f: File) => /hei[cf]/i.test(f.type) || /\.hei[cf]$/i.test(f.name);

/** Pano ya da sürükle-bırak verisindeki görsel dosyalar; desteklenmeyen görsel türü varsa `unsupported` true. */
function imageFiles(data: DataTransfer | null) {
  const files: File[] = [];
  let unsupported = false;
  if (!data) return { files, unsupported };
  const list = data.files?.length ? Array.from(data.files) : Array.from(data.items ?? []).filter((it) => it.kind === "file").map((it) => it.getAsFile()).filter((f): f is File => !!f);
  for (const f of list) {
    if (IMAGE_MIME.includes(f.type) || isHeic(f)) files.push(f);
    else if (f.type.startsWith("image/")) unsupported = true;
  }
  return { files, unsupported };
}

/** Galeriden seçilen görseli profil görseli akışıyla yükler; sohbete gönderilecek anahtarı döner. */
async function uploadChatImage(file: File) {
  const slot = await api<{ upload_url: string; fields: Record<string, string> }>("me/images/upload-url", {
    method: "POST",
    body: { kind: "message", content_type: file.type || "image/heic", size_bytes: file.size },
  });
  await uploadToStorage(slot.upload_url, slot.fields, file, () => undefined);
  return slot.fields.key!;
}

/** Sunucu görseli uzun kenarı 2048 px'e indirir; daha büyüğünü yüklemek boşuna zaman ve veri demek (sunucu sınırı 40 MB). */
const MAX_EDGE = 2048;
const MAX_UPLOAD_BYTES = 8_000_000;

/**
 * Büyük görseli göndermeden önce tarayıcıda küçültür (EXIF yönü uygulanarak, JPEG). HEIC ya da çözülemeyen dosya
 * olduğu gibi gider; sunucu döndürmeyi ve dönüştürmeyi kendisi yapar.
 */
async function shrinkImage(file: File): Promise<File> {
  if (isHeic(file) || typeof createImageBitmap !== "function" || typeof document === "undefined") return file;
  let bmp: ImageBitmap;
  try {
    bmp = await createImageBitmap(file, { imageOrientation: "from-image" });
  } catch {
    return file;
  }
  try {
    const long = Math.max(bmp.width, bmp.height);
    if (long <= MAX_EDGE && file.size <= MAX_UPLOAD_BYTES) return file;
    const scale = Math.min(1, MAX_EDGE / long);
    const w = Math.max(1, Math.round(bmp.width * scale)), h = Math.max(1, Math.round(bmp.height * scale));
    const canvas = document.createElement("canvas");
    canvas.width = w;
    canvas.height = h;
    const ctx = canvas.getContext("2d");
    if (!ctx) return file;
    // Saydam PNG: JPEG'de siyah zemin yerine beyaz
    ctx.fillStyle = "#fff";
    ctx.fillRect(0, 0, w, h);
    ctx.drawImage(bmp, 0, 0, w, h);
    const blob = await new Promise<Blob | null>((res) => canvas.toBlob(res, "image/jpeg", 0.9));
    if (!blob || blob.size >= file.size) return file;
    return new File([blob], file.name.replace(/\.[^.]+$/, "") + ".jpg", { type: "image/jpeg" });
  } finally {
    bmp.close();
  }
}

/** Görselin yerini oranına göre baştan ayırır (yüklenirken balon zıplamasın): en fazla 300 px yükseklik. */
function imageBox(img: Pick<ImageVariant, "width" | "height">): React.CSSProperties | undefined {
  if (!img.width || !img.height) return undefined;
  return { aspectRatio: `${img.width} / ${img.height}`, width: Math.round(Math.min(img.width, (300 * img.width) / img.height)) };
}

/**
 * Sohbet görseli: kırpılmadan, kendi oranında. Az önce gönderdiğim görselde sunucudaki kopya yüklenene kadar
 * yerel önizleme üstte kalır; böylece geçici balondan sunucu balonuna geçişte görsel kaybolup gelmez.
 */
function ChatImage({ id, image, alt }: { id?: string; image: ImageVariant; alt: string }) {
  const [local] = useState(() => (id ? localImageOf(id) : undefined));
  const [ready, setReady] = useState(!local);
  const box = imageBox(image);
  return (
    <a href={image.url} target="_blank" rel="noreferrer" className="relative block max-w-full" style={box && { width: box.width }}>
      {/* eslint-disable-next-line @next/next/no-img-element */}
      <img src={image.url} alt={alt} width={image.width || undefined} height={image.height || undefined}
        onLoad={() => { if (id && local) releaseLocalImage(id); setReady(true); }}
        style={box && { aspectRatio: box.aspectRatio }}
        className={clsx("block max-w-full rounded-[18px] bg-surface-2 object-contain", box ? "h-auto w-full" : "h-auto max-h-[300px] w-auto")} />
      {!ready && local && (
        // eslint-disable-next-line @next/next/no-img-element
        <img src={local} alt="" aria-hidden className="absolute inset-0 h-full w-full rounded-[18px] object-contain" />
      )}
    </a>
  );
}

function useQuoteText() {
  const t = useTranslations("messages");
  return (q: Pick<MessageQuote, "kind" | "preview">) => q.preview || t(`kind_${q.kind}` as "kind_text");
}

function quoteOf(m: ChatMessage): Pick<MessageQuote, "kind" | "preview"> {
  const kind = m.image ? "image" : m.gif ? "gif" : m.photo ? "photo" : m.location ? "location" : "text";
  return { kind, preview: m.body };
}

/** Herkesten silme isteğinde tek seferde gönderilebilecek en fazla mesaj */
const DELETE_BATCH = 100;
/** Alıntılanan mesajı bulmak için en fazla yüklenecek eski sayfa */
const JUMP_PAGES = 20;

function Bubble({ m, mine, meId, nameOf, sender, onMenu, onReact, onJump, status, error, onRetry, onDiscard, selecting, select }: {
  m: ChatMessage;
  mine: boolean;
  meId: string;
  /** Cevap alıntısındaki gönderen adı */
  nameOf: (id: string) => string;
  /** Grup sohbetinde başkasının mesajı: gönderen adı ve avatarı ("show" yalnızca art arda mesajların ilki için) */
  sender?: { user: UserCard | null; show: boolean };
  onMenu?: (m: ChatMessage, rect: DOMRect) => void;
  onReact?: (m: ChatMessage, emoji: string) => void;
  /** Alıntıya tıklayınca alıntılanan mesaja git; `gone` ise mesaj silinmiştir */
  onJump: (id: string, gone?: boolean) => void;
  /** Yalnızca anında gönderilen (henüz sunucuya ulaşmamış) mesajlarda */
  status?: PendingMessage["status"];
  error?: string | null;
  onRetry?: () => void;
  onDiscard?: () => void;
  /** Çoklu seçim modu açık mı (seçilemeyen mesajlarda da hizalama için) */
  selecting?: boolean;
  /** Seçilebilen (kendi) mesajlarda seçim durumu; shift ile aralık seçimi */
  select?: { checked: boolean; onToggle: (shift: boolean) => void };
}) {
  const t = useTranslations("messages");
  const locale = useLocale();
  const quoteText = useQuoteText();
  const time = new Intl.DateTimeFormat(locale, { hour: "2-digit", minute: "2-digit" }).format(new Date(m.created_at));
  const editedAt = m.edited_at && !isRemoved(m)
    ? new Intl.DateTimeFormat(locale, { day: "numeric", month: "short", hour: "2-digit", minute: "2-digit" }).format(new Date(m.edited_at))
    : null;
  const img = m.photo?.images.feed ?? m.photo?.images.thumb;
  const removed = isRemoved(m);
  const body = useRef<HTMLDivElement>(null);
  const press = useRef<ReturnType<typeof setTimeout> | undefined>(undefined);
  const open = () => body.current && onMenu?.(m, body.current.getBoundingClientRect());
  const r = m.reply_to;
  const failed = status === "failed";
  const deletedQuote = r?.kind === "deleted";

  const row = (
    <div id={`m-${m.id}`} className={clsx("group flex min-w-0 flex-1 gap-1.5", sender ? "items-end" : "items-center", mine ? "flex-row-reverse" : "flex-row")}>
      {sender && (
        // Grup: başkasının mesajında gönderen avatarı (art arda mesajlarda yalnızca ilkinde; hizalama için boşluk kalır)
        <span className={clsx("w-8 shrink-0 self-start", sender.show && "pt-[22px]")}>
          {sender.show && sender.user && (
            <Link href={`/u/${sender.user.username}`} aria-label={sender.user.display_name} tabIndex={-1}>
              <Avatar name={sender.user.display_name} url={sender.user.avatar_url} size={32} />
            </Link>
          )}
        </span>
      )}
      <div
        ref={body}
        className={clsx("max-w-[78%] sm:max-w-[62%]", mine ? "items-end" : "items-start", "flex flex-col gap-1", status === "sending" && "opacity-60")}
        onContextMenu={(e) => {
          if (!onMenu || removed) return;
          e.preventDefault();
          open();
        }}
        onTouchStart={() => {
          if (!onMenu || removed) return;
          press.current = setTimeout(open, 450);
        }}
        onTouchEnd={() => clearTimeout(press.current)}
        onTouchMove={() => clearTimeout(press.current)}
      >
        {sender?.show && (
          <span className="px-1 text-[12.5px] font-semibold text-ink-muted">{sender.user?.display_name ?? nameOf(m.sender_id)}</span>
        )}
        {r && (
          <button type="button" onClick={() => onJump(r.id, deletedQuote)} aria-label={t("jump_to_quote", { name: nameOf(r.sender_id) })}
            className={clsx("max-w-full rounded-[14px] border-l-[3px] px-3 py-1.5 text-left text-[13px] transition-colors", mine ? "border-accent bg-accent-tint hover:brightness-95" : "border-line bg-surface-2 hover:bg-line")}>
            <span className="block font-semibold">{nameOf(r.sender_id)}</span>
            <span className={clsx("line-clamp-2 break-words text-ink-muted", deletedQuote && "italic")}>{quoteText(r)}</span>
          </button>
        )}
        {removed ? (
          <p className="rounded-[20px] border border-line px-4 py-2.5 text-[15px] italic text-ink-muted">{t("removed")}</p>
        ) : (
          <>
            {m.image && !m.image.url && (
              // Önizlemesi tarayıcıda gösterilemeyen (HEIC) görsel yüklenirken
              <span className="flex h-[140px] w-[180px] items-center justify-center rounded-[18px] bg-surface-2 text-ink-muted">
                <Images className="h-7 w-7" strokeWidth={1.6} aria-label={t("kind_image")} />
              </span>
            )}
            {m.image && m.image.url && (
              // Galeriden gelen görsel kırpılmadan, kendi oranında
              <ChatImage key={m.image.url} id={status ? undefined : m.id} image={m.image} alt={t("kind_image")} />
            )}
            {m.gif && (
              // eslint-disable-next-line @next/next/no-img-element
              <img src={m.gif.url} alt={m.gif.kind === "sticker" ? t("tab_sticker") : "GIF"} width={m.gif.width} height={m.gif.height}
                className={clsx("block h-auto max-h-[220px] w-auto max-w-full object-contain", m.gif.kind === "gif" && "rounded-[18px]")} />
            )}
            {m.photo && img && (
              <Link href={`/p/${m.photo.id}`} className="block overflow-hidden rounded-card bg-surface p-3">
                {/* eslint-disable-next-line @next/next/no-img-element */}
                <img src={img.url} alt={m.photo.title ?? ""} className="block max-h-[320px] w-auto max-w-full rounded-photo" />
                <span className="block px-1 pb-0.5 pt-2.5 text-[14px] font-semibold">{m.photo.title ?? m.photo.user.display_name}</span>
              </Link>
            )}
            {m.location && (
              <a href={`/map?lat=${m.location.latitude}&lng=${m.location.longitude}&z=12&layer=photos`}
                className={clsx("inline-flex min-h-11 items-center gap-2 rounded-[20px] px-4 py-2.5 text-[15.5px] font-semibold", mine ? "bg-accent text-accent-ink" : "bg-surface")}>
                <MapPin className="h-[18px] w-[18px]" strokeWidth={1.9} aria-hidden /> {m.location.name || t("shared_location")}
              </a>
            )}
            {m.body && (
              <p className={clsx(
                "whitespace-pre-wrap break-words rounded-[20px] px-4 py-2.5 text-[15.5px] leading-[1.45]",
                failed ? "rounded-br-[6px] border-[1.5px] border-danger/50 bg-surface text-ink" : mine ? "rounded-br-[6px] bg-accent text-accent-ink" : "rounded-bl-[6px] bg-surface",
              )}>
                {m.body}
              </p>
            )}
          </>
        )}
        <ReactionPills reactions={m.reactions ?? []} meId={meId} mine={mine} onToggle={onReact && ((e) => onReact(m, e))} />
        {status === "sending" ? (
          <span className="flex items-center gap-1 px-1 text-[11.5px] text-ink-muted" aria-live="polite">
            <Clock3 className="h-3 w-3" strokeWidth={2} aria-hidden /> {t("sending")}
          </span>
        ) : failed ? (
          <span className="flex flex-col items-end gap-0.5 px-1" role="alert">
            <span className="flex items-center gap-1">
              <button type="button" onClick={onRetry} className="inline-flex min-h-8 items-center gap-1 rounded-pill text-[12px] font-bold text-danger hover:underline">
                <AlertCircle className="h-3.5 w-3.5" strokeWidth={2} aria-hidden /> {t("send_failed_retry")}
              </button>
              <span aria-hidden className="text-[12px] text-ink-muted">·</span>
              <button type="button" onClick={onDiscard} className="inline-flex min-h-8 items-center rounded-pill text-[12px] font-semibold text-ink-muted hover:text-ink hover:underline">
                {t("send_failed_delete")}
              </button>
            </span>
            {error && <span className="max-w-[36ch] text-right text-[11.5px] text-ink-muted">{error}</span>}
          </span>
        ) : (
          <span className="tnum px-1 text-[11px] text-ink-muted">
            {time}
            {editedAt && (
              <>
                <span aria-hidden> · </span>
                <span title={t("edited_at", { time: editedAt })}>{t("edited")}</span>
              </>
            )}
          </span>
        )}
      </div>
      {onMenu && !removed && (
        <button type="button" onClick={open} aria-label={t("message_actions")}
          className="inline-flex h-8 w-8 shrink-0 items-center justify-center rounded-full text-ink-muted opacity-0 transition-opacity hover:bg-surface hover:text-ink focus-visible:opacity-100 group-hover:opacity-100 [@media(hover:none)]:hidden">
          <SmilePlus className="h-[18px] w-[18px]" />
        </button>
      )}
    </div>
  );

  if (!selecting) return row;
  // Seçim modunda kendi mesajlarıma tıklamak seçer (içindeki bağlantılar açılmaz); karşı tarafın mesajları seçilemez
  return (
    <div
      className={clsx("-mx-2 flex select-none items-center gap-2 rounded-box px-2 py-0.5", select && "cursor-pointer", select?.checked && "bg-accent-tint")}
      onClickCapture={select ? (e) => {
        if ((e.target as HTMLElement).closest("input[type=checkbox]")) return;
        e.preventDefault();
        e.stopPropagation();
        select.onToggle(e.shiftKey);
      } : undefined}
    >
      <span className="flex w-6 shrink-0 justify-center">
        {select && (
          <input type="checkbox" checked={select.checked} aria-label={t("select_message")}
            onChange={() => undefined}
            onClick={(e) => select.onToggle(e.shiftKey)}
            className="h-5 w-5 cursor-pointer accent-[var(--accent)]" />
        )}
      </span>
      {row}
    </div>
  );
}

/**
 * Tek sohbet. `conversation` yoksa yeni sohbet: ilk mesaj gönderilince oluşturulur.
 * `group` verilirse grup sohbeti: aynı balonlar, gönderen adı/avatarı, sistem mesajları; istek/engelleme yok.
 */
export function Thread({ conversation, other, group, meId, initialText = "" }: {
  conversation: Conversation | null;
  /** Birebir sohbetin karşı tarafı (grupta yok) */
  other?: UserCard | null;
  group?: Group | null;
  meId: string;
  /** Yazma alanına önceden konan metin (ör. lisans isteği) */
  initialText?: string;
}) {
  const t = useTranslations("messages");
  const tg = useTranslations("groups");
  const locale = useLocale();
  const router = useRouter();
  const qc = useQueryClient();
  const gid = group?.id;
  // Mesaj önbelleği sohbet ya da grup kimliğiyle tutulur (ikisi de UUID; çakışmaz)
  const cid = gid ?? conversation?.id;
  const base = gid ? `groups/${gid}` : `conversations/${cid}`;
  const otherName = other?.display_name ?? "";
  const systemText = useSystemText(meId);
  const scroller = useRef<HTMLDivElement>(null);
  const content = useRef<HTMLDivElement>(null);
  const atBottom = useRef(true);
  const [text, setText] = useState(initialText);
  const [picker, setPicker] = useState(false);
  const [menu, setMenu] = useState(false);
  const [plus, setPlus] = useState(false);
  const [gifs, setGifs] = useState(false);
  const [replyTo, setReplyTo] = useState<ChatMessage | null>(null);
  const [msgMenu, setMsgMenu] = useState<{ m: ChatMessage; rect: DOMRect; editable: boolean } | null>(null);
  /** Düzenlenen mesaj; düzenleme bitince yazma alanına geri konacak taslak (metin ve cevap) */
  const [editing, setEditing] = useState<ChatMessage | null>(null);
  const draftBeforeEdit = useRef<{ text: string; replyTo: ChatMessage | null }>({ text: "", replyTo: null });
  /** Yazma alanının güncel hali (düzenleme isteği bittiğinde eski kapanıştan değil buradan okunur) */
  const composer = useRef({ text, replyTo, editing });
  useEffect(() => {
    composer.current = { text, replyTo, editing };
  });
  const [reporting, setReporting] = useState<string | null>(null);
  const [uploading, setUploading] = useState(false);
  const [uploadError, setUploadError] = useState<string | null>(null);
  /** Yazma alanının altında gösterilen, gönderilmeyen metne dair hata (ör. küfür engeli) */
  const [composeError, setComposeError] = useState<string | null>(null);
  /** Çoklu seçim modu: seçili kendi mesajlarım (geçici "gönderilemedi" mesajları da dahil) */
  const [selecting, setSelecting] = useState(false);
  const [selected, setSelected] = useState<Set<string>>(() => new Set());
  const selectAnchor = useRef<string | null>(null);
  /** Silme onayı beklenen mesajlar */
  const [confirmDelete, setConfirmDelete] = useState<string[] | null>(null);
  /** Silme isteği sürerken iyimser olarak gizlenen mesajlar (arada gelen yenileme geri getirmesin) */
  const [hiding, setHiding] = useState<Set<string>>(() => new Set());
  const [toast, setToast] = useState<string | null>(null);
  /** Gidilen mesajın kısa vurgusu (aynı mesaja yeniden gidilince de yeniden başlasın diye zaman damgalı) */
  const [flash, setFlash] = useState<{ id: string; n: number } | null>(null);
  /** Alıntılanan mesaj için eski sayfalar yükleniyor */
  const [jumping, setJumping] = useState(false);
  /** Sabitlemeyi kaldırma onayı */
  const [confirmUnpin, setConfirmUnpin] = useState(false);
  const fileInput = useRef<HTMLInputElement>(null);
  const textInput = useRef<HTMLTextAreaElement>(null);
  /** İfade → emoji çevirisinden sonra imlecin konacağı yer */
  const caretAfter = useRef<number | null>(null);
  /** Sohbetin üzerine görsel sürükleniyor */
  const [dragging, setDragging] = useState(false);
  const dragDepth = useRef(0);
  const plusRef = useRef<HTMLDivElement>(null);
  const quoteText = useQuoteText();
  const calls = useCalls();
  /** Arama yalnızca kabul edilmiş birebir sohbette (sunucu da denetler) */
  const canCall = !gid && !!other && !!conversation && conversation.status === "accepted" && calls.enabled;
  /** Sabitleme: birebirde kabul edilmiş sohbetin iki tarafı, grupta yalnızca yöneticiler (sunucu da denetler) */
  const canPin = gid ? group?.my_role === "admin" && group.my_status === "active" : !!conversation && conversation.status === "accepted";
  const pinned = (gid ? group?.pinned : conversation?.pinned) ?? null;

  const q = useInfiniteQuery({
    queryKey: ["messages", cid],
    enabled: !!cid,
    initialPageParam: null as string | null,
    queryFn: ({ pageParam }) => api<MessagePageData>(`${base}/messages${pageParam ? `?before=${encodeURIComponent(pageParam)}` : ""}`),
    getNextPageParam: (last) => last.next_cursor,
    refetchInterval: 20_000, // WebSocket koparsa yedek
  });
  // Sayfalar yeniden eskiye; her sayfanın içi eskiden yeniye
  const messages = q.data ? [...q.data.pages].reverse().flatMap((p) => p.items).filter((m) => !hiding.has(m.id)) : [];
  const lastId = messages.at(-1)?.id;

  // Anında gönderilen, sunucu yanıtı beklenen ya da gönderilemeyen mesajlar (bkz. chat-cache)
  const pendingQ = useQuery({
    queryKey: pendingKey(cid ?? ""),
    enabled: !!cid,
    queryFn: () => qc.getQueryData<PendingMessage[]>(pendingKey(cid!)) ?? [],
    initialData: [] as PendingMessage[],
    staleTime: Infinity,
    gcTime: Infinity,
  });
  const pending = cid ? visiblePending(messages, pendingQ.data) : [];
  const shown: (ChatMessage | PendingMessage)[] = [...messages, ...pending];
  const shownLastId = shown.at(-1)?.id;
  /** Seçilebilen mesajlar: sunucudaki kendi mesajlarım ve gönderilemeyen geçici mesajlar ("gönderiliyor" olanlar değil) */
  const selectable = shown.filter((m) => ("status" in m ? m.status === "failed" : m.sender_id === meId && !isSystem(m))).map((m) => m.id);

  // Grup: üyeler (ad ve avatar için; ayrılanlar mesajdaki "sender" bilgisinden bulunur)
  const members = useQuery({
    queryKey: ["group-members", gid],
    enabled: !!gid,
    queryFn: () => api<GroupMember[]>(`groups/${gid}/members`),
  });
  const people = new Map<string, UserCard>();
  for (const mm of members.data ?? []) people.set(mm.user.id, mm.user);
  for (const m of messages) if (m.sender) people.set(m.sender.id, m.sender);
  const nameOf = (id: string) => (id === meId ? t("you") : gid ? people.get(id)?.display_name ?? tg("someone") : otherName);

  /** Gönderim/silme sonrası liste ve başlık bilgisini tazeler. */
  const touchLists = () => {
    if (gid) {
      qc.invalidateQueries({ queryKey: ["groups"] });
      qc.invalidateQueries({ queryKey: ["group", gid] });
    } else {
      qc.invalidateQueries({ queryKey: ["conversations"] });
      qc.invalidateQueries({ queryKey: ["conversation", cid] });
    }
  };

  const read = useMutation({
    mutationFn: () => api(`${base}/read`, { method: "POST" }),
    onSuccess: () => {
      qc.invalidateQueries({ queryKey: ["messages-unread"] });
      // Listedeki okunmamış rozeti hemen kalksın
      qc.invalidateQueries({ queryKey: gid ? ["groups", "list"] : ["conversations", "inbox"] });
    },
  });
  useEffect(() => {
    if (cid && lastId && messages.at(-1)?.sender_id !== meId) read.mutate();
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [cid, lastId]);

  useLayoutEffect(() => {
    const el = scroller.current;
    if (el && atBottom.current) el.scrollTop = el.scrollHeight;
  }, [shownLastId, q.data?.pages.length]);

  useLayoutEffect(() => {
    const el = textInput.current, pos = caretAfter.current;
    if (el && pos !== null) {
      el.setSelectionRange(pos, pos);
      caretAfter.current = null;
    }
  }, [text]);

  // Fotoğraflar sonradan yüklenip içeriği uzatır; kullanıcı en alttaysa en altta kalsın
  useEffect(() => {
    const el = scroller.current, inner = content.current;
    if (!el || !inner) return;
    const ro = new ResizeObserver(() => {
      if (atBottom.current) el.scrollTop = el.scrollHeight;
    });
    ro.observe(inner);
    return () => ro.disconnect();
  }, []);

  /** Yeni sohbet oluşturuluyor: hızlı çift Enter'da ikinci POST /conversations gitmesin (isPending bir sonraki render'a kadar güncellenmez). */
  const creating = useRef(false);
  /** Yeni sohbet: ilk mesaj sohbeti oluşturur; yanıt beklenir ve sohbet sayfasına geçilir. */
  const send = useMutation({
    mutationFn: async (payload: Record<string, unknown>) => {
      if (!cid) {
        const c = await api<Conversation>("conversations", { method: "POST", body: { username: other!.username, ...payload } });
        return { created: c };
      }
      const m = await api<ChatMessage>(`${base}/messages`, { method: "POST", body: payload });
      return { message: m };
    },
    onSuccess: (r, payload) => {
      if (payload.body) setText("");
      setPicker(false);
      setGifs(false);
      setReplyTo(null);
      atBottom.current = true;
      if (r.created) {
        qc.invalidateQueries({ queryKey: ["conversations"] });
        router.replace(`/messages/${r.created.id}`);
        return;
      }
      appendMessage(qc, cid!, r.message!);
      touchLists();
    },
  });
  const act = useMutation({
    mutationFn: (action: "accept" | "decline" | "block") =>
      action === "block" ? api(`users/${other!.username}/block`, { method: "POST" }) : api(`conversations/${cid}/${action}`, { method: "POST" }),
    onSuccess: (_d, action) => {
      qc.invalidateQueries({ queryKey: ["conversations"] });
      qc.invalidateQueries({ queryKey: ["messages-unread"] });
      if (action === "accept") qc.invalidateQueries({ queryKey: ["conversation", cid] });
      else router.replace("/messages");
    },
  });

  const react = useMutation({
    mutationFn: ({ m, emoji }: { m: ChatMessage; emoji: string | null }) =>
      emoji
        ? api<Reaction[]>(`${base}/messages/${m.id}/reaction`, { method: "PUT", body: { emoji } })
        : api<Reaction[]>(`${base}/messages/${m.id}/reaction`, { method: "DELETE" }),
    onSuccess: (list, { m }) => setMessageReactions(qc, cid!, m.id, list),
  });

  function toggleReaction(m: ChatMessage, emoji: string) {
    const mineNow = m.reactions?.find((r) => r.user_id === meId)?.emoji ?? null;
    react.mutate({ m, emoji: mineNow === emoji ? null : emoji });
  }

  /**
   * Cevap seçiliyse her gönderime eklenir. Var olan sohbette mesaj anında (iyimser) eklenir, girdi hemen temizlenir;
   * istek arka planda gider. `preview` ekranda gösterilecek geçici içeriktir; `prepare` gönderimden önce yapılacak iş (görsel yükleme).
   */
  function sendWith(payload: Record<string, unknown>, preview: Partial<ChatMessage> = {}, prepare?: () => Promise<Record<string, unknown>>) {
    setPicker(false);
    setGifs(false);
    if (!cid) {
      if (creating.current || send.isPending) return;
      creating.current = true;
      // Başarıda sohbet sayfasına geçilir; kilit açık kalmaz ki yönlendirme beklenirken ikinci sohbet oluşmasın
      send.mutate(payload, { onError: () => { creating.current = false; } });
      return;
    }
    const reply = replyTo;
    const full = reply ? { ...payload, reply_to_id: reply.id } : payload;
    setReplyTo(null);
    atBottom.current = true;
    sendOptimistic(
      qc,
      cid,
      {
        sender_id: meId,
        body: typeof payload.body === "string" ? payload.body : null,
        photo: null,
        location: null,
        image: null,
        gif: null,
        reactions: [],
        reply_to: reply ? { id: reply.id, sender_id: reply.sender_id, ...quoteOf(reply) } : null,
        ...preview,
      },
      async () => {
        const extra = prepare ? await prepare() : {};
        const m = await api<ChatMessage>(`${base}/messages`, { method: "POST", body: { ...full, ...extra } });
        touchLists();
        return m;
      },
      (e) => {
        // Yüklenen dosya sunucuda yok: ilk deneme büyük olasılıkla ulaştı (yanıt zaman aşımına uğradı). Geçici kopya
        // bırakılmaz, sohbet sunucudan tazelenir.
        if (e instanceof ApiError && e.code === "storage_missing") {
          qc.invalidateQueries({ queryKey: ["messages", cid] });
          touchLists();
          return true;
        }
        // Küfür/hakaret engeli: "gönderilemedi" balonu bırakılmaz; metin (ve cevap) yazma alanına geri konur
        if (!(e instanceof ApiError && e.code === "message_profanity")) return false;
        const body = typeof payload.body === "string" ? payload.body : "";
        if (body) setText((cur) => (cur.trim() ? cur : body));
        if (reply) setReplyTo((cur) => cur ?? reply);
        setComposeError(e.message || t("profanity"));
        return true;
      },
    );
  }

  /** Mesajı düzenleme moduna geçer: o anki taslak saklanır, yazma alanına mesajın metni konur. */
  function startEdit(m: ChatMessage) {
    const cur = composer.current;
    if (!cur.editing) draftBeforeEdit.current = { text: cur.text, replyTo: cur.replyTo };
    setEditing(m);
    setReplyTo(null);
    setPlus(false);
    setGifs(false);
    setComposeError(null);
    const body = m.body ?? "";
    caretAfter.current = body.length;
    setText(body);
    requestAnimationFrame(() => textInput.current?.focus());
  }

  /** Düzenlemeden çıkar; önceki taslak geri gelir. */
  function cancelEdit() {
    const d = draftBeforeEdit.current;
    draftBeforeEdit.current = { text: "", replyTo: null };
    composer.current = { ...d, editing: null };
    setEditing(null);
    setComposeError(null);
    caretAfter.current = d.text.length;
    setText(d.text);
    setReplyTo(d.replyTo);
  }

  /**
   * Düzenlemeyi kaydeder: önbellekte anında (iyimser) değişir, istek arka planda gider. Hata olursa mesaj eski haline döner;
   * küfür ya da boş metin hatasında düzenleme yazılan metinle yeniden açılır, diğerlerinde uyarı gösterilir.
   */
  function submitEdit(m: ChatMessage) {
    if (!cid) return;
    const body = emoticonOnSend(text.trim());
    const hasAttachment = !!(m.photo || m.image || m.gif || m.location);
    if (!body && !hasAttachment) {
      setComposeError(t("edit_empty"));
      return;
    }
    cancelEdit();
    if (body === (m.body ?? "")) return; // değişiklik yok
    const original = findMessage(qc, cid, m.id) ?? m;
    replaceMessage(qc, cid, { ...original, body: body || null, edited_at: new Date().toISOString() });
    api<ChatMessage>(`${base}/messages/${m.id}`, { method: "PATCH", body: { body } })
      .then((out) => replaceMessage(qc, cid, out))
      .catch((e: unknown) => {
        const current = findMessage(qc, cid, m.id);
        if (current) replaceMessage(qc, cid, original);
        const msg = e instanceof ApiError && e.message ? e.message : t("edit_failed");
        if (current && !composer.current.editing && e instanceof ApiError && (e.code === "message_profanity" || e.code === "empty_message")) {
          // Yazılan metin kaybolmasın: düzenleme yeniden açılır (o sırada yazılan taslak saklanır)
          startEdit(original);
          caretAfter.current = body.length;
          setText(body);
          setComposeError(msg);
        } else {
          setToast(msg);
        }
      });
  }

  /** Boş yazma alanında ↑: son düzenlenebilir mesajımı düzenle (Slack gibi). */
  function editLast() {
    const now = Date.now();
    for (let i = messages.length - 1; i >= 0; i--) {
      const m = messages[i]!;
      if (m.sender_id !== meId) continue;
      if (canEdit(m, meId, now)) {
        startEdit(m);
        return true;
      }
      if (!isSystem(m)) return false; // en son kendi mesajım düzenlenemiyorsa daha eskisine geçilmez
    }
    return false;
  }

  function submit() {
    if (editing) {
      submitEdit(editing);
      return;
    }
    const body = emoticonOnSend(text.trim());
    if (!body) return;
    setComposeError(null);
    if (cid) setText("");
    sendWith({ body });
  }

  function shareLocation() {
    navigator.geolocation?.getCurrentPosition((p) => {
      const location = { latitude: +p.coords.latitude.toFixed(4), longitude: +p.coords.longitude.toFixed(4), name: null };
      sendWith({ location }, { location });
    });
  }

  /** Yapıştırılan ya da sürüklenen görseller galeri akışıyla gönderilir (yeni sohbette yalnızca ilki: sohbeti o oluşturur). */
  function sendImages(files: File[], unsupported: boolean) {
    if (!files.length) {
      if (unsupported) setUploadError(t("image_type_unsupported"));
      return;
    }
    (cid ? files : files.slice(0, 1)).forEach((f) => void sendImage(f));
  }

  async function sendImage(file: File | undefined) {
    if (fileInput.current) fileInput.current.value = "";
    if (!file) return;
    setUploadError(null);
    if (cid) {
      // Görsel anında yerel önizlemeyle eklenir; yükleme ve gönderim arka planda (hata olursa "Tekrar dene" ikisini de yineler)
      const heic = isHeic(file);
      const url = heic ? "" : URL.createObjectURL(file);
      sendWith({}, { image: { url, width: 0, height: 0 } }, async () => ({ image_key: await uploadChatImage(await shrinkImage(file)) }));
      return;
    }
    setUploading(true);
    try {
      const key = await uploadChatImage(await shrinkImage(file));
      sendWith({ image_key: key });
    } catch (e) {
      setUploadError(e instanceof ApiError && e.message ? e.message : t("upload_failed"));
    } finally {
      setUploading(false);
    }
  }

  /** Mesaja kaydır ve kısa süre vurgula; ekranda yoksa false. */
  function reveal(id: string) {
    const el = document.getElementById(`m-${id}`);
    const sc = scroller.current;
    if (!el || !sc) return false;
    atBottom.current = false;
    const reduce = window.matchMedia?.("(prefers-reduced-motion: reduce)").matches;
    // Yalnızca mesaj alanı kaydırılır (scrollIntoView üst kapsayıcıları da kaydırıp başlığı ekrandan çıkarıyordu)
    const offset = el.getBoundingClientRect().top - sc.getBoundingClientRect().top + sc.scrollTop;
    sc.scrollTo({ top: Math.max(0, offset - (sc.clientHeight - el.offsetHeight) / 2), behavior: reduce ? "auto" : "smooth" });
    setFlash({ id, n: Date.now() });
    return true;
  }

  /**
   * Alıntıya, sabit şeride ya da "… sabitledi" satırına tıklanınca o mesaja gider. Mesaj yüklü değilse eski sayfalar
   * (en fazla JUMP_PAGES sayfa) yüklenir; bulunamazsa ya da silinmişse "Mesaj artık mevcut değil" uyarısı gösterilir.
   */
  async function jumpTo(id: string, gone = false) {
    if (gone) {
      setToast(t("message_gone"));
      return;
    }
    if (reveal(id) || jumping) return;
    const has = (d: typeof q.data) => !!d?.pages.some((p) => p.items.some((x) => x.id === id));
    let data = q.data;
    if (!has(data)) {
      setJumping(true);
      try {
        for (let i = 0; i < JUMP_PAGES && !has(data) && data?.pages.at(-1)?.next_cursor; i++) {
          atBottom.current = false;
          const r = await q.fetchNextPage();
          if (r.isError) break;
          data = r.data;
        }
      } finally {
        setJumping(false);
      }
    }
    if (!has(data)) {
      setToast(t("message_gone"));
      return;
    }
    // Yeni sayfalar çizildikten sonra kaydır
    await new Promise((r) => requestAnimationFrame(() => requestAnimationFrame(r)));
    if (!reveal(id)) setToast(t("message_gone"));
  }

  useEffect(() => {
    if (!flash) return;
    const h = setTimeout(() => setFlash(null), 1800);
    return () => clearTimeout(h);
  }, [flash]);

  /** Sabitle / sabitlemeyi kaldır (yanıt sohbeti/grubu döner; sistem mesajı WebSocket ile gelir). */
  const pin = useMutation({
    mutationFn: (messageId: string | null) =>
      messageId
        ? api<Conversation | Group>(`${base}/pin`, { method: "PUT", body: { message_id: messageId } })
        : api<Conversation | Group>(`${base}/pin`, { method: "DELETE" }),
    onSuccess: (out) => {
      setPinned(qc, cid!, out.pinned ?? null);
      touchLists();
    },
    onError: (e) => setToast(e instanceof ApiError && e.message ? e.message : t("pin_failed")),
  });

  const closeMsgMenu = useCallback(() => setMsgMenu(null), []);

  const exitSelection = useCallback(() => {
    setSelecting(false);
    setSelected(new Set());
    selectAnchor.current = null;
  }, []);

  function startSelection(id: string) {
    setSelecting(true);
    setSelected(new Set([id]));
    selectAnchor.current = id;
  }

  /** Seçimi değiştirir; shift ile son tıklanandan buna kadar olan kendi mesajlarım seçilir. */
  function toggleSelect(id: string, shift: boolean) {
    const anchor = selectAnchor.current;
    const a = anchor ? selectable.indexOf(anchor) : -1;
    const b = selectable.indexOf(id);
    if (shift && a >= 0 && b >= 0) {
      const range = selectable.slice(Math.min(a, b), Math.max(a, b) + 1);
      setSelected((cur) => new Set([...cur, ...range]));
    } else {
      setSelected((cur) => {
        const next = new Set(cur);
        if (next.has(id)) next.delete(id);
        else next.add(id);
        return next;
      });
    }
    selectAnchor.current = id;
  }

  /**
   * Mesajları herkesten siler. Henüz gönderilmemiş (geçici) mesajlar yalnızca yerelde kaldırılır; diğerleri iyimser olarak
   * gizlenir ve tek istekle (100'erli parçalar) silinir. Hata olursa geri gelir ve uyarı gösterilir.
   */
  async function deleteForEveryone(ids: string[]) {
    if (!cid) return;
    const local = ids.filter((id) => id.startsWith("tmp-"));
    const server = ids.filter((id) => !id.startsWith("tmp-"));
    local.forEach((id) => discardPending(qc, cid, id));
    exitSelection();
    if (!server.length) return;
    if (replyTo && server.includes(replyTo.id)) setReplyTo(null);
    setHiding((cur) => new Set([...cur, ...server]));
    const done: string[] = [];
    try {
      for (let i = 0; i < server.length; i += DELETE_BATCH) {
        const chunk = server.slice(i, i + DELETE_BATCH);
        await api<{ ids: string[] }>(`${base}/messages/delete`, { method: "POST", body: { ids: chunk } });
        done.push(...chunk);
      }
    } catch (e) {
      setToast(e instanceof ApiError && e.message ? e.message : t("delete_failed"));
    } finally {
      removeMessages(qc, cid, done);
      setHiding((cur) => {
        const next = new Set(cur);
        server.forEach((id) => next.delete(id));
        return next;
      });
      if (done.length) {
        touchLists();
        qc.invalidateQueries({ queryKey: ["messages-unread"] });
      }
    }
  }

  // Seçim modundan Escape ile çıkılır (onay penceresi açıkken pencere kendisi kapanır)
  useEffect(() => {
    if (!selecting) return;
    const key = (e: KeyboardEvent) => e.key === "Escape" && !confirmDelete && exitSelection();
    document.addEventListener("keydown", key);
    return () => document.removeEventListener("keydown", key);
  }, [selecting, confirmDelete, exitSelection]);

  useEffect(() => {
    if (!toast) return;
    const id = setTimeout(() => setToast(null), 5000);
    return () => clearTimeout(id);
  }, [toast]);

  // Cevap verilen ya da menüsü açık mesaj silinirse (bende ya da karşı tarafta) bunlar kapanır
  const loadedIds = q.data ? new Set(messages.map((m) => m.id)) : null;
  useEffect(() => {
    if (!loadedIds) return;
    if (replyTo && !loadedIds.has(replyTo.id)) setReplyTo(null);
    if (msgMenu && !loadedIds.has(msgMenu.m.id)) setMsgMenu(null);
    if (editing && !loadedIds.has(editing.id)) cancelEdit();
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [q.data, hiding]);

  useEffect(() => {
    if (!plus) return;
    const close = (e: MouseEvent) => !plusRef.current?.contains(e.target as Node) && setPlus(false);
    document.addEventListener("mousedown", close);
    return () => document.removeEventListener("mousedown", close);
  }, [plus]);

  const seenAt = conversation?.other_last_read_at ? new Date(conversation.other_last_read_at) : null;
  // "Görüldü" yalnızca en son mesaj bensem ve karşı taraf onu okuduysa
  const last = messages.at(-1); // geçici mesajlar hariç
  const seen = !!(last && last.sender_id === meId && seenAt && seenAt >= new Date(last.created_at));
  const pendingMine = conversation?.status === "request" && !conversation.is_request_to_me;
  /** Yazma alanı görünür mü (gelen mesaj isteğinde yok): sürükle-bırak yalnızca o zaman */
  const canCompose = !!gid || !(conversation?.is_request_to_me && conversation.status === "request");
  /** Görsel bırakma/yapıştırma: düzenlerken kapalı */
  const canDropImages = canCompose && !editing;
  const hasFiles = (e: React.DragEvent) => Array.from(e.dataTransfer?.types ?? []).includes("Files");
  const selectedIds = selectable.filter((id) => selected.has(id));
  const canSelect = (id: string) =>
    selecting && selectable.includes(id) ? { checked: selected.has(id), onToggle: (shift: boolean) => toggleSelect(id, shift) } : undefined;

  return (
    <div className="relative flex h-full flex-col"
      onDragEnter={(e) => {
        if (!canDropImages || selecting || !hasFiles(e)) return;
        e.preventDefault();
        dragDepth.current += 1;
        setDragging(true);
      }}
      onDragOver={(e) => {
        if (!canDropImages || selecting || !hasFiles(e)) return;
        e.preventDefault();
        e.dataTransfer.dropEffect = "copy";
      }}
      onDragLeave={() => {
        dragDepth.current = Math.max(0, dragDepth.current - 1);
        if (!dragDepth.current) setDragging(false);
      }}
      onDrop={(e) => {
        dragDepth.current = 0;
        setDragging(false);
        if (!canDropImages || selecting || !hasFiles(e)) return;
        e.preventDefault();
        const { files, unsupported } = imageFiles(e.dataTransfer);
        sendImages(files, unsupported);
      }}>
      {dragging && (
        <div aria-hidden className="pointer-events-none absolute inset-2 z-40 flex items-center justify-center rounded-card border-2 border-dashed border-accent bg-bg/85">
          <span className="flex items-center gap-2 text-[16px] font-semibold text-accent-text">
            <Images className="h-5 w-5" strokeWidth={1.8} /> {t("drop_image")}
          </span>
        </div>
      )}
      {selecting ? (
      <header className="flex min-h-[63px] items-center gap-2 bg-surface px-3 py-2.5 sm:px-4">
        <button type="button" onClick={exitSelection} aria-label={t("select_cancel")}
          className="inline-flex h-11 w-11 shrink-0 items-center justify-center rounded-full hover:bg-surface-2">
          <X className="h-5 w-5" />
        </button>
        <span className="min-w-0 flex-1 truncate font-semibold" aria-live="polite">{t("selected_count", { count: selectedIds.length })}</span>
        <button type="button" onClick={exitSelection} className={buttonClass("ghost", "hidden sm:inline-flex")}>{t("cancel")}</button>
        <button type="button" disabled={!selectedIds.length} onClick={() => setConfirmDelete(selectedIds)}
          className="inline-flex h-11 shrink-0 items-center gap-2 rounded-pill bg-danger/10 px-4 text-[15px] font-semibold text-danger hover:bg-danger/15 disabled:cursor-not-allowed disabled:opacity-40">
          <Trash2 className="h-[18px] w-[18px]" strokeWidth={1.9} aria-hidden /> {t("delete")}
        </button>
      </header>
      ) : (
      <header className="flex items-center gap-3 bg-surface px-3 py-2.5 sm:px-4">
        <Link href="/messages" className="inline-flex h-11 w-11 items-center justify-center rounded-full hover:bg-surface-2 lg:hidden" aria-label={t("back")}><ArrowLeft className="h-5 w-5" strokeWidth={1.8} /></Link>
        {group ? (
          <>
            <Link href={`/messages/groups/${group.id}/info`} className="flex min-w-0 flex-1 items-center gap-3">
              <GroupAvatar group={group} size={38} />
              <span className="min-w-0">
                <span className="flex items-center gap-1.5 font-semibold">
                  <span className="truncate">{group.name}</span>
                  {group.muted && <BellOff className="h-3.5 w-3.5 shrink-0 text-ink-muted" aria-label={tg("muted")} />}
                </span>
                <span className="block truncate text-xs text-ink-muted">{tg("member_count", { count: group.member_count })}</span>
              </span>
            </Link>
            <Link href={`/messages/groups/${group.id}/info`} aria-label={tg("info")} className="inline-flex h-11 w-11 items-center justify-center rounded-full hover:bg-surface-2">
              <Info className="h-5 w-5" />
            </Link>
          </>
        ) : other ? (
        <>
        <Link href={`/u/${other.username}`} className="flex min-w-0 flex-1 items-center gap-3">
          <Avatar name={other.display_name} url={other.avatar_url} size={38} />
          <span className="min-w-0">
            <span className="block truncate font-semibold">{other.display_name}</span>
            <span className="block truncate text-xs text-ink-muted">@{other.username}</span>
          </span>
        </Link>
        {canCall && conversation && <CallButtons conversationId={conversation.id} peer={other} />}
        {cid && (
          <div className="relative">
            <button type="button" onClick={() => setMenu((x) => !x)} aria-label={t("more")} aria-expanded={menu} className="inline-flex h-11 w-11 items-center justify-center rounded-full hover:bg-surface-2"><MoreHorizontal className="h-5 w-5" /></button>
            {menu && (
              <div className="absolute right-0 top-11 z-20 w-48 rounded-box bg-surface p-1.5 shadow-float">
                <button type="button" className="block min-h-11 w-full rounded-box px-3 py-2 text-left text-[15px] text-danger hover:bg-surface-2"
                  onClick={() => window.confirm(t("block_confirm", { name: other.display_name })) && act.mutate("block")}>
                  {t("block")}
                </button>
              </div>
            )}
          </div>
        )}
        </>
        ) : null}
      </header>
      )}
      {pinned && (
        <div className="flex items-center gap-1 border-t border-line bg-surface pl-3 pr-1.5 sm:pl-4">
          <button type="button" onClick={() => void jumpTo(pinned.message.id)} aria-label={t("pinned_go", { name: nameOf(pinned.message.sender_id) })}
            className="flex min-h-12 min-w-0 flex-1 items-center gap-2.5 py-1.5 text-left">
            <Pin className="h-4 w-4 shrink-0 rotate-45 text-accent-text" strokeWidth={2} aria-hidden />
            <span className="min-w-0 flex-1 text-[13px] leading-snug">
              <span className="block truncate font-semibold">
                <span className="text-accent-text">{t("pinned_label")}</span>
                <span aria-hidden className="text-ink-muted"> · </span>
                {pinned.message.sender?.display_name ?? nameOf(pinned.message.sender_id)}
              </span>
              <span className="block truncate text-ink-muted">{isRemoved(pinned.message) ? t("removed") : quoteText(quoteOf(pinned.message))}</span>
            </span>
          </button>
          {canPin && (
            <button type="button" onClick={() => setConfirmUnpin(true)} aria-label={t("unpin")} title={t("unpin")}
              className="inline-flex h-10 w-10 shrink-0 items-center justify-center rounded-full text-ink-muted hover:bg-surface-2 hover:text-ink">
              <X className="h-4 w-4" />
            </button>
          )}
        </div>
      )}
      {jumping && (
        <p className="absolute inset-x-0 top-[72px] z-30 mx-auto w-fit rounded-pill bg-ink px-3 py-1.5 text-[12.5px] font-semibold text-bg shadow-float" role="status">
          {t("jump_loading")}
        </p>
      )}

      <div ref={scroller} className="min-h-0 flex-1 overflow-y-auto px-3 py-4 sm:px-5"
        onScroll={(e) => {
          if (msgMenu) setMsgMenu(null);
          const el = e.currentTarget;
          atBottom.current = el.scrollHeight - el.scrollTop - el.clientHeight < 80;
          if (el.scrollTop < 120 && q.hasNextPage && !q.isFetchingNextPage) q.fetchNextPage();
        }}>
        <div ref={content}>
        {!cid && <p className="mx-auto mt-10 max-w-[44ch] text-center text-sm text-ink-muted">{t("new_hint", { name: otherName })}</p>}
        <div className="flex flex-col gap-2.5">
          {shown.map((m, i) => {
            const prev = shown[i - 1];
            const showDay = i === 0 || new Date(prev!.created_at).toDateString() !== new Date(m.created_at).toDateString();
            const status = "status" in m ? m.status : undefined;
            // Grup: başkasının mesajında gönderen; art arda aynı kişiden gelenlerde ad/avatar yalnızca ilkinde
            const sender = gid && !status && m.sender_id !== meId && !isSystem(m)
              ? { user: m.sender ?? people.get(m.sender_id) ?? null, show: showDay || !prev || prev.sender_id !== m.sender_id || isSystem(prev) }
              : undefined;
            return (
              <div key={m.id}
                className={clsx("-mx-2 flex flex-col gap-2.5 rounded-box px-2 transition-colors duration-700", flash?.id === m.id ? "bg-accent-tint/70 duration-150" : "bg-transparent")}>
                {showDay && <p className="my-2 text-center text-[13px] font-semibold text-ink-muted">{dayLabel(m.created_at, locale)}</p>}
                {!gid && isCallRecord(m) ? (
                  <CallHistoryRow m={m} meId={meId} conversationId={conversation?.id} peer={other} canCall={canCall} dim={selecting} />
                ) : isSystem(m) && m.system?.message_id && (m.system.code === "pinned" || m.system.code === "unpinned") && !selecting ? (
                  // "Ayşe bir mesajı sabitledi": tıklanınca o mesaja gider
                  <button type="button" id={`m-${m.id}`} onClick={() => void jumpTo(m.system!.message_id!)}
                    className="mx-auto flex max-w-[44ch] items-center gap-1.5 rounded-pill px-3 py-1 text-center text-[13px] text-ink-muted hover:bg-surface hover:text-ink">
                    <Pin className="h-3.5 w-3.5 shrink-0 rotate-45" strokeWidth={2} aria-hidden />
                    <span>{systemText(m)}</span>
                    <span className="sr-only"> — {t("show_message")}</span>
                  </button>
                ) : isSystem(m) ? (
                  <p id={`m-${m.id}`} className={clsx("mx-auto max-w-[44ch] px-3 text-center text-[13px] text-ink-muted", selecting && "opacity-60")}>
                    {systemText(m)}
                  </p>
                ) : status ? (
                  <Bubble m={m} mine meId={meId} nameOf={nameOf} onJump={jumpTo}
                    status={status} error={"error" in m ? m.error : null}
                    onRetry={() => retryPending(qc, cid!, m.id)} onDiscard={() => discardPending(qc, cid!, m.id)}
                    selecting={selecting} select={canSelect(m.id)} />
                ) : (
                  <Bubble m={m} mine={m.sender_id === meId} meId={meId} nameOf={nameOf} sender={sender} onJump={jumpTo}
                    onMenu={cid && !selecting ? (msg, rect) => setMsgMenu({ m: msg, rect, editable: canEdit(msg, meId) }) : undefined}
                    onReact={cid && !selecting ? toggleReaction : undefined}
                    selecting={selecting} select={canSelect(m.id)} />
                )}
              </div>
            );
          })}
        </div>
        {seen && <p className="mt-1 px-1 text-right text-[11px] text-ink-muted">{t("seen")}</p>}
        </div>
      </div>

      {!gid && conversation?.is_request_to_me && conversation.status === "request" ? (
        <div className="mx-3 mb-3 rounded-card bg-surface px-4 py-4">
          <p className="text-[15px]">{t("request_from", { name: otherName })}</p>
          <p className="mt-1 text-sm text-ink-muted">{t("request_hint")}</p>
          <div className="mt-3 flex flex-wrap gap-2">
            <Button busy={act.isPending && act.variables === "accept"} onClick={() => act.mutate("accept")}>{t("accept")}</Button>
            <Button variant="secondary" onClick={() => act.mutate("decline")}>{t("decline")}</Button>
            <Button variant="danger" onClick={() => window.confirm(t("block_confirm", { name: otherName })) && act.mutate("block")}>{t("block")}</Button>
          </div>
        </div>
      ) : (
        <div className="relative px-3 py-3 sm:px-4">
          {gifs && <GifPicker busy={send.isPending} onClose={() => setGifs(false)} onPick={(g: Gif) => sendWith({ gif: { id: g.id, kind: g.kind } }, { gif: g })} />}
          {pendingMine && <p className="mb-2 text-xs text-ink-muted">{t("pending_hint")}</p>}
          {(send.error || uploadError || composeError) && (
            <div className="mb-2">
              <Notice tone="error">
                {composeError ?? uploadError ?? (send.error instanceof ApiError && send.error.message
                  ? send.error.message
                  : send.error instanceof ApiError && send.error.code === "message_profanity" ? t("profanity") : t("error"))}
              </Notice>
            </div>
          )}
          {editing && (
            <div className="mb-2 flex items-center gap-2 rounded-box border-l-[3px] border-accent bg-surface py-1.5 pl-3 pr-1">
              <Pencil className="h-4 w-4 shrink-0 text-accent-text" strokeWidth={2} aria-hidden />
              <span className="min-w-0 flex-1 text-[13px]">
                <span className="block font-semibold">{t("editing_title")}</span>
                <span className="block truncate text-ink-muted">{quoteText(quoteOf(editing))}</span>
              </span>
              <button type="button" onClick={() => { cancelEdit(); textInput.current?.focus(); }} aria-label={t("cancel_edit")} className="inline-flex h-9 w-9 shrink-0 items-center justify-center rounded-full hover:bg-surface-2">
                <X className="h-4 w-4" />
              </button>
            </div>
          )}
          {replyTo && !editing && (
            <div className="mb-2 flex items-center gap-2 rounded-box border-l-[3px] border-accent bg-surface py-1.5 pl-3 pr-1">
              <span className="min-w-0 flex-1 text-[13px]">
                <span className="block font-semibold">{replyTo.sender_id === meId ? t("replying_to_self") : t("replying_to", { name: nameOf(replyTo.sender_id) })}</span>
                <span className="block truncate text-ink-muted">{quoteText(quoteOf(replyTo))}</span>
              </span>
              <button type="button" onClick={() => setReplyTo(null)} aria-label={t("cancel_reply")} className="inline-flex h-9 w-9 shrink-0 items-center justify-center rounded-full hover:bg-surface-2">
                <X className="h-4 w-4" />
              </button>
            </div>
          )}
          {uploading && <p className="mb-2 text-xs text-ink-muted" aria-live="polite">{t("uploading")}</p>}
          <form className="flex items-end gap-2" onSubmit={(e) => { e.preventDefault(); submit(); }}>
            <div ref={plusRef} className="relative shrink-0">
              <button type="button" onClick={() => setPlus((x) => !x)} aria-label={t("attach")} aria-expanded={plus} disabled={!!editing}
                className="inline-flex h-11 w-11 items-center justify-center rounded-full bg-surface text-ink hover:bg-surface-2 disabled:cursor-not-allowed disabled:opacity-40">
                <Plus className={clsx("h-5 w-5 transition-transform", plus && "rotate-45")} />
              </button>
              {plus && (
                <div className="absolute bottom-12 left-0 z-30 w-[260px] rounded-box bg-surface p-1.5 shadow-float" role="menu">
                  <button type="button" role="menuitem" disabled={uploading} onClick={() => { setPlus(false); fileInput.current?.click(); }}
                    className="flex w-full items-start gap-3 rounded-box px-3 py-2.5 text-left hover:bg-surface-2 disabled:opacity-50">
                    <Images className="mt-0.5 h-5 w-5 shrink-0" strokeWidth={1.8} aria-hidden />
                    <span>
                      <span className="block text-[15px] font-medium">{t("attach_gallery")}</span>
                      <span className="block text-[12.5px] text-ink-muted">{t("attach_gallery_hint")}</span>
                    </span>
                  </button>
                  <button type="button" role="menuitem" onClick={() => { setPlus(false); setPicker(true); }}
                    className="flex min-h-11 w-full items-center gap-3 rounded-box px-3 py-2.5 text-left text-[15px] font-medium hover:bg-surface-2">
                    <Aperture className="h-5 w-5 shrink-0" strokeWidth={1.8} aria-hidden />
                    {t("attach_my_photos")}
                  </button>
                  <button type="button" role="menuitem" onClick={() => { setPlus(false); shareLocation(); }}
                    className="flex min-h-11 w-full items-center gap-3 rounded-box px-3 py-2.5 text-left text-[15px] font-medium hover:bg-surface-2">
                    <LocateFixed className="h-5 w-5 shrink-0" strokeWidth={1.8} aria-hidden />
                    {t("attach_location")}
                  </button>
                </div>
              )}
            </div>
            <button type="button" onClick={() => setGifs((x) => !x)} aria-label={t("gif_button")} aria-expanded={gifs} disabled={!!editing}
              className={clsx("inline-flex h-11 w-11 shrink-0 items-center justify-center rounded-full hover:bg-surface-2 disabled:cursor-not-allowed disabled:opacity-40", gifs ? "bg-accent-tint text-accent-text" : "bg-surface text-ink")}>
              <Smile className="h-5 w-5" />
            </button>
            <input ref={fileInput} type="file" accept={IMAGE_TYPES} className="sr-only" tabIndex={-1} aria-hidden onChange={(e) => sendImage(e.target.files?.[0])} />
            <textarea
              ref={textInput}
              value={text}
              onChange={(e) => {
                const next = e.target.value;
                // ":D " → "😄 " (yalnızca tek başına duran ifadeler; "10:30" ve adresler değişmez)
                const r = emoticonOnType(text, next, e.target.selectionStart ?? next.length);
                if (r) caretAfter.current = r.caret;
                setText(r ? r.text : next);
                setComposeError(null);
              }}
              onPaste={(e) => {
                if (editing) return; // düzenlerken görsel eklenmez; metin olduğu gibi yapıştırılır
                const { files, unsupported } = imageFiles(e.clipboardData);
                if (!files.length && !unsupported) return; // düz metin yapıştırma olduğu gibi
                e.preventDefault();
                // Panoda görselin yanında metin de varsa metin imlece eklenir
                const plain = e.clipboardData.getData("text/plain");
                // Finder/Gezgin'den kopyalanan dosyada metin yalnızca dosya adıdır; eklenmez
                if (plain && !files.some((f) => f.name === plain.trim())) {
                  const el = e.currentTarget;
                  const a = el.selectionStart ?? text.length, b = el.selectionEnd ?? text.length;
                  caretAfter.current = a + plain.length;
                  setText(text.slice(0, a) + plain + text.slice(b));
                }
                sendImages(files, unsupported);
              }}
              onKeyDown={(e) => {
                if (e.nativeEvent.isComposing) return;
                if (e.key === "Enter" && !e.shiftKey) { e.preventDefault(); submit(); }
                else if (e.key === "Escape" && editing) { e.preventDefault(); e.stopPropagation(); cancelEdit(); }
                else if (e.key === "ArrowUp" && !editing && !text && cid && !selecting && !e.altKey && !e.metaKey && !e.ctrlKey && !e.shiftKey && editLast()) e.preventDefault();
              }}
              rows={1}
              maxLength={4000}
              placeholder={t("placeholder")}
              aria-label={editing ? t("editing_title") : t("placeholder")}
              aria-describedby={editing ? "edit-hint" : undefined}
              className="max-h-40 min-h-11 flex-1 resize-none rounded-[22px] border border-transparent bg-surface px-4 py-2.5 text-[15px] leading-snug outline-none [field-sizing:content] focus:border-accent"
            />
            {editing && <span id="edit-hint" className="sr-only">{t("edit_hint")}</span>}
            <button type="submit"
              disabled={editing ? !text.trim() && !(editing.photo || editing.image || editing.gif || editing.location) : !text.trim() || (!cid && send.isPending)}
              aria-label={editing ? t("save_edit") : t("send")}
              className="inline-flex h-11 w-11 shrink-0 items-center justify-center rounded-full bg-accent text-accent-ink transition-opacity disabled:opacity-40">
              {editing ? <Check className="h-5 w-5" strokeWidth={2.4} /> : <SendHorizontal className="h-[18px] w-[18px]" />}
            </button>
          </form>
        </div>
      )}
      {msgMenu && (
        <MessageMenu
          anchor={msgMenu.rect}
          mine={msgMenu.m.sender_id === meId}
          myEmoji={msgMenu.m.reactions?.find((r) => r.user_id === meId)?.emoji ?? null}
          onReact={(e) => { toggleReaction(msgMenu.m, e); setMsgMenu(null); }}
          onClose={closeMsgMenu}
          items={[
            { label: t("reply"), onClick: () => { setReplyTo(msgMenu.m); textInput.current?.focus(); } },
            ...(msgMenu.m.body ? [{ label: t("copy"), onClick: () => void navigator.clipboard?.writeText(msgMenu.m.body!) }] : []),
            ...(msgMenu.m.sender_id !== meId ? [{ label: t("report"), danger: true, onClick: () => setReporting(msgMenu.m.id) }] : []),
            ...(msgMenu.editable ? [{ label: t("edit"), onClick: () => startEdit(msgMenu.m) }] : []),
            ...(canPin && !isSystem(msgMenu.m) && !isRemoved(msgMenu.m)
              ? pinned?.message.id === msgMenu.m.id
                ? [{ label: t("unpin"), onClick: () => pin.mutate(null) }]
                : [{ label: t("pin"), onClick: () => pin.mutate(msgMenu.m.id) }]
              : []),
            ...(msgMenu.m.sender_id === meId ? [
              { label: t("select"), onClick: () => startSelection(msgMenu.m.id) },
              { label: t("delete"), danger: true, onClick: () => setConfirmDelete([msgMenu.m.id]) },
            ] : []),
          ]}
        />
      )}
      <ConfirmDialog
        open={!!confirmDelete}
        title={confirmDelete && confirmDelete.length > 1 ? t("delete_confirm_many", { count: confirmDelete.length }) : t("delete_confirm_one")}
        body={gid
          ? (confirmDelete && confirmDelete.length > 1 ? tg("delete_confirm_many_body") : tg("delete_confirm_one_body"))
          : confirmDelete && confirmDelete.length > 1 ? t("delete_confirm_many_body", { name: otherName }) : t("delete_confirm_one_body", { name: otherName })}
        confirmLabel={t("delete")}
        cancelLabel={t("cancel")}
        onConfirm={() => confirmDelete && void deleteForEveryone(confirmDelete)}
        onClose={() => setConfirmDelete(null)}
      />
      <ConfirmDialog
        open={confirmUnpin}
        title={t("unpin_confirm")}
        body={gid ? tg("unpin_confirm_body") : t("unpin_confirm_body", { name: otherName })}
        confirmLabel={t("unpin")}
        cancelLabel={t("cancel")}
        onConfirm={() => pin.mutate(null)}
        onClose={() => setConfirmUnpin(false)}
      />
      {toast && (
        <div role="alert" className="fixed inset-x-4 bottom-24 z-50 mx-auto flex max-w-sm items-center gap-2 rounded-box bg-ink px-4 py-3 text-[14.5px] text-bg shadow-float">
          <AlertCircle className="h-4 w-4 shrink-0" strokeWidth={2} aria-hidden />
          <span className="min-w-0 flex-1">{toast}</span>
          <button type="button" onClick={() => setToast(null)} aria-label={t("close")} className="inline-flex h-8 w-8 shrink-0 items-center justify-center rounded-full hover:bg-white/10">
            <X className="h-4 w-4" />
          </button>
        </div>
      )}
      {reporting && <ReportDialog targetType="message" targetId={reporting} open onClose={() => setReporting(null)} />}
      <MyPhotoPicker open={picker} onClose={() => setPicker(false)} title={t("attach_photo")} busy={send.isPending} onPick={(p) => sendWith({ photo_id: p.id }, { photo: p })} />
    </div>
  );
}
