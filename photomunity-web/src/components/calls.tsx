"use client";

/**
 * Birebir sesli/görüntülü arama (LiveKit). Uygulama kabuğunda bir kez bağlanan `CallProvider`:
 * - gerçek zamanlı {type: "call"} olaylarını dinler (gelen arama her sayfada çalar),
 * - arama başlatma, cevaplama, reddetme ve bitirme akışını yönetir,
 * - gelen arama penceresi, "Aranıyor…" katmanı, görüşme ekranı ve küçültülmüş pencereyi çizer.
 * `livekit-client` yalnızca medya gerektiğinde dinamik olarak yüklenir.
 */

import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import clsx from "clsx";
import {
  AlertCircle, Maximize2, Mic, MicOff, Minimize2, Phone, PhoneIncoming, PhoneMissed, PhoneOff, PhoneOutgoing, SwitchCamera, Video, VideoOff, Volume2, X,
} from "lucide-react";
import { useLocale, useTranslations } from "next-intl";
import { createContext, useCallback, useContext, useEffect, useMemo, useRef, useState } from "react";
import type { LocalTrack, LocalVideoTrack, RemoteTrack, Room } from "livekit-client";
import { ApiError, api } from "@/lib/api";
import { useMe } from "@/lib/hooks";
import { CALL_EVENT, REALTIME_RECONNECTED_EVENT } from "@/lib/realtime";
import type { CallConfig, CallKind, CallOut, CallPermission, ChatMessage, Me, UserCard } from "@/lib/types";
import { Avatar } from "./Avatar";
import { Notice } from "./ui";

// ---------- Yardımcılar ----------

const TERMINAL = new Set(["ended", "declined", "missed", "cancelled"]);

/** Görüşme süresi: 0:42, 12:05, 1:02:09 */
function clock(sec: number) {
  const s = Math.max(0, Math.floor(sec));
  const h = Math.floor(s / 3600), m = Math.floor((s % 3600) / 60), r = s % 60;
  const pad = (n: number) => String(n).padStart(2, "0");
  return h ? `${h}:${pad(m)}:${pad(r)}` : `${m}:${pad(r)}`;
}

/** Arama kaydındaki süre: "45 sn", "3 dk", "1 sa 5 dk" */
export function useDurationText() {
  const t = useTranslations("calls");
  return (sec: number | null | undefined) => {
    const s = Math.max(0, Math.round(sec ?? 0));
    if (s < 60) return t("dur_sec", { s });
    const m = Math.round(s / 60);
    if (m < 60) return t("dur_min", { m });
    return t("dur_hour", { h: Math.floor(m / 60), m: m % 60 });
  };
}

/** Sohbetteki arama kaydının metni (sohbet listesi önizlemesi ve sohbet içi satır). */
export function useCallHistoryText(meId: string | undefined) {
  const t = useTranslations("calls");
  const dur = useDurationText();
  return (m: Pick<ChatMessage, "system" | "sender_id">) => {
    const c = m.system?.call;
    if (!c) return "";
    const outgoing = (m.system?.actor?.id ?? m.sender_id) === meId;
    switch (c.status) {
      case "completed": return t("hist_completed", { kind: c.kind, duration: dur(c.duration_sec) });
      case "missed": return outgoing ? t("hist_missed_out", { kind: c.kind }) : t("hist_missed_in", { kind: c.kind });
      case "declined": return t("hist_declined", { kind: c.kind });
      case "cancelled": return t("hist_cancelled", { kind: c.kind });
      default: return "";
    }
  };
}

export function isCallRecord(m: Pick<ChatMessage, "system">) {
  return m.system?.code === "call" && !!m.system.call;
}

type MediaError = "denied" | "notfound" | "busy" | "insecure" | "other";

function mediaErrorOf(e: unknown): MediaError {
  const name = e instanceof Error || e instanceof DOMException ? e.name : "";
  if (name === "NotAllowedError" || name === "SecurityError" || name === "PermissionDeniedError") return "denied";
  if (name === "NotFoundError" || name === "OverconstrainedError" || name === "DevicesNotFoundError") return "notfound";
  if (name === "NotReadableError" || name === "TrackStartError" || name === "AbortError") return "busy";
  return "other";
}

/**
 * Basit WebAudio zil sesi (dosya indirmeden). "ring": gelen arama (çift çalma), "ringback": arayan tarafta bekleme sesi.
 * Tarayıcı sesi henüz izin vermediyse (sayfayla etkileşim yok) ilk dokunuşta başlar; bunun dışında sessiz kalır.
 */
function startTone(pattern: "ring" | "ringback"): () => void {
  if (typeof window === "undefined") return () => {};
  const Ctx = window.AudioContext ?? (window as unknown as { webkitAudioContext?: typeof AudioContext }).webkitAudioContext;
  if (!Ctx) return () => {};
  let ctx: AudioContext;
  try {
    ctx = new Ctx();
  } catch {
    return () => {};
  }
  const gain = ctx.createGain();
  gain.gain.value = 0;
  gain.connect(ctx.destination);
  const oscs = (pattern === "ring" ? [440, 480] : [425]).map((f) => {
    const o = ctx.createOscillator();
    o.type = "sine";
    o.frequency.value = f;
    o.connect(gain);
    o.start();
    return o;
  });
  const vol = pattern === "ring" ? 0.07 : 0.035;
  // [başlangıç, bitiş] saniye; döngü uzunluğu
  const bursts: [number, number][] = pattern === "ring" ? [[0, 0.4], [0.6, 1.0]] : [[0, 1.0]];
  const period = pattern === "ring" ? 3000 : 4000;
  const beat = () => {
    if (ctx.state !== "running") return;
    const now = ctx.currentTime + 0.02;
    for (const [a, b] of bursts) {
      gain.gain.setValueAtTime(0, now + a);
      gain.gain.linearRampToValueAtTime(vol, now + a + 0.03);
      gain.gain.setValueAtTime(vol, now + b - 0.03);
      gain.gain.linearRampToValueAtTime(0, now + b);
    }
  };
  const unlock = () => void ctx.resume().then(beat).catch(() => {});
  void ctx.resume().then(beat).catch(() => {});
  window.addEventListener("pointerdown", unlock, { once: true });
  window.addEventListener("keydown", unlock, { once: true });
  const id = setInterval(beat, period);
  return () => {
    clearInterval(id);
    window.removeEventListener("pointerdown", unlock);
    window.removeEventListener("keydown", unlock);
    oscs.forEach((o) => { try { o.stop(); } catch { /* zaten durdu */ } });
    void ctx.close().catch(() => {});
  };
}

function useNow(active: boolean) {
  const [now, setNow] = useState(() => Date.now());
  useEffect(() => {
    if (!active) return;
    const id = setInterval(() => setNow(Date.now()), 1000);
    return () => clearInterval(id);
  }, [active]);
  return now;
}

/** Görüntü parçasını <video> öğesine bağlar; değişince ya da kaldırılınca ayırır. */
function VideoView({ track, mirror, className, label }: { track: LocalVideoTrack | RemoteTrack; mirror?: boolean; className?: string; label: string }) {
  const ref = useRef<HTMLVideoElement>(null);
  useEffect(() => {
    const el = ref.current;
    if (!el) return;
    track.attach(el);
    return () => {
      track.detach(el);
    };
  }, [track]);
  return <video ref={ref} autoPlay playsInline muted aria-label={label} className={clsx(className, mirror && "-scale-x-100")} />;
}

// ---------- Durum ----------

