"use client";

import { useMutation, useQuery, useQueryClient } from "@tanstack/react-query";
import clsx from "clsx";
import { Aperture, Camera, Maximize2, MapPin, Sparkles, X } from "lucide-react";
import { useLocale, useTranslations } from "next-intl";
import { useParams } from "next/navigation";
import { useState } from "react";
import { Avatar } from "@/components/Avatar";
import { AddToCollection } from "@/components/collections";
import { CritiqueFields, CritiqueSection } from "@/components/critique";
import { LicenseFields, LicenseInfo } from "@/components/license";
import { RedoCard } from "@/components/redo";
import { ZoomViewer } from "@/components/ZoomViewer";
import { CommentPolicyField, Comments } from "@/components/Comments";
import { LikeButton } from "@/components/LikeButton";
import { ReportButton } from "@/components/ReportDialog";
import { ExifChip, ExifGrid } from "@/components/ExifChip";
import { FollowButton } from "@/components/FollowButton";
import { JustifiedWall } from "@/components/JustifiedWall";
import { ShareButton } from "@/components/ShareButton";
import { LoadError, NotFoundState, errorText } from "@/components/states";
import { Button, Notice, TextArea, TextField, buttonClass } from "@/components/ui";
import { Link, useRouter } from "@/i18n/navigation";
import { ApiError, api } from "@/lib/api";
import { formatDateTime } from "@/lib/dates";
import { cameraName, countryName, genitive } from "@/lib/format";
import { useMe } from "@/lib/hooks";
import type { CommentPolicy, License, Location, Page, PhotoCard as PhotoCardData, PhotoDetail, Profile } from "@/lib/types";

function mapUrl(loc: Location) {
  return `/map?layer=photos&lat=${loc.latitude}&lng=${loc.longitude}&z=13`;
}

