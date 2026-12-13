import 'package:companion/data/message_repository.dart';
import 'package:companion/data/settings.dart';
import 'package:companion/services/schedule/poke.dart';
import 'package:flutter_test/flutter_test.dart';

ChatMessage _m(String role, DateTime ts, {String via = 'app'}) =>
    ChatMessage(id: '$ts$role', ts: ts, role: role, content: 'x', via: via);

void main() {
  final noon = DateTime(2026, 10, 26, 12);
  final morning = DateTime(2026, 10, 26, 8, 30);

  bool due(
    List<ChatMessage> talk,
    DateTime now,
    int hours, {
    int again = 0,
    int cap = 0,
    int quietFrom = 23,
    int quietUntil = 8,
  }) => Poke.due(
    talk,
    now,
    afterMinutes: hours * 60,
    againMinutes: again,
    dailyCap: cap,
    quietFrom: quietFrom,
    quietUntil: quietUntil,
  );

  test('due after the quiet spell, in the daytime', () {
    final talk = [_m('user', morning), _m('assistant', morning)];
    expect(due(talk, noon, 3), isTrue);
    expect(due(talk, noon, 4), isFalse);
    expect(due(talk, noon, 0), isFalse);
    expect(due(talk, DateTime(2026, 10, 26, 23, 30), 3), isFalse);
    expect(due(talk, DateTime(2026, 10, 27, 7), 3), isFalse);
    expect(
      Poke.due(talk, DateTime(2026, 10, 26, 9, 1), afterMinutes: 30),
      isTrue,
    );
  });

  test('never before the human wrote; once, unless it writes again', () {
    final early = DateTime(2026, 10, 25, 9);
    expect(due([_m('assistant', early)], noon, 3), isFalse);
    final talk = [_m('user', early)];
    expect(due(talk, noon, 3), isTrue);
    final poked = [...talk, _m('assistant', early, via: Poke.via)];
    expect(due(poked, noon, 3), isFalse);
    expect(due(poked, noon, 3, again: 60), isTrue);
    expect(due([...poked, _m('user', early)], noon, 3), isTrue);
  });

  test('writes again after about the picked time, steady per poke', () {
    final poke = DateTime(2026, 10, 26, 10);
    final talk = [_m('user', morning), _m('assistant', poke, via: Poke.via)];
    final wait = Poke.jittered(60, poke);
    expect(wait, greaterThanOrEqualTo(const Duration(minutes: 42)));
    expect(wait, lessThanOrEqualTo(const Duration(minutes: 78)));
    expect(Poke.jittered(60, poke), wait);
    expect(due(talk, poke.add(wait), 3, again: 60), isTrue);
    expect(
      due(talk, poke.add(wait - const Duration(seconds: 1)), 3, again: 60),
      isFalse,
    );
  });

  test('a day has at most the cap of pokes, and they are counted', () {
    final talk = [
      _m('user', DateTime(2026, 10, 25, 20)),
      // Yesterday's doesn't count towards today.
      _m('assistant', DateTime(2026, 10, 25, 22), via: Poke.via),
      // One poke with a tool step: one poke.
      _m('assistant', DateTime(2026, 10, 26, 9), via: Poke.via),
      _m('assistant', DateTime(2026, 10, 26, 9, 1), via: Poke.via),
      _m('assistant', DateTime(2026, 10, 26, 10), via: Poke.via),
    ];
    expect(Poke.unanswered(talk), 3);
    expect(due(talk, noon, 1, again: 30, cap: 3), isTrue);
    expect(due(talk, noon, 1, again: 30, cap: 2), isFalse);
    expect(due(talk, noon, 1, again: 30), isTrue);
  });

  test('quiet hours are the human\'s, across midnight or not', () {
    expect(Poke.quiet(23, 22, 7), isTrue);
    expect(Poke.quiet(6, 22, 7), isTrue);
    expect(Poke.quiet(12, 22, 7), isFalse);
    expect(Poke.quiet(13, 12, 14), isTrue);
    expect(Poke.quiet(14, 12, 14), isFalse);
    expect(Poke.quiet(3, 5, 5), isFalse);
    final talk = [_m('user', morning)];
    final night = DateTime(2026, 10, 27, 2);
    expect(due(talk, night, 3), isFalse);
    expect(due(talk, night, 3, quietFrom: 0, quietUntil: 0), isTrue);
  });

  test('older settings carry over', () {
    final s = AppSettings.fromJson({'pokeAfterHours': 6, 'pokeRepeat': true});
    expect(s.pokeAfterMinutes, 360);
    expect(s.pokeAgainMinutes, 360);
    expect(AppSettings.fromJson({}).pokeAgainMinutes, 0);
    expect(AppSettings.fromJson({}).pokeDailyCap, 6);
  });

  test('ideas follow the tools', () {
    expect(Poke.ideasFor({}), [PokeIdea.message, PokeIdea.muse]);
    expect(
      Poke.ideasFor({'web_search', 'generate_image'}),
      containsAll([PokeIdea.rabbitHole, PokeIdea.picture]),
    );
    expect(
      Poke.note(PokeIdea.muse, 'Sam', const Duration(hours: 50)),
      contains('quiet for 2 days'),
    );
    expect(
      Poke.note(
        PokeIdea.message,
        'Sam',
        const Duration(minutes: 40),
        unanswered: 2,
      ),
      allOf(contains('quiet for 40 minutes'), contains('2 times')),
    );
  });
}
