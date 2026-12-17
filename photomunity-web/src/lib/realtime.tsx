"use client";

import { useQueryClient } from "@tanstack/react-query";
import { useEffect } from "react";
import { api } from "./api";
import { appendMessage, forgetGroup, isSystem, removeMessages, replaceMessage, setMessageReactions, setPinned } from "./chat-cache";
import { useMe } from "./hooks";
import type { CallOut, ChatMessage, Group, Pinned, Reaction } from "./types";

/** Gruptan çıkarıldığımda ya da grup silindiğinde yayınlanan pencere olayı; mesajlar düzeni açık grubu kapatır ve uyarı gösterir. */
export const GROUP_GONE_EVENT = "photomunity:group-gone";
export type GroupGoneDetail = { groupId: string; reason: "removed" | "deleted" | "invite_cancelled" };

/** Arama durumu değiştiğinde ({type: "call"}) yayınlanan pencere olayı; arama katmanı (CallLayer) dinler. */
export const CALL_EVENT = "photomunity:call";
/** WebSocket yeniden bağlandığında yayınlanır; arama katmanı kaçırdığı durumu sunucudan tazeler. */
export const REALTIME_RECONNECTED_EVENT = "photomunity:realtime-reconnected";

const WS_URL = process.env.NEXT_PUBLIC_WS_URL || "ws://localhost:8000/api/v1/ws";

/**
 * Oturum açıkken API'ye WebSocket ile bağlanır; gelen mesajları sorgu önbelleğine işler.
 * Bağlantı koparsa artan aralıklarla yeniden dener; o sürede sayfalar periyodik yenilemeyle çalışmaya devam eder.
 */
