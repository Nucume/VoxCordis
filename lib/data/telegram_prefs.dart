/// Settings → Connections → Telegram: a Telegram bot the human made, which
/// the companion texts them through. The bot's token lives in
/// [SecretStore], never here.
class TelegramPrefs {
  const TelegramPrefs({
    this.on = false,
    this.bot = '',
    this.owner = 0,
    this.ownerName = '',
    this.pokes = true,
    this.reminders = true,
    this.tasks = true,
    this.onlyAway = true,
  });

  /// A bot token was given and the bot is listening.
  final bool on;

  /// The bot's @username, for Settings to show.
  final String bot;

  /// The human's Telegram chat with the bot, once they sent it the
  /// pairing code; 0 before. Nobody else is answered.
  final int owner;

  /// Their name on Telegram, for Settings to show.
  final String ownerName;

  /// What reaches Telegram besides replies to messages written there.
  final bool pokes;
  final bool reminders;
  final bool tasks;

  /// Send those only while the VoxCordis window isn't in front.
  final bool onlyAway;

  bool get linked => on && owner != 0;

  TelegramPrefs copyWith({
    bool? on,
    String? bot,
    int? owner,
    String? ownerName,
    bool? pokes,
    bool? reminders,
    bool? tasks,
    bool? onlyAway,
  }) => TelegramPrefs(
    on: on ?? this.on,
    bot: bot ?? this.bot,
    owner: owner ?? this.owner,
    ownerName: ownerName ?? this.ownerName,
    pokes: pokes ?? this.pokes,
    reminders: reminders ?? this.reminders,
    tasks: tasks ?? this.tasks,
    onlyAway: onlyAway ?? this.onlyAway,
  );

  Map<String, Object?> toJson() => {
    'on': on,
    if (bot.isNotEmpty) 'bot': bot,
    if (owner != 0) 'owner': owner,
    if (ownerName.isNotEmpty) 'ownerName': ownerName,
    'pokes': pokes,
    'reminders': reminders,
    'tasks': tasks,
    'onlyAway': onlyAway,
  };

  factory TelegramPrefs.fromJson(Object? json) {
    if (json is! Map) return const TelegramPrefs();
    const d = TelegramPrefs();
    return TelegramPrefs(
      on: json['on'] as bool? ?? d.on,
      bot: json['bot'] as String? ?? d.bot,
      owner: json['owner'] as int? ?? d.owner,
      ownerName: json['ownerName'] as String? ?? d.ownerName,
      pokes: json['pokes'] as bool? ?? d.pokes,
      reminders: json['reminders'] as bool? ?? d.reminders,
      tasks: json['tasks'] as bool? ?? d.tasks,
      onlyAway: json['onlyAway'] as bool? ?? d.onlyAway,
    );
  }
}
