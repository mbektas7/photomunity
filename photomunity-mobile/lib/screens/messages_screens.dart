import 'dart:async';
import 'dart:io';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:geolocator/geolocator.dart';
import 'package:go_router/go_router.dart';
import 'package:image_picker/image_picker.dart';
import 'package:intl/intl.dart';

import '../core/api_client.dart';
import '../core/l10n.dart';
import '../core/models.dart';
import '../core/theme.dart';
import '../state/call_controller.dart';
import '../state/providers.dart';
import '../widgets/common.dart';
import '../widgets/design.dart';
import '../widgets/intro.dart';
import '../widgets/chat_extras.dart';
import '../widgets/community_widgets.dart' show pickMyPhoto;
import 'call_screen.dart';

part 'group_screens.dart';

/// Akış ekranının üst çubuğundaki mesaj simgesi ve okunmamış rozeti.
class MessagesButton extends ConsumerWidget {
  const MessagesButton({super.key, this.filled = false});

  /// Ana sayfa üst çubuğu: beyaz yuvarlak zemin.
  final bool filled;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = context.palette;
    final u = ref.watch(messageUnreadProvider).asData?.value;
    final count = (u?.inbox ?? 0) + (u?.requests ?? 0) + (u?.groups ?? 0) + (u?.groupInvites ?? 0);
    return IconButton(
      style: filled
          ? IconButton.styleFrom(
              backgroundColor: p.surface,
              fixedSize: const Size(44, 44),
              minimumSize: const Size(44, 44),
            )
          : null,
      tooltip: L10n.of(context)('messages.title'),
      onPressed: () => context.push('/messages'),
      icon: Badge(
        isLabelVisible: count > 0,
        backgroundColor: p.accent,
        textColor: p.accentInk,
        label: Text(count > 99 ? '99+' : '$count'),
        child: const Icon(LucideIcons.messageCircle),
      ),
    );
  }
}

/// Mesajlar: birebir sohbetler ve gruplar tek listede, son etkinliğe göre. En üstte bekleyen mesaj istekleri ve
/// grup davetleri için tek bir "İstekler" satırı. Eski `?tab=` bağlantıları: `requests` (ve davet bildirimi)
/// istekler ekranını, diğerleri listeyi açar.
class ConversationsScreen extends ConsumerWidget {
  const ConversationsScreen({super.key, this.tab});

  /// `requests`: istekler ekranı (mesaj istekleri + grup davetleri). `groups`/`inbox`: tek liste.
  final String? tab;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (tab == 'requests') return const _RequestsScreen();
    final t = L10n.of(context);
    final p = context.palette;
    return Scaffold(
      appBar: AppBar(
        title: Text(t('messages.title')),
        actions: [
          IconButton(
            tooltip: t('groups.new'),
            onPressed: () => context.push('/messages/groups/new'),
            icon: const Icon(LucideIcons.usersRound),
          ),
          const IntroButton(module: 'messages'),
          const SizedBox(width: 12),
        ],
      ),
      floatingActionButton: FloatingActionButton(
        tooltip: t('messages.new_message'),
        backgroundColor: p.accent,
        foregroundColor: p.accentInk,
        elevation: 0,
        focusElevation: 0,
        hoverElevation: 0,
        highlightElevation: 0,
        shape: const CircleBorder(),
        onPressed: () => context.push('/messages/new'),
        child: const Icon(LucideIcons.squarePen),
      ),
      body: const _InboxList(),
    );
  }
}

/// Listedeki bir satır: birebir sohbet ya da grup.
typedef _Thread = ({DateTime at, Conversation? c, ChatGroup? g});

class _InboxList extends ConsumerWidget {
  const _InboxList();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = L10n.of(context);
    final p = context.palette;
    final convs = ref.watch(conversationsProvider('inbox'));
    final groups = ref.watch(groupsProvider);
    Future<void> refresh() async {
      ref.invalidate(conversationsProvider);
      ref.invalidate(groupsProvider);
      ref.invalidate(groupInvitesProvider);
      ref.invalidate(messageUnreadProvider);
    }

    // İkisinden biri hata verse de diğeri gösterilir; ikisi de yoksa hata
    if (!convs.hasValue && !groups.hasValue) {
      final error = convs.error ?? groups.error;
      if (error != null) return ErrorView(error: error, onRetry: refresh);
      return const Center(child: CircularProgressIndicator());
    }
    final threads = <_Thread>[
      for (final c in convs.value ?? const <Conversation>[]) (at: c.lastMessageAt, c: c, g: null),
      for (final g in groups.value ?? const <ChatGroup>[]) (at: g.lastMessageAt, c: null, g: g),
    ]..sort((a, b) => b.at.compareTo(a.at));
    final stillLoading = !convs.hasValue || !groups.hasValue;
    return RefreshIndicator(
      onRefresh: refresh,
      child: ListView.separated(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.only(bottom: 96),
        itemCount: threads.length + 1 + (threads.isEmpty || stillLoading ? 1 : 0),
        separatorBuilder: (_, i) => i == 0 ? const SizedBox.shrink() : Divider(color: p.line, indent: 76, height: 1),
        itemBuilder: (context, i) {
          if (i == 0) return const _RequestsRow();
          i -= 1;
          if (i >= threads.length) {
            return stillLoading
                ? const Padding(padding: EdgeInsets.all(24), child: Center(child: CircularProgressIndicator()))
                : Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(t('messages.empty'), style: font(15, height: 1.5, color: p.inkMuted)),
                  );
          }
          final th = threads[i];
          return th.g != null ? _GroupTile(g: th.g!) : _ConversationTile(c: th.c!);
        },
      ),
    );
  }
}

/// Listenin üstünde: bekleyen mesaj istekleri ve grup davetleri (yoksa görünmez). Dokununca istekler ekranı.
class _RequestsRow extends ConsumerWidget {
  const _RequestsRow();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final reqs = ref.watch(conversationsProvider('requests')).value ?? const <Conversation>[];
    final invites = ref.watch(groupInvitesProvider).value ?? const <ChatGroup>[];
    if (reqs.isEmpty && invites.isEmpty) return const SizedBox.shrink();
    final t = L10n.of(context);
    final p = context.palette;
    final parts = [
      if (reqs.isNotEmpty) t('messages.requests_count', {'count': reqs.length}),
      if (invites.isNotEmpty) t('messages.invites_count', {'count': invites.length}),
    ];
    final faces = <Widget>[
      for (final c in reqs.take(2)) Avatar(name: c.other.displayName, url: c.other.avatarUrl, size: 36),
      for (final g in invites.take(2)) GroupAvatar(group: g, size: 36),
    ].take(2).toList();
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 6),
      child: Material(
        color: p.surface,
        borderRadius: BorderRadius.circular(20),
        child: InkWell(
          borderRadius: BorderRadius.circular(20),
          onTap: () => context.push('/messages?tab=requests'),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 10, 12),
            child: Row(
              children: [
                SizedBox(
                  width: faces.length > 1 ? 64 : 40,
                  height: 40,
                  child: Stack(
                    children: [
                      for (final (i, f) in faces.indexed)
                        Positioned(
                          left: i * 24.0,
                          top: 2,
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(14),
                              border: Border.all(color: p.surface, width: 2),
                            ),
                            child: f,
                          ),
                        ),
                    ],
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(t('messages.requests_title'), style: font(15, weight: 700, color: p.ink)),
                      Text(
                        parts.join(' · '),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: font(13, color: p.inkMuted),
                      ),
                    ],
                  ),
                ),
                Badge(
                  backgroundColor: p.accent,
                  textColor: p.accentInk,
                  label: Text('${reqs.length + invites.length}'),
                ),
                const SizedBox(width: 6),
                Icon(LucideIcons.chevronRight, size: 20, color: p.inkSubtle),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Birebir sohbet satırı.
class _ConversationTile extends ConsumerWidget {
  const _ConversationTile({required this.c});
  final Conversation c;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = L10n.of(context);
    final p = context.palette;
    final me = ref.watch(authProvider).value;
    final m = c.lastMessage;
    final preview = m == null ? '' : messagePreview(t, m, me?.id);
    return ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      onTap: () => context.push('/messages/${c.id}'),
      leading: Avatar(name: c.other.displayName, url: c.other.avatarUrl, size: 48),
      title: Row(
        children: [
          Expanded(
            child: Text(
              c.other.displayName,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: font(15.5, weight: c.unread > 0 ? 700 : 500, color: p.ink),
            ),
          ),
          Text(relativeTime(c.lastMessageAt, t.locale.languageCode), style: font(12, color: p.inkMuted)),
        ],
      ),
      subtitle: Row(
        children: [
          Expanded(
            child: Text(
              '${c.status == 'request' && !c.isRequestToMe ? '${t('messages.pending')} · ' : ''}$preview',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: font(13.5, color: c.unread > 0 ? p.ink : p.inkMuted),
            ),
          ),
          if (c.unread > 0) Badge(backgroundColor: p.accent, textColor: p.accentInk, label: Text('${c.unread}')),
        ],
      ),
    );
  }
}

