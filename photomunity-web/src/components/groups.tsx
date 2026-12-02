"use client";

import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import clsx from "clsx";
import { ArrowLeft, BellOff, Camera, Check, MoreHorizontal, Search, Shield, Trash2, UserPlus, X } from "lucide-react";
import { useLocale, useTranslations } from "next-intl";
import { useEffect, useId, useRef, useState } from "react";
import { Link, useRouter } from "@/i18n/navigation";
import { ApiError, api, uploadToStorage } from "@/lib/api";
import { isRemoved, isSystem } from "@/lib/chat-cache";
import { initials } from "@/lib/format";
import { relativeTime } from "@/lib/relative-time";
import type { ChatMessage, Group, GroupMember, InviteSkip, UserCard } from "@/lib/types";
import { Avatar } from "./Avatar";
import { ConfirmDialog } from "./chat-extras";
import { Button, Notice, TextField, Toggle, buttonClass } from "./ui";

const IMAGE_TYPES = "image/jpeg,image/png,image/webp,image/heic,image/heif,.heic";
/** API sınırı: etkin üyeler + bekleyen davetler en fazla 50 (kurucu dahil) */
export const GROUP_MAX = 50;

function errorText(e: unknown, fallback: string) {
  return e instanceof ApiError && e.message ? e.message : fallback;
}

// ---------- Görsel ----------

/** Grup fotoğrafı ya da baş harfler. Fotoğraf kırpılmaz: kare çerçevede kendi oranında (object-contain). */
export function GroupAvatar({ group, size = 46, className }: { group: Pick<Group, "name" | "photo">; size?: number; className?: string }) {
  const style = { width: size, height: size, fontSize: Math.round(size * 0.36) };
  if (group.photo) {
    return (
      <span style={style} className={clsx("inline-flex shrink-0 items-center justify-center overflow-hidden rounded-[30%] bg-surface-2", className)}>
        {/* eslint-disable-next-line @next/next/no-img-element */}
        <img src={group.photo.url} alt="" width={group.photo.width} height={group.photo.height} className="h-full w-full object-contain" />
      </span>
    );
  }
  return (
    <span aria-hidden style={style} className={clsx("inline-flex shrink-0 items-center justify-center rounded-[30%] bg-accent-tint font-bold text-accent-text", className)}>
      {initials(group.name)}
    </span>
  );
}

// ---------- Metinler ----------

/** Sistem mesajını metne çevirir: "Ayşe gruba katıldı", "Grubu oluşturdun" … */
export function useSystemText(meId: string | undefined) {
  const t = useTranslations("groups");
  return (m: Pick<ChatMessage, "system" | "sender" | "sender_id">) => {
    const s = m.system;
    if (!s) return "";
    const actorUser = s.actor ?? m.sender ?? null;
    const me = actorUser?.id === meId || (!actorUser && m.sender_id === meId) ? "yes" : "other";
    const tme = s.target?.id === meId ? "yes" : "other";
    const actor = actorUser?.display_name ?? t("someone");
    const target = s.target?.display_name ?? t("someone");
    const name = s.name ?? "";
    switch (s.code) {
      case "created": return t("sys_created", { me, actor, name });
      case "joined": return t("sys_joined", { me, actor });
      case "left": return t("sys_left", { me, actor });
      case "removed": return t("sys_removed", { me, tme, actor, target });
      case "renamed": return t("sys_renamed", { me, actor, name });
      case "photo_changed": return t("sys_photo_changed", { me, actor });
      case "photo_removed": return t("sys_photo_removed", { me, actor });
      case "promoted": return s.actor ? t("sys_promoted", { me, tme, actor, target }) : t("sys_promoted_auto", { tme, target });
      case "demoted": return t("sys_demoted", { me, tme, actor, target });
      default: return "";
    }
  };
}

/** Davet atlama gerekçesi (bulunamadı, mesaj alamıyor, zaten üye, zaten davetli). */
export function useSkipText() {
  const t = useTranslations("groups");
  return (s: InviteSkip) => {
    const known = ["not_found", "cannot_message", "already_member", "already_invited"];
    return t("skip_line", { username: s.username, reason: known.includes(s.code) ? t(`skip_${s.code}` as "skip_not_found") : s.code });
  };
}

// ---------- Sorgular ----------

export function useGroups(enabled = true) {
  return useQuery({ queryKey: ["groups", "list"], enabled, queryFn: () => api<Group[]>("groups?limit=100"), refetchInterval: 30_000 });
}

export function useGroupInvites(enabled = true) {
  return useQuery({ queryKey: ["groups", "invites"], enabled, queryFn: () => api<Group[]>("groups/invites"), refetchInterval: 60_000 });
}

// ---------- Liste ----------