type View =
  /** Arama isteği gönderilmeden önce kamera/mikrofon izni alınıyor */
  | { t: "preparing"; kind: CallKind; peer: UserCard }
  | { t: "outgoing"; call: CallOut }
  | { t: "incoming"; call: CallOut; busy?: boolean; error?: string | null }
  | { t: "active"; call: CallOut }
  /** Sayfa yenilendi/başka sekme: sunucuda süren arama (katıl ya da bitir) */
  | { t: "resume"; call: CallOut }
  /** Kısa bilgi; `sticky` olanlar (izin hatası) kullanıcı kapatana kadar kalır */
  | { t: "notice"; peer: UserCard | null; kind: CallKind; title: string; message?: string; sticky?: boolean };

type Media = {
  micOn: boolean;
  camOn: boolean;
  localVideo: LocalVideoTrack | null;
  remoteVideo: RemoteTrack | null;
  remoteCamOn: boolean;
  remoteMicOn: boolean;
  remoteJoined: boolean;
  connecting: boolean;
  connError: boolean;
  reconnecting: boolean;
  needsAudio: boolean;
  canSwitch: boolean;
  /** Görüşmenin başladığı an (ms); süre sayacı */
  startedAt: number | null;
  info: string | null;
};

const EMPTY_MEDIA: Media = {
  micOn: true, camOn: false, localVideo: null, remoteVideo: null, remoteCamOn: false, remoteMicOn: true, remoteJoined: false,
  connecting: false, connError: false, reconnecting: false, needsAudio: false, canSwitch: false, startedAt: null, info: null,
};

type CallApi = {
  /** Sunucuda aramalar açık mı (GET /calls/config) */
  enabled: boolean;
  /** Bu sekmede süren/çalan bir arama var mı */
  busy: boolean;
  start: (conversationId: string, kind: CallKind, peer: UserCard) => void;
};

const CallContext = createContext<CallApi>({ enabled: false, busy: false, start: () => {} });

export function useCalls() {
  return useContext(CallContext);
}

export function useCallConfig(enabled = true) {
  return useQuery({
    queryKey: ["calls-config"],
    enabled,
    queryFn: () => api<CallConfig>("calls/config"),
    staleTime: 5 * 60_000,
    retry: false,
  });
}

// ---------- Sağlayıcı ----------

/**
 * Arama sürerken (çalma dahil) ekranın kararmasını/kilitlenmesini engeller (Screen Wake Lock API).
 * Sekme arka plana geçince tarayıcı kilidi bırakır; sekme yeniden görünür olunca tekrar istenir.
 */
function useScreenWakeLock(active: boolean) {
  useEffect(() => {
    if (!active || typeof navigator === "undefined" || !("wakeLock" in navigator)) return;
    let lock: WakeLockSentinel | null = null;
    let cancelled = false;
    const request = async () => {
      try {
        if (document.visibilityState !== "visible") return;
        lock = await navigator.wakeLock.request("screen");
        if (cancelled) void lock.release().catch(() => {});
      } catch { /* pil tasarrufu ya da izin: sessizce geç */ }
    };
    const onVisible = () => {
      if (document.visibilityState === "visible" && (!lock || lock.released)) void request();
    };
    void request();
    document.addEventListener("visibilitychange", onVisible);
    return () => {
      cancelled = true;
      document.removeEventListener("visibilitychange", onVisible);
      if (lock && !lock.released) void lock.release().catch(() => {});
    };
  }, [active]);
}

