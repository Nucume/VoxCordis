part of 'phone_api.dart';

/// Making and changing the Voces Mundi library from a phone: worlds,
/// characters and lorebooks, their pictures, drafts and the model's help
/// ("Describe it", Suggest, "Write it for me", "Draw it"), the same as the
/// editors on the PC.
extension _PhoneVocesLibrary on PhoneApi {
  static const _maxPicture = 20 * 1024 * 1024;

  String _draftKeyOf(Map<String, Object?> r) {
    final kind = switch ('${r['kind']}') {
      'character' => 'character',
      'lorebook' => 'lorebook',
      _ => 'world',
    };
    final id = '${r['id'] ?? ''}';
    // Ids are folder names the library made: letters, digits, dashes.
    if (!RegExp(r'^[\w-]*$').hasMatch(id)) {
      throw const PhoneError('That is not one of yours.');
    }
    return VocesLibrary.draftKey(kind, id);
  }

  Map<String, Object?> _ref(_Client c, File? f) => {
    if (f != null && f.existsSync()) 'picture': c.ref(f.path),
  };

  Map<String, Object?>? _draftOf(_Client c, VocesLibrary lib, String key) {
    final d = lib.draft(key);
    if (d == null) return null;
    return {
      'item': d.item,
      'cleared': d.cleared,
      'saved': d.saved?.millisecondsSinceEpoch,
      ..._ref(c, d.picture),
    };
  }

  List<Map<String, Object?>> _people(_Client c, VocesData data) => [
    for (final ch in data.characters)
      {
        'id': ch.id,
        'name': ch.name,
        'line': ch.line,
        'visits': ch.visits,
        'art': _PhoneVoces._art(ch.name, ch.art),
        ..._ref(c, data.library.portraitOf(ch)),
      },
  ];

  /// A world to show or change; an empty [id] for a new one.
  Future<Map<String, Object?>> _worldInfo(_Client c, String id) async {
    _needVoces();
    final data = _vocesData();
    await data.reload();
    final lib = data.library;
    final w = id.isEmpty ? null : data.world(id);
    if (id.isNotEmpty && w == null) {
      throw const PhoneError('That world is gone.');
    }
    return {
      'world': w?.toJson(),
      if (w != null) 'art': _PhoneVoces._art(w.name, w.art),
      if (w != null) ..._ref(c, lib.worldPicture(w)),
      'stories': [
        for (final s in data.stories)
          if (w != null && s.worldId == w.id)
            {
              'id': s.id,
              'title': s.title,
              'player': s.playerName,
              'turns': s.turns,
              'at': s.lastPlayed.millisecondsSinceEpoch,
            },
      ],
      'characters': _people(c, data),
      'lorebooks': [
        for (final b in data.lorebooks)
          {'id': b.id, 'name': b.name, 'entries': b.entries.length},
      ],
      'tags': {
        'all': WorldTags.all,
        'mature': WorldTags.mature,
        'max': WorldTags.max,
        'means': {
          for (final e in WorldTags.meanings.entries) e.key: e.value.means,
        },
      },
      'mature': services.settings.value.vocesMature,
      'maxExamples': VocesWorld.maxExamples,
      'maxExampleChars': VocesWorld.maxExampleChars,
      'draft': _draftOf(c, lib, VocesLibrary.draftKey('world', w?.id)),
    };
  }

  /// A picture the phone picked for a world or character: one it was sent
  /// (a drawing or a draft's), an upload, or "none". Null keeps the old.
  Future<({File? file, bool clear})?> _pictureFrom(
    _Client c,
    VocesLibrary lib,
    Object? v,
  ) async {
    if (v is! Map) return null;
    if (v['clear'] == true) return (file: null, clear: true);
    if (v['ref'] case final String ref) {
      final path = c.refs[ref];
      if (path == null ||
          !(p.isWithin(lib.drawingFolder, path) ||
              p.isWithin(lib.draftsFolder, path)) ||
          !File(path).existsSync()) {
        throw const PhoneError('That picture is gone. Pick it again.');
      }
      return (file: File(path), clear: false);
    }
    if (v['data'] case final String data) {
      final Uint8List bytes;
      try {
        bytes = base64.decode(data);
      } on FormatException {
        throw const PhoneError('That picture didn\'t arrive whole.');
      }
      if (bytes.length > _maxPicture) {
        throw const PhoneError('That picture is too big (20 MB at most).');
      }
      final ext = _pictureKind(bytes);
      if (ext == null) {
        throw const PhoneError('Pick a JPEG, PNG or WebP picture.');
      }
      final dir = Directory(lib.drawingFolder);
      await dir.create(recursive: true);
      final f = File(
        p.join(dir.path, 'phone-${DateTime.now().microsecondsSinceEpoch}$ext'),
      );
      await f.writeAsBytes(bytes, flush: true);
      return (file: f, clear: false);
    }
    return null;
  }

