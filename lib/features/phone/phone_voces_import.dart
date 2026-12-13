part of 'phone_api.dart';

/// Bringing things into Voces Mundi from a phone, as the PC's Import
/// does: a card or lorebook file, a Soulkyn link, a backstory as text and
/// a Soulkyn chat export (.csv).
///
/// A file or link is read first and shown to the phone; what was read
/// waits on the phone's connection under a token until it says how to
/// save it, so nothing lands in the library before the human has seen it.
extension _PhoneVocesImport on PhoneApi {
  /// The most a phone sends as one file: a card PNG or a chat export.
  static const _maxImport = 30 * 1024 * 1024;

  /// Reads read but not yet saved, kept per phone; the oldest go first.
  static const _keepReads = 3;

  String _keepRead(_Client c, Object read) {
    while (c.imports.length >= _keepReads) {
      _forget(c, c.imports.keys.first);
    }
    final token = 'i${DateTime.now().microsecondsSinceEpoch}';
    c.imports[token] = read;
    return token;
  }

  void _forget(_Client c, String token) {
    final read = c.imports.remove(token);
    if (read is VocesImported) {
      unawaited(ImportTemp.remove(read.portrait?.path));
    }
  }

  T _readOf<T>(_Client c, Map<String, Object?> r) {
    final read = c.imports['${r['token']}'];
    if (read is! T) {
      throw const PhoneError('That import has run out. Pick it again.');
    }
    return read;
  }

  /// A file the phone picked: a Soulkyn chat export, or a card or
  /// lorebook (JSON or PNG).
  Future<Map<String, Object?>> _importFile(
    _Client c,
    Map<String, Object?> r,
  ) async {
    _needVoces();
    final Uint8List bytes;
    try {
      bytes = base64.decode('${r['data'] ?? ''}');
    } on FormatException {
      throw const PhoneError('That file didn\'t arrive whole.');
    }
    if (bytes.isEmpty) throw const PhoneError('That file is empty.');
    if (bytes.length > _maxImport) {
      throw const PhoneError('That file is too big to import (30 MB at most).');
    }
    final head = utf8.decode(
      bytes.sublist(0, min(bytes.length, 400)),
      allowMalformed: true,
    );
    final firstLine = head.replaceFirst('﻿', '').split('\n').first;
    try {
      if (SoulkynChat.isHeader(firstLine)) {
        final chat = SoulkynChat.parse(
          utf8.decode(bytes, allowMalformed: true),
        );
        return await _chatPreview(c, chat);
      }
      final dir = await ImportTemp.create();
      final ext = Pictures.imageExtensionOf(bytes) == 'png' ? '.png' : '.json';
      final stem = p
          .basenameWithoutExtension('${r['name'] ?? 'card'}')
          .replaceAll(RegExp(r'[^\w .-]'), '')
          .trim();
      final file = File(
        p.join(dir.path, '${stem.isEmpty ? 'card' : stem}$ext'),
      );
      await file.writeAsBytes(bytes, flush: true);
      final VocesImported read;
      try {
        read = await VocesImport.readFile(file);
      } finally {
        // A PNG card's picture is copied out by then; the folder goes once
        // the import is saved or forgotten (or at the next start).
        if (ext == '.json') unawaited(ImportTemp.remove(file.path));
      }
      return await _cardPreview(c, read);
    } on ImportException catch (e) {
      throw PhoneError(e.message);
    }
  }

  /// A Soulkyn link, read the quick way. Pages Soulkyn won't hand over
  /// that way, and your own characters' editor pages, need the browser
  /// window on the PC.
  Future<Map<String, Object?>> _importLink(
    _Client c,
    Map<String, Object?> r,
  ) async {
    _needVoces();
    final url = SoulkynLink.parse('${r['url'] ?? ''}');
    if (url == null) {
      throw const PhoneError(
        'That is not a Soulkyn character link. It looks like '
        'https://soulkyn.com/@name.',
      );
    }
    final reader = SoulkynLink();
    try {
      final card = await reader.fetch(url);
      return await _cardPreview(c, VocesImport.fromCard(null, card));
    } on SoulkynLinkFailed {
      throw const PhoneError(
        'Soulkyn didn\'t let VoxCordis read that page directly. On your PC, '
        'Import › A Soulkyn link can open it in a window (and sign you in '
        'for your own characters), or export the card there and pick the '
        'file here.',
      );
    } on ImportException catch (e) {
      throw PhoneError(e.message);
    } on Object catch (e) {
      throw PhoneError(
        'Soulkyn couldn\'t be reached: ${StorySession.short(e)}',
      );
    } finally {
      reader.close();
    }
  }

