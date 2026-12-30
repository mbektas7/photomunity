/** Mağaza bağlantıları. App Store kimliği Safari'deki uygulama şeridi için de kullanılır. */
export const APP_STORE_ID = "6837505186";
export const APP_STORE_URL = process.env.NEXT_PUBLIC_APP_STORE_URL || `https://apps.apple.com/app/photomunity/id${APP_STORE_ID}`;
export const PLAY_STORE_URL = process.env.NEXT_PUBLIC_PLAY_STORE_URL || null;