export default function PhotoPage() {
  const { id } = useParams<{ id: string }>();
  const t = useTranslations("photo");
  const locale = useLocale();
  const { data: me } = useMe();
  const qc = useQueryClient();
  const router = useRouter();
  const [editing, setEditing] = useState(false);
  const [zoom, setZoom] = useState(false);

  const q = useQuery({
    queryKey: ["photo", id],
    queryFn: () => api<PhotoDetail>(`photos/${id}`),
    refetchInterval: (query) => (query.state.data?.status === "processing" ? 2000 : false),
  });

  const author = q.data?.user.username;
  const profile = useQuery({
    queryKey: ["profile", author],
    enabled: !!author,
    queryFn: () => api<Profile>(`users/${author}`),
  });
  const others = useQuery({
    queryKey: ["photos", "user", author, "more"],
    enabled: !!author && q.data?.status === "published",
    queryFn: () => api<Page<PhotoCardData>>(`users/${author}/photos?limit=6`),
    retry: false,
  });

  const save = useMutation({
    mutationFn: (body: Record<string, unknown>) => api<PhotoDetail>(`photos/${id}`, { method: "PATCH", body }),
    onSuccess: (data) => {
      qc.setQueryData(["photo", id], data);
      qc.invalidateQueries({ queryKey: ["comments", id] });
      qc.invalidateQueries({ queryKey: ["critiques", id] });
      setEditing(false);
    },
  });

  const remove = useMutation({
    mutationFn: () => api(`photos/${id}`, { method: "DELETE" }),
    onSuccess: () => {
      qc.invalidateQueries();
      router.replace(me ? `/u/${me.username}` : "/");
    },
  });

  if (q.error && !q.data) {
    const e = q.error instanceof ApiError ? q.error : null;
    if (e?.status === 404) return <NotFoundState title={t("not_found")} />;
    // Bağlantı/sunucu hatası: yeniden denenebilir
    if (!e || e.status === 0 || e.status >= 500) {
      return (
        <div className="mx-auto max-w-[680px] px-4 py-20">
          <LoadError error={q.error} busy={q.isFetching} onRetry={() => void q.refetch()} />
        </div>
      );
    }
    return (
      <div className="mx-auto max-w-[680px] px-4 py-20">
        <Notice tone="error">{e?.message || t("not_found")}</Notice>
        {e?.code === "private_profile" && (
          <p className="mt-4 text-ink-muted">{t("private_hint")}</p>
        )}
      </div>
    );
  }
  if (!q.data) return <div className="h-[70vh]" aria-busy />;

  const photo = q.data;
  const more = (others.data?.items ?? []).filter((p) => p.id !== photo.id).slice(0, 5);
  const isOwner = me?.id === photo.user.id;
  const img = photo.images.full ?? photo.images.feed;

  if (photo.status === "processing" || photo.status === "pending") {
    return (
      <div className="mx-auto max-w-[680px] px-4 py-24">
        <h1 className="text-title">{t("processing_title")}</h1>
        <p className="mt-2 text-ink-muted">{t("processing_body")}</p>
        <div className="mt-8 h-1.5 overflow-hidden rounded-pill bg-surface-2">
          <div className="h-full w-1/3 animate-[slide_1.2s_ease-in-out_infinite] rounded-pill bg-accent" />
        </div>
        <style>{`@keyframes slide{0%{transform:translateX(-100%)}100%{transform:translateX(300%)}}`}</style>
      </div>
    );
  }

  if (photo.status === "rejected") {
    return (
      <div className="mx-auto max-w-[680px] px-4 py-24">
        <h1 className="text-title">{t("rejected_title")}</h1>
        <ul className="mt-4 flex flex-col gap-2">
          {photo.rejection?.map((r) => (
            <li key={r.code} className="rounded-box bg-danger/10 px-4 py-3 text-[15px] text-danger">
              {r.message}
            </li>
          ))}
        </ul>
        <p className="mt-4 text-ink-muted">{t("rejected_body")}</p>
        <div className="mt-8 flex gap-3">
          <Link href="/upload" className={buttonClass("primary")}>
            {t("try_another")}
          </Link>
          <Button variant="danger" onClick={() => remove.mutate()} busy={remove.isPending}>
            {t("discard")}
          </Button>
        </div>
      </div>
    );
  }

  const details = (
    <>
      {photo.width && photo.height && (
        <p className="tnum text-sm text-ink-muted">
          {photo.width} × {photo.height} px
        </p>
      )}
      {me && !isOwner && <ReportButton targetType="photo" targetId={photo.id} />}
      {isOwner && !editing && (
        <div className="flex gap-2">
          <Button variant="secondary" onClick={() => setEditing(true)}>
            {t("edit")}
          </Button>
          <Button variant="ghost" busy={remove.isPending} onClick={() => window.confirm(t("delete_confirm")) && remove.mutate()}>
            {t("delete")}
          </Button>
        </div>
      )}
    </>
  );

  const place = profile.data?.city ?? countryName(profile.data?.country ?? null, locale);
  const authorMeta = [place, profile.data ? t("followers_count", { count: profile.data.followers_count }) : null].filter(Boolean).join(", ");
  const cameraLabel = photo.exif ? cameraName(photo.exif.camera_make, photo.exif.camera_model) : "";
  // İndirme kapalıysa sahibi dışındakiler için sağ tık ve sürükleme engellenir (caydırıcı)
  const protect = !!photo.downloads_disabled && !isOwner;
  const when = photo.exif?.taken_at ?? photo.published_at;
  const firstName = photo.user.display_name.split(/\s+/)[0];

  return (
    <article className="mx-auto max-w-[1440px] px-0 sm:px-6 lg:px-10">
      <div className="grid items-start gap-5 lg:grid-cols-[minmax(0,1fr)_408px] lg:gap-6">
        {/* Fotoğraf kendi oranında; asla kırpılmaz */}
        <div className="flex justify-center">
          {img && (
            <button
              type="button"
              onClick={() => setZoom(true)}
              aria-label={t("open_zoom")}
              className="group relative block cursor-zoom-in sm:rounded-card"
              onContextMenu={protect ? (e) => e.preventDefault() : undefined}
            >
              {/* eslint-disable-next-line @next/next/no-img-element */}
              <img
                src={img.url}
                alt={photo.title ?? ""}
                width={img.width}
                height={img.height}
                draggable={!protect}
                onDragStart={protect ? (e) => e.preventDefault() : undefined}
                className={clsx("fade-in print-placeholder block h-auto max-h-[calc(100dvh-7rem)] w-auto max-w-full object-contain sm:rounded-card", protect && "select-none [-webkit-touch-callout:none] [-webkit-user-drag:none]")}
              />
              <span className="pointer-events-none absolute right-3 top-3 grid h-10 w-10 place-items-center rounded-full bg-black/55 text-white opacity-0 transition-opacity group-hover:opacity-100 group-focus-visible:opacity-100" aria-hidden>
                <Maximize2 className="h-[18px] w-[18px]" />
              </span>
            </button>
          )}
        </div>

        <aside className="mx-3 flex flex-col gap-4 rounded-card bg-surface p-5 sm:mx-0 sm:p-6">
          <div className="flex items-center gap-3">
            <Link href={`/u/${photo.user.username}`} className="flex min-w-0 flex-1 items-center gap-3 rounded-box">
              <Avatar name={photo.user.display_name} url={photo.user.avatar_url} size={46} />
              <span className="min-w-0">
                <span className="block truncate text-[16px] font-semibold">{photo.user.display_name}</span>
                {authorMeta && <span className="tnum block truncate text-[13px] text-ink-muted">{authorMeta}</span>}
              </span>
            </Link>
            {profile.data && !profile.data.is_me && <FollowButton profile={profile.data} size="sm" />}
          </div>

          {editing ? (
            <EditForm
              photo={photo}
              busy={save.isPending}
              error={save.isError ? errorText(save.error, t("save_failed")) : null}
              onCancel={() => (setEditing(false), save.reset())}
              onSave={(b) => save.mutate(b)}
            />
          ) : (
            <>
              <div>
                {photo.title && <h1 className="text-[34px] font-bold leading-[38px] tracking-[-0.035em] max-sm:text-[30px] max-sm:leading-[34px]">{photo.title}</h1>}
                {when && <p className="tnum mt-2 text-[13px] text-ink-muted">{formatDateTime(when, locale)}</p>}
              </div>
              {photo.description && <p className="whitespace-pre-line text-[15px] leading-[23px]">{photo.description}</p>}
              {photo.tags.length > 0 && (
                <ul className="flex flex-wrap gap-1.5">
                  {photo.tags.map((tag) => (
                    <li key={tag}>
                      <Link href={`/search?q=${encodeURIComponent(tag)}`} className="rounded-pill">
                        <ExifChip className="hover:bg-line hover:text-ink">#{tag}</ExifChip>
                      </Link>
                    </li>
                  ))}
                </ul>
              )}
              <AiTags photo={photo} isOwner={isOwner} />
              {photo.exif && (
                <ExifGrid
                  exif={photo.exif}
                  locale={locale}
                  labels={{ shutter: t("shutter"), aperture: t("aperture"), iso: "ISO", focal: t("focal") }}
                />
              )}
              {(cameraLabel || photo.exif?.lens) && (
                <div className="flex flex-col gap-1.5 text-[14px] text-ink-muted">
                  {cameraLabel && (
                    <p className="flex items-center gap-2.5">
                      <Camera className="h-[18px] w-[18px] shrink-0" strokeWidth={1.8} aria-hidden />
                      {photo.exif?.camera_model ? (
                        <Link href={`/gear?camera=${encodeURIComponent(photo.exif.camera_model.trim())}`} className="hover:text-ink hover:underline" title={t("gear_link")}>
                          {cameraLabel}
                        </Link>
                      ) : cameraLabel}
                    </p>
                  )}
                  {photo.exif?.lens && (
                    <p className="flex items-center gap-2.5">
                      <Aperture className="h-[18px] w-[18px] shrink-0" strokeWidth={1.8} aria-hidden />
                      <Link href={`/gear?lens=${encodeURIComponent(photo.exif.lens.trim())}`} className="hover:text-ink hover:underline" title={t("gear_link")}>
                        {photo.exif.lens}
                      </Link>
                    </p>
                  )}
                </div>
              )}
              <LicenseInfo photo={photo} isOwner={isOwner} loggedIn={!!me} />
              {photo.location && (
                <div className="flex items-center gap-3 rounded-box bg-surface-2 p-3">
                  <span className="flex h-11 w-11 shrink-0 items-center justify-center rounded-[12px] bg-accent-tint text-accent-text">
                    <MapPin className="h-5 w-5" strokeWidth={1.8} aria-hidden />
                  </span>
                  <span className="min-w-0 flex-1 truncate text-[15px] font-semibold">
                    {photo.location.name || `${photo.location.latitude.toFixed(3)}, ${photo.location.longitude.toFixed(3)}`}
                  </span>
                  <Link href={mapUrl(photo.location)} className="inline-flex min-h-11 items-center rounded-box px-2 text-[14.5px] font-semibold text-accent-text hover:underline">
                    {t("see_on_map")}
                  </Link>
                </div>
              )}
              <RedoCard photo={photo} />
              {isOwner && photo.suggested_location && (
                <Notice>
                  {t("suggested_location")}{" "}
                  <button type="button" className="font-semibold text-accent-text underline underline-offset-4" onClick={() => save.mutate({ location: photo.suggested_location })}>
                    {t("add_location")}
                  </button>
                </Notice>
              )}
              {save.isError && <Notice tone="error">{errorText(save.error, t("save_failed"))}</Notice>}
              <div className="flex items-center gap-2.5">
                <LikeButton id={photo.id} liked={photo.liked_by_me} count={photo.like_count} size="lg" className="flex-1" />
                <ShareButton title={photo.title ?? undefined} size={52} />
              </div>
              {(isOwner || (me && !isOwner)) && (
                <div className="flex flex-wrap items-center gap-2 border-t border-line pt-4">
                  {photo.width && photo.height && (
                    <span className="tnum mr-auto text-caption text-ink-muted">
                      {photo.width} × {photo.height} px
                    </span>
                  )}
                  {me && !isOwner && <ReportButton targetType="photo" targetId={photo.id} />}
                  {isOwner && (
                    <>
                      <AddToCollection photoId={photo.id} />
                      <Button variant="secondary" onClick={() => (save.reset(), remove.reset(), setEditing(true))}>
                        {t("edit")}
                      </Button>
                      <Button variant="danger" busy={remove.isPending} onClick={() => window.confirm(t("delete_confirm")) && remove.mutate()}>
                        {t("delete")}
                      </Button>
                    </>
                  )}
                  {remove.isError && (
                    <div className="w-full">
                      <Notice tone="error">{errorText(remove.error, t("delete_failed"))}</Notice>
                    </div>
                  )}
                </div>
              )}
              <CritiqueSection photo={photo} />
              <Comments photo={photo} />
            </>
          )}
        </aside>
      </div>

      <ZoomViewer photo={photo} open={zoom} onClose={() => setZoom(false)} protect={protect} />

      {more.length > 0 && (
        <section aria-labelledby="more" className="mt-10 px-3 sm:px-0">
          <div className="mb-3.5 flex items-center justify-between">
            <h2 id="more" className="text-[21px] font-bold tracking-[-0.02em]">
              {t("more_from", { name: genitive(firstName!, locale) })}
            </h2>
            <Link href={`/u/${photo.user.username}`} className="inline-flex min-h-11 items-center text-[14.5px] font-semibold text-accent-text hover:underline">
              {t("go_profile")}
            </Link>
          </div>
          <JustifiedWall photos={more} target={260} maxRows={1} />
        </section>
      )}
    </article>
  );
}

