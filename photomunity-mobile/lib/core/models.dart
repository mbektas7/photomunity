// Backend şemalarının (app/schemas.py) Dart karşılıkları.
import 'dart:typed_data';

T? _opt<T>(Object? v) => v as T?;
double? _d(Object? v) => (v as num?)?.toDouble();

class UserCard {
  UserCard({
    required this.id,
    required this.username,
    required this.displayName,
    this.avatarUrl,
    required this.isPublic,
    required this.isPro,
  });
  final String id;
  final String username;
  final String displayName;
  final String? avatarUrl;
  final bool isPublic;
  final bool isPro;

  factory UserCard.fromJson(Map<String, dynamic> j) => UserCard(
    id: j['id'] as String,
    username: j['username'] as String,
    displayName: j['display_name'] as String,
    avatarUrl: _opt(j['avatar_url']),
    isPublic: j['is_public'] as bool? ?? true,
    isPro: j['is_pro'] as bool? ?? false,
  );
}

class Equipment {
  Equipment({
    this.id,
    required this.type,
    required this.brand,
    required this.model,
  });
  final String? id;
  final String type;
  final String brand;
  final String model;

  factory Equipment.fromJson(Map<String, dynamic> j) => Equipment(
    id: _opt(j['id']),
    type: j['type'] as String,
    brand: j['brand'] as String,
    model: j['model'] as String,
  );

  Map<String, dynamic> toJson() => {
    'type': type,
    'brand': brand,
    'model': model,
  };
}

class Me extends UserCard {
  Me({
    required super.id,
    required super.username,
    required super.displayName,
    super.avatarUrl,
    required super.isPublic,
    required super.isPro,
    required this.email,
    required this.emailVerified,
    this.coverUrl,
    this.bio,
    this.website,
    required this.specialties,
    required this.locale,
    this.city,
    this.country,
    this.latitude,
    this.longitude,
    required this.equipment,
    this.onboardingDone = true,
    this.hasPhotos = false,
    this.defaultLicense = 'all_rights',
    this.defaultDownloadsDisabled = false,
    this.callPermission = 'everyone',
  });

  /// Beni kimler arayabilir: everyone (mesajlaştığım herkes) | following | nobody.
  final String callPermission;

  /// Yüklemede varsayılan kullanım hakkı ve indirme ayarı (Revizyon 7).
  final String defaultLicense;
  final bool defaultDownloadsDisabled;

  final String email;
  final bool emailVerified;
  final String? coverUrl;
  final String? bio;
  final String? website;
  final List<String> specialties;
  final String locale;
  final String? city;
  final String? country;
  final double? latitude;
  final double? longitude;
  final List<Equipment> equipment;

  /// Kayıt sonrası tanıtım bitti ya da kapatıldı (eski hesaplar için hep true).
  final bool onboardingDone;
  final bool hasPhotos;

  /// "Profilini tamamla" adımları: profil fotoğrafı, hakkında, ekipman, ilk fotoğraf.
  List<bool> get onboardingSteps => [
    avatarUrl != null,
    (bio?.isNotEmpty ?? false) || specialties.isNotEmpty,
    equipment.isNotEmpty,
    hasPhotos,
  ];

  factory Me.fromJson(Map<String, dynamic> j) {
    final card = UserCard.fromJson(j);
    return Me(
      id: card.id,
      username: card.username,
      displayName: card.displayName,
      avatarUrl: card.avatarUrl,
      isPublic: card.isPublic,
      isPro: card.isPro,
      email: j['email'] as String,
      emailVerified: j['email_verified'] as bool? ?? false,
      coverUrl: _opt(j['cover_url']),
      bio: _opt(j['bio']),
      website: _opt(j['website']),
      specialties: ((j['specialties'] as List?) ?? const []).cast<String>(),
      locale: j['locale'] as String? ?? 'tr',
      city: _opt(j['city']),
      country: _opt(j['country']),
      latitude: _d(j['latitude']),
      longitude: _d(j['longitude']),
      equipment: ((j['equipment'] as List?) ?? const [])
          .map((e) => Equipment.fromJson(e as Map<String, dynamic>))
          .toList(),
      onboardingDone: j['onboarding_done'] as bool? ?? true,
      hasPhotos: j['has_photos'] as bool? ?? false,
      defaultLicense: j['default_license'] as String? ?? 'all_rights',
      defaultDownloadsDisabled: j['default_downloads_disabled'] as bool? ?? false,
      callPermission: j['call_permission'] as String? ?? 'everyone',
    );
  }
}

class Profile extends UserCard {
  Profile({
    required super.id,
    required super.username,
    required super.displayName,
    super.avatarUrl,
    required super.isPublic,
    required super.isPro,
    this.bio,
    this.website,
    this.coverUrl,
    required this.specialties,
    this.city,
    this.country,
    required this.equipment,
    required this.followersCount,
    required this.followingCount,
    required this.photosCount,
    required this.isFollowing,
    required this.isMe,
    required this.canViewPhotos,
    this.themeWins = 0,
  });

  /// Kazanılan haftalık tema sayısı (profil rozeti).
  final int themeWins;

  final String? bio;
  final String? website;
  final String? coverUrl;
  final List<String> specialties;
  final String? city;
  final String? country;
  final List<Equipment> equipment;
  final int followersCount;
  final int followingCount;
  final int photosCount;
  final bool isFollowing;
  final bool isMe;
  final bool canViewPhotos;

  factory Profile.fromJson(Map<String, dynamic> j) {
    final c = UserCard.fromJson(j);
    return Profile(
      id: c.id,
      username: c.username,
      displayName: c.displayName,
      avatarUrl: c.avatarUrl,
      isPublic: c.isPublic,
      isPro: c.isPro,
      coverUrl: _opt(j['cover_url']),
      bio: _opt(j['bio']),
      website: _opt(j['website']),
      specialties: ((j['specialties'] as List?) ?? const []).cast<String>(),
      city: _opt(j['city']),
      country: _opt(j['country']),
      equipment: ((j['equipment'] as List?) ?? const [])
          .map((e) => Equipment.fromJson(e as Map<String, dynamic>))
          .toList(),
      followersCount: j['followers_count'] as int? ?? 0,
      followingCount: j['following_count'] as int? ?? 0,
      photosCount: j['photos_count'] as int? ?? 0,
      isFollowing: j['is_following'] as bool? ?? false,
      isMe: j['is_me'] as bool? ?? false,
      canViewPhotos: j['can_view_photos'] as bool? ?? false,
      themeWins: j['theme_wins'] as int? ?? 0,
    );
  }
}

class ImageVariant {
  ImageVariant(this.url, this.width, this.height);
  final String url;
  final int width;
  final int height;
  double get ratio => height == 0 ? 1.5 : width / height;

  factory ImageVariant.fromJson(Map<String, dynamic> j) =>
      ImageVariant(j['url'] as String, j['width'] as int, j['height'] as int);
}

class PhotoCard {
  PhotoCard({
    required this.id,
    required this.user,
    this.title,
    required this.images,
    required this.likeCount,
    required this.likedByMe,
    this.publishedAt,
    this.exif,
    this.place,
    this.commentCount = 0,
    this.commentsOff = false,
    this.lastComment,
    this.critiqueRequested = false,
    this.critiqueQuestion,
    this.critiqueCount = 0,
  });
  final String id;
  final UserCard user;
  final String? title;
  final Map<String, ImageVariant> images;
  final int likeCount;
  final bool likedByMe;
  final DateTime? publishedAt;

  /// Akış kartında özet (diyafram, enstantane, ISO, odak); detayda tam EXIF.
  final Exif? exif;

