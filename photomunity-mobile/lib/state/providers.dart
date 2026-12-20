import 'dart:ui';

import 'package:flutter/widgets.dart' show AppLifecycleListener;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/api_client.dart';
import '../core/models.dart';
import '../core/push.dart';
import '../core/monetization.dart';
import '../core/realtime.dart';
import '../core/token_store.dart';
import '../core/weather.dart';
import 'call_controller.dart';

final tokenStoreProvider = Provider((ref) => TokenStore());

/// Uygulama dili; kullanıcının profil ayarından ya da cihaz dilinden gelir.
final localeProvider = Provider<Locale>((ref) {
  final code =
      ref.watch(authProvider).asData?.value?.locale ??
      PlatformDispatcher.instance.locale.languageCode;
  return Locale(code == 'en' ? 'en' : 'tr');
});

final apiProvider = Provider<ApiClient>((ref) {
  return ApiClient(
    tokens: ref.watch(tokenStoreProvider),
    localeCode: () => ref.read(localeProvider).languageCode,
    onSessionExpired: () => ref.read(authProvider.notifier).sessionExpired(),
  );
});

// ---------------------------------------------------------------- Push

/// Bildirime dokunulunca açılacak rota; router bunu dinleyip gider.
final pendingRouteProvider = NotifierProvider<PendingRoute, String?>(
  PendingRoute.new,
);

class PendingRoute extends Notifier<String?> {
  @override
  String? build() => null;

  void open(String route) => state = route;
  void clear() => state = null;
}

final pushProvider = Provider<PushService>((ref) {
  final push = PushService(
    api: ref.watch(apiProvider),
    onOpen: (data) =>
        ref.read(pendingRouteProvider.notifier).open(routeFor(data)),
    onForeground: () => ref.invalidate(unreadCountProvider),
    inCall: (id) => ref.read(callProvider.notifier).inCall(id),
  );
  ref.onDispose(push.dispose);
  return push;
});

// ---------------------------------------------------------------- Oturum

final authProvider = AsyncNotifierProvider<AuthController, Me?>(
  AuthController.new,
);

class AuthController extends AsyncNotifier<Me?> {
  ApiClient get _api => ref.read(apiProvider);

  /// Yeni hesap cihaz diliyle açılır (localeProvider bu provider'ı izlediği için oradan okunmaz).
  String get _deviceLocale =>
      PlatformDispatcher.instance.locale.languageCode == 'en' ? 'en' : 'tr';

  /// Yeni açılan hesap ilk girişte ayarlara (profil + ekipman) yönlendirilir; yönlendirici okur.
  bool welcomePending = false;
  TokenStore get _tokens => ref.read(tokenStoreProvider);

  @override
  Future<Me?> build() async {
    if (await _tokens.read() == null) return null;
    try {
      return Me.fromJson(await _api.get<Map<String, dynamic>>('/me'));
    } on ApiException catch (e) {
      if (e.status == 401) {
        await _tokens.clear();
        return null;
      }
      rethrow;
    }
  }

  Future<bool> _signIn(String path, Map<String, dynamic> body) async {
    final res = await _api.postPublic(path, body);
    await _tokens.save(Tokens.fromJson(res['tokens'] as Map<String, dynamic>));
    final isNew = res['is_new_user'] as bool? ?? false;
    welcomePending = isNew;
    state = AsyncData(await build());
    return isNew;
  }

  Future<bool> login(String email, String password) =>
      _signIn('/auth/login', {'email': email, 'password': password});

  Future<bool> register(Map<String, dynamic> body) async {
    final res = await _api.postPublic('/auth/register', {
      ...body,
      'locale': _deviceLocale,
    });
    await _tokens.save(Tokens.fromJson(res['tokens'] as Map<String, dynamic>));
    welcomePending = true;
    state = AsyncData(await build());
    return true;
  }

  Future<bool> oauth(String provider, String idToken, {String? displayName, String? authorizationCode}) =>
      _signIn('/auth/oauth/$provider', {
        'id_token': idToken,
        'display_name': ?displayName,
        'authorization_code': ?authorizationCode,
        'locale': _deviceLocale,
      });

  Future<void> refreshMe() async {
    state = AsyncData(Me.fromJson(await _api.get<Map<String, dynamic>>('/me')));
  }

  void setMe(Me me) => state = AsyncData(me);

  Future<void> logout() async {
    await ref.read(pushProvider).disable();
    final t = await _tokens.read();
    if (t != null) {
      try {
        await _api.postPublic('/auth/logout', {'refresh_token': t.refresh});
      } catch (_) {}
    }
    await _tokens.clear();
    _resetUserData();
    state = const AsyncData(null);
  }

  Future<void> deleteAccount() async {
    await ref.read(pushProvider).disable();
    await _api.delete<dynamic>('/auth/account');
    await _tokens.clear();
    _resetUserData();
    state = const AsyncData(null);
  }

  Future<void> changePassword(String? current, String next) async {
    final res = await _api.post<Map<String, dynamic>>('/auth/change-password', {
      'current_password': current,
      'new_password': next,
    });
    await _tokens.save(Tokens.fromJson(res));
  }

  void sessionExpired() {
    _resetUserData();
    state = const AsyncData(null);
  }

  void _resetUserData() {
    ref.invalidate(likeOverridesProvider);
    ref.invalidate(photoPagesProvider);
    ref.invalidate(profileProvider);
    ref.invalidate(photoProvider);
    ref.invalidate(unreadCountProvider);
    ref.invalidate(notificationsProvider);
    ref.invalidate(groupGoneProvider);
  }
}

// ---------------------------------------------------------------- Fotoğraf listeleri

class PagesState {
  const PagesState({
    this.items = const [],
    this.cursor,
    this.loading = false,
    this.done = false,
    this.error,
  });
  final List<PhotoCard> items;
  final String? cursor;
  final bool loading;
  final bool done;
  final ApiException? error;

  bool get initialLoading => loading && items.isEmpty;

  PagesState copyWith({
    List<PhotoCard>? items,
    String? cursor,
    bool? loading,
    bool? done,
    ApiException? error,
    bool clearError = false,
  }) => PagesState(
    items: items ?? this.items,
    cursor: cursor ?? this.cursor,
    loading: loading ?? this.loading,
    done: done ?? this.done,
    error: clearError ? null : (error ?? this.error),
  );
}

/// İmleç tabanlı sonsuz liste. Argüman: `feed`, `explore` veya `users/<kullanıcı>/photos`.
final photoPagesProvider =
    NotifierProvider.family<PhotoPages, PagesState, String>(PhotoPages.new);

class PhotoPages extends Notifier<PagesState> {
  PhotoPages(this.path);
  final String path;

  @override
  PagesState build() {
    Future.microtask(loadMore);
    return const PagesState(loading: true);
  }

  // Aynı anda tek istek: yenileme sırasında kaydırma bildirimleri ikinci bir ilk sayfa
  // isteği başlatıp listeyi çoğaltıyordu. Yenileme eski istekleri geçersiz kılar.
  int _gen = 0;
  bool _inFlight = false;

  Future<void> refresh() async {
    _gen++;
    _inFlight = false;
    state = const PagesState(loading: true);
    await _load(null);
  }

  Future<void> loadMore() async {
    if (state.done || _inFlight) return;
    await _load(state.cursor);
  }

  Future<void> _load(String? cursor) async {
    final gen = _gen;
    _inFlight = true;
    state = state.copyWith(loading: true, clearError: true);
    try {
      final res = await ref
          .read(apiProvider)
          .get<Map<String, dynamic>>('/$path', query: {'before': ?cursor});
      if (!ref.mounted || gen != _gen) return;
      final items = (res['items'] as List)
          .map((e) => PhotoCard.fromJson(e as Map<String, dynamic>))
          .toList();
      final next = res['next_cursor'] as String?;
      final seen = {for (final p in state.items) p.id};
      state = PagesState(
        items: [...state.items, ...items.where((p) => seen.add(p.id))],
        cursor: next,
        done: next == null,
      );
    } catch (e) {
      if (!ref.mounted || gen != _gen) return;
      state = state.copyWith(loading: false, error: ApiException.from(e));
    } finally {
      if (ref.mounted && gen == _gen) _inFlight = false;
    }
  }
}