function GroupPreview({ g, meId }: { g: Group; meId?: string }) {
  const t = useTranslations("messages");
  const systemText = useSystemText(meId);
  const m = g.last_message;
  if (!m) return null;
  if (isSystem(m)) return <>{systemText(m)}</>;
  const who = m.sender_id === meId ? t("you") : m.sender?.display_name ?? "";
  const body = m.body ?? (m.photo || m.image ? `📷 ${t("photo")}` : m.gif ? "GIF" : m.location ? `📍 ${t("location")}` : isRemoved(m) ? t("removed") : "");
  return <>{who ? `${who}: ${body}` : body}</>;
}

/** "Gruplar" sekmesi: bekleyen davetler (Kabul et / Reddet) ve gruplarım. */
export function GroupList({ meId, activeId }: { meId?: string; activeId?: string }) {
  const t = useTranslations("groups");
  const locale = useLocale();
  const groups = useGroups();
  const invites = useGroupInvites();
  const list = groups.data ?? [];
  const pending = invites.data ?? [];
  return (
    <div>
      <div className="px-3 pb-2">
        <Link href="/messages/groups/new" className={buttonClass("secondary", "w-full")}>
          <UserPlus className="h-[18px] w-[18px]" aria-hidden /> {t("new_group")}
        </Link>
      </div>
      {pending.length > 0 && (
        <section aria-labelledby="group-invites-h" className="px-3 pb-3">
          <h2 id="group-invites-h" className="px-1 pb-2 pt-1 text-[13px] font-bold uppercase tracking-wide text-ink-muted">
            {t("invites_title", { count: pending.length })}
          </h2>
          <ul className="flex flex-col gap-2">
            {pending.map((g) => <InviteCard key={g.id} g={g} />)}
          </ul>
        </section>
      )}
      {groups.isSuccess && list.length === 0 && <p className="px-4 py-8 text-[15px] text-ink-muted">{t("empty")}</p>}
      <ul>
        {list.map((g) => (
          <li key={g.id}>
            <Link
              href={`/messages/groups/${g.id}`}
              aria-current={activeId === g.id ? "page" : undefined}
              className={clsx("flex items-center gap-3 px-4 py-3 transition-colors hover:bg-surface-2", activeId === g.id && "bg-accent-tint")}
            >
              <GroupAvatar group={g} size={46} />
              <span className="min-w-0 flex-1">
                <span className="flex items-baseline justify-between gap-2">
                  <span className={clsx("flex min-w-0 items-center gap-1.5 text-[15px]", g.unread ? "font-semibold" : "font-medium")}>
                    <span className="truncate">{g.name}</span>
                    {g.muted && <BellOff className="h-3.5 w-3.5 shrink-0 text-ink-muted" aria-label={t("muted")} />}
                  </span>
                  <span className="shrink-0 text-xs text-ink-muted">{relativeTime(g.last_message_at, locale)}</span>
                </span>
                <span className="flex items-center gap-2">
                  <span className={clsx("min-w-0 flex-1 truncate text-sm", g.unread ? "text-ink" : "text-ink-muted")}>
                    <GroupPreview g={g} meId={meId} />
                  </span>
                  {g.unread > 0 && (
                    <span className={clsx("tnum h-5 min-w-5 shrink-0 rounded-full px-1.5 text-center text-[11px] font-semibold leading-5", g.muted ? "bg-surface-2 text-ink-muted" : "bg-accent text-accent-ink")}>
                      <span className="sr-only">{t("unread_sr", { count: g.unread })}</span>
                      <span aria-hidden>{g.unread}</span>
                    </span>
                  )}
                </span>
              </span>
            </Link>
          </li>
        ))}
      </ul>
    </div>
  );
}

function InviteCard({ g }: { g: Group }) {
  const t = useTranslations("groups");
  const qc = useQueryClient();
  const router = useRouter();
  const act = useMutation({
    mutationFn: (a: "accept" | "decline") => (a === "accept" ? api<Group>(`groups/${g.id}/accept`, { method: "POST" }) : api(`groups/${g.id}/decline`, { method: "POST" })),
    onSuccess: (_d, a) => {
      qc.invalidateQueries({ queryKey: ["groups"] });
      qc.invalidateQueries({ queryKey: ["messages-unread"] });
      if (a === "accept") router.push(`/messages/groups/${g.id}`);
    },
    // Davet bu arada iptal edildiyse listeyi tazele
    onError: () => qc.invalidateQueries({ queryKey: ["groups", "invites"] }),
  });
  return (
    <li className="rounded-card bg-surface-2 px-3.5 py-3">
      <div className="flex items-center gap-3">
        <GroupAvatar group={g} size={42} />
        <div className="min-w-0 flex-1">
          <p className="truncate text-[15px] font-semibold">{g.name}</p>
          <p className="truncate text-[13px] text-ink-muted">
            {g.invited_by ? t("invited_by", { name: g.invited_by.display_name }) : t("invited")} · {t("member_count", { count: g.member_count })}
          </p>
        </div>
      </div>
      {act.error && <p role="alert" className="mt-2 text-[13px] text-danger">{errorText(act.error, t("error"))}</p>}
      <div className="mt-2.5 flex gap-2">
        <Button className="h-9 min-h-9 flex-1 px-4 text-[14px]" busy={act.isPending && act.variables === "accept"} disabled={act.isPending} onClick={() => act.mutate("accept")}>
          {t("accept")}
        </Button>
        <Button variant="secondary" className="h-9 min-h-9 flex-1 bg-surface px-4 text-[14px]" busy={act.isPending && act.variables === "decline"} disabled={act.isPending} onClick={() => act.mutate("decline")}>
          {t("decline")}
        </Button>
      </div>
    </li>
  );
}