export function CallProvider({ children }: { children: React.ReactNode }) {
  const { data: me } = useMe();
  const config = useCallConfig(!!me);
  const enabled = !!me && !!config.data?.enabled;
  const t = useTranslations("calls");
  const qc = useQueryClient();

  const [view, setView] = useState<View | null>(null);
  const viewRef = useRef<View | null>(null);
  useScreenWakeLock(!!view && (view.t === "outgoing" || view.t === "incoming" || view.t === "active" || view.t === "preparing"));
  const [media, setMedia] = useState<Media>(EMPTY_MEDIA);
  const [minimized, setMinimized] = useState(false);
  const [toast, setToast] = useState<string | null>(null);

  const roomRef = useRef<Room | null>(null);
  const tracksRef = useRef<LocalTrack[]>([]);
  const credsRef = useRef<{ url: string | null; token: string | null } | null>(null);
  /** Bitirmeyi/ayrılmayı bu sekme başlattı: gelen olaylar ikinci kez bilgi göstermesin */
  const selfEndingRef = useRef(false);
  const leavingRef = useRef(false);
  const audioBox = useRef<HTMLDivElement>(null);
  const meRef = useRef<Me | null | undefined>(me);
  useEffect(() => {
    meRef.current = me;
  }, [me]);
  const configUrl = config.data?.url ?? null;

  const show = useCallback((v: View | null) => {
    viewRef.current = v;
    setView(v);
    if (!v || v.t !== "active") setMinimized(false);
  }, []);
  const patch = useCallback((p: Partial<Media>) => setMedia((m) => ({ ...m, ...p })), []);

  const peerOf = useCallback((c: CallOut) => (c.caller.id === meRef.current?.id ? c.callee : c.caller), []);
  const isCaller = useCallback((c: CallOut) => c.caller.id === meRef.current?.id, []);

  /** Odayı ve yerel kamera/mikrofonu kapatır. */
  const teardown = useCallback(() => {
    leavingRef.current = true;
    const room = roomRef.current;
    roomRef.current = null;
    if (room) void room.disconnect().catch(() => {});
    tracksRef.current.forEach((tr) => tr.stop());
    tracksRef.current = [];
    credsRef.current = null;
    if (audioBox.current) audioBox.current.replaceChildren();
    setMedia(EMPTY_MEDIA);
  }, []);

  const refreshHistory = useCallback((c: CallOut) => {
    qc.invalidateQueries({ queryKey: ["messages", c.conversation_id] });
    qc.invalidateQueries({ queryKey: ["conversations"] });
  }, [qc]);

  /** Sunucudan gelen bitmiş arama için karşı tarafa göre kısa bilgi metni. */
  const endNote = useCallback((c: CallOut) => {
    const name = peerOf(c).display_name;
    const caller = isCaller(c);
    switch (c.status) {
      case "ended": return c.duration_sec ? t("ended_duration", { duration: clock(c.duration_sec) }) : t("ended");
      case "declined": return caller ? t("declined_by", { name }) : t("ended");
      case "missed": return caller ? t("no_answer", { name }) : t("missed");
      case "cancelled": return caller ? t("ended") : t("cancelled_by", { name });
      default: return t("ended");
    }
  }, [peerOf, isCaller, t]);

  const finishWithNote = useCallback((c: CallOut, title: string) => {
    teardown();
    refreshHistory(c);
    show({ t: "notice", peer: peerOf(c), kind: c.kind, title });
  }, [teardown, refreshHistory, show, peerOf]);

  /** Kamera/mikrofonu açar. Görüntülü aramada kamera yoksa sesliye düşer. */
  const acquire = useCallback(async (kind: CallKind): Promise<{ ok: true; videoFallback: boolean } | { ok: false; error: MediaError }> => {
    if (typeof window !== "undefined" && !window.isSecureContext) return { ok: false, error: "insecure" };
    if (!navigator.mediaDevices?.getUserMedia) return { ok: false, error: "other" };
    const lk = await import("livekit-client");
    const audio = { echoCancellation: true, noiseSuppression: true, autoGainControl: true };
    let tracks: LocalTrack[];
    let videoFallback = false;
    try {
      tracks = await lk.createLocalTracks({
        audio,
        video: kind === "video" ? { facingMode: "user", resolution: lk.VideoPresets.h720.resolution } : false,
      });
    } catch (e) {
      const err = mediaErrorOf(e);
      if (kind !== "video" || err === "denied") return { ok: false, error: err };
      // Kamera yok/meşgul: yalnızca mikrofonla devam et
      try {
        tracks = await lk.createLocalTracks({ audio, video: false });
        videoFallback = true;
      } catch (e2) {
        return { ok: false, error: mediaErrorOf(e2) };
      }
    }
    tracksRef.current.forEach((tr) => tr.stop());
    tracksRef.current = tracks;
    const video = tracks.find((tr) => tr.kind === lk.Track.Kind.Video) as LocalVideoTrack | undefined;
    let canSwitch = false;
    try {
      canSwitch = !!video && (await navigator.mediaDevices.enumerateDevices()).filter((d) => d.kind === "videoinput").length > 1;
    } catch { /* cihaz listesi alınamadı */ }
    leavingRef.current = false;
    setMedia({ ...EMPTY_MEDIA, micOn: true, camOn: !!video, localVideo: video ?? null, canSwitch, info: videoFallback ? t("camera_fallback") : null });
    return { ok: true, videoFallback };
  }, [t]);

  const mediaMessage = useCallback((err: MediaError, kind: CallKind) => {
    switch (err) {
      case "denied": return kind === "video" ? t("permission_denied_video") : t("permission_denied_audio");
      case "notfound": return t("device_not_found");
      case "busy": return t("device_busy");
      case "insecure": return t("insecure");
      default: return t("device_error");
    }
  }, [t]);

  /** LiveKit odasına bağlanır ve yerel parçaları yayınlar. */
  const connect = useCallback(async (c: CallOut) => {
    const creds = credsRef.current;
    const url = creds?.url ?? c.url ?? configUrl;
    if (!url || !creds?.token) {
      patch({ connError: true, connecting: false });
      return;
    }
    if (roomRef.current) return;
    patch({ connecting: true, connError: false });
    const lk = await import("livekit-client");
    const room = new lk.Room({ adaptiveStream: true, dynacast: true });
    roomRef.current = room;
    leavingRef.current = false;
    const { RoomEvent, Track } = lk;
    const callId = c.id;
    /** Bağlantı kurulmadan gelen "disconnected" (bağlanma hatası) aşağıdaki catch'te işlenir */
    let joinedRoom = false;

    room
      .on(RoomEvent.TrackSubscribed, (track) => {
        if (track.kind === Track.Kind.Video) patch({ remoteVideo: track, remoteCamOn: !track.isMuted });
        else if (track.kind === Track.Kind.Audio) {
          const el = track.attach();
          audioBox.current?.appendChild(el);
          patch({ remoteMicOn: !track.isMuted });
        }
      })
      .on(RoomEvent.TrackUnsubscribed, (track) => {
        track.detach().forEach((el) => el.remove());
        if (track.kind === Track.Kind.Video) patch({ remoteVideo: null, remoteCamOn: false });
      })
      .on(RoomEvent.TrackMuted, (pub, participant) => {
        if (participant === room.localParticipant) return;
        if (pub.kind === Track.Kind.Video) patch({ remoteCamOn: false });
        else patch({ remoteMicOn: false });
      })
      .on(RoomEvent.TrackUnmuted, (pub, participant) => {
        if (participant === room.localParticipant) return;
        if (pub.kind === Track.Kind.Video) patch({ remoteCamOn: true });
        else patch({ remoteMicOn: true });
      })
      .on(RoomEvent.ParticipantConnected, () => {
        setMedia((m) => ({ ...m, remoteJoined: true, startedAt: m.startedAt ?? Date.now() }));
      })
      .on(RoomEvent.ParticipantDisconnected, () => {
        // Karşı taraf odadan ayrıldı (sekmeyi kapattı vb.): aramayı bitir
        const v = viewRef.current;
        if (!v || v.t !== "active" || v.call.id !== callId || leavingRef.current) return;
        selfEndingRef.current = true;
        void api<CallOut>(`calls/${callId}/end`, { method: "POST" }).catch(() => null);
        finishWithNote(v.call, t("remote_left", { name: peerOf(v.call).display_name }));
      })
      .on(RoomEvent.AudioPlaybackStatusChanged, () => patch({ needsAudio: !room.canPlaybackAudio }))
      .on(RoomEvent.Reconnecting, () => patch({ reconnecting: true }))
      .on(RoomEvent.Reconnected, () => patch({ reconnecting: false }))
      .on(RoomEvent.Disconnected, () => {
        if (!joinedRoom || leavingRef.current || roomRef.current !== room) return;
        roomRef.current = null;
        // Sunucu odayı kapattı (karşı taraf bitirdi) ya da bağlantı koptu: son durumu sor
        void api<CallOut>(`calls/${callId}`).then(
          (fresh) => {
            const v = viewRef.current;
            if (!v || v.t !== "active" || v.call.id !== callId) return;
            if (TERMINAL.has(fresh.status)) finishWithNote(fresh, endNote(fresh));
            else {
              selfEndingRef.current = true;
              void api(`calls/${callId}/end`, { method: "POST" }).catch(() => null);
              finishWithNote(fresh, t("connection_lost"));
            }
          },
          () => {
            const v = viewRef.current;
            if (v && v.t === "active" && v.call.id === callId) finishWithNote(v.call, t("connection_lost"));
          },
        );
      });

    try {
      await room.connect(url, creds.token);
      joinedRoom = true;
      if (roomRef.current !== room) {
        void room.disconnect();
        return;
      }
      for (const tr of tracksRef.current) await room.localParticipant.publishTrack(tr);
      const joined = room.remoteParticipants.size > 0;
      setMedia((m) => ({
        ...m,
        connecting: false,
        remoteJoined: m.remoteJoined || joined,
        startedAt: m.startedAt ?? (joined ? Date.now() : null),
        needsAudio: !room.canPlaybackAudio,
      }));
    } catch {
      if (roomRef.current === room) roomRef.current = null;
      void room.disconnect().catch(() => {});
      patch({ connecting: false, connError: true });
    }
  }, [configUrl, patch, finishWithNote, endNote, peerOf, t]);

  /** Sunucudan (gerçek zamanlı, yoklama ya da yanıt) gelen arama durumunu ekrana işler. */
  const apply = useCallback((c: CallOut) => {
    const me = meRef.current;
    if (!me) return;
    const v = viewRef.current;
    const current = v && "call" in v ? v.call : null;
    if (!current || current.id !== c.id) {
      // Yeni gelen arama: yalnızca boştayken (ya da kısa bilgi gösterilirken)
      if (c.status === "ringing" && c.callee.id === me.id && (!v || v.t === "notice")) {
        selfEndingRef.current = false;
        show({ t: "incoming", call: c });
      }
      if (TERMINAL.has(c.status)) refreshHistory(c);
      return;
    }
    if (!v || !("call" in v)) return;
    if (c.status === "ringing") {
      show({ ...v, call: c } as View);
      return;
    }
    if (c.status === "ongoing") {
      if (v.t === "outgoing") {
        show({ t: "active", call: c });
        setMedia((m) => ({ ...m, startedAt: m.startedAt ?? Date.now() }));
        void connect(c);
      } else if (v.t === "incoming" && !v.busy) {
        // Başka bir cihazda/sekmede cevaplandı
        teardown();
        show({ t: "notice", peer: peerOf(c), kind: c.kind, title: t("answered_elsewhere") });
      } else {
        show({ ...v, call: c } as View);
      }
      return;
    }
    // Bitti
    if (selfEndingRef.current) return;
    finishWithNote(c, endNote(c));
  }, [show, connect, teardown, finishWithNote, endNote, peerOf, refreshHistory, t]);

  // Gerçek zamanlı olaylar
  useEffect(() => {
    const onCall = (e: Event) => apply((e as CustomEvent<CallOut>).detail);
    window.addEventListener(CALL_EVENT, onCall);
    return () => window.removeEventListener(CALL_EVENT, onCall);
  }, [apply]);

  /** Sunucudaki etkin aramayı sorar (açılış, yeniden bağlanma). */
  const checkActive = useCallback(async () => {
    if (!meRef.current) return;
    const v = viewRef.current;
    if (v && "call" in v) {
      const fresh = await api<CallOut>(`calls/${v.call.id}`).catch(() => null);
      if (fresh) apply(fresh);
      return;
    }
    const c = await api<CallOut | null>("calls/active").catch(() => null);
    if (!c || viewRef.current) return;
    if (c.status === "ringing" && c.callee.id === meRef.current.id) show({ t: "incoming", call: c });
    else if (c.status === "ringing" || c.status === "ongoing") show({ t: "resume", call: c });
  }, [apply, show]);

  const meId = me?.id;
  useEffect(() => {
    if (!meId || !enabled) return;
    void checkActive();
    const onReconnect = () => void checkActive();
    window.addEventListener(REALTIME_RECONNECTED_EVENT, onReconnect);
    return () => window.removeEventListener(REALTIME_RECONNECTED_EVENT, onReconnect);
  }, [meId, enabled, checkActive]);

  // Oturum kapandı: her şeyi kapat
  useEffect(() => {
    if (me === null && viewRef.current) {
      teardown();
      show(null);
    }
  }, [me, teardown, show]);

  // Çalarken WebSocket koparsa yedek: durum yoklaması (sunucu 40 sn sonra "cevapsız" yapar)
  const ringingId = view && (view.t === "incoming" || view.t === "outgoing") ? view.call.id : null;
  const activeId = view?.t === "active" ? view.call.id : null;
  useEffect(() => {
    const id = ringingId ?? activeId;
    if (!id) return;
    const timer = setInterval(() => {
      void api<CallOut>(`calls/${id}`).then((c) => {
        // Bu sekmede bağlanmamış "ongoing" olayı yalnızca durumu günceller
        apply(c);
      }, (e) => {
        if (e instanceof ApiError && e.status === 404) {
          const v = viewRef.current;
          if (v && "call" in v && v.call.id === id) { teardown(); show(null); }
        }
      });
    }, ringingId ? 4000 : 10_000);
    return () => clearInterval(timer);
  }, [ringingId, activeId, apply, teardown, show]);

  // Zil ve bekleme sesi
  const tone = view?.t === "incoming" && !view.busy ? "ring" : view?.t === "outgoing" ? "ringback" : null;
  useEffect(() => {
    if (!tone) return;
    return startTone(tone);
  }, [tone]);

  // Gelen aramada sekme başlığı
  const incomingName = view?.t === "incoming" ? view.call.caller.display_name : null;
  useEffect(() => {
    if (!incomingName) return;
    const prev = document.title;
    document.title = t("incoming_title", { name: incomingName });
    return () => { document.title = prev; };
  }, [incomingName, t]);

  // Kısa bilgiler kendiliğinden kapanır
  useEffect(() => {
    if (view?.t !== "notice" || view.sticky) return;
    const id = setTimeout(() => viewRef.current === view && show(null), 3000);
    return () => clearTimeout(id);
  }, [view, show]);

  useEffect(() => {
    if (!toast) return;
    const id = setTimeout(() => setToast(null), 5000);
    return () => clearTimeout(id);
  }, [toast]);

  // Sekme kapanırken: çalan/süren aramayı bitir (karşı taraf boşuna çalmasın)
  useEffect(() => {
    const onHide = (e: PageTransitionEvent) => {
      if (e.persisted) return;
      const v = viewRef.current;
      if (!v || !(v.t === "outgoing" || v.t === "active")) return;
      try {
        void fetch(`/api/proxy/calls/${v.call.id}/end`, { method: "POST", keepalive: true, headers: { "content-type": "application/json" } });
      } catch { /* sayfa kapanıyor */ }
    };
    window.addEventListener("pagehide", onHide);
    return () => window.removeEventListener("pagehide", onHide);
  }, []);

  // Sağlayıcı kaldırılırsa medya kapanır
  useEffect(() => () => teardown(), [teardown]);

  // ---------- Eylemler ----------

  const start = useCallback(async (conversationId: string, kind: CallKind, peer: UserCard) => {
    // await sonrası güncel değeri okumak için (TS daraltması await'i bilmez)
    const viewNow = (): View | null => viewRef.current;
    if (viewNow() && viewNow()!.t !== "notice") {
      setToast(t("busy_already"));
      return;
    }
    selfEndingRef.current = false;
    show({ t: "preparing", kind, peer });
    const got = await acquire(kind);
    if (viewNow()?.t !== "preparing") {
      // Bu arada iptal edildi
      tracksRef.current.forEach((tr) => tr.stop());
      tracksRef.current = [];
      return;
    }
    if (!got.ok) {
      show({ t: "notice", peer, kind, title: t("permission_title"), message: mediaMessage(got.error, kind), sticky: true });
      return;
    }
    try {
      const c = await api<CallOut>("calls", { method: "POST", body: { conversation_id: conversationId, kind } });
      if (viewNow()?.t !== "preparing") {
        // Hazırlanırken iptal edildi; sunucudaki aramayı da kapat
        void api(`calls/${c.id}/end`, { method: "POST" }).catch(() => null);
        return;
      }
      credsRef.current = { url: c.url, token: c.token };
      if (c.status === "ongoing") {
        show({ t: "active", call: c });
        void connect(c);
      } else show({ t: "outgoing", call: c });
    } catch (e) {
      teardown();
      show(null);
      setToast(e instanceof ApiError && e.message ? e.message : t("error"));
    }
  }, [acquire, connect, mediaMessage, show, teardown, t]);

  const accept = useCallback(async () => {
    const v = viewRef.current;
    if (!v || v.t !== "incoming" || v.busy) return;
    const call = v.call;
    selfEndingRef.current = false;
    show({ t: "incoming", call, busy: true });
    const got = await acquire(call.kind);
    const cur = viewRef.current;
    if (!cur || !("call" in cur) || cur.call.id !== call.id) {
      tracksRef.current.forEach((tr) => tr.stop());
      tracksRef.current = [];
      return;
    }
    if (!got.ok) {
      show({ t: "incoming", call: cur.call, busy: false, error: mediaMessage(got.error, call.kind) });
      return;
    }
    show({ t: "active", call: cur.call });
    patch({ connecting: true });
    try {
      const c = await api<CallOut>(`calls/${call.id}/accept`, { method: "POST" });
      credsRef.current = { url: c.url, token: c.token };
      const now = viewRef.current;
      if (!now || now.t !== "active" || now.call.id !== c.id) return;
      show({ t: "active", call: c });
      setMedia((m) => ({ ...m, startedAt: m.startedAt ?? (c.answered_at ? new Date(c.answered_at).getTime() : Date.now()) }));
      void connect(c);
    } catch (e) {
      teardown();
      show(null);
      setToast(e instanceof ApiError && e.message ? e.message : t("accept_failed"));
    }
  }, [acquire, connect, mediaMessage, patch, show, teardown, t]);

  const decline = useCallback(() => {
    const v = viewRef.current;
    if (!v || v.t !== "incoming") return;
    selfEndingRef.current = true;
    void api<CallOut>(`calls/${v.call.id}/decline`, { method: "POST" }).then(refreshHistory, () => null);
    teardown();
    show(null);
  }, [refreshHistory, teardown, show]);

  /** Çalarken iptal, görüşmedeyken bitir. */
  const hangUp = useCallback(() => {
    const v = viewRef.current;
    if (!v) return;
    if (v.t === "preparing") {
      teardown();
      show(null);
      return;
    }
    if (!("call" in v)) {
      show(null);
      return;
    }
    selfEndingRef.current = true;
    const wasActive = v.t === "active";
    const call = v.call;
    const started = media.startedAt;
    teardown();
    void api<CallOut>(`calls/${call.id}/end`, { method: "POST" }).then(refreshHistory, () => null);
    if (wasActive) {
      const title = started ? t("ended_duration", { duration: clock((Date.now() - started) / 1000) }) : t("ended");
      show({ t: "notice", peer: peerOf(call), kind: call.kind, title });
    } else show(null);
  }, [media.startedAt, peerOf, refreshHistory, show, teardown, t]);

  /** Yenilenen sayfada süren görüşmeye yeniden katıl. */
  const rejoin = useCallback(async () => {
    const v = viewRef.current;
    if (!v || v.t !== "resume") return;
    let c: CallOut;
    try {
      c = await api<CallOut>(`calls/${v.call.id}`);
    } catch (e) {
      show(null);
      setToast(e instanceof ApiError && e.message ? e.message : t("error"));
      return;
    }
    if (TERMINAL.has(c.status)) {
      show({ t: "notice", peer: peerOf(c), kind: c.kind, title: endNote(c) });
      return;
    }
    const got = await acquire(c.kind);
    if (!got.ok) {
      show({ t: "notice", peer: peerOf(c), kind: c.kind, title: t("permission_title"), message: mediaMessage(got.error, c.kind), sticky: true });
      return;
    }
    selfEndingRef.current = false;
    credsRef.current = { url: c.url, token: c.token };
    if (c.status === "ringing") show({ t: "outgoing", call: c });
    else {
      show({ t: "active", call: c });
      setMedia((m) => ({ ...m, startedAt: c.answered_at ? new Date(c.answered_at).getTime() : Date.now() }));
      void connect(c);
    }
  }, [acquire, connect, endNote, mediaMessage, peerOf, show, t]);

  const toggleMic = useCallback(async () => {
    const lk = await import("livekit-client");
    const mic = tracksRef.current.find((tr) => tr.kind === lk.Track.Kind.Audio);
    if (!mic) return;
    if (mic.isMuted) await mic.unmute();
    else await mic.mute();
    patch({ micOn: !mic.isMuted });
  }, [patch]);

  const toggleCam = useCallback(async () => {
    const lk = await import("livekit-client");
    const cam = tracksRef.current.find((tr) => tr.kind === lk.Track.Kind.Video);
    if (!cam) return;
    if (cam.isMuted) await cam.unmute();
    else await cam.mute();
    patch({ camOn: !cam.isMuted });
  }, [patch]);

  const switchCamera = useCallback(async () => {
    const lk = await import("livekit-client");
    const cam = tracksRef.current.find((tr) => tr.kind === lk.Track.Kind.Video) as LocalVideoTrack | undefined;
    if (!cam) return;
    try {
      const cams = (await navigator.mediaDevices.enumerateDevices()).filter((d) => d.kind === "videoinput");
      if (cams.length < 2) return;
      const currentId = cam.mediaStreamTrack.getSettings().deviceId;
      const i = cams.findIndex((d) => d.deviceId === currentId);
      await cam.setDeviceId(cams[(i + 1) % cams.length]!.deviceId);
    } catch { /* değiştirilemedi */ }
  }, []);

  const startAudio = useCallback(() => {
    const room = roomRef.current;
    if (room) void room.startAudio().then(() => patch({ needsAudio: !room.canPlaybackAudio }));
  }, [patch]);

  const busy = !!view && view.t !== "notice";
  const ctx = useMemo<CallApi>(() => ({ enabled, busy, start: (cid, kind, peer) => void start(cid, kind, peer) }), [enabled, busy, start]);

  return (
    <CallContext.Provider value={ctx}>
      {children}
      {/* Karşı tarafın ses öğeleri */}
      <div ref={audioBox} hidden aria-hidden />
      {view?.t === "incoming" && <IncomingDialog view={view} onAccept={() => void accept()} onDecline={decline} />}
      {(view?.t === "preparing" || view?.t === "outgoing") && (
        <CallScreen
          kind={view.t === "preparing" ? view.kind : view.call.kind}
          peer={view.t === "preparing" ? view.peer : peerOf(view.call)}
          media={media}
          status={view.t === "preparing" ? t("preparing") : t("calling")}
          ringing
          onEnd={hangUp}
          onMic={toggleMic}
          onCam={toggleCam}
          onSwitch={switchCamera}
        />
      )}
      {view?.t === "active" && !minimized && (
        <CallScreen
          kind={view.call.kind}
          peer={peerOf(view.call)}
          media={media}
          onEnd={hangUp}
          onMic={toggleMic}
          onCam={toggleCam}
          onSwitch={switchCamera}
          onMinimize={() => setMinimized(true)}
          onStartAudio={startAudio}
        />
      )}
      {view?.t === "active" && minimized && (
        <MiniCall kind={view.call.kind} peer={peerOf(view.call)} media={media} onExpand={() => setMinimized(false)} onEnd={hangUp} onMic={toggleMic} />
      )}
      {view?.t === "resume" && (
        <ResumeBar call={view.call} peer={peerOf(view.call)} onJoin={() => void rejoin()} onEnd={hangUp} />
      )}
      {view?.t === "notice" && <CallNotice view={view} onClose={() => show(null)} />}
      {toast && (
        <div role="alert" className="fixed inset-x-4 bottom-24 z-[70] mx-auto flex max-w-sm items-center gap-2 rounded-box bg-ink px-4 py-3 text-[14.5px] text-bg shadow-float">
          <AlertCircle className="h-4 w-4 shrink-0" strokeWidth={2} aria-hidden />
          <span className="min-w-0 flex-1">{toast}</span>
          <button type="button" onClick={() => setToast(null)} aria-label={t("close")} className="inline-flex h-8 w-8 shrink-0 items-center justify-center rounded-full hover:bg-white/10">
            <X className="h-4 w-4" />
          </button>
        </div>
      )}
    </CallContext.Provider>
  );
}