/// Profildeki ödüllü kareler.
final awardsProvider = FutureProvider.autoDispose.family<List<Award>, String>((
  ref,
  username,
) async {
  final res = await ref
      .read(apiProvider)
      .get<List<dynamic>>('/users/$username/awards');
  return res.map((e) => Award.fromJson(e as Map<String, dynamic>)).toList();
});

/// Kullanıcı arama (kullanıcı adı veya görünen ad).
final userSearchProvider = FutureProvider.autoDispose
    .family<List<UserCard>, String>((ref, q) async {
      if (q.trim().isEmpty) return const [];
      final res = await ref
          .read(apiProvider)
          .get<List<dynamic>>('/users/search', query: {'q': q.trim()});
      return res
          .map((e) => UserCard.fromJson(e as Map<String, dynamic>))
          .toList();
    });

// ---------------------------------------------------------------- Detaylar

final photoProvider = FutureProvider.autoDispose.family<PhotoDetail, String>((
  ref,
  id,
) async {
  return PhotoDetail.fromJson(
    await ref.read(apiProvider).get<Map<String, dynamic>>('/photos/$id'),
  );
});

final profileProvider = FutureProvider.autoDispose.family<Profile, String>((
  ref,
  username,
) async {
  return Profile.fromJson(
    await ref.read(apiProvider).get<Map<String, dynamic>>('/users/$username'),
  );
});

// ---------------------------------------------------------------- Beğeniler

typedef LikeState = ({bool liked, int count});

/// İyimser beğeni: aynı fotoğrafın akış, keşfet ve detaydaki tüm kopyaları bu tablodan okur.
final likeOverridesProvider =
    NotifierProvider<LikeOverrides, Map<String, LikeState>>(LikeOverrides.new);

class LikeOverrides extends Notifier<Map<String, LikeState>> {
  @override
  Map<String, LikeState> build() => const {};

  Future<void> toggle(String id, LikeState current) async {
    final next = (
      liked: !current.liked,
      count: current.count + (current.liked ? -1 : 1),
    );
    state = {...state, id: next};
    try {
      final api = ref.read(apiProvider);
      next.liked
          ? await api.post<dynamic>('/photos/$id/like')
          : await api.delete<dynamic>('/photos/$id/like');
    } catch (_) {
      state = {...state, id: current};
    }
  }
}

LikeState likeOf(WidgetRef ref, PhotoCard p) =>
    ref.watch(likeOverridesProvider)[p.id] ??
    (liked: p.likedByMe, count: p.likeCount);

// ---------------------------------------------------------------- Bildirimler

final unreadCountProvider = FutureProvider.autoDispose<int>((ref) async {
  final res = await ref
      .read(apiProvider)
      .get<Map<String, dynamic>>('/notifications/unread-count');
  return res['count'] as int? ?? 0;
});

class NotificationsState {
  const NotificationsState({
    this.items = const [],
    this.cursor,
    this.loading = false,
    this.done = false,
    this.error,
  });
  final List<AppNotification> items;
  final String? cursor;
  final bool loading;
  final bool done;
  final Object? error;
}

final notificationsProvider =
    NotifierProvider<NotificationsController, NotificationsState>(
      NotificationsController.new,
    );

class NotificationsController extends Notifier<NotificationsState> {
  @override
  NotificationsState build() {
    Future.microtask(refresh);
    return const NotificationsState(loading: true);
  }

  Future<void> refresh() async {
    state = const NotificationsState(loading: true);
    await _load(null);
    // Liste açıldığında okunmamışlar okundu sayılır
    try {
      await ref
          .read(apiProvider)
          .post<dynamic>('/notifications/read', <String, dynamic>{});
      ref.invalidate(unreadCountProvider);
    } catch (_) {}
  }

  Future<void> loadMore() async {
    if (state.done || state.loading) return;
    await _load(state.cursor);
  }

  Future<void> _load(String? cursor) async {
    state = NotificationsState(
      items: state.items,
      cursor: state.cursor,
      loading: true,
    );
    try {
      final res = await ref
          .read(apiProvider)
          .get<Map<String, dynamic>>(
            '/notifications',
            query: {'before': ?cursor},
          );
      if (!ref.mounted) return;
      final items = (res['items'] as List)
          .map((e) => AppNotification.fromJson(e as Map<String, dynamic>))
          .toList();
      final next = res['next_cursor'] as String?;
      state = NotificationsState(
        items: [...state.items, ...items],
        cursor: next,
        done: next == null,
      );
    } catch (e) {
      if (!ref.mounted) return;
      state = NotificationsState(
        items: state.items,
        cursor: state.cursor,
        error: e,
      );
    }
  }
}

// ---------------------------------------------------------------- Faz 2: Topluluklar ve yarışmalar

/// Argüman: (arama, yalnızca üye olduklarım)
final communitiesProvider = FutureProvider.autoDispose
    .family<List<CommunityCard>, (String, bool)>((ref, arg) async {
      final (q, mine) = arg;
      final res = await ref
          .read(apiProvider)
          .get<List<dynamic>>(
            '/communities',
            query: {
              'limit': 60,
              if (q.isNotEmpty) 'q': q,
              if (mine) 'mine': true,
            },
          );
      return res
          .map((e) => CommunityCard.fromJson(e as Map<String, dynamic>))
          .toList();
    });

/// Yöneticinin gördüğü bekleyen katılma istekleri.
final joinRequestsProvider = FutureProvider.autoDispose.family<List<JoinRequest>, String>((ref, slug) async {
  final res = await ref.read(apiProvider).get<List<dynamic>>('/communities/$slug/join-requests');
  return res.map((e) => JoinRequest.fromJson(e as Map<String, dynamic>)).toList();
});

final communityProvider = FutureProvider.autoDispose.family<Community, String>((
  ref,
  slug,
) async {
  return Community.fromJson(
    await ref.read(apiProvider).get<Map<String, dynamic>>('/communities/$slug'),
  );
});

/// Tek gönderi (haber detayı).
final communityPostProvider = FutureProvider.autoDispose.family<CommunityPost, (String, String)>((ref, arg) async {
  final (slug, id) = arg;
  return CommunityPost.fromJson(await ref.read(apiProvider).get<Map<String, dynamic>>('/communities/$slug/posts/$id'));
});

final communityPostsProvider = FutureProvider.autoDispose
    .family<List<CommunityPost>, String>((ref, slug) async {
      final res = await ref
          .read(apiProvider)
          .get<Map<String, dynamic>>(
            '/communities/$slug/posts',
            query: {'limit': 50},
          );
      return (res['items'] as List)
          .map((e) => CommunityPost.fromJson(e as Map<String, dynamic>))
          .toList();
    });

final communityContestsProvider = FutureProvider.autoDispose
    .family<List<ContestCard>, String>((ref, slug) async {
      final res = await ref
          .read(apiProvider)
          .get<List<dynamic>>('/communities/$slug/contests');
      return res
          .map((e) => ContestCard.fromJson(e as Map<String, dynamic>))
          .toList();
    });

final membersProvider = FutureProvider.autoDispose.family<List<Member>, String>(
  (ref, slug) async {
    final res = await ref
        .read(apiProvider)
        .get<Map<String, dynamic>>(
          '/communities/$slug/members',
          query: {'limit': 200},
        );
    return (res['items'] as List)
        .map((e) => Member.fromJson(e as Map<String, dynamic>))
        .toList();
  },
);

final contestsProvider = FutureProvider.autoDispose
    .family<List<ContestCard>, String>((ref, status) async {
      final res = await ref
          .read(apiProvider)
          .get<List<dynamic>>('/contests', query: {'status': status});
      return res
          .map((e) => ContestCard.fromJson(e as Map<String, dynamic>))
          .toList();
    });

