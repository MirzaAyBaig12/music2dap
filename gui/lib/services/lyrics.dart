import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../models/track.dart';

class Lyrics {
  const Lyrics(this.text, this.source, [this.synced = '']);

  final String text;
  final String source;
  final String synced;

  bool get found => text.trim().isNotEmpty;
  String get lrc => synced.trim();
}

final _lrcTime = RegExp(r'\[\d{1,2}:\d{2}(?:[.:]\d{1,3})?\]');
String _stripTimestamps(String s) => s.replaceAll(_lrcTime, '');

String _norm(String s) => s
    .toLowerCase()
    .replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), ' ')
    .trim();

bool _artistOk(List<String> wanted, String got) {
  final blob = _norm(got);
  return wanted.any(
    (a) => _norm(a).split(' ').any((w) => w.length > 1 && blob.contains(w)),
  );
}

bool _titleOk(String wanted, String got) {
  final a = _norm(wanted), b = _norm(got);
  if (a.isEmpty || b.isEmpty) return false;
  if (a == b) return true;
  final aw = a.split(' ').where((w) => w.length > 2).toSet();
  final bw = b.split(' ').where((w) => w.length > 2).toSet();
  if (aw.isEmpty || bw.isEmpty) return false;
  final common = aw.intersection(bw).length;
  return common >= aw.length * 0.8 && common >= bw.length * 0.6;
}

class LyricsService {
  LyricsService({HttpClient? client})
    : _client = client ?? HttpClient(),
      _headers = {
        'User-Agent':
            'Mozilla/5.0 (X11; Linux x86_64) AppleWebKit/537.36 '
            '(KHTML, like Gecko) Chrome/126.0.0.0 Safari/537.36',
        'Accept-Language': 'en-US,en;q=0.9',
      };

  final HttpClient _client;
  final Map<String, String> _headers;

  Future<String> _get(Uri uri) async {
    final req = await _client.getUrl(uri);
    for (final e in _headers.entries) {
      req.headers.add(e.key, e.value);
    }
    final res = await req.close();
    if (res.statusCode != 200) return '';
    return utf8.decoder.bind(res).join();
  }

  static String _strip(String raw) {
    var s = raw
        .replaceAll('\r\n', '\n')
        .replaceAll('\r', '\n')
        .replaceAll(RegExp(r'<br\s*/?>', caseSensitive: false), '\n')
        .replaceAll(RegExp(r'<[^>]+>'), '');
    const junk = [
      'how to format lyrics',
      'you might also like',
      'read more',
      'learn more',
      'sign up',
      'song bio',
    ];
    final lines = <String>[];
    for (final line in s.split('\n')) {
      final t = line.trim();
      if (t.isEmpty || t.toLowerCase() == 'lyrics') continue;
      if (junk.any((j) => t.toLowerCase().contains(j))) continue;
      lines.add(t);
    }
    s = lines.join('\n');
    final clean = <String>[];
    for (final line in s.split('\n')) {
      if (line.isEmpty && clean.isNotEmpty && clean.last.isEmpty) continue;
      clean.add(line);
    }
    return clean.join('\n').trim();
  }

  Future<Lyrics?> _lrclib(TrackInfo t) async {
    final q = <String, String>{
      'track_name': t.title,
      if (t.artists.isNotEmpty) 'artist_name': t.artists.first,
      if (t.album.isNotEmpty) 'album_name': t.album,
      if (t.durationSeconds > 0) 'duration': '${t.durationSeconds}',
    };
    final body = await _get(Uri.https('lrclib.net', '/api/get', q));
    if (body.isEmpty) return null;
    try {
      final row = jsonDecode(body) as Map<String, dynamic>;
      // /api/get returns a best match, not an exact one. Reject rows whose
      // artist/title disagree with Spotify instead of saving wrong lyrics.
      if (!_artistOk(t.artists, (row['artistName'] ?? '').toString()) ||
          !_titleOk(t.title, (row['trackName'] ?? '').toString())) {
        return null;
      }
      final synced = (row['syncedLyrics'] ?? '').toString().trim();
      final plain = (row['plainLyrics'] ?? '').toString().trim();
      final text = _strip(_stripTimestamps(plain.isNotEmpty ? plain : synced));
      if (text.length >= 20) return Lyrics(text, 'LRCLIB', synced);
    } catch (_) {}
    return null;
  }

  static const _ytmContext = <String, dynamic>{
    'client': <String, dynamic>{
      'clientName': 'ANDROID_MUSIC',
      'clientVersion': '7.21.50',
      'hl': 'en',
      'gl': 'US',
    },
  };

  dynamic _nav(dynamic value, List<String> path) {
    for (final key in path) {
      if (value is! Map) return null;
      value = value[key];
    }
    return value;
  }

