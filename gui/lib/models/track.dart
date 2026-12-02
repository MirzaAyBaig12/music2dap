final _titleNoise = RegExp(
  r'\s*[\(\[]\s*[^)\]]*\b(?:version|bonus\s*track|remaster(?:ed)?|reissue|'
  r'deluxe(?:\s+edition)?|radio\s*edit|album\s*edit|explicit|clean\s+edit)\b[^)\]]*\s*[\)\]]',
  caseSensitive: false,
);

String cleanTrackTitle(String value) {
  var s = value.trim();
  for (var i = 0; i < 4; i++) {
    final cleaned = s
        .replaceAll(_titleNoise, '')
        .replaceAll(RegExp(r'\s{2,}'), ' ')
        .trim();
    final trimmed = cleaned.replaceAll(RegExp(r'^[\s\-|]+|[\s\-|]+$'), '');
    if (trimmed == s) break;
    s = trimmed;
  }
  return s.isEmpty ? value.trim() : s;
}

class TrackInfo {
  TrackInfo({
    required this.id,
    this.title = '',
    String? rawTitle,
    this.artists = const [],
    this.album = '',
    this.albumArtist = '',
    this.date = '',
    this.coverUrl = '',
    this.trackNo = 0,
    this.trackTotal = 0,
    this.discNo = 0,
    this.discTotal = 0,
    this.durationSeconds = 0,
  }) : rawTitle = rawTitle ?? title;

  final String id;
  String title;
  String rawTitle;
  List<String> artists;
  String album;
  String albumArtist;
  String date;
  String coverUrl;
  int trackNo;
  int trackTotal;
  int discNo;
  int discTotal;
  int durationSeconds;

  String get display => '${artists.join(', ')} — $title';

  String get searchQuery {
    final base = '${artists.isEmpty ? '' : '${artists.first} '}$title';
    final langs = rawTitle.toLowerCase();
    for (final l in const [
      'arabic', 'english', 'turkish', 'urdu', 'hindi', 'malay', 'indonesian',
      'persian', 'farsi', 'pashto', 'bengali', 'bangla', 'french', 'spanish',
    ]) {
      if (langs.contains(l) && !base.toLowerCase().contains(l)) {
        return '$base $l audio';
      }
    }
    return '$base audio';
  }

  Map<String, String> get metadata => {
        'title': title,
        'artist': artists.join(', '),
        'albumartist': albumArtist.isEmpty
            ? (artists.isEmpty ? '' : artists.first)
            : albumArtist,
        'album': album,
        'date': date,
        'tracknumber': trackNo > 0 ? '$trackNo' : '',
        'tracktotal': trackTotal > 0 ? '$trackTotal' : '',
        'totaltracks': trackTotal > 0 ? '$trackTotal' : '',
        'discnumber': discNo > 0 ? '$discNo' : '',
        'disctotal': discTotal > 0 ? '$discTotal' : '',
        'SOURCE': 'https://open.spotify.com/track/$id',
        'comment': 'https://open.spotify.com/track/$id',
      };
}