// ---------- Görünümler ----------

/**
 * Modal <dialog>: odak pencere içinde kalır; Escape ile kapanmaz (yanlışlıkla reddetmeyi önler).
 * Açılınca `data-autofocus` taşıyan düğmeye odaklanır. Kapatma yapılmaz: öğe kaldırılınca zaten kapanır
 * (temizlikte close() çağırmak StrictMode'daki yeniden bağlamada "close" olayını tetikleyip pencereyi kapatıyordu).
 */
function useModal(open = true) {
  const ref = useRef<HTMLDialogElement>(null);
  useEffect(() => {
    const d = ref.current;
    if (!d || !open) return;
    if (!d.open) {
      try { d.showModal(); } catch { d.setAttribute("open", ""); }
    }
    d.querySelector<HTMLElement>("[data-autofocus]")?.focus();
  }, [open]);
  return ref;
}

function IncomingDialog({ view, onAccept, onDecline }: { view: Extract<View, { t: "incoming" }>; onAccept: () => void; onDecline: () => void }) {
  const t = useTranslations("calls");
  const ref = useModal();
  const { call, busy, error } = view;
  const caller = call.caller;
  const video = call.kind === "video";
  return (
    <dialog
      ref={ref}
      onCancel={(e) => e.preventDefault()}
      aria-labelledby="incoming-call-title"
      aria-describedby="incoming-call-kind"
      className="m-auto w-[min(380px,calc(100vw-2rem))] rounded-sheet bg-surface p-0 text-ink shadow-float backdrop:bg-black/60"
    >
      <div className="flex flex-col items-center px-6 pb-6 pt-8 text-center">
        <span className="relative">
          <span aria-hidden className="absolute inset-0 animate-ping rounded-full bg-accent/25 motion-reduce:hidden" />
          <Avatar name={caller.display_name} url={caller.avatar_url} size={96} />
        </span>
        <h2 id="incoming-call-title" className="mt-5 text-[22px] font-bold tracking-[-0.02em]">{caller.display_name}</h2>
        <p id="incoming-call-kind" className="mt-1 flex items-center gap-1.5 text-[15px] text-ink-muted" aria-live="polite">
          {video ? <Video className="h-4 w-4" aria-hidden /> : <Phone className="h-4 w-4" aria-hidden />}
          {busy ? t("connecting") : video ? t("incoming_video") : t("incoming_audio")}
        </p>
        <span className="sr-only">{t("incoming_label", { name: caller.display_name })}</span>
        {error && <div className="mt-4 w-full text-left"><Notice tone="error">{error}</Notice></div>}
        <div className="mt-7 flex w-full items-start justify-center gap-10">
          <RoundAction label={t("decline")} tone="danger" onClick={onDecline} disabled={busy}>
            <PhoneOff className="h-6 w-6" />
          </RoundAction>
          <RoundAction label={video ? t("accept_video") : t("accept_audio")} caption={t("accept")} tone="accept" onClick={onAccept} disabled={busy} autoFocus>
            {video ? <Video className="h-6 w-6" /> : <Phone className="h-6 w-6" />}
          </RoundAction>
        </div>
      </div>
    </dialog>
  );
}