final contestProvider = FutureProvider.autoDispose.family<Contest, String>((
  ref,
  id,
) async {
  return Contest.fromJson(
    await ref.read(apiProvider).get<Map<String, dynamic>>('/contests/$id'),
  );
});

/// Katılımlar; oylama/jüri sırasında yerel olarak (iyimser) güncellenir.
final entriesProvider = AsyncNotifierProvider.autoDispose
    .family<EntriesController, List<Entry>, String>(EntriesController.new);

class EntriesController extends AsyncNotifier<List<Entry>> {
  EntriesController(this.contestId);
  final String contestId;

  @override
  Future<List<Entry>> build() async {
    final res = await ref
        .read(apiProvider)
        .get<List<dynamic>>('/contests/$contestId/entries');
    return res.map((e) => Entry.fromJson(e as Map<String, dynamic>)).toList();
  }

  Future<void> _optimistic(
    String entryId,
    Entry Function(Entry) change,
    Future<void> Function() call,
  ) async {
    final before = state.asData?.value;
    if (before == null) return;
    state = AsyncData([
      for (final e in before) e.id == entryId ? change(e) : e,
    ]);
    try {
      await call();
    } catch (e) {
      state = AsyncData(before);
      rethrow;
    }
  }

  Future<void> vote(String entryId, int stars) => _optimistic(
    entryId,
    (e) => e.copyWith(myStars: stars),
    () => ref.read(apiProvider).post<dynamic>('/contests/$contestId/votes', {
      'entry_id': entryId,
      'stars': stars,
    }),
  );

  /// [note] verilmezse sunucudaki not korunur; boş metin notu siler.
  Future<void> score(String entryId, int value, {String? note}) {
    final trimmed = note?.trim();
    return _optimistic(
      entryId,
      (e) => trimmed == null
          ? e.copyWith(myScore: value)
          : e.copyWith(myScore: value, myNote: trimmed.isEmpty ? null : trimmed),
      () => ref.read(apiProvider).put<dynamic>(
        '/contests/$contestId/jury/scores/$entryId',
        {'score': value, 'note': ?trimmed},
      ),
    );
  }
}

// ---------------------------------------------------------------- Faz 3: Mesajlaşma ve harita

final realtimeProvider = Provider<RealtimeService>((ref) {
  final rt = RealtimeService(
    ref.watch(tokenStoreProvider),
    beforeConnect: () =>
        ref.read(apiProvider).get<dynamic>('/messages/unread-count'),
  );
  // Oturuma göre bağlan / kes
  ref.listen(authProvider, (_, next) {
    next.asData?.value != null ? rt.start() : rt.stop();
  }, fireImmediately: true);
  // Gelen olayları önbelleğe işle
  final sub = rt.events.listen((e) {
    final cid = e['conversation_id'] as String?;
    final gid = e['group_id'] as String?;
    final type = e['type'] as String?;
    if (type == 'connected') {
      // Yeniden bağlandık: kopukken gelen mesajları açık sohbetlere ve listeye işle
      ref.invalidate(conversationsProvider);
      ref.invalidate(messageUnreadProvider);
      ref.invalidate(groupsProvider);
      ref.invalidate(groupInvitesProvider);
      for (final id in MessagesController.open.toList()) {
        ref.read(messagesProvider(id).notifier).syncLatest();
      }
      // Kopukken çalan/biten aramayı yakala
      ref.read(callProvider.notifier).reconcile();
    } else if (type == 'call' && e['call'] is Map) {
      ref.read(callProvider.notifier).onRealtime(CallInfo.fromJson(e['call'] as Map<String, dynamic>));
    } else if (type == 'message' && cid != null) {
      // Yalnız ekranda açık sohbetin önbelleği güncellenir; diğerleri açılınca sunucudan yüklenir
      if (MessagesController.open.contains(cid)) {
        ref
            .read(messagesProvider(cid).notifier)
            .receive(ChatMessage.fromJson(e['message'] as Map<String, dynamic>));
      }
      ref.invalidate(conversationsProvider);
      ref.invalidate(messageUnreadProvider);
      ref.invalidate(conversationProvider(cid));
    } else if (type == 'reaction' && cid != null) {
      if (MessagesController.open.contains(cid)) {
        ref.read(messagesProvider(cid).notifier).setReactions(e['message_id'] as String, _reactions(e));
      }
    } else if (type == 'read' && cid != null) {
      ref.invalidate(conversationProvider(cid));
    } else if (type == 'message_edited' && cid != null && e['message'] is Map) {
      // Mesaj düzenlendi: açık sohbette yerinde değiştir; son mesajsa listedeki önizleme için listeyi tazele
      if (MessagesController.open.contains(cid)) {
        ref
            .read(messagesProvider(cid).notifier)
            .replaceMessage(ChatMessage.fromJson(e['message'] as Map<String, dynamic>));
      }
      ref.invalidate(conversationsProvider);
      ref.invalidate(conversationProvider(cid));
    } else if (type == 'pinned' && cid != null) {
      // Sabitlenen mesaj değişti: açık sohbetin şeridi hemen, ayrıntı ve liste arka planda tazelenir
      if (ref.read(pinnedProvider(cid).exists)) {
        ref.read(pinnedProvider(cid).notifier).set(PinnedMessage.maybe(e['pinned']));
      }
      ref.invalidate(conversationProvider(cid));
    } else if (type == 'messages_deleted' && cid != null) {
      // Mesajlar herkesten silindi: açık sohbetten çıkar, listedeki önizlemeyi ve sayaçları tazele
      if (MessagesController.open.contains(cid)) {
        ref
            .read(messagesProvider(cid).notifier)
            .removeIds(((e['ids'] as List?) ?? const []).cast<String>());
      }
      ref.invalidate(conversationsProvider);
      ref.invalidate(messageUnreadProvider);
      ref.invalidate(conversationProvider(cid));
    } else if (gid != null) {
      _groupEvent(ref, type, gid, e);
    }
  });
  // Arka plandan dönünce bağlantıyı hemen tazele (iOS soketi askıya alır)
  final life = AppLifecycleListener(onPause: rt.pause, onResume: rt.resume);
  ref.onDispose(() {
    life.dispose();
    sub.cancel();
    rt.dispose();
  });
  return rt;
});

List<Reaction> _reactions(Map<String, dynamic> e) => ((e['reactions'] as List?) ?? const [])
    .map((x) => Reaction.fromJson(x as Map<String, dynamic>))
    .toList();

/// Grup olaylarını önbelleğe işler (bkz. API sözleşmesi: group_* olayları).
void _groupEvent(Ref ref, String? type, String gid, Map<String, dynamic> e) {
  final key = 'g:$gid';
  final open = MessagesController.open.contains(key);
  void refreshGroup() {
    ref.invalidate(groupProvider(gid));
    ref.invalidate(groupMembersProvider(gid));
    ref.invalidate(groupsProvider);
  }

  switch (type) {
    case 'group_message':
      final m = ChatMessage.fromJson(e['message'] as Map<String, dynamic>);
      if (open) ref.read(messagesProvider(key).notifier).receive(m);
      ref.invalidate(groupsProvider);
      ref.invalidate(messageUnreadProvider);
      // Üyelik ya da ad/fotoğraf değişikliğini anlatan sistem mesajı: grup bilgisini tazele
      if (m.isSystem) refreshGroup();
    case 'group_pinned':
      if (ref.read(pinnedProvider(key).exists)) {
        ref.read(pinnedProvider(key).notifier).set(PinnedMessage.maybe(e['pinned']));
      }
      ref.invalidate(groupProvider(gid));
    case 'group_message_edited':
      if (open && e['message'] is Map) {
        ref
            .read(messagesProvider(key).notifier)
            .replaceMessage(ChatMessage.fromJson(e['message'] as Map<String, dynamic>));
      }
      ref.invalidate(groupsProvider);
    case 'group_reaction':
      if (open) ref.read(messagesProvider(key).notifier).setReactions(e['message_id'] as String, _reactions(e));
    case 'group_messages_deleted':
      if (open) {
        ref.read(messagesProvider(key).notifier).removeIds(((e['ids'] as List?) ?? const []).cast<String>());
      }
      ref.invalidate(groupsProvider);
      ref.invalidate(messageUnreadProvider);
    case 'group_read':
      ref.invalidate(groupMembersProvider(gid));
    case 'group_updated' || 'group_member':
      refreshGroup();
    case 'group_invite' || 'group_invite_cancelled':
      ref.invalidate(groupInvitesProvider);
      ref.invalidate(messageUnreadProvider);
    case 'group_removed' || 'group_deleted':
      ref.invalidate(groupsProvider);
      ref.invalidate(groupInvitesProvider);
      ref.invalidate(messageUnreadProvider);
      ref.read(groupGoneProvider.notifier).gone(gid, type == 'group_deleted' ? 'deleted' : 'removed');
  }
}

