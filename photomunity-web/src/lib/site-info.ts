import "server-only";
import { mergeLegalOwner, type LegalOwner, type SiteInfo } from "./legal";
import { serverGet } from "./server-api";

/** Yönetim panelindeki yasal/iletişim bilgisi (GET /site-info). Sayfa en fazla 5 dk'da bir yeniden okur,
 *  yani panelde yapılan değişiklik yeniden derleme gerekmeden yansır. API'ye ulaşılamazsa ortam değerleri. */
export async function getLegalOwner(locale: string): Promise<LegalOwner> {
  return mergeLegalOwner(await serverGet<SiteInfo>("site-info", locale, 300));
}
