import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:purchases_flutter/purchases_flutter.dart';

import 'config.dart';

/// Reklamlar 1.0'da kapalı ve AdMob SDK'sı uygulamaya bağlı değil (izleme beyanı gerekmesin diye).
/// Reklamı açarken: pubspec'e google_mobile_ads, Info.plist'e GADApplicationIdentifier ve
/// NSUserTrackingUsageDescription, Podfile'da PERMISSION_APP_TRACKING_TRANSPARENCY geri eklenir;
/// eski uygulama git geçmişinde (UMP izin formu → ATT → MobileAds.initialize).
class AdsService {
  final ready = ValueNotifier<bool>(false);

  String get bannerUnit =>
      Platform.isIOS ? AppConfig.admobBannerIos : AppConfig.admobBannerAndroid;

  Future<void> start() async {}
}

/// Mağaza içi satın alma (RevenueCat). Yetki backend'de tutulur; burası yalnızca satın alma akışını yürütür.
class PurchasesService {
  bool _configured = false;

  bool get available =>
      AppConfig.proEnabled &&
      (Platform.isIOS ? AppConfig.revenueCatIos : AppConfig.revenueCatAndroid)
          .isNotEmpty;

  /// Oturum açınca çağrılır: RevenueCat kullanıcısı = backend kullanıcı kimliği (webhook'lar bununla eşleşir).
  Future<void> identify(String userId) async {
    if (!available) return;
    try {
      if (!_configured) {
        await Purchases.configure(
          PurchasesConfiguration(
            Platform.isIOS
                ? AppConfig.revenueCatIos
                : AppConfig.revenueCatAndroid,
          )..appUserID = userId,
        );
        _configured = true;
      } else {
        await Purchases.logIn(userId);
      }
    } catch (e) {
      debugPrint('RevenueCat başlatılamadı: $e');
    }
  }

  Future<void> reset() async {
    if (!_configured) return;
    try {
      await Purchases.logOut();
    } catch (_) {}
  }

  /// Aylık ve yıllık paketler; fiyatlar mağazadan, kullanıcının para biriminde gelir.
  Future<({Package? monthly, Package? annual})> packages() async {
    if (!_configured) return (monthly: null, annual: null);
    final current = (await Purchases.getOfferings()).current;
    return (monthly: current?.monthly, annual: current?.annual);
  }

  /// Satın alır; kullanıcı vazgeçerse false döner.
  Future<bool> buy(Package package) async {
    try {
      await Purchases.purchasePackage(package);
      return true;
    } on PlatformException catch (e) {
      if (PurchasesErrorHelper.getErrorCode(e) ==
          PurchasesErrorCode.purchaseCancelledError) {
        return false;
      }
      rethrow;
    }
  }

  Future<void> restore() async {
    if (_configured) await Purchases.restorePurchases();
  }
}