  /// Sahibin eklediği konumun adı.
  final String? place;

  /// Akış kartında yorum düğmesi ve son yorum önizlemesi.
  final int commentCount;
  final bool commentsOff;
  final ({String username, String body})? lastComment;

  /// Eleştiri modu: sahibi eleştiri istiyor, sorusu ve gelen eleştiri sayısı.
  final bool critiqueRequested;
  final String? critiqueQuestion;
  final int critiqueCount;

  ImageVariant? get thumb => images['thumb'] ?? images['feed'];
  ImageVariant? get feed => images['feed'] ?? images['full'];
  ImageVariant? get full => images['full'] ?? images['feed'];
  double get ratio => (feed ?? thumb)?.ratio ?? 1.5;

  static Map<String, ImageVariant> _images(Object? v) =>
      ((v as Map?) ?? const {}).map(
        (k, e) => MapEntry(
          k as String,
          ImageVariant.fromJson(e as Map<String, dynamic>),
        ),
      );

  factory PhotoCard.fromJson(Map<String, dynamic> j) => PhotoCard(
    id: j['id'] as String,
    user: UserCard.fromJson(j['user'] as Map<String, dynamic>),
    title: _opt(j['title']),
    images: _images(j['images']),
    likeCount: j['like_count'] as int? ?? 0,
    likedByMe: j['liked_by_me'] as bool? ?? false,
    publishedAt: j['published_at'] == null
        ? null
        : DateTime.parse(j['published_at'] as String),
    exif: j['exif'] == null
        ? null
        : Exif.fromJson(j['exif'] as Map<String, dynamic>),
    place: _opt(j['place']),
    commentCount: j['comment_count'] as int? ?? 0,
    commentsOff: j['comments_off'] as bool? ?? false,
    lastComment: j['last_comment'] is Map
        ? (
            username: (j['last_comment'] as Map)['username'] as String,
            body: (j['last_comment'] as Map)['body'] as String,
          )
        : null,
    critiqueRequested: j['critique_requested'] as bool? ?? false,
    critiqueQuestion: _opt(j['critique_question']),
    critiqueCount: j['critique_count'] as int? ?? 0,
  );
}

/// Sonuçlanmış bir yarışmada ilk üçe giren kare (profildeki "Ödüllü fotoğraflar").
class Award {
  Award.fromJson(Map<String, dynamic> j)
    : rank = j['rank'] as int,
      prize = _opt(j['prize']),
      contestId = j['contest_id'] as String,
      contestTitle = j['contest_title'] as String,
      photo = PhotoCard.fromJson(j['photo'] as Map<String, dynamic>);
  final int rank;
  final String? prize;
  final String contestId;
  final String contestTitle;
  final PhotoCard photo;
}

/// Topluluğa katılma isteği (yönetici görünümü).
class JoinRequest {
  JoinRequest.fromJson(Map<String, dynamic> j)
    : user = UserCard.fromJson(j['user'] as Map<String, dynamic>),
      createdAt = DateTime.parse(j['created_at'] as String);
  final UserCard user;
  final DateTime createdAt;
}

class Exif {
  Exif.fromJson(Map<String, dynamic> j)
    : cameraMake = _opt(j['camera_make']),
      cameraModel = _opt(j['camera_model']),
      lens = _opt(j['lens']),
      focalLength = _d(j['focal_length_mm']),
      focal35 = _opt(j['focal_length_35mm']),
      aperture = _d(j['aperture']),
      shutter = _opt(j['shutter_display']),
      iso = _opt(j['iso']),
      takenAt = j['taken_at'] == null
          ? null
          : DateTime.parse(j['taken_at'] as String);

  final String? cameraMake;
  final String? cameraModel;
  final String? lens;
  final double? focalLength;
  final int? focal35;
  final double? aperture;
  final String? shutter;
  final int? iso;
  final DateTime? takenAt;

  String? get camera {
    if (cameraModel == null) return cameraMake;
    final make = cameraMake;
    if (make != null &&
        !cameraModel!.toLowerCase().startsWith(
          make.toLowerCase().split(' ').first,
        )) {
      return '$make $cameraModel';
    }
    return cameraModel;
  }
}

class GeoPoint {
  GeoPoint(this.latitude, this.longitude, [this.name]);
  final double latitude;
  final double longitude;
  final String? name;

  factory GeoPoint.fromJson(Map<String, dynamic> j) =>
      GeoPoint(_d(j['latitude'])!, _d(j['longitude'])!, _opt(j['name']));
  Map<String, dynamic> toJson() => {
    'latitude': latitude,
    'longitude': longitude,
    'name': name,
  };
}

class PhotoDetail extends PhotoCard {
  PhotoDetail.fromJson(Map<String, dynamic> j)
    : description = _opt(j['description']),
      tags = ((j['tags'] as List?) ?? const []).cast<String>(),
      aiTags = ((j['ai_tags'] as List?) ?? const []).cast<String>(),
      width = _opt(j['width']),
      height = _opt(j['height']),
      location = j['location'] == null
          ? null
          : GeoPoint.fromJson(j['location'] as Map<String, dynamic>),
      suggestedLocation = j['suggested_location'] == null
          ? null
          : GeoPoint.fromJson(j['suggested_location'] as Map<String, dynamic>),
      status = j['status'] as String,
      rejection = ((j['rejection'] as List?) ?? const [])
          .map((r) => (r as Map)['message'] as String)
          .toList(),
      commentPolicy = j['comment_policy'] as String? ?? 'everyone',
      canComment = j['can_comment'] as bool? ?? false,
      license = j['license'] as String? ?? 'all_rights',
      downloadsDisabled = j['downloads_disabled'] as bool? ?? false,
      super(
        id: j['id'] as String,
        user: UserCard.fromJson(j['user'] as Map<String, dynamic>),
        title: _opt(j['title']),
        images: PhotoCard._images(j['images']),
        likeCount: j['like_count'] as int? ?? 0,
        likedByMe: j['liked_by_me'] as bool? ?? false,
        publishedAt: j['published_at'] == null
            ? null
            : DateTime.parse(j['published_at'] as String),
        exif: j['exif'] == null
            ? null
            : Exif.fromJson(j['exif'] as Map<String, dynamic>),
        place: _opt(j['place']),
        commentCount: j['comment_count'] as int? ?? 0,
        critiqueRequested: j['critique_requested'] as bool? ?? false,
        critiqueQuestion: _opt(j['critique_question']),
        critiqueCount: j['critique_count'] as int? ?? 0,
      );

  /// all_rights | cc_by | cc_by_nc | contact
  final String license;
  final bool downloadsDisabled;

  final String? description;
  final List<String> tags;

  /// Görselden otomatik çıkarılan etiketler (istek diline göre, sahibinin kaldırdıkları hariç).
  final List<String> aiTags;
  final int? width;
  final int? height;
  final GeoPoint? location;
  final GeoPoint? suggestedLocation;
  final String status; // pending | processing | published | rejected
  final List<String> rejection;
  final String commentPolicy; // everyone | followers | off
  final bool canComment;

  bool get isProcessing => status == 'processing' || status == 'pending';
}

class Page<T> {
  Page(this.items, this.nextCursor);
  final List<T> items;
  final String? nextCursor;
}

class AppNotification {
  AppNotification.fromJson(Map<String, dynamic> j)
    : id = j['id'] as String,
      type = j['type'] as String,
      text = j['text'] as String,
      actor = j['actor'] == null
          ? null
          : UserCard.fromJson(j['actor'] as Map<String, dynamic>),
      photoId = (j['photo'] as Map?)?['id'] as String?,
      photoThumb = (j['photo'] as Map?)?['thumb_url'] as String?,
      data = ((j['data'] as Map?) ?? const {}).map(
        (k, v) => MapEntry('$k', '$v'),
      ),
      read = j['read'] as bool? ?? false,
      createdAt = DateTime.parse(j['created_at'] as String);

