part of 'messages_screens.dart';

// Grup sohbetleri: Gruplar sekmesi (davetler + gruplar), yeni grup, grup bilgisi.
// Grup sohbetinin kendisi ChatScreen(groupId: …) ile aynı baloncukları ve yazma alanını kullanır.

/// Sistem mesajının metni ("Ayşe gruba katıldı"). İşlemi yapan sensen fiil ikinci tekil şahısla çekilir.
String systemText(L10n t, ChatMessage m, String? meId) {
  final s = m.system;
  if (s == null) return '';
  if (s.call != null) return callSummaryText(t, s.call!);
  final actorMe = s.actor?.id == meId && s.actor != null;
  final targetMe = s.target?.id == meId && s.target != null;
  final args = <String, Object>{
    'actor': s.actor?.displayName ?? t('groups.someone'),
    'target': s.target?.displayName ?? t('groups.someone'),
    'name': s.name ?? '',
  };
  final code = switch (s.code) {
    'promoted' when s.actor == null => targetMe ? 'promoted_auto_me' : 'promoted_auto',
    'promoted' || 'demoted' when targetMe => '${s.code}_me',
    final c => actorMe ? '${c}_you' : c,
  };
  final key = 'groups.sys.$code';
  final text = t(key, args);
  return text == key ? t('groups.sys.unknown') : text;
}

/// Grup fotoğrafı ya da baş harfler. Fotoğraf kırpılmaz: kutunun içine sığdırılır.
class GroupAvatar extends StatelessWidget {
  const GroupAvatar({super.key, required this.group, this.size = 48});
  final ChatGroup group;
  final double size;

  @override
  Widget build(BuildContext context) => GroupAvatarBox(name: group.name, photo: group.photo, size: size);
}

class GroupAvatarBox extends StatelessWidget {
  const GroupAvatarBox({super.key, required this.name, this.photo, this.size = 48});
  final String name;
  final ImageVariant? photo;
  final double size;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final initials = name
        .trim()
        .split(RegExp(r'\s+'))
        .where((w) => w.isNotEmpty)
        .take(2)
        .map((w) => w.characters.first.toUpperCase())
        .join();
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      clipBehavior: Clip.antiAlias,
      decoration: BoxDecoration(
        color: photo == null ? p.accentTint : p.surface2,
        borderRadius: BorderRadius.circular(size * 0.3),
      ),
      child: photo != null
          ? NetPhoto(url: photo!.url, fit: BoxFit.contain)
          : Text(initials, style: font(size * 0.36, weight: 700, color: p.accentText)),
    );
  }
}

/// Ortada duran sistem mesajı.
class _SystemLine extends StatelessWidget {
  const _SystemLine({required this.text});
  final String text;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 24),
      child: Center(
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          decoration: BoxDecoration(color: p.surface2, borderRadius: BorderRadius.circular(Radii.pill)),
          child: Text(text, textAlign: TextAlign.center, style: font(12.5, height: 1.35, color: p.inkMuted)),
        ),
      ),
    );
  }
}

/// Grupta başkasının mesajı: solda avatar, üstte ad (art arda mesajlarda yalnız ilkinde).
class _SenderRow extends StatelessWidget {
  const _SenderRow({required this.m, required this.first, required this.child});
  final ChatMessage m;
  final bool first;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final u = m.sender;
    void open() {
      if (u != null) context.push('/u/${u.username}');
    }

    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: 36,
          child: first && u != null
              ? Padding(
                  padding: const EdgeInsets.only(top: 22),
                  child: GestureDetector(onTap: open, child: Avatar(name: u.displayName, url: u.avatarUrl, size: 30)),
                )
              : null,
        ),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (first && u != null)
                GestureDetector(
                  onTap: open,
                  child: Padding(
                    padding: const EdgeInsets.only(left: 6, top: 6),
                    child: Text(u.displayName, style: font(12.5, weight: 700, color: p.inkMuted)),
                  ),
                ),
              child,
            ],
          ),
        ),
      ],
    );
  }
}

// ================================================================ Gruplar sekmesi

