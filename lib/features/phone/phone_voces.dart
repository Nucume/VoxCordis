part of 'phone_api.dart';

/// Voces Mundi for a phone: the library (stories, worlds, characters,
/// lorebooks) and playing a story. A story a phone plays is the same
/// [StorySession] the window shows ([AppServices.openStory]), kept on
/// [_Client.story] while the phone has it open.
extension _PhoneVoces on PhoneApi {
  /// Every `voces…` and `story.…` request.
  Future<Map<String, Object?>> _voces(
    _Client c,
    String op,
    Map<String, Object?> r,
  ) async {
    switch (op) {
      case 'voces':
        return _vocesHome(c);
      case 'voces.new':
        return _newStoryInfo(c, '${r['world']}');
      case 'voces.start':
        return _startStory(c, r);
      case 'voces.open':
        return _openStory(c, '${r['story']}', r);
      case 'voces.close':
        await _leaveStory(c);
        return const {};
      case 'voces.rename':
        return _renameStory('${r['story']}', '${r['title'] ?? ''}');
      case 'voces.delete':
        return _deleteStory(c, '${r['story']}');
      // The library: worlds, characters, lorebooks (phone_voces_library).
      case 'voces.world':
        return _worldInfo(c, '${r['id'] ?? ''}');
      case 'voces.world.save':
        return _saveWorld(c, r);
      case 'voces.world.delete':
        return _deleteItem('world', '${r['id']}');
      case 'voces.character':
        return _characterInfo(c, '${r['id'] ?? ''}');
      case 'voces.character.save':
        return _saveCharacter(c, r);
      case 'voces.character.delete':
        return _deleteItem('character', '${r['id']}');
      case 'voces.lorebook':
        return _lorebookInfo('${r['id'] ?? ''}');
      case 'voces.lorebook.save':
        return _saveLorebook(r);
      case 'voces.lorebook.delete':
        return _deleteItem('lorebook', '${r['id']}');
      case 'voces.lore.try':
        return _tryLore(r);
      case 'voces.draft.keep':
        return _keepDraft(c, r);
      case 'voces.draft.drop':
        await _vocesData().library.dropDraft(_draftKeyOf(r));
        return const {};
      case 'voces.ai':
        return _vocesAi(r);
      case 'voces.import.file':
        return _importFile(c, r);
      case 'voces.import.link':
        return _importLink(c, r);
      case 'voces.import.save':
        return _importSave(c, r);
      case 'voces.import.drop':
        _forget(c, '${r['token']}');
        return const {};
      case 'voces.backstory.plan':
        return _backstoryPreview(r);
      case 'voces.backstory.save':
        return _backstorySave(r);
      case 'voces.chat.save':
        return _chatSave(c, r);
      case 'voces.draw':
        return _vocesDraw(c, r);
    }
    if (op.startsWith('story.')) return _storyOp(c, op.substring(6), r);
    throw PhoneError('Unknown request $op.');
  }

  VocesData _vocesData() {
    final s = services.settings.value;
    final folder = s.companionFolder;
    final root = folder == null ? Directory.systemTemp.path : p.dirname(folder);
    return VocesData(
      VocesLibrary.inside(root),
      mature: () => services.settings.value.vocesMature,
    );
  }

  void _needVoces() {
    if (!services.settings.value.vocesMundi) {
      throw const PhoneError(
        'Voces Mundi is off. Turn it on in Settings › General on your PC.',
      );
    }
  }

  static Map<String, Object?> _art(String name, int? seed) {
    final look = seed == null ? ArtLook.named(name) : ArtLook.of(seed);
    return {
      'colors': [for (final c in look.colors) PhoneApi._hex(c.toARGB32())],
      // The CSS angle of a gradient running from begin to the far side.
      'angle': (atan2(-look.begin.x, look.begin.y) * 180 / pi).round(),
    };
  }