  final String id;
  final String type;
  final String text;
  final UserCard? actor;
  final String? photoId;
  final String? photoThumb;
  final Map<String, String> data;
  final bool read;
  final DateTime createdAt;

  /// Dokunulunca açılacak ekran (push verisiyle aynı mantık).
  String get route =>
      routeFor(data, photoId: photoId, username: actor?.username, type: type);
}

/// Uygulamada değil, web sitesinde (tarayıcıda) açılacak rotaların öneki: "web:/admin/reports".
const webRoutePrefix = 'web:';

String routeFor(Map<String, String> data, {String? photoId, String? username, String? type}) {
  final link = data['link'];
  if (link != null && link.startsWith('/')) return link; // yönetim duyurusu
  // Grup sohbetleri: davet → istekler ekranı (grup davetleri), yeni mesaj → o grup
  final group = data['group_id'];
  final kind = type ?? data['type'];
  // Yeni şikâyet (yalnız site yöneticilerine gider): web yönetim panelindeki şikâyet kuyruğu, tarayıcıda
  if (kind == 'report_new') return '$webRoutePrefix/admin/reports';
  if (kind == 'group_invite') return '/messages?tab=requests';
  if (group != null) return '/messages/groups/$group';
  final contest = data['contest_id'];
  final community = data['community_slug'];
  final photo = photoId ?? data['photo_id'];
  final user = username ?? data['username'];
  final conversation = data['conversation_id'];
  if (conversation != null) return '/messages/$conversation';
  // Revizyon 7: tema, eleştiri, etkinlik ve çekim planı bildirimleri
  final theme = data['theme_id'];
  if (theme != null) return '/themes/$theme';
  final event = data['event_id'];
  if (event != null) return '/events/$event';
  final plan = data['plan_id'];
  if (plan != null) return '/sky/plans/$plan';
  if (photo != null && data['critique_id'] != null) return '/p/$photo/critiques';
  if (contest != null) return '/contests/$contest';
  if (community != null) return '/c/$community';
  if (photo != null && data['comment_id'] != null) return '/p/$photo/comments';
  if (photo != null) return '/p/$photo';
  if (user != null) return '/u/$user';
  return '/notifications';
}

// =====================================================================  Faz 2

DateTime _dt(Object? v) => DateTime.parse(v as String).toLocal();

class CommunityCard {
  CommunityCard.fromJson(Map<String, dynamic> j)
    : id = j['id'] as String,
      slug = j['slug'] as String,
      name = j['name'] as String,
      city = _opt(j['city']),
      country = _opt(j['country']),
      logoUrl = _opt(j['logo_url']),
      memberCount = j['member_count'] as int? ?? 0,
      myRole = _opt(j['my_role']),
      joinApproval = j['join_approval'] as bool? ?? false,
      myRequest = j['my_request'] as bool? ?? false,
      pendingRequests = j['pending_requests'] as int?;

  /// Açıksa katılım yönetici onayıyla olur.
  final bool joinApproval;

  /// Görüntüleyenin bekleyen katılma isteği var.
  final bool myRequest;

  /// Yalnızca yöneticilere: bekleyen istek sayısı.
  final int? pendingRequests;

  final String id;
  final String slug;
  final String name;
  final String? city;
  final String? country;
  final String? logoUrl;
  final int memberCount;
  final String? myRole; // owner | admin | member
  bool get isAdmin => myRole == 'owner' || myRole == 'admin';
}

class Community extends CommunityCard {
  Community.fromJson(super.j)
    : description = _opt(j['description']),
      coverUrl = _opt(j['cover_url']),
      owner = UserCard.fromJson(j['owner'] as Map<String, dynamic>),
      admins = ((j['admins'] as List?) ?? const [])
          .map((e) => UserCard.fromJson(e as Map<String, dynamic>))
          .toList(),
      openContests = j['open_contests'] as int? ?? 0,
      super.fromJson();

  final String? description;
  final String? coverUrl;
  final UserCard owner;
  final List<UserCard> admins;
  final int openContests;
}

class Member {
  Member.fromJson(Map<String, dynamic> j)
    : user = UserCard.fromJson(j['user'] as Map<String, dynamic>),
      role = j['role'] as String;
  final UserCard user;
  final String role;
}

class ContestCard {
  ContestCard.fromJson(Map<String, dynamic> j)
    : id = j['id'] as String,
      title = j['title'] as String,
      status = j['status'] as String,
      judgingMode = j['judging_mode'] as String,
      submissionDeadline = _dt(j['submission_deadline']),
      votingEnd = _dt(j['voting_end']),
      resultsAt = _dt(j['results_at']),
      entryCount = j['entry_count'] as int? ?? 0,
      community = CommunityCard.fromJson(
        j['community'] as Map<String, dynamic>,
      );

  final String id;
  final String title;
  final String status; // draft | open | judging | closed | finished
  final String judgingMode; // jury | public
  final DateTime submissionDeadline;
  final DateTime votingEnd;
  final DateTime resultsAt;
  final int entryCount;
  final CommunityCard community;
}

class Entry {
  Entry.fromJson(Map<String, dynamic> j)
    : id = j['id'] as String,
      photoId = j['photo_id'] as String,
      title = _opt(j['title']),
      images = PhotoCard._images(j['images']),
      user = j['user'] == null
          ? null
          : UserCard.fromJson(j['user'] as Map<String, dynamic>),
      disqualified = j['disqualified'] as bool? ?? false,
      disqualifyReason = _opt(j['disqualify_reason']),
      number = _opt(j['number']),
      createdAt = j['created_at'] == null ? null : _dt(j['created_at']),
      rank = _opt(j['rank']),
      score = _d(j['score']),
      prize = _opt(j['prize']),
      myStars = _opt(j['my_stars']),
      myScore = _opt(j['my_score']),
      myNote = _opt(j['my_note']),
      exif = j['exif'] == null
          ? null
          : Exif.fromJson(j['exif'] as Map<String, dynamic>),
      mine = j['mine'] as bool? ?? false;

  final String id;
  final String photoId;
  final String? title;
  final Map<String, ImageVariant> images;
  final UserCard? user;
  final bool disqualified;

  /// Yalnızca yönetici listesinde: geçersiz sayma gerekçesi, kalıcı başvuru numarası (#N) ve katılım zamanı.
  final String? disqualifyReason;
  final int? number;
  final DateTime? createdAt;
  final int? rank;
  final double? score;
  final String? prize;
  final int? myStars;
  final int? myScore;

  /// Jürinin bu kareye düştüğü özel not (yalnızca kendisi görür).
  final String? myNote;

  /// Çekim bilgisi (konum içermez); jüri ve seçmen görünümünde gelir.
  final Exif? exif;
  final bool mine;

  ImageVariant? get feed => images['feed'] ?? images['full'] ?? images['thumb'];
  ImageVariant? get full => images['full'] ?? images['feed'];
  ImageVariant? get thumb => images['thumb'] ?? images['feed'];

  Entry._copy(Entry e, {int? myStars, int? myScore, Object? myNote = _keep})
    : id = e.id,
      photoId = e.photoId,
      title = e.title,
      images = e.images,
      user = e.user,
      disqualified = e.disqualified,
      disqualifyReason = e.disqualifyReason,
      number = e.number,
      createdAt = e.createdAt,
      rank = e.rank,
      score = e.score,
      prize = e.prize,
      myStars = myStars ?? e.myStars,
      myScore = myScore ?? e.myScore,
      myNote = identical(myNote, _keep) ? e.myNote : myNote as String?,
      exif = e.exif,
      mine = e.mine;