function EditForm({ photo, busy, error, onCancel, onSave }: { photo: PhotoDetail; busy: boolean; error: string | null; onCancel: () => void; onSave: (b: Record<string, unknown>) => void }) {
  const t = useTranslations("photo");
  const tu = useTranslations("upload");
  const [title, setTitle] = useState(photo.title ?? "");
  const [description, setDescription] = useState(photo.description ?? "");
  const [tags, setTags] = useState(photo.tags.join(", "));
  const [policy, setPolicy] = useState<CommentPolicy>(photo.comment_policy ?? "everyone");
  const [critique, setCritique] = useState({ requested: !!photo.critique_requested, question: photo.critique_question ?? "" });
  const [rights, setRights] = useState<{ license: License; downloadsDisabled: boolean }>({ license: photo.license ?? "all_rights", downloadsDisabled: !!photo.downloads_disabled });
  // Konumu kaldırma formun parçası: diğer düzenlemelerle birlikte Kaydet'te gönderilir
  const [clearLocation, setClearLocation] = useState(false);

  return (
    <form
      className="flex flex-col gap-5"
      onSubmit={(e) => {
        e.preventDefault();
        onSave({
          title, description, tags: tags.split(",").map((s) => s.trim()).filter(Boolean), comment_policy: policy,
          critique_requested: critique.requested, critique_question: critique.requested ? critique.question.trim() : "",
          license: rights.license, downloads_disabled: rights.downloadsDisabled,
          ...(clearLocation ? { clear_location: true } : {}),
        });
      }}
    >
      <TextField label={tu("title")} name="title" value={title} maxLength={150} onChange={(e) => setTitle(e.target.value)} />
      <TextArea label={tu("description")} name="description" value={description} maxLength={2000} onChange={(e) => setDescription(e.target.value)} />
      <TextField label={tu("tags")} hint={tu("tags_hint")} name="tags" value={tags} onChange={(e) => setTags(e.target.value)} />
      <CommentPolicyField value={policy} onChange={setPolicy} />
      <div className="border-t border-line pt-5">
        <CritiqueFields requested={critique.requested} question={critique.question} onChange={setCritique} />
      </div>
      <div className="border-t border-line pt-5">
        <LicenseFields license={rights.license} downloadsDisabled={rights.downloadsDisabled} onChange={setRights} name="edit-license" />
      </div>
      {photo.location && (clearLocation ? (
        <p className="flex flex-wrap items-center gap-2 text-sm text-ink-muted">
          {t("location_will_be_removed")}
          <button type="button" className="font-semibold text-accent-text underline underline-offset-4" onClick={() => setClearLocation(false)}>
            {t("undo")}
          </button>
        </p>
      ) : (
        <Button type="button" variant="secondary" className="self-start" onClick={() => setClearLocation(true)}>
          {t("remove_location")}
        </Button>
      ))}
      {error && <Notice tone="error">{error}</Notice>}
      <div className="flex gap-3">
        <Button type="submit" busy={busy}>
          {t("save")}
        </Button>
        <Button type="button" variant="secondary" onClick={onCancel}>
          {t("cancel")}
        </Button>
      </div>
    </form>
  );
}