typedef MessageUnread = ({int inbox, int requests, int groups, int groupInvites});

final messageUnreadProvider = FutureProvider.autoDispose<MessageUnread>((ref) async {
  final r = await ref.read(apiProvider).get<Map<String, dynamic>>('/messages/unread-count');
  return (
    inbox: r['inbox'] as int? ?? 0,
    requests: r['requests'] as int? ?? 0,
    groups: r['groups'] as int? ?? 0,
    groupInvites: r['group_invites'] as int? ?? 0,
  );
});

// ---- Grup sohbetleri

/// Etkin gruplarım (son mesaja göre yeniden eskiye).
final groupsProvider = FutureProvider.autoDispose<List<ChatGroup>>((ref) async {
  final r = await ref.read(apiProvider).get<List<dynamic>>('/groups', query: {'limit': 100});
  return r.map((e) => ChatGroup.fromJson(e as Map<String, dynamic>)).toList();
});

/// Bekleyen grup davetlerim.
final groupInvitesProvider = FutureProvider.autoDispose<List<ChatGroup>>((ref) async {
  final r = await ref.read(apiProvider).get<List<dynamic>>('/groups/invites');
  return r.map((e) => ChatGroup.fromJson(e as Map<String, dynamic>)).toList();
});

final groupProvider = FutureProvider.autoDispose.family<ChatGroup, String>((ref, id) async {
  return ChatGroup.fromJson(await ref.read(apiProvider).get<Map<String, dynamic>>('/groups/$id'));
});

final groupMembersProvider = FutureProvider.autoDispose.family<List<GroupMember>, String>((ref, id) async {
  final r = await ref.read(apiProvider).get<List<dynamic>>('/groups/$id/members');
  return r.map((e) => GroupMember.fromJson(e as Map<String, dynamic>)).toList();
});

/// Gruptan çıkarıldım ya da grup silindi (gerçek zamanlı). Açık grup ekranları dinleyip kapanır.
final groupGoneProvider = NotifierProvider<GroupGone, ({String id, String reason, int seq})?>(GroupGone.new);

class GroupGone extends Notifier<({String id, String reason, int seq})?> {
  @override
  ({String id, String reason, int seq})? build() => null;
  int _seq = 0;
  void gone(String id, String reason) => state = (id: id, reason: reason, seq: ++_seq);
}

/// Mesaj önbelleği anahtarının API yolu: `g:<grup>` → `/groups/<grup>`, diğerleri → `/conversations/<sohbet>`.
String threadPath(String key) => key.startsWith('g:') ? '/groups/${key.substring(2)}' : '/conversations/$key';

final conversationsProvider = FutureProvider.autoDispose
    .family<List<Conversation>, String>((ref, folder) async {
      final res = await ref
          .read(apiProvider)
          .get<List<dynamic>>('/conversations', query: {'folder': folder});
      return res
          .map((e) => Conversation.fromJson(e as Map<String, dynamic>))
          .toList();
    });

final conversationProvider = FutureProvider.autoDispose
    .family<Conversation, String>((ref, id) async {
      return Conversation.fromJson(
        await ref
            .read(apiProvider)
            .get<Map<String, dynamic>>('/conversations/$id'),
      );
    });

class MessagesState {
  const MessagesState({
    this.items = const [],
    this.cursor,
    this.loading = false,
    this.done = false,
  });
  final List<ChatMessage> items; // eskiden yeniye
  final String? cursor;
  final bool loading;
  final bool done;
}

// Sohbetten çıkınca önbellek atılır; sohbete her girişte güncel mesajlar sunucudan gelir.
// Anahtar: birebir sohbet kimliği ya da grup için `g:<grup kimliği>` (bkz. [threadPath]).
final messagesProvider = NotifierProvider.autoDispose
    .family<MessagesController, MessagesState, String>(MessagesController.new);

class MessagesController extends Notifier<MessagesState> {
  MessagesController(this.conversationId);
  final String conversationId;

  /// Şu an bellekte olan sohbetler (yeniden bağlanınca eşitlenir).
  static final open = <String>{};

  @override
  MessagesState build() {
    open.add(conversationId);
    ref.onDispose(() => open.remove(conversationId));
    Future.microtask(loadOlder);
    return const MessagesState(loading: true);
  }

  /// En yeni sayfayı çekip eksik mesajları ekler (yeniden bağlanma, uygulamaya dönüş).
  Future<void> syncLatest() async {
    if (state.items.isEmpty) return loadOlder();
    try {
      final res = await ref
          .read(apiProvider)
          .get<Map<String, dynamic>>('${threadPath(conversationId)}/messages');
      if (!ref.mounted) return;
      final latest = (res['items'] as List).map((e) => ChatMessage.fromJson(e as Map<String, dynamic>));
      final items = [...state.items];
      var changed = false;
      for (final m in latest) {
        if (items.any((x) => x.id == m.id)) continue;
        changed = true;
        // Kopukken gönderdiğimiz mesajın yerel kopyası varsa gerçeğiyle değişir (çift baloncuk olmasın)
        final i = items.indexWhere((x) => x.isEchoedBy(m));
        if (i >= 0) {
          _carryLocalImage(items[i], m);
          items[i] = m;
        } else {
          items.add(m);
        }
      }
      if (!changed) return;
      items.sort((a, b) => a.createdAt.compareTo(b.createdAt));
      state = MessagesState(
        items: items,
        cursor: state.cursor,
        done: state.done,
      );
    } catch (_) {}
  }

  /// Süren eski sayfa yüklemesi (aynı anda tek istek; bekleyenler aynı işi bekler).
  Future<void>? _older;

  Future<void> loadOlder() {
    if (state.done) return Future.value();
    return _older ??= _loadOlder().whenComplete(() => _older = null);
  }

  /// [id] yüklenene dek eski sayfaları çeker (en çok [maxPages] sayfa). Mesaj bellekteyse true.
  Future<bool> loadUntil(String id, {int maxPages = 20}) async {
    for (var i = 0; ; i++) {
      if (!ref.mounted) return false;
      if (state.items.any((m) => m.id == id)) return true;
      if (state.done || i >= maxPages) return false;
      final before = state.items.length;
      await loadOlder();
      // Hata ya da boş sayfa: sonsuz döngüye girmesin
      if (ref.mounted && state.items.length == before && !state.done) return false;
    }
  }

  Future<void> _loadOlder() async {
    state = MessagesState(
      items: state.items,
      cursor: state.cursor,
      loading: true,
    );
    try {
      final res = await ref
          .read(apiProvider)
          .get<Map<String, dynamic>>(
            '${threadPath(conversationId)}/messages',
            query: {'before': ?state.cursor},
          );
      if (!ref.mounted) return;
      final older = (res['items'] as List)
          .map((e) => ChatMessage.fromJson(e as Map<String, dynamic>))
          .toList();
      final next = res['next_cursor'] as String?;
      // Yükleme sürerken gelen (gönderdiğimiz ya da WebSocket'ten düşen) mesajlar ilk sayfada da olabilir;
      // bekleyen yerel kopyası olanlar onun yerine geçer
      final items = [...state.items];
      final fresh = <ChatMessage>[];
      for (final m in older) {
        if (items.any((x) => x.id == m.id)) continue;
        final i = items.indexWhere((x) => x.isEchoedBy(m));
        if (i >= 0) {
          _carryLocalImage(items[i], m);
          items[i] = m;
        } else {
          fresh.add(m);
        }
      }
      state = MessagesState(items: [...fresh, ...items], cursor: next, done: next == null);
    } catch (_) {
      if (ref.mounted) {
        state = MessagesState(items: state.items, cursor: state.cursor);
      }
    }
  }

