"use client";

import { useMutation, useQuery } from "@tanstack/react-query";
import clsx from "clsx";
import { Eye, EyeOff, PlugZap, RotateCcw, Save } from "lucide-react";
import { useLocale, useTranslations } from "next-intl";
import { Fragment, useId, useState } from "react";
import { ActionButton, Card, Chip, Failed, Loading, PageHeader, errorText, fmtDate, useAdminAction, useConfirm } from "@/components/admin";
import { Notice } from "@/components/ui";
import type { SettingItem, SettingSource, SettingTestResult, SettingsResponse } from "@/lib/admin-types";
import { api } from "@/lib/api";
import { useMe } from "@/lib/hooks";

const SOURCE_TONE: Record<SettingSource, "acc" | "muted" | "warn" | "danger"> = {
  db: "acc",
  env: "muted",
  none: "warn",
  unreadable: "danger",
};

/** Yardım metnindeki alan adlarını (ör. platform.claude.com) bağlantıya çevirir. */
function HelpText({ text }: { text: string }) {
  const parts = text.split(/\b((?:[a-z0-9-]+\.)+(?:com|io|net|org))\b/g);
  return (
    <>
      {parts.map((p, i) =>
        i % 2 === 1 ? (
          <a key={i} href={`https://${p}`} target="_blank" rel="noopener noreferrer" className="font-semibold text-accent-text hover:underline">
            {p}
          </a>
        ) : (
          <Fragment key={i}>{p}</Fragment>
        ),
      )}
    </>
  );
}

export default function AdminIntegrations() {
  const t = useTranslations("admin");
  const { data: me } = useMe();
  const owner = !!me?.is_admin_owner;
  const q = useQuery({
    queryKey: ["admin", "settings"],
    queryFn: () => api<SettingsResponse>("admin/settings"),
    enabled: owner,
  });
  const [dialog, ask] = useConfirm();

  return (
    <>
      <PageHeader title={t("nav_integrations")} sub={t("int_sub")} />
      {!owner ? (
        <Notice tone="error">{t("int_owner_only")}</Notice>
      ) : (
        <div className="flex flex-col gap-3.5">
          {q.data && !q.data.encryption_key_configured && <Notice>{t("int_enc_hint")}</Notice>}
          {q.error && <Failed error={q.error} />}
          {q.isLoading && <Loading />}
          {q.data?.groups.map((g) => (
            <Card key={g.key}>
              <h2 className="mb-1 text-[16px] font-bold">{t(`int_group_${g.key}` as "int_group_ai")}</h2>
              <ul>
                {g.items.map((item) => (
                  <SettingRow key={item.key} item={item} ask={ask} />
                ))}
              </ul>
            </Card>
          ))}
        </div>
      )}
      {dialog}
    </>
  );
}

type Ask = ReturnType<typeof useConfirm>[1];