  Future<Map<String, Object?>> _vocesHome(_Client c) async {
    _needVoces();
    final data = _vocesData();
    await data.reload();
    final lib = data.library;
    final stories = [...data.stories]
      ..sort((a, b) => b.lastPlayed.compareTo(a.lastPlayed));
    String? picture(File? f) =>
        f != null && f.existsSync() ? c.ref(f.path) : null;
    return {
      'stories': [
        for (final s in stories)
          {
            'id': s.id,
            'title': s.title,
            'world': s.worldName,
            'player': s.playerName,
            'difficulty': s.difficulty.label,
            'turns': s.turns,
            'at': s.lastPlayed.millisecondsSinceEpoch,
            'place': s.place,
            'art': _art(s.worldName, data.world(s.worldId)?.art),
            'picture': picture(
              data.world(s.worldId) == null
                  ? null
                  : lib.worldPicture(data.world(s.worldId)!),
            ),
          },
      ],
      'worlds': [
        for (final w in data.worlds)
          {
            'id': w.id,
            'name': w.name,
            'line': w.line,
            'tags': w.tags.take(2).toList(),
            'adult': w.adult,
            'cast': w.castIds.length,
            'stories': data.stories.where((s) => s.worldId == w.id).length,
            'art': _art(w.name, w.art),
            'picture': picture(lib.worldPicture(w)),
          },
      ],
      'characters': [
        for (final ch in data.characters)
          {
            'id': ch.id,
            'name': ch.name,
            'line': ch.line,
            'tags': ch.tags.take(3).toList(),
            'worlds': data.worlds
                .where((w) => w.castIds.contains(ch.id))
                .length,
            'art': _art(ch.name, ch.art),
            'picture': picture(lib.portraitOf(ch)),
          },
      ],
      'lorebooks': [
        for (final b in data.lorebooks)
          {
            'id': b.id,
            'name': b.name,
            'entries': b.entries.length,
            'worlds': data.worlds
                .where((w) => w.lorebookIds.contains(b.id))
                .length,
          },
      ],
      'mature': services.settings.value.vocesMature,
      'drafts': data.drafts.toList(),
    };
  }

  Future<Map<String, Object?>> _newStoryInfo(_Client c, String worldId) async {
    _needVoces();
    final data = _vocesData();
    await data.reload();
    final world = data.world(worldId);
    if (world == null) throw const PhoneError('That world is gone.');
    final played = {for (final s in data.stories) s.playerId};
    final outside = [
      for (final ch in data.characters)
        if (!world.castIds.contains(ch.id)) ch,
    ];
    final player =
        outside.where((ch) => played.contains(ch.id)).firstOrNull ??
        outside.firstOrNull ??
        data.characters.firstOrNull;
    final castHere = [
      for (final id in world.castIds)
        if (data.character(id) != null) data.character(id)!,
    ];
    Map<String, Object?> person(VocesCharacter ch) => {
      'id': ch.id,
      'name': ch.name,
      'line': ch.line,
      'art': _art(ch.name, ch.art),
      if (data.library.portraitOf(ch) case final f? when f.existsSync())
        'picture': c.ref(f.path),
    };
    return {
      'world': {'id': world.id, 'name': world.name, 'adult': world.adult},
      'characters': [for (final ch in data.characters) person(ch)],
      'castIds': world.castIds,
      'player': player?.id,
      'cast': [
        for (final ch in castHere.where((x) => x.id != player?.id).take(3))
          ch.id,
      ],
      'openings': [for (final o in world.openings) o.title],
      'difficulties': [
        for (final d in Difficulty.values)
          if (!d.adultOnly || world.adult)
            {'id': d.name, 'label': d.label, 'blurb': d.blurb},
      ],
    };
  }

  Future<Map<String, Object?>> _startStory(
    _Client c,
    Map<String, Object?> r,
  ) async {
    _needVoces();
    final data = _vocesData();
    await data.reload();
    final world = data.world('${r['world']}');
    final player = data.character('${r['player']}');
    if (world == null || player == null) {
      throw const PhoneError('Pick who you play first.');
    }
    final title = '${r['title'] ?? ''}'.trim();
    final opening = world.openings
        .where((o) => o.title == r['opening'])
        .firstOrNull;
    final story = await data.library.startStory(
      world: world,
      player: player,
      title: title.isEmpty
          ? '${player.name.split(' ').first} in ${world.name}'
          : title,
      difficulty: Difficulty.byName('${r['difficulty']}'),
      opening: opening,
    );
    final cast = [
      for (final id in (r['cast'] is List ? r['cast'] as List : const []))
        if (world.castIds.contains(id) && id != player.id) '$id',
    ];
    return _openStory(c, story.id, {'cast': cast});
  }