class _GroupsTab extends ConsumerWidget {
  const _GroupsTab();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = L10n.of(context);
    final p = context.palette;
    final me = ref.watch(authProvider).asData?.value;
    final groups = ref.watch(groupsProvider);
    final invites = ref.watch(groupInvitesProvider).asData?.value ?? const <ChatGroup>[];
    final locale = t.locale.languageCode;
    Future<void> refresh() async {
      ref.invalidate(groupsProvider);
      ref.invalidate(groupInvitesProvider);
      ref.invalidate(messageUnreadProvider);
    }

    return RefreshIndicator(
      onRefresh: refresh,
      child: ListView(
        padding: const EdgeInsets.only(bottom: 24),
        children: [
          ListTile(
            contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
            onTap: () => context.push('/messages/groups/new'),
            leading: Container(
              width: 48,
              height: 48,
              decoration: BoxDecoration(color: p.accent, borderRadius: BorderRadius.circular(48 * 0.3)),
              child: Icon(LucideIcons.plus, color: p.accentInk),
            ),
            title: Text(t('groups.new'), style: font(15.5, weight: 700, color: p.ink)),
            subtitle: Text(t('groups.new_sub'), style: font(13, color: p.inkMuted)),
          ),
          if (invites.isNotEmpty) ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 10, 16, 6),
              child: Text(t('groups.invites', {'count': invites.length}), style: font(14, weight: 700, color: p.inkMuted)),
            ),
            for (final g in invites) _InviteCard(g: g),
          ],
          Divider(color: p.line, height: 20),
          switch (groups) {
            AsyncData(:final value) when value.isEmpty => Padding(
              padding: const EdgeInsets.all(24),
              child: Text(t('groups.empty'), style: font(15, height: 1.5, color: p.inkMuted)),
            ),
            AsyncData(:final value) => Column(
              children: [
                for (final g in value)
                  ListTile(
                    contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                    onTap: () => context.push('/messages/groups/${g.id}'),
                    leading: GroupAvatar(group: g),
                    title: Row(
                      children: [
                        Expanded(
                          child: Text(
                            g.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: font(15.5, weight: g.unread > 0 ? 700 : 500, color: p.ink),
                          ),
                        ),
                        if (g.muted) ...[
                          Icon(LucideIcons.bellOff, size: 14, color: p.inkSubtle),
                          const SizedBox(width: 6),
                        ],
                        Text(relativeTime(g.lastMessageAt, locale), style: font(12, color: p.inkMuted)),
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
                        if (g.unread > 0)
                          Badge(backgroundColor: p.accent, textColor: p.accentInk, label: Text('${g.unread}')),
                      ],
                    ),
                  ),
              ],
            ),
            AsyncError(:final error) => ErrorView(error: error, onRetry: refresh),
            _ => const Padding(padding: EdgeInsets.all(32), child: Center(child: CircularProgressIndicator())),
          },
        ],
      ),
    );
  }
}

/// Bekleyen davet: kim davet etti, kaç üye; Kabul et / Reddet.
class _InviteCard extends ConsumerStatefulWidget {
  const _InviteCard({required this.g});
  final ChatGroup g;

  @override
  ConsumerState<_InviteCard> createState() => _InviteCardState();
}

class _InviteCardState extends ConsumerState<_InviteCard> {
  String? _busy;