  static const _keep = Object();

  /// [myNote] verilmezse mevcut not korunur; `null` notu siler.
  Entry copyWith({int? myStars, int? myScore, Object? myNote = _keep}) =>
      Entry._copy(this, myStars: myStars, myScore: myScore, myNote: myNote);
}

/// `/contests/{id}/results` satırı (yönetici önizlemesi ve sonuçlar).
class ResultRow {
  ResultRow.fromJson(Map<String, dynamic> j)
    : rank = _opt(j['rank']),
      score = _d(j['score']),
      count = j['count'] as int? ?? 0,
      prize = _opt(j['prize']),
      entry = Entry.fromJson(j['entry'] as Map<String, dynamic>),
      scores = (j['scores'] as List?)?.map((v) => (v as num).toInt()).toList();

  final int? rank;
  final double? score;

  /// Jüride puan veren üye sayısı, halk oylamasında oy sayısı.
  final int count;
  final String? prize;
  final Entry entry;

  /// Jüri üyelerinin tek tek puanları (yalnızca yöneticiye gelir).
  final List<int>? scores;
}

class Contest extends ContestCard {
  Contest.fromJson(super.j)
    : description = j['description'] as String,
      rules = _opt(j['rules']),
      anonymous = j['anonymous'] as bool? ?? true,
      minVotes = j['min_votes'] as int? ?? 5,
      prizes = ((j['prizes'] as List?) ?? const [])
          .map(
            (p) =>
                (rank: (p as Map)['rank'] as int, title: p['title'] as String),
          )
          .toList(),
      myRole = _opt(j['my_role']),
      isJudge = j['is_judge'] as bool? ?? false,
      myEntry = j['my_entry'] == null
          ? null
          : Entry.fromJson(j['my_entry'] as Map<String, dynamic>),
      shareUrl = j['share_url'] as String,
      judgeCount = j['judge_count'] as int? ?? 0,
      voteCount = j['vote_count'] as int? ?? 0,
      super.fromJson();

  final String description;
  final String? rules;
  final bool anonymous;
  final int minVotes;
  final List<({int rank, String title})> prizes;
  final String? myRole;
  final bool isJudge;
  final Entry? myEntry;
  final String shareUrl;

  /// Yalnızca sonuçlanan yarışmada dolu: puan veren jüri ve verilen oy sayısı.
  final int judgeCount;
  final int voteCount;
}

/// Haberdeki fotoğraf: sunucuda işlenmiş WebP ve boyutları.
class NewsImage {
  NewsImage.fromJson(Map<String, dynamic> j)
    : key = j['key'] as String,
      url = j['url'] as String,
      width = j['width'] as int,
      height = j['height'] as int;
  final String key;
  final String url;
  final int width;
  final int height;
  double get ratio => height == 0 ? 1.5 : width / height;
  Map<String, dynamic> toJson() => {'key': key, 'url': url, 'width': width, 'height': height};
}

class CommunityPost {
  CommunityPost.fromJson(Map<String, dynamic> j)
    : id = j['id'] as String,
      kind = j['kind'] as String,
      title = _opt(j['title']),
      body = _opt(j['body']),
      createdAt = _dt(j['created_at']),
      author = UserCard.fromJson(j['author'] as Map<String, dynamic>),
      photo = j['photo'] == null
          ? null
          : PhotoCard.fromJson(j['photo'] as Map<String, dynamic>),
      contest = j['contest'] == null
          ? null
          : ContestCard.fromJson(j['contest'] as Map<String, dynamic>),
      images = ((j['images'] as List?) ?? const [])
          .map((e) => NewsImage.fromJson(e as Map<String, dynamic>))
          .toList();

  /// Haber fotoğrafları (kırpılmadan gösterilir).
  final List<NewsImage> images;

  final String id;
  final String kind; // photo | news | contest
  final String? title;
  final String? body;
  final DateTime createdAt;
  final UserCard author;
  final PhotoCard? photo;
  final ContestCard? contest;
}

// =====================================================================  Faz 3

class MapCluster {
  MapCluster.fromJson(Map<String, dynamic> j)
    : lat = _d(j['lat'])!,
      lng = _d(j['lng'])!,
      count = j['count'] as int,
      thumbUrl = _opt(j['thumb_url']);
  final double lat;
  final double lng;
  final int count;
  final String? thumbUrl;
}

class MapPhotographer {
  MapPhotographer.fromJson(Map<String, dynamic> j)
    : user = UserCard.fromJson(j['user'] as Map<String, dynamic>),
      lat = _d(j['lat'])!,
      lng = _d(j['lng'])!,
      city = _opt(j['city']),
      specialties = ((j['specialties'] as List?) ?? const []).cast<String>();
  final UserCard user;
  final double lat;
  final double lng;
  final String? city;
  final List<String> specialties;
}

class MapPhotoPoint {
  MapPhotoPoint.fromJson(Map<String, dynamic> j)
    : photoId = j['photo_id'] as String,
      lat = _d(j['lat'])!,
      lng = _d(j['lng'])!,
      title = _opt(j['title']),
      thumbUrl = _opt(j['thumb_url']),
      user = UserCard.fromJson(j['user'] as Map<String, dynamic>);
  final String photoId;
  final double lat;
  final double lng;
  final String? title;
  final String? thumbUrl;
  final UserCard user;
}

class MessageQuote {
  MessageQuote({required this.id, required this.senderId, this.kind = 'text', this.preview});
  MessageQuote.fromJson(Map<String, dynamic> j)
    : id = j['id'] as String,
      senderId = j['sender_id'] as String,
      kind = j['kind'] as String? ?? 'text',
      preview = _opt(j['preview']);
  final String id;
  final String senderId;
  final String kind; // text | photo | image | gif | location | deleted (alıntılanan mesaj herkesten silindi)
  final String? preview;
  bool get deleted => kind == 'deleted';
}

class GifItem {
  GifItem.fromJson(Map<String, dynamic> j)
    : id = j['id'] as String,
      kind = j['kind'] as String? ?? 'gif',
      url = j['url'] as String,
      width = j['width'] as int,
      height = j['height'] as int;
  final String id;
  final String kind; // gif | sticker
  final String url;
  final int width;
  final int height;
  double get ratio => height == 0 ? 1 : width / height;
}

class Reaction {
  const Reaction(this.userId, this.emoji);
  Reaction.fromJson(Map<String, dynamic> j)
    : userId = j['user_id'] as String,
      emoji = j['emoji'] as String;
  final String userId;
  final String emoji;
}

/// Grup sistem mesajı: created | joined | left | removed | renamed | photo_changed | photo_removed | promoted | demoted.
class SystemEvent {
  SystemEvent.fromJson(Map<String, dynamic> j)
    : code = j['code'] as String,
      actor = j['actor'] == null ? null : UserCard.fromJson(j['actor'] as Map<String, dynamic>),
      target = j['target'] == null ? null : UserCard.fromJson(j['target'] as Map<String, dynamic>),
      name = _opt(j['name']),
      messageId = _opt(j['message_id']),
      call = j['call'] == null ? null : CallSummary.fromJson(j['call'] as Map<String, dynamic>);
  final String code;

  /// pinned / unpinned: sabitlenen (sabitlemesi kaldırılan) mesaj.
  final String? messageId;

  /// code == 'call': birebir sohbetteki arama kaydı (actor = arayan).
  final CallSummary? call;