/// Grup satırı: grup fotoğrafı/baş harfler ve köşede grup simgesi, üye sayısı, sessiz simgesi,
/// "Ayşe: …" önizlemesi.
class _GroupTile extends ConsumerWidget {
  const _GroupTile({required this.g});
  final ChatGroup g;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = L10n.of(context);
    final p = context.palette;
    final me = ref.watch(authProvider).value;
    return ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      onTap: () => context.push('/messages/groups/${g.id}'),
      leading: Semantics(
        label: t('messages.group'),
        child: SizedBox(
          width: 48,
          height: 48,
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              GroupAvatar(group: g),
              Positioned(
                right: -3,
                bottom: -3,
                child: Container(
                  width: 20,
                  height: 20,
                  decoration: BoxDecoration(
                    color: p.ink,
                    shape: BoxShape.circle,
                    border: Border.all(color: p.bg, width: 2),
                  ),
                  child: Icon(LucideIcons.usersRound, size: 10, color: p.bg),
                ),
              ),
            ],
          ),
        ),
      ),
      title: Row(
        children: [
          Expanded(
            child: Row(
              children: [
                Flexible(
                  child: Text(
                    g.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: font(15.5, weight: g.unread > 0 ? 700 : 500, color: p.ink),
                  ),
                ),
                const SizedBox(width: 6),
                Icon(LucideIcons.usersRound, size: 13, color: p.inkSubtle),
                const SizedBox(width: 2),
                Text('${g.memberCount}', style: font(12, weight: 600, color: p.inkSubtle, tabular: true)),
                if (g.muted) ...[
                  const SizedBox(width: 6),
                  Icon(LucideIcons.bellOff, size: 13, color: p.inkSubtle),
                ],
                const SizedBox(width: 8),
              ],
            ),
          ),
          Text(relativeTime(g.lastMessageAt, t.locale.languageCode), style: font(12, color: p.inkMuted)),
        ],
      ),
      subtitle: Row(
        children: [
          Expanded(
            child: Text(
              g.lastMessage == null
                  ? t('groups.members_count', {'count': g.memberCount})
                  : messagePreview(t, g.lastMessage!, me?.id, group: true),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: font(13.5, color: g.unread > 0 ? p.ink : p.inkMuted),
            ),
          ),
          if (g.unread > 0) Badge(backgroundColor: p.accent, textColor: p.accentInk, label: Text('${g.unread}')),
        ],
      ),
    );
  }
}

/// İstekler: grup davetleri (Kabul et / Reddet) ve mesaj istekleri.
class _RequestsScreen extends ConsumerWidget {
  const _RequestsScreen();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = L10n.of(context);
    final p = context.palette;
    final reqs = ref.watch(conversationsProvider('requests'));
    final invites = ref.watch(groupInvitesProvider);
    Future<void> refresh() async {
      ref.invalidate(conversationsProvider('requests'));
      ref.invalidate(groupInvitesProvider);
      ref.invalidate(messageUnreadProvider);
    }

    Widget header(String text) => Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 6),
      child: Text(text, style: font(14, weight: 700, color: p.inkMuted)),
    );
    final inv = invites.value ?? const <ChatGroup>[];
    final rq = reqs.value ?? const <Conversation>[];
    final loading = !reqs.hasValue || !invites.hasValue;
    final error = reqs.error ?? invites.error;
    return Scaffold(
      appBar: AppBar(title: Text(t('messages.requests_title'))),
      body: RefreshIndicator(
        onRefresh: refresh,
        child: ListView(
          physics: const AlwaysScrollableScrollPhysics(),
          padding: const EdgeInsets.only(bottom: 32),
          children: [
            if (inv.isNotEmpty) ...[
              header(t('messages.group_invites')),
              for (final g in inv) _InviteCard(g: g),
            ],
            if (rq.isNotEmpty) ...[
              header(t('messages.message_requests')),
              for (final c in rq) _ConversationTile(c: c),
            ],
            if (inv.isEmpty && rq.isEmpty)
              if (loading)
                const Padding(padding: EdgeInsets.all(32), child: Center(child: CircularProgressIndicator()))
              else if (error != null)
                ErrorView(error: error, onRetry: refresh)
              else
                Padding(
                  padding: const EdgeInsets.all(24),
                  child: Text(t('messages.requests_empty'), style: font(15, height: 1.5, color: p.inkMuted)),
                ),
          ],
        ),
      ),
    );
  }
}

/// Yeni mesaj: kişi ara, seç → sohbet (varsa mevcut sohbete yönlenir).
class NewMessageScreen extends ConsumerStatefulWidget {
  const NewMessageScreen({super.key});

  @override
  ConsumerState<NewMessageScreen> createState() => _NewMessageScreenState();
}

class _NewMessageScreenState extends ConsumerState<NewMessageScreen> {
  String _query = '';
  Timer? _debounce;

  @override
  void dispose() {
    _debounce?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = L10n.of(context);
    final p = context.palette;
    final me = ref.watch(authProvider).value;
    final res = ref.watch(userSearchProvider(_query));
    return Scaffold(
      appBar: AppBar(title: Text(t('messages.new_message'))),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 32),
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        children: [
          Text(t('messages.new_message_hint'), style: font(14, color: p.inkMuted)),
          const SizedBox(height: 10),
          TextField(
            autofocus: true,
            textInputAction: TextInputAction.search,
            decoration: InputDecoration(
              prefixIcon: const Icon(LucideIcons.search, size: 20),
              hintText: t('messages.search_people'),
            ),
            onChanged: (v) {
              _debounce?.cancel();
              _debounce = Timer(const Duration(milliseconds: 300), () {
                if (mounted) setState(() => _query = v.trim());
              });
            },
          ),
          const SizedBox(height: 6),
          switch (res) {
            AsyncData(:final value) => Column(
              children: [
                if (_query.isNotEmpty && value.where((u) => u.id != me?.id).isEmpty)
                  Padding(
                    padding: const EdgeInsets.all(12),
                    child: Text(t('groups.no_people'), style: font(14, color: p.inkMuted)),
                  ),
                for (final u in value)
                  if (u.id != me?.id)
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      onTap: () => context.pushReplacement('/messages/new/${u.username}'),
                      leading: Avatar(name: u.displayName, url: u.avatarUrl, size: 40),
                      title: Text(u.displayName, maxLines: 1, overflow: TextOverflow.ellipsis, style: font(15, weight: 600, color: p.ink)),
                      subtitle: Text('@${u.username}', style: font(13, color: p.inkMuted)),
                    ),
              ],
            ),
            AsyncError(:final error) => Padding(
              padding: const EdgeInsets.all(12),
              child: Text(errorText(context, error), style: font(14, color: p.danger)),
            ),
            _ => const Padding(padding: EdgeInsets.all(16), child: Center(child: CircularProgressIndicator())),
          },
        ],
      ),
    );
  }
}

/// Listede son mesajın önizlemesi ("Sen: …", "📷 Fotoğraf", grupta "Ayşe: …" ya da sistem metni).
String messagePreview(L10n t, ChatMessage m, String? meId, {bool group = false}) {
  if (m.isSystem) return systemText(t, m, meId);
  final who = m.senderId == meId
      ? '${t('messages.you')}: '
      : group && m.sender != null
      ? '${m.sender!.displayName}: '
      : '';
  final what =
      m.body ??
      (m.photo != null || m.image != null
          ? '📷 ${t('messages.photo')}'
          : m.gif != null
          ? 'GIF'
          : m.location != null
          ? '📍 ${t('messages.location')}'
          : t('messages.removed'));
  return '$who$what';
}

/// Sohbet ekranı. [conversationId] yoksa [username] ile yeni sohbet: ilk mesaj gönderilince oluşturulur.
/// [groupId] verilirse grup sohbeti: aynı baloncuklar ve yazma alanı, başkalarının mesajında gönderen adı/avatarı,
/// ortada sistem mesajları.
class ChatScreen extends ConsumerStatefulWidget {
  const ChatScreen({super.key, this.conversationId, this.username, this.initialText, this.groupId});
  final String? conversationId;
  final String? username;
  final String? groupId;

  /// Yazma kutusuna önceden konan metin (ör. "Lisans iste").
  final String? initialText;