  Future<void> _answer(String action) async {
    setState(() => _busy = action);
    final g = widget.g;
    try {
      await ref.read(apiProvider).post<dynamic>('/groups/${g.id}/$action');
      ref.invalidate(groupInvitesProvider);
      ref.invalidate(groupsProvider);
      ref.invalidate(messageUnreadProvider);
      if (mounted && action == 'accept') context.push('/messages/groups/${g.id}');
    } catch (e) {
      if (mounted) toast(context, errorText(context, e));
      ref.invalidate(groupInvitesProvider);
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = L10n.of(context);
    final p = context.palette;
    final g = widget.g;
    return Container(
      margin: const EdgeInsets.fromLTRB(12, 4, 12, 8),
      padding: const EdgeInsets.all(Space.s4),
      decoration: BoxDecoration(color: p.surface, borderRadius: BorderRadius.circular(Radii.card)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              GroupAvatar(group: g, size: 44),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(g.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: font(15.5, weight: 700, color: p.ink)),
                    Text(
                      [
                        if (g.invitedBy != null) t('groups.invited_by', {'name': g.invitedBy!.displayName}),
                        t('groups.members_count', {'count': g.memberCount}),
                      ].join(' · '),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: font(13, color: p.inkMuted),
                    ),
                  ],
                ),
              ),
            ],
          ),
          if (g.membersPreview.isNotEmpty) ...[
            const SizedBox(height: 10),
            Row(
              children: [
                AvatarStack(users: g.membersPreview, size: 26),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    g.membersPreview.map((u) => u.displayName).join(', '),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: font(12.5, color: p.inkMuted),
                  ),
                ),
              ],
            ),
          ],
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: FilledButton(
                  onPressed: _busy != null ? null : () => _answer('accept'),
                  child: BusyLabel(busy: _busy == 'accept', label: t('messages.accept')),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: FilledButton(
                  style: FilledButton.styleFrom(backgroundColor: p.surface2, foregroundColor: p.ink),
                  onPressed: _busy != null ? null : () => _answer('decline'),
                  child: BusyLabel(busy: _busy == 'decline', label: t('messages.decline')),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

// ================================================================ Kişi seçici

/// Kullanıcı aramasıyla çoklu kişi seçimi (yeni grup, davet).
class _PeoplePicker extends ConsumerStatefulWidget {
  const _PeoplePicker({required this.selected, required this.onChanged, this.exclude = const {}, this.max = 49});
  final List<UserCard> selected;
  final ValueChanged<List<UserCard>> onChanged;

  /// Listede gösterilmeyecek kullanıcılar (ben, zaten üye/davetli olanlar).
  final Set<String> exclude;
  final int max;

  @override
  ConsumerState<_PeoplePicker> createState() => _PeoplePickerState();
}

class _PeoplePickerState extends ConsumerState<_PeoplePicker> {
  final _q = TextEditingController();
  String _query = '';
  Timer? _debounce;

  @override
  void dispose() {
    _debounce?.cancel();
    _q.dispose();
    super.dispose();
  }

  void _toggle(UserCard u) {
    final list = [...widget.selected];
    final i = list.indexWhere((x) => x.id == u.id);
    if (i >= 0) {
      list.removeAt(i);
    } else {
      if (list.length >= widget.max) {
        toast(context, L10n.of(context)('groups.too_many', {'count': widget.max}));
        return;
      }
      list.add(u);
    }
    widget.onChanged(list);
  }

  @override
  Widget build(BuildContext context) {
    final t = L10n.of(context);
    final p = context.palette;
    final me = ref.watch(authProvider).asData?.value;
    final res = ref.watch(userSearchProvider(_query));
    final chosen = {for (final u in widget.selected) u.id};
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.selected.isNotEmpty) ...[
          Wrap(
            spacing: 6,
            runSpacing: 6,
            children: [
              for (final u in widget.selected)
                InputChip(
                  avatar: Avatar(name: u.displayName, url: u.avatarUrl, size: 24),
                  label: Text(u.displayName),
                  onDeleted: () => _toggle(u),
                  deleteButtonTooltipMessage: t('groups.remove_selected'),
                ),
            ],
          ),
          const SizedBox(height: 10),
        ],
        TextField(
          controller: _q,
          textInputAction: TextInputAction.search,
          decoration: InputDecoration(
            prefixIcon: const Icon(LucideIcons.search, size: 20),
            hintText: t('groups.search_people'),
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
              if (_query.isNotEmpty && value.where((u) => u.id != me?.id && !widget.exclude.contains(u.id)).isEmpty)
                Padding(
                  padding: const EdgeInsets.all(12),
                  child: Text(t('groups.no_people'), style: font(14, color: p.inkMuted)),
                ),
              for (final u in value)
                if (u.id != me?.id && !widget.exclude.contains(u.id))
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    value: chosen.contains(u.id),
                    onChanged: (_) => _toggle(u),
                    secondary: Avatar(name: u.displayName, url: u.avatarUrl, size: 40),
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
    );
  }
}

/// Davet edilemeyenleri sebepleriyle gösterir (boşsa bir şey yapmaz).
Future<void> _showSkipped(BuildContext context, List<InviteSkip> skipped) async {
  if (skipped.isEmpty) return;
  final t = L10n.of(context);
  await showDialog<void>(
    context: context,
    builder: (c) => AlertDialog(
      title: Text(t('groups.skipped_title')),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final s in skipped)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text.rich(
                TextSpan(
                  children: [
                    TextSpan(text: '@${s.username}', style: font(14.5, weight: 700, color: c.palette.ink)),
                    TextSpan(text: ' · ${t('groups.skip.${s.code}')}', style: font(14.5, color: c.palette.inkMuted)),
                  ],
                ),
              ),
            ),
        ],
      ),
      actions: [TextButton(onPressed: () => Navigator.pop(c), child: Text(t('common.ok')))],
    ),
  );
}