  /// İşlemi yapan (otomatik yönetici devrinde null).
  final UserCard? actor;
  final UserCard? target;
  final String? name;
}

/// Sohbetteki arama kaydı: `system.call`.
class CallSummary {
  CallSummary.fromJson(Map<String, dynamic> j)
    : kind = j['kind'] as String? ?? 'audio',
      status = j['status'] as String? ?? 'completed',
      durationSec = j['duration_sec'] as int?;
  final String kind; // video | audio
  final String status; // completed | missed | declined | cancelled
  final int? durationSec;
  bool get video => kind == 'video';
}

/// `CallOut`: birebir görüntülü/sesli arama (LiveKit odası = arama kimliği).
class CallInfo {
  CallInfo.fromJson(Map<String, dynamic> j)
    : id = j['id'] as String,
      conversationId = j['conversation_id'] as String,
      kind = j['kind'] as String? ?? 'audio',
      status = j['status'] as String,
      caller = UserCard.fromJson(j['caller'] as Map<String, dynamic>),
      callee = UserCard.fromJson(j['callee'] as Map<String, dynamic>),
      createdAt = _dt(j['created_at']),
      answeredAt = j['answered_at'] == null ? null : _dt(j['answered_at']),
      endedAt = j['ended_at'] == null ? null : _dt(j['ended_at']),
      durationSec = j['duration_sec'] as int?,
      url = _opt(j['url']),
      token = _opt(j['token']);
  final String id;
  final String conversationId;
  final String kind; // video | audio
  final String status; // ringing | ongoing | ended | declined | missed | cancelled
  final UserCard caller;
  final UserCard callee;
  final DateTime createdAt;
  final DateTime? answeredAt;
  final DateTime? endedAt;
  final int? durationSec;

  /// LiveKit sunucusu ve bu katılımcının jetonu (yalnız POST /calls, accept ve GET yanıtlarında).
  final String? url;
  final String? token;

  bool get video => kind == 'video';
  bool get finished => status != 'ringing' && status != 'ongoing';
  UserCard other(String meId) => caller.id == meId ? callee : caller;
}

class ChatMessage {
  ChatMessage.fromJson(Map<String, dynamic> j)
    : id = j['id'] as String,
      conversationId = _opt(j['conversation_id']),
      groupId = _opt(j['group_id']),
      kind = j['kind'] as String? ?? 'text',
      sender = j['sender'] == null ? null : UserCard.fromJson(j['sender'] as Map<String, dynamic>),
      system = j['system'] == null ? null : SystemEvent.fromJson(j['system'] as Map<String, dynamic>),
      senderId = j['sender_id'] as String,
      body = _opt(j['body']),
      photo = j['photo'] == null
          ? null
          : PhotoCard.fromJson(j['photo'] as Map<String, dynamic>),
      location = j['location'] == null
          ? null
          : GeoPoint.fromJson(j['location'] as Map<String, dynamic>),
      replyTo = j['reply_to'] == null
          ? null
          : MessageQuote.fromJson(j['reply_to'] as Map<String, dynamic>),
      image = j['image'] == null
          ? null
          : ImageVariant.fromJson(j['image'] as Map<String, dynamic>),
      gif = j['gif'] == null
          ? null
          : GifItem.fromJson(j['gif'] as Map<String, dynamic>),
      reactions = ((j['reactions'] as List?) ?? const [])
          .map((e) => Reaction.fromJson(e as Map<String, dynamic>))
          .toList(),
      createdAt = _dt(j['created_at']),
      editedAt = j['edited_at'] == null ? null : _dt(j['edited_at']),
      sendState = null,
      payload = null,
      localImage = null;

  /// Gönder'e basınca hemen sohbete düşen yerel mesaj; sunucu yanıtı gelince gerçeğiyle değişir.
  ChatMessage.pending({
    required this.id,
    this.conversationId,
    this.groupId,
    this.sender,
    required this.senderId,
    required Map<String, dynamic> this.payload,
    this.body,
    this.gif,
    this.replyTo,
    this.localImage,
  }) : kind = gif != null
           ? 'gif'
           : localImage != null
           ? 'image'
           : 'text',
       system = null,
       photo = null,
       location = null,
       image = null,
       reactions = const [],
       createdAt = DateTime.now(),
       editedAt = null,
       sendState = 'sending';

  ChatMessage._copy(
    ChatMessage m,
    this.reactions, {
    String? state,
    bool keepState = true,
    MessageQuote? replyTo,
    bool editBody = false,
    String? body,
    DateTime? editedAt,
    Map<String, dynamic>? payload,
    LocalImage? localImage,
  }) : sendState = keepState ? m.sendState : state,
      payload = payload ?? m.payload,
      localImage = localImage ?? m.localImage,
      id = m.id,
      conversationId = m.conversationId,
      groupId = m.groupId,
      kind = m.kind,
      sender = m.sender,
      system = m.system,
      senderId = m.senderId,
      body = editBody ? body : m.body,
      photo = m.photo,
      location = m.location,
      replyTo = replyTo ?? m.replyTo,
      image = m.image,
      gif = m.gif,
      createdAt = m.createdAt,
      editedAt = editedAt ?? m.editedAt;

  ChatMessage withReactions(List<Reaction> r) => ChatMessage._copy(this, r);
  ChatMessage withReplyTo(MessageQuote q) => ChatMessage._copy(this, reactions, replyTo: q);
  ChatMessage withSendState(String? state) => ChatMessage._copy(this, reactions, state: state, keepState: false);

  /// Yerel mesajın gövdesi değişti (ör. görsel yüklendi: `image_key` eklendi).
  ChatMessage withPayload(Map<String, dynamic> payload) => ChatMessage._copy(this, reactions, payload: payload);

  /// Yerel görselin yükleme ilerlemesi.
  ChatMessage withLocalImage(LocalImage image) => ChatMessage._copy(this, reactions, localImage: image);

  /// Düzenlemenin iyimser kopyası (sunucu yanıtı gelince gerçeğiyle değişir).
  ChatMessage withEditedBody(String? body) =>
      ChatMessage._copy(this, reactions, editBody: true, body: body, editedAt: DateTime.now());

  /// Düzenleme süresi (sunucu: gönderimden sonra 15 dakika).
  static const editWindow = Duration(minutes: 15);

  /// Mesaj düzenlenebilir mi: kendi, sistem dışı, silinmemiş, gönderilmiş metinli mesaj, süre dolmamış.
  bool canEdit(String? meId, {DateTime? now}) =>
      meId != null &&
      senderId == meId &&
      !isSystem &&
      !removed &&
      !isLocal &&
      body != null &&
      (now ?? DateTime.now()).difference(createdAt) < editWindow;

  /// Metin dışında içeriği var mı (varsa açıklaması boşaltılabilir).
  bool get hasAttachment => photo != null || image != null || gif != null || location != null || localImage != null;

  /// null: gönderildi · 'sending': gidiyor · 'failed': gidemedi (yeniden denenebilir)
  final String? sendState;

  /// Yerel mesajın yeniden denemede kullanılacak gövdesi.
  final Map<String, dynamic>? payload;
  bool get isLocal => sendState != null;

  /// Henüz gönderilmemiş (yüklenen) görsel: telefondaki baytlar, boyutlar ve yükleme ilerlemesi.
  final LocalImage? localImage;

