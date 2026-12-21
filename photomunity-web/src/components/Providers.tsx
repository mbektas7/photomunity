"use client";

import { MutationCache, QueryCache, QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { useState } from "react";
import { ApiError } from "@/lib/api";

/** Oturum başka yerde kapandıysa (şifre değişti, başka sekmeden çıkış, token iptal) arayüz hemen "çıkış yapılmış"a geçer. */
function sessionLost(err: unknown) {
  return err instanceof ApiError && err.status === 401 && (err.code === "not_authenticated" || err.code === "invalid_token");
}

export function Providers({ children }: { children: React.ReactNode }) {
  const [client] = useState(() => {
    const onError = (err: unknown) => {
      if (sessionLost(err) && qc.getQueryData(["me"])) qc.setQueryData(["me"], null);
    };
    const qc: QueryClient = new QueryClient({
      queryCache: new QueryCache({ onError }),
      mutationCache: new MutationCache({ onError }),
      defaultOptions: {
        queries: {
          // Oturum/izin/bulunamadı hataları tekrar denenmez; ağ ve sunucu hataları bir kez daha denenir
          retry: (count, err) => !(err instanceof ApiError && err.status >= 400 && err.status < 500) && count < 2,
          refetchOnWindowFocus: false,
        },
      },
    });
    return qc;
  });
  return <QueryClientProvider client={client}>{children}</QueryClientProvider>;
}