  @override
  ConsumerState<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends ConsumerState<ChatScreen> {
  late final _text = TextEditingController(text: widget.initialText);
  final _scroll = ScrollController();
  bool _sending = false;
  bool _uploading = false;
  bool _gifOpen = false;
  ChatMessage? _replyTo; // alıntıyla cevaplanan mesaj
  // Düzenleme modu: düzenlenen mesaj ve düzenlemeye başlamadan önceki taslak (iptalde geri gelir)
  ChatMessage? _editing;
  TextEditingValue? _draftBeforeEdit;
  final _focus = FocusNode();
  String? _lastReadFor;
  // Çoklu seçim (herkesten silme): yalnız kendi mesajlarım seçilebilir
  bool _selecting = false;
  final _selected = <String>{};

  // Mesaja gitme (alıntı, sabit şerit, "sabitledi" satırı): her mesaj satırının anahtarı ve kısa vurgu
  final _rowKeys = <String, GlobalKey>{};
  GlobalKey _rowKey(String id) => _rowKeys.putIfAbsent(id, GlobalKey.new);
  String? _flashId;
  Timer? _flashTimer;
  var _jumping = false;

  /// Sonucu bilinmeyen gönderimler (yanıt gelmedi): yeniden denemeden önce sunucuda olup olmadığına bakılır.
  final _uncertain = <String>{};

  /// Mesaj önbelleği anahtarı: birebirde sohbet kimliği, grupta `g:<grup>`.
  String? get _key => widget.groupId != null ? 'g:${widget.groupId}' : widget.conversationId;
  bool get _isGroup => widget.groupId != null;

  /// Grup ekranı açıkken (gerçek zamanlı "gruptan çıkarıldın" olayını grup bilgisi ekranı da bilsin).
  static final openGroups = <String>{};

  @override
  void initState() {
    super.initState();
    if (widget.groupId != null) openGroups.add(widget.groupId!);
    _scroll.addListener(() {
      // Liste ters çevrili: en üste yaklaşınca eski mesajları yükle
      final cid = _key;
      if (cid != null && _scroll.position.pixels > _scroll.position.maxScrollExtent - 300) {
        ref.read(messagesProvider(cid).notifier).loadOlder();
      }
    });
    _maybeRedirectToExisting();
    _focus.addListener(() {
      if (_focus.hasFocus) _checkClipboard();
    });
    _life = AppLifecycleListener(onResume: _checkClipboard);
    _checkClipboard();
  }

  AppLifecycleListener? _life;

  Future<void> _maybeRedirectToExisting() async {
    final u = widget.username;
    if (widget.conversationId != null || u == null) return;
    try {
      final res = await ref.read(apiProvider).get<Map<String, dynamic>?>('/conversations/with/$u');
      if (res != null && mounted) {
        context.pushReplacement('/messages/${res['id']}');
      }
    } catch (_) {}
  }

  @override
  void dispose() {
    if (widget.groupId != null) openGroups.remove(widget.groupId);
    _life?.dispose();
    _flashTimer?.cancel();
    _text.dispose();
    _scroll.dispose();
    _focus.dispose();
    super.dispose();
  }

  /// Gönderim/silme sonrası listeleri ve sayaçları tazeler.
  void _afterChange(String key) {
    if (_isGroup) {
      ref.invalidate(groupsProvider);
      ref.invalidate(groupProvider(widget.groupId!));
    } else {
      ref.invalidate(conversationsProvider);
      ref.invalidate(conversationProvider(key));
    }
  }

  /// Metin ve GIF: anında sohbete düşer, istek arka planda gider (Instagram gibi).
  /// Gidemezse baloncukta "Gönderilemedi · Tekrar dene" görünür.
  void _sendInstant(String cid, Map<String, dynamic> payload, {GifItem? gif}) {
    final me = ref.read(authProvider).asData?.value;
    if (me == null) return;
    final reply = _replyTo;
    if (reply != null) payload = {...payload, 'reply_to_id': reply.id};
    final local = ChatMessage.pending(
      id: 'local-${DateTime.now().microsecondsSinceEpoch}',
      conversationId: _isGroup ? null : cid,
      groupId: widget.groupId,
      senderId: me.id,
      payload: payload,
      body: payload['body'] as String?,
      gif: gif,
      replyTo: _quoteOf(reply),
    );
    if (payload.containsKey('body')) _text.clear();
    setState(() => _replyTo = null);
    ref.read(messagesProvider(cid).notifier).addLocal(local);
    _scrollToBottom();
    _deliver(cid, local);
  }

  static MessageQuote? _quoteOf(ChatMessage? reply) => reply == null
      ? null
      : MessageQuote(
          id: reply.id,
          senderId: reply.senderId,
          kind: reply.body != null
              ? 'text'
              : reply.gif != null
              ? 'gif'
              : reply.image != null || reply.localImage != null
              ? 'image'
              : reply.photo != null
              ? 'photo'
              : 'location',
          preview: reply.body,
        );

  /// Kendi gönderdiğim mesaj görünsün: yukarı kaydırılmışsa en alta dön.
  void _scrollToBottom() {
    if (_scroll.hasClients && _scroll.position.pixels > 0) {
      _scroll.animateTo(0, duration: const Duration(milliseconds: 250), curve: Curves.easeOut);
    }
  }

  /// Yerel mesajı gönderir. Görselse önce depolamaya yüklenir (ilerleme baloncukta), sonra mesaj gider.
  /// Yanıt gelmeden WebSocket yankısı düşerse yerel kopya onunla değişir (bkz. [ChatMessage.isEchoedBy]);
  /// yanıt hiç gelmezse (zaman aşımı) gönderim "belirsiz" sayılır ve tekrar denemeden önce sunucuya bakılır.
  Future<void> _deliver(String cid, ChatMessage local) async {
    final ctrl = ref.read(messagesProvider(cid).notifier);
    final api = ref.read(apiProvider);
    var payload = local.payload ?? const <String, dynamic>{};
    final img = local.localImage;
    var posted = false;
    try {
      if (img != null && !payload.containsKey('image_key')) {
        var last = -1.0;
        final key = await uploadImageBytes(
          ref,
          PreparedImage(img.bytes, img.mime, img.width, img.height),
          'message',
          onProgress: (v) {
            if (v - last < 0.04 && v < 1) return;
            last = v;
            ctrl.updateLocal(local.id, (x) => x.withLocalImage(img.withProgress(v)));
          },
        );
        if (key == null) throw ApiException(0, 'upload_failed', '');
        payload = {...payload, 'image_key': key};
        ctrl.updateLocal(local.id, (x) => x.withPayload(payload).withLocalImage(img.withProgress(null)));
      }
      posted = true;
      // Görselli mesajda sunucu görseli işleyip denetler: yanıt için daha uzun beklenir
      final m = await api.post<Map<String, dynamic>>(
        '${threadPath(cid)}/messages',
        payload,
        img != null ? const Duration(seconds: 90) : null,
      );
      _uncertain.remove(local.id);
      ctrl.resolveLocal(local.id, ChatMessage.fromJson(m));
      if (mounted) _afterChange(cid);
    } catch (e) {
      final err = ApiException.from(e);
      if (err.code == 'message_profanity') return _rejectProfanity(cid, local);
      // Görsel anahtarı kullanılmış: büyük olasılıkla önceki deneme ulaştı. Sunucuya bak; yoksa yeniden yüklensin.
      if (err.code == 'storage_missing' || err.code == 'invalid_key') {
        if (await ctrl.settleLocal(local.id)) {
          _uncertain.remove(local.id);
          if (mounted) _afterChange(cid);
          return;
        }
        final rest = {...payload}..remove('image_key');
        ctrl.updateLocal(local.id, (x) => x.withPayload(rest).withLocalImage((x.localImage ?? img!).withProgress(0)));
      }
      if (posted && err.status == 0) _uncertain.add(local.id);
      ctrl.setLocalState(local.id, 'failed');
      // Sınır ya da engel gibi kalıcı hatalarda sebebi göster; ağ hatası baloncuktan anlaşılır
      if (!mounted) return;
      if (err.status >= 400 && err.status < 500) {
        toast(context, errorText(context, err));
      } else if (err.code == 'upload_failed') {
        toast(context, L10n.of(context)('messages.upload_failed'));
      }
    }
  }

  /// Küfür/hakaret engeli: bekleyen baloncuk kalkar ("tekrar dene" anlamsız), metin düzeltilsin diye
  /// yazma kutusuna geri konur, alıntı varsa geri gelir.
  void _rejectProfanity(String cid, ChatMessage local) {
    ref.read(messagesProvider(cid).notifier).removeLocal(local.id);
    if (!mounted) return;
    final body = local.body;
    if (body != null && _text.text.trim().isEmpty) {
      _text.value = TextEditingValue(text: body, selection: TextSelection.collapsed(offset: body.length));
    }
    final q = local.replyTo;
    if (q != null && _replyTo == null) {
      final orig = ref.read(messagesProvider(cid)).items.where((x) => x.id == q.id).firstOrNull;
      if (orig != null) setState(() => _replyTo = orig);
    }
    _focus.requestFocus();
    toast(context, L10n.of(context)('messages.profanity'));
  }

  String _errText(Object e) => ApiException.from(e).code == 'message_profanity'
      ? L10n.of(context)('messages.profanity')
      : errorText(context, e);

  /// Gidemeyen mesaja dokununca: tekrar dene ya da sil.
  Future<void> _failedMenu(String cid, ChatMessage m) async {
    final t = L10n.of(context);
    final choice = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (c) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(LucideIcons.rotateCw),
              title: Text(t('common.retry')),
              onTap: () => Navigator.pop(c, 'retry'),
            ),
            ListTile(
              leading: Icon(LucideIcons.trash2, color: context.palette.danger),
              title: Text(t('messages.failed_delete'), style: TextStyle(color: context.palette.danger)),
              onTap: () => Navigator.pop(c, 'delete'),
            ),
          ],
        ),
      ),
    );
    if (!mounted || choice == null) return;
    final ctrl = ref.read(messagesProvider(cid).notifier);
    if (choice == 'delete') {
      _uncertain.remove(m.id);
      return ctrl.removeLocal(m.id);
    }
    ctrl.setLocalState(m.id, 'sending');
    // Önceki deneme sunucuya ulaşmış olabilir: önce bak, varsa yeniden gönderme (çift mesaj olmasın)
    if (_uncertain.remove(m.id) && await ctrl.settleLocal(m.id)) {
      if (mounted) _afterChange(cid);
      return;
    }
    final current = ref.read(messagesProvider(cid)).items.where((x) => x.id == m.id).firstOrNull;
    if (current != null) _deliver(cid, current);
  }

  Future<void> _send(Map<String, dynamic> payload, {GifItem? gif}) async {
    final cid0 = _key;
    if (cid0 != null && (payload.containsKey('body') || gif != null)) {
      return _sendInstant(cid0, payload, gif: gif);
    }
    // Çift dokunma ya da klavyenin gönder tuşu aynı mesajı iki kez göndermesin
    if (_sending) return;
    final draft = _text.text;
    final isText = payload.containsKey('body');
    setState(() => _sending = true);
    // Metin hemen temizlenir; hata olursa geri konur
    if (isText) _text.clear();
    final api = ref.read(apiProvider);
    final reply = _replyTo;
    if (reply != null) payload = {...payload, 'reply_to_id': reply.id};
    try {
      final cid = _key;
      if (cid == null) {
        final c = await api.post<Map<String, dynamic>>('/conversations', {'username': widget.username, ...payload});
        ref.invalidate(conversationsProvider);
        if (mounted) context.pushReplacement('/messages/${c['id']}');
        return;
      }
      final m = await api.post<Map<String, dynamic>>('${threadPath(cid)}/messages', payload);
      ref.read(messagesProvider(cid).notifier).receive(ChatMessage.fromJson(m));
      _afterChange(cid);
      if (mounted && _replyTo?.id == reply?.id) setState(() => _replyTo = null);
    } catch (e) {
      if (isText && _text.text.isEmpty) _text.text = draft;
      if (mounted) toast(context, _errText(e));
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  Future<void> _attach() async {
    setState(() => _gifOpen = false);
    final choice = await showAttachSheet(context);
    if (!mounted || choice == null) return;
    switch (choice) {
      case 'camera':
        await _sendImage(ImageSource.camera);
      case 'gallery':
        await _sendImage(ImageSource.gallery);
      case 'mine':
        await _sharePhoto();
      case 'location':
        await _shareLocation();
    }
  }

  /// Galeri/kamera: seçilen görsel hemen sohbete düşer (yerel önizleme, yükleme ilerlemesi), arka planda gider.
  Future<void> _sendImage(ImageSource source) async {
    XFile? picked;
    try {
      picked = await pickChatImage(source);
    } catch (e) {
      if (mounted) toast(context, errorText(context, e));
      return;
    }
    if (picked == null || !mounted) return;
    await _sendImageBytes(await picked.readAsBytes(), flatten: false);
  }

  /// Panoda görsel var mı (uzun basma menüsü için; içerik okunmaz).
  bool _clipboardImage = false;

  Future<void> _checkClipboard() async {
    final has = await ClipboardImage.available();
    if (mounted && has != _clipboardImage) setState(() => _clipboardImage = has);
  }

  Future<void> _pastePhoto() async {
    final bytes = await ClipboardImage.read();
    if (!mounted) return;
    if (bytes == null || bytes.isEmpty) {
      toast(context, L10n.of(context)('messages.paste_empty'));
      return;
    }
    await _sendImageBytes(bytes);
  }

  /// Görseli gönderir (galeri, kamera, yapıştırma, klavyeden ekleme). Yapıştırılan/klavyeden gelen saydam
  /// çıkartmalar beyaz zemine oturtulur ([flatten]).
  Future<void> _sendImageBytes(Uint8List bytes, {bool flatten = true}) async {
    final t = L10n.of(context);
    final prepared = await prepareChatImage(bytes, flatten: flatten);
    if (!mounted) return;
    if (prepared == null) return toast(context, t('messages.image_unsupported'));
    final cid = _key;
    final me = ref.read(authProvider).value;
    if (cid == null || me == null) return _sendImageNewChat(prepared);
    final reply = _replyTo;
    final local = ChatMessage.pending(
      id: 'local-${DateTime.now().microsecondsSinceEpoch}',
      conversationId: _isGroup ? null : cid,
      groupId: widget.groupId,
      senderId: me.id,
      payload: {if (reply != null) 'reply_to_id': reply.id},
      localImage: prepared.toLocal(),
      replyTo: _quoteOf(reply),
    );
    setState(() {
      _replyTo = null;
      _gifOpen = false;
    });
    ref.read(messagesProvider(cid).notifier).addLocal(local);
    _scrollToBottom();
    await _deliver(cid, local);
  }

  /// Testler için: yapıştırma/klavye yolu (görsel seçiciye gerek kalmadan).
  @visibleForTesting
  Future<void> Function(Uint8List) get debugSendImageBytes => _sendImageBytes;

  /// Henüz sohbet yok (ilk mesaj görsel): yükle, sonra sohbeti bu mesajla başlat.
  Future<void> _sendImageNewChat(PreparedImage image) async {
    if (_uploading) return;
    setState(() => _uploading = true);
    try {
      final key = await uploadImageBytes(ref, image, 'message');
      if (key != null) await _send({'image_key': key});
    } catch (e) {
      if (mounted) toast(context, errorText(context, e));
    } finally {
      if (mounted) setState(() => _uploading = false);
    }
  }

  void _toggleGifs() {
    if (_gifOpen) {
      setState(() => _gifOpen = false);
      _focus.requestFocus();
    } else {
      _focus.unfocus();
      setState(() => _gifOpen = true);
    }
  }

  Future<void> _messageMenu(
    ChatMessage m,
    String? meId,
    String Function(String) nameOf, {
    bool canPin = false,
    String? pinnedId,
  }) async {
    final mine = m.senderId == meId;
    final myReaction = m.reactions.where((r) => r.userId == meId).firstOrNull?.emoji;
    final action = await showMessageMenu(
      context,
      preview: ConstrainedBox(
        constraints: const BoxConstraints(maxHeight: 320),
        child: SingleChildScrollView(
          physics: const NeverScrollableScrollPhysics(),
          child: _Bubble(m: m, mine: mine, meId: meId, nameOf: nameOf, compact: true),
        ),
      ),
      mine: mine,
      canCopy: m.body != null,
      myReaction: myReaction,
      canDelete: mine,
      canEdit: m.canEdit(meId),
      canPin: canPin,
      pinned: pinnedId == m.id,
    );
    if (!mounted || action == null) return;
    if (action.startsWith('react:')) {
      await _react(m, action.substring(6), meId);
    } else if (action == 'reply') {
      _startReply(m);
    } else if (action == 'edit') {
      _startEdit(m, meId);
    } else if (action == 'pin' || action == 'unpin') {
      await _setPin(action == 'pin' ? m.id : null);
    } else if (action == 'copy') {
      await copyText(context, m.body!);
    } else if (action == 'report') {
      await reportContent(context, ref, 'message', m.id);
    } else if (action == 'select') {
      _startSelection(m);
    } else if (action == 'delete') {
      await _deleteMessages(m.threadKey, [m]);
    }
  }

  /// Sabitler ([messageId]) ya da sabitlemeyi kaldırır (null). Şerit sunucunun yanıtıyla güncellenir.
  Future<void> _setPin(String? messageId) async {
    final key = _key;
    if (key == null) return;
    try {
      await ref.read(pinnedProvider(key).notifier).pin(messageId);
      HapticFeedback.selectionClick();
      if (mounted) _afterChange(key);
    } catch (e) {
      if (mounted) toast(context, errorText(context, e));
    }
  }

  /// Sabit şeridin X'i: onaydan sonra sabitlemeyi kaldırır.
  Future<void> _confirmUnpin() async {
    final t = L10n.of(context);
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(t('messages.unpin_confirm')),
        content: Text(t('messages.unpin_hint')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: Text(t('common.cancel'))),
          TextButton(onPressed: () => Navigator.pop(c, true), child: Text(t('messages.unpin'))),
        ],
      ),
    );
    if (ok == true && mounted) await _setPin(null);
  }

  /// Mesaja git: bellekte yoksa eski sayfalar yüklenir (en çok 20 sayfa); bulunamazsa ya da silindiyse bildirilir.
  Future<void> _jumpTo(String id) async {
    final key = _key;
    if (key == null || _jumping) return;
    final t = L10n.of(context);
    _jumping = true;
    try {
      final found = await ref.read(messagesProvider(key).notifier).loadUntil(id);
      if (!mounted) return;
      if (!found) return toast(context, t('messages.not_available'));
      await WidgetsBinding.instance.endOfFrame;
      if (mounted) await _scrollToLoaded(key, id);
    } finally {
      _jumping = false;
    }
  }

  /// Bellekteki mesaja kaydırır. Liste tembel (yalnız görünen satırlar kurulur), ters çevrili ve satır
  /// yükseklikleri farklı: hedef satır kurulana dek o yöne (uzaklığa göre) ekran ekran ilerlenir, kurulunca
  /// [Scrollable.ensureVisible] ile tam yerine getirilip kısa süre vurgulanır.
  Future<void> _scrollToLoaded(String key, String id) async {
    for (var step = 0; step < 120 && mounted; step++) {
      final ctx = _rowKeys[id]?.currentContext;
      if (ctx != null && ctx.mounted) {
        await Scrollable.ensureVisible(
          ctx,
          alignment: 0.4,
          duration: const Duration(milliseconds: 300),
          curve: Curves.easeOutCubic,
        );
        if (mounted) _flash(id);
        return;
      }
      if (!_scroll.hasClients) return;
      final items = ref.read(messagesProvider(key)).items;
      final target = items.indexWhere((m) => m.id == id);
      if (target < 0) {
        if (mounted) toast(context, L10n.of(context)('messages.not_available'));
        return;
      }
      var lo = items.length, hi = -1;
      for (var i = 0; i < items.length; i++) {
        if (_rowKeys[items[i].id]?.currentContext != null) {
          if (i < lo) lo = i;
          if (i > hi) hi = i;
        }
      }
      // Ters liste: eski mesajlar yukarıda, kaydırma değeri büyüdükçe
      final older = hi < 0 || target < lo;
      final rows = hi < 0 ? 8 : (older ? lo - target : target - hi);
      final screens = (rows / 8).clamp(0.6, 5.0);
      final pos = _scroll.position;
      final next = (pos.pixels + pos.viewportDimension * screens * (older ? 1 : -1))
          .clamp(pos.minScrollExtent, pos.maxScrollExtent);
      if (next == pos.pixels) {
        // Uçtayız ama satır kurulmadı: liste uzayana (eski sayfa eklenene) dek bir kare bekle
        await WidgetsBinding.instance.endOfFrame;
        if (step > 3 && _rowKeys[id]?.currentContext == null && _scroll.position.pixels == pos.pixels) break;
        continue;
      }
      _scroll.jumpTo(next);
      await WidgetsBinding.instance.endOfFrame;
    }
  }

  /// Mesajın zeminini ~1,2 sn vurgular.
  void _flash(String id) {
    _flashTimer?.cancel();
    setState(() => _flashId = id);
    _flashTimer = Timer(const Duration(milliseconds: 1200), () {
      if (mounted) setState(() => _flashId = null);
    });
  }

  /// Alıntıya dokununca: silinmişse bildir, değilse mesaja git.
  void _openQuote(MessageQuote q) {
    if (q.deleted) return toast(context, L10n.of(context)('messages.not_available'));
    _jumpTo(q.id);
  }

  /// Seçilebilir: kendi mesajım ve şu an gönderilmiyor (gidemeyenler yerelden silinir).
  bool _canSelect(ChatMessage m, String? meId) => m.senderId == meId && m.sendState != 'sending' && !m.isSystem;

  void _startSelection(ChatMessage m) {
    HapticFeedback.selectionClick();
    _focus.unfocus();
    setState(() {
      _selecting = true;
      _gifOpen = false;
      _selected
        ..clear()
        ..add(m.id);
    });
  }

  void _toggleSelected(ChatMessage m) {
    HapticFeedback.selectionClick();
    setState(() {
      if (!_selected.remove(m.id)) _selected.add(m.id);
      if (_selected.isEmpty) _selecting = false;
    });
  }

  void _exitSelection() => setState(() {
    _selecting = false;
    _selected.clear();
  });

  Future<bool> _confirmDelete(int n) async {
    final t = L10n.of(context);
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(n == 1 ? t('messages.delete_confirm_one') : t('messages.delete_confirm_many', {'count': n})),
        content: Text(t(n == 1 ? 'messages.delete_hint_one' : 'messages.delete_hint_many')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c, false), child: Text(t('common.cancel'))),
          TextButton(
            style: TextButton.styleFrom(foregroundColor: c.palette.danger),
            onPressed: () => Navigator.pop(c, true),
            child: Text(t('messages.delete')),
          ),
        ],
      ),
    );
    return ok == true;
  }

  /// Herkesten sil (onaydan sonra). İyimser: hemen kaybolur, hata olursa geri gelir.
  Future<void> _deleteMessages(String cid, List<ChatMessage> msgs) async {
    if (msgs.isEmpty || !await _confirmDelete(msgs.length) || !mounted) return;
    HapticFeedback.mediumImpact();
    final ids = {for (final m in msgs) m.id};
    setState(() {
      _selecting = false;
      _selected.clear();
      if (ids.contains(_replyTo?.id)) _replyTo = null;
    });
    if (ids.contains(_editing?.id)) _cancelEdit();
    try {
      await ref.read(messagesProvider(cid).notifier).deleteForEveryone(msgs);
    } catch (e) {
      if (mounted) toast(context, L10n.of(context)('messages.delete_failed'));
    }
    if (!mounted) return;
    _afterChange(cid);
  }

  /// Seçim modunun üst çubuğu: "N seçildi", kapat ve sil.
  PreferredSizeWidget _selectionBar(String? key, List<ChatMessage> selected) {
    final t = L10n.of(context);
    final p = context.palette;
    return AppBar(
      backgroundColor: p.surface,
      toolbarHeight: 66,
      leading: IconButton(
        tooltip: t('messages.select_close'),
        onPressed: _exitSelection,
        icon: const Icon(LucideIcons.x),
      ),
      titleSpacing: 0,
      title: Text(t('messages.selected', {'count': selected.length}), style: font(17, weight: 700, color: p.ink)),
      actions: [
        IconButton(
          tooltip: t('messages.delete_selected'),
          onPressed: selected.isEmpty || key == null ? null : () => _deleteMessages(key, selected),
          icon: Icon(LucideIcons.trash2, color: selected.isEmpty ? p.inkSubtle : p.danger),
        ),
        const SizedBox(width: 8),
      ],
    );
  }

  Widget _selectable(ChatMessage m, String? meId, String Function(String) nameOf, {Widget? child}) => _Selectable(
    selectable: _canSelect(m, meId),
    selected: _selected.contains(m.id),
    dim: m.senderId != meId || m.isSystem,
    onTap: () => _toggleSelected(m),
    child: child ?? _Bubble(m: m, mine: m.senderId == meId, meId: meId, nameOf: nameOf),
  );

  Future<void> _react(ChatMessage m, String emoji, String? meId) async {
    if (meId == null) return;
    try {
      await ref.read(messagesProvider(m.threadKey).notifier).react(m.id, emoji, meId);
    } catch (e) {
      if (mounted) toast(context, errorText(context, e));
    }
  }

  void _startReply(ChatMessage m) {
    if (m.removed || m.isSystem) return;
    HapticFeedback.selectionClick();
    _cancelEdit();
    setState(() {
      _replyTo = m;
      _gifOpen = false;
    });
    _focus.requestFocus();
  }

  /// Düzenleme modu: yazma kutusu mesajın metniyle dolar (imleç sonda, klavye açık),
  /// gönder düğmesi onaya döner, ekleme düğmeleri gizlenir.
  void _startEdit(ChatMessage m, String? meId) {
    if (!m.canEdit(meId)) return;
    HapticFeedback.selectionClick();
    final body = m.body ?? '';
    setState(() {
      _draftBeforeEdit ??= _text.value; // başka bir mesajı düzenlerken asıl taslak korunur
      _editing = m;
      _gifOpen = false;
    });
    _text.value = TextEditingValue(text: body, selection: TextSelection.collapsed(offset: body.length));
    _focus.requestFocus();
  }

  /// Düzenlemeyi bırakır; yazma kutusuna önceki taslak geri gelir.
  void _cancelEdit() {
    if (_editing == null) return;
    final draft = _draftBeforeEdit;
    setState(() {
      _editing = null;
      _draftBeforeEdit = null;
    });
    _text.value = draft ?? TextEditingValue.empty;
  }

  /// Düzenlemeyi kaydeder (PATCH). Baloncuk hemen değişir; hata olursa eski hali geri gelir ve
  /// sunucunun mesajı gösterilir. Küfür/boş metin hatasında düzeltilsin diye düzenleme modu geri açılır.
  Future<void> _submitEdit() async {
    final m = _editing;
    final key = _key;
    if (m == null || key == null) return;
    final text = EmoticonFormatter.finalize(_text.text.trim());
    if (text.isEmpty && !m.hasAttachment) return;
    final typed = _text.text;
    final draft = _draftBeforeEdit;
    setState(() {
      _editing = null;
      _draftBeforeEdit = null;
    });
    _text.value = draft ?? TextEditingValue.empty;
    try {
      final res = await ref.read(messagesProvider(key).notifier).edit(m.id, text);
      if (mounted && res != null) _afterChange(key);
    } catch (e) {
      if (!mounted) return;
      final code = ApiException.from(e).code;
      if ((code == 'message_profanity' || code == 'empty_message') && _editing == null) {
        final current = ref.read(messagesProvider(key)).items.where((x) => x.id == m.id).firstOrNull;
        if (current != null) {
          setState(() {
            _draftBeforeEdit = _text.value;
            _editing = current;
            _gifOpen = false;
          });
          _text.value = TextEditingValue(text: typed, selection: TextSelection.collapsed(offset: typed.length));
          _focus.requestFocus();
        }
      }
      toast(context, _errText(e));
    }
  }

  Future<void> _sharePhoto() async {
    final photo = await pickMyPhoto(context, ref, L10n.of(context)('messages.attach_photo'));
    if (photo != null) await _send({'photo_id': photo.id});
  }

  Future<void> _shareLocation() async {
    var perm = await Geolocator.checkPermission();
    if (perm == LocationPermission.denied) {
      perm = await Geolocator.requestPermission();
    }
    if (perm == LocationPermission.denied || perm == LocationPermission.deniedForever) {
      return;
    }
    final pos = await Geolocator.getCurrentPosition();
    await _send({
      'location': {
        'latitude': double.parse(pos.latitude.toStringAsFixed(4)),
        'longitude': double.parse(pos.longitude.toStringAsFixed(4)),
        'name': null,
      },
    });
  }

  Future<void> _act(String action, UserCard other) async {
    final t = L10n.of(context);
    final api = ref.read(apiProvider);
    final cid = widget.conversationId!;
    if (action == 'block') {
      final ok = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          content: Text(t('messages.block_confirm', {'name': other.displayName})),
          actions: [
            TextButton(onPressed: () => Navigator.pop(c, false), child: Text(t('common.cancel'))),
            TextButton(onPressed: () => Navigator.pop(c, true), child: Text(t('messages.block'))),
          ],
        ),
      );
      if (ok != true) return;
    }
    try {
      action == 'block'
          ? await api.post<dynamic>('/users/${other.username}/block')
          : await api.post<dynamic>('/conversations/$cid/$action');
      ref.invalidate(conversationsProvider);
      ref.invalidate(messageUnreadProvider);
      if (action == 'accept') {
        ref.invalidate(conversationProvider(cid));
      } else if (mounted) {
        context.pop();
      }
    } catch (e) {
      if (mounted) toast(context, errorText(context, e));
    }
  }

  void _markRead(String cid, List<ChatMessage> items, String? meId) {
    if (items.isEmpty || items.last.senderId == meId || _lastReadFor == items.last.id) {
      return;
    }
    _lastReadFor = items.last.id;
    ref
        .read(apiProvider)
        .post<dynamic>('${threadPath(cid)}/read')
        .then((_) {
          ref.invalidate(messageUnreadProvider);
          if (_isGroup) ref.invalidate(groupsProvider);
        })
        .catchError((_) {});
  }

  @override
  Widget build(BuildContext context) {
    final gid = widget.groupId;
    if (gid != null) return _buildGroup(context, gid);
    final cid = widget.conversationId;
    if (cid == null) {
      final profile = ref.watch(profileProvider(widget.username!));
      return switch (profile) {
        AsyncData(:final value) => _scaffold(context, null, value, const []),
        AsyncError(:final error) => Scaffold(
          appBar: AppBar(),
          body: ErrorView(error: error),
        ),
        _ => const Scaffold(body: Center(child: CircularProgressIndicator())),
      };
    }
    final conv = ref.watch(conversationProvider(cid));
    final msgs = ref.watch(messagesProvider(cid));
    final me = ref.watch(authProvider).asData?.value;
    if (conv.hasError) {
      return Scaffold(
        appBar: AppBar(),
        body: ErrorView(error: conv.error!),
      );
    }
    final c = conv.asData?.value;
    if (c == null) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    WidgetsBinding.instance.addPostFrameCallback((_) => _markRead(cid, msgs.items, me?.id));
    return _scaffold(context, c, c.other, msgs.items);
  }

  Widget _buildGroup(BuildContext context, String gid) {
    final t = L10n.of(context);
    // Gruptan çıkarıldım ya da grup silindi: ekran (ve üstündeki grup bilgisi) kapanır
    ref.listen(groupGoneProvider, (_, next) {
      if (next == null || next.id != gid || !mounted) return;
      final messenger = ScaffoldMessenger.of(context);
      final route = ModalRoute.of(context);
      final nav = Navigator.of(context);
      nav.popUntil((r) => r == route || r.isFirst);
      if (nav.canPop()) nav.pop();
      messenger.showSnackBar(SnackBar(content: Text(t(next.reason == 'deleted' ? 'groups.gone_deleted' : 'groups.gone_removed'))));
    });
    final group = ref.watch(groupProvider(gid));
    final msgs = ref.watch(messagesProvider('g:$gid'));
    final me = ref.watch(authProvider).asData?.value;
    final g = group.asData?.value;
    if (g == null) {
      return group.hasError
          ? Scaffold(appBar: AppBar(), body: ErrorView(error: group.error!, onRetry: () => ref.invalidate(groupProvider(gid))))
          : const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    WidgetsBinding.instance.addPostFrameCallback((_) => _markRead('g:$gid', msgs.items, me?.id));
    return _scaffold(context, null, null, msgs.items, group: g);
  }

  /// Grup sohbetinin üst çubuğu: fotoğraf/baş harfler, ad, üye sayısı; dokununca grup bilgisi.
  PreferredSizeWidget _groupBar(ChatGroup g) {
    final t = L10n.of(context);
    final p = context.palette;
    void info() => context.push('/messages/groups/${g.id}/info');
    return AppBar(
      backgroundColor: p.surface,
      toolbarHeight: 66,
      titleSpacing: 0,
      title: InkWell(
        onTap: info,
        child: Row(
          children: [
            GroupAvatar(group: g, size: 40),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(g.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: font(17, weight: 700, color: p.ink)),
                  Text(
                    [
                      t('groups.members_count', {'count': g.memberCount}),
                      if (g.muted) t('groups.muted_short'),
                    ].join(' · '),
                    style: font(13.5, color: p.inkMuted),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
      actions: [
        IconButton(tooltip: t('groups.info'), onPressed: info, icon: const Icon(LucideIcons.info)),
        const SizedBox(width: 4),
      ],
    );
  }

  /// Grup bilgisi ekranındaki üye adları (alıntılar için) ve mesajlarda gelen gönderenler.
  String Function(String) _nameResolver(List<ChatMessage> items, UserCard? other) {
    final t = L10n.of(context);
    final names = <String, String>{if (other != null) other.id: other.displayName};
    if (_isGroup) {
      for (final m in ref.watch(groupMembersProvider(widget.groupId!)).asData?.value ?? const <GroupMember>[]) {
        names[m.user.id] = m.user.displayName;
      }
      for (final m in items) {
        if (m.sender != null) names[m.sender!.id] = m.sender!.displayName;
      }
    }
    return (id) => names[id] ?? other?.displayName ?? t('groups.someone');
  }

  Widget _scaffold(BuildContext context, Conversation? c, UserCard? other, List<ChatMessage> items, {ChatGroup? group}) {
    final t = L10n.of(context);
    final p = context.palette;
    final me = ref.watch(authProvider).asData?.value;
    final locale = t.locale.languageCode;
    final nameOf = _nameResolver(items, other);
    final last = items.isEmpty ? null : items.last;
    final seen =
        group == null &&
        last != null &&
        last.senderId == me?.id &&
        c?.otherLastReadAt != null &&
        !c!.otherLastReadAt!.isBefore(last.createdAt);
    final requestToMe = c != null && c.status == 'request' && c.isRequestToMe;
    // Gerçek zamanlı silinenler seçimden düşer
    final selectedMsgs = _selecting ? items.where((m) => _selected.contains(m.id)).toList() : const <ChatMessage>[];
    // Sabitleme: birebirde kabul edilmiş sohbetin iki tarafı, grupta yalnız yöneticiler
    final key = _key;
    final pinned = key == null || (c == null && group == null) ? null : ref.watch(pinnedProvider(key));
    final pinAllowed = group != null ? group.isAdmin : c?.status == 'accepted';
    bool canPin(ChatMessage m) => pinAllowed && !m.isSystem && !m.removed && !m.isLocal;
    void onSystemTap(ChatMessage m) {
      final id = m.system?.messageId;
      if (id != null) _jumpTo(id);
    }

    return PopScope(
      canPop: !_selecting && _editing == null,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop) return;
        if (_editing != null) {
          _cancelEdit();
        } else if (_selecting) {
          _exitSelection();
        }
      },
      child: Scaffold(
        appBar: _selecting ? _selectionBar(_key, selectedMsgs) : group != null ? _groupBar(group) : AppBar(
          backgroundColor: context.palette.surface,
          toolbarHeight: 66,
          titleSpacing: 0,
          title: InkWell(
            onTap: () => context.push('/u/${other.username}'),
            child: Row(
              children: [
                Avatar(name: other!.displayName, url: other.avatarUrl, size: 40),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        other.displayName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: font(17, weight: 700, color: p.ink),
                      ),
                      Text('@${other.username}', style: font(13.5, color: p.inkMuted)),
                    ],
                  ),
                ),
              ],
            ),
          ),
          actions: [
            // Arama: yalnız kabul edilmiş birebir sohbette ve sunucuda aramalar açıksa
            if (c != null && c.status == 'accepted' && (ref.watch(callsEnabledProvider).asData?.value ?? false)) ...[
              IconButton(
                tooltip: t('calls.voice_call'),
                onPressed: () => startCall(context, ref, conversationId: c.id, peer: other, video: false),
                icon: const Icon(LucideIcons.phone),
              ),
              IconButton(
                tooltip: t('calls.video_call'),
                onPressed: () => startCall(context, ref, conversationId: c.id, peer: other, video: true),
                icon: const Icon(LucideIcons.video),
              ),
            ],
            if (c != null)
              PopupMenuButton<String>(
                onSelected: (v) => _act(v, other),
                itemBuilder: (_) => [
                  PopupMenuItem(
                    value: 'block',
                    child: Text(t('messages.block'), style: font(15, color: p.danger)),
                  ),
                ],
              ),
          ],
        ),
        body: Column(
          children: [
            if (pinned != null && !_selecting)
              _PinnedBar(
                pinned: pinned,
                name: pinned.message.senderId == me?.id ? t('messages.you') : nameOf(pinned.message.senderId),
                onOpen: () => _jumpTo(pinned.message.id),
                onUnpin: pinAllowed ? _confirmUnpin : null,
              ),
            Expanded(
              child: items.isEmpty && c == null && group == null
                  ? Center(
                      child: Padding(
                        padding: const EdgeInsets.all(32),
                        child: Text(
                          t('messages.new_hint', {'name': other!.displayName}),
                          textAlign: TextAlign.center,
                          style: font(14.5, height: 1.5, color: p.inkMuted),
                        ),
                      ),
                    )
                  : ListView.builder(
                      controller: _scroll,
                      reverse: true, // en yeni mesaj altta; klavye açılınca liste doğal olarak yukarı kayar
                      padding: const EdgeInsets.fromLTRB(12, 12, 12, 12),
                      itemCount: items.length + (seen ? 1 : 0),
                      itemBuilder: (_, i) {
                        if (seen && i == 0) {
                          return Padding(
                            padding: const EdgeInsets.only(right: 4, top: 2),
                            child: Text(
                              t('messages.seen'),
                              textAlign: TextAlign.right,
                              style: font(11, color: p.inkMuted),
                            ),
                          );
                        }
                        final idx = items.length - 1 - (i - (seen ? 1 : 0));
                        final m = items[idx];
                        final prev = idx > 0 ? items[idx - 1] : null;
                        final newDay = prev == null || !DateUtils.isSameDay(prev.createdAt, m.createdAt);
                        final mine = m.senderId == me?.id;
                        // Grupta başkasının mesajı: aynı kişinin art arda mesajlarında ad ve avatar bir kez
                        final showSender =
                            group != null &&
                            !mine &&
                            !m.isSystem &&
                            (newDay || prev.isSystem || prev.senderId != m.senderId);
                        Widget bubble(Widget child) => group == null || mine ? child : _SenderRow(m: m, first: showSender, child: child);
                        final flash = _flashId == m.id;
                        return Column(
                          children: [
                            if (newDay)
                              Padding(
                                padding: const EdgeInsets.symmetric(vertical: 10),
                                child: Text(_day(m.createdAt, locale), style: font(13, weight: 600, color: p.inkMuted)),
                              ),
                            if (m.system?.call != null)
                              CallHistoryLine(
                                summary: m.system!.call!,
                                mine: m.system!.actor?.id == me?.id,
                                onCallBack: c == null || other == null
                                    ? null
                                    : () => startCall(
                                        context,
                                        ref,
                                        conversationId: c.id,
                                        peer: other,
                                        video: m.system!.call!.video,
                                      ),
                              )
                            else if (m.isSystem)
                              KeyedSubtree(
                                key: _rowKey(m.id),
                                child: _SystemLine(
                                  text: systemText(t, m, me?.id),
                                  onTap: m.system?.messageId == null ? null : () => onSystemTap(m),
                                ),
                              )
                            else
                            AnimatedContainer(
                              key: _rowKey(m.id),
                              duration: Duration(milliseconds: flash ? 200 : 600),
                              curve: Curves.easeOut,
                              decoration: BoxDecoration(
                                color: p.accent.withValues(alpha: flash ? 0.22 : 0),
                                borderRadius: BorderRadius.circular(14),
                              ),
                              child: _Swipe(
                              onReply: m.isLocal || _selecting ? null : () => _startReply(m),
                              child: _selecting
                                  ? _selectable(
                                      m,
                                      me?.id,
                                      nameOf,
                                      child: bubble(_Bubble(m: m, mine: mine, meId: me?.id, nameOf: nameOf)),
                                    )
                                  : GestureDetector(
                                onTap: m.sendState == 'failed' && _key != null
                                    ? () => _failedMenu(_key!, m)
                                    : null,
                                onLongPress: m.removed || m.isLocal
                                    ? null
                                    : () {
                                        HapticFeedback.mediumImpact();
                                        _messageMenu(m, me?.id, nameOf, canPin: canPin(m), pinnedId: pinned?.message.id);
                                      },
                                child: bubble(_Bubble(
                                  m: m,
                                  mine: mine,
                                  meId: me?.id,
                                  nameOf: nameOf,
                                  onReact: (e) => _react(m, e, me?.id),
                                  onQuoteTap: _openQuote,
                                  pinned: pinned?.message.id == m.id,
                                )),
                              ),
                            ),
                            ),
                          ],
                        );
                      },
                    ),
            ),
            if (requestToMe)
              Container(
                margin: EdgeInsets.fromLTRB(12, 0, 12, 12 + MediaQuery.paddingOf(context).bottom),
                padding: const EdgeInsets.all(Space.s4),
                decoration: BoxDecoration(color: p.surface, borderRadius: BorderRadius.circular(Radii.card)),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text(t('messages.request_from', {'name': other!.displayName}), style: font(15, color: p.ink)),
                    const SizedBox(height: 4),
                    Text(t('messages.request_hint'), style: font(13, height: 1.4, color: p.inkMuted)),
                    const SizedBox(height: 12),
                    Row(
                      children: [
                        Expanded(
                          child: FilledButton(onPressed: () => _act('accept', other), child: Text(t('messages.accept'))),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: FilledButton(
                            style: FilledButton.styleFrom(backgroundColor: p.surface2, foregroundColor: p.ink),
                            onPressed: () => _act('decline', other),
                            child: Text(t('messages.decline')),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              )
            else
              SafeArea(
                top: false,
                bottom: !_gifOpen,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (c != null && c.status == 'request' && !c.isRequestToMe)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(12, 0, 0, 6),
                          child: Text(t('messages.pending_hint'), style: font(12, color: p.inkMuted)),
                        ),
                      if (_editing != null)
                        ReplyChip(
                          icon: LucideIcons.pencil,
                          title: t('messages.editing'),
                          text: _editing!.body ?? '',
                          onClose: _cancelEdit,
                        )
                      else if (_replyTo != null)
                        ReplyChip(
                          title: t('messages.replying_to', {
                            'name': _replyTo!.senderId == me?.id ? t('messages.you') : nameOf(_replyTo!.senderId),
                          }),
                          text:
                              _replyTo!.body ??
                              (_replyTo!.gif != null
                                  ? 'GIF'
                                  : _replyTo!.location != null
                                  ? t('messages.location')
                                  : t('messages.photo')),
                          onClose: () => setState(() => _replyTo = null),
                        ),
                      if (_uploading)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: Row(
                            children: [
                              const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
                              const SizedBox(width: 10),
                              Text(t('messages.uploading'), style: font(13, color: p.inkMuted)),
                            ],
                          ),
                        ),
                      CallbackShortcuts(
                        // Esc: düzenlemeyi iptal et (donanım klavyesi)
                        bindings: {const SingleActivator(LogicalKeyboardKey.escape): _cancelEdit},
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.end,
                          children: [
                            if (_editing == null) ...[
                              RoundIconButton(
                                icon: LucideIcons.plus,
                                label: t('messages.attach'),
                                color: p.surface,
                                onPressed: _sending || _uploading ? null : _attach,
                              ),
                              const SizedBox(width: 6),
                            ],
                            Expanded(
                              child: TextField(
                                controller: _text,
                                focusNode: _focus,
                                onTap: () {
                                  if (_gifOpen) setState(() => _gifOpen = false);
                                  _checkClipboard();
                                },
                                inputFormatters: [EmoticonFormatter()],
                                // Panoda görsel varsa uzun basma menüsünde "Fotoğrafı yapıştır"
                                contextMenuBuilder: (ctx, editable) => AdaptiveTextSelectionToolbar.buttonItems(
                                  anchors: editable.contextMenuAnchors,
                                  buttonItems: [
                                    ...editable.contextMenuButtonItems,
                                    if (_clipboardImage && !_uploading && _editing == null)
                                      ContextMenuButtonItem(
                                        label: t('messages.paste_photo'),
                                        onPressed: () {
                                          editable.hideToolbar();
                                          _pastePhoto();
                                        },
                                      ),
                                  ],
                                ),
                                // Klavyeden görsel/GIF ekleme (Android klavyeleri, çıkartma panoları)
                                contentInsertionConfiguration: ContentInsertionConfiguration(
                                  allowedMimeTypes: const ['image/png', 'image/jpeg', 'image/gif', 'image/webp'],
                                  onContentInserted: (content) {
                                    final data = content.data;
                                    if (data != null && data.isNotEmpty && _editing == null) _sendImageBytes(data);
                                  },
                                ),
                                minLines: 1,
                                maxLines: 5,
                                maxLength: 4000,
                                textCapitalization: TextCapitalization.sentences,
                                decoration: InputDecoration(
                                  hintText: t('messages.placeholder'),
                                  counterText: '',
                                  suffixIcon: _editing != null ? null : IconButton(
                                    tooltip: t('messages.emoji_gif'),
                                    onPressed: _sending ? null : _toggleGifs,
                                    icon: Icon(_gifOpen ? LucideIcons.keyboard : LucideIcons.smile, size: 22, color: p.ink),
                                  ),
                                  isDense: true,
                                  contentPadding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
                                  border: OutlineInputBorder(
                                    borderRadius: BorderRadius.circular(22),
                                    borderSide: BorderSide.none,
                                  ),
                                  enabledBorder: OutlineInputBorder(
                                    borderRadius: BorderRadius.circular(22),
                                    borderSide: BorderSide.none,
                                  ),
                                  focusedBorder: OutlineInputBorder(
                                    borderRadius: BorderRadius.circular(22),
                                    borderSide: BorderSide(color: p.accent, width: 1.6),
                                  ),
                                ),
                              ),
                            ),
                            const SizedBox(width: 6),
                            ValueListenableBuilder(
                              valueListenable: _text,
                              builder: (_, v, _) => IconButton.filled(
                                tooltip: _editing != null ? t('messages.save_edit') : t('messages.send'),
                                onPressed: _editing != null
                                    ? (v.text.trim().isEmpty && !_editing!.hasAttachment ? null : _submitEdit)
                                    : v.text.trim().isEmpty || _sending
                                    ? null
                                    : () => _send({'body': EmoticonFormatter.finalize(v.text.trim())}),
                                style: IconButton.styleFrom(
                                  backgroundColor: p.accent,
                                  foregroundColor: p.accentInk,
                                  disabledBackgroundColor: p.accent.withValues(alpha: 0.4),
                                  disabledForegroundColor: p.accentInk,
                                  minimumSize: const Size(46, 46),
                                ),
                                icon: Icon(_editing != null ? LucideIcons.check : LucideIcons.send, size: 22),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            if (_gifOpen && !requestToMe)
              Padding(
                padding: EdgeInsets.only(bottom: MediaQuery.paddingOf(context).bottom),
                child: GifPanel(
                  onPick: (g) {
                    setState(() => _gifOpen = false);
                    _send({
                      'gif': {'id': g.id, 'kind': g.kind},
                    }, gif: g);
                  },
                ),
              ),
          ],
        ),
      ),
    );
  }

  String _day(DateTime d, String locale) {
    final now = DateTime.now();
    if (DateUtils.isSameDay(d, now)) return locale == 'tr' ? 'Bugün' : 'Today';
    if (DateUtils.isSameDay(d, now.subtract(const Duration(days: 1)))) {
      return locale == 'tr' ? 'Dün' : 'Yesterday';
    }
    return DateFormat.yMMMMd(locale).format(d);
  }
}

/// Seçim modunda bir mesaj satırı: solda seçim işareti, seçiliyse vurgulu zemin.
/// Seçilemeyen (karşı tarafın) mesajlar soluk durur, dokunma bir şey yapmaz.
class _Selectable extends StatelessWidget {
  const _Selectable({
    required this.child,
    required this.selectable,
    required this.selected,
    required this.dim,
    required this.onTap,
  });
  final Widget child;
  final bool selectable;
  final bool selected;
  final bool dim;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: selectable ? onTap : null,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 150),
        margin: const EdgeInsets.symmetric(vertical: 1),
        decoration: BoxDecoration(
          color: selected ? p.accent.withValues(alpha: 0.12) : Colors.transparent,
          borderRadius: BorderRadius.circular(14),
        ),
        child: Row(
          children: [
            SizedBox(
              width: 34,
              child: selectable
                  ? Semantics(
                      checked: selected,
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 150),
                        width: 22,
                        height: 22,
                        margin: const EdgeInsets.only(left: 4),
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: selected ? p.accent : Colors.transparent,
                          border: Border.all(color: selected ? p.accent : p.inkSubtle, width: 2),
                        ),
                        child: selected ? Icon(LucideIcons.check, size: 14, color: p.accentInk) : null,
                      ),
                    )
                  : null,
            ),
            Expanded(
              child: IgnorePointer(
                child: Opacity(opacity: dim ? 0.45 : 1, child: child),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Mesajı sağa kaydırınca cevapla (WhatsApp/Instagram gibi).
class _Swipe extends StatefulWidget {
  const _Swipe({required this.child, required this.onReply});
  final Widget child;
  final VoidCallback? onReply; // null: kaydırarak cevap kapalı (henüz gitmemiş mesaj)

  @override
  State<_Swipe> createState() => _SwipeState();
}

class _SwipeState extends State<_Swipe> {
  double _dx = 0;
  static const _trigger = 64.0;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    if (widget.onReply == null) return widget.child;
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onHorizontalDragUpdate: (d) {
        final next = (_dx + d.delta.dx).clamp(0.0, 90.0);
        if (_dx < _trigger && next >= _trigger) HapticFeedback.selectionClick();
        setState(() => _dx = next);
      },
      onHorizontalDragEnd: (_) {
        if (_dx >= _trigger) widget.onReply?.call();
        setState(() => _dx = 0);
      },
      onHorizontalDragCancel: () => setState(() => _dx = 0),
      child: Stack(
        alignment: Alignment.centerLeft,
        children: [
          Opacity(
            opacity: (_dx / _trigger).clamp(0.0, 1.0),
            child: Padding(
              padding: const EdgeInsets.only(left: 4),
              child: Icon(LucideIcons.reply, size: 20, color: p.inkMuted),
            ),
          ),
          AnimatedContainer(
            duration: Duration(milliseconds: _dx == 0 ? 180 : 0),
            transform: Matrix4.translationValues(_dx, 0, 0),
            child: widget.child,
          ),
        ],
      ),
    );
  }
}

class _Bubble extends StatelessWidget {
  const _Bubble({
    required this.m,
    required this.mine,
    required this.meId,
    required this.nameOf,
    this.onReact,
    this.onQuoteTap,
    this.pinned = false,
    this.compact = false,
  });
  final ChatMessage m;

  /// Alıntıya dokununca (alıntılanan mesaja git).
  final void Function(MessageQuote q)? onQuoteTap;

  /// Sohbetin sabitlenmiş mesajı: saatin yanında raptiye.
  final bool pinned;
  final bool mine;
  final String? meId;

  /// Alıntılanan mesajın göndereninin adı (birebirde karşı taraf, grupta üye).
  final String Function(String senderId) nameOf;
  final void Function(String emoji)? onReact;
  final bool compact; // uzun basma menüsündeki önizleme

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final t = L10n.of(context);
    final time = DateFormat.Hm(t.locale.languageCode).format(m.createdAt);
    final failed = m.sendState == 'failed';
    final bg = failed
        ? p.surface
        : mine
        ? p.accent
        : p.surface;
    final fg = failed
        ? p.ink
        : mine
        ? p.accentInk
        : p.ink;
    final img = m.photo?.feed;
    final width = MediaQuery.sizeOf(context).width;
    final q = m.replyTo;
    final quote = q == null
        ? null
        : QuoteBlock(
            name: q.senderId == meId ? t('messages.you') : nameOf(q.senderId),
            text: quoteText(t, q),
            onDark: mine && (m.body != null),
            deleted: q.deleted,
            onTap: compact || onQuoteTap == null ? null : () => onQuoteTap!(q),
          );
    // Alıntı, metin varsa metin baloncuğunun içinde; yoksa medyanın üstünde ayrı durur
    final quoteAboveMedia = quote != null && m.body == null;

    Widget media(Widget child, {double maxH = 300}) => Container(
      margin: const EdgeInsets.only(bottom: 4),
      constraints: BoxConstraints(maxHeight: maxH, maxWidth: width * 0.66),
      child: ClipRRect(borderRadius: BorderRadius.circular(16), child: child),
    );

    return Align(
      alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: width * 0.78),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: AnimatedOpacity(
            duration: const Duration(milliseconds: 200),
            opacity: m.sendState == 'sending' ? 0.6 : 1,
            child: Column(
              crossAxisAlignment: mine ? CrossAxisAlignment.end : CrossAxisAlignment.start,
              children: [
                if (m.removed)
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                    decoration: BoxDecoration(
                      border: Border.all(color: p.line),
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: Text(
                      t('messages.removed'),
                      style: font(14.5, color: p.inkMuted).copyWith(fontStyle: FontStyle.italic),
                    ),
                  ),
                if (quoteAboveMedia)
                  ConstrainedBox(
                    constraints: BoxConstraints(maxWidth: width * 0.66),
                    child: quote,
                  ),
                if (m.localImage != null)
                  media(
                    AspectRatio(
                      aspectRatio: m.localImage!.ratio,
                      child: _LocalImage(image: m.localImage!, state: m.sendState),
                    ),
                    maxH: 340,
                  )
                else if (m.image != null)
                  GestureDetector(
                    onTap: compact ? null : () => _openImage(context, m.image!.url),
                    child: media(
                      AspectRatio(
                        aspectRatio: m.image!.ratio,
                        child: _ChatNetImage(url: m.image!.url, local: ChatImageCache.of(m.id)),
                      ),
                      maxH: 340,
                    ),
                  ),
                if (m.gif != null)
                  media(
                    AspectRatio(
                      aspectRatio: m.gif!.ratio,
                      child: Image.network(
                        m.gif!.url,
                        fit: BoxFit.contain,
                        gaplessPlayback: true,
                        errorBuilder: (_, _, _) => Container(color: p.surface2),
                      ),
                    ),
                    maxH: m.gif!.kind == 'sticker' ? 160 : 240,
                  ),
                if (m.photo != null && img != null)
                  GestureDetector(
                    onTap: compact ? null : () => context.push('/p/${m.photo!.id}'),
                    child: Container(
                      padding: const EdgeInsets.all(Space.s3),
                      margin: const EdgeInsets.only(bottom: 4),
                      decoration: BoxDecoration(color: p.surface, borderRadius: BorderRadius.circular(Radii.card)),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          ConstrainedBox(
                            constraints: const BoxConstraints(maxHeight: 300),
                            child: ClipRRect(
                              borderRadius: BorderRadius.circular(Radii.photo),
                              child: AspectRatio(
                                aspectRatio: img.ratio,
                                child: NetPhoto(url: img.url),
                              ),
                            ),
                          ),
                          Padding(
                            padding: const EdgeInsets.fromLTRB(4, 10, 4, 2),
                            child: Text(
                              m.photo!.title ?? m.photo!.user.displayName,
                              style: font(15, weight: 600, color: p.ink),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                if (m.location != null)
                  GestureDetector(
                    onTap: compact
                        ? null
                        : () => context.push('/map?lat=${m.location!.latitude}&lng=${m.location!.longitude}&photos=1'),
                    child: Container(
                      margin: const EdgeInsets.only(bottom: 4),
                      padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
                      decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(20)),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(LucideIcons.mapPin, size: 20, color: fg),
                          const SizedBox(width: 8),
                          Text(
                            m.location!.name ?? t('messages.shared_location'),
                            style: font(16, weight: 600, color: fg),
                          ),
                        ],
                      ),
                    ),
                  ),
                if (m.body != null)
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                    decoration: BoxDecoration(
                      color: bg,
                      borderRadius: BorderRadius.circular(20),
                      border: failed ? Border.all(color: p.danger.withValues(alpha: 0.45), width: 1.5) : null,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        ?(quoteAboveMedia ? null : quote),
                        Text(m.body!, style: font(15.5, height: 1.4, color: fg)),
                      ],
                    ),
                  ),
                if (m.reactions.isNotEmpty)
                  Padding(
                    padding: EdgeInsets.only(left: mine ? 0 : 10, right: mine ? 10 : 0, top: 2),
                    child: ReactionPills(reactions: m.reactions, meId: meId, onTap: onReact ?? (_) {}),
                  ),
                if (!compact)
                  Padding(
                    padding: EdgeInsets.fromLTRB(4, m.reactions.isNotEmpty ? 0 : 3, 4, 0),
                    child: switch (m.sendState) {
                      'sending' => Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(LucideIcons.clock3, size: 12, color: p.inkMuted),
                          const SizedBox(width: 4),
                          Flexible(child: Text(t('messages.sending'), style: font(12, color: p.inkMuted))),
                        ],
                      ),
                      'failed' => Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(LucideIcons.circleAlert, size: 14, color: p.danger),
                          const SizedBox(width: 4),
                          Flexible(child: Text(t('messages.failed'), style: font(12.5, weight: 700, color: p.danger))),
                        ],
                      ),
                      _ => Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (pinned) ...[
                            Icon(LucideIcons.pin, size: 11, color: p.inkMuted),
                            const SizedBox(width: 3),
                          ],
                          Text(
                            m.edited ? '$time · ${t('messages.edited')}' : time,
                            style: font(12, color: p.inkMuted, tabular: true),
                          ),
                        ],
                      ),
                    },
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  void _openImage(BuildContext context, String url) {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        fullscreenDialog: true,
        builder: (c) => Scaffold(
          backgroundColor: Colors.black,
          appBar: AppBar(backgroundColor: Colors.black, foregroundColor: Colors.white),
          body: Center(
            child: InteractiveViewer(
              maxScale: 5,
              child: NetPhoto(url: url, fit: BoxFit.contain),
            ),
          ),
        ),
      ),
    );
  }
}

