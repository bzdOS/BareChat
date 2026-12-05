// SPDX-FileCopyrightText: 2026-Present Contributors to BareChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later
//
// Fixtures of the schema scenario send-sticker-own-photo, run by
// test/barechat/schema_scenarios_test.dart: the user's own photo (a 24x24 RGBA
// PNG written by python3, 1680 bytes), the .zip the sticker manager's import
// takes it from, and a document picker that behaves like the real one about
// `withData`. The expected sha256 in schema/barechat.xml is computed from the
// PNG by python3 hashlib, never by this file.
import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:file_picker/file_picker.dart';

import 'media_scenario_fixtures.dart';

/// The user's own photo, as a PNG (the importer takes png, gif and webp entries).
final Uint8List ownPhotoPng = base64Decode(
    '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');

/// The entry name of the photo inside the pack, and its name in the picker.
const ownPhotoEntry = 'my-photo.png';
const ownPhotoPackName = 'my-photo-pack.zip';

/// The .zip the sticker manager's import reads: one entry, the photo.
Uint8List ownPhotoZip() {
  final archive = Archive()
    ..addFile(ArchiveFile(ownPhotoEntry, ownPhotoPng.length, ownPhotoPng));
  return Uint8List.fromList(ZipEncoder().encode(archive));
}

/// Two phone-style JPEG photos (48x48, written by python3 PIL, 1167 and 1115
/// bytes) for the scenario send-sticker-from-jpeg-photo; the expected sha256
/// in schema/barechat.xml come from python3 hashlib over these files.
final Uint8List beachPhotoJpg = base64Decode(
    '/9j/4AAQSkZJRgABAQAAAQABAAD/2wBDAAUDBAQEAwUEBAQFBQUGBwwIBwcHBw8LCwkMEQ8SEhEPERETFhwXExQaFRERGCEYGh0dHx8fExciJCIeJBweHx7/2wBDAQUFBQcGBw4ICA4eFBEUHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh7/wAARCAAwADADASIAAhEBAxEB/8QAHwAAAQUBAQEBAQEAAAAAAAAAAAECAwQFBgcICQoL/8QAtRAAAgEDAwIEAwUFBAQAAAF9AQIDAAQRBRIhMUEGE1FhByJxFDKBkaEII0KxwRVS0fAkM2JyggkKFhcYGRolJicoKSo0NTY3ODk6Q0RFRkdISUpTVFVWV1hZWmNkZWZnaGlqc3R1dnd4eXqDhIWGh4iJipKTlJWWl5iZmqKjpKWmp6ipqrKztLW2t7i5usLDxMXGx8jJytLT1NXW19jZ2uHi4+Tl5ufo6erx8vP09fb3+Pn6/8QAHwEAAwEBAQEBAQEBAQAAAAAAAAECAwQFBgcICQoL/8QAtREAAgECBAQDBAcFBAQAAQJ3AAECAxEEBSExBhJBUQdhcRMiMoEIFEKRobHBCSMzUvAVYnLRChYkNOEl8RcYGRomJygpKjU2Nzg5OkNERUZHSElKU1RVVldYWVpjZGVmZ2hpanN0dXZ3eHl6goOEhYaHiImKkpOUlZaXmJmaoqOkpaanqKmqsrO0tba3uLm6wsPExcbHyMnK0tPU1dbX2Nna4uPk5ebn6Onq8vP09fb3+Pn6/9oADAMBAAIRAxEAPwC3RRWV4g1hdMRESMSzSAkAtgKPU9+v54PNfm+X5fiMxxEcNho805bI/QsZjKODoutWdoo1aK84vL+8vCTc3EkgznaThQcY4A4FMtbu5tX3W08kRyCdrYBx0yO/41+kx8LMR7G7xC5+3K7f+BXv/wCSnxT49o+0sqL5e91f7rW/E9KorC8Oa4b9xa3KhZwmQ4IxJjrx2OOePfpW7X51mmVYnKsS8NiY2kvmmujXk/8Ah9T7LAY+hj6KrUHdP8H2YV5xqdybzUJ7kk4dyVyACF6Ace2K9HrzW+t2tbya2bOY3K5Ixkdjj3HNfovhZGj9YxDfx2jb0u+b8eU+N49dT2NFL4bu/rZW/C5DRRRX7Ofmg+GR4ZUljO10YMpx0I6V6TbSrPbxzoCFkQOAeuCM15ois7hEUszHAAGSTXpVnD9ntIYN27y41TOMZwMZr8k8VI0eTDP7fvfdp+trfPzP0LgJ1Oasvs6ffr+hLWF4l0Vr8rc2ojWdQQ4PHmDHHPr2/HrxXGUV3ZV4fYnKsTHE4bGWkv8Ap3o0+jXPqv8Ah9zlx/F9HH0HQrYa6f8Af1XmvdHyxyQyGOWN43HVWGCPwpqKzuERSzMcAAZJNJRX6WlLls3r/XS/6/M+IfLzabHV+GdDkhlW9vUQHbmOMjlT6n0Pt79iK6WvL6K/Oc64DxOcYl4jEYzXZJQ0S7L3z7PLOLKGW0FRo4fTq+fVvu/dP//Z');