  void setReactions(String messageId, List<Reaction> reactions) {
    state = MessagesState(
      items: [
        for (final m in state.items)
          m.id == messageId ? m.withReactions(reactions) : m,
      ],
      cursor: state.cursor,
      loading: state.loading,
      done: state.done,
    );
  }

  /// Tepki ekler, değiştirir ya da (aynı emojiye tekrar dokununca) kaldırır.
  Future<void> react(String messageId, String emoji, String meId) async {
    final m = state.items.where((x) => x.id == messageId).firstOrNull;
    if (m == null) return;
    final mine = m.reactions.where((r) => r.userId == meId).firstOrNull;
    final remove = mine?.emoji == emoji;
    // İyimser güncelleme; sunucunun yanıtı (ve WebSocket olayı) kesin listeyi getirir
    final before = m.reactions;
    setReactions(messageId, [
      ...before.where((r) => r.userId != meId),
      if (!remove) Reaction(meId, emoji),
    ]);
    final api = ref.read(apiProvider);
    final path = '${threadPath(conversationId)}/messages/$messageId/reaction';
    try {
      final res = remove
          ? await api.delete<List<dynamic>>(path)
          : await api.put<List<dynamic>>(path, {'emoji': emoji});
      if (!ref.mounted) return;
      setReactions(
        messageId,
        res.map((x) => Reaction.fromJson(x as Map<String, dynamic>)).toList(),
      );
    } catch (_) {
      if (ref.mounted) setReactions(messageId, before);
      rethrow;
    }
  }

  /// WebSocket ya da kendi gönderdiğimiz mesaj; tekrar eklenmez.
  /// Kendi mesajımızın yankısı yanıt gelmeden düşerse bekleyen yerel kopyanın yerine geçer.
  void receive(ChatMessage m) {
    if (!ref.mounted || state.items.any((x) => x.id == m.id)) return;
    final i = state.items.indexWhere((x) => x.isEchoedBy(m));
    final items = [...state.items];
    if (i < 0) {
      items.add(m);
    } else {
      // Not: eskiden `i < 0 ? [...a, m] : [...a]..[i] = m` yazılıydı; `..` koşullu ifadenin tamamına uygulandığı
      // için eşleşme yokken (başkasının mesajı, görselin yankısı) `[-1] = m` RangeError fırlatıyordu.
      _carryLocalImage(items[i], m);
      items[i] = m;
    }
    _set(items);
  }

  /// Yerel görselin baytları gerçek mesajın kimliğiyle saklanır: ağdan inene dek aynı kare görünür (titreme olmaz).
  static void _carryLocalImage(ChatMessage local, ChatMessage real) {
    final img = local.localImage;
    if (img != null && real.image != null) ChatImageCache.put(real.id, img);
  }

  /// Yerel mesajı değiştirir (yükleme ilerlemesi, `image_key`, durum).
  void updateLocal(String localId, ChatMessage Function(ChatMessage) update) {
    if (!ref.mounted) return;
    final i = state.items.indexWhere((x) => x.id == localId);
    if (i < 0) return;
    _set([...state.items]..[i] = update(state.items[i]));
  }

  /// Sonucu bilinmeyen (zaman aşımı, bağlantı koptu) bir gönderimden sonra: mesaj aslında sunucuya ulaştıysa
  /// en yeni sayfada bulunur ve yerel kopyanın yerine geçer. Bulunduysa true (yeniden göndermeye gerek yok).
  Future<bool> settleLocal(String localId) async {
    final local = state.items.where((x) => x.id == localId).firstOrNull;
    if (local == null) return true;
    try {
      final res = await ref.read(apiProvider).get<Map<String, dynamic>>('${threadPath(conversationId)}/messages');
      if (!ref.mounted) return false;
      final have = {for (final m in state.items) m.id};
      final probe = local.withSendState('sending');
      final since = local.createdAt.subtract(const Duration(minutes: 2));
      final hit = (res['items'] as List)
          .map((e) => ChatMessage.fromJson(e as Map<String, dynamic>))
          .where((m) => !have.contains(m.id) && !m.createdAt.isBefore(since) && probe.isEchoedBy(m))
          .firstOrNull;
      if (hit == null) return false;
      resolveLocal(localId, hit);
      return true;
    } catch (_) {
      return false;
    }
  }

  void _set(List<ChatMessage> items) => state = MessagesState(
    items: items,
    cursor: state.cursor,
    loading: state.loading,
    done: state.done,
  );

  void addLocal(ChatMessage m) => _set([...state.items, m]);

  /// Sunucu yanıtı: yerel kopya gerçek mesajla değişir (yankı önce geldiyse yerel kopya silinir).
  void resolveLocal(String localId, ChatMessage real) {
    if (!ref.mounted) return;
    final local = state.items.where((x) => x.id == localId).firstOrNull;
    if (local != null) _carryLocalImage(local, real);
    final hasReal = state.items.any((x) => x.id == real.id);
    _set([
      for (final x in state.items)
        if (x.id == localId) ...[if (!hasReal) real] else x,
    ]);
  }

  void setLocalState(String localId, String? sendState) {
    if (!ref.mounted) return;
    _set([for (final x in state.items) x.id == localId ? x.withSendState(sendState) : x]);
  }

  void removeLocal(String localId) {
    if (!ref.mounted) return;
    _set([for (final x in state.items) if (x.id != localId) x]);
  }

  /// Herkesten silinen mesajları çıkarır (WebSocket olayı ya da kendi isteğimiz).
  /// Bunları alıntılayan mesajların alıntısı "Bu mesaj silindi" olur.
  void removeIds(Iterable<String> ids) {
    if (!ref.mounted) return;
    final gone = ids.toSet();
    if (gone.isEmpty) return;
    if (ref.read(pinnedProvider(conversationId).exists)) ref.read(pinnedProvider(conversationId).notifier).onDeleted(gone);
    _set([
      for (final x in state.items)
        if (!gone.contains(x.id))
          x.replyTo != null && gone.contains(x.replyTo!.id) && !x.replyTo!.deleted
              ? x.withReplyTo(MessageQuote(id: x.replyTo!.id, senderId: x.replyTo!.senderId, kind: 'deleted'))
              : x,
    ]);
  }

  /// Düzenlenmiş mesaj (WebSocket olayı, sunucu yanıtı ya da iyimser kopya): yerinde değişir;
  /// onu alıntılayan mesajların alıntı önizlemesi de güncellenir.
  void replaceMessage(ChatMessage m) {
    if (!ref.mounted) return;
    if (ref.read(pinnedProvider(conversationId).exists)) ref.read(pinnedProvider(conversationId).notifier).onEdited(m);
    _set([
      for (final x in state.items)
        if (x.id == m.id)
          m
        else if (x.replyTo?.id == m.id && !x.replyTo!.deleted)
          x.withReplyTo(MessageQuote(
            id: x.replyTo!.id,
            senderId: x.replyTo!.senderId,
            kind: x.replyTo!.kind,
            preview: m.body,
          ))
        else
          x,
    ]);
  }