function SettingRow({ item, ask }: { item: SettingItem; ask: Ask }) {
  const t = useTranslations("admin");
  const locale = useLocale();
  const lang = locale === "en" ? "en" : "tr";
  const id = useId();
  const label = item.label[lang];
  // Gizli alanlar asla önceden doldurulmaz; seçim ve anahtar alanları mevcut değerle başlar
  const initial = item.type === "bool" ? item.masked ?? "false" : item.type === "choice" ? item.masked ?? item.choices[0] ?? "" : "";
  const [value, setValue] = useState(initial);
  const [show, setShow] = useState(false);
  const [saved, setSaved] = useState(false);
  const [result, setResult] = useState<SettingTestResult | null>(null);
  const change = (v: string) => {
    setValue(v);
    setSaved(false);
  };

  const save = useAdminAction(
    (v: string) => api<SettingItem>(`admin/settings/${item.key}`, { method: "PUT", body: { value: v } }),
    () => {
      if (item.type !== "bool" && item.type !== "choice") setValue("");
      setShow(false);
      setSaved(true);
      setResult(null);
    },
  );
  const revert = useAdminAction(() => api<SettingItem>(`admin/settings/${item.key}`, { method: "DELETE" }), () => {
    setResult(null);
    setSaved(false);
  });
  const test = useMutation({
    mutationFn: () => api<SettingTestResult>(`admin/settings/${item.key}/test`, { method: "POST" }),
    onSuccess: setResult,
    onMutate: () => {
      setResult(null);
      setSaved(false);
    },
  });

  const fixed = item.type === "bool" || item.type === "choice";
  const dirty = fixed ? value !== initial || item.source !== "db" : value.trim().length > 0;
  const busy = save.isPending || revert.isPending;
  const err = save.error ?? revert.error ?? test.error;

  const onRevert = async () => {
    const ok = await ask({ title: t("int_revert_title", { name: label }), body: t("int_revert_body"), confirm: t("int_revert"), note: false, danger: true });
    if (ok) revert.mutate(undefined);
  };

  const inputCls = "w-full rounded-xl border border-line bg-bg px-3 text-sm outline-none focus:border-accent aria-[invalid=true]:border-[#d92d20]";
  const describedBy = `${id}-help`;

  return (
    <li className="flex flex-col gap-3 border-b border-line py-4 last:border-b-0 lg:flex-row lg:gap-6">
      <div className="min-w-0 lg:w-[42%]">
        <div className="flex flex-wrap items-center gap-2">
          <label htmlFor={`${id}-input`} className="text-[14.5px] font-semibold">{label}</label>
          <Chip tone={SOURCE_TONE[item.source]}>{t(`int_src_${item.source}` as "int_src_db")}</Chip>
        </div>
        <p id={describedBy} className="mt-1 text-[13px] leading-relaxed text-ink-muted"><HelpText text={item.help[lang]} /></p>
        {item.masked && (
          <p className="mt-1.5 text-[13px]">
            <span className="text-ink-muted">{t("int_current")}: </span>
            <code className="break-all rounded-md bg-surface-2 px-1.5 py-0.5 font-mono text-[12.5px]">{item.masked}</code>
          </p>
        )}
        {item.updated_at && (
          <p className="mt-1 text-[12.5px] text-ink-muted">
            {t("int_updated", { who: item.updated_by ? `@${item.updated_by}` : "—", date: fmtDate(item.updated_at, locale, true) })}
          </p>
        )}
      </div>

      <form
        className="flex min-w-0 flex-1 flex-col gap-2.5"
        onSubmit={(e) => {
          e.preventDefault();
          setSaved(false);
          if (dirty) save.mutate(value);
        }}
      >
        {item.source === "unreadable" && <Notice tone="error">{t("int_unreadable_hint")}</Notice>}
        {item.type === "bool" ? (
          <label className="flex items-center gap-3 text-sm">
            <span className="relative inline-flex shrink-0">
              <input id={`${id}-input`} type="checkbox" role="switch" className="peer sr-only" aria-describedby={describedBy}
                checked={value === "true"} onChange={(e) => change(e.target.checked ? "true" : "false")} />
              <span className="h-7 w-12 rounded-full bg-ring-idle transition-colors peer-checked:bg-accent peer-focus-visible:outline-2 peer-focus-visible:outline-offset-2 peer-focus-visible:outline-accent" />
              <span className="absolute left-1 top-1 h-5 w-5 rounded-full bg-white transition-transform peer-checked:translate-x-5" />
            </span>
            {value === "true" ? t("int_on") : t("int_off")}
          </label>
        ) : item.type === "choice" ? (
          <select id={`${id}-input`} value={value} onChange={(e) => change(e.target.value)} aria-describedby={describedBy} className={clsx(inputCls, "h-10")}>
            {item.choices.map((c) => <option key={c} value={c}>{c}</option>)}
          </select>
        ) : item.type === "multiline" ? (
          <textarea
            id={`${id}-input`}
            value={value}
            onChange={(e) => change(e.target.value)}
            rows={5}
            maxLength={item.max_length}
            spellCheck={false}
            autoComplete="off"
            placeholder={item.secret ? t("int_secret_ph") : t("int_value_ph")}
            aria-describedby={describedBy}
            className={clsx(inputCls, "py-2 font-mono text-[12.5px] leading-relaxed")}
          />
        ) : (
          <div className="flex gap-2">
            <input
              id={`${id}-input`}
              type={item.type === "int" || item.type === "float" ? "number" : item.secret && !show ? "password" : "text"}
              inputMode={item.type === "int" ? "numeric" : item.type === "float" ? "decimal" : undefined}
              step={item.type === "float" ? "any" : undefined}
              min={item.min ?? undefined}
              max={item.max ?? undefined}
              maxLength={item.max_length}
              value={value}
              onChange={(e) => change(e.target.value)}
              autoComplete={item.secret ? "new-password" : "off"}
              spellCheck={false}
              placeholder={item.secret ? t("int_secret_ph") : item.masked ?? t("int_value_ph")}
              aria-describedby={describedBy}
              className={clsx(inputCls, "h-10 min-w-0 flex-1", item.secret && "font-mono")}
            />
            {item.secret && (
              <button
                type="button"
                onClick={() => setShow((s) => !s)}
                aria-label={show ? t("int_hide") : t("int_show")}
                aria-pressed={show}
                title={show ? t("int_hide") : t("int_show")}
                className="grid h-10 w-10 shrink-0 place-items-center rounded-full border border-line bg-surface text-ink-muted hover:bg-surface-2 hover:text-ink"
              >
                {show ? <EyeOff className="h-4 w-4" aria-hidden /> : <Eye className="h-4 w-4" aria-hidden />}
              </button>
            )}
          </div>
        )}

        <div className="flex flex-wrap items-center gap-2">
          <ActionButton type="submit" tone="dark" icon={Save} disabled={!dirty || busy}>{t("int_save")}</ActionButton>
          {item.testable && (
            <ActionButton icon={PlugZap} disabled={test.isPending || busy} onClick={() => test.mutate()}>
              {test.isPending ? t("int_testing") : t("int_test")}
            </ActionButton>
          )}
          {(item.source === "db" || item.source === "unreadable") && (
            <ActionButton icon={RotateCcw} disabled={busy} onClick={onRevert}>{t("int_revert")}</ActionButton>
          )}
        </div>
        {saved && !save.isPending && !save.error && <Notice tone="success">{t("int_saved")}</Notice>}
        {result && (
          <Notice tone={result.ok ? "success" : "error"}>
            {t.has(`int_t_${result.code}`) ? t(`int_t_${result.code}` as "int_t_ok") : t("int_t_failed")}
            {result.message ? <span className="ml-1 opacity-80">({result.message})</span> : null}
          </Notice>
        )}
        {err && <Notice tone="error">{errorText(err, t("error"))}</Notice>}
      </form>
    </li>
  );
}