// ---------- Kişi seçici ----------

/** Kullanıcı adı ya da ada göre arama (users/search); seçilenler çip olarak görünür. */
export function UserPicker({ selected, onChange, exclude, max }: { selected: UserCard[]; onChange: (u: UserCard[]) => void; exclude: Set<string>; max: number }) {
  const t = useTranslations("groups");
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
    queryFn: () => api<UserCard[]>(`users/search?q=${encodeURIComponent(query)}&limit=8`),
    staleTime: 30_000,
  });
  const chosen = new Set(selected.map((u) => u.id));
  const results = (res.data ?? []).filter((u) => !exclude.has(u.id));
  const full = selected.length >= max;

  function toggle(u: UserCard) {
    if (chosen.has(u.id)) onChange(selected.filter((x) => x.id !== u.id));
    else if (!full) onChange([...selected, u]);
  }

  return (
    <div className="flex flex-col gap-2.5">
      {selected.length > 0 && (
        <ul className="flex flex-wrap gap-1.5" aria-label={t("selected_people")}>
          {selected.map((u) => (
            <li key={u.id} className="inline-flex h-9 items-center gap-1.5 rounded-pill bg-accent-tint pl-1 pr-1 text-[14px] font-medium text-accent-text">
              <Avatar name={u.display_name} url={u.avatar_url} size={28} />
              <span className="max-w-[14ch] truncate">{u.display_name}</span>
              <button type="button" onClick={() => toggle(u)} aria-label={t("remove_person", { name: u.display_name })}
                className="inline-flex h-7 w-7 items-center justify-center rounded-full hover:bg-black/5">
                <X className="h-3.5 w-3.5" aria-hidden />
              </button>
            </li>
          ))}
        </ul>
      )}
      <label htmlFor={id} className="sr-only">{t("search_people")}</label>
      <div className="flex h-11 items-center gap-2 rounded-box border border-ring-idle bg-surface px-3.5 focus-within:border-accent">
        <Search className="h-4 w-4 shrink-0 text-ink-muted" aria-hidden />
        <input
          id={id}
          value={text}
          onChange={(e) => setText(e.target.value)}
          placeholder={t("search_people")}
          autoComplete="off"
          maxLength={50}
          className="min-w-0 flex-1 bg-transparent text-[15px] outline-none placeholder:text-ink-muted focus-visible:outline-none"
        />
      </div>
      {full && <p className="text-[13px] text-ink-muted">{t("limit_reached", { max: GROUP_MAX })}</p>}
      {query && (
        <ul className="overflow-hidden rounded-box bg-surface" aria-busy={res.isFetching} aria-label={t("search_results")}>
          {res.isSuccess && results.length === 0 && <li className="px-4 py-3 text-[14px] text-ink-muted">{t("no_people")}</li>}
          {results.map((u) => {
            const on = chosen.has(u.id);
            return (
              <li key={u.id}>
                <button type="button" onClick={() => toggle(u)} aria-pressed={on} disabled={!on && full}
                  className="flex w-full items-center gap-3 px-3.5 py-2.5 text-left hover:bg-surface-2 disabled:opacity-50">
                  <Avatar name={u.display_name} url={u.avatar_url} size={36} />
                  <span className="min-w-0 flex-1">
                    <span className="block truncate text-[15px] font-medium">{u.display_name}</span>
                    <span className="block truncate text-[13px] text-ink-muted">@{u.username}</span>
                  </span>
                  <span className={clsx("inline-flex h-6 w-6 shrink-0 items-center justify-center rounded-full border-2", on ? "border-accent bg-accent text-accent-ink" : "border-ring-idle")} aria-hidden>
                    {on && <Check className="h-3.5 w-3.5" strokeWidth={3} />}
                  </span>
                </button>
              </li>
            );
          })}
        </ul>
      )}
    </div>
  );
}

// ---------- Fotoğraf ----------