  /// Kendi mesajımı düzenler (PATCH). İyimser: baloncuk hemen değişir; hata olursa eski hali geri gelir
  /// ve hata yeniden fırlatılır.
  Future<ChatMessage?> edit(String messageId, String body) async {
    final old = state.items.where((x) => x.id == messageId).firstOrNull;
    if (old == null) return null;
    final text = body.trim();
    if (text == (old.body ?? '')) return old; // değişiklik yok
    final optimistic = old.withEditedBody(text.isEmpty ? null : text);
    replaceMessage(optimistic);
    try {
      final res = await ref
          .read(apiProvider)
          .patch<Map<String, dynamic>>('${threadPath(conversationId)}/messages/$messageId', {'body': text});
      final m = ChatMessage.fromJson(res);
      replaceMessage(m);
      return m;
    } catch (_) {
      // Yalnız iyimser kopya hâlâ duruyorsa geri al (arada gerçek zamanlı bir düzenleme gelmiş olabilir)
      if (ref.mounted && state.items.any((x) => identical(x, optimistic))) replaceMessage(old);
      rethrow;
    }
  }

  /// Kendi mesajlarımı herkesten siler. İyimser: hemen kaybolur, hata olursa geri gelir (hata yeniden fırlatılır).
  /// Henüz gitmemiş (yerel) mesajlar yalnızca listeden çıkarılır, sunucuya istek gitmez.
  Future<void> deleteForEveryone(List<ChatMessage> msgs) async {
    if (!ref.mounted || msgs.isEmpty) return;
    final api = ref.read(apiProvider);
    final gone = {for (final m in msgs) m.id};
    _set([for (final x in state.items) if (!gone.contains(x.id)) x]);
    final remote = msgs.where((m) => !m.isLocal).toList();
    // Sunucu tek istekte en çok 100 mesaj kabul eder
    var done = 0;
    try {
      while (done < remote.length) {
        final chunk = remote.skip(done).take(100).map((m) => m.id).toList();
        await api.post<dynamic>('${threadPath(conversationId)}/messages/delete', {'ids': chunk});
        done += chunk.length;
      }
      removeIds(remote.map((m) => m.id));
    } catch (_) {
      if (ref.mounted) {
        removeIds(remote.take(done).map((m) => m.id));
        final have = {for (final x in state.items) x.id};
        final back = remote.skip(done).where((m) => !have.contains(m.id));
        _set([...state.items, ...back]..sort((a, b) => a.createdAt.compareTo(b.createdAt)));
      }
      rethrow;
    }
  }
}

/// Sohbetin sabitlenmiş mesajı. Sunucudaki değer sohbet/grup ayrıntısından gelir (yeniden yüklenince tazelenir);
/// gerçek zamanlı olaylar, kendi sabitleme işlemlerimiz, düzenleme ve silme onu hemen günceller.
final pinnedProvider = NotifierProvider.autoDispose.family<PinnedController, PinnedMessage?, String>(PinnedController.new);

class PinnedController extends Notifier<PinnedMessage?> {
  PinnedController(this.threadKey);
  final String threadKey;

  @override
  PinnedMessage? build() => threadKey.startsWith('g:')
      ? ref.watch(groupProvider(threadKey.substring(2))).value?.pinned
      : ref.watch(conversationProvider(threadKey)).value?.pinned;

  void set(PinnedMessage? p) => state = p;

  void onEdited(ChatMessage m) {
    final p = state;
    if (p != null && p.message.id == m.id) state = p.withMessage(m);
  }

  void onDeleted(Set<String> ids) {
    if (ids.contains(state?.message.id)) state = null;
  }

  /// Sabitler ([messageId]) ya da sabitlemeyi kaldırır (null). Sunucunun yanıtındaki değer geçerli olur.
  Future<void> pin(String? messageId) async {
    final api = ref.read(apiProvider);
    final path = '${threadPath(threadKey)}/pin';
    final res = messageId == null
        ? await api.delete<Map<String, dynamic>?>(path)
        : await api.put<Map<String, dynamic>?>(path, {'message_id': messageId});
    if (!ref.mounted) return;
    state = res == null ? (messageId == null ? null : state) : PinnedMessage.maybe(res['pinned']);
  }
}

/// Gönderilen görselin telefondaki baytları (gerçek mesaj kimliğiyle): ağ görseli inene dek yer tutucu olarak
/// çizilir; böylece yerel önizleme sunucudaki kopyayla değişirken boşluk/titreme olmaz. Son 30 görsel tutulur.
class ChatImageCache {
  static final _items = <String, LocalImage>{};
  static LocalImage? of(String messageId) => _items[messageId];
  static void put(String messageId, LocalImage image) {
    _items.remove(messageId);
    _items[messageId] = image.withProgress(null);
    while (_items.length > 30) {
      _items.remove(_items.keys.first);
    }
  }
}

// ---------------------------------------------------------------- Yorumlar

class CommentsState {
  const CommentsState({
    this.items = const [],
    this.cursor,
    this.loading = false,
    this.done = false,
    this.total = 0,
    this.replies = const {},
  });
  final List<PhotoComment> items; // üst yorumlar, en yeni önce
  final String? cursor;
  final bool loading;
  final bool done;
  final int total;
  final Map<String, List<PhotoComment>> replies; // açılmış cevaplar

  CommentsState copy({
    List<PhotoComment>? items,
    String? cursor,
    bool? loading,
    bool? done,
    int? total,
    Map<String, List<PhotoComment>>? replies,
  }) => CommentsState(
    items: items ?? this.items,
    cursor: cursor ?? this.cursor,
    loading: loading ?? this.loading,
    done: done ?? this.done,
    total: total ?? this.total,
    replies: replies ?? this.replies,
  );
}

final commentsProvider = NotifierProvider.autoDispose
    .family<CommentsController, CommentsState, String>(CommentsController.new);

class CommentsController extends Notifier<CommentsState> {
  CommentsController(this.photoId);
  final String photoId;

  @override
  CommentsState build() {
    Future.microtask(loadMore);
    return const CommentsState(loading: true);
  }

  Future<void> loadMore() async {
    if (state.done || (state.loading && state.items.isNotEmpty)) return;
    state = state.copy(loading: true);
    try {
      final r = await ref
          .read(apiProvider)
          .get<Map<String, dynamic>>(
            '/photos/$photoId/comments',
            query: {'before': ?state.cursor},
          );
      if (!ref.mounted) return;
      final next = r['next_cursor'] as String?;
      final have = {for (final c in state.items) c.id};
      state = CommentsState(
        items: [
          ...state.items,
          ...(r['items'] as List)
              .map((e) => PhotoComment.fromJson(e as Map<String, dynamic>))
              .where((c) => !have.contains(c.id)),
        ],
        cursor: next,
        done: next == null,
        total: r['total'] as int? ?? 0,
        replies: state.replies,
      );
    } catch (_) {
      if (ref.mounted) state = state.copy(loading: false);
    }
  }

  Future<void> loadReplies(String commentId) async {
    final r = await ref
        .read(apiProvider)
        .get<List<dynamic>>('/comments/$commentId/replies');
    if (!ref.mounted) return;
    state = state.copy(
      replies: {
        ...state.replies,
        commentId: r
            .map((e) => PhotoComment.fromJson(e as Map<String, dynamic>))
            .toList(),
      },
    );
  }

  Future<void> add(String body, {String? parentId, String? quoteId}) async {
    final c = PhotoComment.fromJson(
      await ref.read(apiProvider).post<Map<String, dynamic>>(
        '/photos/$photoId/comments',
        {'body': body, 'parent_id': ?parentId, 'quote_id': ?quoteId},
      ),
    );
    if (!ref.mounted) return;
    if (c.parentId == null) {
      state = state.copy(items: [c, ...state.items], total: state.total + 1);
    } else {
      final pid = c.parentId!;
      state = state.copy(
        total: state.total + 1,
        items: [
          for (final x in state.items)
            x.id == pid ? x.withReplyCount(x.replyCount + 1) : x,
        ],
        replies: {
          ...state.replies,
          pid: [...?state.replies[pid], c],
        },
      );
      if (!state.replies.containsKey(pid) || state.replies[pid]!.length == 1) {
        await loadReplies(pid);
      }
    }
    ref.invalidate(photoProvider(photoId));
  }

