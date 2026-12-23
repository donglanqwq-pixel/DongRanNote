/// Curated, local-only names. Existing and imported titles are never rewritten.
const noteNameIdeas = <String>[
  '窗边一页',
  '灯下几行',
  '今日拾记',
  '案头小记',
  '专心片刻',
  '冬日小记',
  '留在纸上',
  '零星念头',
  '一步一步',
  '沿途小事',
  '一页暖意',
  '慢慢写吧',
];

String suggestNoteName(Iterable<String> existing, {int start = 0}) {
  final used = existing.toSet();
  for (var round = 0; ; round++) {
    for (var i = 0; i < noteNameIdeas.length; i++) {
      final base = noteNameIdeas[(start + i) % noteNameIdeas.length];
      final candidate = round == 0 ? base : '$base · ${round + 1}';
      if (!used.contains(candidate)) return candidate;
    }
  }
}