/// Gönderilmekte olan görsel: telefondaki kare, üstünde yükleme ilerlemesi ya da "tekrar dene" işareti.
class _LocalImage extends StatelessWidget {
  const _LocalImage({required this.image, required this.state});
  final LocalImage image;
  final String? state;

  @override
  Widget build(BuildContext context) {
    final failed = state == 'failed';
    return Stack(
      fit: StackFit.expand,
      children: [
        Image.memory(image.bytes, fit: BoxFit.cover, gaplessPlayback: true),
        ColoredBox(color: Colors.black.withValues(alpha: failed ? 0.45 : 0.25)),
        Center(
          child: Container(
            width: 48,
            height: 48,
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(color: Colors.black.withValues(alpha: 0.45), shape: BoxShape.circle),
            child: failed
                ? const Icon(LucideIcons.rotateCw, color: Colors.white, size: 24)
                : CircularProgressIndicator(
                    // null: yüklendi, sunucu işliyor (belirsiz ilerleme)
                    value: image.progress?.clamp(0.02, 1.0),
                    strokeWidth: 3,
                    color: Colors.white,
                    backgroundColor: Colors.white24,
                  ),
          ),
        ),
      ],
    );
  }
}

/// Sohbet görseli. Bu cihazdan yeni gönderildiyse ağdaki kopya inene dek yerel kare gösterilir (boşluk yok).
class _ChatNetImage extends StatelessWidget {
  const _ChatNetImage({required this.url, this.local});
  final String url;
  final LocalImage? local;