  Future<Map<String, Object?>> _openStory(
    _Client c,
    String id,
    Map<String, Object?> r,
  ) async {
    _needVoces();
    await _leaveStory(c);
    final data = _vocesData();
    await data.reload();
    final save = data.stories.where((s) => s.id == id).firstOrNull;
    if (save == null) throw const PhoneError('That story is gone.');
    final cast = r['cast'] is List
        ? [for (final x in r['cast'] as List) '$x']
        : null;
    final session = services.openStory(data.library, save, cast: cast);
    c.story = session;
    c.sentTurns.clear();
    c.storyListener = () => _storyChanged(c);
    session.addListener(c.storyListener!);
    c.storyNotices = session.notices.listen(
      (text) => c.link.send({'ev': 'notice', 'text': text}),
    );
    // A story still opening tells the phone once it is ready.
    return {'story': _storyEvent(c, full: true)};
  }

  Future<void> _leaveStory(_Client c) async {
    final s = c.story;
    if (s == null) return;
    c.story = null;
    if (c.storyListener case final l?) s.removeListener(l);
    c.storyListener = null;
    await c.storyNotices?.cancel();
    c.storyNotices = null;
    c.storyTimer?.cancel();
    c.storyTimer = null;
    await services.releaseStory(s);
  }

  void _storyChanged(_Client c) {
    c.storyTimer ??= Timer(const Duration(milliseconds: 80), () {
      c.storyTimer = null;
      if (c.story == null) return;
      unawaited(c.link.send({'ev': 'story', ..._storyEvent(c)}));
    });
  }

  Map<String, Object?> _storyEvent(_Client c, {bool full = false}) {
    final s = c.story!;
    if (full) c.sentTurns.clear();
    final engine = s.engine;
    final changed = <Map<String, Object?>>[];
    for (final t in s.turns) {
      final hash = Object.hash(t.text, t.kind, t.speaker);
      if (c.sentTurns[t.id] == hash) continue;
      c.sentTurns[t.id] = hash;
      changed.add(_turn(c, s, t));
    }
    final writing = s.busy && s.writing.isNotEmpty && engine != null
        ? {
            'who': s.writer,
            'name': engine.nameOf(s.writer),
            'text': s.writer == null
                ? StoryEngine.splitPlace(s.writing.toString()).text
                : engine.clean(s.writing.toString(), s.writer),
          }
        : null;
    return {
      'id': s.story.id,
      'title': s.story.title,
      'world': s.story.worldName,
      'player': engine?.playerName ?? s.story.playerName,
      'difficulty': s.story.difficulty.label,
      'place': s.state.place,
      'ready': engine != null,
      'error': s.error == null ? null : StorySession.short(s.error!),
      'order': [for (final t in s.turns) t.id],
      'turns': changed,
      'busy': s.busy,
      'writer': s.busy ? engine?.nameOf(s.writer) : null,
      'writing': writing,
      'jumpedIn': s.jumpedIn,
      'canRetry': s.canRetry,
      'drawing': s.drawing,
      'recap': s.recap,
      'recapping': s.recapping,
      'liveliness': s.state.liveliness.name,
      'chain': s.state.chain,
      'cast': engine == null ? const [] : _cast(c, s, engine),
      'notes': {
        'items': s.state.notes.items,
        'quests': s.state.notes.quests,
        'feelings': s.state.notes.feelings,
      },
      'notesBusy': s.notesBusy,
      'extras': [
        for (final e in s.state.extras)
          {
            'name': e.name,
            'line': e.line,
            'writing': s.sheets.contains(e.name),
          },
      ],
      'backdrop': _backdrop(c, s),
      'guestsOpen': s.guestsOpen,
      'guests': [
        for (final g in s.guestOptions)
          {
            'id': g.id,
            'name': g.name,
            'art': _art(g.name, g.art),
            if (s.library.portraitOf(g) case final pic?)
              if (pic.existsSync()) 'picture': c.ref(pic.path),
          },
      ],
    };
  }