  /// Sunucudan gelen [m], gönderilmekte olan bu yerel mesajın kendisi mi? (WebSocket yankısı HTTP yanıtından
  /// önce düşerse ya da yeniden bağlanınca eşitlenen sayfada gelirse.) Yalnız isteği yola çıkmış yerel mesajlar
  /// eşleşir; görsel henüz yükleniyorsa (`image_key` yok) eşleşmez.
  bool isEchoedBy(ChatMessage m) {
    if (sendState != 'sending' || senderId != m.senderId || m.isSystem || m.isLocal) return false;
    final p = payload ?? const <String, dynamic>{};
    if (p['reply_to_id'] != m.replyTo?.id) return false;
    if (localImage != null || p.containsKey('image_key')) {
      return p.containsKey('image_key') && m.image != null && m.body == null;
    }
    if (m.image != null || m.photo != null || m.location != null) return false;
    return body == m.body && gif?.id == m.gif?.id;
  }

  final String id;

  /// Birebir sohbet mesajında dolu.
  final String? conversationId;

  /// Grup mesajında dolu.
  final String? groupId;
  final String kind; // text | photo | image | gif | location | system

  /// Yalnız grup mesajlarında: gönderen.
  final UserCard? sender;

  /// Grup sistem mesajı ("Ayşe gruba katıldı").
  final SystemEvent? system;
  bool get isSystem => kind == 'system' || system != null;

  /// Mesaj önbelleğinin anahtarı: birebirde sohbet kimliği, grupta `g:<grup>`.
  String get threadKey => groupId != null ? 'g:$groupId' : conversationId!;
  final String senderId;
  final String? body;
  final PhotoCard? photo;
  final GeoPoint? location;
  final MessageQuote? replyTo;
  final ImageVariant? image;
  final GifItem? gif;
  final List<Reaction> reactions;
  final DateTime createdAt;

  /// Düzenlendiyse zamanı; null: hiç düzenlenmedi.
  final DateTime? editedAt;
  bool get edited => editedAt != null;

  /// Moderasyonla içeriği kaldırılmış mesaj.
  bool get removed =>
      !isSystem &&
      body == null &&
      photo == null &&
      location == null &&
      image == null &&
      gif == null &&
      localImage == null;
}

/// Gönderilmeyi bekleyen görsel. [progress]: 0–1 yükleme ilerlemesi; null: yükleme bitti (mesaj gönderiliyor).
class LocalImage {
  const LocalImage({required this.bytes, required this.width, required this.height, this.mime = 'image/jpeg', this.progress = 0});
  final Uint8List bytes;
  final int width;
  final int height;
  final String mime;
  final double? progress;
  double get ratio => width <= 0 || height <= 0 ? 1 : width / height;
  LocalImage withProgress(double? p) => LocalImage(bytes: bytes, width: width, height: height, mime: mime, progress: p);
}

/// Sohbetin sabitlenmiş mesajı (`PinnedOut`).
class PinnedMessage {
  PinnedMessage.fromJson(Map<String, dynamic> j)
    : message = ChatMessage.fromJson(j['message'] as Map<String, dynamic>),
      pinnedBy = j['pinned_by'] == null ? null : UserCard.fromJson(j['pinned_by'] as Map<String, dynamic>),
      pinnedAt = j['pinned_at'] == null ? DateTime.now() : _dt(j['pinned_at']);
  PinnedMessage._(this.message, this.pinnedBy, this.pinnedAt);

  static PinnedMessage? maybe(Object? j) => j is Map<String, dynamic> ? PinnedMessage.fromJson(j) : null;

  final ChatMessage message;
  final UserCard? pinnedBy;
  final DateTime pinnedAt;

  /// Sabitlenen mesaj düzenlendi.
  PinnedMessage withMessage(ChatMessage m) => PinnedMessage._(m, pinnedBy, pinnedAt);
}

class PhotoComment {
  PhotoComment.fromJson(Map<String, dynamic> j)
    : id = j['id'] as String,
      photoId = j['photo_id'] as String,
      user = UserCard.fromJson(j['user'] as Map<String, dynamic>),
      body = j['body'] as String,
      createdAt = _dt(j['created_at']),
      parentId = _opt(j['parent_id']),
      quoteUser = j['quote'] == null
          ? null
          : UserCard.fromJson((j['quote'] as Map)['user'] as Map<String, dynamic>),
      quoteBody = j['quote'] == null ? null : _opt((j['quote'] as Map)['body']),
      hasQuote = j['quote'] != null,
      replyCount = j['reply_count'] as int? ?? 0,
      byPhotoOwner = j['by_photo_owner'] as bool? ?? false,
      canDelete = j['can_delete'] as bool? ?? false;

  PhotoComment._copy(PhotoComment c, this.replyCount)
    : id = c.id,
      photoId = c.photoId,
      user = c.user,
      body = c.body,
      createdAt = c.createdAt,
      parentId = c.parentId,
      hasQuote = c.hasQuote,
      quoteUser = c.quoteUser,
      quoteBody = c.quoteBody,
      byPhotoOwner = c.byPhotoOwner,
      canDelete = c.canDelete;

  PhotoComment withReplyCount(int n) => PhotoComment._copy(this, n < 0 ? 0 : n);

  final String id;
  final String photoId;
  final UserCard user;
  final String body;
  final DateTime createdAt;
  final String? parentId;
  final bool hasQuote;
  final UserCard? quoteUser;
  final String? quoteBody; // null + hasQuote: alıntılanan yorum silindi
  final int replyCount;
  final bool byPhotoOwner;
  final bool canDelete;
}

class Conversation {
  Conversation.fromJson(Map<String, dynamic> j)
    : id = j['id'] as String,
      other = UserCard.fromJson(j['other'] as Map<String, dynamic>),
      status = j['status'] as String,
      isRequestToMe = j['is_request_to_me'] as bool? ?? false,
      lastMessage = j['last_message'] == null
          ? null
          : ChatMessage.fromJson(j['last_message'] as Map<String, dynamic>),
      unread = j['unread'] as int? ?? 0,
      lastMessageAt = _dt(j['last_message_at']),
      otherLastReadAt = j['other_last_read_at'] == null
          ? null
          : _dt(j['other_last_read_at']),
      pinned = PinnedMessage.maybe(j['pinned']);
  final String id;
  final UserCard other;
  final String status; // request | accepted | declined
  final bool isRequestToMe;
  final ChatMessage? lastMessage;
  final int unread;
  final DateTime lastMessageAt;
  final DateTime? otherLastReadAt;

  /// Sabitlenmiş mesaj (yoksa null).
  final PinnedMessage? pinned;
}

// ---------------------------------------------------------------- Grup sohbetleri

/// `GroupOut`: grup listesi, davetler ve grup ayrıntısı.
class ChatGroup {
  ChatGroup.fromJson(Map<String, dynamic> j)
    : id = j['id'] as String,
      name = j['name'] as String,
      photo = j['photo'] == null ? null : ImageVariant.fromJson(j['photo'] as Map<String, dynamic>),
      createdBy = _opt(j['created_by']),
      lastMessageAt = _dt(j['last_message_at']),
      myRole = j['my_role'] as String? ?? 'member',
      myStatus = j['my_status'] as String? ?? 'active',
      muted = j['muted'] as bool? ?? false,
      invitedBy = j['invited_by'] == null ? null : UserCard.fromJson(j['invited_by'] as Map<String, dynamic>),
      memberCount = j['member_count'] as int? ?? 0,
      invitedCount = j['invited_count'] as int? ?? 0,
      membersPreview = ((j['members_preview'] as List?) ?? const [])
          .map((e) => UserCard.fromJson(e as Map<String, dynamic>))
          .toList(),
      lastMessage = j['last_message'] == null
          ? null
          : ChatMessage.fromJson(j['last_message'] as Map<String, dynamic>),
      unread = j['unread'] as int? ?? 0,
      pinned = PinnedMessage.maybe(j['pinned']),
      skipped = ((j['skipped'] as List?) ?? const [])
          .map((e) => InviteSkip.fromJson(e as Map<String, dynamic>))
          .toList();