// ================================================================ Yeni grup

class NewGroupScreen extends ConsumerStatefulWidget {
  const NewGroupScreen({super.key});

  @override
  ConsumerState<NewGroupScreen> createState() => _NewGroupScreenState();
}

class _NewGroupScreenState extends ConsumerState<NewGroupScreen> {
  final _name = TextEditingController();
  XFile? _photo;
  List<UserCard> _people = const [];
  bool _busy = false;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _pickPhoto() async {
    final f = await pickChatImage(ImageSource.gallery);
    if (f != null && mounted) setState(() => _photo = f);
  }

  Future<void> _create() async {
    final t = L10n.of(context);
    final name = _name.text.trim();
    if (name.isEmpty) {
      toast(context, t('groups.name_required'));
      return;
    }
    setState(() => _busy = true);
    final api = ref.read(apiProvider);
    try {
      final g = ChatGroup.fromJson(await api.post<Map<String, dynamic>>('/groups', {
        'name': name,
        'member_usernames': [for (final u in _people) u.username],
      }));
      // Fotoğraf grup oluştuktan sonra yüklenir; olmazsa grup yine açılır
      final photo = _photo;
      if (photo != null) {
        try {
          final key = await uploadMyImage(ref, photo, 'group');
          if (key != null) await api.put<dynamic>('/groups/${g.id}/photo', {'key': key});
        } catch (e) {
          if (mounted) toast(context, '${t('groups.photo_failed')} ${errorText(context, e)}');
        }
      }
      ref.invalidate(groupsProvider);
      if (!mounted) return;
      await _showSkipped(context, g.skipped);
      if (mounted) context.pushReplacement('/messages/groups/${g.id}');
    } catch (e) {
      if (mounted) toast(context, errorText(context, e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = L10n.of(context);
    final p = context.palette;
    return Scaffold(
      appBar: AppBar(title: Text(t('groups.new'))),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 40),
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              InkWell(
                borderRadius: BorderRadius.circular(22),
                onTap: _busy ? null : _pickPhoto,
                child: Container(
                  width: 76,
                  height: 76,
                  clipBehavior: Clip.antiAlias,
                  decoration: BoxDecoration(color: p.surface, borderRadius: BorderRadius.circular(22)),
                  child: _photo == null
                      ? Icon(LucideIcons.camera, color: p.inkMuted)
                      : Image.file(File(_photo!.path), fit: BoxFit.contain),
                ),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: TextField(
                  controller: _name,
                  maxLength: 60,
                  textCapitalization: TextCapitalization.sentences,
                  decoration: InputDecoration(labelText: t('groups.name'), hintText: t('groups.name_hint')),
                ),
              ),
            ],
          ),
          Row(
            children: [
              TextButton.icon(
                onPressed: _busy ? null : _pickPhoto,
                icon: const Icon(LucideIcons.image, size: 18),
                label: Text(_photo == null ? t('groups.add_photo') : t('groups.change_photo')),
              ),
              if (_photo != null)
                TextButton(onPressed: _busy ? null : () => setState(() => _photo = null), child: Text(t('groups.remove_photo'))),
            ],
          ),
          Text(t('groups.photo_hint'), style: font(12.5, height: 1.4, color: p.inkMuted)),
          const SizedBox(height: Space.s5),
          Text(t('groups.people'), style: AppText.heading(p.ink)),
          const SizedBox(height: 4),
          Text(t('groups.people_hint'), style: font(13.5, height: 1.4, color: p.inkMuted)),
          const SizedBox(height: Space.s3),
          _PeoplePicker(selected: _people, onChanged: (v) => setState(() => _people = v)),
          const SizedBox(height: Space.s5),
          LargeButton(label: t('groups.create'), busy: _busy, onPressed: _busy ? null : _create),
        ],
      ),
    );
  }
}