  List<Map<String, Object?>> _cast(
    _Client c,
    StorySession s,
    StoryEngine engine,
  ) {
    final here = s.state.present;
    final player = engine.world.player;
    return [
      if (player != null) _person(c, s, player, here: true, you: true),
      for (final id in here)
        if (engine.world.cast[id] case final ch?)
          _person(
            c,
            s,
            ch,
            here: true,
            pinned: s.state.pinned.contains(id),
            guest: s.state.guestIds.contains(id),
          ),
      for (final ch in engine.voices)
        if (!here.contains(ch.id)) _person(c, s, ch, here: false),
    ];
  }

  Map<String, Object?> _person(
    _Client c,
    StorySession s,
    VocesCharacter ch, {
    required bool here,
    bool pinned = false,
    bool you = false,
    bool guest = false,
  }) {
    final pic = s.engine?.world.portraitOf(ch);
    return {
      'id': ch.id,
      'name': ch.name,
      'here': here,
      'pinned': pinned,
      if (guest) 'guest': true,
      'you': you,
      'art': _art(ch.name, ch.art),
      if (pic != null && pic.existsSync()) 'picture': c.ref(pic.path),
    };
  }

  Map<String, Object?> _turn(_Client c, StorySession s, StoryTurn t) {
    final pic = s.pictureOf(t);
    return {
      'id': t.id,
      'kind': t.kind.name,
      'text': switch (t.kind) {
        TurnKind.picture => '',
        TurnKind.narrator => StoryEngine.splitPlace(t.text).text,
        _ => t.text,
      },
      'speaker': t.speaker,
      'speakerId': t.speakerId,
      if (pic != null) 'picture': c.ref(pic.path),
      if (s.state.rolls[t.id] case final n?)
        'roll': {'n': n, 'outcome': Fortune.outcome(n)},
    };
  }