/** Grup fotoğrafını yükler (kırpılmaz; sunucu uzun kenarı 1024'e indirir) ve anahtarı döner. */
async function uploadGroupPhoto(file: File) {
  const slot = await api<{ upload_url: string; fields: Record<string, string> }>("me/images/upload-url", {
    method: "POST",
    body: { kind: "group", content_type: file.type || "image/heic", size_bytes: file.size },
  });
  await uploadToStorage(slot.upload_url, slot.fields, file, () => undefined);
  return slot.fields.key!;
}

function setGroupPhoto(gid: string, key: string) {
  return api<Group>(`groups/${gid}/photo`, { method: "PUT", body: { key } });
}

// ---------- Yeni grup ----------

export function NewGroup({ meId }: { meId: string }) {
  const t = useTranslations("groups");
  const tm = useTranslations("messages");
  const qc = useQueryClient();
  const router = useRouter();
  const skipText = useSkipText();
  const [name, setName] = useState("");
  const [people, setPeople] = useState<UserCard[]>([]);
  const [file, setFile] = useState<File | null>(null);
  const [preview, setPreview] = useState<string | null>(null);
  const [done, setDone] = useState<{ group: Group; skipped: InviteSkip[]; photoError: string | null } | null>(null);
  const fileInput = useRef<HTMLInputElement>(null);

  useEffect(() => () => { if (preview) URL.revokeObjectURL(preview); }, [preview]);

  const create = useMutation({
    mutationFn: async () => {
      const g = await api<Group & { skipped: InviteSkip[] }>("groups", { method: "POST", body: { name: name.trim(), member_usernames: people.map((p) => p.username) } });
      let photoError: string | null = null;
      if (file) {
        try {
          await setGroupPhoto(g.id, await uploadGroupPhoto(file));
        } catch (e) {
          photoError = errorText(e, t("photo_failed"));
        }
      }
      return { group: g, skipped: g.skipped ?? [], photoError };
    },
    onSuccess: (r) => {
      qc.invalidateQueries({ queryKey: ["groups"] });
      if (r.skipped.length || r.photoError) setDone(r);
      else router.replace(`/messages/groups/${r.group.id}`);
    },
  });

  if (done) {
    return (
      <div className="flex h-full flex-col overflow-y-auto">
        <Header title={t("new_group")} back="/messages?folder=groups" />
        <div className="flex flex-col gap-4 px-4 py-6 sm:px-6">
          <Notice tone="success">{t("created", { name: done.group.name })}</Notice>
          {done.skipped.length > 0 && (
            <div className="rounded-card bg-surface px-4 py-3">
              <p className="font-semibold">{t("skipped_title", { count: done.skipped.length })}</p>
              <ul className="mt-1.5 list-disc pl-5 text-[14.5px] text-ink-muted">
                {done.skipped.map((s) => <li key={s.username}>{skipText(s)}</li>)}
              </ul>
            </div>
          )}
          {done.photoError && <Notice tone="error">{done.photoError}</Notice>}
          <Link href={`/messages/groups/${done.group.id}`} className={buttonClass("primary", "self-start")}>{t("open_group")}</Link>
        </div>
      </div>
    );
  }

  return (
    <div className="flex h-full flex-col">
      <Header title={t("new_group")} back="/messages?folder=groups" />
      <form
        className="flex min-h-0 flex-1 flex-col gap-6 overflow-y-auto px-4 py-6 sm:px-6"
        onSubmit={(e) => { e.preventDefault(); if (name.trim()) create.mutate(); }}
      >
        <div className="flex items-center gap-4">
          <button type="button" onClick={() => fileInput.current?.click()} aria-label={file ? t("change_photo") : t("add_photo")}
            className="relative inline-flex h-20 w-20 shrink-0 items-center justify-center overflow-hidden rounded-[30%] bg-surface text-ink-muted hover:bg-surface-2">
            {preview ? (
              // eslint-disable-next-line @next/next/no-img-element
              <img src={preview} alt="" className="h-full w-full object-contain" />
            ) : file ? (
              <span className="px-1 text-center text-[11px]">{file.name}</span>
            ) : (
              <Camera className="h-7 w-7" strokeWidth={1.6} aria-hidden />
            )}
          </button>
          <div className="flex flex-col items-start gap-1">
            <span className="text-[15px] font-medium">{t("photo_optional")}</span>
            <span className="text-[13px] text-ink-muted">{t("photo_hint")}</span>
            {file && (
              <button type="button" onClick={() => { setFile(null); setPreview(null); }} className="text-[13px] font-semibold text-danger hover:underline">
                {t("remove_photo")}
              </button>
            )}
          </div>
          <input ref={fileInput} type="file" accept={IMAGE_TYPES} className="sr-only" tabIndex={-1} aria-hidden
            onChange={(e) => {
              const f = e.target.files?.[0];
              e.target.value = "";
              if (!f) return;
              setFile(f);
              const heic = /hei[cf]/i.test(f.type) || /\.hei[cf]$/i.test(f.name);
              setPreview(heic ? null : URL.createObjectURL(f));
            }} />
        </div>
        <TextField label={t("name")} name="group-name" required maxLength={60} value={name} onChange={(e) => setName(e.target.value)} placeholder={t("name_placeholder")} hint={t("name_hint")} />
        <div className="flex flex-col gap-2">
          <span className="text-sm font-medium">{t("people")}</span>
          <p className="-mt-1 text-[13px] text-ink-muted">{t("people_hint")}</p>
          <UserPicker selected={people} onChange={setPeople} exclude={new Set([meId])} max={GROUP_MAX - 1} />
        </div>
        {create.error && <Notice tone="error">{errorText(create.error, tm("error"))}</Notice>}
        <Button type="submit" busy={create.isPending} disabled={!name.trim()} className="self-start">{t("create")}</Button>
      </form>
    </div>
  );
}