  Future<Map<String, Object?>> _cardPreview(
    _Client c,
    VocesImported read,
  ) async {
    if (read.isEmpty) {
      unawaited(ImportTemp.remove(read.portrait?.path));
      throw const PhoneError('There is no character or lorebook in this file.');
    }
    final card = read.card;
    final link = card == null || read.portrait != null
        ? null
        : (card.avatarUrl ?? card.avatars?.still);
    final book = read.lorebook;
    return {
      'token': _keepRead(c, read),
      if (card != null)
        'card': {
          'name': card.name,
          'game': read.looksLikeAGame,
          'line': read.character?.line ?? '',
          'pictureFrom': ?link?.host,
          'hasPicture': read.portrait != null,
        },
      if (book != null)
        'lorebook': {'name': book.name, 'entries': book.entries.length},
      'notes': read.notes,
    };
  }

  /// Saves a card or lorebook the phone was shown. When a name is taken
  /// and the phone gave none for it, nothing is saved and the answer
  /// says which name to ask for.
  Future<Map<String, Object?>> _importSave(
    _Client c,
    Map<String, Object?> r,
  ) async {
    _needVoces();
    final token = '${r['token']}';
    var read = _readOf<VocesImported>(c, r);
    final data = _vocesData();
    await data.reload();
    if (read.card != null && r['picture'] == true && read.portrait == null) {
      read = await _withPicture(read);
      // Kept fetched, should a name have to be asked first.
      c.imports[token] = read;
    }
    if (read.card != null && r['world'] == true) {
      read = VocesImport.asWorld(read);
    }
    final names = r['names'] is Map
        ? (r['names'] as Map).cast<String, Object?>()
        : const <String, Object?>{};
    final named = _named(read, data, names);
    if (named.clash case final clash?) return {'clash': clash};
    final got = await VocesImport.save(named.read!, data.library);
    _forget(c, token);
    _libraryChanged();
    return {
      'world': ?got.world?.id,
      'character': ?got.character?.id,
      'lorebook': ?got.lorebook?.id,
      'name': got.world?.name ?? got.character?.name ?? got.lorebook?.name,
      'cast': got.cast.length,
      'notes': got.notes,
    };
  }

  /// The picture a card only links to, fetched now that the human asked.
  Future<VocesImported> _withPicture(VocesImported read) async {
    final card = read.card!;
    final url = card.avatarUrl ?? card.avatars?.still;
    if (url == null || read.portrait != null) return read;
    final download = AvatarDownload();
    try {
      final file = await download.fetch(url);
      return VocesImported(
        character: read.character,
        portrait: file,
        lorebook: read.lorebook,
        notes: read.notes,
        card: read.card,
      );
    } on Object {
      return VocesImported(
        character: read.character,
        lorebook: read.lorebook,
        notes: [...read.notes, 'Its picture couldn\'t be downloaded.'],
        card: read.card,
      );
    } finally {
      download.close();
    }
  }