  /// The file kind of a picture by its first bytes, or null when it's
  /// none VoxCordis shows.
  static String? _pictureKind(Uint8List b) {
    bool at(int i, List<int> sig) =>
        b.length >= i + sig.length &&
        [for (var k = 0; k < sig.length; k++) b[i + k]].join(',') ==
            sig.join(',');
    if (at(0, [0xFF, 0xD8, 0xFF])) return '.jpg';
    if (at(0, [0x89, 0x50, 0x4E, 0x47])) return '.png';
    if (at(0, [0x52, 0x49, 0x46, 0x46]) && at(8, [0x57, 0x45, 0x42, 0x50])) {
      return '.webp';
    }
    return null;
  }

  Map<String, Object?> _itemOf(Map<String, Object?> r) {
    final item = r['item'];
    if (item is! Map) throw const PhoneError('Nothing to save.');
    return item.cast<String, Object?>();
  }

  Future<Map<String, Object?>> _saveWorld(
    _Client c,
    Map<String, Object?> r,
  ) async {
    _needVoces();
    final data = _vocesData();
    await data.reload();
    final lib = data.library;
    final item = _itemOf(r);
    final id = '${item['id'] ?? ''}';
    final old = id.isEmpty ? null : data.world(id);
    if (id.isNotEmpty && old == null) {
      throw const PhoneError('That world is gone.');
    }
    var w = VocesWorld.fromJson({
      ...?old?.toJson(),
      ...item,
      // Kept from the library, never from the phone.
      'id': old?.id ?? '',
      'picture': old?.picture,
      'source': old?.source ?? '',
      'created': (old?.created ?? DateTime.now()).toIso8601String(),
    });
    if (w.name.trim().isEmpty) throw const PhoneError('Give the world a name.');
    final mature = services.settings.value.vocesMature;
    if (w.adult && !mature && !(old?.adult ?? false)) {
      throw const PhoneError(
        'Turn on Mature content in Settings on your PC first.',
      );
    }
    final people = {for (final ch in data.characters) ch.id};
    final books = {for (final b in data.lorebooks) b.id};
    w = w.copyWith(
      name: w.name.trim(),
      // Mature tags belong to 18+ worlds only.
      tags: [
        for (final t in w.tags)
          if (w.adult || !WorldTags.mature.contains(t)) t,
      ],
      chatExamples: [
        for (final x in w.chatExamples.take(VocesWorld.maxExamples))
          if (x.trim().isNotEmpty)
            x.length > VocesWorld.maxExampleChars
                ? x.substring(0, VocesWorld.maxExampleChars)
                : x,
      ],
      castIds: [
        for (final x in w.castIds)
          if (people.contains(x)) x,
      ],
      lorebookIds: [
        for (final x in w.lorebookIds)
          if (books.contains(x)) x,
      ],
      openings: [
        for (final o in w.openings)
          if (o.text.trim().isNotEmpty) o,
      ],
    );
    final pic = await _pictureFrom(c, lib, r['picture']);
    var saved = await lib.saveWorld(w);
    if (pic?.file case final f?) {
      final name = await lib.adoptWorldPicture(saved.id, f);
      saved = await lib.saveWorld(saved.copyWith(picture: name));
      _dropTry(lib, f);
    } else if (pic?.clear == true && saved.picture != null) {
      await lib.removeWorldPicture(saved.id);
      saved = await lib.saveWorld(saved.copyWith(clearPicture: true));
    }
    await lib.dropDraft(VocesLibrary.draftKey('world', old?.id));
    _libraryChanged();
    return {'id': saved.id};
  }

  /// A drawing or upload once it's adopted: the copy in the drawing folder
  /// goes (a draft's picture goes with its draft).
  void _dropTry(VocesLibrary lib, File f) {
    if (!p.isWithin(lib.drawingFolder, f.path)) return;
    unawaited(f.delete().then((_) {}, onError: (_) {}));
  }