function Header({ title, back, children }: { title: string; back: string; children?: React.ReactNode }) {
  const t = useTranslations("messages");
  return (
    <header className="flex min-h-[63px] shrink-0 items-center gap-3 bg-surface px-3 py-2.5 sm:px-4">
      <Link href={back} className="inline-flex h-11 w-11 shrink-0 items-center justify-center rounded-full hover:bg-surface-2" aria-label={t("back")}>
        <ArrowLeft className="h-5 w-5" strokeWidth={1.8} />
      </Link>
      <h1 className="min-w-0 flex-1 truncate text-[17px] font-semibold">{title}</h1>
      {children}
    </header>
  );
}

// ---------- Grup bilgisi ----------

type Confirm =
  | { kind: "leave" }
  | { kind: "remove"; user: UserCard }
  | { kind: "cancel_invite"; user: UserCard }
  | { kind: "remove_photo" };

export function GroupInfo({ group, meId }: { group: Group; meId: string }) {
  const t = useTranslations("groups");
  const tm = useTranslations("messages");
  const qc = useQueryClient();
  const router = useRouter();
  const skipText = useSkipText();
  const gid = group.id;
  const admin = group.my_role === "admin";
  const members = useQuery({ queryKey: ["group-members", gid], queryFn: () => api<GroupMember[]>(`groups/${gid}/members`) });
  const all = members.data ?? [];
  const active = all.filter((m) => m.status === "active").sort((a, b) => (a.role === b.role ? 0 : a.role === "admin" ? -1 : 1));
  const invited = all.filter((m) => m.status === "invited");
  const [renaming, setRenaming] = useState(false);
  const [name, setName] = useState(group.name);
  const [inviting, setInviting] = useState(false);
  const [picked, setPicked] = useState<UserCard[]>([]);
  const [inviteResult, setInviteResult] = useState<{ invited: UserCard[]; skipped: InviteSkip[] } | null>(null);
  const [confirm, setConfirm] = useState<Confirm | null>(null);
  const [menuFor, setMenuFor] = useState<string | null>(null);
  const [error, setError] = useState<string | null>(null);
  const fileInput = useRef<HTMLInputElement>(null);

  const setGroup = (g: Group) => qc.setQueryData(["group", gid], g);
  const refresh = () => {
    qc.invalidateQueries({ queryKey: ["group-members", gid] });
    qc.invalidateQueries({ queryKey: ["group", gid] });
    qc.invalidateQueries({ queryKey: ["groups"] });
  };
  const fail = (e: unknown) => setError(errorText(e, t("error")));

  const rename = useMutation({
    mutationFn: () => api<Group>(`groups/${gid}`, { method: "PATCH", body: { name: name.trim() } }),
    onSuccess: (g) => { setGroup(g); setRenaming(false); setError(null); refresh(); },
    onError: fail,
  });
  const photo = useMutation({
    mutationFn: async (file: File | null) => (file ? setGroupPhoto(gid, await uploadGroupPhoto(file)) : api<Group>(`groups/${gid}/photo`, { method: "DELETE" })),
    onSuccess: (g) => { setGroup(g); setError(null); refresh(); },
    onError: fail,
  });
  const mute = useMutation({
    mutationFn: (muted: boolean) => api<Group>(`groups/${gid}/me`, { method: "PATCH", body: { muted } }),
    onMutate: (muted) => setGroup({ ...group, muted }),
    onSuccess: (g) => { setGroup(g); qc.invalidateQueries({ queryKey: ["groups"] }); qc.invalidateQueries({ queryKey: ["messages-unread"] }); },
    onError: (e) => { setGroup(group); fail(e); },
  });
  const invite = useMutation({
    mutationFn: () => api<{ invited: UserCard[]; skipped: InviteSkip[] }>(`groups/${gid}/invites`, { method: "POST", body: { usernames: picked.map((u) => u.username) } }),
    onSuccess: (r) => { setInviteResult(r); setPicked([]); setInviting(false); setError(null); refresh(); },
    onError: fail,
  });
  const role = useMutation({
    mutationFn: ({ uid, r }: { uid: string; r: "admin" | "member" }) => api<GroupMember>(`groups/${gid}/members/${uid}`, { method: "PATCH", body: { role: r } }),
    onSuccess: () => { setError(null); refresh(); },
    onError: fail,
  });
  const remove = useMutation({
    mutationFn: ({ uid, invite: inv }: { uid: string; invite: boolean }) =>
      api(inv ? `groups/${gid}/invites/${uid}` : `groups/${gid}/members/${uid}`, { method: "DELETE" }),
    onSuccess: () => { setError(null); refresh(); },
    onError: fail,
  });
  const leave = useMutation({
    mutationFn: () => api(`groups/${gid}/leave`, { method: "POST" }),
    onSuccess: () => {
      qc.invalidateQueries({ queryKey: ["groups"] });
      qc.invalidateQueries({ queryKey: ["messages-unread"] });
      router.replace("/messages?folder=groups");
    },
    onError: fail,
  });

  useEffect(() => {
    if (!menuFor) return;
    const close = (e: MouseEvent) => !(e.target as HTMLElement).closest("[data-member-menu]") && setMenuFor(null);
    const key = (e: KeyboardEvent) => e.key === "Escape" && setMenuFor(null);
    document.addEventListener("mousedown", close);
    document.addEventListener("keydown", key);
    return () => { document.removeEventListener("mousedown", close); document.removeEventListener("keydown", key); };
  }, [menuFor]);

  const exclude = new Set([meId, ...all.map((m) => m.user.id)]);
  const room = Math.max(0, GROUP_MAX - group.member_count - group.invited_count);

  const confirmText: Record<Confirm["kind"], { title: string; body: string; label: string }> = {
    leave: { title: t("leave_confirm"), body: admin ? t("leave_confirm_body_admin") : t("leave_confirm_body"), label: t("leave") },
    remove: { title: t("remove_confirm", { name: confirm?.kind === "remove" ? confirm.user.display_name : "" }), body: t("remove_confirm_body"), label: t("remove") },
    cancel_invite: { title: t("cancel_invite_confirm", { name: confirm?.kind === "cancel_invite" ? confirm.user.display_name : "" }), body: t("cancel_invite_body"), label: t("cancel_invite") },
    remove_photo: { title: t("remove_photo_confirm"), body: t("remove_photo_body"), label: t("remove_photo") },
  };

  return (
    <div className="flex h-full flex-col">
      <Header title={t("info")} back={`/messages/groups/${gid}`} />
      <div className="min-h-0 flex-1 overflow-y-auto px-4 pb-10 pt-6 sm:px-6">
        {/* Fotoğraf ve ad */}
        <section className="flex flex-col items-center gap-3 text-center">
          {group.photo ? (
            // Kırpılmadan: kendi oranında, en fazla 200 px
            // eslint-disable-next-line @next/next/no-img-element
            <img src={group.photo.url} alt={t("photo_alt", { name: group.name })} width={group.photo.width} height={group.photo.height}
              className="block h-auto max-h-[200px] w-auto max-w-[min(320px,100%)] rounded-card bg-surface-2 object-contain" />
          ) : (
            <GroupAvatar group={group} size={96} />
          )}
          {admin && (
            <div className="flex flex-wrap justify-center gap-2">
              <button type="button" onClick={() => fileInput.current?.click()} disabled={photo.isPending} className={buttonClass("secondary", "h-9 min-h-9 px-4 text-[14px]")}>
                <Camera className="h-4 w-4" aria-hidden /> {photo.isPending ? t("uploading") : group.photo ? t("change_photo") : t("add_photo")}
              </button>
              {group.photo && (
                <button type="button" onClick={() => setConfirm({ kind: "remove_photo" })} disabled={photo.isPending} className={buttonClass("danger", "h-9 min-h-9 text-[14px]")}>
                  {t("remove_photo")}
                </button>
              )}
              <input ref={fileInput} type="file" accept={IMAGE_TYPES} className="sr-only" tabIndex={-1} aria-hidden
                onChange={(e) => { const f = e.target.files?.[0]; e.target.value = ""; if (f) photo.mutate(f); }} />
            </div>
          )}
          {renaming ? (
            <form className="flex w-full max-w-[420px] flex-col gap-2 text-left" onSubmit={(e) => { e.preventDefault(); if (name.trim()) rename.mutate(); }}>
              <TextField label={t("name")} name="rename" required maxLength={60} value={name} onChange={(e) => setName(e.target.value)} autoFocus />
              <div className="flex gap-2">
                <Button type="submit" busy={rename.isPending} disabled={!name.trim()} className="h-9 min-h-9 px-4 text-[14px]">{t("save")}</Button>
                <Button type="button" variant="ghost" className="h-9 min-h-9 px-4 text-[14px]" onClick={() => { setRenaming(false); setName(group.name); }}>{tm("cancel")}</Button>
              </div>
            </form>
          ) : (
            <div>
              <h2 className="text-[22px] font-bold tracking-[-0.02em]">{group.name}</h2>
              <p className="text-[14px] text-ink-muted">
                {t("member_count", { count: group.member_count })}
                {group.invited_count > 0 && ` · ${t("invited_count", { count: group.invited_count })}`}
              </p>
              {admin && (
                <button type="button" onClick={() => { setName(group.name); setRenaming(true); }} className="mt-1 text-[14px] font-semibold text-accent-text hover:underline">
                  {t("rename")}
                </button>
              )}
            </div>
          )}
        </section>

        {error && <div className="mt-5"><Notice tone="error">{error}</Notice></div>}

        <section className="mt-6 rounded-card bg-surface px-4 py-3.5">
          <Toggle checked={group.muted} onChange={(v) => mute.mutate(v)} label={t("mute")} hint={t("mute_hint")} disabled={mute.isPending} />
        </section>

        {/* Davet */}
        {admin && (
          <section className="mt-4 rounded-card bg-surface px-4 py-3.5">
            {!inviting ? (
              <button type="button" onClick={() => { setInviting(true); setInviteResult(null); }} disabled={room === 0}
                className="flex min-h-11 w-full items-center gap-3 text-left text-[15px] font-semibold disabled:opacity-50">
                <span className="inline-flex h-9 w-9 items-center justify-center rounded-full bg-accent-tint text-accent-text"><UserPlus className="h-[18px] w-[18px]" aria-hidden /></span>
                {t("invite_people")}
                {room === 0 && <span className="text-[13px] font-normal text-ink-muted">{t("group_full")}</span>}
              </button>
            ) : (
              <form className="flex flex-col gap-3" onSubmit={(e) => { e.preventDefault(); if (picked.length) invite.mutate(); }}>
                <p className="font-semibold">{t("invite_people")}</p>
                <UserPicker selected={picked} onChange={setPicked} exclude={exclude} max={room} />
                <div className="flex gap-2">
                  <Button type="submit" busy={invite.isPending} disabled={!picked.length} className="h-9 min-h-9 px-4 text-[14px]">{t("send_invites", { count: picked.length })}</Button>
                  <Button type="button" variant="ghost" className="h-9 min-h-9 px-4 text-[14px]" onClick={() => { setInviting(false); setPicked([]); }}>{tm("cancel")}</Button>
                </div>
              </form>
            )}
            {inviteResult && (
              <div className="mt-3 flex flex-col gap-2" role="status">
                {inviteResult.invited.length > 0 && (
                  <p className="text-[14.5px]">{t("invited_ok", { count: inviteResult.invited.length, names: inviteResult.invited.map((u) => u.display_name).join(", ") })}</p>
                )}
                {inviteResult.skipped.length > 0 && (
                  <div className="text-[14px] text-ink-muted">
                    <p className="font-semibold text-ink">{t("skipped_title", { count: inviteResult.skipped.length })}</p>
                    <ul className="mt-1 list-disc pl-5">{inviteResult.skipped.map((s) => <li key={s.username}>{skipText(s)}</li>)}</ul>
                  </div>
                )}
              </div>
            )}
          </section>
        )}

        {/* Üyeler */}
        <section aria-labelledby="members-h" className="mt-4 rounded-card bg-surface px-4 py-3">
          <h2 id="members-h" className="pb-1 text-[15px] font-bold">{t("members_title", { count: active.length })}</h2>
          <ul>
            {active.map((m) => {
              const self = m.user.id === meId;
              const canManage = admin && !self;
              const hasMenu = canManage || (self && m.role === "admin");
              return (
                <li key={m.user.id} className="relative flex items-center gap-3 border-b border-line py-2.5 last:border-b-0">
                  <Link href={`/u/${m.user.username}`} className="flex min-w-0 flex-1 items-center gap-3">
                    <Avatar name={m.user.display_name} url={m.user.avatar_url} size={40} />
                    <span className="min-w-0">
                      <span className="block truncate text-[15px] font-medium">{m.user.display_name}{self && <span className="font-normal text-ink-muted"> · {tm("you")}</span>}</span>
                      <span className="block truncate text-[13px] text-ink-muted">@{m.user.username}</span>
                    </span>
                  </Link>
                  {m.role === "admin" && (
                    <span className="inline-flex shrink-0 items-center gap-1 rounded-pill bg-accent-tint px-2 py-0.5 text-[12px] font-semibold text-accent-text">
                      <Shield className="h-3 w-3" aria-hidden /> {t("admin")}
                    </span>
                  )}
                  {hasMenu && (
                    <div className="relative shrink-0" data-member-menu>
                      <button type="button" onClick={() => setMenuFor((x) => (x === m.user.id ? null : m.user.id))} aria-expanded={menuFor === m.user.id}
                        aria-label={t("member_actions", { name: m.user.display_name })}
                        className="inline-flex h-9 w-9 items-center justify-center rounded-full hover:bg-surface-2">
                        <MoreHorizontal className="h-[18px] w-[18px]" />
                      </button>
                      {menuFor === m.user.id && (
                        <div role="menu" className="absolute right-0 top-10 z-20 w-56 rounded-box bg-surface p-1.5 shadow-float">
                          {m.role === "admin" ? (
                            <MenuItem onClick={() => { setMenuFor(null); role.mutate({ uid: m.user.id, r: "member" }); }}>{self ? t("step_down") : t("make_member")}</MenuItem>
                          ) : (
                            <MenuItem onClick={() => { setMenuFor(null); role.mutate({ uid: m.user.id, r: "admin" }); }}>{t("make_admin")}</MenuItem>
                          )}
                          {canManage && <MenuItem danger onClick={() => { setMenuFor(null); setConfirm({ kind: "remove", user: m.user }); }}>{t("remove")}</MenuItem>}
                        </div>
                      )}
                    </div>
                  )}
                </li>
              );
            })}
          </ul>
        </section>

        {invited.length > 0 && (
          <section aria-labelledby="invited-h" className="mt-4 rounded-card bg-surface px-4 py-3">
            <h2 id="invited-h" className="pb-1 text-[15px] font-bold">{t("pending_title", { count: invited.length })}</h2>
            <ul>
              {invited.map((m) => (
                <li key={m.user.id} className="flex items-center gap-3 border-b border-line py-2.5 last:border-b-0">
                  <Link href={`/u/${m.user.username}`} className="flex min-w-0 flex-1 items-center gap-3 opacity-80">
                    <Avatar name={m.user.display_name} url={m.user.avatar_url} size={40} />
                    <span className="min-w-0">
                      <span className="block truncate text-[15px] font-medium">{m.user.display_name}</span>
                      <span className="block truncate text-[13px] text-ink-muted">@{m.user.username} · {t("invite_pending")}</span>
                    </span>
                  </Link>
                  {admin && (
                    <button type="button" onClick={() => setConfirm({ kind: "cancel_invite", user: m.user })}
                      className={buttonClass("ghost", "h-9 min-h-9 shrink-0 px-3 text-[13.5px]")}>
                      {t("cancel_invite")}
                    </button>
                  )}
                </li>
              ))}
            </ul>
          </section>
        )}

        <section className="mt-6">
          <button type="button" onClick={() => setConfirm({ kind: "leave" })} disabled={leave.isPending}
            className="inline-flex min-h-11 items-center gap-2 rounded-pill px-4 text-[15px] font-semibold text-danger hover:bg-danger/10">
            <Trash2 className="h-[18px] w-[18px]" aria-hidden /> {t("leave")}
          </button>
        </section>
      </div>

      <ConfirmDialog
        open={!!confirm}
        title={confirm ? confirmText[confirm.kind].title : ""}
        body={confirm ? confirmText[confirm.kind].body : ""}
        confirmLabel={confirm ? confirmText[confirm.kind].label : ""}
        cancelLabel={tm("cancel")}
        onConfirm={() => {
          if (!confirm) return;
          if (confirm.kind === "leave") leave.mutate();
          else if (confirm.kind === "remove") remove.mutate({ uid: confirm.user.id, invite: false });
          else if (confirm.kind === "cancel_invite") remove.mutate({ uid: confirm.user.id, invite: true });
          else photo.mutate(null);
        }}
        onClose={() => setConfirm(null)}
      />
    </div>
  );
}

function MenuItem({ children, onClick, danger }: { children: React.ReactNode; onClick: () => void; danger?: boolean }) {
  return (
    <button type="button" role="menuitem" onClick={onClick}
      className={clsx("block min-h-10 w-full rounded-box px-3 py-2 text-left text-[14.5px] hover:bg-surface-2", danger && "text-danger")}>
      {children}
    </button>
  );
}

/** Grup bulunamadı (çıkarıldım, grup silindi ya da hiç üye olmadım). */
export function GroupMissing({ error }: { error: unknown }) {
  const t = useTranslations("groups");
  const notFound = error instanceof ApiError && error.status === 404;
  return (
    <div className="flex flex-col items-start gap-4 p-6">
      <Notice tone="error">{notFound ? t("not_found") : error instanceof ApiError && error.message ? error.message : t("error")}</Notice>
      <Link href="/messages?folder=groups" className={buttonClass("secondary")}>{t("back_to_groups")}</Link>
    </div>
  );
}