function RoundAction({ label, caption, tone, onClick, disabled, autoFocus, children, pressed, small }: {
  label: string;
  caption?: string;
  tone: "danger" | "accept" | "glass" | "glass-off";
  onClick: () => void;
  disabled?: boolean;
  autoFocus?: boolean;
  pressed?: boolean;
  small?: boolean;
  children: React.ReactNode;
}) {
  return (
    <span className="flex flex-col items-center gap-1.5">
      <button
        type="button"
        aria-label={label}
        aria-pressed={pressed}
        title={label}
        onClick={onClick}
        disabled={disabled}
        data-autofocus={autoFocus || undefined}
        className={clsx(
          "inline-flex items-center justify-center rounded-full transition-colors focus-visible:outline-2 focus-visible:outline-offset-2 focus-visible:outline-white disabled:opacity-50",
          small ? "h-10 w-10" : "h-14 w-14",
          tone === "danger" && "bg-[#e5484d] text-white hover:bg-[#d93d42]",
          tone === "accept" && "bg-[#30a46c] text-white hover:bg-[#2b9a64]",
          tone === "glass" && "bg-white/15 text-white backdrop-blur hover:bg-white/25",
          tone === "glass-off" && "bg-white text-black hover:bg-white/90",
        )}
      >
        {children}
      </button>
      {/* Gelen arama penceresinde düğme altı yazısı; görüşme denetimlerinde (caption="") yok */}
      {caption ? <span className="text-[13px] font-medium">{caption}</span> : null}
      {caption === undefined && (tone === "danger" || tone === "accept") && <span className="text-[13px] font-medium">{label}</span>}
    </span>
  );
}