  Future<Map<String, Object?>> _storyOp(
    _Client c,
    String op,
    Map<String, Object?> r,
  ) async {
    final s = c.story;
    if (s == null || s.closed) throw const PhoneError('Open a story first.');
    switch (op) {
      case 'send':
        final kind = switch ('${r['kind']}') {
          'act' => TurnKind.act,
          'ask' => TurnKind.ask,
          _ => TurnKind.say,
        };
        if (s.busy) throw const PhoneError('Wait for the reply to finish.');
        final (picked, answerer) = _answerer(s, r);
        unawaited(
          s.send(
            kind,
            '${r['text'] ?? ''}',
            roll: r['roll'] == true,
            picked: picked,
            answerer: answerer,
          ),
        );
      case 'continue':
        final (picked, answerer) = _answerer(s, r);
        unawaited(s.continueStory(picked: picked, answerer: answerer));
      case 'stop':
        s.stop();
      case 'jumpIn':
        s.jumpIn();
      case 'retry':
        unawaited(s.retry());
      case 'recap':
        unawaited(s.makeRecap());
      case 'closeRecap':
        s.closeRecap();
      case 'bringIn':
        await s.bringIn('${r['id']}');
      case 'sendAway':
        await s.sendAway('${r['id']}');
      case 'invite':
        if (s.busy) throw const PhoneError('Wait for the reply to finish.');
        await s.invite('${r['id']}');
      case 'guests':
        await s.setGuests(r['on'] == true);
      case 'pin':
        final id = '${r['id']}';
        final pinned = {...s.state.pinned};
        r['on'] == true ? pinned.add(id) : pinned.remove(id);
        await s.saveState(s.state.copyWith(pinned: pinned));
      case 'liveliness':
        await s.saveState(
          s.state.copyWith(liveliness: Liveliness.byName(r['value'])),
        );
      case 'chain':
        final n = (r['value'] as num?)?.toInt() ?? 2;
        await s.saveState(
          s.state.copyWith(chain: n.clamp(0, StoryState.maxChain)),
        );
      case 'drawScene':
        final at = r['id'] is num
            ? _turnAt(s, r)
            : s.turns.where((t) => !t.kind.aside).lastOrNull;
        if (at == null) throw const PhoneError('Nothing to draw yet.');
        if (at.kind.aside) throw const PhoneError('Pick a turn of the story.');
        if (s.drawing) throw const PhoneError('A picture is being drawn.');
        unawaited(s.drawScene(at));
      case 'edit':
        _notBusy(s);
        final t = _turnAt(s, r);
        if (t.kind == TurnKind.picture) {
          throw const PhoneError('Pictures can\'t be edited.');
        }
        final text = '${r['text'] ?? ''}'.trim();
        if (text.isEmpty) throw const PhoneError('Write something first.');
        await s.edit(t.id, text);
      case 'rewind':
        _notBusy(s);
        await s.rewind(_turnAt(s, r).id);
      case 'branch':
        _notBusy(s);
        final t = _turnAt(s, r);
        final title = '${r['title'] ?? ''}'.trim();
        final saved = await s.branch(
          t,
          title: title.isEmpty ? '${s.story.title} (branch)' : title,
        );
        return {'story': saved.id, 'title': saved.title};
      case 'notes':
        await s.saveState(
          s.state.copyWith(
            notes: StoryNotes.fromText(
              items: '${r['items'] ?? ''}',
              quests: '${r['quests'] ?? ''}',
              feelings: '${r['feelings'] ?? ''}',
            ),
          ),
        );
      case 'notesNow':
        if (s.busy) throw const PhoneError('Wait for the reply to finish.');
        unawaited(s.keepNotes(force: true));
      case 'keep':
        final name = '${r['name']}';
        final e = s.state.extras.where((x) => x.name == name).firstOrNull;
        if (e == null) throw PhoneError('$name is not in the story any more.');
        unawaited(s.promote(e));
      case 'save':
        final saved = await s.saveToCharacters('${r['id']}');
        if (saved == null) throw const PhoneError('They are not in the story.');
        return {'name': saved.name};
      case 'rename':
        final title = '${r['title'] ?? ''}'.trim();
        if (title.isEmpty) throw const PhoneError('Write a title first.');
        await s.rename(title);
      case 'export':
        return _exportStory(s, md: r['format'] == 'md');
      case 'update':
        return _worldUpdate(s);
      case 'applyUpdate':
        return _applyWorldUpdate(s, r);
      case 'delete':
        if (s.users > 1) {
          throw const PhoneError(
            'This story is open on your PC too. Close it there first.',
          );
        }
        _notBusy(s);
        await s.deleteStory();
        await _leaveStory(c);
      default:
        throw PhoneError('Unknown story request $op.');
    }
    return const {};
  }

  void _notBusy(StorySession s) {
    if (s.busy) throw const PhoneError('Wait for the reply to finish.');
  }

  StoryTurn _turnAt(StorySession s, Map<String, Object?> r) {
    final id = r['id'];
    final t = id is num ? s.turn(id.toInt()) : null;
    if (t == null) throw const PhoneError('That turn is gone.');
    return t;
  }

  /// Who the phone picked to answer: no `answerer` lets the story decide,
  /// an empty one is the narrator.
  (bool, String?) _answerer(StorySession s, Map<String, Object?> r) {
    if (!r.containsKey('answerer')) return (false, null);
    final id = r['answerer'];
    if (id == null || id == '') return (true, null);
    // Someone sent away since keeps the story deciding.
    if (!s.state.present.contains('$id')) return (false, null);
    return (true, '$id');
  }

  /// What shows dimmed behind the story: the latest scene picture, else
  /// the world's picture. The phone decides whether to show it.
  String? _backdrop(_Client c, StorySession s) {
    final scene = s.turns.where((t) => t.kind == TurnKind.picture).lastOrNull;
    final f = scene == null ? null : s.pictureOf(scene);
    final pic = f ?? s.engine?.world.picture;
    return pic != null && pic.existsSync() ? c.ref(pic.path) : null;
  }

  Future<Map<String, Object?>> _renameStory(String id, String title) async {
    _needVoces();
    title = title.trim();
    if (title.isEmpty) throw const PhoneError('Write a title first.');
    if (services.playing(id) case final s? when !s.closed) {
      await s.rename(title);
      return const {};
    }
    final data = _vocesData();
    await data.reload();
    final save = data.stories.where((s) => s.id == id).firstOrNull;
    if (save == null) throw const PhoneError('That story is gone.');
    await data.library.saveStory(save.copyWith(title: title));
    return const {};
  }