  /// Someone to show or change; an empty [id] for someone new.
  Future<Map<String, Object?>> _characterInfo(_Client c, String id) async {
    _needVoces();
    final data = _vocesData();
    await data.reload();
    final lib = data.library;
    final ch = id.isEmpty ? null : data.character(id);
    if (id.isNotEmpty && ch == null) throw const PhoneError('They are gone.');
    return {
      'character': ch?.toJson(),
      if (ch != null) 'art': _PhoneVoces._art(ch.name, ch.art),
      if (ch != null) ..._ref(c, lib.portraitOf(ch)),
      'worlds': [
        for (final w in data.worlds)
          if (ch != null && w.castIds.contains(ch.id))
            {'id': w.id, 'name': w.name},
      ],
      'stories': [
        for (final s in data.stories)
          if (ch != null && s.playerId == ch.id)
            {'id': s.id, 'title': s.title, 'how': 'You play them'}
          else if (ch != null &&
              (data.world(s.worldId)?.castIds.contains(ch.id) ?? false))
            {'id': s.id, 'title': s.title, 'how': 'The AI plays them'},
      ],
      'parts': CharacterDescriber.parts,
      'draft': _draftOf(c, lib, VocesLibrary.draftKey('character', ch?.id)),
    };
  }

  Future<Map<String, Object?>> _saveCharacter(
    _Client c,
    Map<String, Object?> r,
  ) async {
    _needVoces();
    final data = _vocesData();
    await data.reload();
    final lib = data.library;
    final item = _itemOf(r);
    final id = '${item['id'] ?? ''}';
    final old = id.isEmpty ? null : data.character(id);
    if (id.isNotEmpty && old == null) throw const PhoneError('They are gone.');
    var ch = VocesCharacter.fromJson({
      ...?old?.toJson(),
      ...item,
      'id': old?.id ?? '',
      'portrait': old?.portrait,
      'source': old?.source ?? '',
      'created': (old?.created ?? DateTime.now()).toIso8601String(),
    });
    if (ch.name.trim().isEmpty) throw const PhoneError('Give them a name.');
    final taken = data.characters.any(
      (x) =>
          x.id != old?.id &&
          x.name.trim().toLowerCase() == ch.name.trim().toLowerCase(),
    );
    if (taken) {
      throw PhoneError('${ch.name.trim()} is already in your Characters.');
    }
    ch = ch.copyWith(
      name: ch.name.trim(),
      sections: [
        for (final s in ch.sections)
          if (s.text.trim().isNotEmpty || s.heading.trim().isNotEmpty) s,
      ],
    );
    final pic = await _pictureFrom(c, lib, r['picture']);
    var saved = await lib.saveCharacter(ch);
    if (pic?.file case final f?) {
      final name = await lib.adoptPortrait(saved.id, f);
      saved = await lib.saveCharacter(saved.copyWith(portrait: name));
      _dropTry(lib, f);
    } else if (pic?.clear == true && saved.portrait != null) {
      await lib.removePortrait(saved.id);
      saved = await lib.saveCharacter(saved.copyWith(clearPortrait: true));
    }
    await lib.dropDraft(VocesLibrary.draftKey('character', old?.id));
    _libraryChanged();
    return {'id': saved.id};
  }

  Future<Map<String, Object?>> _lorebookInfo(String id) async {
    _needVoces();
    final data = _vocesData();
    await data.reload();
    final b = id.isEmpty ? null : data.lorebook(id);
    if (id.isNotEmpty && b == null) {
      throw const PhoneError('That lorebook is gone.');
    }
    return {
      'lorebook': b?.toJson(),
      'worlds': [
        for (final w in data.worlds)
          if (b != null && w.lorebookIds.contains(b.id))
            {'id': w.id, 'name': w.name},
      ],
    };
  }

  Future<Map<String, Object?>> _saveLorebook(Map<String, Object?> r) async {
    _needVoces();
    final data = _vocesData();
    await data.reload();
    final item = _itemOf(r);
    final id = '${item['id'] ?? ''}';
    final old = id.isEmpty ? null : data.lorebook(id);
    if (id.isNotEmpty && old == null) {
      throw const PhoneError('That lorebook is gone.');
    }
    final b = Lorebook.fromJson({
      ...?old?.toJson(),
      ...item,
      'id': old?.id ?? '',
      'source': old?.source ?? '',
    });
    if (b.name.trim().isEmpty) throw const PhoneError('Give it a name.');
    final saved = await data.library.saveLorebook(
      b.copyWith(
        name: b.name.trim(),
        entries: [
          for (final e in b.entries)
            if (e.text.trim().isNotEmpty || e.title.trim().isNotEmpty) e,
        ],
      ),
    );
    _libraryChanged();
    return {'id': saved.id};
  }