  final String id;
  final String name;
  final ImageVariant? photo;
  final String? createdBy;
  final DateTime lastMessageAt;
  final String myRole; // admin | member
  final String myStatus; // active | invited
  final bool muted;
  final UserCard? invitedBy;
  final int memberCount;
  final int invitedCount;
  final List<UserCard> membersPreview;
  final ChatMessage? lastMessage;
  final int unread;

  /// Sabitlenmiş mesaj (yalnız yöneticiler sabitler; davetliye gösterilmez).
  final PinnedMessage? pinned;

  /// Yalnız oluşturma yanıtında: davet edilemeyenler.
  final List<InviteSkip> skipped;
  bool get isAdmin => myRole == 'admin';
}

/// Davet edilemeyen kişi: not_found | cannot_message | already_member | already_invited.
class InviteSkip {
  InviteSkip.fromJson(Map<String, dynamic> j)
    : username = j['username'] as String,
      code = j['code'] as String;
  final String username;
  final String code;
}

class GroupMember {
  GroupMember.fromJson(Map<String, dynamic> j)
    : user = UserCard.fromJson(j['user'] as Map<String, dynamic>),
      role = j['role'] as String? ?? 'member',
      status = j['status'] as String? ?? 'active',
      invitedBy = _opt(j['invited_by']),
      createdAt = _dt(j['created_at']),
      joinedAt = j['joined_at'] == null ? null : _dt(j['joined_at']),
      lastReadAt = j['last_read_at'] == null ? null : _dt(j['last_read_at']);
  final UserCard user;
  final String role; // admin | member
  final String status; // active | invited
  final String? invitedBy;
  final DateTime createdAt;
  final DateTime? joinedAt;
  final DateTime? lastReadAt;
  bool get isAdmin => role == 'admin';
  bool get invited => status == 'invited';
}

// =====================================================================  Revizyon 7

/// Haftalık temaya katılım (fotoğraf + sıralama).
class ThemeEntry {
  ThemeEntry.fromJson(Map<String, dynamic> j)
    : id = j['id'] as String,
      themeId = j['theme_id'] as String,
      createdAt = _dt(j['created_at']),
      rank = _opt(j['rank']),
      photo = PhotoCard.fromJson(j['photo'] as Map<String, dynamic>);
  final String id;
  final String themeId;
  final DateTime createdAt;
  final int? rank;
  final PhotoCard photo;
}

class WeeklyTheme {
  WeeklyTheme.fromJson(Map<String, dynamic> j)
    : id = j['id'] as String,
      number = j['number'] as int,
      title = j['title'] as String,
      description = _opt(j['description']),
      startsAt = _dt(j['starts_at']),
      endsAt = _dt(j['ends_at']),
      status = j['status'] as String,
      entryCount = j['entry_count'] as int? ?? 0,
      myEntry = j['my_entry'] == null ? null : ThemeEntry.fromJson(j['my_entry'] as Map<String, dynamic>),
      winner = j['winner'] == null ? null : ThemeEntry.fromJson(j['winner'] as Map<String, dynamic>);
  final String id;
  final int number;
  final String title;
  final String? description;
  final DateTime startsAt;
  final DateTime endsAt;

  /// scheduled | active | ended (sonuç işleniyor) | finished
  final String status;
  final int entryCount;
  final ThemeEntry? myEntry;
  final ThemeEntry? winner;
  bool get active => status == 'active';
}

class ThemeWin {
  ThemeWin.fromJson(Map<String, dynamic> j)
    : themeId = j['theme_id'] as String,
      number = j['number'] as int,
      title = j['title'] as String,
      wonAt = j['won_at'] == null ? null : _dt(j['won_at']),
      likeCount = j['like_count'] as int? ?? 0,
      photo = PhotoCard.fromJson(j['photo'] as Map<String, dynamic>);
  final String themeId;
  final int number;
  final String title;
  final DateTime? wonAt;
  final int likeCount;
  final PhotoCard photo;
}

/// Bir eleştiri: dört ölçüt (1–5), iyi yanlar ve geliştirme önerisi.
class Critique {
  Critique.fromJson(Map<String, dynamic> j)
    : id = j['id'] as String,
      photoId = j['photo_id'] as String,
      user = UserCard.fromJson(j['user'] as Map<String, dynamic>),
      authorSpecialties = ((j['author_specialties'] as List?) ?? const []).cast<String>(),
      composition = j['composition'] as int,
      light = j['light'] as int,
      focus = j['focus'] as int,
      editing = j['editing'] as int,
      average = _d(j['average']) ?? 0,
      good = _opt(j['good']),
      improve = _opt(j['improve']),
      helpfulCount = j['helpful_count'] as int? ?? 0,
      helpfulByMe = j['helpful_by_me'] as bool? ?? false,
      mine = j['mine'] as bool? ?? false,
      canDelete = j['can_delete'] as bool? ?? false,
      createdAt = _dt(j['created_at']);

  Critique._helpful(Critique c, this.helpfulByMe, this.helpfulCount)
    : id = c.id,
      photoId = c.photoId,
      user = c.user,
      authorSpecialties = c.authorSpecialties,
      composition = c.composition,
      light = c.light,
      focus = c.focus,
      editing = c.editing,
      average = c.average,
      good = c.good,
      improve = c.improve,
      mine = c.mine,
      canDelete = c.canDelete,
      createdAt = c.createdAt;

  Critique withHelpful(bool on) => Critique._helpful(this, on, helpfulCount + (on ? 1 : -1));

  final String id;
  final String photoId;
  final UserCard user;
  final List<String> authorSpecialties;
  final int composition, light, focus, editing;
  final double average;
  final String? good;
  final String? improve;
  final int helpfulCount;
  final bool helpfulByMe;
  final bool mine;
  final bool canDelete;
  final DateTime createdAt;

  /// Ölçüt anahtarı → puan (l10n: `critique.c_*`).
  Map<String, int> get scores => {'composition': composition, 'light': light, 'focus': focus, 'editing': editing};
}

class CritiqueList {
  CritiqueList.fromJson(Map<String, dynamic> j)
    : count = j['count'] as int? ?? 0,
      averages = ((j['averages'] as Map?) ?? const {}).map((k, v) => MapEntry('$k', _d(v))),
      items = ((j['items'] as List?) ?? const []).map((e) => Critique.fromJson(e as Map<String, dynamic>)).toList(),
      myCritique = j['my_critique'] == null ? null : Critique.fromJson(j['my_critique'] as Map<String, dynamic>),
      canCritique = j['can_critique'] as bool? ?? false,
      critiqueRequested = j['critique_requested'] as bool? ?? false,
      critiqueQuestion = _opt(j['critique_question']);

  CritiqueList._items(CritiqueList l, this.items)
    : count = l.count,
      averages = l.averages,
      myCritique = l.myCritique,
      canCritique = l.canCritique,
      critiqueRequested = l.critiqueRequested,
      critiqueQuestion = l.critiqueQuestion;

  CritiqueList withItems(List<Critique> items) => CritiqueList._items(this, items);

  final int count;

  /// composition, light, focus, editing, overall (eleştiri yoksa null)
  final Map<String, double?> averages;
  final List<Critique> items;
  final Critique? myCritique;
  final bool canCritique;
  final bool critiqueRequested;
  final String? critiqueQuestion;
}