  Future<Map<String, dynamic>?> _postYtm(
    String endpoint,
    Map<String, dynamic> body,
  ) async {
    final client = HttpClient();
    try {
      final req = await client.postUrl(
        Uri.https('music.youtube.com', '/youtubei/v1/$endpoint', {'alt': 'json'}),
      );
      req.headers
        ..add(
          'User-Agent',
          'com.google.android.apps.youtube.music/7.21.50 (Linux; U; Android 14) gzip',
        )
        ..add('Content-Type', 'application/json')
        ..add('Origin', 'https://music.youtube.com')
        ..add('Cookie', 'SOCS=CAI');
      final payload = utf8.encode(jsonEncode({'context': _ytmContext, ...body}));
      req.headers.add('Content-Length', payload.length.toString());
      req.add(payload);
      final res = await req.close();
      if (res.statusCode != 200) {
        await res.drain<void>();
        return null;
      }
      final decoded = jsonDecode(await utf8.decoder.bind(res).join());
      return decoded is Map<String, dynamic> ? decoded : null;
    } catch (_) {
      return null;
    } finally {
      client.close(force: true);
    }
  }

  Future<String?> _ytmBrowseId(String videoId) async {
    final data = await _postYtm('next', {'videoId': videoId});
    final tabs = _nav(data, [
      'contents',
      'singleColumnMusicWatchNextResultsRenderer',
      'tabbedRenderer',
      'watchNextTabbedResultsRenderer',
      'tabs',
    ]);
    if (tabs is! List) return null;
    for (final tab in tabs) {
      final endpoint = _nav(tab, ['tabRenderer', 'endpoint', 'browseEndpoint']);
      if (endpoint is Map) {
        final id = endpoint['browseId']?.toString() ?? '';
        if (id.startsWith('MPLYt')) return id;
      }
    }
    return null;
  }

  Future<Lyrics?> _ytMusic(TrackInfo t, String? videoId) async {
    if (videoId == null || videoId.isEmpty) return null;
    final browseId = await _ytmBrowseId(videoId);
    if (browseId == null) return null;
    final data = await _postYtm('browse', {'browseId': browseId});
    final lyricsData = _nav(data, [
      'contents',
      'elementRenderer',
      'newElement',
      'type',
      'componentType',
      'model',
      'timedLyricsModel',
      'lyricsData',
    ]);
    if (lyricsData is! Map) return null;
    final rows = lyricsData['timedLyricsData'];
    if (rows is! List) return null;

    final events = <Map<String, dynamic>>[];
    final plain = <String>[];
    for (final row in rows) {
      if (row is! Map) continue;
      final line = _strip((row['lyricLine'] ?? '').toString());
      if (line.isEmpty) continue;
      final cue = row['cueRange'];
      final ms = cue is Map
          ? int.tryParse((cue['startTimeMilliseconds'] ?? '0').toString()) ?? 0
          : 0;
      events.add({'ms': ms < 0 ? 0 : ms, 'text': line});
      plain.add(line);
    }
    final text = _strip(plain.join('\n'));
    if (text.length < 20) return null;

    events.sort((a, b) => (a['ms'] as int).compareTo(b['ms'] as int));
    final lrc = events.map((e) {
      final ms = e['ms'] as int;
      final minutes = (ms ~/ 60000).toString().padLeft(2, '0');
      final seconds = ((ms ~/ 1000) % 60).toString().padLeft(2, '0');
      final centis = ((ms % 1000) ~/ 10).toString().padLeft(2, '0');
      return '[$minutes:$seconds.$centis]${e['text']}';
    }).join('\n');
    return Lyrics(text, 'YT Music', lrc);
  }

  Future<Lyrics?> _genius(TrackInfo t) async {
    final query = '${t.artists.isEmpty ? '' : '${t.artists.first} '}${t.title}';
    final body = await _get(
      Uri.https('genius.com', '/api/search/multi', {'q': query}),
    );
    if (body.isEmpty) return null;
    String? path;
    try {
      final decoded = jsonDecode(body) as Map<String, dynamic>;
      final sections = (((decoded['response'] as Map)['sections']) as List);
      for (final sec in sections) {
        for (final hit in ((sec as Map)['hits'] as List? ?? [])) {
          final row = (hit as Map)['result'] as Map?;
          if (row == null || hit['type'] != 'song') continue;
          if (row['instrumental'] == true) continue;
          // Never take a same-titled song by a different artist.
          if (!_artistOk(t.artists, (row['artist_names'] ?? '').toString())) {
            continue;
          }
          final title = row['title']?.toString() ?? '';
          if (title.toLowerCase().contains(t.title.toLowerCase()) ||
              t.title.toLowerCase().contains(title.toLowerCase())) {
            path = row['path']?.toString();
            break;
          }
        }
        if (path != null) break;
      }
    } catch (_) {}
    if (path == null) return null;
    final page = await _get(Uri.https('genius.com', path));
    if (page.isEmpty) return null;
    final parts = RegExp(
      r'<div[^>]*data-lyrics-container="true"[^>]*>(.*?)</div>',
      dotAll: true,
    ).allMatches(page).map((m) => m.group(1) ?? '').join('\n');
    final text = _strip(parts);
    return text.length >= 20 ? Lyrics(text, 'Genius') : null;
  }

  /// The same fixed order as the CLI: LRCLIB, Genius, YT Music.
  /// YT Music needs the video ID chosen by yt-dlp to fetch timed lyrics.
  Future<Lyrics?> fetch(TrackInfo t, {String? videoId}) async {
    final first = await _lrclib(t);
    if (first != null) return first;
    final second = await _genius(t);
    if (second != null) return second;
    return _ytMusic(t, videoId);
  }
}