  /// Which entries of a lorebook a line from a story calls up.
  Future<Map<String, Object?>> _tryLore(Map<String, Object?> r) async {
    final entries = [
      for (final e in (r['entries'] is List ? r['entries'] as List : const []))
        if (e is Map) LoreEntry.fromJson(e),
    ];
    final line = '${r['line'] ?? ''}';
    final hit = line.trim().length < 3
        ? const <LoreEntry>[]
        : LoreMatch.match(line, entries);
    return {
      'hits': [
        for (var i = 0; i < entries.length; i++)
          if (hit.contains(entries[i])) i,
      ],
    };
  }

  /// Deletes a world, character or lorebook. Worlds that cast the
  /// character or use the lorebook lose it; started stories keep their
  /// own copies.
  Future<Map<String, Object?>> _deleteItem(String kind, String id) async {
    _needVoces();
    final lib = _vocesData().library;
    final worlds = await lib.worlds();
    switch (kind) {
      case 'world':
        if (!worlds.any((w) => w.id == id)) {
          throw const PhoneError('That world is gone.');
        }
        await lib.deleteWorld(id);
      case 'character':
        if (!(await lib.characters()).any((c) => c.id == id)) {
          throw const PhoneError('They are gone.');
        }
        for (final w in worlds) {
          if (w.castIds.contains(id)) {
            await lib.saveWorld(
              w.copyWith(castIds: [...w.castIds]..remove(id)),
            );
          }
        }
        await lib.deleteCharacter(id);
      case 'lorebook':
        if (!(await lib.lorebooks()).any((b) => b.id == id)) {
          throw const PhoneError('That lorebook is gone.');
        }
        for (final w in worlds) {
          if (w.lorebookIds.contains(id)) {
            await lib.saveWorld(
              w.copyWith(lorebookIds: [...w.lorebookIds]..remove(id)),
            );
          }
        }
        await lib.deleteLorebook(id);
    }
    _libraryChanged();
    return const {};
  }

  /// Keeps what the phone typed as a draft, the same one the PC editor
  /// offers when it opens next.
  Future<Map<String, Object?>> _keepDraft(
    _Client c,
    Map<String, Object?> r,
  ) async {
    _needVoces();
    final lib = _vocesData().library;
    final pic = await _pictureFrom(c, lib, r['picture']);
    final kept = lib.keepDraft(
      _draftKeyOf(r),
      _itemOf(r),
      picture: pic?.file,
      cleared: pic?.clear ?? false,
    );
    return {..._ref(c, kept)};
  }

  /// The PC window's Voces Mundi reads the library again.
  void _libraryChanged() => services.vocesChanged.value++;