/// Koleksiyon kartı: kapak için en fazla üç karenin görselleri.
class CollectionCard {
  CollectionCard.fromJson(Map<String, dynamic> j)
    : id = j['id'] as String,
      title = j['title'] as String,
      description = _opt(j['description']),
      photoCount = j['photo_count'] as int? ?? 0,
      covers = ((j['covers'] as List?) ?? const []).map(PhotoCard._images).toList(),
      position = j['position'] as int? ?? 0,
      updatedAt = _dt(j['updated_at']),
      containsPhoto = _opt(j['contains_photo']);
  final String id;
  final String title;
  final String? description;
  final int photoCount;
  final List<Map<String, ImageVariant>> covers;
  final int position;
  final DateTime updatedAt;
  final bool? containsPhoto;
}

class PhotoCollection extends CollectionCard {
  PhotoCollection.fromJson(super.j)
    : owner = UserCard.fromJson(j['owner'] as Map<String, dynamic>),
      isMine = j['is_mine'] as bool? ?? false,
      photos = ((j['photos'] as List?) ?? const []).map((e) => PhotoCard.fromJson(e as Map<String, dynamic>)).toList(),
      super.fromJson();
  final UserCard owner;
  final bool isMine;
  final List<PhotoCard> photos;
}

/// Topluluk etkinliği (foto yürüyüşü).
class EventCard {
  EventCard.fromJson(Map<String, dynamic> j)
    : id = j['id'] as String,
      community = CommunityCard.fromJson(j['community'] as Map<String, dynamic>),
      title = j['title'] as String,
      startsAt = _dt(j['starts_at']),
      endsAt = j['ends_at'] == null ? null : _dt(j['ends_at']),
      locationName = j['location_name'] as String,
      latitude = _d(j['latitude']),
      longitude = _d(j['longitude']),
      capacity = _opt(j['capacity']),
      attendeeCount = j['attendee_count'] as int? ?? 0,
      attending = j['attending'] as bool? ?? false,
      status = j['status'] as String,
      cancelledAt = j['cancelled_at'] == null ? null : _dt(j['cancelled_at']);
  final String id;
  final CommunityCard community;
  final String title;
  final DateTime startsAt;
  final DateTime? endsAt;
  final String locationName;
  final double? latitude;
  final double? longitude;
  final int? capacity;
  final int attendeeCount;
  final bool attending;

  /// upcoming | ongoing | past | cancelled
  final String status;
  final DateTime? cancelledAt;
  bool get hasPoint => latitude != null && longitude != null;
  bool get open => status == 'upcoming' || status == 'ongoing';
  bool get full => capacity != null && attendeeCount >= capacity!;
}

class CommunityEvent extends EventCard {
  CommunityEvent.fromJson(super.j)
    : description = _opt(j['description']),
      bring = _opt(j['bring']),
      createdBy = j['created_by'] == null ? null : UserCard.fromJson(j['created_by'] as Map<String, dynamic>),
      attendeesPreview = ((j['attendees_preview'] as List?) ?? const [])
          .map((e) => UserCard.fromJson(e as Map<String, dynamic>))
          .toList(),
      myRole = _opt(j['my_role']),
      canManage = j['can_manage'] as bool? ?? false,
      super.fromJson();
  final String? description;
  final String? bring;
  final UserCard? createdBy;
  final List<UserCard> attendeesPreview;
  final String? myRole;
  final bool canManage;
}

/// Çekim planı (hatırlatma ve hava uyarısı sunucuda).
class ShootPlan {
  ShootPlan.fromJson(Map<String, dynamic> j)
    : id = j['id'] as String,
      kind = j['kind'] as String,
      title = _opt(j['title']),
      latitude = _d(j['latitude'])!,
      longitude = _d(j['longitude'])!,
      placeName = _opt(j['place_name']),
      targetAt = _dt(j['target_at']),
      remind = j['remind'] as bool? ?? true,
      weatherAlert = j['weather_alert'] as bool? ?? false,
      notes = _opt(j['notes']),
      lastCloudCover = _opt(j['last_cloud_cover']),
      weatherCheckedAt = j['weather_checked_at'] == null ? null : _dt(j['weather_checked_at']),
      status = j['status'] as String? ?? 'upcoming',
      shared = j['shared'] as bool? ?? false,
      joinCount = j['join_count'] as int? ?? 0,
      joiners = _users(j['joiners']);
  final String id;

  /// Takip edenlerime açık; katılabilirler.
  final bool shared;
  final int joinCount;

  /// İlk katılanlar (en çok 8).
  final List<UserCard> joiners;

  /// milkyway | golden | blue | moonrise | meteor | other
  final String kind;
  final String? title;
  final double latitude;
  final double longitude;
  final String? placeName;
  final DateTime targetAt;
  final bool remind;
  final bool weatherAlert;
  final String? notes;
  final int? lastCloudCover;
  final DateTime? weatherCheckedAt;
  final String status;
}

List<UserCard> _users(Object? v) =>
    ((v as List?) ?? const []).map((e) => UserCard.fromJson(e as Map<String, dynamic>)).toList();

/// Takip ettiğim birinin paylaştığı çekim planı (salt okunur; katıl / ayrıl).
class SharedPlan {
  SharedPlan.fromJson(Map<String, dynamic> j)
    : id = j['id'] as String,
      kind = j['kind'] as String? ?? 'other',
      title = _opt(j['title']),
      latitude = _d(j['latitude'])!,
      longitude = _d(j['longitude'])!,
      placeName = _opt(j['place_name']),
      targetAt = _dt(j['target_at']),
      notes = _opt(j['notes']),
      owner = UserCard.fromJson(j['owner'] as Map<String, dynamic>),
      joinCount = j['join_count'] as int? ?? 0,
      joined = j['joined'] as bool? ?? false,
      joiners = _users(j['joiners']),
      status = j['status'] as String? ?? 'upcoming';
  final String id;
  final String kind;
  final String? title;
  final double latitude;
  final double longitude;
  final String? placeName;
  final DateTime targetAt;
  final String? notes;
  final UserCard owner;
  final int joinCount;
  final bool joined;
  final List<UserCard> joiners;

  /// upcoming | past
  final String status;
}

/// Ekipman keşfi istatistikleri.
class GearStats {
  GearStats.fromJson(Map<String, dynamic> j)
    : camera = _opt(j['camera']),
      lens = _opt(j['lens']),
      photoCount = j['photo_count'] as int? ?? 0,
      photographerCount = j['photographer_count'] as int? ?? 0,
      topPhotographers = ((j['top_photographers'] as List?) ?? const [])
          .map((e) => UserCard.fromJson(e as Map<String, dynamic>))
          .toList(),
      shutter = _opt((j['common_settings'] as Map?)?['median_shutter_display']),
      aperture = _d((j['common_settings'] as Map?)?['median_aperture']),
      iso = _opt((j['common_settings'] as Map?)?['median_iso']),
      focal = _d((j['common_settings'] as Map?)?['median_focal_length_mm']),
      sampleSize = (j['common_settings'] as Map?)?['sample_size'] as int? ?? 0,
      topTags = ((j['top_tags'] as List?) ?? const [])
          .map((e) => (tag: (e as Map)['tag'] as String, count: e['count'] as int? ?? 0))
          .toList();
  final String? camera;
  final String? lens;
  final int photoCount;
  final int photographerCount;
  final List<UserCard> topPhotographers;
  final String? shutter;
  final double? aperture;
  final int? iso;
  final double? focal;
  final int sampleSize;

  /// Bu ekipmanla çekilen karelerde en sık geçen etiketler.
  final List<({String tag, int count})> topTags;
}
