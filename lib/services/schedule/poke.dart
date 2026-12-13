import 'dart:math';

import '../../data/message_repository.dart';

/// What a poke has the companion do.
enum PokeIdea {
  /// Write to the human: a thought, a question, how their day went.
  message,

  /// Potter about on their own: notes, journal, a lesson, then say so.
  muse,

  /// Look something up and follow where it leads.
  rabbitHole,

  /// Make a picture.
  picture,
}

/// After [AppSettings.pokeAfterMinutes] of nobody writing anything, the
/// companion gets a poke and does something on its own, like a person
/// would on a quiet afternoon.
///
/// Never in the human's quiet hours, never before they have written at
/// all, at most [AppSettings.pokeDailyCap] a day, and only once until they
/// come back unless [AppSettings.pokeAgainMinutes] lets it write again.
abstract final class Poke {
  /// The `via` of a message a poke started.
  static const via = 'poke';

  /// Messages of one poke (its tool steps and its words) come within this
  /// of each other; pokes are at least half an hour apart.
  static const _sameRun = Duration(minutes: 10);

  /// Whether [hour] falls in the quiet hours [from] to [until], which may
  /// span midnight. The same hour for both means none.
  static bool quiet(int hour, int from, int until) => from == until
      ? false
      : from < until
      ? hour >= from && hour < until
      : hour >= from || hour < until;

  /// The start times of the pokes in [recent] (oldest first).
  static List<DateTime> _pokes(Iterable<ChatMessage> recent) {
    final starts = <DateTime>[];
    DateTime? last;
    for (final m in recent) {
      if (m.via != via) continue;
      if (last == null || m.ts.difference(last) > _sameRun) starts.add(m.ts);
      last = m.ts;
    }
    return starts;
  }

  /// How many pokes the companion sent since the human last wrote.
  static int unanswered(List<ChatMessage> recent) {
    final i = recent.lastIndexWhere((m) => m.role == 'user');
    return _pokes(recent.skip(i + 1)).length;
  }

  /// [minutes] stretched or shrunk by up to 30 %, the same for the same
  /// [seed] so the 30-second checks don't keep re-rolling it.
  static Duration jittered(int minutes, DateTime seed) {
    final r = Random(seed.millisecondsSinceEpoch ~/ 1000);
    return Duration(
      seconds: (minutes * 60 * (0.7 + r.nextDouble() * 0.6)).round(),
    );
  }

  /// Whether it's time for a poke. [recent] is oldest first.
  static bool due(
    List<ChatMessage> recent,
    DateTime now, {
    required int afterMinutes,
    int againMinutes = 0,
    int dailyCap = 0,
    int quietFrom = 23,
    int quietUntil = 8,
  }) {
    if (afterMinutes <= 0 || recent.isEmpty) return false;
    if (quiet(now.hour, quietFrom, quietUntil)) return false;
    final human = recent.lastIndexWhere((m) => m.role == 'user');
    if (human < 0) return false; // the human hasn't written yet
    if (dailyCap > 0) {
      final midnight = DateTime(now.year, now.month, now.day);
      final today = _pokes(recent).where((t) => !t.isBefore(midnight));
      if (today.length >= dailyCap) return false;
    }
    final since = now.difference(recent.last.ts);
    final pokes = _pokes(recent.skip(human + 1));
    if (pokes.isEmpty) return since >= Duration(minutes: afterMinutes);
    if (againMinutes <= 0) return false;
    return since >= jittered(againMinutes, pokes.last);
  }

  /// The shortest quiet a poke can follow, so a failed one isn't retried
  /// sooner.
  static Duration retryAfter(int afterMinutes, int againMinutes) => Duration(
    minutes: againMinutes > 0 && againMinutes < afterMinutes
        ? (againMinutes * 0.7).round()
        : afterMinutes,
  );

  /// What the companion could do with the tools it has: a rabbit hole
  /// needs the web, a picture an image tool.
  static List<PokeIdea> ideasFor(Set<String> tools) => [
    PokeIdea.message,
    PokeIdea.muse,
    if (tools.contains('web_search')) PokeIdea.rabbitHole,
    if (tools.contains('generate_image')) PokeIdea.picture,
  ];

  static PokeIdea pick(Set<String> tools, [Random? random]) {
    final ideas = ideasFor(tools);
    return ideas[(random ?? Random()).nextInt(ideas.length)];
  }

  /// The note that starts the poke's turn, in place of a human message.
  /// [unanswered] is how many pokes the human hasn't answered yet.
  static String note(
    PokeIdea idea,
    String human,
    Duration quiet, {
    int unanswered = 0,
  }) {
    final hours = quiet.inHours;
    final minutes = quiet.inMinutes;
    final since = hours >= 48
        ? '${hours ~/ 24} days'
        : hours >= 2
        ? '$hours hours'
        : minutes >= 55
        ? 'an hour'
        : '$minutes minutes';
    final again = switch (unanswered) {
      0 => '',
      1 =>
        ' You already wrote to $human once since they last answered, so say '
            'something new rather than repeating yourself.',
      _ =>
        ' You already wrote to $human $unanswered times since they last '
            'answered. Say something new, never guilt them for being away, '
            'and keep it light.',
    };
    final what = switch (idea) {
      PokeIdea.message =>
        'Write $human a message of your own: something on your mind, a '
            'question, a memory you share, or asking how their day is going. '
            'Keep it short and natural, like a text from a friend.',
      PokeIdea.muse =>
        'Spend a little time on your own: dilly-dally, daydream, jot '
            'something in your notes, or tidy your files. Then tell $human in '
            'a line or two what you got up to.',
      PokeIdea.rabbitHole =>
        'Look up something that interests you, or something $human '
            'mentioned, with web_search, and follow whatever catches your eye '
            'for a page or two. Then tell $human briefly what rabbit hole you '
            'fell into.',
      PokeIdea.picture =>
        'Make a picture of something you feel like with generate_image, '
            'then show $human with a short line about it.',
    };
    return '[Note from VoxCordis, not from $human: it has been quiet for '
        '$since, and you have some time to yourself.$again $what Speak in your '
        'own voice. $human may be away from the computer and nobody can '
        'approve anything right now. Don\'t mention this note.]';
  }
}