function useElapsed(startedAt: number | null) {
  const now = useNow(!!startedAt);
  return startedAt ? clock((now - startedAt) / 1000) : null;
}

/** Tam ekran arama: arayan tarafta "Aranıyor…", görüşmede uzak görüntü büyük, yerel önizleme köşede. */
function CallScreen({ kind, peer, media, status, ringing, onEnd, onMic, onCam, onSwitch, onMinimize, onStartAudio }: {
  kind: CallKind;
  peer: UserCard;
  media: Media;
  status?: string;
  ringing?: boolean;
  onEnd: () => void;
  onMic: () => void;
  onCam: () => void;
  onSwitch: () => void;
  onMinimize?: () => void;
  onStartAudio?: () => void;
}) {
  const t = useTranslations("calls");
  const ref = useModal();
  const elapsed = useElapsed(ringing ? null : media.startedAt);
  const showRemoteVideo = !ringing && kind === "video" && !!media.remoteVideo && media.remoteCamOn;
  const hasCam = !!media.localVideo;

  let line = status ?? "";
  if (!ringing) {
    if (media.connError) line = t("connect_failed");
    else if (media.reconnecting) line = t("reconnecting");
    else if (media.connecting) line = t("connecting");
    else if (!media.remoteJoined) line = t("waiting_peer", { name: peer.display_name });
    else line = elapsed ?? "";
  }

  return (
    <dialog
      ref={ref}
      onCancel={(e) => {
        // Escape: görüşme sürüyorsa küçült, aksi halde bir şey yapma
        e.preventDefault();
        onMinimize?.();
      }}
      aria-label={kind === "video" ? t("video_call") : t("audio_call")}
      className="m-0 h-dvh max-h-none w-screen max-w-none bg-[#0d0d0f] p-0 text-white backdrop:bg-black"
    >
      <div className="relative flex h-full w-full flex-col overflow-hidden">
        {/* Uzak görüntü ya da avatar */}
        {showRemoteVideo ? (
          <VideoView track={media.remoteVideo!} label={t("remote_video", { name: peer.display_name })} className="absolute inset-0 h-full w-full object-contain" />
        ) : (
          <div className="absolute inset-0 flex flex-col items-center justify-center gap-5 px-6 text-center">
            {kind === "video" && ringing && media.localVideo && media.camOn && (
              // Çalarken kendi görüntün arka planda, karartılmış
              <VideoView track={media.localVideo} mirror label={t("your_camera")} className="absolute inset-0 h-full w-full object-cover opacity-40" />
            )}
            <span className="relative">
              {ringing && <span aria-hidden className="absolute inset-0 animate-ping rounded-full bg-white/15 motion-reduce:hidden" />}
              <Avatar name={peer.display_name} url={peer.avatar_url} size={120} />
            </span>
          </div>
        )}

        {/* Üst bilgi */}
        <div className="relative z-10 flex items-start gap-3 bg-gradient-to-b from-black/60 to-transparent px-4 pb-10 pt-[max(1rem,env(safe-area-inset-top))] sm:px-6">
          <div className="min-w-0 flex-1">
            <p className="truncate text-[20px] font-bold tracking-[-0.02em]">{peer.display_name}</p>
            <p className={clsx("tnum mt-0.5 text-[15px]", media.connError ? "text-[#ff8b8f]" : "text-white/75")} aria-live="polite">{line}</p>
            {!media.remoteMicOn && media.remoteJoined && (
              <p className="mt-1 flex items-center gap-1 text-[13px] text-white/70"><MicOff className="h-3.5 w-3.5" aria-hidden /> {t("remote_muted", { name: peer.display_name })}</p>
            )}
            {media.info && <p className="mt-1 text-[13px] text-white/70">{media.info}</p>}
          </div>
          {onMinimize && (
            <button type="button" onClick={onMinimize} aria-label={t("minimize")} title={t("minimize")}
              className="inline-flex h-11 w-11 shrink-0 items-center justify-center rounded-full bg-white/10 hover:bg-white/20">
              <Minimize2 className="h-5 w-5" />
            </button>
          )}
        </div>

        {media.needsAudio && onStartAudio && (
          <div className="relative z-10 mx-auto mt-2 max-w-sm px-4">
            <button type="button" onClick={onStartAudio} className="flex w-full items-center gap-3 rounded-box bg-white/15 px-4 py-3 text-left backdrop-blur hover:bg-white/25">
              <Volume2 className="h-5 w-5 shrink-0" aria-hidden />
              <span><span className="block font-semibold">{t("enable_audio")}</span><span className="block text-[13px] text-white/75">{t("enable_audio_hint")}</span></span>
            </button>
          </div>
        )}

        {/* Yerel önizleme (görüşmede) */}
        {!ringing && kind === "video" && media.localVideo && media.camOn && (
          <DraggablePreview>
            <VideoView track={media.localVideo} mirror label={t("your_camera")} className="h-full w-full object-cover" />
          </DraggablePreview>
        )}

        {/* Denetimler */}
        <div className="relative z-10 mt-auto flex items-center justify-center gap-4 bg-gradient-to-t from-black/70 to-transparent px-4 pb-[max(1.5rem,env(safe-area-inset-bottom))] pt-12 sm:gap-6">
          <RoundAction label={media.micOn ? t("mute") : t("unmute")} pressed={!media.micOn} tone={media.micOn ? "glass" : "glass-off"} onClick={onMic}>
            {media.micOn ? <Mic className="h-6 w-6" /> : <MicOff className="h-6 w-6" />}
          </RoundAction>
          {kind === "video" && hasCam && (
            <RoundAction label={media.camOn ? t("camera_off") : t("camera_on")} pressed={!media.camOn} tone={media.camOn ? "glass" : "glass-off"} onClick={onCam}>
              {media.camOn ? <Video className="h-6 w-6" /> : <VideoOff className="h-6 w-6" />}
            </RoundAction>
          )}
          {kind === "video" && hasCam && media.canSwitch && (
            <RoundAction label={t("switch_camera")} tone="glass" onClick={onSwitch} disabled={!media.camOn}>
              <SwitchCamera className="h-6 w-6" />
            </RoundAction>
          )}
          <RoundAction label={ringing ? t("cancel_call") : t("end")} caption="" tone="danger" onClick={onEnd} autoFocus>
            <PhoneOff className="h-6 w-6" />
          </RoundAction>
        </div>
      </div>
    </dialog>
  );
}