  /// The chat model's help in the editors.
  Future<Map<String, Object?>> _vocesAi(Map<String, Object?> r) async {
    _needVoces();
    final adult = r['adult'] == true && services.settings.value.vocesMature;
    String text(String k) => '${r[k] ?? ''}';
    try {
      switch ('${r['what']}') {
        case 'describeWorld':
          final reply = await services.models.ask(
            WorldDescriber.instructions(adult: adult),
            WorldDescriber.brief(text('idea'), adult: adult),
            maxTokens: 1800,
            what: 'Describe the world',
          );
          final got = WorldDescriber.parse(reply, adult: adult);
          if (got == null) break;
          return {
            'name': got.name,
            'line': got.line,
            'setting': got.setting,
            'tags': got.tags,
            if (got.opening case final o?) 'opening': o.toJson(),
          };
        case 'describeCharacter':
          final reply = await services.models.ask(
            CharacterDescriber.instructions(adult: adult),
            CharacterDescriber.brief(text('idea'), adult: adult),
            maxTokens: 1600,
            what: 'Describe the character',
          );
          final got = CharacterDescriber.parse(reply);
          if (got == null) break;
          return {
            'name': got.name,
            'pronouns': got.pronouns,
            'line': got.line,
            'tags': got.traits,
            'looksTags': got.looksTags,
            'sections': [for (final s in got.sections) s.toJson()],
          };
        case 'tags':
          final reply = await services.models.ask(
            TagSuggester.instructions(adult: adult),
            TagSuggester.brief(
              name: text('name'),
              line: text('line'),
              setting: text('setting'),
            ),
            maxTokens: 600,
            what: 'Suggest world tags',
            exact: true,
          );
          final got = TagSuggester.parse(reply, adult: adult);
          if (got.isEmpty) break;
          return {'tags': got};
        case 'opening':
          final world = r['world'] is Map
              ? VocesWorld.fromJson(r['world'] as Map)
              : const VocesWorld(id: '', name: '');
          final data = _vocesData();
          await data.reload();
          final reply = await services.models.ask(
            OpeningWriter.instructions,
            OpeningWriter.brief(
              world: world,
              cast: [
                for (final ch in data.characters)
                  if (world.castIds.contains(ch.id)) ch,
              ],
              idea: text('idea'),
            ),
            what: 'Write an opening',
          );
          final o = OpeningWriter.parse(reply);
          if (o == null) break;
          return o.toJson();
        case 'looks':
          final looks = text('looks').trim();
          if (looks.isEmpty) {
            throw const PhoneError(
              'Write how they look in the Looks part first.',
            );
          }
          final reply = await services.models.ask(
            LooksTags.fromLooksInstructions,
            LooksTags.fromLooksBrief(looks, pronouns: text('pronouns')),
            maxTokens: 300,
            what: 'Looks tags',
            exact: true,
          );
          final tags = LooksTags.parse(reply);
          if (tags.isEmpty) break;
          return {'looksTags': tags};
        case 'art':
          final seed = r['seed'];
          return _PhoneVoces._art(
            text('name'),
            seed is num ? seed.toInt() : null,
          );
        case 'prompt':
          final item = r['item'] is Map ? r['item'] as Map : const {};
          if (r['kind'] == 'character') {
            final ch = VocesCharacter.fromJson(item);
            return {
              'prompt': characterPrompt(
                pronouns: ch.pronouns,
                looksTags: ch.looksTags,
                sections: ch.sections,
              ),
            };
          }
          final w = VocesWorld.fromJson(item);
          return {
            'prompt': worldPrompt(
              tags: w.tags,
              line: w.line,
              setting: w.setting,
            ),
          };
        default:
          throw const PhoneError('Unknown help.');
      }
    } on PhoneError {
      rethrow;
    } on Object catch (e) {
      throw PhoneError('Couldn\'t reach the model: ${StorySession.short(e)}');
    }
    throw const PhoneError('The model gave nothing usable. Try again.');
  }

  /// "Draw it": draws [prompt] with the picture model Drawing uses, and
  /// gives the phone the picture to keep or draw again.
  Future<Map<String, Object?>> _vocesDraw(
    _Client c,
    Map<String, Object?> r,
  ) async {
    _needVoces();
    final s = services.settings.value;
    final prompt = '${r['prompt'] ?? ''}'.trim();
    if (prompt.isEmpty) throw const PhoneError('Say what to draw first.');
    if (s.imageEngine == ImageEngineChoice.off) {
      throw const PhoneError(
        'Turn on drawing in Settings → Images on your PC first.',
      );
    }
    final ready = services.imageEngine.available(s);
    if (ready.isEmpty) {
      throw const PhoneError(
        'Download a picture model in Settings → Images on your PC first.',
      );
    }
    final model =
        ready.where((m) => m.id == s.draw.model).firstOrNull ??
        ImageCatalog.defaultFor(s, ready)!;
    final lib = _vocesData().library;
    final job = services.imageEngine.draw(
      DrawJob(
        DrawRequest(
          model: model,
          prompt: prompt,
          shape: r['shape'] == 'landscape' ? 'landscape' : 'portrait',
        ),
        folder: lib.drawingFolder,
        forChat: false,
      ),
    );
    c.jobs.add(job);
    _drawingChanged();
    try {
      final file = await job.done;
      return {'ref': c.ref(file.path)};
    } on Object catch (e) {
      throw PhoneError('It couldn\'t be drawn: ${StorySession.short(e)}');
    } finally {
      c.jobs.remove(job);
      _drawingChanged();
      // Drawing let the chat model go; have it ready again.
      services.runtime.ensureReady(services.settings.value).ignore();
    }
  }
}