  Future<void> remove(PhotoComment c) async {
    await ref.read(apiProvider).delete<dynamic>('/comments/${c.id}');
    if (!ref.mounted) return;
    if (c.parentId == null) {
      final removed = 1 + c.replyCount;
      state = state.copy(
        items: state.items.where((x) => x.id != c.id).toList(),
        total: (state.total - removed).clamp(0, 1 << 30),
      );
    } else {
      state = state.copy(
        total: (state.total - 1).clamp(0, 1 << 30),
        items: [
          for (final x in state.items)
            x.id == c.parentId ? x.withReplyCount(x.replyCount - 1) : x,
        ],
        replies: {
          ...state.replies,
          c.parentId!: [
            ...?state.replies[c.parentId]?.where((x) => x.id != c.id),
          ],
        },
      );
    }
    ref.invalidate(photoProvider(photoId));
  }

}

final gifsProvider = FutureProvider.autoDispose
    .family<List<GifItem>, (String, String)>((ref, arg) async {
      final (kind, q) = arg;
      final r = await ref
          .read(apiProvider)
          .get<List<dynamic>>(
            '/gifs',
            query: {'kind': kind, if (q.isNotEmpty) 'q': q},
          );
      return r.map((e) => GifItem.fromJson(e as Map<String, dynamic>)).toList();
    });

final photographerMapProvider = FutureProvider.autoDispose
    .family<
      ({List<MapCluster> clusters, List<MapPhotographer> items, int total}),
      (String, int, String)
    >((ref, arg) async {
      final (bbox, zoom, specialty) = arg;
      final r = await ref
          .read(apiProvider)
          .get<Map<String, dynamic>>(
            '/map/photographers',
            query: {
              'bbox': bbox,
              'zoom': zoom,
              if (specialty.isNotEmpty) 'specialty': specialty,
            },
          );
      return (
        clusters: (r['clusters'] as List)
            .map((e) => MapCluster.fromJson(e as Map<String, dynamic>))
            .toList(),
        items: (r['photographers'] as List)
            .map((e) => MapPhotographer.fromJson(e as Map<String, dynamic>))
            .toList(),
        total: r['total'] as int,
      );
    });

final photoMapProvider = FutureProvider.autoDispose
    .family<
      ({List<MapCluster> clusters, List<MapPhotoPoint> items, int total}),
      (String, int)
    >((ref, arg) async {
      final (bbox, zoom) = arg;
      final r = await ref
          .read(apiProvider)
          .get<Map<String, dynamic>>(
            '/map/photos',
            query: {'bbox': bbox, 'zoom': zoom},
          );
      return (
        clusters: (r['clusters'] as List)
            .map((e) => MapCluster.fromJson(e as Map<String, dynamic>))
            .toList(),
        items: (r['photos'] as List)
            .map((e) => MapPhotoPoint.fromJson(e as Map<String, dynamic>))
            .toList(),
        total: r['total'] as int,
      );
    });

// ---------------------------------------------------------------- Faz 4: Reklamlar ve Pro

final adsProvider = Provider<AdsService>((ref) => AdsService());

final purchasesProvider = Provider<PurchasesService>((ref) {
  final svc = PurchasesService();
  ref.listen(authProvider, (prev, next) {
    final id = next.asData?.value?.id;
    if (id != null && id != prev?.asData?.value?.id) {
      svc.identify(id);
    } else if (id == null && prev?.asData?.value != null) {
      svc.reset();
    }
  }, fireImmediately: true);
  return svc;
});

typedef BillingStatus = ({
  bool isPro,
  String? store,
  String? status,
  DateTime? periodEnd,
  bool willRenew,
});

final billingProvider = FutureProvider.autoDispose<BillingStatus>((ref) async {
  final r = await ref
      .read(apiProvider)
      .get<Map<String, dynamic>>('/billing/status');
  return (
    isPro: r['is_pro'] as bool? ?? false,
    store: r['store'] as String?,
    status: r['status'] as String?,
    periodEnd: r['period_end'] == null
        ? null
        : DateTime.parse(r['period_end'] as String).toLocal(),
    willRenew: r['will_renew'] as bool? ?? false,
  );
});


/// Yönetimin ana sayfa duyurusu (yoksa null).
typedef HomeBannerData = ({String id, String title, String body, String? link});

final homeBannerProvider = FutureProvider.autoDispose.family<HomeBannerData?, String>((ref, locale) async {
  final r = await ref.read(apiProvider).get<dynamic>('/announcements/banner', query: {'locale': locale});
  if (r is! Map<String, dynamic>) return null;
  return (id: r['id'] as String, title: r['title'] as String, body: r['body'] as String, link: r['link'] as String?);
});

/// Bu oturumda kapatılan duyuru bandı.
final closedBannerProvider = NotifierProvider<ClosedBanner, String?>(ClosedBanner.new);

class ClosedBanner extends Notifier<String?> {
  @override
  String? build() => null;
  void close(String id) => state = id;
}

// ---------------------------------------------------------------- Revizyon 7

/// İmleç (`cursor`) tabanlı liste durumu; yeni uçlar `{items, next_cursor}` döner.
class CursorState<T> {
  const CursorState({this.items = const [], this.cursor, this.loading = false, this.done = false, this.error});
  final List<T> items;
  final String? cursor;
  final bool loading;
  final bool done;
  final ApiException? error;
  bool get initialLoading => loading && items.isEmpty;
}

/// Ortak sonsuz liste mantığı: aynı anda tek istek, yenileme eski yanıtları yok sayar.
abstract class CursorController<T> extends Notifier<CursorState<T>> {
  String get path;
  Map<String, dynamic> get query => const {};
  T parse(Map<String, dynamic> j);
  String idOf(T item);

  int _gen = 0;
  bool _busy = false;

  @override
  CursorState<T> build() {
    Future.microtask(loadMore);
    return CursorState<T>(loading: true);
  }

  Future<void> refresh() async {
    _gen++;
    _busy = false;
    state = CursorState<T>(loading: true);
    await _load(null);
  }

  Future<void> loadMore() async {
    if (state.done || _busy) return;
    await _load(state.cursor);
  }

  Future<void> _load(String? cursor) async {
    final gen = _gen;
    _busy = true;
    state = CursorState<T>(items: state.items, cursor: state.cursor, loading: true);
    try {
      final res = await ref.read(apiProvider).get<Map<String, dynamic>>(path, query: {...query, 'cursor': ?cursor});
      if (!ref.mounted || gen != _gen) return;
      final next = res['next_cursor'] as String?;
      final seen = {for (final x in state.items) idOf(x)};
      final fresh = (res['items'] as List).map((e) => parse(e as Map<String, dynamic>)).where((x) => seen.add(idOf(x)));
      state = CursorState<T>(items: [...state.items, ...fresh], cursor: next, done: next == null);
    } catch (e) {
      if (!ref.mounted || gen != _gen) return;
      state = CursorState<T>(items: state.items, cursor: state.cursor, error: ApiException.from(e));
    } finally {
      if (ref.mounted && gen == _gen) _busy = false;
    }
  }
}

/// Fotoğraf listeleri (PhotoPage). Argüman: `critiques/requests` ya da `gear/photos?lens=…&sort=popular`.
final cursorPhotosProvider = NotifierProvider.autoDispose
    .family<CursorPhotos, CursorState<PhotoCard>, String>(CursorPhotos.new);

class CursorPhotos extends CursorController<PhotoCard> {
  CursorPhotos(this.key);
  final String key;
  late final Uri _uri = Uri.parse('/$key');
  @override
  String get path => _uri.path;
  @override
  Map<String, dynamic> get query => _uri.queryParameters;
  @override
  PhotoCard parse(Map<String, dynamic> j) => PhotoCard.fromJson(j);
  @override
  String idOf(PhotoCard item) => item.id;
}

// ---- Haftalık tema

/// Süren tema; yoksa null (API 404).
final currentThemeProvider = FutureProvider.autoDispose<WeeklyTheme?>((ref) async {
  try {
    return WeeklyTheme.fromJson(await ref.read(apiProvider).get<Map<String, dynamic>>('/themes/current'));
  } on ApiException catch (e) {
    if (e.status == 404) return null;
    rethrow;
  }
});