/** Köşedeki kendi görüntün; sürüklenebilir (fare ve dokunma). */
function DraggablePreview({ children }: { children: React.ReactNode }) {
  const [pos, setPos] = useState({ x: 0, y: 0 });
  const drag = useRef<{ sx: number; sy: number; ox: number; oy: number } | null>(null);
  const box = useRef<HTMLDivElement>(null);
  return (
    <div
      ref={box}
      className="absolute right-4 top-24 z-20 aspect-[3/4] w-[110px] cursor-grab touch-none overflow-hidden rounded-box bg-black shadow-float ring-1 ring-white/20 active:cursor-grabbing sm:w-[160px]"
      style={{ transform: `translate(${pos.x}px, ${pos.y}px)` }}
      onPointerDown={(e) => {
        drag.current = { sx: e.clientX, sy: e.clientY, ox: pos.x, oy: pos.y };
        e.currentTarget.setPointerCapture(e.pointerId);
      }}
      onPointerMove={(e) => {
        const d = drag.current, el = box.current;
        if (!d || !el) return;
        const rect = el.getBoundingClientRect();
        // Ekran dışına taşmasın
        const baseX = rect.left - pos.x, baseY = rect.top - pos.y;
        const x = Math.min(window.innerWidth - rect.width - baseX - 8, Math.max(8 - baseX, d.ox + e.clientX - d.sx));
        const y = Math.min(window.innerHeight - rect.height - baseY - 8, Math.max(8 - baseY, d.oy + e.clientY - d.sy));
        setPos({ x, y });
      }}
      onPointerUp={() => { drag.current = null; }}
      onPointerCancel={() => { drag.current = null; }}
    >
      {children}
    </div>
  );
}

/** Küçültülmüş görüşme: sayfalar arasında gezerken köşede kalır. */
function MiniCall({ kind, peer, media, onExpand, onEnd, onMic }: {
  kind: CallKind;
  peer: UserCard;
  media: Media;
  onExpand: () => void;
  onEnd: () => void;
  onMic: () => void;
}) {
  const t = useTranslations("calls");
  const elapsed = useElapsed(media.startedAt);
  const showVideo = kind === "video" && !!media.remoteVideo && media.remoteCamOn;
  return (
    <div role="region" aria-label={kind === "video" ? t("video_call") : t("audio_call")}
      className="fixed bottom-24 right-4 z-[60] w-[220px] overflow-hidden rounded-card bg-[#0d0d0f] text-white shadow-float md:bottom-6">
      <button type="button" onClick={onExpand} aria-label={t("expand")} className="relative block aspect-video w-full bg-black">
        {showVideo ? (
          <VideoView track={media.remoteVideo!} label={t("remote_video", { name: peer.display_name })} className="h-full w-full object-cover" />
        ) : (
          <span className="flex h-full w-full items-center justify-center"><Avatar name={peer.display_name} url={peer.avatar_url} size={56} /></span>
        )}
        <span className="absolute right-2 top-2 inline-flex h-7 w-7 items-center justify-center rounded-full bg-black/50"><Maximize2 className="h-3.5 w-3.5" aria-hidden /></span>
      </button>
      <div className="flex items-center gap-2 px-3 py-2">
        <span className="min-w-0 flex-1">
          <span className="block truncate text-[14px] font-semibold">{peer.display_name}</span>
          <span className="tnum block text-[12px] text-white/70" aria-live="polite">
            {media.connError ? t("connect_failed") : media.connecting ? t("connecting") : elapsed ?? t("waiting_peer", { name: peer.display_name })}
          </span>
        </span>
        <RoundAction small label={media.micOn ? t("mute") : t("unmute")} pressed={!media.micOn} tone={media.micOn ? "glass" : "glass-off"} onClick={onMic}>
          {media.micOn ? <Mic className="h-[18px] w-[18px]" /> : <MicOff className="h-[18px] w-[18px]" />}
        </RoundAction>
        <RoundAction small label={t("end")} caption="" tone="danger" onClick={onEnd}>
          <PhoneOff className="h-[18px] w-[18px]" />
        </RoundAction>
      </div>
    </div>
  );
}

function ResumeBar({ call, peer, onJoin, onEnd }: { call: CallOut; peer: UserCard; onJoin: () => void; onEnd: () => void }) {
  const t = useTranslations("calls");
  return (
    <div role="region" aria-label={t("resume_title")}
      className="fixed inset-x-4 bottom-24 z-[60] mx-auto flex max-w-md items-center gap-3 rounded-card bg-surface px-4 py-3 text-ink shadow-float md:bottom-6">
      <Avatar name={peer.display_name} url={peer.avatar_url} size={40} />
      <span className="min-w-0 flex-1">
        <span className="block text-[14.5px] font-semibold">{t("resume_title")}</span>
        <span className="block truncate text-[13px] text-ink-muted">
          {call.status === "ringing" ? t("resume_ringing", { name: peer.display_name }) : t("resume_ongoing", { name: peer.display_name })}
        </span>
      </span>
      <button type="button" onClick={onJoin} className="inline-flex h-10 items-center gap-1.5 rounded-pill bg-[#30a46c] px-4 text-[14px] font-semibold text-white hover:bg-[#2b9a64]">
        {call.kind === "video" ? <Video className="h-4 w-4" aria-hidden /> : <Phone className="h-4 w-4" aria-hidden />} {t("join")}
      </button>
      <button type="button" onClick={onEnd} aria-label={call.status === "ringing" ? t("cancel_call") : t("end")} title={t("end")}
        className="inline-flex h-10 w-10 shrink-0 items-center justify-center rounded-full bg-[#e5484d] text-white hover:bg-[#d93d42]">
        <PhoneOff className="h-4 w-4" />
      </button>
    </div>
  );
}