  /// [read] with the names the phone picked where the library already has
  /// one, as the PC's Import does: an old one is never replaced. A clash
  /// the phone hasn't named yet comes back as {kind, name, suggest}.
  ({VocesImported? read, Map<String, Object?>? clash}) _named(
    VocesImported read,
    VocesData data,
    Map<String, Object?> names,
  ) {
    String key(String s) => s.trim().toLowerCase();
    String free(String name, Set<String> taken) {
      var out = name;
      for (var n = 2; taken.contains(key(out)); n++) {
        out = '$name $n';
      }
      return out;
    }

    Map<String, Object?>? ask(String kind, String name, Set<String> taken) => {
      'kind': kind,
      'name': name,
      'suggest': free(name, taken),
    };

    /// The name to use, or null when the phone has to be asked.
    String? pick(String kind, String name, Set<String> taken) {
      if (!taken.contains(key(name))) return name;
      final given = '${names[kind] ?? ''}'.trim();
      if (given.isEmpty || taken.contains(key(given))) return null;
      return given;
    }

    var character = read.character;
    var book = read.lorebook;
    var world = read.world;
    if (world != null) {
      final taken = {for (final w in data.worlds) key(w.name)};
      final name = pick('world', world.name, taken);
      if (name == null) {
        return (read: null, clash: ask('world', world.name, taken));
      }
      if (book != null && book.name == '${world.name} lore') {
        book = book.copyWith(name: '$name lore');
      }
      world = world.copyWith(name: name);
    }
    // People a world brings get a number when the name is taken.
    final people = {for (final ch in data.characters) key(ch.name)};
    final cast = <VocesCharacter>[];
    for (final ch in read.cast) {
      final name = free(ch.name, people);
      people.add(key(name));
      cast.add(ch.copyWith(name: name));
    }
    if (character != null) {
      final taken = {for (final ch in data.characters) key(ch.name)};
      final name = pick('character', character.name, taken);
      if (name == null) {
        return (read: null, clash: ask('character', character.name, taken));
      }
      if (book != null && book.name == "${character.name}'s lore") {
        book = book.copyWith(name: "$name's lore");
      }
      character = character.copyWith(name: name);
    }
    if (book != null) {
      final taken = {for (final b in data.lorebooks) key(b.name)};
      final name = pick('lorebook', book.name, taken);
      if (name == null) {
        return (read: null, clash: ask('lorebook', book.name, taken));
      }
      book = book.copyWith(name: name);
    }
    return (
      read: VocesImported(
        character: character,
        portrait: read.portrait,
        lorebook: book,
        notes: read.notes,
        world: world,
        cast: cast,
      ),
      clash: null,
    );
  }

  // ------------------------------------------------- a backstory as text

  ({BackstoryPlan plan, VocesWorld? into}) _backstoryPlan(
    VocesData data,
    Map<String, Object?> r,
  ) {
    final intoId = '${r['into'] ?? ''}';
    final into = intoId.isEmpty ? null : data.world(intoId);
    if (intoId.isNotEmpty && into == null) {
      throw const PhoneError('That world is gone.');
    }
    final flipped = {
      if (r['flipped'] is List)
        for (final t in r['flipped'] as List) '$t',
    };
    final base = BackstoryImport.plan(
      '${r['text'] ?? ''}',
      into: into,
      startInSetting: into == null || into.setting.trim().isEmpty
          ? true
          : r['startInSetting'] == true,
      taken: {for (final ch in data.characters) ch.name.toLowerCase()},
    );
    final plan = base.withEntries([
      for (final e in base.entries)
        e.copyWith(always: e.always != flipped.contains(e.title)),
    ]);
    return (plan: plan, into: into);
  }

  /// What a pasted backstory would add, before anything is saved.
  Future<Map<String, Object?>> _backstoryPreview(Map<String, Object?> r) async {
    _needVoces();
    final data = _vocesData();
    await data.reload();
    final (:plan, :into) = _backstoryPlan(data, r);
    String snip(String t, [int n = 160]) {
      final one = t.replaceAll(RegExp(r'\s+'), ' ').trim();
      return one.length <= n ? one : '${one.substring(0, n).trim()}…';
    }

    return {
      'cut': '${r['text'] ?? ''}'.length > BackstoryImport.maxChars,
      'max': BackstoryImport.maxChars,
      'hasSetting': (into?.setting.trim() ?? '').isNotEmpty,
      'settingAdded': plan.settingAdded.length,
      'settingAfter': plan.settingAfter.length,
      'settingStart': snip(plan.settingAdded),
      'entries': [
        for (final e in plan.entries)
          {
            'title': e.title,
            'chars': e.text.length,
            'keys': e.keys.take(4).toList(),
            'always': e.always,
          },
      ],
      'people': [
        for (final ppl in plan.people)
          {'name': ppl.name, 'text': snip(ppl.text)},
      ],
      'skipped': plan.skippedPeople,
      'alwaysChars': plan.alwaysChars,
      'empty': plan.isEmpty,
    };
  }