final themeProvider = FutureProvider.autoDispose.family<WeeklyTheme, String>((ref, id) async {
  return WeeklyTheme.fromJson(await ref.read(apiProvider).get<Map<String, dynamic>>('/themes/$id'));
});

/// Biten temalar (en yeni önce); "geçen hafta" kartı için.
final pastThemesProvider = FutureProvider.autoDispose<List<WeeklyTheme>>((ref) async {
  final r = await ref.read(apiProvider).get<Map<String, dynamic>>('/themes', query: {'status': 'past', 'limit': 5});
  return (r['items'] as List).map((e) => WeeklyTheme.fromJson(e as Map<String, dynamic>)).toList();
});

/// Argüman: (tema kimliği, sıralama top | new | following)
final themeEntriesProvider = NotifierProvider.autoDispose
    .family<ThemeEntries, CursorState<ThemeEntry>, (String, String)>(ThemeEntries.new);

class ThemeEntries extends CursorController<ThemeEntry> {
  ThemeEntries(this.arg);
  final (String, String) arg;
  @override
  String get path => '/themes/${arg.$1}/entries';
  @override
  Map<String, dynamic> get query => {'sort': arg.$2};
  @override
  ThemeEntry parse(Map<String, dynamic> j) => ThemeEntry.fromJson(j);
  @override
  String idOf(ThemeEntry item) => item.id;
}

final themeWinsProvider = FutureProvider.autoDispose.family<List<ThemeWin>, String>((ref, username) async {
  final r = await ref.read(apiProvider).get<List<dynamic>>('/users/$username/theme-wins');
  return r.map((e) => ThemeWin.fromJson(e as Map<String, dynamic>)).toList();
});

// ---- Eleştiri

final critiquesProvider = AsyncNotifierProvider.autoDispose
    .family<CritiquesController, CritiqueList, String>(CritiquesController.new);

class CritiquesController extends AsyncNotifier<CritiqueList> {
  CritiquesController(this.photoId);
  final String photoId;

  @override
  Future<CritiqueList> build() async =>
      CritiqueList.fromJson(await ref.read(apiProvider).get<Map<String, dynamic>>('/photos/$photoId/critiques'));

  /// "Faydalı" işareti; iyimser, hata olursa geri alınır.
  Future<void> toggleHelpful(Critique c) async {
    final before = state.asData?.value;
    if (before == null) return;
    final on = !c.helpfulByMe;
    state = AsyncData(before.withItems([for (final x in before.items) x.id == c.id ? x.withHelpful(on) : x]));
    try {
      final api = ref.read(apiProvider);
      on ? await api.post<dynamic>('/critiques/${c.id}/helpful') : await api.delete<dynamic>('/critiques/${c.id}/helpful');
    } catch (e) {
      if (ref.mounted) state = AsyncData(before);
      rethrow;
    }
  }

  Future<void> save(Map<String, dynamic> body) async {
    await ref.read(apiProvider).put<dynamic>('/photos/$photoId/critiques', body);
    _changed();
  }

  Future<void> deleteMine() async {
    await ref.read(apiProvider).delete<dynamic>('/photos/$photoId/critiques/me');
    _changed();
  }

  Future<void> remove(Critique c) async {
    await ref.read(apiProvider).delete<dynamic>('/critiques/${c.id}');
    _changed();
  }

  void _changed() {
    ref.invalidateSelf();
    ref.invalidate(photoProvider(photoId));
  }
}

// ---- Koleksiyonlar

final userCollectionsProvider = FutureProvider.autoDispose.family<List<CollectionCard>, String>((ref, username) async {
  final r = await ref.read(apiProvider).get<List<dynamic>>('/users/$username/collections');
  return r.map((e) => CollectionCard.fromJson(e as Map<String, dynamic>)).toList();
});

/// Kendi koleksiyonlarım; fotoğraf verilirse her biri için "bu kare içinde mi".
final myCollectionsProvider = FutureProvider.autoDispose.family<List<CollectionCard>, String?>((ref, photoId) async {
  final r = await ref.read(apiProvider).get<List<dynamic>>('/me/collections', query: {'photo_id': ?photoId});
  return r.map((e) => CollectionCard.fromJson(e as Map<String, dynamic>)).toList();
});

final collectionProvider = FutureProvider.autoDispose.family<PhotoCollection, String>((ref, id) async {
  return PhotoCollection.fromJson(await ref.read(apiProvider).get<Map<String, dynamic>>('/collections/$id'));
});

// ---- Topluluk etkinlikleri

final communityEventsProvider = FutureProvider.autoDispose
    .family<({List<EventCard> upcoming, List<EventCard> past}), String>((ref, slug) async {
      final r = await ref.read(apiProvider).get<Map<String, dynamic>>('/communities/$slug/events');
      List<EventCard> list(String k) =>
          ((r[k] as List?) ?? const []).map((e) => EventCard.fromJson(e as Map<String, dynamic>)).toList();
      return (upcoming: list('upcoming'), past: list('past'));
    });

final eventProvider = FutureProvider.autoDispose.family<CommunityEvent, String>((ref, id) async {
  return CommunityEvent.fromJson(await ref.read(apiProvider).get<Map<String, dynamic>>('/events/$id'));
});

final eventAttendeesProvider = FutureProvider.autoDispose.family<List<UserCard>, String>((ref, id) async {
  final r = await ref.read(apiProvider).get<List<dynamic>>('/events/$id/attendees');
  return r.map((e) => UserCard.fromJson(e as Map<String, dynamic>)).toList();
});

// ---- Çekim planları

/// Argüman: upcoming | past
final plansProvider = FutureProvider.autoDispose.family<List<ShootPlan>, String>((ref, scope) async {
  final r = await ref.read(apiProvider).get<Map<String, dynamic>>('/me/plans', query: {'scope': scope, 'limit': 100});
  return (r['items'] as List).map((e) => ShootPlan.fromJson(e as Map<String, dynamic>)).toList();
});

final planProvider = FutureProvider.autoDispose.family<ShootPlan, String>((ref, id) async {
  return ShootPlan.fromJson(await ref.read(apiProvider).get<Map<String, dynamic>>('/me/plans/$id'));
});

/// Takip ettiklerimin paylaştığı yaklaşan planlar.
final sharedPlansProvider = NotifierProvider.autoDispose<SharedPlans, CursorState<SharedPlan>>(SharedPlans.new);

class SharedPlans extends CursorController<SharedPlan> {
  @override
  String get path => '/plans/shared';
  @override
  Map<String, dynamic> get query => const {'limit': 30};
  @override
  SharedPlan parse(Map<String, dynamic> j) => SharedPlan.fromJson(j);
  @override
  String idOf(SharedPlan item) => item.id;
}

/// Paylaşılan planın ayrıntısı (sahibi ya da takipçisi görebilir).
final sharedPlanProvider = FutureProvider.autoDispose.family<SharedPlan, String>((ref, id) async {
  return SharedPlan.fromJson(await ref.read(apiProvider).get<Map<String, dynamic>>('/plans/$id'));
});

// ---- Ekipman keşfi

/// Argüman: (kamera, lens) — biri dolu.
final gearStatsProvider = FutureProvider.autoDispose.family<GearStats, (String?, String?)>((ref, arg) async {
  final (camera, lens) = arg;
  return GearStats.fromJson(
    await ref.read(apiProvider).get<Map<String, dynamic>>('/gear/stats', query: {'camera': ?camera, 'lens': ?lens}),
  );
});

// ---- Hava (Open-Meteo, doğrudan; anahtarsız)

/// Argüman: (enlem, boylam). Çevrimdışı ya da hata: null (ekranlar "tahmin yok" gösterir).
final forecastProvider = FutureProvider.autoDispose.family<Forecast?, (double, double)>((ref, arg) async {
  try {
    return await fetchForecast(arg.$1, arg.$2);
  } catch (_) {
    return null;
  }
});
