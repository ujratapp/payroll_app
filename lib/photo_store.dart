import 'dart:convert';
import 'dart:typed_data';

import 'package:supabase_flutter/supabase_flutter.dart';

import 'config.dart';

/// Staff photos live in the private "staff-photos" storage bucket.
/// Downloaded photos are kept in memory so lists don't download them twice.
const photoBucket = 'staff-photos';
final Map<String, Uint8List?> _cache = {};

Future<Uint8List?> loadStaffPhoto(String? path) async {
  if (path == null || path.isEmpty) return null;
  if (_cache.containsKey(path)) return _cache[path];
  // Photo taken by the staff member on their phone (kept in the database)
  if (path.startsWith('db:')) {
    try {
      final r = await supabase
          .from('staff_dp')
          .select('photo')
          .eq('staff_id', path.split(':')[1])
          .maybeSingle();
      final b = r == null ? null : base64Decode('${r['photo']}');
      _cache[path] = b;
      return b;
    } catch (_) {
      return null; // try again next time
    }
  }
  try {
    final bytes = await supabase.storage.from(photoBucket).download(path);
    _cache[path] = bytes;
    return bytes;
  } catch (_) {
    _cache[path] = null;
    return null;
  }
}

/// Uploads (or replaces) a staff photo and returns its storage path.
Future<String> uploadStaffPhoto(String staffId, Uint8List bytes) async {
  final path = '$staffId.jpg';
  await supabase.storage.from(photoBucket).uploadBinary(
        path,
        bytes,
        fileOptions: const FileOptions(contentType: 'image/jpeg', upsert: true),
      );
  _cache[path] = bytes;
  return path;
}