export function RealtimeBridge() {
  const { data: me } = useMe();
  const qc = useQueryClient();

  useEffect(() => {
    if (!me) return;
    let ws: WebSocket | null = null;
    let stopped = false;
    let attempt = 0;
    let ping: ReturnType<typeof setInterval> | undefined;
    let retry: ReturnType<typeof setTimeout> | undefined;

    async function connect() {
      try {
        const { ticket } = await api<{ ticket: string }>("realtime/ticket", { method: "POST" });
        if (stopped) return;
        ws = new WebSocket(`${WS_URL}?ticket=${encodeURIComponent(ticket)}`);
      } catch {
        schedule();
        return;
      }
      ws.onopen = () => {
        // Bağlantı kopukken gelen mesajları ve sohbet listesini tazele
        if (attempt > 0) {
          qc.invalidateQueries({ queryKey: ["messages"] });
          qc.invalidateQueries({ queryKey: ["conversations"] });
          qc.invalidateQueries({ queryKey: ["messages-unread"] });
          qc.invalidateQueries({ queryKey: ["groups"] });
          qc.invalidateQueries({ queryKey: ["group"] });
          qc.invalidateQueries({ queryKey: ["group-members"] });
          window.dispatchEvent(new Event(REALTIME_RECONNECTED_EVENT));
        }
        attempt = 0;
        ping = setInterval(() => ws?.readyState === WebSocket.OPEN && ws.send("ping"), 25_000);
      };
      ws.onmessage = (ev) => {
        const e = JSON.parse(ev.data);
        if (e.type === "message") {
          const m: ChatMessage = e.message;
          appendMessage(qc, e.conversation_id, m);
          qc.invalidateQueries({ queryKey: ["conversations"] });
          qc.invalidateQueries({ queryKey: ["conversation", e.conversation_id] });
          qc.invalidateQueries({ queryKey: ["messages-unread"] });
        } else if (e.type === "reaction") {
          setMessageReactions(qc, e.conversation_id, e.message_id, e.reactions as Reaction[]);
        } else if (e.type === "message_edited" && e.message) {
          // Mesaj düzenlendi (karşı taraf ya da başka cihazım): yerinde değiştir; son mesajsa liste önizlemesi de güncellenir
          replaceMessage(qc, e.conversation_id, e.message as ChatMessage);
        } else if (e.type === "messages_deleted") {
          // Karşı taraf (ya da başka cihazım) mesajları herkesten sildi
          removeMessages(qc, e.conversation_id, (e.ids ?? []) as string[]);
          qc.invalidateQueries({ queryKey: ["conversations"] });
          qc.invalidateQueries({ queryKey: ["conversation", e.conversation_id] });
          qc.invalidateQueries({ queryKey: ["messages-unread"] });
        } else if (e.type === "pinned") {
          // Sabitlenen mesaj değişti (ya da kaldırıldı): sohbet başlığındaki şerit güncellenir
          setPinned(qc, e.conversation_id, (e.pinned ?? null) as Pinned | null);
        } else if (e.type === "read") {
          qc.invalidateQueries({ queryKey: ["conversation", e.conversation_id] });
        } else if (e.type === "call" && e.call) {
          window.dispatchEvent(new CustomEvent<CallOut>(CALL_EVENT, { detail: e.call as CallOut }));
        } else if (typeof e.type === "string" && e.type.startsWith("group_")) {
          onGroupEvent(e);
        }
      };
      ws.onclose = () => {
        clearInterval(ping);
        schedule();
      };
    }

    /** Grup olayları: mesaj, tepki, silme, okundu, grup bilgisi, üyelik, davet, çıkarılma/silinme. */
    function onGroupEvent(e: { type: string; group_id: string; [k: string]: unknown }) {
      const gid = e.group_id;
      const refreshLists = () => {
        qc.invalidateQueries({ queryKey: ["groups"] });
        qc.invalidateQueries({ queryKey: ["messages-unread"] });
      };
      switch (e.type) {
        case "group_message": {
          const m = e.message as ChatMessage;
          appendMessage(qc, gid, m);
          qc.invalidateQueries({ queryKey: ["group", gid] });
          // Sistem mesajı üyeliği değiştirmiş olabilir (katıldı, ayrıldı, yönetici oldu…)
          if (isSystem(m)) qc.invalidateQueries({ queryKey: ["group-members", gid] });
          refreshLists();
          break;
        }
        case "group_reaction":
          setMessageReactions(qc, gid, e.message_id as string, e.reactions as Reaction[]);
          break;
        case "group_message_edited":
          if (e.message) replaceMessage(qc, gid, e.message as ChatMessage);
          break;
        case "group_messages_deleted":
          removeMessages(qc, gid, (e.ids ?? []) as string[]);
          qc.invalidateQueries({ queryKey: ["group", gid] });
          refreshLists();
          break;
        case "group_pinned":
          setPinned(qc, gid, (e.pinned ?? null) as Pinned | null);
          break;
        case "group_read":
          qc.invalidateQueries({ queryKey: ["group-members", gid] });
          break;
        case "group_updated":
          qc.setQueryData<Group>(["group", gid], (g) => (g ? { ...g, name: e.name as string, photo: (e.photo as Group["photo"]) ?? null } : g));
          qc.invalidateQueries({ queryKey: ["groups"] });
          break;
        case "group_member":
          qc.invalidateQueries({ queryKey: ["group-members", gid] });
          qc.invalidateQueries({ queryKey: ["group", gid] });
          refreshLists();
          break;
        case "group_invite":
          refreshLists();
          break;
        case "group_invite_cancelled":
        case "group_removed":
        case "group_deleted": {
          const reason = e.type === "group_removed" ? "removed" : e.type === "group_deleted" ? "deleted" : "invite_cancelled";
          window.dispatchEvent(new CustomEvent<GroupGoneDetail>(GROUP_GONE_EVENT, { detail: { groupId: gid, reason } }));
          // Açık grup ekranı önce kapanır; önbellek ardından temizlenir (açıkken silinirse 404 ile yeniden istenirdi)
          setTimeout(() => forgetGroup(qc, gid), 1500);
          refreshLists();
          break;
        }
      }
    }

    function schedule() {
      if (stopped) return;
      attempt += 1;
      retry = setTimeout(connect, Math.min(30_000, 1000 * 2 ** attempt));
    }

    connect();
    return () => {
      stopped = true;
      clearInterval(ping);
      clearTimeout(retry);
      ws?.close();
    };
  }, [me, qc]);

  return null;
}
