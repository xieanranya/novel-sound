DateTime? parseCommentTimestamp(Object? value) {
  final raw = value is int ? value : int.tryParse('$value');
  if (raw == null || raw <= 0) return null;
  final milliseconds = raw > 100000000000 ? raw : raw * 1000;
  if (milliseconds > 8640000000000000) return null;
  return DateTime.fromMillisecondsSinceEpoch(milliseconds);
}

String formatCommentRelativeTime(DateTime? createdAt, {DateTime? now}) {
  if (createdAt == null) return '';
  final seconds = (now ?? DateTime.now()).difference(createdAt).inSeconds;
  if (seconds < 60) return '刚刚';
  if (seconds < 3600) return '${seconds ~/ 60}分钟前';
  if (seconds < 86400) return '${seconds ~/ 3600}小时前';
  if (seconds < 86400 * 30) return '${seconds ~/ 86400}天前';
  if (seconds < 86400 * 365) return '${seconds ~/ (86400 * 30)}个月前';
  return '${seconds ~/ (86400 * 365)}年前';
}

String formatCommentDate(DateTime? createdAt, {DateTime? now}) {
  if (createdAt == null) return '';
  final reference = now ?? DateTime.now();
  if (reference.difference(createdAt) < const Duration(days: 1)) {
    return formatCommentRelativeTime(createdAt, now: reference);
  }
  final month = createdAt.month.toString().padLeft(2, '0');
  final day = createdAt.day.toString().padLeft(2, '0');
  return createdAt.year == reference.year
      ? '$month-$day'
      : '${createdAt.year}-$month-$day';
}