function CallNotice({ view, onClose }: { view: Extract<View, { t: "notice" }>; onClose: () => void }) {
  const t = useTranslations("calls");
  const ref = useModal(!!view.sticky);
  if (view.sticky) {
    // İzin/cihaz hatası: açık açıklama, kullanıcı kapatır
    return (
      <dialog ref={ref} onClose={onClose} aria-labelledby="call-notice-title" aria-describedby="call-notice-body"
        className="m-auto w-[min(400px,calc(100vw-2rem))] rounded-sheet bg-surface p-0 text-ink shadow-float backdrop:bg-black/50">
        <div className="p-6">
          <h2 id="call-notice-title" className="flex items-center gap-2 text-heading">
            {view.kind === "video" ? <VideoOff className="h-5 w-5 text-danger" aria-hidden /> : <MicOff className="h-5 w-5 text-danger" aria-hidden />}
            {view.title}
          </h2>
          {view.message && <p id="call-notice-body" className="mt-2 text-[15px] text-ink-muted">{view.message}</p>}
          <div className="mt-6 flex justify-end">
            <button type="button" data-autofocus onClick={onClose} className="inline-flex h-11 items-center rounded-pill bg-accent px-5 text-[15px] font-semibold text-accent-ink">
              {t("close")}
            </button>
          </div>
        </div>
      </dialog>
    );
  }
  return (
    <div role="status" className="fixed inset-x-4 bottom-24 z-[60] mx-auto flex max-w-sm items-center gap-3 rounded-card bg-ink px-4 py-3 text-bg shadow-float md:bottom-6">
      {view.peer && <Avatar name={view.peer.display_name} url={view.peer.avatar_url} size={36} />}
      <span className="min-w-0 flex-1">
        {view.peer && <span className="block truncate text-[13px] opacity-75">{view.peer.display_name}</span>}
        <span className="block text-[14.5px] font-semibold">{view.title}</span>
      </span>
      <button type="button" onClick={onClose} aria-label={t("close")} className="inline-flex h-8 w-8 shrink-0 items-center justify-center rounded-full hover:bg-white/10">
        <X className="h-4 w-4" />
      </button>
    </div>
  );
}

// ---------- Sohbet içi parçalar ----------

/** Birebir sohbet başlığındaki sesli/görüntülü arama düğmeleri. */
export function CallButtons({ conversationId, peer }: { conversationId: string; peer: UserCard }) {
  const t = useTranslations("calls");
  const { enabled, busy, start } = useCalls();
  if (!enabled) return null;
  const cls = "inline-flex h-11 w-11 items-center justify-center rounded-full hover:bg-surface-2 disabled:opacity-40";
  return (
    <>
      <button type="button" className={cls} disabled={busy} onClick={() => start(conversationId, "audio", peer)}
        aria-label={t("start_audio", { name: peer.display_name })} title={t("audio_call")}>
        <Phone className="h-5 w-5" strokeWidth={1.8} />
      </button>
      <button type="button" className={cls} disabled={busy} onClick={() => start(conversationId, "video", peer)}
        aria-label={t("start_video", { name: peer.display_name })} title={t("video_call")}>
        <Video className="h-5 w-5" strokeWidth={1.8} />
      </button>
    </>
  );
}

/** Sohbetteki arama kaydı: ortada simge + durum; tıklayınca aynı türde geri arar. */
export function CallHistoryRow({ m, meId, conversationId, peer, canCall, dim }: {
  m: ChatMessage;
  meId: string;
  conversationId: string | undefined;
  peer: UserCard | null | undefined;
  /** Sohbet kabul edilmiş ve aramalar açık */
  canCall: boolean;
  dim?: boolean;
}) {
  const t = useTranslations("calls");
  const locale = useLocale();
  const text = useCallHistoryText(meId);
  const { busy, start } = useCalls();
  const c = m.system!.call!;
  const outgoing = (m.system?.actor?.id ?? m.sender_id) === meId;
  const missedIn = c.status === "missed" && !outgoing;
  const Icon = missedIn ? PhoneMissed : c.status === "declined" || c.status === "cancelled" ? (outgoing ? PhoneOutgoing : PhoneIncoming) : outgoing ? PhoneOutgoing : PhoneIncoming;
  const time = new Intl.DateTimeFormat(locale, { hour: "2-digit", minute: "2-digit" }).format(new Date(m.created_at));
  const label = text(m);
  const inner = (
    <>
      <span className={clsx("inline-flex h-8 w-8 shrink-0 items-center justify-center rounded-full", missedIn ? "bg-danger/10 text-danger" : "bg-surface-2 text-ink")}>
        {c.kind === "video" && !missedIn ? <Video className="h-4 w-4" aria-hidden /> : <Icon className="h-4 w-4" aria-hidden />}
      </span>
      <span className="min-w-0 text-left">
        <span className={clsx("block text-[14px] font-semibold", missedIn && "text-danger")}>{label}</span>
        <span className="tnum block text-[12px] text-ink-muted">{time}{canCall ? ` · ${t("call_back")}` : ""}</span>
      </span>
    </>
  );
  const cls = clsx("mx-auto flex items-center gap-2.5 rounded-pill bg-surface py-1.5 pl-1.5 pr-4", dim && "opacity-60");
  if (!canCall || !conversationId || !peer) return <div id={`m-${m.id}`} className={cls}>{inner}</div>;
  return (
    <button id={`m-${m.id}`} type="button" disabled={busy} onClick={() => start(conversationId, c.kind, peer)}
      aria-label={`${label}. ${t("call_back")}`}
      className={clsx(cls, "transition-colors hover:bg-surface-2 disabled:cursor-not-allowed")}>
      {inner}
    </button>
  );
}

// ---------- Ayarlar ----------

const PERMISSIONS: CallPermission[] = ["everyone", "following", "nobody"];

/** "Beni kimler arayabilir" → PATCH /me {call_permission} */
export function CallSettingsForm({ me }: { me: Me }) {
  const t = useTranslations("calls");
  const qc = useQueryClient();
  const [value, setValue] = useState<CallPermission>(me.call_permission ?? "everyone");
  const save = useMutation({
    mutationFn: (v: CallPermission) => api<Me>("me", { method: "PATCH", body: { call_permission: v } }),
    onSuccess: (data) => qc.setQueryData(["me"], data),
    onError: () => setValue(me.call_permission ?? "everyone"),
  });
  return (
    <fieldset>
      <legend className="text-[15px] font-semibold">{t("who_can_call")}</legend>
      <ul className="mt-2 divide-y divide-line overflow-hidden rounded-card bg-surface">
        {PERMISSIONS.map((p) => (
          <li key={p}>
            <label className="flex cursor-pointer items-center gap-3 px-4 py-3">
              <input type="radio" name="call-permission" value={p} checked={value === p}
                onChange={() => { setValue(p); save.mutate(p); }}
                className="h-4 w-4 accent-[var(--color-accent)]" />
              <span>
                <span className="block text-[15px]">{t(`perm_${p}`)}</span>
                <span className="block text-sm text-ink-muted">{t(`perm_${p}_hint`)}</span>
              </span>
            </label>
          </li>
        ))}
      </ul>
      <div className="mt-3" aria-live="polite">
        {save.isError && <Notice tone="error">{save.error instanceof ApiError && save.error.message ? save.error.message : t("save_error")}</Notice>}
        {save.isSuccess && <p className="text-sm text-ink-muted">{t("saved")}</p>}
      </div>
    </fieldset>
  );
}