// ================================================================ Grup bilgisi

class GroupInfoScreen extends ConsumerStatefulWidget {
  const GroupInfoScreen({super.key, required this.id});
  final String id;

  @override
  ConsumerState<GroupInfoScreen> createState() => _GroupInfoScreenState();
}

class _GroupInfoScreenState extends ConsumerState<GroupInfoScreen> {
  String? _busy;

  void _refresh() {
    ref.invalidate(groupProvider(widget.id));
    ref.invalidate(groupMembersProvider(widget.id));
    ref.invalidate(groupsProvider);
  }

  Future<bool> _run(String what, Future<void> Function() fn, {String? done}) async {
    setState(() => _busy = what);
    try {
      await fn();
      _refresh();
      if (done != null && mounted) toast(context, done);
      return true;
    } catch (e) {
      if (mounted) toast(context, errorText(context, e));
      return false;
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  Future<bool> _confirm(String message, String ok, {bool danger = false}) async {
    final t = L10n.of(context);
    return await showDialog<bool>(
          context: context,
          builder: (c) => AlertDialog(
            content: Text(message),
            actions: [
              TextButton(onPressed: () => Navigator.pop(c, false), child: Text(t('common.cancel'))),
              TextButton(
                style: danger ? TextButton.styleFrom(foregroundColor: c.palette.danger) : null,
                onPressed: () => Navigator.pop(c, true),
                child: Text(ok),
              ),
            ],
          ),
        ) ??
        false;
  }

  Future<void> _rename(ChatGroup g) async {
    final t = L10n.of(context);
    final ctrl = TextEditingController(text: g.name);
    final name = await showDialog<String>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(t('groups.rename')),
        content: TextField(
          controller: ctrl,
          autofocus: true,
          maxLength: 60,
          textCapitalization: TextCapitalization.sentences,
          decoration: InputDecoration(labelText: t('groups.name')),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(c), child: Text(t('common.cancel'))),
          TextButton(onPressed: () => Navigator.pop(c, ctrl.text.trim()), child: Text(t('common.save'))),
        ],
      ),
    );
    ctrl.dispose();
    if (name == null || name.isEmpty || name == g.name) return;
    await _run('name', () => ref.read(apiProvider).patch<dynamic>('/groups/${g.id}', {'name': name}));
  }

  Future<void> _changePhoto(ChatGroup g) async {
    final f = await pickChatImage(ImageSource.gallery);
    if (f == null || !mounted) return;
    await _run('photo', () async {
      final key = await uploadMyImage(ref, f, 'group');
      if (key != null) await ref.read(apiProvider).put<dynamic>('/groups/${g.id}/photo', {'key': key});
    });
  }

  Future<void> _removePhoto(ChatGroup g) async {
    final t = L10n.of(context);
    if (!await _confirm(t('groups.remove_photo_confirm'), t('groups.remove_photo'), danger: true)) return;
    await _run('photo', () => ref.read(apiProvider).delete<dynamic>('/groups/${g.id}/photo'));
  }

  Future<void> _invite(ChatGroup g, List<GroupMember> members) async {
    final t = L10n.of(context);
    final picked = await showModalBottomSheet<List<UserCard>>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (c) => _InviteSheet(exclude: {for (final m in members) m.user.id}, max: 50 - members.length),
    );
    if (picked == null || picked.isEmpty || !mounted) return;
    setState(() => _busy = 'invite');
    try {
      final r = await ref.read(apiProvider).post<Map<String, dynamic>>('/groups/${g.id}/invites', {
        'usernames': [for (final u in picked) u.username],
      });
      _refresh();
      final invited = (r['invited'] as List?)?.length ?? 0;
      final skipped = ((r['skipped'] as List?) ?? const [])
          .map((e) => InviteSkip.fromJson(e as Map<String, dynamic>))
          .toList();
      if (!mounted) return;
      if (invited > 0) toast(context, t('groups.invited_n', {'count': invited}));
      await _showSkipped(context, skipped);
    } catch (e) {
      if (mounted) toast(context, errorText(context, e));
    } finally {
      if (mounted) setState(() => _busy = null);
    }
  }

  Future<void> _memberMenu(ChatGroup g, GroupMember m, bool isMe) async {
    final t = L10n.of(context);
    final p = context.palette;
    final choice = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (c) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: Avatar(name: m.user.displayName, url: m.user.avatarUrl, size: 36),
              title: Text(m.user.displayName, style: font(15.5, weight: 700, color: p.ink)),
              subtitle: Text('@${m.user.username}', style: font(13, color: p.inkMuted)),
            ),
            Divider(color: p.line, height: 1),
            if (!isMe)
              ListTile(
                leading: const Icon(LucideIcons.user),
                title: Text(t('groups.view_profile')),
                onTap: () => Navigator.pop(c, 'profile'),
              ),
            if (!m.invited)
              ListTile(
                leading: Icon(m.isAdmin ? LucideIcons.shieldOff : LucideIcons.shieldCheck),
                title: Text(t(m.isAdmin ? (isMe ? 'groups.step_down' : 'groups.remove_admin') : 'groups.make_admin')),
                onTap: () => Navigator.pop(c, m.isAdmin ? 'demote' : 'promote'),
              ),
            if (!isMe)
              ListTile(
                leading: Icon(m.invited ? LucideIcons.x : LucideIcons.userMinus, color: p.danger),
                title: Text(
                  t(m.invited ? 'groups.cancel_invite' : 'groups.remove_member'),
                  style: TextStyle(color: p.danger),
                ),
                onTap: () => Navigator.pop(c, 'remove'),
              ),
          ],
        ),
      ),
    );
    if (!mounted || choice == null) return;
    final api = ref.read(apiProvider);
    switch (choice) {
      case 'profile':
        context.push('/u/${m.user.username}');
      case 'promote' || 'demote':
        await _run(
          'role',
          () => api.patch<dynamic>('/groups/${g.id}/members/${m.user.id}', {'role': choice == 'promote' ? 'admin' : 'member'}),
        );
      case 'remove':
        if (m.invited) {
          await _run('remove', () => api.delete<dynamic>('/groups/${g.id}/invites/${m.user.id}'));
        } else if (await _confirm(t('groups.remove_confirm', {'name': m.user.displayName}), t('groups.remove_member'), danger: true)) {
          await _run('remove', () => api.delete<dynamic>('/groups/${g.id}/members/${m.user.id}'));
        }
    }
  }

  Future<void> _leave(ChatGroup g) async {
    final t = L10n.of(context);
    if (!await _confirm(t(g.isAdmin ? 'groups.leave_confirm_admin' : 'groups.leave_confirm'), t('groups.leave'), danger: true)) {
      return;
    }
    final ok = await _run('leave', () => ref.read(apiProvider).post<dynamic>('/groups/${g.id}/leave'));
    if (!ok || !mounted) return;
    ref.invalidate(messageUnreadProvider);
    if (_ChatScreenState.openGroups.contains(g.id)) {
      // Altta açık grup sohbeti de kapansın: sohbet ekranı bu olayı dinler
      ref.read(groupGoneProvider.notifier).gone(g.id, 'left');
    } else {
      final messenger = ScaffoldMessenger.of(context);
      context.pop();
      messenger.showSnackBar(SnackBar(content: Text(t('groups.gone_left'))));
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = L10n.of(context);
    final p = context.palette;
    // Sohbet ekranı açık değilse (ör. doğrudan açıldıysa) çıkarılınca bu ekran kendisi kapanır
    ref.listen(groupGoneProvider, (_, next) {
      if (next == null || next.id != widget.id || _ChatScreenState.openGroups.contains(widget.id) || !mounted) return;
      final messenger = ScaffoldMessenger.of(context);
      if (context.canPop()) context.pop();
      messenger.showSnackBar(SnackBar(content: Text(t('groups.gone_${next.reason}'))));
    });
    final me = ref.watch(authProvider).asData?.value;
    final async = ref.watch(groupProvider(widget.id));
    final g = async.asData?.value;
    final members = ref.watch(groupMembersProvider(widget.id)).asData?.value ?? const <GroupMember>[];
    if (g == null) {
      return Scaffold(
        appBar: AppBar(),
        body: async.hasError
            ? ErrorView(error: async.error!, onRetry: _refresh)
            : const Center(child: CircularProgressIndicator()),
      );
    }
    final active = members.where((m) => !m.invited).toList()
      ..sort((a, b) {
        if (a.user.id == me?.id) return -1;
        if (b.user.id == me?.id) return 1;
        if (a.isAdmin != b.isAdmin) return a.isAdmin ? -1 : 1;
        return a.user.displayName.toLowerCase().compareTo(b.user.displayName.toLowerCase());
      });
    final pending = members.where((m) => m.invited).toList();
    final admin = g.isAdmin;
    final width = MediaQuery.sizeOf(context).width;

    Widget memberRow(GroupMember m) {
      final isMe = m.user.id == me?.id;
      final canManage = admin && (!isMe || m.isAdmin);
      return ListTile(
        contentPadding: const EdgeInsets.symmetric(horizontal: 4),
        onTap: canManage ? () => _memberMenu(g, m, isMe) : (isMe ? null : () => context.push('/u/${m.user.username}')),
        leading: Opacity(
          opacity: m.invited ? 0.55 : 1,
          child: Avatar(name: m.user.displayName, url: m.user.avatarUrl, size: 42),
        ),
        title: Text(
          isMe ? '${m.user.displayName} (${t('messages.you')})' : m.user.displayName,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: font(15, weight: 600, color: p.ink),
        ),
        subtitle: Text(
          m.invited ? '@${m.user.username} · ${t('groups.invite_pending')}' : '@${m.user.username}',
          style: font(13, color: p.inkMuted),
        ),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (m.isAdmin && !m.invited)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(color: p.accentTint, borderRadius: BorderRadius.circular(Radii.pill)),
                child: Text(t('groups.admin'), style: font(12, weight: 700, color: p.accentText)),
              ),
            if (canManage) Icon(LucideIcons.ellipsisVertical, size: 18, color: p.inkMuted),
          ],
        ),
      );
    }

    return Scaffold(
      appBar: AppBar(title: Text(t('groups.info'))),
      body: RefreshIndicator(
        onRefresh: () async => _refresh(),
        child: ListView(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 40),
          children: [
            Center(
              child: g.photo != null
                  // Grup fotoğrafı kendi oranında, kırpılmadan
                  ? ConstrainedBox(
                      constraints: BoxConstraints(maxHeight: 240, maxWidth: width - 64),
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(Radii.photo),
                        child: AspectRatio(aspectRatio: g.photo!.ratio, child: NetPhoto(url: g.photo!.url, fit: BoxFit.contain)),
                      ),
                    )
                  : GroupAvatar(group: g, size: 96),
            ),
            if (admin) ...[
              const SizedBox(height: 6),
              Wrap(
                alignment: WrapAlignment.center,
                children: [
                  TextButton.icon(
                    onPressed: _busy != null ? null : () => _changePhoto(g),
                    icon: _busy == 'photo'
                        ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                        : const Icon(LucideIcons.camera, size: 18),
                    label: Text(g.photo == null ? t('groups.add_photo') : t('groups.change_photo')),
                  ),
                  if (g.photo != null)
                    TextButton(
                      onPressed: _busy != null ? null : () => _removePhoto(g),
                      child: Text(t('groups.remove_photo'), style: TextStyle(color: p.danger)),
                    ),
                ],
              ),
            ] else
              const SizedBox(height: 14),
            InkWell(
              borderRadius: BorderRadius.circular(Radii.box),
              onTap: admin && _busy == null ? () => _rename(g) : null,
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 8),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Flexible(
                      child: Text(g.name, textAlign: TextAlign.center, style: AppText.display(p.ink).copyWith(fontSize: 26)),
                    ),
                    if (admin) ...[
                      const SizedBox(width: 8),
                      Icon(LucideIcons.pencil, size: 18, color: p.inkMuted),
                    ],
                  ],
                ),
              ),
            ),
            Text(
              [
                t('groups.members_count', {'count': g.memberCount}),
                if (g.invitedCount > 0) t('groups.invited_count', {'count': g.invitedCount}),
              ].join(' · '),
              textAlign: TextAlign.center,
              style: font(14, color: p.inkMuted),
            ),
            const SizedBox(height: Space.s4),
            SurfaceCard(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
              child: SwitchListTile(
                contentPadding: const EdgeInsets.symmetric(horizontal: 4),
                secondary: Icon(g.muted ? LucideIcons.bellOff : LucideIcons.bell, color: p.ink),
                title: Text(t('groups.mute'), style: font(15, weight: 600, color: p.ink)),
                subtitle: Text(t('groups.mute_hint'), style: font(13, color: p.inkMuted)),
                value: g.muted,
                onChanged: _busy != null
                    ? null
                    : (v) => _run('mute', () => ref.read(apiProvider).patch<dynamic>('/groups/${g.id}/me', {'muted': v})),
              ),
            ),
            const SizedBox(height: Space.s3),
            SurfaceCard(
              padding: const EdgeInsets.fromLTRB(12, 14, 12, 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 4),
                    child: Text(t('groups.members_title', {'count': active.length}), style: AppText.heading(p.ink)),
                  ),
                  if (admin) ...[
                    const SizedBox(height: 6),
                    ListTile(
                      contentPadding: const EdgeInsets.symmetric(horizontal: 4),
                      onTap: _busy != null ? null : () => _invite(g, members),
                      leading: Container(
                        width: 42,
                        height: 42,
                        decoration: BoxDecoration(color: p.accentTint, shape: BoxShape.circle),
                        child: _busy == 'invite'
                            ? Padding(padding: const EdgeInsets.all(11), child: CircularProgressIndicator(strokeWidth: 2, color: p.accentText))
                            : Icon(LucideIcons.userPlus, size: 20, color: p.accentText),
                      ),
                      title: Text(t('groups.invite'), style: font(15, weight: 700, color: p.accentText)),
                    ),
                  ],
                  for (final m in active) memberRow(m),
                  if (pending.isNotEmpty) ...[
                    Divider(color: p.line, height: 20),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      child: Text(t('groups.pending_title', {'count': pending.length}), style: font(14, weight: 700, color: p.inkMuted)),
                    ),
                    for (final m in pending) memberRow(m),
                  ],
                ],
              ),
            ),
            if (admin) ...[
              const SizedBox(height: 10),
              Text(t('groups.admin_hint'), style: font(12.5, height: 1.4, color: p.inkMuted)),
            ],
            const SizedBox(height: Space.s4),
            FilledButton.icon(
              style: FilledButton.styleFrom(backgroundColor: p.surface, foregroundColor: p.danger, minimumSize: const Size.fromHeight(50)),
              onPressed: _busy != null ? null : () => _leave(g),
              icon: const Icon(LucideIcons.logOut, size: 18),
              label: BusyLabel(busy: _busy == 'leave', label: t('groups.leave')),
            ),
          ],
        ),
      ),
    );
  }
}

/// Davet için kişi seçme sayfası.
class _InviteSheet extends StatefulWidget {
  const _InviteSheet({required this.exclude, required this.max});
  final Set<String> exclude;
  final int max;

  @override
  State<_InviteSheet> createState() => _InviteSheetState();
}

class _InviteSheetState extends State<_InviteSheet> {
  List<UserCard> _people = const [];

  @override
  Widget build(BuildContext context) {
    final t = L10n.of(context);
    final p = context.palette;
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
      child: SizedBox(
        height: MediaQuery.sizeOf(context).height * 0.8,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: Text(t('groups.invite'), style: AppText.heading(p.ink)),
            ),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.symmetric(horizontal: 20),
                keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
                children: [
                  _PeoplePicker(
                    selected: _people,
                    exclude: widget.exclude,
                    max: widget.max < 0 ? 0 : widget.max,
                    onChanged: (v) => setState(() => _people = v),
                  ),
                ],
              ),
            ),
            SafeArea(
              top: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
                child: LargeButton(
                  label: _people.isEmpty ? t('groups.invite') : t('groups.invite_n', {'count': _people.length}),
                  onPressed: _people.isEmpty ? null : () => Navigator.pop(context, _people),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
