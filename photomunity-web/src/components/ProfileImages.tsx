"use client";

import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import { Camera } from "lucide-react";
import { useTranslations } from "next-intl";
import { useRef } from "react";
import { ApiError, api, uploadToStorage } from "@/lib/api";
import type { Me } from "@/lib/types";
import { Avatar } from "./Avatar";
import { Notice } from "./ui";

export const PROFILE_IMAGE_TYPES = ["image/jpeg", "image/png", "image/webp", "image/heic", "image/heif"];

/** Profil görselini (avatar ya da kapak) yükler; güncel profil döner. Tanıtım sayfası da kullanır. */
export async function uploadProfileImage(kind: "avatar" | "cover", file: File) {
  const contentType = file.type || "image/heic";
  const slot = await api<{ upload_url: string; fields: Record<string, string> }>("me/images/upload-url", {
    method: "POST",
    body: { kind, content_type: contentType, size_bytes: file.size },
  });
  await uploadToStorage(slot.upload_url, slot.fields, file, () => undefined);
  return api<Me>("me/images/complete", { method: "POST", body: { kind, key: slot.fields.key } });
}

export function ProfileImages({ me }: { me: Me }) {
  const t = useTranslations("settings");
  const qc = useQueryClient();
  const avatarInput = useRef<HTMLInputElement>(null);
  const coverInput = useRef<HTMLInputElement>(null);

  const done = (data: Me) => {
    qc.setQueryData(["me"], data);
    qc.invalidateQueries({ queryKey: ["profile"] });
  };
  const upload = useMutation({ mutationFn: ({ kind, file }: { kind: "avatar" | "cover"; file: File }) => uploadProfileImage(kind, file), onSuccess: done });
  const remove = useMutation({ mutationFn: (kind: "avatar" | "cover") => api<Me>(`me/images/${kind}`, { method: "DELETE" }), onSuccess: done });

  const pick = (kind: "avatar" | "cover") => (e: React.ChangeEvent<HTMLInputElement>) => {
    const file = e.target.files?.[0];
    e.target.value = "";
    if (file && PROFILE_IMAGE_TYPES.includes(file.type || "image/heic")) upload.mutate({ kind, file });
  };
  const busy = (kind: string) => upload.isPending && upload.variables?.kind === kind;

  return (
    <div className="flex flex-col gap-5">
      <div className="relative">
        <button
          type="button"
          onClick={() => coverInput.current?.click()}
          className="group relative block aspect-[3/1] w-full overflow-hidden bg-surface-2"
          aria-label={t("change_cover")}
        >
          {me.cover_url && (
            // eslint-disable-next-line @next/next/no-img-element
            <img src={me.cover_url} alt="" className="h-full w-full object-cover" />
          )}
          <span className="absolute inset-0 flex items-center justify-center gap-2 bg-black/0 text-sm font-semibold text-white opacity-0 transition group-hover:bg-black/35 group-hover:opacity-100 group-focus-visible:bg-black/35 group-focus-visible:opacity-100">
            <Camera className="h-4 w-4" /> {busy("cover") ? t("uploading") : t("change_cover")}
          </span>
          {!me.cover_url && !busy("cover") && (
            <span className="absolute inset-0 flex items-center justify-center text-sm text-ink-muted group-hover:opacity-0">{t("add_cover")}</span>
          )}
        </button>
        <button
          type="button"
          onClick={() => avatarInput.current?.click()}
          className="absolute -bottom-8 left-5 rounded-full ring-4 ring-bg"
          aria-label={t("change_avatar")}
        >
          <Avatar name={me.display_name} url={me.avatar_url} size={88} className={busy("avatar") ? "opacity-50" : undefined} />
          <span className="absolute bottom-0 right-0 inline-flex h-8 w-8 items-center justify-center rounded-full bg-ink text-surface">
            <Camera className="h-4 w-4" />
          </span>
        </button>
      </div>
      <div className="flex flex-wrap gap-x-5 gap-y-1 pl-[120px] text-sm">
        {me.avatar_url && (
          <button type="button" className="text-ink-muted hover:text-ink" onClick={() => remove.mutate("avatar")}>
            {t("remove_avatar")}
          </button>
        )}
        {me.cover_url && (
          <button type="button" className="text-ink-muted hover:text-ink" onClick={() => remove.mutate("cover")}>
            {t("remove_cover")}
          </button>
        )}
      </div>
      {upload.error && (
        <Notice tone="error">{upload.error instanceof ApiError && upload.error.message ? upload.error.message : t("upload_failed")}</Notice>
      )}
      <p className="text-sm text-ink-muted">{t("images_hint")}</p>
      <input ref={avatarInput} type="file" accept={PROFILE_IMAGE_TYPES.join(",")} className="sr-only" onChange={pick("avatar")} />
      <input ref={coverInput} type="file" accept={PROFILE_IMAGE_TYPES.join(",")} className="sr-only" onChange={pick("cover")} />
    </div>
  );
}

const PUSH_TYPES = ["new_follower", "photo_liked", "photo_published", "photo_rejected", "photo_comment", "comment_reply", "contest_new", "contest_deadline", "contest_results"] as const;

