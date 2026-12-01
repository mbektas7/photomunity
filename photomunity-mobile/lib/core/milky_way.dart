import 'dart:math' as math;
import 'dart:typed_data';

/// Night AR için Samanyolu modeli: galaktik koordinatlarda (l, b) dağıtılmış ışık parçacıkları.
///
/// Gerçek gökyüzüne benzesin diye:
/// - Disk boyunca parlaklık çekirdeğe (l = 0) doğru artar, Kuğu bölgesinde (l ≈ 75°) ikinci bir parlaklık vardır.
/// - Çekirdek çevresinde sıcak renkli, kalın bir şişkinlik (bulge) bulunur.
/// - Kuğu'dan Yay'a uzanan Büyük Yarık (toz bulutu) bandı ortadan böler.
/// Parçacıkların RA/Dec değerleri bir kez hesaplanır; her karede yalnızca yerel yıldız zamanı değişir.
class MilkyWayModel {
  MilkyWayModel._(this.ra, this.dec, this.weight, this.warm, this.sizeDeg);

  final Float64List ra, dec; // radyan
  final Float32List weight; // 0–1 parlaklık
  final Float32List warm; // 0 soğuk (mavi-beyaz) → 1 sıcak (çekirdek sarısı)
  final Float32List sizeDeg; // parçacığın gökteki çapı (derece)

  int get length => ra.length;

  static final MilkyWayModel instance = _build();

  static const _rad = math.pi / 180;
  static const _ngpRa = 192.85948 * _rad;
  static const _ngpDec = 27.12825 * _rad;
  static const _lNcp = 122.93192 * _rad;

  /// Galaktik (l, b; derece) → ekvatoral (ra, dec; radyan).
  static (double, double) galacticToEquatorial(double lDeg, double bDeg) {
    final l = lDeg * _rad, b = bDeg * _rad;
    final sinDec = math.sin(b) * math.sin(_ngpDec) + math.cos(b) * math.cos(_ngpDec) * math.cos(_lNcp - l);
    final dec = math.asin(sinDec.clamp(-1.0, 1.0));
    final y = math.cos(b) * math.sin(_lNcp - l);
    final x = math.sin(b) * math.cos(_ngpDec) - math.cos(b) * math.sin(_ngpDec) * math.cos(_lNcp - l);
    return (_ngpRa + math.atan2(y, x), dec);
  }

  static double _gauss(math.Random r) {
    // Box–Muller
    final u = 1 - r.nextDouble(), v = r.nextDouble();
    return math.sqrt(-2 * math.log(u)) * math.cos(2 * math.pi * v);
  }

  /// l'yi −180…180 aralığına getirir (0 = çekirdek).
  static double _signed(double l) => ((l + 540) % 360) - 180;

  static bool _inRift(double l, double b) {
    final s = _signed(l);
    // Büyük Yarık: Kuğu (l≈80) → Kartal → Yay (l≈−10), bandın biraz kuzeyinde
    if (s < -12 || s > 85) return false;
    final center = 1.2 + 0.015 * s;
    return (b - center).abs() < 1.8 + 0.01 * (85 - s);
  }

  static MilkyWayModel _build() {
    final rnd = math.Random(7);
    final ra = <double>[], dec = <double>[], w = <double>[], warm = <double>[], size = <double>[];

    void add(double l, double b, double weight, double warmth, double sz) {
      final (r, d) = galacticToEquatorial(l, b);
      ra.add(r);
      dec.add(d);
      w.add(weight.clamp(0.0, 1.0));
      warm.add(warmth.clamp(0.0, 1.0));
      size.add(sz);
    }

    // Disk
    var disk = 0;
    while (disk < 4600) {
      final l = rnd.nextDouble() * 360;
      final s = _signed(l).abs();
      final density = 0.28 + 0.72 * math.exp(-math.pow(s / 42, 2)) + 0.3 * math.exp(-math.pow((_signed(l) - 75) / 22, 2));
      if (rnd.nextDouble() > density) continue;
      final sigma = 3.2 + 5.5 * math.exp(-math.pow(s / 32, 2));
      final b = _gauss(rnd) * sigma;
      if (_inRift(l, b) && rnd.nextDouble() < 0.7) continue;
      final bright = (0.35 + 0.65 * math.exp(-math.pow(s / 50, 2))) * (0.45 + 0.55 * rnd.nextDouble());
      add(l, b, bright * math.exp(-math.pow(b / (sigma * 1.6), 2)), math.exp(-math.pow(s / 28, 2)) * 0.8,
          0.55 + rnd.nextDouble() * 0.9);
      disk++;
    }
    // Çekirdek şişkinliği
    var bulge = 0;
    while (bulge < 1500) {
      final l = _gauss(rnd) * 8;
      final b = _gauss(rnd) * 5.5 - 0.8;
      if (_inRift(l, b) && rnd.nextDouble() < 0.55) continue;
      final r = math.sqrt(l * l + b * b);
      add(l, b, (0.55 + 0.45 * math.exp(-math.pow(r / 7, 2))) * (0.6 + 0.4 * rnd.nextDouble()), 1, 0.8 + rnd.nextDouble() * 1.1);
      bulge++;
    }
    // Pus: bandı dolduran geniş ve soluk ışık (tek tek parçacıklar seçilmesin)
    var haze = 0;
    while (haze < 700) {
      final l = rnd.nextDouble() * 360;
      final s = _signed(l).abs();
      if (rnd.nextDouble() > 0.35 + 0.65 * math.exp(-math.pow(s / 45, 2))) continue;
      final sigma = 3 + 4 * math.exp(-math.pow(s / 30, 2));
      final b = _gauss(rnd) * sigma;
      if (_inRift(l, b) && rnd.nextDouble() < 0.6) continue;
      add(l, b, 0.1 + 0.2 * math.exp(-math.pow(s / 35, 2)), math.exp(-math.pow(s / 25, 2)) * 0.7, 6 + rnd.nextDouble() * 4);
      haze++;
    }
    return MilkyWayModel._(
      Float64List.fromList(ra),
      Float64List.fromList(dec),
      Float32List.fromList(w),
      Float32List.fromList(warm),
      Float32List.fromList(size),
    );
  }

  /// Verilen an ve yer için tüm parçacıkların yüksekliği ve azimutu (derece).
  ({Float32List alt, Float32List az}) horizontal(int ms, double lat, double lng) {
    final n = length;
    final alt = Float32List(n), az = Float32List(n);
    final d = ms / 86400000 - 0.5 + 2440588 - 2451545;
    final lst = _rad * (280.16 + 360.9856235 * d) + _rad * lng;
    final phi = lat * _rad, sp = math.sin(phi), cp = math.cos(phi);
    for (var i = 0; i < n; i++) {
      final h = lst - ra[i];
      final sd = math.sin(dec[i]), cd = math.cos(dec[i]), ch = math.cos(h);
      final a = math.asin((sp * sd + cp * cd * ch).clamp(-1.0, 1.0));
      final z = math.atan2(math.sin(h), ch * sp - (sd / cd) * cp);
      alt[i] = a / _rad;
      az[i] = ((z / _rad + 180) % 360 + 360) % 360;
    }
    return (alt: alt, az: az);
  }
}