  /// Deletes a story from the list. A story someone has open is deleted
  /// from inside it instead.
  Future<Map<String, Object?>> _deleteStory(_Client c, String id) async {
    _needVoces();
    if (services.playing(id) case final s? when !s.closed) {
      throw const PhoneError(
        'This story is open on your PC. Close it there first.',
      );
    }
    final data = _vocesData();
    await data.reload();
    if (!data.stories.any((s) => s.id == id)) {
      throw const PhoneError('That story is gone.');
    }
    await services.deleteStoryLog(id);
    await data.library.deleteStory(id);
    return const {};
  }

  /// The story as one file for the phone to keep: a web page with its
  /// pictures inside, or Markdown without them.
  Future<Map<String, Object?>> _exportStory(
    StorySession s, {
    required bool md,
  }) async {
    final engine = s.engine;
    if (engine == null) throw const PhoneError('The story is still opening.');
    final turns = [
      for (final t in s.turns)
        if (t.id >= 0) t,
    ];
    if (turns.isEmpty) throw const PhoneError('Nothing to export yet.');
    final safe = s.story.title.replaceAll(RegExp(r'[\\/:*?"<>|]'), '').trim();
    final name = safe.isEmpty ? 'story' : safe;
    final String text;
    if (md) {
      text = StoryExport.markdown(
        title: s.story.title,
        worldName: s.story.worldName,
        player: engine.playerName,
        turns: [
          for (final t in turns)
            if (t.kind != TurnKind.picture) t,
        ],
        pictures: '',
      );
    } else {
      text = await StoryExport.html(
        title: s.story.title,
        worldName: s.story.worldName,
        player: engine.playerName,
        turns: turns,
        folder: engine.world.folder,
      );
    }
    final bytes = utf8.encode(text);
    if (bytes.length > 60 * 1024 * 1024) {
      throw const PhoneError(
        'This story is too big for the phone with its pictures. '
        'Try Markdown, or export it on your PC.',
      );
    }
    return {
      'name': '$name.${md ? 'md' : 'html'}',
      'mime': md ? 'text/markdown' : 'text/html',
      'data': base64.encode(bytes),
    };
  }

  static String _change(WorldChange c) => switch (c) {
    WorldChange.added => 'New',
    WorldChange.changed => 'Changed',
    WorldChange.removed => 'Removed',
  };

  /// What changed in the story's world since it began, to pick from.
  Future<Map<String, Object?>> _worldUpdate(StorySession s) async {
    _notBusy(s);
    final update = await s.library.worldUpdate(s.story);
    if (update == null) {
      return {
        'none':
            '"${s.story.worldName}" is no longer in your worlds, so there is '
            'nothing to update from.',
      };
    }
    if (update.isEmpty) {
      return {
        'none':
            'Nothing changed in "${s.story.worldName}" since this story '
            'began.',
      };
    }
    return {
      'world': update.world?.name,
      'lorebooks': [
        for (final b in update.lorebooks)
          {'id': b.book.id, 'name': b.book.name, 'change': _change(b.change)},
      ],
      'cast': [
        for (final x in update.cast)
          {
            'id': x.character.id,
            'name': x.character.name,
            'change': _change(x.change),
            // Newcomers are ticked; those already in the story are not,
            // since the story's copy may have grown while playing.
            'on': x.change == WorldChange.added,
          },
      ],
    };
  }

  Future<Map<String, Object?>> _applyWorldUpdate(
    StorySession s,
    Map<String, Object?> r,
  ) async {
    _notBusy(s);
    final update = await s.library.worldUpdate(s.story);
    if (update == null || update.isEmpty) {
      throw const PhoneError('Nothing to update any more.');
    }
    Set<String> ids(Object? v) => {
      if (v is List)
        for (final x in v) '$x',
    };
    final saved = await s.library.applyWorldUpdate(
      s.story,
      update,
      world: r['world'] == true && update.world != null,
      lorebooks: ids(r['lorebooks']),
      cast: ids(r['cast']),
    );
    await s.useWorldUpdate(saved);
    return const {};
  }
}