const EMAIL_TYPES = ["weekly_digest", "contest_updated"] as const;
/** Açıklama satırı olan e-posta tercihleri */
const EMAIL_DESCRIBED: readonly string[] = ["weekly_digest"];

type Sound = "default" | "shutter" | "film";
type NotificationPrefs = { sound?: Sound; push: Record<string, boolean>; email?: Record<string, boolean> };

/** Bildirim sesi (mobil uygulamada çalar). Sistem sesi cihaza bağlı olduğu için dinletilemez. */
const SOUNDS: { key: Sound; file?: string }[] = [
  { key: "default" },
  { key: "shutter", file: "/sounds/pm_shutter.wav" },
  { key: "film", file: "/sounds/pm_film.wav" },
];

function playSound(file?: string) {
  if (!file) return;
  try {
    void new Audio(file).play().catch(() => {});
  } catch { /* tarayıcı sesi engelleyebilir */ }
}

export function NotificationSettingsForm() {
  const t = useTranslations("settings");
  const qc = useQueryClient();
  const key = ["notification-settings"];
  const { data } = useQuery({ queryKey: key, queryFn: () => api<NotificationPrefs>("me/notification-settings") });
  const save = useMutation({
    mutationFn: (patch: { sound?: Sound; push?: Record<string, boolean>; email?: Record<string, boolean> }) =>
      api<NotificationPrefs>("me/notification-settings", {
        method: "PATCH",
        body: { push: patch.push ?? {}, email: patch.email ?? {}, ...(patch.sound ? { sound: patch.sound } : {}) },
      }),
    onMutate: (patch) =>
      qc.setQueryData<NotificationPrefs>(key, (cur) => ({
        sound: patch.sound ?? cur?.sound,
        push: { ...cur?.push, ...patch.push },
        email: { ...cur?.email, ...patch.email },
      })),
    onSuccess: (res) => qc.setQueryData(key, res),
    onError: () => qc.invalidateQueries({ queryKey: key }),
  });
  if (!data) return null;
  const row = (label: string, checked: boolean, onChange: (v: boolean) => void, description?: string, descId?: string) => (
    <li key={label} className="flex items-center justify-between gap-6 py-3">
      <span className="min-w-0">
        <span className="block text-[15px]">{label}</span>
        {description && <span id={descId} className="mt-0.5 block text-sm text-ink-muted">{description}</span>}
      </span>
      <label className="relative inline-flex shrink-0 cursor-pointer">
        <input type="checkbox" className="peer sr-only" checked={checked} onChange={(e) => onChange(e.target.checked)} aria-label={label} aria-describedby={description ? descId : undefined} />
        <span className="h-7 w-12 rounded-full bg-line transition-colors peer-checked:bg-accent peer-focus-visible:outline-2 peer-focus-visible:outline-offset-2 peer-focus-visible:outline-accent" />
        <span className="absolute left-1 top-1 h-5 w-5 rounded-full bg-surface transition-transform peer-checked:translate-x-5" />
      </label>
    </li>
  );
  return (
    <div className="flex flex-col gap-6">
      <fieldset>
        <legend className="text-[15px] font-semibold">{t("sound_title")}</legend>
        <p className="mt-0.5 text-sm text-ink-muted">{t("sound_lead")}</p>
        <ul className="mt-2 divide-y divide-line overflow-hidden rounded-card bg-surface">
          {SOUNDS.map(({ key: s, file }) => (
            <li key={s} className="flex items-center justify-between gap-4 px-4 py-3">
              <label className="flex flex-1 cursor-pointer items-center gap-3 text-[15px]">
                <input
                  type="radio"
                  name="notification-sound"
                  className="h-4 w-4 accent-[var(--color-accent)]"
                  checked={(data.sound ?? "default") === s}
                  onChange={() => {
                    save.mutate({ sound: s });
                    playSound(file);
                  }}
                />
                {t(`sound.${s}`)}
              </label>
              {file && (
                <button type="button" onClick={() => playSound(file)} className="rounded-pill px-3 py-1.5 text-sm font-semibold text-accent-text hover:bg-surface-2">
                  {t("sound_preview")}
                </button>
              )}
            </li>
          ))}
        </ul>
      </fieldset>
      <ul className="divide-y divide-line overflow-hidden rounded-card bg-surface">
        {PUSH_TYPES.map((type) => row(t(`push.${type}`), !!data.push[type], (v) => save.mutate({ push: { [type]: v } })))}
        {/* Yalnız yöneticilerde: sunucu bu türü yalnız onlara döndürür */}
        {"report_new" in data.push && row(t("push.report_new"), !!data.push.report_new, (v) => save.mutate({ push: { report_new: v } }))}
      </ul>
      <div>
        <h3 className="text-[15px] font-semibold">{t("email_title")}</h3>
        <p className="mt-0.5 text-sm text-ink-muted">{t("email_lead")}</p>
        <ul className="mt-2 divide-y divide-line overflow-hidden rounded-card bg-surface">
          {EMAIL_TYPES.map((type) =>
            row(
              t(`email.${type}`),
              data.email?.[type] ?? true,
              (v) => save.mutate({ email: { [type]: v } }),
              EMAIL_DESCRIBED.includes(type) ? t(`email_desc.${type}`) : undefined,
              `email-desc-${type}`,
            ),
          )}
        </ul>
      </div>
    </div>
  );
}