final Uint8List catPhotoJpg = base64Decode(
    '/9j/4AAQSkZJRgABAQAAAQABAAD/2wBDAAUDBAQEAwUEBAQFBQUGBwwIBwcHBw8LCwkMEQ8SEhEPERETFhwXExQaFRERGCEYGh0dHx8fExciJCIeJBweHx7/2wBDAQUFBQcGBw4ICA4eFBEUHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh4eHh7/wAARCAAwADADASIAAhEBAxEB/8QAHwAAAQUBAQEBAQEAAAAAAAAAAAECAwQFBgcICQoL/8QAtRAAAgEDAwIEAwUFBAQAAAF9AQIDAAQRBRIhMUEGE1FhByJxFDKBkaEII0KxwRVS0fAkM2JyggkKFhcYGRolJicoKSo0NTY3ODk6Q0RFRkdISUpTVFVWV1hZWmNkZWZnaGlqc3R1dnd4eXqDhIWGh4iJipKTlJWWl5iZmqKjpKWmp6ipqrKztLW2t7i5usLDxMXGx8jJytLT1NXW19jZ2uHi4+Tl5ufo6erx8vP09fb3+Pn6/8QAHwEAAwEBAQEBAQEBAQAAAAAAAAECAwQFBgcICQoL/8QAtREAAgECBAQDBAcFBAQAAQJ3AAECAxEEBSExBhJBUQdhcRMiMoEIFEKRobHBCSMzUvAVYnLRChYkNOEl8RcYGRomJygpKjU2Nzg5OkNERUZHSElKU1RVVldYWVpjZGVmZ2hpanN0dXZ3eHl6goOEhYaHiImKkpOUlZaXmJmaoqOkpaanqKmqsrO0tba3uLm6wsPExcbHyMnK0tPU1dbX2Nna4uPk5ebn6Onq8vP09fb3+Pn6/9oADAMBAAIRAxEAPwCWiiuq8AeEJPE0s0007W1lbsodwmTITyVU9AcdTzjK8HNfNpXPlKVKVWShBanK0V9G6PoWj6OoGm6fBbsFK+YFzIQTkgufmIz6nsPSpdV0rTdVi8rUbGC6UKyqZEBKBuu09VPTkYPArT2Z6/8AY0+X49f6/rY+baK7n4i+CF0KJtV06RpLF5drQlSTAD0+buucjJwRlRyTmuGrNqx5VajOjPkmtQr6N8M6auj6BZaaAoaCICTaxILnlyCecFiT+PavnKvpLQ9Qj1XR7TUYtoW4iVyqvuCEjlc9yDkH3FaUz1cmUeeff+v+AXKKKK1PfIru3hu7Sa1uE3wzRtHIuSMqRgjI56Gvm3UbWSx1C5sZmVpLeVonKnIJUkHHtxX0rNJHDE800ixxopZ3Y4Cgckk9hXzbq93/AGhq15f+X5f2md5tm7O3cxOM9+tZVDw85UbQ76lWu5+GvjSPQlk07VWnexdgYWX5hASfm467TnJx0I4BJNey0U1C3U1o5XOjNThU19P+CRWlzb3dutxazxTwvnbJE4ZTg4OCOOop80kcMTzTSLHGilndjgKByST2FOorQ9fWx5X8S/HFveWkui6LNKQZCtxcIQEkTHKKepBJ5PHTuDXmtfT1FZuDfU8nEZbOvPnnU/D/AIJ//9k=');
const beachPhotoName = 'beach.jpg';
const catPhotoName = 'Cat.JPG'; // upper-case extension on purpose

/// Makes the fake document picker able to hand the pack and the photos over.
void registerStickerFixtures() {
  pickableFiles[ownPhotoPackName] = ownPhotoZip();
  pickableFiles[beachPhotoName] = beachPhotoJpg;
  pickableFiles[catPhotoName] = catPhotoJpg;
}

/// A document picker that, like file_picker's non-web backends, loads the
/// bytes of a picked file only when the caller asks for `withData: true`
/// (otherwise `PlatformFile.bytes` is null and only a path is known).
class WithDataHonoringFilePicker extends ArmedFilePicker {
  WithDataHonoringFilePicker(super.arm);
  @override
  Future<FilePickerResult?> pickFiles({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    bool allowCompression = false,
    int compressionQuality = 0,
    bool allowMultiple = false,
    bool withData = false,
    bool withReadStream = false,
    bool lockParentWindow = false,
    bool readSequential = false,
  }) async {
    final r = await super.pickFiles(withData: withData);
    if (r == null || withData) return r;
    return FilePickerResult([
      for (final f in r.files) PlatformFile(name: f.name, size: f.size, path: '/picked/${f.name}'),
    ]);
  }
}