  @override
  Widget build(BuildContext context) {
    final l = local;
    if (l == null || debugNetImage != null) return NetPhoto(url: url);
    return CachedNetworkImage(
      imageUrl: url,
      fit: BoxFit.cover,
      fadeInDuration: Duration.zero,
      fadeOutDuration: Duration.zero,
      placeholder: (_, _) => Image.memory(l.bytes, fit: BoxFit.cover, gaplessPlayback: true),
      errorWidget: (_, _, _) => Image.memory(l.bytes, fit: BoxFit.cover, gaplessPlayback: true),
    );
  }
}

/// Sohbetin üstündeki sabitlenmiş mesaj şeridi: raptiye, gönderen ve tek satır önizleme; dokununca mesaja gider,
/// izin varsa X ile sabitleme kaldırılır.
class _PinnedBar extends StatelessWidget {
  const _PinnedBar({required this.pinned, required this.name, required this.onOpen, this.onUnpin});
  final PinnedMessage pinned;
  final String name;
  final VoidCallback onOpen;
  final VoidCallback? onUnpin;

  @override
  Widget build(BuildContext context) {
    final t = L10n.of(context);
    final p = context.palette;
    final m = pinned.message;
    final preview = m.body ??
        (m.image != null || m.photo != null
            ? t('messages.photo')
            : m.gif != null
            ? t('messages.gif')
            : m.location != null
            ? t('messages.location')
            : t('messages.removed'));
    return Material(
      color: p.surface,
      child: InkWell(
        onTap: onOpen,
        child: Container(
          padding: const EdgeInsets.fromLTRB(14, 8, 4, 8),
          decoration: BoxDecoration(border: Border(bottom: BorderSide(color: p.line))),
          child: Row(
            children: [
              Container(width: 3, height: 34, decoration: BoxDecoration(color: p.accent, borderRadius: BorderRadius.circular(2))),
              const SizedBox(width: 10),
              Icon(LucideIcons.pin, size: 16, color: p.accent),
              const SizedBox(width: 8),
              Expanded(
                child: Semantics(
                  button: true,
                  label: t('messages.pinned_open'),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        '${t('messages.pinned')} · $name',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: font(12.5, weight: 700, color: p.accentText),
                      ),
                      Text(preview, maxLines: 1, overflow: TextOverflow.ellipsis, style: font(14, color: p.ink)),
                    ],
                  ),
                ),
              ),
              if (onUnpin != null)
                IconButton(
                  tooltip: t('messages.unpin'),
                  onPressed: onUnpin,
                  icon: Icon(LucideIcons.x, size: 18, color: p.inkMuted),
                )
              else
                const SizedBox(width: 10),
            ],
          ),
        ),
      ),
    );
  }
}