  Future<Map<String, Object?>> _backstorySave(Map<String, Object?> r) async {
    _needVoces();
    final data = _vocesData();
    await data.reload();
    final (:plan, :into) = _backstoryPlan(data, r);
    if (plan.isEmpty) throw const PhoneError('There is nothing to import yet.');
    final newName = '${r['name'] ?? ''}'.trim();
    if (into == null) {
      if (newName.isEmpty) throw const PhoneError('Give the new world a name.');
      final all = await data.library.worlds();
      if (all.any(
        (w) => w.name.trim().toLowerCase() == newName.toLowerCase(),
      )) {
        throw const PhoneError(
          'A world with this name exists. Pick another, or add to that world.',
        );
      }
    }
    final ticked = {
      if (r['people'] is List)
        for (final n in r['people'] as List) '$n',
    };
    final got = await BackstoryImport.apply(
      plan,
      data.library,
      into: into,
      newName: newName,
      adult: r['adult'] == true && services.settings.value.vocesMature,
      peopleNames: ticked,
    );
    _libraryChanged();
    return {
      'world': got.world!.id,
      'name': got.world!.name,
      'cast': got.cast.length,
      'notes': got.notes,
    };
  }

  // ------------------------------------------- a Soulkyn chat as a story

  Future<Map<String, Object?>> _chatPreview(_Client c, SoulkynChat chat) async {
    final data = _vocesData();
    await data.reload();
    final persona = chat.persona.toLowerCase();
    final kyn = chat.kynName.toLowerCase();
    final player = data.characters
        .where((ch) => ch.name.toLowerCase() == persona)
        .firstOrNull;
    final world =
        data.worlds.where((w) => w.name.toLowerCase() == kyn).firstOrNull ??
        data.worlds.firstOrNull;
    return {
      'token': _keepRead(c, chat),
      'chat': {
        'kyn': chat.kynName,
        'persona': chat.persona,
        'messages': chat.lines.length,
        'first': chat.first.millisecondsSinceEpoch,
        'last': chat.last.millisecondsSinceEpoch,
        'game': chat.looksLikeAGame,
        'worlds': [
          for (final w in data.worlds) {'id': w.id, 'name': w.name},
        ],
        'players': [
          for (final ch in data.characters)
            {'id': ch.id, 'name': ch.name, 'line': ch.line},
        ],
        'world': ?world?.id,
        'player': ?player?.id,
        'mature': data.mature(),
      },
    };
  }

  /// Saves a chat the phone was shown as a story; the phone opens it.
  Future<Map<String, Object?>> _chatSave(
    _Client c,
    Map<String, Object?> r,
  ) async {
    _needVoces();
    final chat = _readOf<SoulkynChat>(c, r);
    final data = _vocesData();
    await data.reload();
    final how = '${r['how']}';
    VocesWorld? world;
    if (how == 'existing') {
      world = data.world('${r['world'] ?? ''}');
      if (world == null) throw const PhoneError('Pick a world for it.');
    }
    final playerId = '${r['player'] ?? ''}';
    final player = playerId.isEmpty ? null : data.character(playerId);
    if (playerId.isNotEmpty && player == null) {
      throw const PhoneError('That character is gone.');
    }
    final title = '${r['title'] ?? ''}'.trim();
    if (title.isEmpty) throw const PhoneError('Give the story a title.');
    final adult = r['adult'] == true && data.mature();
    final story = await VocesChatImport.save(
      chat,
      data.library,
      openLog: services.openStoryLog,
      world: world,
      narratorLed: how != 'character',
      adult: adult,
      player: player,
      title: title,
    );
    c.imports.remove('${r['token']}');
    _libraryChanged();
    return {'story': story.id, 'title': story.title};
  }
}