/** Otomatik etiketler: her biri aramaya gider; sahibi yanlış olanı × ile kaldırabilir (iyimser). */
function AiTags({ photo, isOwner }: { photo: PhotoDetail; isOwner: boolean }) {
  const t = useTranslations("photo");
  const qc = useQueryClient();
  const key = ["photo", photo.id];
  const removeTag = useMutation({
    mutationFn: (tag: string) => api<PhotoDetail>(`photos/${photo.id}/ai-tags?tag=${encodeURIComponent(tag)}`, { method: "DELETE" }),
    onMutate: async (tag) => {
      await qc.cancelQueries({ queryKey: key });
      const prev = qc.getQueryData<PhotoDetail>(key);
      qc.setQueryData<PhotoDetail>(key, (cur) => (cur ? { ...cur, ai_tags: (cur.ai_tags ?? []).filter((x) => x !== tag) } : cur));
      return { prev };
    },
    onSuccess: (data) => qc.setQueryData(key, data),
    onError: (_e, _tag, ctx) => ctx?.prev && qc.setQueryData(key, ctx.prev),
  });
  const tags = photo.ai_tags ?? [];
  if (!tags.length) return null;
  return (
    <section aria-labelledby={`ai-tags-${photo.id}`} className="flex flex-col gap-2">
      <h2 id={`ai-tags-${photo.id}`} className="flex items-center gap-1.5 text-[13px] font-semibold text-ink-muted" title={t("ai_tags_hint")}>
        <Sparkles className="h-3.5 w-3.5 text-accent-text" strokeWidth={2} aria-hidden />
        {t("ai_tags")}
        <span className="sr-only">({t("ai_tags_hint")})</span>
      </h2>
      <ul className="flex flex-wrap gap-1.5">
        {tags.map((tag) => (
          <li key={tag} className="inline-flex h-7 items-center rounded-pill bg-surface-2 text-caption font-semibold text-ink-muted">
            <Link
              href={`/search?q=${encodeURIComponent(tag)}`}
              className={clsx("inline-flex h-7 items-center rounded-pill hover:text-ink", isOwner ? "pl-2.5 pr-1" : "px-2.5")}
            >
              {tag}
            </Link>
            {isOwner && (
              <button
                type="button"
                onClick={() => removeTag.mutate(tag)}
                aria-label={t("ai_tag_remove", { tag })}
                title={t("ai_tag_remove", { tag })}
                className="mr-0.5 grid h-6 w-6 place-items-center rounded-full hover:bg-line hover:text-ink"
              >
                <X className="h-3.5 w-3.5" strokeWidth={2.2} aria-hidden />
              </button>
            )}
          </li>
        ))}
      </ul>
      {removeTag.isError && <p className="text-caption text-danger" role="alert">{t("ai_tag_remove_failed")}</p>}
    </section>
  );
}
